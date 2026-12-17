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
#define SYS_setpgid  26
#define SYS_consctl  27
#define SYS_sigign   28
#define SYS_procinfo 29
#define SYS_killpg   30
#define SYS_fbmap    31
#define SYS_gpu      32
#define SYS_npu      33
#define SYS_cpu      34
#define SYS_COUNT    35

/* wait(): options */
#define WNOHANG 1

/* The status wait() stores: the low seven bits are the signal that killed
 * the process, or zero, and then bits 15:8 are what it passed to exit(). */
#define WIFEXITED(s)   (((s) & 0x7f) == 0)
#define WEXITSTATUS(s) (((s) >> 8) & 0xff)
#define WIFSIGNALED(s) (((s) & 0x7f) != 0)
#define WTERMSIG(s)    ((s) & 0x7f)

/* Signals. There are no handlers: a signal ends the process, unless it is
 * SIGINT or SIGTERM and the process has asked not to get it (sigign). The
 * kernel sends SIGILL, SIGTRAP, SIGBUS, SIGSEGV and SIGPIPE itself, and
 * SIGINT to the console's foreground process group on control-C. */
#define SIGINT   2
#define SIGILL   4
#define SIGTRAP  5
#define SIGBUS   7
#define SIGKILL  9
#define SIGSEGV 11
#define SIGPIPE 13
#define SIGTERM 15
#define NSIG    32
#define SIG_IGNORABLE ((1u << SIGINT) | (1u << SIGTERM))

/* consctl(op, arg): the console as a terminal. */
#define CONS_GETMODE 0      /* returns the mode */
#define CONS_SETMODE 1      /* arg: the mode; input not yet read is thrown away */
#define CONS_SETFG   2      /* arg: the process group that control-C goes to (0: nobody) */
#define CONS_GETFG   3
#define CONS_INTR    5      /* 1 if control-C was typed since this was last asked */
#define CONS_ISATTY  4      /* arg: a file descriptor; 1 if it is the console */
#define CONS_FB      6      /* arg 1: draw the console on the framebuffer too, starting with an
                               empty screen; 0: stop; 2: only ask. Returns what it was (0 or 1),
                               -1 if the machine has no video device */
#define CONS_SIZE    7      /* returns lines << 8 | columns: 24 x 80, or the framebuffer's 20 x 40 */
#define CONS_AVAIL   8      /* arg 0: how many bytes a read of the console would get now without
                               waiting (0: none; in raw mode every byte typed and not yet read,
                               otherwise only whole lines). -1 for any other arg */
#define CONS_RAW     1      /* mode bit: every byte reaches the reader at once, no echo, no editing */

/* fbmap(): the video device (docs/SOC.md) in the caller's address space.
 * Returns FB_UVA, or -1 without the device: the pixels are the words from
 * FB_UVA, the registers and the palette the words from FB_UVA + 0x20000.
 * exec takes it away again; a child made by fork has it too. */
#define FB_UVA   0x78000000u
#define FB_UREG  (FB_UVA + 0x20000u)

/* gpu(list, nwords): have the GPU (docs/GPU.md) draw a command list of at
 * most nwords words (and at most GPU_MAX_WORDS), up to its END or its
 * last word. The addresses in it are the caller's own: the kernel checks
 * and translates them (docs/OS.md, "The GPU"). A BLIT's picture may be
 * anywhere in the caller's memory; a texture must lie within one page of
 * 4096 bytes. Returns when everything is drawn, with the number of pixels
 * written; -1 without the GPU, or for a list that is refused or fails.
 * TRI_VERTS and TRI_PERSP (GPU v2) are passed on likewise where the
 * machine's GPU has them; where it is G1, a list with one is refused with
 * -2 and nothing of what stood just before it is drawn (send a triangle
 * without area alone to find out). */
#define GPU_MAX_WORDS 65536u

/* npu(cmds, n): have the neural engine (docs/NPU.md) carry out n commands,
 * in order, with nothing else using it in between. A copy (NPU_LOAD_W,
 * _A, _O: memory to the engine; NPU_STORE_A, _O: the engine to memory)
 * moves len words of the caller's memory at addr (a multiple of 4) to or
 * from the element laddr of that memory of the engine; NPU_MATMUL is the
 * engine's product, its fields the engine's registers of the same names.
 * The engine's memories belong to no process (docs/OS.md, "The neural
 * engine"). Returns n; -1 without the engine, for more than NPU_MAX_CMDS
 * commands, or at the first command that is refused (an address that is
 * not the caller's, a len above NPU_MAX_WORDS, nt above NPU_MAX_TILES, k
 * above NPU_MAX_K, an unknown cmd, or the command with which the list
 * would take the engine more than NPU_MAX_COST clock cycles: tiles *
 * (k + 27) for a product, 5 for a word copied), the commands before it
 * done. */
struct npu_cmd {
    uint32_t cmd;
    uint32_t addr, laddr, len;                          /* copies */
    uint32_t abase, wbase, k, obase, flags, nt, bbase;  /* NPU_MATMUL */
};
#define NPU_LOAD_W   1u
#define NPU_LOAD_A   2u
#define NPU_LOAD_O   3u
#define NPU_STORE_A  4u
#define NPU_STORE_O  5u
#define NPU_MATMUL   6u
#define NPU_RELU     1u         /* flags */
#define NPU_RAW      2u
#define NPU_BIAS     4u
#define NPU_SHIFT(s) ((uint32_t)(s) << 8)
#define NPU_MAX_CMDS  64u
#define NPU_MAX_WORDS 4096u
#define NPU_MAX_TILES 64u
#define NPU_MAX_K     2048u
#define NPU_MAX_COST  200000u   /* the engine's clock cycles for a whole list */

/* procinfo(slot, &info): one entry of the process table, for ps. Returns
 * -1 past the end of the table, 0 for a free slot, 1 with info filled in. */
struct procinfo {
    int  pid, ppid, pgid;
    int  state;             /* 1 runnable, 2 running, 3 sleeping, 4 zombie */
    int  pages;             /* of memory of its own or shared */
    char name[16];
    /* In a machine with fast cores and small ones (0 otherwise, but for
     * ticks_small, which then counts them all): */
    int  busy;              /* the kernel holds it for a process that computes: one for a fast core */
    unsigned ticks_fast, ticks_small;   /* timer ticks that ended a turn of its, by the kind of core */
};

/* cpu(op, a, b): the machine's processors (docs/MP.md, "Fast cores and
 * small cores"; os/bin/pe.c).
 * cpu(CPU_INFO, n, info): all of them at one moment, into info[0] to
 * info[n-1] (n at most CPU_MAX; fewer are written if the machine has
 * fewer); returns how many the machine has.
 * cpu(CPU_KINDS, on, 0): in a machine with fast cores and small ones, the
 * scheduler heeds the kinds (on = 1, as it does from the start) or takes
 * every core for the same (on = 0, the scheduler of a machine of one
 * kind); returns what it was. The kernel goes on counting each process's
 * ticks by the kind of core either way. -1 in a machine of one kind, and
 * for any other value of on. */
#define CPU_INFO  0
#define CPU_KINDS 1
#define CPU_MAX   8
struct cpuinfo {
    int fast;               /* a fast core, in a machine with two kinds; 0 otherwise */
    int pid;                /* the process running on it now; 0 if none */
    int heeded;             /* the scheduler heeds the kinds (the same for every hart) */
};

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
