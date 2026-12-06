/* util.h - stands in for third_party/riscv-tests/benchmarks/common/util.h,
 * which belongs to that suite's own runtime (HTIF system calls). Dhrystone
 * needs only these from it. */
#ifndef DHRY_UTIL_H
#define DHRY_UTIL_H
#include "soc.h"
void setStats(int enable);      /* port.c: called just inside the timed region */
#endif
