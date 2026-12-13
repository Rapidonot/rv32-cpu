/* sbi.h - what the kernel may ask of the machine-mode firmware (os/fw).
 *
 * The calling convention and the function numbers are those of the RISC-V
 * SBI's legacy extensions: ECALL from supervisor mode with the function in
 * a7 and arguments in a0, a1; the result comes back in a0. */
#ifndef OS_SBI_H
#define OS_SBI_H

#define SBI_SET_TIMER   0   /* a0, a1 = low, high word of the mtime value at which
                               the next supervisor timer interrupt is due; clears
                               the pending one */
#define SBI_PUTCHAR     1   /* a0 = byte to send on the console; waits for room */
#define SBI_GETCHAR     2   /* returns a received byte, or -1 if there is none */
#define SBI_SHUTDOWN    8   /* stops the machine; does not return */

/* Two of this firmware's own, for a machine with several harts (they are
 * not the SBI's: its legacy IPI call takes a mask through a pointer). */
#define SBI_HART_START  16  /* a0 = hart, a1 = address: that hart, which has waited
                               in the firmware since reset, starts there in
                               supervisor mode, paging and interrupts off, a0 =
                               its number. 0, or -1 if it was started before or
                               the number is not one the firmware has room for */
#define SBI_IPI         17  /* a0 = hart: a supervisor software interrupt for it */

#endif
