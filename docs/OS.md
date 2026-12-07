# The operating system

`os/` holds a small Unix-like system for the SoC: a machine-mode firmware, a
kernel that runs in supervisor mode with paging, and user programs. It needs
the core built with `SUPERVISOR=1` (`docs/ARCHITECTURE.md`, "Privilege modes
and paging") and more RAM than the Tang Nano 9K's block RAM: it is a
simulation target for now (roadmap S7 is the board).

State: roadmap S1, the kernel. There is no filesystem yet (S2) and no shell
(S3): programs are built into the kernel image and the first process is
whatever the image was built with, at present the kernel's test suite.

```
make os-check        # build, boot on the reference model and on the RTL, compare the output
make os-mutants      # 33 deliberate kernel bugs, each must make the tests fail
scripts/run_os.py -v # boot on the reference model and show the console
```

## The three kinds of program

| | where | mode | built as |
|---|---|---|---|
| firmware | `os/fw` | machine | first 16 KiB of RAM, from `0x8000_0000` |
| kernel | `os/kernel` | supervisor | from `0x8000_4000`, at its physical addresses |
| user programs | `os/user` | user | ELF files linked at `0x0001_0000`, built into the kernel image |

`scripts/run_os.py` builds all three and writes one memory image,
`build/os/<init>/os.hex`.

### Firmware

The only code in machine mode. It exists because the SoC's timer and UART
raise machine interrupts and nothing else: the firmware takes them and
raises the supervisor's instead (`mip.STIP`, `mip.SEIP`). It offers the
kernel four calls, with the numbers and conventions of the RISC-V SBI's
legacy extensions (`os/include/sbi.h`): set the timer, put a character, get
a character, shut down. PMP closes the firmware's 16 KiB to everything
below machine mode. Shutting down sends the byte 0x04 on the UART, which is
how the testbenches know a run has ended.

### Kernel

One processor; the kernel is not interrupted while it works for a process
(interrupts are off from trap entry to the return to user mode), so it has
no locks. What it does:

- **Address spaces** (`vm.c`). Each process has its own Sv32 page table. The
  kernel is mapped in the upper half of every one of them, with megapages
  that user mode cannot touch, so a trap needs no switch. User memory:

  | | |
  |---|---|
  | `0x0000_0000` | never mapped: the first 64 KiB, so null pointers fault |
  | `0x0001_0000` | the program: code (read, execute), constants (read), data (read, write) |
  | after it | the heap, up to the break (`sbrk`); pages appear when touched |
  | below `0x7fff_f000` | the stack, at most 256 KiB; pages appear when touched |
  | `0x8000_0000` | the kernel |

  `fork` copies nothing: both processes share every page read-only and a
  write to one copies it then (copy-on-write, with a reference count per
  page in `kalloc.c`).
- **Processes** (`proc.c`): at most 32, round-robin, a time slice of
  100,000 clock cycles (the timer interrupt, taken in user mode, ends in
  `yield`). `fork`, `exec`, `exit`, `wait`, `kill`. A process whose parent
  is gone belongs to process 1.
- **Signals**: `kill(pid, sig)` exists and every signal ends the process;
  there are no handlers yet. The kernel sends them itself for what a
  program does wrong: SIGSEGV (a page fault the address space does not
  explain), SIGILL, SIGTRAP (`ebreak`), SIGBUS, SIGPIPE; and SIGKILL to a
  process that needs a page when none is free.
- **Files** (`file.c`): file descriptors, 16 per process, shared across
  `fork` and `dup`. Two kinds of file exist: the console and pipes.
- **Console** (`console.c`): input is collected into lines with echo and
  backspace; control-D ends a line, and on an empty line means end of file.
- **User pointers are never dereferenced.** A system call reaches user
  memory only through `copyin`, `copyout`, `copyinstr` and `uva2ka`, which
  walk the caller's page table and check what the hardware would check.

Two properties of this core shape the code (they are in
`docs/ARCHITECTURE.md`): it never sets the accessed and dirty bits, so the
kernel creates every entry with both set; and its TLB has to be told about
every change to a page table (`sfence.vma`).

### System calls

`ecall` with the number in `a7` and arguments in `a0`-`a2`; the result is in
`a0`, and -1 means failure (`os/include/syscall.h`, `os/user/ulib.h`).

| call | |
|---|---|
| `exit(status)` | ends the process; the low 8 bits of `status` reach the parent |
| `fork()` | 0 in the child, the child's pid in the parent; fails when the process table is full or fewer than 16 pages are free |
| `wait(pid, &status, options)` | waits for the child `pid`, or any child if -1; returns its pid. `WNOHANG`: 0 at once if none has ended. `status`: bits 6:0 the signal that killed it, else bits 15:8 its exit status |
| `exec(path, argv)` | replaces the program; only the last component of `path` is used until there is a filesystem. At most 32 arguments, which must fit in one page with their pointers |
| `getpid()`, `getppid()` | |
| `read(fd, buf, n)`, `write(fd, buf, n)`, `close(fd)`, `dup(fd)` | a pipe's `read` waits for data and returns what there is; `write` waits until everything is written |
| `pipe(fds)` | a pipe of 2,048 bytes; `fds[0]` reads, `fds[1]` writes |
| `kill(pid, sig)` | `sig` 0 only tests whether the process exists |
| `sbrk(incr)` | moves the end of the heap, returns the old end |
| `sleep(ticks)`, `uptime()`, `yield()` | a tick is 100,000 clock cycles |
| `open(path, flags)` | only `/dev/console` until there is a filesystem |
| `freemem()` | free pages of memory; the tests use it to find leaks |

## Tests

`os/user/ktest.c` runs as the first process. It has 20 tests, each in a
process of its own; after each one the number of free pages must be what it
was before. The first half exercises every system call. The second half
does what a program must not be able to do: 30 forbidden actions (reading
and writing address 0, the kernel, the firmware, the devices; jumping into
the kernel; writing its own code; executing data and the stack; privileged
instructions) that must each end the process with the right signal; system
calls given pointers to kernel memory, device registers, unmapped and
read-only memory; a program that takes all memory; one that forks until it
cannot. The console output must equal `os/tests/ktest.expected`.

`make os-check` runs that suite on the reference model (`ref/rv32_ref.c`
with `+soc=1`, which models the SoC's timer, UART and GPIO) and on the RTL
of the whole SoC. The output is the same text on both; the time it takes is
not comparable (the model counts instructions).

`make os-mutants` proves the suite can fail: each of the 33 bugs in
`tests/os_mutants.txt`, in the kernel and the firmware, must change the
output. It runs on the reference model only.

## What is not there

No filesystem, no shell, no signal handlers, no job control, no `mmap`, no
floating point, one processor. Kernel stacks have no guard page. The
kernel's own code and data are writable by the kernel (one megapage). The
console sends each character through the firmware, which waits for the
UART's transmitter with interrupts off. None of it has run on hardware.
