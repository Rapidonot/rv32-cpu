// EXPECT: PASS
// With mtvec in vectored mode, exceptions still enter at the base address
// (only interrupts are vectored).
#define EXPECT_CAUSE 11
#include "directed.h"
TEST_BEGIN
        csrr t0, mtvec
        ori t0, t0, 1
        csrw mtvec, t0
fault:  ecall
        FAIL_END
TEST_DATA
