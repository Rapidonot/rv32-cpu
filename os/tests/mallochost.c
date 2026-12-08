/* mallochost.c - os/libc/malloc.c on the host, against a simulated sbrk
 * (make malloc-host). The allocator is compiled with its functions renamed
 * (rv_malloc, ...) and sbrk renamed to fake_sbrk, which hands out a static
 * arena, can be told to run out, and can have its break moved behind the
 * allocator's back.
 *
 * Random allocations, frees and reallocations with every byte of every
 * block checked; the allocator's own rules checked as it goes
 * (__malloc_check); blocks must not overlap (the bytes say so), must be
 * aligned, and freed memory must be used again; running out of memory must
 * fail cleanly and leave everything usable; and 400,000 blocks alive at
 * once must not take longer per call than a few do (counted in sbrk-free
 * steps: the old allocator walked every block at every call).
 */
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

void *rv_malloc(size_t n);
void  rv_free(void *p);
void *rv_calloc(size_t n, size_t size);
void *rv_realloc(void *p, size_t n);
int   __malloc_check(void);

#define ARENA (192u << 20)
static char arena[ARENA];
static size_t brk_at, brk_limit = ARENA;
static size_t brk_peak;
static long sbrk_calls;

void *fake_sbrk(intptr_t incr) {
    sbrk_calls++;
    if (incr < 0 ? (size_t)-incr > brk_at : brk_at + (size_t)incr > brk_limit) return (void *)-1;
    void *p = arena + brk_at;
    /* What is given back is gone: whoever still uses it gets caught. */
    if (incr < 0) memset(arena + brk_at + incr, 0xdd, (size_t)-incr);
    brk_at += (size_t)incr;
    if (brk_at > brk_peak) brk_peak = brk_at;
    return p;
}

static int failures;
#define CHECK(c) do { if (!(c)) { printf("FAIL mallochost.c line %d: %s\n", __LINE__, #c); failures++; return; } } while (0)

static unsigned seed = 12345;
static unsigned rnd(void) { seed = seed * 1103515245u + 12345u; return seed >> 8; }

#define N 3000
static unsigned char *block[N];
static size_t size[N];

static void fill(int i) { for (size_t k = 0; k < size[i]; k++) block[i][k] = (unsigned char)(i * 7 + k); }
static int intact(int i, size_t n) {
    for (size_t k = 0; k < n; k++) if (block[i][k] != (unsigned char)(i * 7 + k)) return 0;
    return 1;
}
static size_t some_size(void) {
    unsigned r = rnd() % 100;
    return r < 60 ? rnd() % 64 : r < 90 ? rnd() % 700 : r < 99 ? rnd() % 20000 : rnd() % 300000;
}

/* steps operations on the table; foreign: now and then somebody else moves the break. */
static void churn(long steps, int foreign) {
    for (long s = 0; s < steps; s++) {
        int i = (int)(rnd() % N);
        unsigned what = rnd() % 10;
        if (block[i] && what < 4) {
            CHECK(intact(i, size[i]));
            rv_free(block[i]);
            block[i] = 0;
        } else if (!block[i]) {
            size[i] = some_size();
            block[i] = what & 1 ? rv_malloc(size[i]) : rv_calloc(size[i], 1);
            CHECK(block[i] && ((uintptr_t)block[i] & (2 * sizeof(size_t) - 1)) == 0);
            if (!(what & 1)) for (size_t k = 0; k < size[i]; k++) CHECK(block[i][k] == 0);
            fill(i);
        } else {
            size_t n = some_size(), keep = n < size[i] ? n : size[i];
            unsigned char *p = rv_realloc(block[i], n);
            CHECK(p && ((uintptr_t)p & (2 * sizeof(size_t) - 1)) == 0);
            block[i] = p;
            CHECK(intact(i, keep));
            size[i] = n;
            fill(i);
        }
        if (foreign && rnd() % 5000 == 0) CHECK(fake_sbrk((intptr_t)(rnd() % 100)) != (void *)-1);
        if (s % 2000 == 0) CHECK(__malloc_check() == 0);
    }
    CHECK(__malloc_check() == 0);
}

