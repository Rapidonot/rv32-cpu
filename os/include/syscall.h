/* syscall.h - the system calls, shared by the kernel and user programs.
 *
 * A call is ECALL from user mode with the number in a7 and up to three
 * arguments in a0-a2; the result comes back in a0, -1 for any failure.
 * docs/OS.md describes each call. */
#ifndef OS_SYSCALL_H
#define OS_SYSCALL_H

#define SYS_exit      1
#define SYS_fork      2
#define SYS_wait      3
#define SYS_exec      4
#define SYS_getpid    5
#define SYS_read      6
#define SYS_write     7
#define SYS_close     8
#define SYS_pipe      9
#define SYS_dup      10
#define SYS_kill     11
#define SYS_sbrk     12
#define SYS_sleep    13
#define SYS_yield    14
#define SYS_uptime   15
#define SYS_open     16
#define SYS_getppid  17
#define SYS_freemem  18
#define SYS_lseek    19
#define SYS_fstat    20
#define SYS_stat     21
#define SYS_mkdir    22
#define SYS_unlink   23
#define SYS_link     24
#define SYS_chdir    25
#define SYS_COUNT    26

/* wait(): options */
#define WNOHANG 1

/* The status wait() stores: the low seven bits are the signal that killed
 * the process, or zero, and then bits 15:8 are what it passed to exit(). */
#define WIFEXITED(s)   (((s) & 0x7f) == 0)
#define WEXITSTATUS(s) (((s) >> 8) & 0xff)
#define WIFSIGNALED(s) (((s) & 0x7f) != 0)
#define WTERMSIG(s)    ((s) & 0x7f)

/* Signals. There are no handlers yet: every signal ends the process. The
 * kernel sends SIGILL, SIGTRAP, SIGBUS, SIGSEGV and SIGPIPE itself. */
#define SIGINT   2
#define SIGILL   4
#define SIGTRAP  5
#define SIGBUS   7
#define SIGKILL  9
#define SIGSEGV 11
#define SIGPIPE 13
#define SIGTERM 15
#define NSIG    32

/* open(): flags */
#define O_RDONLY 0
#define O_WRONLY 1
#define O_RDWR   2
#define O_CREAT  0x100      /* make the file if it is not there */
#define O_TRUNC  0x200      /* empty it */
#define O_APPEND 0x400      /* every write goes to the end */

/* lseek(): whence */
#define SEEK_SET 0
#define SEEK_CUR 1
#define SEEK_END 2

#endif
