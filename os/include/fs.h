/* fs.h - the filesystem as it is on the disk. scripts/osfs.py (mkfs and
 * the consistency checker, on the host) has the same numbers.
 *
 * Blocks of 1 KiB, numbered from 0:
 *   0                  the superblock
 *   log_start ...      the log: a header block, then log_blocks - 1 blocks
 *   inode_start ...    the inodes, 16 to a block; inode 0 is not used and
 *                      inode 1 is the root directory
 *   bitmap_start ...   one bit per block of the disk, set if it is in use
 *   data_start ...     everything else
 * All numbers are little-endian 32-bit words unless said otherwise.
 *
 * The log makes every change atomic: the blocks a system call changes are
 * first written to the log, then the header, which names them and carries
 * a checksum, and only then to their own places; then the header is
 * cleared. After a power loss a header that is complete says exactly which
 * blocks to write again, and one that is not is ignored, with nothing
 * outside the log touched yet.
 */
#ifndef OS_FS_H
#define OS_FS_H
#include <stdint.h>

#define BSIZE       1024u
#define FS_MAGIC    0x53465652u         /* "RVFS" */
#define ROOT_INUM   1u

struct superblock {
    uint32_t magic;
    uint32_t nblocks;                   /* size of the disk in blocks */
    uint32_t ninodes;
    uint32_t log_start, log_blocks;
    uint32_t inode_start;
    uint32_t bitmap_start;
    uint32_t data_start;
};

#define T_FREE 0
#define T_DIR  1
#define T_FILE 2
#define T_DEV  3                        /* addrs[0] says which device: 1 is the console */

#define NDIRECT   12u
#define NINDIRECT (BSIZE / 4)
#define MAXFILE   (NDIRECT + NINDIRECT + NINDIRECT * NINDIRECT)    /* blocks */

struct dinode {                         /* 64 bytes */
    uint16_t type;
    uint16_t nlink;                     /* directory entries that name it */
    uint32_t size;                      /* bytes */
    uint32_t addrs[NDIRECT + 2];        /* 12 blocks, a block of 256 more, a block of 256 such blocks */
};
#define IPB (BSIZE / sizeof(struct dinode))

#define DIRSIZ 28
struct dirent {                         /* 32 bytes; a directory is a file of these */
    uint32_t inum;                      /* 0: the entry is free */
    char     name[DIRSIZ];              /* padded with zeros; no terminator if 28 long */
};

/* The log's header block. n = 0 means there is nothing to do. */
#define LOG_MAX 40u                     /* blocks in one transaction */
struct loghead {
    uint32_t n;
    uint32_t sum;                       /* checksum of n, block[0..n) and the n logged blocks */
    uint32_t block[LOG_MAX];            /* where each logged block belongs */
};

/* What stat() and fstat() fill in. */
struct stat {
    uint32_t type, inum, nlink, size;
};

#endif
