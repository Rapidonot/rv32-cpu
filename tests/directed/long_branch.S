// EXPECT: PASS
// Branches whose offsets use the upper immediate bits: forward and backward
// by more than 2 KiB (offset bit 11 differs from the sign) and close to the
// +-4 KiB limit.
#include "directed.h"
TEST_BEGIN
        li t0, 1
        j start
back1:  addi t0, t0, 0x10               // 3rd
        bne t0, x0, fwd2                // forward 2 KiB + a bit
        FAIL_END
        .skip 2048
back2:  addi t0, t0, 0x100              // 5th
        beq x0, x0, done
        FAIL_END
start:  addi t0, t0, 2                  // 1st
        bge t0, x0, fwd1                // forward just under 4 KiB
        FAIL_END
        .skip 2048
fwd2:   addi t0, t0, 0x20               // 4th
        bltu x0, t0, back2              // backward more than 2 KiB
        FAIL_END
        .skip 1900
fwd1:   addi t0, t0, 4                  // 2nd
        blt x0, t0, back1               // backward just under 4 KiB
        FAIL_END
done:   li t1, 0x137
        bne t0, t1, bad
        PASS_END
bad:    FAIL_END
TEST_DATA
