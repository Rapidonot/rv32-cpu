/* aliases.c - a benchmark of loads right behind stores whose address
 * comes late, for the out-of-order core's loads past stores (docs/OOO.md,
 * "Loads past stores"). `make bench` runs it with the others, beside
 * sw/calls and sw/returns.
 *
 * Each round loads a number x from a cell, stores to a cell chosen by
 * late(x), and the next round's load is from a cell chosen by x. late(x)
 * is x itself, by way of two multiplications by a number the compiler
 * does not know to be 1: the store's address arrives several cycles
 * after the next load's, and how soon that load is made decides how
 * long a round takes.
 *
 * In apart() the stores go to the even cells and the loads come from
 * the odd ones: no load is ever from a word a store writes. A core that
 * makes every load wait for the address of every store before it (the
 * injected bug md_never_guess, tests/ooo_mutants.txt, and what the core
 * did until the twenty-seventh run) waits here for nothing, every
 * round.
 *
 * In same() the load is always from the word the store before it has
 * just written. A core that lets it go ahead has read the old value each
 * time and has to drop everything behind it, unless it remembers which
 * loads were wrong (md_table_not_set, md_table_ignored) and has them
 * wait.
 *
 * The result is checked against the value the same code gives on the
 * host (cc -O2 -DHOST aliases.c && ./a.out). */
#ifdef HOST
#include <stdint.h>
#include <stdio.h>
#else
#include "soc.h"
#endif

#define ROUNDS 4000
#define N 64
#define RESULT 0x4ad2dca2u

static uint32_t cell[N];

/* i, late: k is 1 and m is 0. */
static inline uint32_t late(uint32_t i, uint32_t k, uint32_t m) {
    return (((i * k) ^ m) * k) ^ m;
}

__attribute__((noinline, noclone)) static uint32_t apart(uint32_t k, uint32_t m) {
    uint32_t x = 1, sum = 0;
    for (uint32_t i = 0; i < ROUNDS; i++) {
        cell[(late(x, k, m) * 2u) & (N - 2)] = sum;         /* an even cell, late */
        x = cell[((x ^ i) * 2u + 1u) & (N - 1)] + i;        /* an odd one, at once */
        sum += x;
    }
    return sum;
}

__attribute__((noinline, noclone)) static uint32_t same(uint32_t k, uint32_t m) {
    uint32_t x = 1, sum = 0;
    for (uint32_t i = 0; i < ROUNDS; i++) {
        cell[late(x, k, m) & (N - 1)] = sum + i;            /* late */
        x = cell[x & (N - 1)] + i;                          /* the same cell */
        sum += x;
    }
    return sum;
}

static volatile uint32_t one = 1, zero = 0;

static uint32_t run(void) {
    uint32_t k = one, m = zero;
    for (uint32_t i = 0; i < N; i++)
        cell[i] = i * 0x01010101u + 3u;
    uint32_t a = apart(k, m);
    uint32_t b = same(k, m);
    return a ^ (b * 31u);
}

int main(void) {
#ifdef HOST
    uint32_t sum = run();
    printf("%#x\n", (unsigned)sum);
    return sum != RESULT;
#else
    uint32_t c0 = read_csr(mcycle), i0 = read_csr(minstret);
    uint32_t sum = run();
    uint32_t c1 = read_csr(mcycle), i1 = read_csr(minstret);
    if (sum != RESULT) {
        printf("wrong result %x\n", (unsigned)sum);
        return 1;
    }
    printf("BENCH cycles=%u instret=%u\n", (unsigned)(c1 - c0), (unsigned)(i1 - i0));
    return 0;
#endif
}