static void free_all(void) {
    for (int i = 0; i < N; i++) {
        if (!block[i]) continue;
        CHECK(intact(i, size[i]));
        rv_free(block[i]);
        block[i] = 0;
    }
    CHECK(__malloc_check() == 0);
}

static void t_churn(void) {
    churn(300000, 0);
    free_all();
    /* Everything is free again: the same work must fit in what the heap
     * already has (a tenth more at most: the order differs). */
    size_t used = brk_at;
    seed = 12345;
    churn(300000, 0);
    free_all();
    CHECK(brk_at <= used + used / 10);
    /* With the break moved by others in between: new regions. */
    churn(300000, 1);
    free_all();
}

static void t_edges(void) {
    char *a = rv_malloc(0), *b = rv_malloc(0);
    CHECK(a && b && a != b);
    rv_free(a); rv_free(b); rv_free(0);
    CHECK(rv_malloc((size_t)-1) == 0 && rv_malloc(0x7fffffffu) == 0 && rv_calloc(0x40000000u, 8) == 0);
    CHECK(rv_realloc(0, 10) != 0);
    /* realloc in place: a block at the end of everything grows without
     * moving, and shrinking never moves. */
    char *p = rv_malloc(100000);
    CHECK(p);
    memset(p, 'x', 100000);
    char *q = rv_realloc(p, 50);
    CHECK(q == p);
    char *r = rv_malloc(60000);                             /* fits where the tail was */
    CHECK(r > p && r < p + 100000);
    rv_free(r);
    q = rv_realloc(p, 90000);                               /* the free space after it is taken back */
    CHECK(q == p && p[0] == 'x' && p[49] == 'x');
    rv_free(p);
    CHECK(__malloc_check() == 0);
}

static void t_out_of_memory(void) {
    /* The kernel has 300,000 bytes more to give and no more. */
    size_t old_limit = brk_limit, old_at = brk_at;
    brk_limit = brk_at + 300000;
    enum { MOST = 200000 };                                 /* more than the whole arena holds */
    static char *got[MOST];
    int n = 0;
    while (n < MOST && (got[n] = rv_malloc(1000)) != 0) { memset(got[n], n, 1000); n++; }
    brk_limit = old_limit;
    /* It failed, after using what the heap had free and most of what the
     * kernel still gave. */
    CHECK(n >= 250 && n < MOST && brk_at >= old_at + 290000);
    brk_limit = brk_at;
    CHECK(rv_malloc(1000) == 0 && rv_realloc(got[0], 5000000) == 0 && got[0][999] == 0);
    CHECK(__malloc_check() == 0);
    for (int i = 0; i < n; i++) {
        for (int k = 0; k < 1000; k += 111) CHECK(got[i][k] == (char)i);
        rv_free(got[i]);
    }
    char *again = rv_malloc(200000);                        /* what was freed is one piece again */
    CHECK(again);
    rv_free(again);
    brk_limit = old_limit;
    CHECK(__malloc_check() == 0);
}

/* The heap as it is has free room in it. Take that (every block that can
 * be had without the kernel), so that what a test then asks for comes
 * from the kernel and its effect on the break can be seen. */
static void *room[256];
static int nroom;
static void fill_room(void) {
    nroom = 0;
    for (size_t n = 32u << 20; n >= 2048 && nroom < 256; ) {
        size_t at = brk_at;
        void *p = rv_malloc(n);
        if (brk_at != at) { rv_free(p); n /= 2; continue; }
        room[nroom++] = p;
    }
}
static void free_room(void) {
    while (nroom) rv_free(room[--nroom]);
}

/* Many blocks alive at once. The work per call must not grow with their
 * number: sbrk calls are the only thing countable from outside, so this
 * test's teeth are its running time (a walk over every block at every call
 * makes it billions of steps) and the heap check at the end. */
