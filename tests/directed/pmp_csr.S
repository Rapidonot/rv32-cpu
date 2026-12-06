// EXPECT: PASS
// The PMP registers themselves: what can be written, what reads back, and
// what locking freezes. Four entries are implemented; the rest read zero.
// Any trap fails this test.
#include "directed.h"

#define CHECK(csr, value)  csrr t3, csr; li t4, value; bne t3, t4, bad

TEST_BEGIN
        li t0, 0xdeadbeef
        csrw pmpaddr1, t0
        CHECK(pmpaddr1, 0xdeadbeef)
        csrw pmpaddr4, t0               // not implemented
        CHECK(pmpaddr4, 0)
        csrw pmpaddr15, t0
        CHECK(pmpaddr15, 0)
        li t0, -1
        csrw pmpcfg1, t0                // entries 4-7: not implemented
        CHECK(pmpcfg1, 0)
        csrw pmpcfg3, t0
        CHECK(pmpcfg3, 0)

        li t0, 0x7a00                   // entry 1: bits 6:5, NAPOT, W without R
        csrw pmpcfg0, t0
        CHECK(pmpcfg0, 0x1800)          // bits 6:5 read 0, W dropped
        li t0, 0x1f00                   // NAPOT, X W R
        csrw pmpcfg0, t0
        CHECK(pmpcfg0, 0x1f00)
        csrw pmpcfg0, x0
        CHECK(pmpcfg0, 0)

        // Lock entry 2 as TOR. Its range, from pmpaddr1 (0xdeadbeef) to
        // pmpaddr2 (0), is empty, so it restricts nothing.
        li t0, 0x890000                 // L, TOR, R
        csrw pmpcfg0, t0
        CHECK(pmpcfg0, 0x890000)
        csrw pmpcfg0, x0                // a locked entry cannot be changed
        CHECK(pmpcfg0, 0x890000)
        li t0, 0x12345678
        csrw pmpaddr2, t0               // nor can its address
        CHECK(pmpaddr2, 0)
        csrw pmpaddr1, t0               // nor the address below a locked TOR entry
        CHECK(pmpaddr1, 0xdeadbeef)
        csrw pmpaddr0, t0               // entry 0 is free
        CHECK(pmpaddr0, 0x12345678)
        csrw pmpaddr3, t0               // so is entry 3
        CHECK(pmpaddr3, 0x12345678)
        li t0, 0x1b001f1f               // entries 0, 1 and 3 are still writable
        csrw pmpcfg0, t0
        CHECK(pmpcfg0, 0x1b891f1f)
        li t0, 0x1f1f
        csrc pmpcfg0, t0
        CHECK(pmpcfg0, 0x1b890000)

        // Lock entry 1 as NA4 (one word far outside the address space).
        // That freezes pmpaddr1 for a second reason, but not pmpaddr0:
        // only a TOR entry locks the address below it.
        li t0, 0x9000                   // L, NA4, no permissions
        csrs pmpcfg0, t0
        CHECK(pmpcfg0, 0x1b899000)
        li t0, 0x0badf00d
        csrw pmpaddr0, t0
        CHECK(pmpaddr0, 0x0badf00d)
        csrw pmpaddr1, t0
        CHECK(pmpaddr1, 0xdeadbeef)
        PASS_END
bad:    FAIL_END
TEST_DATA
