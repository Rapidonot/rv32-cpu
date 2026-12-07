/* fs.c - the filesystem: disk, block cache, log, blocks, inodes,
 * directories, path names. os/include/fs.h describes the disk.
 *
 * The layers, bottom up:
 *   disk      blocks of the medium (memory-mapped here; an SD card later)
 *   cache     copies of blocks in memory, struct buf
 *   log       a system call's changes reach the disk all or not at all
 *   blocks    the bitmap of used blocks
 *   inodes    files as numbered objects: type, size, list of blocks
 *   dirs      a directory is a file of (name, inode number) entries
 *   names     /a/b/c
 *
 * No locks anywhere: the kernel is not interrupted, and the disk is read
 * and written without waiting, so nothing here ever gives the processor
 * away. A system call's filesystem work is one piece. If the disk becomes
 * a device one has to wait for, this file needs sleeping locks on buffers
 * and inodes.
 */
#include "kernel.h"
#include "fs.h"

/* ---- disk ------------------------------------------------------------------ */
#define DISK_SIZE (*(volatile uint32_t *)(DEV_BASE + 0x00420000u))  /* bytes; 0: no disk */
#define DISK_DATA ((uint8_t *)(DEV_BASE + 0x01000000u))

int fs_mounted;
static struct superblock sb;

static void disk_read(uint32_t blockno, void *data)  { memcpy(data, DISK_DATA + blockno * BSIZE, BSIZE); }
static void disk_write(uint32_t blockno, const void *data) { memcpy(DISK_DATA + blockno * BSIZE, data, BSIZE); }

/* ---- block cache ------------------------------------------------------------- */
#define NBUF 64
struct buf {
    uint32_t blockno;
    int      valid;                     /* data is the block's contents */
    int      ref;                       /* users right now */
    int      pinned;                    /* in the current transaction: must stay */
    uint32_t used;                      /* for choosing which to reuse */
    uint8_t  data[BSIZE] __attribute__((aligned(4)));
};
static struct buf bufs[NBUF];
static uint32_t   buf_clock;

static struct buf *bread(uint32_t blockno) {
    struct buf *b, *victim = 0;
    if (blockno >= sb.nblocks && sb.nblocks) panic("bread: block out of range");
    for (b = bufs; b < bufs + NBUF; b++) {
        if (b->valid && b->blockno == blockno) goto found;
        if (b->ref == 0 && !b->pinned && (!victim || !b->valid || (victim->valid && b->used < victim->used)))
            victim = b;
    }
    if (!victim) panic("bread: no buffers");
    b = victim;
    b->blockno = blockno;
    b->valid = 1;
    disk_read(blockno, b->data);
found:
    b->ref++;
    b->used = ++buf_clock;
    return b;
}

static void brelse(struct buf *b) {
    if (b->ref < 1) panic("brelse");
    b->ref--;
}

/* ---- log ----------------------------------------------------------------------- */
static struct {
    int      active;                    /* between begin_op and end_op */
    uint32_t n;
    uint32_t block[LOG_MAX];
} tx;

static uint32_t log_sum(const struct loghead *h, uint32_t sum, const uint32_t *words, uint32_t nwords) {
    if (h) {
        sum = 0x52564653u ^ h->n;
        for (uint32_t i = 0; i < h->n; i++) sum = ((sum << 5) | (sum >> 27)) + h->block[i];
    }
    for (uint32_t i = 0; i < nwords; i++) sum = ((sum << 5) | (sum >> 27)) + words[i];
    return sum;
}

static void log_clear(void) {
    static uint8_t zero[BSIZE];
    disk_write(sb.log_start, zero);
}

/* After a restart: finish what a complete header describes. */
static void log_recover(void) {
    static union { struct loghead h; uint8_t raw[BSIZE]; } head;
    static uint32_t block[BSIZE / 4];
    disk_read(sb.log_start, head.raw);
    if (head.h.n == 0) return;
    if (head.h.n <= LOG_MAX && head.h.n < sb.log_blocks) {
        uint32_t sum = log_sum(&head.h, 0, 0, 0);
        for (uint32_t i = 0; i < head.h.n; i++) {
            disk_read(sb.log_start + 1 + i, block);
            sum = log_sum(0, sum, block, BSIZE / 4);
        }
        if (sum == head.h.sum) {
            for (uint32_t i = 0; i < head.h.n; i++) {
                if (head.h.block[i] >= sb.nblocks) panic("log: block out of range");
                disk_read(sb.log_start + 1 + i, block);
                disk_write(head.h.block[i], block);
            }
            kprintf("filesystem: finished an interrupted change of %u blocks\n", head.h.n);
        }
    }
    log_clear();
}

