/* returns.c - a benchmark of short calls and returns, for the
 * out-of-order core's return stack (docs/OOO.md, "Branch prediction").
 * `make bench` runs it with the others, beside sw/calls.
 *
 * main() calls mid() from four call sites in turn; mid() calls leaf()
 * once or twice; leaf() is a few instructions of arithmetic. There is
 * little else to do, and memory is hardly used, so how soon the core
 * knows where each return goes decides how fast it runs. Only a return
 * stack knows: a return instruction's target changes from one call to
 * the next, so the indirect-target table cannot help. Without one (the
 * injected bug o_returns_not_predicted, tests/ooo_mutants.txt) every
 * return is found out when it executes. sw/calls does not notice that:
 * there the return addresses come back from the stack in memory, which
 * takes as long as the return stack saves.
 *
 * Whether mid() calls leaf() a first time is decided by the top bit of a
 * linear congruential generator, which the branch predictor cannot learn
 * from the history of earlier outcomes, and which comes out of a
 * multiplication, so it is known late. A core that guesses wrong has
 * often fetched the call to leaf() by the time it finds out, and pushed
 * its return address. If the return stack's top is not put back then,
 * the return from mid() is predicted from the wrong entry (the injected
 * bug o_return_stack_not_restored, which sw/calls notices by little more
 * than a percent).
 *
 * The result is checked against the value the same code gives on the
 * host (cc -O2 -DHOST returns.c && ./a.out). */
#ifdef HOST
#include <stdint.h>
#include <stdio.h>
#else
#include "soc.h"
#endif

#define ROUNDS 2000
#define RESULT 0x7a700948u

static uint32_t state = 1;

__attribute__((noinline, noclone)) static uint32_t leaf(uint32_t x) {
    return (x ^ (x >> 5)) + 0x9e37u;
}

__attribute__((noinline, noclone)) static uint32_t mid(uint32_t x) {
    state = state * 1664525u + 1013904223u;
    if (state >> 31)
        x = leaf(x);
    x = leaf(x + 3u);
    return x ^ (x << 3);
}

static uint32_t run(void) {
    uint32_t a = 1, b = 2, c = 3, d = 4;
    for (uint32_t i = 0; i < ROUNDS; i++) {
        a = mid(a + i);
        b = mid(b ^ a);
        c = mid(c - b);
        d = mid(d + (c >> 1));
    }
    return a ^ b ^ c ^ d;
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
