/* calls.c - a benchmark of calls and returns around branches that cannot
 * be predicted. `make bench` runs it with the others; it is here for the
 * out-of-order core's return stack (docs/OOO.md, "Branch prediction").
 *
 * walk() calls itself eight deep. At every level a pseudo-random bit
 * decides whether leaf() is called first, and the bit comes out of a
 * division, so that it is known late. A core that guesses it wrong has,
 * by the time it finds out, fetched calls and returns that never happen;
 * if its return stack is not put back to where it was, the returns of
 * all the levels above are then predicted wrongly too. Nothing
 * else in the benchmarks notices that: it was found when an injected bug
 * (o_return_stack_not_restored, tests/ooo_mutants.txt) survived them all.
 *
 * The result is checked against the value the same code gives on the
 * host. */
#include "soc.h"

#define ROUNDS 300
#define DEPTH  12
#define RESULT 0xdc62f606u

static uint32_t lfsr = 0xace1u;
static volatile uint32_t three = 3;     /* volatile: a real division, not a multiplication */

static inline uint32_t rnd(void) {
    lfsr = (lfsr >> 1) ^ (-(lfsr & 1u) & 0xb400u);
    return lfsr;
}

__attribute__((noinline, noclone)) static uint32_t leaf(uint32_t x) {
    return x + (x << 1) + 1;
}

__attribute__((noinline, noclone)) static uint32_t walk(uint32_t depth, uint32_t acc) {
    if (depth == 0)
        return acc;
    if (((rnd() | 0x80000000u) / three) & 1u)      /* a large dividend: the divider is quick with small ones */
        acc = leaf(acc);
    /* Four call sites, taken in turn, so that the levels return to
     * different places: with one site, a return stack that has slipped by
     * an entry would still find the right address in the wrong entry. */
    switch (depth & 3u) {
    case 0:  acc = walk(depth - 1, acc ^ depth) + 1u; break;
    case 1:  acc = walk(depth - 1, acc ^ depth) ^ 0x5au; break;
    case 2:  acc = walk(depth - 1, acc ^ depth) - 7u; break;
    default: acc = walk(depth - 1, acc ^ depth) ^ 0x300u; break;
    }
    /* (Not acc + depth: the compiler turns a recursion that only adds on
     * the way back into a loop, and then there are no calls to count.) */
    return ((acc >> 3) | (acc << 29)) ^ depth;
}

int main(void) {
    uint32_t sum = 0;
    uint32_t c0 = read_csr(mcycle), i0 = read_csr(minstret);
    for (uint32_t i = 0; i < ROUNDS; i++)
        sum += walk(DEPTH, i);
    uint32_t c1 = read_csr(mcycle), i1 = read_csr(minstret);
    if (sum != RESULT) {
        printf("wrong result %x\n", (unsigned)sum);
        return 1;
    }
    printf("BENCH cycles=%u instret=%u\n", (unsigned)(c1 - c0), (unsigned)(i1 - i0));
    return 0;
}