void begin_op(void) {
    if (tx.active) panic("begin_op: nested");
    tx.active = 1;
    tx.n = 0;
}

/* The caller has changed b's data: it becomes part of the transaction. */
static void log_write(struct buf *b) {
    if (!tx.active) panic("log_write outside a transaction");
    b->pinned = 1;
    for (uint32_t i = 0; i < tx.n; i++)
        if (tx.block[i] == b->blockno) return;
    if (tx.n == LOG_MAX || tx.n + 1 >= sb.log_blocks) panic("transaction too big");
    tx.block[tx.n++] = b->blockno;
}

static struct buf *pinned_buf(uint32_t blockno) {
    for (struct buf *b = bufs; b < bufs + NBUF; b++)
        if (b->valid && b->pinned && b->blockno == blockno) return b;
    panic("log: block not in the cache");
}

void end_op(void) {
    static union { struct loghead h; uint8_t raw[BSIZE]; } head;
    if (!tx.active) panic("end_op");
    tx.active = 0;
    if (tx.n == 0) return;
    memset(head.raw, 0, BSIZE);
    head.h.n = tx.n;
    for (uint32_t i = 0; i < tx.n; i++) head.h.block[i] = tx.block[i];
    uint32_t sum = log_sum(&head.h, 0, 0, 0);
    for (uint32_t i = 0; i < tx.n; i++) {               /* 1: the blocks, into the log */
        struct buf *b = pinned_buf(tx.block[i]);
        disk_write(sb.log_start + 1 + i, b->data);
        sum = log_sum(0, sum, (const uint32_t *)(const void *)b->data, BSIZE / 4);
    }
    head.h.sum = sum;
    disk_write(sb.log_start, head.raw);                 /* 2: the header: now it has happened */
    for (uint32_t i = 0; i < tx.n; i++) {               /* 3: the blocks, to their places */
        struct buf *b = pinned_buf(tx.block[i]);
        disk_write(b->blockno, b->data);
        b->pinned = 0;
    }
    log_clear();                                        /* 4: done */
    tx.n = 0;
}

/* ---- blocks ---------------------------------------------------------------------- */
static uint32_t alloc_hint;

static uint32_t balloc(void) {
    struct buf *b = 0;
    uint32_t have = ~0u;                                /* which bitmap block b is */
    for (uint32_t k = 0; k < sb.nblocks; k++) {
        uint32_t bn = alloc_hint + k;
        if (bn >= sb.nblocks) bn -= sb.nblocks;
        if (bn < sb.data_start) continue;
        uint32_t bit = bn % (BSIZE * 8);
        if (bn / (BSIZE * 8) != have) {
            if (b) brelse(b);
            have = bn / (BSIZE * 8);
            b = bread(sb.bitmap_start + have);
        }
        if (bit % 8 == 0 && b->data[bit / 8] == 0xff && bn + 8 <= sb.nblocks) {
            k += 7;                                     /* eight used blocks at once */
            continue;
        }
        if (!(b->data[bit / 8] & (1u << (bit % 8)))) {
            b->data[bit / 8] |= (uint8_t)(1u << (bit % 8));
            log_write(b);
            brelse(b);
            struct buf *z = bread(bn);                  /* a new block is zeros */
            memset(z->data, 0, BSIZE);
            log_write(z);
            brelse(z);
            alloc_hint = bn + 1;
            return bn;
        }
    }
    if (b) brelse(b);
    return 0;                                           /* the disk is full */
}

static void bfree(uint32_t bn) {
    if (bn < sb.data_start || bn >= sb.nblocks) panic("bfree: not a data block");
    struct buf *b = bread(sb.bitmap_start + bn / (BSIZE * 8));
    uint32_t bit = bn % (BSIZE * 8);
    if (!(b->data[bit / 8] & (1u << (bit % 8)))) panic("bfree: block is free");
    b->data[bit / 8] &= (uint8_t)~(1u << (bit % 8));
    log_write(b);
    brelse(b);
    if (bn < alloc_hint) alloc_hint = bn;
}

