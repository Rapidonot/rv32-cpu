/* malloc.c - the C library's memory allocator.
 *
 * The heap is what sbrk gives, cut into blocks that lie one after another.
 * Every block begins with a header of two words: the size of the block
 * before it (0 if there is none) and its own size, header included, with
 * bit 0 set while the block is in use. So from any block both neighbours
 * can be reached, and a block that is freed is joined with free
 * neighbours at once: no two free blocks ever lie side by side.
 *
 * Free blocks are kept in lists by size ("bins"): one list for each small
 * size, one for each doubling of the size above that, and a bit map of the lists
 * that are not empty. malloc takes a block from the first list that can
 * serve the request and gives back what is left over; if there is none it
 * asks the kernel for more. The cost of a call does not depend on how
 * many blocks there are.
 *
 * (The allocator this replaces walked every block from the start of the
 * heap at every call. That was good enough for the shell and the tools;
 * Lua's own tests, which keep hundreds of thousands of blocks alive, did
 * not finish.)
 *
 * Memory goes back to the kernel too: when the free block at the end of
 * the heap has grown to TRIM_AT bytes, all of it but TRIM_KEEP is
 * returned with a negative sbrk. And a block at the end of the heap that
 * realloc is to enlarge grows where it is, with more from the kernel,
 * instead of moving. Without these two a program that keeps enlarging one
 * big block (Lua's stack, in Lua's own tests) leaves every earlier copy
 * behind as a hole, and the heap's span grows far beyond what is in use.
 *
 * The region sbrk gives is closed by an end marker, a header of size 0
 * that counts as in use. If the next sbrk continues where the last ended,
 * the marker becomes the header of the new space; if somebody else has
 * moved the break in between, a new region starts.
 *
 * os/tests/mallochost.c runs this file on the host against a simulated
 * sbrk (make malloc-host); os/bin/libtest.c uses it inside the system.
 */
#include <errno.h>
#include <stddef.h>
#include <stdint.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

struct block { size_t prev, size; };
struct freeblock { struct block h; struct freeblock *next, *before; };

#define ALIGN   (2 * sizeof(size_t))                    /* of what malloc returns; block sizes are multiples of it */
#define HDR     sizeof(struct block)
#define MIN     sizeof(struct freeblock)                /* the smallest block: a free one must hold its links */
#define USED    ((size_t)1)
#define SIZE(b) ((b)->size & ~(ALIGN - 1))
#define NEXT(b) ((struct block *)(void *)((char *)(b) + SIZE(b)))
#define PREV(b) ((struct block *)(void *)((char *)(b) - (b)->prev))
#define MAXREQ  ((size_t)0x7fffff00u)

#define MAX_CHUNK ((size_t)256 << 10)                  /* the most grow() asks for beyond what is needed */
#define TRIM_AT   ((size_t)512 << 10)                  /* more than MAX_CHUNK: what was just asked for is not sent back */
#define TRIM_KEEP ((size_t)128 << 10)

#define NSMALL  64                                      /* lists of one size each: MIN, MIN + ALIGN, ... */
#define NBINS   128
#define NREGION 8

static struct freeblock *bins[NBINS];
static uint32_t bin_map[NBINS / 32];                    /* a bit for every list that is not empty */
static struct block *end_marker;                        /* of the newest region */
static struct block *regions[NREGION];                  /* where each region starts, for __malloc_check */
static int nregions;
static size_t heap_total;

/* The list for free blocks of this size. Above the small sizes: one list
 * for [2^k, 2^(k+1)). */
static int bin_of(size_t size) {
    size_t i = (size - MIN) / ALIGN;
    if (i < NSMALL) return (int)i;
    int k = 0;
    for (size_t s = size / (MIN + NSMALL * ALIGN); s; s >>= 1) k++;
    return NSMALL + k < NBINS ? NSMALL + k : NBINS - 1;
}

static void insert(struct block *b) {
    struct freeblock *f = (struct freeblock *)(void *)b;
    int i = bin_of(SIZE(b));
    f->before = 0;
    f->next = bins[i];
    if (f->next) f->next->before = f;
    bins[i] = f;
    bin_map[i >> 5] |= (uint32_t)1 << (i & 31);
}

static void unlink_free(struct block *b) {
    struct freeblock *f = (struct freeblock *)(void *)b;
    int i = bin_of(SIZE(b));
    if (f->next) f->next->before = f->before;
    if (f->before) f->before->next = f->next;
    else if (!(bins[i] = f->next)) bin_map[i >> 5] &= ~((uint32_t)1 << (i & 31));
}

