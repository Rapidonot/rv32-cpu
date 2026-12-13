/* devstores.c - a benchmark of stores to a device, for the out-of-order
 * core's store that is sent to the bus a cycle ahead (docs/OOO.md,
 * "Injected bugs", o_wide_store_sent_for_wrong). `make bench` runs it
 * with the others.
 *
 * A store to memory retires into the store buffer, and since the
 * thirty-first run nearly every store does: its word is fetched when
 * its address is known, and then the data cache has the line. A store
 * to a device cannot go that way (the cache never holds a device's
 * word): it is written to the bus before it retires, and so that such
 * stores need not take two cycles each at the head of the reorder
 * buffer, the one that will be the head in the next cycle is sent a
 * cycle ahead. Which one that is depends on how many instructions
 * retire in this cycle. None of the other benchmarks stores to a device
 * inside its measured part, so none of them notices when the core picks
 * the wrong entry there (it then finds no store and sends nothing
 * ahead: the same results, later).
 *
 * The loop writes the timer's compare register (no interrupt is
 * enabled, so nothing comes of it) with a few instructions of
 * arithmetic between the stores, so that instructions that are not
 * stores retire beside each store. The last value written is read back
 * and both it and the arithmetic's result are checked against what the
 * same code gives on the host (cc -O2 -DHOST devstores.c && ./a.out). */
#ifdef HOST
#include <stdint.h>
#include <stdio.h>
static uint32_t reg_lo, reg_hi;
#define MTIMECMP_LO reg_lo
#define MTIMECMP_HI reg_hi
#else
#include "soc.h"
#endif

#define ROUNDS 4000
#define RESULT 0xe31d9u

__attribute__((noinline, noclone)) static uint32_t run(void) {
    uint32_t x = 1, y = 2;
    for (uint32_t i = 0; i < ROUNDS; i++) {
        x += i;
        MTIMECMP_LO = x;
        y ^= x;
        MTIMECMP_HI = y;
        x ^= y >> 3;
        MTIMECMP_LO = x;
    }
    return x ^ y;
}

int main(void) {
#ifdef HOST
    uint32_t sum = run();
    printf("%#x %#x %#x\n", (unsigned)sum, (unsigned)reg_lo, (unsigned)reg_hi);
    return sum != RESULT;
#else
    uint32_t c0 = read_csr(mcycle), i0 = read_csr(minstret);
    uint32_t sum = run();
    uint32_t c1 = read_csr(mcycle), i1 = read_csr(minstret);
    uint32_t lo = MTIMECMP_LO, hi = MTIMECMP_HI;
    MTIMECMP_LO = 0xffffffffu;
    MTIMECMP_HI = 0xffffffffu;
    if (sum != RESULT || (lo ^ hi) != RESULT) {
        printf("wrong result %x, or the device has %x %x\n", (unsigned)sum, (unsigned)lo, (unsigned)hi);
        return 1;
    }
    printf("BENCH cycles=%u instret=%u\n", (unsigned)(c1 - c0), (unsigned)(i1 - i0));
    return 0;
#endif
}