/* ---- inodes ------------------------------------------------------------------------ */
#define NINODE 64
static struct inode inodes[NINODE];

static struct dinode *disk_inode(struct buf *b, uint32_t inum) {
    return (struct dinode *)(void *)b->data + inum % IPB;
}

/* The in-memory inode for inum, counted; 0 if the table is full. */
struct inode *iget(uint32_t inum) {
    struct inode *ip, *empty = 0;
    for (ip = inodes; ip < inodes + NINODE; ip++) {
        if (ip->ref > 0 && ip->inum == inum) { ip->ref++; return ip; }
        if (!empty && ip->ref == 0) empty = ip;
    }
    if (!empty || inum == 0 || inum >= sb.ninodes) return 0;
    ip = empty;
    struct buf *b = bread(sb.inode_start + inum / IPB);
    struct dinode *d = disk_inode(b, inum);
    ip->inum = inum;
    ip->ref = 1;
    ip->type = d->type;
    ip->nlink = d->nlink;
    ip->size = d->size;
    memcpy(ip->addrs, d->addrs, sizeof ip->addrs);
    brelse(b);
    return ip;
}

struct inode *idup(struct inode *ip) { ip->ref++; return ip; }

/* Write the in-memory inode to the disk (in a transaction). */
static void iupdate(struct inode *ip) {
    struct buf *b = bread(sb.inode_start + ip->inum / IPB);
    struct dinode *d = disk_inode(b, ip->inum);
    d->type = ip->type;
    d->nlink = ip->nlink;
    d->size = ip->size;
    memcpy(d->addrs, ip->addrs, sizeof ip->addrs);
    log_write(b);
    brelse(b);
}

/* A new inode of the given type, or 0 if there is none free. */
static struct inode *ialloc(uint16_t type) {
    for (uint32_t blk = 0; blk * IPB < sb.ninodes; blk++) {         /* a block of inodes at a time */
        struct buf *b = bread(sb.inode_start + blk);
        for (uint32_t inum = blk * IPB; inum < (blk + 1) * IPB && inum < sb.ninodes; inum++) {
            struct dinode *d = disk_inode(b, inum);
            if (inum == 0 || d->type != T_FREE) continue;
            memset(d, 0, sizeof *d);
            d->type = type;
            log_write(b);
            brelse(b);
            return iget(inum);
        }
        brelse(b);
    }
    return 0;
}

/* The disk block that holds block bn of the file; with alloc, one is
 * allocated if there is none. 0: none, or the disk is full. */
static uint32_t bmap(struct inode *ip, uint32_t bn, int alloc) {
    uint32_t *slot, addr;
    struct buf *b = 0;
    if (bn < NDIRECT) {
        slot = &ip->addrs[bn];
        if (!*slot && alloc) *slot = balloc();
        return *slot;
    }
    bn -= NDIRECT;
    int levels = 1;
    uint32_t top = NDIRECT;
    if (bn >= NINDIRECT) {
        bn -= NINDIRECT;
        if (bn >= NINDIRECT * NINDIRECT) return 0;
        levels = 2;
        top = NDIRECT + 1;
    }
    if (!ip->addrs[top]) {
        if (!alloc || !(ip->addrs[top] = balloc())) return 0;
    }
    addr = ip->addrs[top];
    for (int level = levels; level > 0; level--) {
        uint32_t index = level == 2 ? bn / NINDIRECT : bn % NINDIRECT;
        b = bread(addr);
        slot = (uint32_t *)(void *)b->data + index;
        if (!*slot) {
            if (!alloc || !(*slot = balloc())) { brelse(b); return 0; }
            log_write(b);
        }
        addr = *slot;
        brelse(b);
    }
    return addr;
}

static void free_tree(uint32_t addr, int levels) {
    if (!addr) return;
    if (levels > 0) {
        /* A copy: freeing below needs the cache for bitmap blocks. */
        static uint32_t table[2][NINDIRECT];
        uint32_t *t = table[levels - 1];
        struct buf *b = bread(addr);
        memcpy(t, b->data, BSIZE);
        brelse(b);
        for (uint32_t i = 0; i < NINDIRECT; i++) free_tree(t[i], levels - 1);
    }
    bfree(addr);
}