/* The first list from number i on that is not empty; -1 if there is none. */
static int next_bin(int i) {
    for (int w = i >> 5; w < NBINS / 32; w++) {
        uint32_t m = bin_map[w];
        if (w == i >> 5) m &= ~(uint32_t)0 << (i & 31);
        if (m) {
            int bit = 0;
            while (!(m >> bit & 1)) bit++;
            return w * 32 + bit;
        }
    }
    return -1;
}

/* The free block b, in no list, ends the heap: if it is large, give most
 * of it back to the kernel. Not if somebody else has moved the break. */
static void trim(struct block *b) {
    size_t size = SIZE(b);
    if (size < TRIM_AT || (char *)sbrk(0) != (char *)(end_marker + 1)) return;
    size_t give = (size - TRIM_KEEP) & ~(size_t)4095;
    if (sbrk(-(int)give) == (void *)-1) return;
    b->size = size - give;
    end_marker = NEXT(b);
    end_marker->size = USED;
    heap_total -= give;
}

/* A free block that is in no list: join it with free neighbours and put
 * the result into its list. */
static void release(struct block *b) {
    struct block *n = NEXT(b);
    if (!(n->size & USED)) { unlink_free(n); b->size += SIZE(n); }
    if (b->prev && !(PREV(b)->size & USED)) {           /* the one before is free too */
        struct block *p = PREV(b);
        unlink_free(p);
        p->size += b->size;
        b = p;
    }
    if (NEXT(b) == end_marker) trim(b);
    NEXT(b)->prev = b->size;
    insert(b);
}

/* A free block of at least need bytes out of the lists (and no longer in
 * one); 0 if they have none. */
static struct block *take(size_t need) {
    int i = bin_of(need);
    if (i >= NSMALL) {
        /* Blocks of this list may be too small: look at a few, then go
         * on to the lists where every block is large enough. */
        int tries = 32;
        for (struct freeblock *f = bins[i]; f && tries; f = f->next, tries--)
            if (SIZE(&f->h) >= need) { unlink_free(&f->h); return &f->h; }
        if (++i == NBINS) return 0;
    }
    i = next_bin(i);
    if (i < 0) return 0;
    struct block *b = &bins[i]->h;
    unlink_free(b);
    return b;
}

/* More memory from the kernel: a free block of at least need bytes, in no
 * list, joined with a free block that ended the heap so far. */
static struct block *grow(size_t need) {
    /* Ask for more than is needed, the more the larger the heap already
     * is, so that a growing heap does not mean a system call per block. */
    size_t chunk = heap_total / 8;
    if (chunk < 4096) chunk = 4096;
    if (chunk > MAX_CHUNK) chunk = MAX_CHUNK;
    size_t want = need + HDR + ALIGN;                   /* room for a new end marker, and for aligning */
    if (want < chunk) want = chunk;
    want = (want + 4095) & ~(size_t)4095;
    /* Somebody else may have left the break unaligned. Align it first, so
     * that a region always ends exactly at the break: only then can it be
     * continued, and given back. */
    uintptr_t at = (uintptr_t)sbrk(0);
    if (at & (ALIGN - 1)) sbrk((int)(ALIGN - (at & (ALIGN - 1))));
    char *p = sbrk((int)want);
    if (p == (char *)-1 && want > need + HDR + ALIGN) {
        want = need + HDR + ALIGN;                      /* what is left may still do */
        p = sbrk((int)want);
    }
    if (p == (char *)-1) return 0;
    heap_total += want;
    struct block *b;
    size_t size;
    if (end_marker && p == (char *)(end_marker + 1)) {
        b = end_marker;                                 /* the old marker is the new block's header */
        size = want;
    } else {
        size_t skip = (size_t)(-(uintptr_t)p) & (ALIGN - 1);
        b = (struct block *)(void *)(p + skip);
        b->prev = 0;
        size = want - skip - HDR;
        if (nregions < NREGION) regions[nregions++] = b;
    }
    size &= ~(ALIGN - 1);
    b->size = size;
    end_marker = NEXT(b);
    end_marker->prev = size;
    end_marker->size = USED;
    if (b->prev && !(PREV(b)->size & USED)) {
        struct block *before = PREV(b);
        unlink_free(before);
        before->size += size;
        b = before;
        end_marker->prev = b->size;
    }
    return b;
}

/* Make the block b (in no list, at least need bytes) a used block of need
 * bytes and free the rest of it, if the rest is large enough to be a block. */
