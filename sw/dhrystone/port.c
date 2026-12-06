/* port.c - what the vendored Dhrystone (third_party/riscv-tests/benchmarks/
 * dhrystone, unmodified) needs around it on this SoC.
 *
 * The benchmark times itself with mcycle. In addition setStats(), which it
 * calls immediately inside the timed region at both ends, records mcycle and
 * minstret here, so that exact cycle and instruction counts can be printed
 * without rounding. scripts/bench.py computes the score from those. */
#include <stdarg.h>
#include "soc.h"

static uint32_t cycles0, instret0;

void setStats(int enable) {
    uint32_t c = read_csr(mcycle), i = read_csr(minstret);
    if (enable) {
        cycles0 = c;
        instret0 = i;
    } else {
        /* Printed after the timed region has ended. */
        printf("BENCH cycles=%u instret=%u\n", c - cycles0, i - instret0);
    }
}

/* The benchmark's own listing of its final values, each next to what it
 * "should be". The vendored dhrystone.c defines debug_printf as an empty
 * function, so nothing would be shown; the program is linked with
 * --wrap=debug_printf, which sends the calls here instead, and the listing
 * is compared with expected.txt. The benchmark source stays unmodified. */
void __wrap_debug_printf(const char *fmt, ...) {
    va_list ap;
    va_start(ap, fmt);
    vprintf(fmt, ap);
    va_end(ap);
}