/* Give all the file's blocks back (in a transaction). */
void itrunc(struct inode *ip) {
    for (uint32_t i = 0; i < NDIRECT; i++) { free_tree(ip->addrs[i], 0); ip->addrs[i] = 0; }
    free_tree(ip->addrs[NDIRECT], 1);
    free_tree(ip->addrs[NDIRECT + 1], 2);
    ip->addrs[NDIRECT] = ip->addrs[NDIRECT + 1] = 0;
    ip->size = 0;
    iupdate(ip);
}

/* Drop a reference. The last reference to an inode that no directory
 * names frees it, so the caller must be in a transaction. */
void iput(struct inode *ip) {
    if (ip->ref < 1) panic("iput");
    if (ip->ref == 1 && ip->nlink == 0 && ip->type != T_FREE) {
        if (ip->type != T_DEV) itrunc(ip);
        ip->type = T_FREE;
        iupdate(ip);
    }
    ip->ref--;
}

/* Read n bytes at offset off, to user address dst of the running process
 * (user = 1) or to kernel memory. Returns the bytes read, less than n at
 * the end of the file; -1 if the destination cannot be written. */
int readi(struct inode *ip, int user, uint32_t dst, uint32_t off, uint32_t n) {
    if (off > ip->size) return 0;
    if (n > ip->size - off) n = ip->size - off;
    uint32_t done = 0;
    while (done < n) {
        uint32_t in = (off + done) % BSIZE, chunk = BSIZE - in;
        if (chunk > n - done) chunk = n - done;
        uint32_t addr = bmap(ip, (off + done) / BSIZE, 0);
        if (addr) {
            struct buf *b = bread(addr);
            int r = user ? copyout(cur, dst + done, b->data + in, chunk)
                         : (memcpy((void *)(dst + done), b->data + in, chunk), 0);
            brelse(b);
            if (r < 0) return done ? (int)done : -1;
        } else {                                        /* a hole reads as zeros */
            static const uint8_t zeros[BSIZE];
            if (user) { if (copyout(cur, dst + done, zeros, chunk) < 0) return done ? (int)done : -1; }
            else memset((void *)(dst + done), 0, chunk);
        }
        done += chunk;
    }
    return (int)done;
}

/* Write n bytes at offset off (in a transaction; the caller keeps n small
 * enough for one). Returns the bytes written: fewer than n if the disk
 * filled up or the source ended, -1 if nothing could be written. */
int writei(struct inode *ip, int user, uint32_t src, uint32_t off, uint32_t n) {
    if (off + n < off || off + n > MAXFILE * BSIZE) return -1;
    uint32_t done = 0;
    while (done < n) {
        uint32_t in = (off + done) % BSIZE, chunk = BSIZE - in;
        if (chunk > n - done) chunk = n - done;
        uint32_t addr = bmap(ip, (off + done) / BSIZE, 1);
        if (!addr) break;
        struct buf *b = bread(addr);
        int r = user ? copyin(cur, b->data + in, src + done, chunk)
                     : (memcpy(b->data + in, (const void *)(src + done), chunk), 0);
        if (r < 0) { brelse(b); break; }
        log_write(b);
        brelse(b);
        done += chunk;
    }
    if (off + done > ip->size) ip->size = off + done;
    iupdate(ip);                                        /* bmap may have changed addrs */
    return done || !n ? (int)done : -1;
}

/* ---- directories ------------------------------------------------------------------- */
static int name_eq(const char *a, const char *b) {
    for (int i = 0; i < DIRSIZ; i++) {
        if (a[i] != b[i]) return 0;
        if (!a[i]) break;
    }
    return 1;
}

/* Look through directory dp from offset `from`, a block at a time, for
 * the first entry that is: named `name` (what = DIR_NAMED), free
 * (DIR_FREE) or in use (DIR_USED). Returns its offset, with the inode
 * number it holds in *inum; dp->size if there is none. */
