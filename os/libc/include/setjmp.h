#ifndef _SETJMP_H
#define _SETJMP_H
typedef unsigned long jmp_buf[14];      /* ra, sp, s0-s11 */
int  setjmp(jmp_buf env);
void longjmp(jmp_buf env, int val) __attribute__((noreturn));
#endif
