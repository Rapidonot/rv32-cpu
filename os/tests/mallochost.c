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
static long sbrk_calls;

void *fake_sbrk(intptr_t incr) {
    sbrk_calls++;
    if (incr < 0 || brk_at + (size_t)incr > brk_limit) return (void *)-1;
    void *p = arena + brk_at;
    brk_at += (size_t)incr;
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

/* Many blocks alive at once. The work per call must not grow with their
 * number: sbrk calls are the only thing countable from outside, so this
 * test's teeth are its running time (a walk over every block at every call
 * makes it billions of steps) and the heap check at the end. */
static void t_many(void) {
    enum { M = 400000 };
    static void *many[M];
    for (int i = 0; i < M; i++) { many[i] = rv_malloc(24 + (size_t)(i % 5) * 8); CHECK(many[i]); *(int *)many[i] = i; }
    for (int i = 0; i < M; i += 2) { CHECK(*(int *)many[i] == i); rv_free(many[i]); }
    CHECK(__malloc_check() == 0);
    for (int i = 0; i < M; i += 2) { many[i] = rv_malloc(24 + (size_t)(i % 5) * 8); CHECK(many[i]); *(int *)many[i] = i; }
    for (int i = M - 1; i >= 0; i--) { CHECK(*(int *)many[i] == i); rv_free(many[i]); }
    CHECK(__malloc_check() == 0);
    /* All of it is one free block again: a request for nearly all of it
     * needs no more from the kernel. */
    size_t at = brk_at;
    void *all = rv_malloc((size_t)M * 30);
    CHECK(all && brk_at == at);
    rv_free(all);
}

int main(void) {
    t_edges();
    t_churn();
    t_out_of_memory();
    t_many();
    t_churn();
    printf("malloc on the host: %s (%zu bytes of heap, %ld calls of sbrk)\n",
           failures ? "FAILED" : "900,000 random operations twice over, the edges, out of memory, 400,000 blocks alive: ok",
           brk_at, sbrk_calls);
    return failures != 0;
}