enum { DIR_NAMED, DIR_FREE, DIR_USED };
static uint32_t dir_scan(struct inode *dp, int what, const char *name, uint32_t from, uint32_t *inum) {
    uint32_t off = from;
    while (off < dp->size) {
        uint32_t addr = bmap(dp, off / BSIZE, 0), end = (off / BSIZE + 1) * BSIZE;
        struct buf *b = addr ? bread(addr) : 0;         /* a hole would be free entries */
        if (end > dp->size) end = dp->size;
        for (; off < end; off += sizeof(struct dirent)) {
            const struct dirent *de = b ? (const struct dirent *)(const void *)(b->data + off % BSIZE) : 0;
            uint32_t n = de ? de->inum : 0;
            if (what == DIR_NAMED ? (n && name_eq(de->name, name)) : what == DIR_FREE ? !n : n != 0) {
                if (inum) *inum = n;
                if (b) brelse(b);
                return off;
            }
        }
        if (b) brelse(b);
    }
    return dp->size;
}

/* The inode that name stands for in directory dp (counted), or 0. */
struct inode *dirlookup(struct inode *dp, const char *name, uint32_t *poff) {
    uint32_t inum = 0, off = dir_scan(dp, DIR_NAMED, name, 0, &inum);
    if (off >= dp->size) return 0;
    if (poff) *poff = off;
    return iget(inum);
}

/* Add an entry (in a transaction). -1 if the disk is full. */
int dirlink(struct inode *dp, const char *name, uint32_t inum) {
    struct dirent de;
    uint32_t off = dir_scan(dp, DIR_FREE, 0, 0, 0);
    memset(&de, 0, sizeof de);
    de.inum = inum;
    for (int i = 0; i < DIRSIZ && name[i]; i++) de.name[i] = name[i];
    return writei(dp, 0, (uint32_t)&de, off, sizeof de) == sizeof de ? 0 : -1;
}

int dir_empty(struct inode *dp) {
    return dir_scan(dp, DIR_USED, 0, 2 * sizeof(struct dirent), 0) >= dp->size;
}

/* ---- path names ---------------------------------------------------------------------- */
/* Copy the next component of path to name; return what follows it, or 0
 * if there is no component. A component longer than DIRSIZ cannot name
 * anything: *toolong is set. */
static const char *next_component(const char *path, char *name, int *toolong) {
    while (*path == '/') path++;
    if (!*path) return 0;
    int n = 0;
    memset(name, 0, DIRSIZ + 1);
    while (*path && *path != '/') {
        if (n < DIRSIZ) name[n] = *path;
        n++;
        path++;
    }
    if (n > DIRSIZ) *toolong = 1;
    while (*path == '/') path++;
    return path;
}

/* The inode path names; or, with parent, the directory its last component
 * is in, with that component in name. Counted; 0 if there is none. */
static struct inode *namex(const char *path, int parent, char *name) {
    if (!fs_mounted || !*path) return 0;            /* the empty path names nothing, not the current directory */
    struct inode *ip = (*path == '/' || !cur || !cur->cwd) ? iget(ROOT_INUM) : idup(cur->cwd);
    int toolong = 0;
    const char *rest;
    while (ip && (rest = next_component(path, name, &toolong)) != 0) {
        if (ip->type != T_DIR || toolong) { iput(ip); return 0; }
        if (parent && !*rest) return ip;
        struct inode *next = dirlookup(ip, name, 0);
        iput(ip);
        ip = next;
        path = rest;
    }
    if (ip && parent) { iput(ip); return 0; }           /* "/" has no parent to speak of */
    return ip;
}

struct inode *namei(const char *path) {
    char name[DIRSIZ + 1];
    return namex(path, 0, name);
}

struct inode *nameiparent(const char *path, char *name) { return namex(path, 1, name); }

/* Make a new file or directory at path (in a transaction). For a file
 * that exists already, that file. Counted; 0 on failure. */
