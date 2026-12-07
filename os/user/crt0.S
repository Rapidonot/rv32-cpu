# crt0.S - where a user program starts: the kernel has put argc in a0,
# argv in a1 and envp in a2 (os/kernel/exec.c). Call main and exit with its result.
        .section .text.start
        .globl _start
_start:
        call main
        call exit
1:      j 1b