static void cut(struct block *b, size_t need) {
    size_t size = SIZE(b);
    if (size - need >= MIN) {
        struct block *rest = (struct block *)(void *)((char *)b + need);
        rest->prev = need;
        rest->size = size - need;
        b->size = need | USED;
        release(rest);
    } else {
        b->size = size | USED;
    }
}

static size_t block_size(size_t n) {
    size_t need = ((n + ALIGN - 1) & ~(ALIGN - 1)) + HDR;
    return need < MIN ? MIN : need;
}

void *malloc(size_t n) {
    if (n > MAXREQ) { errno = ENOMEM; return 0; }
    size_t need = block_size(n);
    struct block *b = take(need);
    if (!b && !(b = grow(need))) { errno = ENOMEM; return 0; }
    cut(b, need);
    return b + 1;
}

void free(void *p) {
    if (!p) return;
    struct block *b = (struct block *)p - 1;
    b->size &= ~USED;
    release(b);
}

void *calloc(size_t n, size_t size) {
    if (size && n > 0x7fffffffu / size) return 0;
    void *p = malloc(n * size);
    if (p) memset(p, 0, n * size);
    return p;
}

/* The used block b is to become at least need bytes. If it is the last of
 * the heap, or only a free block lies between it and the end, get what is
 * missing from the kernel and add it: 1 if that was done. */
static int grow_at_end(struct block *b, size_t need) {
    struct block *after = NEXT(b);
    size_t have = SIZE(b);
    if (after != end_marker) {
        if ((after->size & USED) || NEXT(after) != end_marker) return 0;
        have += SIZE(after);
    }
    /* grow() joins what it gets with a free block that ended the heap, so
     * what it returns starts right after b, unless the break was moved
     * behind our back: then it is somewhere else and of no use here. */
    struct block *more = grow(need - have);
    if (!more) return 0;
    if (more != after) { release(more); return 0; }
    b->size = (SIZE(b) + SIZE(more)) | USED;
    NEXT(b)->prev = SIZE(b);
    return 1;
}

/* In place if the block is large enough already or the block after it is
 * free and makes it so; what is then too much is given back. */
void *realloc(void *p, size_t n) {
    if (!p) return malloc(n);
    if (n > MAXREQ) { errno = ENOMEM; return 0; }
    struct block *b = (struct block *)p - 1;
    size_t size = SIZE(b), need = block_size(n);
    if (need > size) {
        struct block *after = NEXT(b);
        if (!(after->size & USED) && size + SIZE(after) >= need) {
            unlink_free(after);
            size += SIZE(after);
            b->size = size | USED;
            NEXT(b)->prev = size;
        } else if (grow_at_end(b, need)) {
            size = SIZE(b);
        } else {
            void *q = malloc(n);
            if (!q) return 0;
            memcpy(q, p, size - HDR);
            free(p);
            return q;
        }
    }
    cut(b, need);                                       /* gives back what is too much */
    return p;
}

/* The whole heap looked over: 0 if every block, list and bit is as this
 * file says it should be, else the number of the first rule broken. For
 * the tests. */
int __malloc_check(void) {
    size_t nfree = 0, listed = 0;
    for (int r = 0; r < nregions; r++) {
        size_t prev = 0;
        int prev_free = 0;
        for (struct block *b = regions[r]; ; b = NEXT(b)) {
            if (b->prev != prev) return 1;                              /* the sizes do not chain */
            if ((uintptr_t)(b + 1) & (ALIGN - 1)) return 2;
            if (!SIZE(b)) { if (!(b->size & USED)) return 3; break; }   /* the end marker */
            if (SIZE(b) < MIN) return 4;
            int is_free = !(b->size & USED);
            if (is_free && prev_free) return 5;                         /* two free neighbours not joined */
            nfree += (size_t)is_free;
            prev_free = is_free;
            prev = SIZE(b);
        }
    }
    for (int i = 0; i < NBINS; i++) {
        if (!bins[i] != !(bin_map[i >> 5] >> (i & 31) & 1)) return 6;
        struct freeblock *before = 0;
        for (struct freeblock *f = bins[i]; f; before = f, f = f->next) {
            if (f->before != before) return 7;
            if (f->h.size & USED) return 8;                             /* a used block in a list */
            if (bin_of(SIZE(&f->h)) != i) return 9;
            listed++;
        }
    }
    return nregions < NREGION && listed != nfree ? 10 : 0;              /* a free block in no list */
}