static void t_many(void) {
    enum { M = 400000 };
    static void *many[M];
    fill_room();
    size_t start = brk_at;
    for (int i = 0; i < M; i++) { many[i] = rv_malloc(24 + (size_t)(i % 5) * 8); CHECK(many[i]); *(int *)many[i] = i; }
    for (int i = 0; i < M; i += 2) { CHECK(*(int *)many[i] == i); rv_free(many[i]); }
    CHECK(__malloc_check() == 0);
    for (int i = 0; i < M; i += 2) { many[i] = rv_malloc(24 + (size_t)(i % 5) * 8); CHECK(many[i]); *(int *)many[i] = i; }
    for (int i = M - 1; i >= 0; i--) { CHECK(*(int *)many[i] == i); rv_free(many[i]); }
    CHECK(__malloc_check() == 0);
    /* All of it is one free block again, and most of it has gone back to
     * the kernel: the heap is smaller than it was at its largest by more
     * than half of what these blocks took, and a request for all of it is
     * served again. */
    CHECK(brk_at <= start + (600u << 10) && brk_peak >= start + (size_t)M * 20);
    void *all = rv_malloc((size_t)M * 30);
    CHECK(all);
    memset(all, 1, (size_t)M * 30);
    rv_free(all);
    free_room();
    CHECK(__malloc_check() == 0);
}

/* Memory goes back to the kernel, and a block at the end of the heap is
 * enlarged where it is. */
static void t_give_back(void) {
    fill_room();
    size_t at = brk_at;
    char *big = rv_malloc(3u << 20);
    CHECK(big && brk_at >= at + (3u << 20) - (300u << 10));
    memset(big, 5, 3u << 20);
    rv_free(big);
    CHECK(brk_at < at + (300u << 10));                      /* all but a little is returned */
    CHECK(__malloc_check() == 0);
    /* A small free block at the end is kept: no system call per free. */
    long calls = sbrk_calls;
    for (int i = 0; i < 1000; i++) { void *p = rv_malloc(20000); CHECK(p); rv_free(p); }
    CHECK(sbrk_calls - calls < 10);

    /* The last block grows in place, again and again, as Lua's stack
     * does. (Blocks too large for the room fill_room left: they come
     * from the end of the heap.) */
    char *p = rv_malloc(3000);
    CHECK(p);
    char *guard = rv_malloc(3000);                          /* p is not the last block */
    CHECK(guard);
    char *q = rv_malloc(3000);                              /* q is, or only free space follows it */
    CHECK(q && q > guard && guard > p);
    memset(q, 'q', 3000);
    size_t top = brk_at;
    for (size_t n = 6000; n <= (8u << 20); n *= 2) {
        char *r = rv_realloc(q, n);
        CHECK(r == q);
        for (size_t k = 0; k < n / 2; k += 37) CHECK(q[k] == 'q');
        memset(q + n / 2, 'q', n - n / 2);
    }
    /* 6000 x 1024 bytes now, and the break moved by that much, not by the sum of all the sizes. */
    CHECK(brk_at >= top + 6000u * 1024 - (300u << 10) && brk_at < top + 6000u * 1024 + (600u << 10));
    CHECK(__malloc_check() == 0);
    /* Shrunk, what it no longer needs goes back; then it is freed. */
    CHECK(rv_realloc(q, 5000) == q && brk_at < top + (300u << 10));
    rv_free(q);
    rv_free(guard);
    rv_free(p);
    CHECK(__malloc_check() == 0);

    /* With the break moved by somebody else, nothing is given back (it is
     * not ours to give) and a block at the old end moves when it grows. */
    char *a = rv_malloc(1u << 20);
    CHECK(a);
    memset(a, 'a', 1u << 20);
    CHECK(fake_sbrk(64) != (void *)-1);
    size_t before = brk_at;
    char *b = rv_realloc(a, 2u << 20);
    CHECK(b && b != a && b[0] == 'a' && b[(1u << 20) - 1] == 'a');
    CHECK(brk_at > before);
    rv_free(b);
    free_room();
    CHECK(__malloc_check() == 0);
}

int main(void) {
    t_edges();
    t_churn();
    t_out_of_memory();
    t_many();
    t_give_back();
    t_churn();
    printf("malloc on the host: %s (%zu bytes of heap, %ld calls of sbrk)\n",
           failures ? "FAILED" : "900,000 random operations twice over, the edges, out of memory, 400,000 blocks alive, memory given back and a last block grown in place: ok",
           brk_at, sbrk_calls);
    return failures != 0;
}
