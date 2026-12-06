# void jump_to(uint32_t addr): jump to addr as if calling a function there.
# The return address is left in jump_resume first, so that a trap handler
# can come back to the caller if the jump ends in an instruction fault.
        .text
        .globl jump_to
jump_to:
        la t0, jump_resume
        sw ra, 0(t0)
        jr a0

        .data
        .globl jump_resume
jump_resume:
        .word 0