struct inode *fs_create(const char *path, uint16_t type) {
    char name[DIRSIZ + 1];
    struct inode *dp = nameiparent(path, name), *ip;
    if (!dp) return 0;
    if ((ip = dirlookup(dp, name, 0)) != 0) {
        iput(dp);
        if (type == T_FILE && (ip->type == T_FILE || ip->type == T_DEV)) return ip;
        iput(ip);
        return 0;
    }
    if (dp->nlink == 0 || !(ip = ialloc(type))) { iput(dp); return 0; }
    ip->nlink = 1;
    iupdate(ip);
    int ok = 1;
    if (type == T_DIR)
        ok = dirlink(ip, ".", ip->inum) == 0 && dirlink(ip, "..", dp->inum) == 0;
    if (ok && dirlink(dp, name, ip->inum) < 0) ok = 0;
    if (!ok) {                                          /* the disk is full: undo */
        ip->nlink = 0;
        iupdate(ip);
        iput(ip);
        iput(dp);
        return 0;
    }
    if (type == T_DIR) { dp->nlink++; iupdate(dp); }    /* the new directory's ".." */
    iput(dp);
    return ip;
}

/* Remove the name path (in a transaction): a file, or an empty directory. */
int fs_unlink(const char *path) {
    char name[DIRSIZ + 1];
    struct dirent de;
    uint32_t off;
    struct inode *dp = nameiparent(path, name), *ip;
    if (!dp) return -1;
    if (name_eq(name, ".") || name_eq(name, "..") || !(ip = dirlookup(dp, name, &off))) { iput(dp); return -1; }
    if (ip->type == T_DIR && (!dir_empty(ip) || (cur && ip == cur->cwd) || ip->ref > 1)) {
        iput(ip); iput(dp);
        return -1;
    }
    memset(&de, 0, sizeof de);
    if (writei(dp, 0, (uint32_t)&de, off, sizeof de) != sizeof de) panic("unlink");
    if (ip->type == T_DIR) { dp->nlink--; iupdate(dp); ip->nlink = 1; }
    ip->nlink--;
    iupdate(ip);
    iput(ip);
    iput(dp);
    return 0;
}

/* Another name for an existing file (in a transaction). */
int fs_link(const char *old, const char *new) {
    char name[DIRSIZ + 1];
    struct inode *ip = namei(old), *dp;
    if (!ip) return -1;
    if (ip->type == T_DIR || !(dp = nameiparent(new, name))) { iput(ip); return -1; }
    struct inode *there = dirlookup(dp, name, 0);
    if (there || dp->nlink == 0 || ip->nlink == 0xffff || dirlink(dp, name, ip->inum) < 0) {
        if (there) iput(there);
        iput(dp); iput(ip);
        return -1;
    }
    ip->nlink++;
    iupdate(ip);
    iput(dp);
    iput(ip);
    return 0;
}

/* Files that were open but had no name any more when the machine stopped:
 * nobody can reach them now. Give their blocks and inodes back. */
static void free_nameless(void) {
    uint32_t freed = 0;
    for (uint32_t inum = 1; inum < sb.ninodes; inum++) {
        struct buf *b = bread(sb.inode_start + inum / IPB);
        const struct dinode *d = disk_inode(b, inum);
        int nameless = d->type != T_FREE && d->nlink == 0;
        brelse(b);
        if (!nameless) continue;
        begin_op();
        struct inode *ip = iget(inum);
        if (!ip) panic("free_nameless");
        iput(ip);                                       /* the last reference, no name: freed */
        end_op();
        freed++;
    }
    if (freed) kprintf("filesystem: freed %u files that had no name\n", freed);
}

/* ---- mount ------------------------------------------------------------------------------ */
void fs_init(void) {
    static uint8_t block[BSIZE] __attribute__((aligned(4)));
    uint32_t bytes = DISK_SIZE;
    if (bytes < 16 * BSIZE) return;                     /* no disk */
    disk_read(0, block);
    memcpy(&sb, block, sizeof sb);
    if (sb.magic != FS_MAGIC || sb.nblocks > bytes / BSIZE || sb.nblocks < 16 ||
        sb.log_start != 1 || sb.log_blocks < 2 || sb.inode_start != sb.log_start + sb.log_blocks ||
        sb.bitmap_start <= sb.inode_start || sb.data_start <= sb.bitmap_start || sb.data_start >= sb.nblocks ||
        sb.ninodes > (sb.bitmap_start - sb.inode_start) * IPB) {
        kprintf("disk: no filesystem on it\n");
        memset(&sb, 0, sizeof sb);
        return;
    }
    log_recover();
    alloc_hint = sb.data_start;
    fs_mounted = 1;
    free_nameless();
    kprintf("disk: %u blocks, %u inodes\n", sb.nblocks, sb.ninodes);
}
