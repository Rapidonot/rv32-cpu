/* port.c - runs one of the small benchmarks in third_party/riscv-tests/
 * benchmarks (unmodified) on this SoC. Each of them calls setStats(1) and
 * setStats(0) around the code it measures and returns the result of its own
 * verification from main (0: correct), which becomes the exit code that
 * expected.txt requires to be 0. */
#include "soc.h"

static uint32_t cycles0, instret0;

void setStats(int enable) {
    uint32_t c = read_csr(mcycle), i = read_csr(minstret);
    if (enable) {
        cycles0 = c;
        instret0 = i;
    } else {
        printf("BENCH cycles=%u instret=%u\n", c - cycles0, i - instret0);
    }
}
