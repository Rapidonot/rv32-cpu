# The operating system

`os/` holds a small Unix-like system for the SoC: a machine-mode firmware, a
kernel that runs in supervisor mode with paging, and user programs. It needs
the core built with `SUPERVISOR=1` (`docs/ARCHITECTURE.md`, "Privilege modes
and paging") and more RAM than the Tang Nano 9K's block RAM: it is a
simulation target for now (roadmap S7 is the board).

State: roadmap S5 in progress. There is a kernel (S1), a filesystem on a
simulated disk (S2), a userland (S3): a C library, a shell with pipes,
redirection, scripts and jobs, the usual small tools, and a full-screen
editor; Lua (S4); and the console drawn on the framebuffer, with the video
device available to programs, and a game that uses it (S5).

```
make os-check        # kernel tests, filesystem tests, sessions: on the reference model and on the RTL
make os-test         # only the sessions at the shell
make gfx-test        # the console on the framebuffer and programs that draw: pictures compared
make lua-test        # Lua's own test suite and sessions with Lua, inside the system
make os-mutants      # 325 deliberate bugs, each must make those tests fail
scripts/run_os.py -v # boot the kernel's test suite on the reference model and show the console
scripts/os_session.py -v --only shell   # boot the system, type a session at its shell, show the console
```

There is no way yet to sit at it oneself: the simulators take what is
typed from a file. That is roadmap S6 (the reference model in a web page).

## The three kinds of program

| | where | mode | built as |
|---|---|---|---|
| firmware | `os/fw` | machine | first 16 KiB of RAM, from `0x8000_0000` |
| kernel | `os/kernel` | supervisor | from `0x8000_4000`, at its physical addresses |
| the kernel's test programs, and `init` | `os/user` | user | ELF files linked at `0x0001_0000`, with the small `ulib.c`, built into the kernel image |
| the userland | `os/bin`, `os/libc` | user | ELF files linked with the C library; on the disk, in `/bin` |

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
- **Signals**: a signal ends the process; there are no handlers. The
  kernel sends them itself for what a program does wrong: SIGSEGV (a page
  fault the address space does not explain), SIGILL, SIGTRAP (`ebreak`),
  SIGBUS, SIGPIPE; SIGKILL to a process that needs a page when none is
  free; and SIGINT for control-C. A process can refuse SIGINT and SIGTERM
  (`sigign`; a shell does, and its children inherit the refusal until they
  undo it) and nothing else.
- **Process groups**: every process is in one (`setpgid`; a child is born
  into its parent's), `killpg` signals a whole group, and the console
  knows which group is in front. That is all a shell needs for jobs.
- **Files** (`file.c`): file descriptors, 16 per process, shared across
  `fork` and `dup`. Three kinds of file exist: the console, pipes, and
  files and directories of the filesystem (below).
- **Console** (`console.c`): input is collected into lines with echo and
  backspace; control-D ends a line, and on an empty line means end of
  file. Control-C drops the line being typed, sends SIGINT to the group in
  front, and gives whoever reads next an empty line (so that a shell,
  which refuses the signal, prints its prompt again). In **raw mode**
  (`consctl`) none of that happens: every byte reaches the reader at
  once and nothing is echoed, which is what the editor needs. Changing the
  mode throws away input not yet read.
- **User pointers are never dereferenced.** A system call reaches user
  memory only through `copyin`, `copyout`, `copyinstr` and `uva2ka`, which
  walk the caller's page table and check what the hardware would check.

Two properties of this core shape the code (they are in
`docs/ARCHITECTURE.md`): it never sets the accessed and dirty bits, so the
kernel creates every entry with both set; and its TLB has to be told about
every change to a page table (`sfence.vma`).

### Filesystem

`os/kernel/fs.c`, with the disk's layout in `os/include/fs.h`; the disk
itself is the device of `docs/SOC.md`, "Disk": memory that keeps its
contents. Blocks are 1 KiB:

| block | |
|---|---|
| 0 | the superblock: sizes and where the parts start |
| 1 ... | the log: a header block, then room for the blocks of one change |
| then | the inodes, 16 to a block (64 bytes each); inode 1 is the root directory |
| then | the bitmap: a bit per block of the disk, set if it is in use |
| then | data |

An inode has a type (file, directory, device), a count of the names it
has, a size, and the numbers of its blocks: 12 directly, 256 more through
one block of numbers, and 65,536 more through a block of such blocks
(64 MiB at most). A directory is a file of 32-byte entries, an inode
number and a name of up to 28 characters; `.` and `..` are entries like
any other. A file may have several names (`link`), and none: a file that
is removed while it is open lives until it is closed.

**Every change is all or nothing.** A system call that changes the disk
collects the blocks it changes in memory (`begin_op` ... `end_op`); then
`end_op` writes them to the log, then the log's header, which names them
and carries a checksum over the names and the blocks, then the blocks to
their own places, then clears the header. If the power goes at any point,
the next start (`log_recover`) finds either no complete header, in which
case nothing outside the log was touched and the change never happened,
or a complete one, in which case it writes the logged blocks to their
places again and the change has happened. A `write` larger than 32 KiB is
several such changes, so after a power loss a file ends at one of those
boundaries. After recovery the kernel frees the files that were open
without a name when the machine stopped (`free_nameless`): nobody can
reach them any more.

There is a cache of 64 blocks and a table of 64 inodes in use. Nothing in
the filesystem ever waits (the disk is memory), so, the kernel not being
interrupted, it needs no locks; a disk one has to wait for (an SD card,
S7) will need them.

`exec` loads programs from the disk; if the path names no file there, the
programs built into the kernel image are tried by the path's last
component, which is how the first process starts and how a machine
without a disk works at all. Each process has a current directory.

On the host, `scripts/osfs.py` makes a disk image (`mkfs`), lists and
reads one (`ls`, `cat`), and checks one (`fsck`): it first does what the
kernel does at start (finish or forget the log's entry, free nameless
files) and reports those as repairs, then requires that every block is
used by exactly one thing and marked so in the bitmap, every free block
is not, every inode in use has as many names as it says, and every
directory has its `.` and `..`. Anything else is a problem it does not
repair.

### System calls

`ecall` with the number in `a7` and arguments in `a0`-`a2`; the result is in
`a0`, and -1 means failure (`os/include/syscall.h`, `os/user/ulib.h`).

| call | |
|---|---|
| `exit(status)` | ends the process; the low 8 bits of `status` reach the parent |
| `fork()` | 0 in the child, the child's pid in the parent; fails when the process table is full or fewer than 16 pages are free |
| `wait(pid, &status, options)` | waits for the child `pid`, or any child if -1; returns its pid. `WNOHANG`: 0 at once if none has ended. `status`: bits 6:0 the signal that killed it, else bits 15:8 its exit status |
| `exec(path, argv, envp)` | replaces the program with the file `path`, or with the built-in program of that last component if there is no such file. `envp` is the environment, a second vector of strings like `argv`, or 0 for an empty one; the kernel only carries it. At most 32 arguments and 32 environment strings, which must all fit in one page with their pointers. The new program starts with `argc` in `a0`, `argv` in `a1` and `envp` in `a2`; `envp` follows `argv`'s closing null on the stack |
| `getpid()`, `getppid()` | |
| `read(fd, buf, n)`, `write(fd, buf, n)`, `close(fd)`, `dup(fd)` | a pipe's `read` waits for data and returns what there is; `write` waits until everything is written |
| `pipe(fds)` | a pipe of 2,048 bytes; `fds[0]` reads, `fds[1]` writes |
| `kill(pid, sig)` | `sig` 0 only tests whether the process exists |
| `sbrk(incr)` | moves the end of the heap, returns the old end |
| `sleep(ticks)`, `uptime()`, `yield()` | a tick is 100,000 clock cycles |
| `open(path, flags)` | `O_RDONLY`, `O_WRONLY`, `O_RDWR`, with `O_CREAT`, `O_TRUNC`, `O_APPEND`. A directory can be opened for reading only and reads as its entries. `/dev/console` is the console. A process can have 32 files open, the system 128. The empty path names nothing |
| `lseek(fd, offset, whence)` | files only; beyond the end is allowed, and a later write leaves a hole that reads as zeros |
| `stat(path, &st)`, `fstat(fd, &st)` | type, inode number, number of names, size |
| `mkdir(path)`, `chdir(path)` | |
| `link(old, new)`, `unlink(path)` | `unlink` also removes an empty directory that nobody is in |
| `freemem()` | free pages of memory; the tests use it to find leaks |
| `setpgid(pid, pgid)` | puts the caller (`pid` 0) or one of its children into group `pgid` (0: a group of its own, named after its pid) |
| `killpg(pgid, sig)` | `kill` for every process of a group; fails if nobody is in it |
| `sigign(mask)` | the signals the caller refuses from now on, a bit each; only SIGINT and SIGTERM can be; returns the old mask |
| `consctl(op, arg)` | the console as a terminal: `CONS_GETMODE`, `CONS_SETMODE` (0 or `CONS_RAW`), `CONS_SETFG` and `CONS_GETFG` (the group control-C goes to), `CONS_INTR` (was control-C typed since this was last asked: for a shell's own loops), `CONS_ISATTY` (is this file descriptor the console), `CONS_AVAIL` (how many bytes a read would get now without waiting, for a program that must not wait for a key; its argument must be 0, anything else is refused with -1) |
| `procinfo(slot, &info)` | one entry of the process table, for `ps`: pid, parent, group, state, pages, name |
| `cpu(op, a, b)` | the machine's processors (`docs/MP.md`, "Fast cores and small cores"): `CPU_INFO` copies out, for at most `a` of them at one moment, whether each is a fast core and the pid running on it, and returns how many there are; `CPU_KINDS` makes the scheduler heed the two kinds of core (`a` = 1) or not (0), returns what it was, and fails in a machine of one kind |
| `fbmap()` | the video device in the caller's address space: returns `FB_UVA` (`0x7800_0000`), where the pixels are, one word each; the registers and the palette are at `FB_UVA + 0x2_0000`, as in physical memory (`docs/SOC.md`). -1 on a machine without the device. A child made by `fork` has it too; `exec` takes it away |
| `gpu(list, nwords)` | the GPU draws a command list of the caller's (`docs/GPU.md`), up to its `END` or its last word; at most 65,536 words. Returns when everything is drawn, with the number of pixels written. -1 on a machine without the GPU, and for a list the kernel refuses ("The GPU" below); -2 for a list with a command of GPU v2 on a machine whose GPU is G1 |
| `npu(cmds, n)` | the neural engine carries out a list of at most 64 commands of the caller's (`docs/NPU.md`): copies between the caller's memory and the engine's memories, and products. Returns `n`; -1 on a machine without the engine and at the first command that is refused, the ones before it done ("The neural engine" below) |

`consctl` has two more operations for the screen: `CONS_FB` (1: draw the
console on the framebuffer too, from an empty screen; 0: stop; 2: ask;
returns what it was, -1 without the device) and `CONS_SIZE` (the console's
lines and columns: 24 x 80, or 20 x 40 while it is drawn on the
framebuffer).

## Userland

### The C library

`os/libc`: the standard headers (`stdio.h`, `stdlib.h`, `string.h`,
`ctype.h`, `unistd.h`, `fcntl.h`, `dirent.h`, `errno.h`, `setjmp.h`,
`assert.h`, `sys/stat.h`) and one source file, compiled with a section per
function so that a program carries only what it uses (`cat` is 17 KiB on
the disk, the shell 37). What is there: the system calls with their usual
names and a few that are built from others (`dup2`, `rename` as link and
unlink, `execvp`, `getcwd` by walking up through `..`, `isatty`);
strings and `ctype`; `malloc`, `free`, `realloc` (first fit, neighbours
joined); `stdio` with buffers (`stdout` is flushed at every newline,
`stderr` at once), `printf` with flags, width, precision and the length
modifiers but **without floating point**; `strtol`, `qsort`, `rand`;
`setjmp` and `longjmp`; `opendir` and `readdir`.

**For roadmap S4** (what Lua's source, compiled unchanged, asks of a C
library) it grew four more files' worth:

- **Doubles to text and back, exactly** (`os/libc/float.c`): `strtod`
  (decimal and hexadecimal) and `printf`'s `%e %f %g %a`, done with whole
  numbers on the bits, so every result is the correctly rounded one. The
  core has no floating-point unit: arithmetic on doubles is libgcc's
  routines, and these conversions do not even use those.
- **`math.h`** (`os/libc/math.c`): `fabs`, `floor`, `ceil`, `trunc`,
  `modf`, `frexp`, `ldexp`, `fmod` and `sqrt` exact or correctly rounded;
  `exp`, `log`, `log2`, `log10`, `pow`, `sin`, `cos`, `tan`, `atan`,
  `atan2`, `asin`, `acos` within 1 or 2 units in the last place of the
  host's library on the inputs `make fp-host` tries (see Tests).
- **An environment.** `exec` passes the caller's `environ`; `execve`,
  `getenv`, `setenv`, `unsetenv`.
- **`time.h` on a machine with no clock** (`os/libc/extra.c`): `time()` is
  seconds since power-on, taken as seconds after 1 January 1970, at 270
  ticks to the second (the board's 27 MHz); `clock`, `gmtime`, `localtime`
  (one time zone), `mktime`, `strftime` with every C99 conversion.
- **The rest** (`extra.c`, `libc.c`): one locale; `signal()`, which can
  refuse SIGINT and SIGTERM and take them back but never calls a handler;
  `system()` through the shell; `tmpfile`, `tmpnam`; `freopen`,
  `setvbuf`; streams open for reading and writing at once; an error flag
  and `errno` (`EBADF`, `EIO`) when a stream is used the wrong way.

What is not: `scanf`, wide characters, signal handlers that run, a clock
that knows the date, more than one locale, `long double` conversions,
`errno` values worth the name from the kernel (it says only "failed"; the
library tells apart the few cases it can). A program may have 32 streams
open (the kernel's 32 descriptors, three of them taken).

### The shell

`os/bin/sh.c`; `help` at its prompt prints a summary.

| | |
|---|---|
| pipelines and lists | `a \| b`, `a ; b`, `a && b`, `a \|\| b`, `a &` |
| redirection | `< file`, `> file`, `>> file`, `2> file`, `2>&1` |
| quoting | `'as it is'`, `"with $NAME and $(command)"`, `\x` |
| variables | `NAME=value`, `$NAME`, `${NAME}`, `$?`, `$$`, `$!`, `$#`, `$0` to `$9`, `$*`, `"$@"` |
| environment | `export NAME`, `export NAME=value`, `export` alone to list: an exported variable is in the environment of every program started afterwards and follows the variable's changes; `unset` takes it out. A shell exports what it was itself given. The first shell is given nothing and sets and exports `PATH=/bin` |
| substitution | `$(command)`, `$((1 + 2 * N))` with `+ - * / %`, comparisons and parentheses |
| patterns | `*`, `?`, `[a-z]`, `[!x]` in any part of a path; names with a dot in front only if the pattern has it |
| control | `if`/`then`/`elif`/`else`/`fi`, `while`/`do`/`done`, `for NAME in ...`, `break`, `continue` |
| built in | `cd`, `pwd`, `echo`, `exit`, `test` and `[`, `read`, `shift`, `unset`, `export`, `.`, `jobs`, `fg`, `wait`, `kill`, `true`, `false`, `:`, `help` |
| scripts | `sh FILE ARG...`, `sh -c 'COMMANDS'`, or by name: a file that is not a program is read as a script |

A command that is not complete (an open quote, `if` without `fi`) gets a
`> ` prompt for more. **Jobs:** each pipeline started at the console is a
process group of its own and the console is told which is in front, so
control-C ends that one and not the shell; `&` leaves a job behind, and
`jobs`, `fg %N`, `wait` and `kill %N` deal with those (`kill %N` lets
the job run and takes it in before the next prompt, so that its end is
reported there and not a command later, depending on the moment; the
`jobs` session types `kill %1; jobs` on one line, which shows it). A loop of the
shell's own (`while true; do :; done`) is stopped by control-C too: the
shell asks the console on its way round. A command ended by a signal is
reported (`Segmentation fault`) and its status is 128 plus the signal.

Not there: stopping a job and continuing it (control-Z, `bg`), functions,
`case`, here-documents, subshells in parentheses, redirection of a whole
`if` or loop, an assignment in front of a command that lasts only for
that command (`NAME=value command` sets the shell's variable, as
`NAME=value; command` would), line editing beyond backspace, history.
Programs are looked for along `$PATH`.

### The tools

`as` (an assembler and linker for what rcc writes, so that C can be compiled inside the system when
`/bin/rcc` and the library's file are on the disk: `docs/CC.md`, "Inside the system"),
`cat`, `cmp`, `cp`, `echo`, `env` (prints the environment), `free`, `grep` (`-n -v -i -c`; patterns with
`.`, `*`, `^`, `$`, `[...]`, `\x`), `head`, `hexdump`, `kill`, `ln`, `ls`
(`-l -a`), `mkdir` (`-p`), `mv`, `pe` (what runs on each core while a mixed
workload runs, with the scheduler blind to fast and small cores and then
aware of them: `docs/MP.md`), `ps`, `rm` (`-r -f`), `rmdir`, `sleep`
(in ticks of 100,000 clock cycles: the system has no clock that knows
seconds), `sort` (`-r -n -u`), `tail`, `tee`, `touch`, `wc` (`-l -w -c`).
`mv` moves files only: the filesystem cannot give a directory a second
name. Each prints a usage line when called wrongly. For the screen:
`fbcon` (the console on the framebuffer, on and off), `lamps` (the game),
`racer3d` (the racer, on a machine with GPU v2)
and `fbtest` (the tests' program for the video device); see "Graphics".

### The editor

`edit [-s ROWSxCOLS] FILE` (`os/bin/edit.c`): a full-screen editor without
modes. What is typed goes into the text; arrows, Home, End, PgUp, PgDn
move; `^S` saves, `^Q` leaves (and asks once if the text was changed),
`^W` finds, `^G` goes to a line, `^K` cuts a line and `^U` pastes it,
`^L` draws the screen again. It assumes a terminal of 24 lines by 80
(`-s` for another size; there is no way to ask the terminal) that
understands cursor positioning, erase to end of line and reverse video.
After each key it sends only the lines of the screen that changed. Saving
writes a new file and then gives it the old one's name. A key that means
nothing rings the bell.

### How the system starts

The kernel starts `init` (`os/user/init.c`, built into the kernel image):
it runs `/etc/rc` through the shell if there is one, then a shell on the
console, and takes in the processes that lose their parents. When that
shell ends, init ends, and the kernel shuts the machine down. If the disk
has a file `/etc/fbcon`, init switches the framebuffer's terminal on before
anything else.

## Graphics

Roadmap S5: a terminal drawn in pixels, the video device for programs,
and a game.

![The console on the framebuffer](os-console.png)
![The editor on it](os-editor.png)
![The game](os-lamps.png)

The pictures are the reference model's framebuffer (160 x 120, enlarged
four times), written by `scripts/os_gfx.py --docs`; `make gfx-test` fails
if they are not what the tree draws. The RTL's video output gives the same
pixels for the sessions that run on it (below). None of it has been on a
monitor.

### The console on the screen

The SoC's video device is a framebuffer of 160 x 120 pixels of four bits
behind a palette (`docs/SOC.md`, "Video"). `os/kernel/fbcon.c` draws the
console on it: with the system's font (`os/include/font3x5.h`, 95
characters of 3 x 5 pixels in cells of 4 x 6, drawn for this project) that
is **20 lines of 40 characters**, light grey on black, the cursor a line
under its cell. It is small and the letters are crude; it is what fits the
board's framebuffer.

`fbcon on` and `fbcon off` at the shell switch it (and `/etc/fbcon`, see
above); `fbcon` alone says which it is. While it is on, everything the
console prints is drawn as well as sent to the UART; input still comes
from the UART. It understands what this system's programs send: printing
characters, newline, carriage return, backspace, tab (every eight
columns), and the editor's escape sequences (clear, cursor position, erase
to end of line, reverse video). A line longer than 40 characters continues
on the next; at the bottom the text scrolls. The kernel keeps the text, so
scrolling redraws only the cells that change, and **control-L** at the
console paints everything again, colours too, after a program that drew
on the screen and did not clean up. Control-L also sends a form feed on
the UART: the testbenches take that as "this picture is complete" and
record a frame, a real terminal ignores it. The editor asks the console
for its size (`CONS_SIZE`) and so fills the screen it is drawn on; its ^L
sends the form feed too, after it has drawn its screen again.

What it costs: a character is 24 pixel writes and moving the cursor 8.
Bytes arriving while the kernel draws wait in the firmware's buffer of 64;
a typist faster than the drawing for longer than that loses bytes. The
UART's own speed (a byte every 2,340 clock cycles) is slow enough for
ordinary lines, which is how the tests type; nothing here measures the
worst case, a full screen scrolling under fast input.

### Programs that draw

`fbmap()` gives a program the device itself (the table above). The
convention, which `os/bin/fbtest.c` follows: switch the console's drawing
off (`CONS_FB` 0, remembering what it was), set a palette, draw, and
switch it back on at the end, which clears the screen and restores the
console's colours. The pages are the device's and not memory: they are not
counted, not copied on a write after `fork`, and never freed. The last
page of pixels is not full (19,200 pixels are 18.75 pages); the rest of
it, and the addresses between the registers, are bus errors, which end
the program with a segmentation fault like any other wild access.

### The GPU

The simulated SoC has a GPU (`docs/GPU.md`; no board design has it). It
reads physical memory and checks nothing: a command list is wherever its
register points, and a `BLIT` or a textured triangle turns the bytes at
any address the list names into pixels, which every program can read back
through `fbmap()`. A program that could reach its registers could read
the kernel and every other process. So the registers are mapped for the
kernel only, and a program hands its list to the kernel with the system
call `gpu(list, nwords)`. The driver is `os/kernel/gpu.c` (250 lines).
What the GPU runs is a list the kernel writes:

- **Copied.** Each command is copied into a page of the kernel's before
  it is looked at, so what was checked is what is run.
- **`FILL` and `COPY`** name no memory and pass as they are.
- **`BLIT`.** The picture is in the caller's memory, at the caller's
  addresses, and its pages are not next to each other in physical memory.
  The kernel turns one `BLIT` into several: one for each run of whole
  rows that lie in one page, one for each part of a row that a page
  boundary cuts. Every piece's address is looked up in the caller's page
  table and must be memory the caller may read (`uva2ka`, as for every
  other system call; a page of the heap or the stack not touched yet is
  filled in). Only the bytes of pixels that reach the screen are asked
  for, as the GPU reads only those: a picture may hang over the right or
  the bottom edge without its hidden part being there.
- **`TRI` with a texture.** The texture must lie within one page: at most
  4,096 texels (64 x 64, or 32 x 128), and not across a page boundary (a
  program aligns it: `os/bin/gputest.c`). A texel's address cannot be
  split up the way a picture's rows can, and the kernel has no memory
  that is contiguous over several pages to copy a texture into. This is
  the driver's limit, not the GPU's. Without the texture flag the address
  word is not passed on.
- **`TRI_VERTS` and `TRI_PERSP`** (GPU v2, `gpu/rtl/gpu2.v`: a triangle
  by its three corners, the second with a perspective-correct texture;
  ROADMAP G2c, step 1). The texture is checked and translated exactly as
  `TRI`'s: its address is the command's last word but one, wherever that
  is (word 13 of 15, word 16 of 18). The corners may be anywhere in their
  sixteen bits, far off the screen too; what the command costs is counted
  from the box of pixels the GPU will visit, worked out as the GPU's
  set-up works it out and never more than the screen: three cycles a
  pixel, seventeen for a textured pixel of `TRI_PERSP`, and 1,400 for the
  set-up itself (273 small triangles fit in a page of the kernel's: their
  set-ups alone are four time slices).
- **Which GPU the machine has** the kernel does not know until a program
  sends one of these two commands. Then it asks, once: the GPU is given a
  `TRI_VERTS` whose corners are all the same point. GPU v2 reads it and
  draws nothing; G1 answers with its error bit. On G1 a list is refused
  **with -2** at its first such command, and nothing of what stood in the
  kernel's page before it is drawn. A program finds out by sending such a
  triangle alone (`gputest v2` and the racer do). A machine whose
  programs use G1's commands only is never asked, and runs as it did.
  The default machine has G1, in the RTL and in the model; GPU v2 is the
  model's `+gpu2=1` and the SoC of `build/os2`.
- **Refused:** a command number above 6, a command cut off by the end of
  the list, more than 65,536 words, a list that cannot be read.

The page is run when it is full (1,023 words) or holds about a time slice
of drawing, and **the kernel waits for the GPU** before doing anything
else: while the GPU is busy the processor's own access to pixels is held
(`docs/SOC.md`, "GPU"), and neither the console nor a program may walk
into that. Addresses are looked up just before the page they are in is
run and nothing else runs in between. Between two pages the processor is
given up if the drawing was long. What that leaves:

- The wait is with interrupts off, like all of this kernel. A single
  `COPY` of 1,023 x 1,023, nearly all of it off the screen, takes the GPU
  a million clock cycles: ten time slices in which nothing else runs and
  the clock's ticks are lost (`uptime` falls behind). A list of nothing
  but those is a slow machine for everyone, not a stuck one.
- If a command is refused, the commands before it have been drawn or not,
  depending on where the kernel's pages ended. Nothing is promised about
  the picture after a -1.
- The depth buffer and the screen are one each, for everybody. Two
  programs drawing at once draw into each other, as with `fbmap()`.
- The kernel takes the GPU's word for what a command does: it checks
  addresses, not coordinates. The GPU clips to the screen itself, which
  its own tests cover (`make gpu-test`).

`gpu/driver/gpu_cmd.h` builds lists (fills, copies, pictures, triangles
from three corners) and is what `os/bin/gputest.c` uses; programs in
`os/bin` can include it.

### The neural engine

`os/kernel/npu.c`, the system call `npu(cmds, n)` (`os/include/syscall.h`
has the command's fields). The engine (`docs/NPU.md`) copies between its
own memories and physical memory and checks nothing, so a program never
gives it an address. For a copy the kernel has the engine use a page of
the kernel's own, and copies between that page and the program's memory
itself, as for `read` and `write`, a page at a time (a copy may be 4,096
words, all of the engine's largest memory). A product's fields go to the
engine's registers as they are: they address only the engine's memories,
which wrap.

The kernel waits for the engine with its lock held, so what a list can
ask for is bounded: 64 commands, a copy of 4,096 words, a product of 64
tiles of 2,048 inputs (about 133,000 clock cycles, a little over a tick),
and a whole list of 200,000 of the engine's clock cycles by its formulas
(tiles times inputs plus 27 for a product, 5 for a word copied): two
ticks. The command that would pass a bound is refused: -1, with the
commands before it done.

The engine's memories belong to no process. They are one device, like
the screen: what one program loads another can read back or compute
with, and nothing is cleared when a program ends. Within one call nothing
else uses the engine, so a program whose inputs must not be mixed with
another's loads, computes and stores in one list (`os/bin/digits.c` does,
for each eight digits; its weights it loads once, before).

`digits` reads the 64 digits of the engine's demo through this call and
checks every output against its own arithmetic.

### The game

`lamps` is LAMPLIGHTER, written for this project (`os/bin/lamps.c`; the
rules alone in `os/bin/lamps_logic.h`). A town of streets between walls,
20 x 13 cells, at night. You carry a few lamps; one set down lights every
cell of street within four steps of it, around corners but not through
walls, and a level is done when no street is dark. Shades live in the
dark: each time you take a step or set down a lamp, each of them takes a
step towards you by the shortest way through dark street. They cannot
enter light and wait at its edge while you stand in it; a shade caught in
the light of a new lamp is gone; one that reaches you ends the attempt and
the level starts again. Three levels, with 9, 12 and 16 lamps.

`h j k l` or the arrow keys walk, `x` or space sets a lamp, `r` starts the
level again, `q` leaves. There is no clock in it and nothing random: the
same keys always give the same pictures, which is what lets every picture
be tested. It draws into memory and writes only the pixels that changed;
after each key it sends the form feed. When it leaves, the console gets
the screen back and a line says how far you came.

Whether it is a good game nobody has judged: it has only ever been played
by a planner (`os/tests/lampshost.c --auto`, which sets a lamp wherever it
lights the most and sets one at once when a shade is within reach) and by
the tests typing that planner's keys. The supply of lamps is the
planner's count plus one, so the levels are known to be solvable, not
known to be hard.

**`lamps -g` is the same game drawn by the GPU** ("The GPU" above).
Without `-g` the game builds each picture in memory and writes the pixels
that changed to the device. With it nothing is built in memory: each
picture is a command list, drawn from scratch: one fill for the night, a
picture of 8 x 8 for every cell of ground or wall, pictures with a key
colour for lamps and people, one of 3 x 5 with a key for every letter
(about 300 to 400 commands). The pictures have to be the same pixel for
pixel, and the tests hold them to that: the sessions `lamps_gpu` and
`lamps_all_gpu` type the keys of `lamps` and `lamps_all` and every one of
their pictures must be the other session's (425 pictures on the reference
model, 51 of them also from the RTL's video signals). On the RTL the
session with the GPU needs 10,328,123 clock cycles fewer than the one
without for the same 51 pictures, 202,512 a picture (`make gfx-test`
prints it). Read that for what it is: the two sessions differ only in the
drawing, so it is the difference between the two ways of drawing, not
either one's time; the processor's way redraws everything in memory and
compares 19,200 pixels a picture, which is not the fastest it could do
for a picture where little changes; and the GPU's way goes through the
kernel, which copies and checks every command.

The kernel finds out whether the machine has the device by reading its
size register with the trap handler told to expect a bus error (`kprobe`,
`os/kernel/trap.c`). Only the 160 x 120 device is used.

### The racer

`racer3d` is a 3D arcade racer drawn by GPU v2, written for this project
(`os/bin/racer3d.c`; ROADMAP G2c): its track, car, name and pictures are
its own. It needs a machine whose GPU is GPU v2 (the model with
`+gpu2=1`, the RTL with `gpu/rtl/gpu2.v`); on any other it says so in one
line and ends, having asked the kernel with one triangle without area.

**The race runs by itself (ROADMAP G2d, 2026-12-17).** `racer3d` waits on
the grid for the first key and then moves one step of the physics (an
eighth of a second of the race) for each picture it draws, as fast as the
machine draws them, whether a key comes or not; after each picture it
asks the console whether bytes are waiting (`consctl(CONS_AVAIL, 0)`) and
takes those that are. The keys: `w` `s` or up and down for gas and brake,
`a` `d` or left and right to steer, `p` the textures affine or
perspective-correct, `c` the camera behind the car or on its bumper, `r`
from the start again (on the grid, waiting again), `q` leaves. **After
the finish only `r` and `q` count; every other key is thrown away**, and
the picture says "FINISHED: R AGAIN, Q LEAVE". (Before, any key after the
finish left the game: the gas held down ended it and typed the rest at
the shell, which is what the owner met.)

A terminal sends no "key let go". So a key holds for a few pictures after
its last byte: the gas 8, the brake 6, the wheel 3 (`HOLD_GAS`,
`HOLD_BRAKE`, `HOLD_WHEEL`). At ten to twenty pictures a second eight
pictures bridge the half second before a keyboard begins to repeat; the
wheel is shorter so that a tap is a nudge, and a held wheel therefore
steers, pauses and steers on when the repeats begin. These are counts of
pictures, not times: on a faster machine they are shorter. Who does know
when a key is let go may say so with the key's capital letter (`W`, `S`,
`A`, `D`): the key then counts for one picture more and no longer. The
program sends `ESC [ ? 7 7 h` when it begins to take keys this way and
`ESC [ ? 7 7 l` when it leaves, so that such a sender knows whom to tell;
the web page does (`web/README.md`, "The racer's button"), and there the
steering is exact. Gas and wheel work together here, which a step for
each key cannot do. **No person has driven it** as it is now: the choice
of 8, 6 and 3 is by reasoning from the pictures a second measured
(`docs/GPU.md`, "The racer on the RTL"), not by feel.

`racer3d --step` is the game as it was: one key, one step, one picture,
one form feed, as `lamps`; any other key lets the car roll. The stored
sessions and pictures type that (and after the finish it too throws away
all keys but `r` and `q`, answering each with the same picture).
`racer3d --demo <n>` drives itself for n pictures, always the same way,
and reads no key. The top line of the picture has speed, lap, the
player's place among the four cars and the two modes; the console gets a
line at the end with how far the car came and in which place.

Everything is integers. The circuit is a closed Catmull-Rom spline through
16 points with a height at each (1,141 m, 256 pieces of 3.1 to 6.6 m, no
curve tighter than 30.6 m, no slope over 9.8%: `scripts/racer_track.py`
checks the table). A car is a place along the track and a distance to the
side of its middle: steering moves it sideways, a curve pushes it out with
its speed, grass beyond the curbs slows it to 56 km/h, and it gets no
further out than 12 m. So a lap is a lap whatever is steered. Three laps
and the race is finished.

**Three rivals** start ahead of the player on the grid. Each keeps to a
lane of its own (3 m to the left or right of the middle) and to a top
speed below the player's 180 km/h (129, 141 and 152), is pushed about by
the curves as the player is and steers back. They see neither each other
nor the player. A rival less than 4.5 m ahead in the player's lane holds
the player to a little under its speed: that is all there is of contact,
and cars side by side pass through each other's paint. The player's place
is counted from how far each car has come since the line.

A picture is the 34 pieces of road ahead of the camera, the farthest
first (no depth buffer), each as grass, curb, asphalt, curb, grass; the
nearest 14 have the asphalt's texture (64 x 64: grain, edge lines, a
dashed centre line), and the piece at the line a chequered one. The
program turns corners into the camera's space, cuts every polygon at the
near plane (0.75 m) and at a guard band three times the distance to
either side and up and down, so that no corner leaves the sixteen bits
the GPU takes, and sends what is left as triangles by their corners:
`TRI_VERTS`, or `TRI_PERSP` for the textures while `p` says so. The GPU
does the set-up and the pixels. A car is two boxes with lights and a
shadow, back faces left out; the cars in a piece are drawn after it, the
farthest first.

**The world beside the road** (the roadmap's step 4): an arch over the
line (red) and one half way round (yellow); 32 trees (a trunk and a
pyramid, 10 or 11 m from the road's middle, left and right in turn) and
between them 32 pylons with a red cap, 8 m out; and sixteen mountains on
the horizon at the points of the compass, infinitely far: they turn with
the camera and never come nearer. All of it is boxes and triangles
through the same cuts as the road, drawn with the piece it stands at.
Sixteen colours and 160 x 120 pixels are what there is, so there are no
wheels, no drivers, no crowd, no clouds, no shadows of trees; a rival
far ahead is two or three pixels. The horizon stays a straight line: the
camera does not tilt, and hills show in the road.

The web page has a button that starts it (`web/README.md`, "The racer's
button").

What is not there: figures on the RTL (the roadmap's step 5); collisions
other than the one above. Where the
road bends sharply close to the camera a sliver of curb can show at the
picture's edge. There is no clock: nothing moves without a key.

## Tests

`os/user/ktest.c` runs as the first process. It has 22 tests (the last is
the neural engine through its system call: `docs/NPU.md`), each in a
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

`make os-mutants` proves the suite can fail: each of the 44 bugs in
`tests/os_mutants.txt` in the kernel and the firmware must change the
output (the 27 filesystem ones are judged by the filesystem's tests and
the 52 userland ones by the sessions, both below). It runs on the
reference model only.

### The filesystem's tests

`scripts/os_fs_test.py` (in `make os-check`, on the reference model and on
the RTL in Verilator) does four things; the first three:

1. **Reboot.** `os/user/fstest.c` runs as the first process on a new disk:
   seven tests of the file system calls (files, directories and paths,
   links and nameless files, a large file with both levels of block
   numbers, programs from the disk and processes sharing files, a full
   disk and a full inode table), then it leaves files behind. The machine
   shuts down, the disk the simulator wrote out is checked on the host,
   and the machine is started again with it and must find the files.
2. **Stress.** `os/user/fsstress.c`: 400 pseudo-random appends, large
   writes, truncations, removals, links, directories and nameless open
   files. Everything it writes is 64-byte records with a checksum, in
   writes of whole records.
3. **Power loss.** The same workload is cut off at chosen moments (the
   simulator stops and writes out the disk as it is): after some number
   of instructions; right after some number of words written to the disk,
   which is always in the middle of a change; and within the first four
   words of a write of the log's header, the one place where a
   half-written block decides whether a change counts. Each such disk
   must be consistent once the log is finished or forgotten and nameless
   files are freed, every file on it must be whole records, and the
   system, started from it, must find the same files and records as the
   host checker, run the workload to its end and leave a disk that needs
   no repair at all.

On the reference model the gate makes 64 cuts (24 with a restart, 40
checked on the host only), on the RTL 18 (12 and 6). The fourth part,
**crafted logs**, writes a log entry by hand onto the stress run's disk:
complete, the kernel must carry it out at the next start, block for
block; with its second block incomplete, as a disk that writes out of
order could leave it, the checksum must make the kernel ignore it.

`make os-mutants` runs these tests against the 27 filesystem bugs in
`tests/os_mutants.txt` (the `fs_` ones) on the reference model, with 12
and 40 cuts; all 27 are caught.

### Sessions at the shell

`scripts/os_session.py` (`make os-test`, in `make os-check`): the system
is booted with `init` as its first process and a disk that holds the
programs of `os/bin` in `/bin` and the files of `os/tests/disk`; the lines
of `os/tests/sessions/NAME.txt` are typed at it; and everything the
console shows must equal `NAME.expected`, byte for byte, escape sequences
included. Afterwards the system must have shut down and its disk must be
consistent. For the editor there is a second check that a person can
read: `edit.screens` is what the screen showed each time the editor was
left, worked out from the escape sequences by a small terminal emulator in
the script.

| session | |
|---|---|
| `hello` | one pipeline and `exit`: the one Icarus runs |
| `shell` | every tool, pipes, redirection, quoting, variables, patterns, arithmetic, `if`, `while`, `for`, exit statuses, a command over three lines, a syntax error, a copy of the shell made with `cp` and run |
| `jobs` | `&`, `jobs`, `kill %1; jobs`, `fg` and control-C, `wait`, control-C at `sleep`, at a pipeline of three, at a loop of the shell's own, and at the prompt; `cat` reading the console to control-D; programs ended by signals 11 and 9 |
| `script` | scripts run with `sh`, by name and with `.`; arguments, `"$@"`, `shift`, `exit`; `break` and `continue`; a script written at the console with `cat >`; one that loops forever into `head` |
| `env` | the environment: `export`, what a child and its child see, a changed and an unset exported variable, `export` alone, a script, `PATH` pointing nowhere and back; and empty quoted words, which crashed the shell until the eleventh run |
| `libc` | `os/bin/libtest.c`, the C library tested from the inside: fifteen groups of checks (strings and memory at every alignment, `ctype`, `strtol` and friends, `qsort`, `malloc`/`realloc`/`free` under churn and that freed memory is used again, 40 `printf` formats and `snprintf`'s limits, `setjmp`/`longjmp`, `stdio` on files with seeking and more open files than there are slots, directories, `rename`, `getcwd`, `dup2`, doubles to text and back, the exact functions of `math.h`, dates against strings the host's `strftime` wrote, locale, `signal`, `system`, temporary files, `freopen`, `setvbuf`, streams used the wrong way, the environment through `exec`), then the `atexit` functions and the flush at exit |
| `edit` | four visits to the editor: typing, moving, find (also around the end of the text), go to line, cut and paste, save; leaving without saving; paging through a longer file; then `cat` of what was saved |
| `npu` | `os/bin/digits.c`: the 64 digits of the neural engine's demo read by the engine through the system call `npu`, every output checked against the program's own arithmetic; and once more through a pipe |

All eight run on the reference model and on the RTL in Verilator, `hello`
on Icarus too.

**How the typing works** (`tb/tb_soc.v`, `+uart_idle`; the reference model
does the same): a line is typed when the system has printed a prompt and
then been silent for 200,000 clock cycles. A prompt is a `$` followed by
nothing but blanks, or the bell. The bell is how a session stays in step
with the editor, which prints no prompt: a line typed at it ends with
`^T`, a key the editor answers with the bell after it has dealt with
everything before. A line no prompt asks for (text for `cat`, control-C
for `sleep`) is typed after 3,000,000 silent cycles, because silence is
then the only sign that the program is running: starting a pipeline of
three programs from the disk takes the RTL half a million. What this way
of typing cannot do is type at a moment the system is not waiting, so
type-ahead and races between keys and programs are not tested.

`make os-mutants` judges the userland bugs in `tests/os_mutants.txt`
(the `u_` ones: in the console, the shell, the tools, the library and
the editor; the README has the count) by these sessions on the reference
model.

**The allocator** (`os/libc/malloc.c`: blocks with a header that knows
both neighbours, free blocks joined at once and kept in lists by size)
has a test of its own on the host, `make malloc-host`
(`os/tests/mallochost.c`, in `make os-test`): the file is compiled for
the host against a simulated `sbrk` and does 900,000 random allocations,
frees and reallocations twice over with every byte of every block
checked and the allocator's own rules checked as it goes
(`__malloc_check`), runs out of memory and recovers, has the break moved
behind its back, keeps 400,000 blocks alive at once, and sees memory
go back: a free block of 512 KiB or more at the end of the heap is
returned to the kernel but for 128 KiB (negative `sbrk`), not if somebody
else has moved the break; and a block at the end of the heap that
`realloc` enlarges grows where it is. Inside the system `libtest` does
the same in small, with 20,000 blocks, and watches the break and the
kernel's count of free pages.

### Pictures

`make gfx-test` (`scripts/os_gfx.py`, in `make os-check`) runs the sessions
of `os/tests/gfx` like those above, and each time the system sends a form
feed a picture is taken and compared with the stored
`os/tests/gfx/NAME.<n>.fb` (a palette and 120 lines of 160 hex digits):

- on the reference model, its framebuffer and palette at that moment
  (`+frames`), which must equal the stored file exactly;
- on the RTL in Verilator, what a monitor sees on the video signals in the
  next whole frame (`tb/video_capture.v`): the frame's timing must be the
  mode's, and its pixels, reduced to the framebuffer's, must be the stored
  picture's colours.

The sessions type no faster than the UART delivers, on the model too
(`+uart_gap=2340`), and wait a million clock cycles after each form feed:
recording one whole frame can take two.

| session | |
|---|---|
| `console` | the terminal switched on by hand; every character of the font; a line that wraps; tabs; backspace; `ls /bin` scrolling the screen; control-L after a program scribbled on the screen and changed a colour; off (a line that must not be drawn); on again (an empty screen) |
| `boot` | `/etc/fbcon` on the disk: the terminal from the start. The editor at the screen's size, with its reverse-video status line. `fbtest paint`: a program takes the screen, draws, and a child made by `fork` draws on the same screen; these two pictures are also computed by the script from the formula. Memory free before and after a program that mapped the device; the words after the last pixel and between the registers end a program |
| `lamps` | the game, a little: the title, nine steps into the dark until the shade has you, the level again, a lamp, `r`, a step into a wall (nothing happens), arrow keys, `q`; then the console has the screen back. 19 pictures, on the model and on the RTL |
| `lamps_gpu` | `lamps -g`, the game drawn by the GPU, with the keys of `lamps`. It stores no pictures: each of its 51 must be the picture `lamps` has at that place (`lamps_gpu.same`), which the processor drew. On the model and on the RTL, where the script also prints how many clock cycles the two sessions differ by |
| `lamps_all_gpu` | the same for the whole game: 374 pictures that must be those of `lamps_all`. Reference model only |
| `lamps_all` | the whole game with the planner's keys: three levels cleared, the last page, 374 pictures, 369 moves. Reference model only: on the RTL each key costs a million clock cycles |
| `gpu` | the GPU through the kernel's driver (`gputest`). **Drawn and read back by the program**, which computes what it can: a picture of 100 x 50 from heap pages that were touched in reverse order, so that neighbours are not neighbours in physical memory, starting five bytes before a page ends; one of 300 x 20 of which 50 columns are on the screen; one whose rows below the screen are past the end of the heap; arrows with a key colour, from read-only memory and from a copy that a page boundary cuts in a row; two shaded triangles with depth that pass through each other, and one whose texture's texels are compared one by one; a copy; 400 fills in one list, more than a page of the kernel's; twelve whole-screen copies, more than a time slice. The numbers of pixels the GPU reports are in the expected output. One picture, on the model and on the RTL. **Refused**, each leaving the screen as it was: pictures and textures in the kernel, at the kernel's address for a device, nowhere, past the end of the stack, in the video device's pages, at the top of the address space; a texture across two pages and one of two pages; commands 5 and 255; a `FILL` of three words and a `TRI` of 25; lists in the kernel, nowhere, past the stack, of 65,537 words, of 2^32 - 1. **G1's machine:** `gputest v2` and `gputest refuse2` each say in one line that this GPU has no triangles by their corners: the kernel answered -2 to a fill of the whole screen followed by such a triangle, and the screen is as it was. Then `free`: no page is lost |
| `gpu2` | the same driver on a machine with GPU v2 (the file `gpu2.gpu2`: the model with `+gpu2=1`, the RTL with `gpu/rtl/gpu2.v`). `gputest v2`: one scene three times, by `TRI`, by `TRI_VERTS` and by `TRI_PERSP` with a w of 1: two shaded triangles through each other (one with a corner below the screen), two textured ones (a whole page of texture, and 32 x 32 texels from an odd byte in the middle of a page), 257 small flat triangles between pixels (3,855 words by their corners: four of the kernel's pages); **the three pictures must be the same and the GPU must count the same pixels**, and the textures' texels are compared one by one with what the program computes. Then a floor in perspective, two triangles whose near corners are 40 pixels off the screen to either side and 16 below it: one stored picture, the model's, which the RTL's must equal. `gputest refuse2`, each leaving the screen as it was: for both commands a texture in the kernel, across two pages, of two pages, nowhere, in the video device; command 7 after a fill of the screen (refused by the kernel with the fill not drawn, not by the GPU's error bit after it); `TRI_VERTS` in 14 words, `TRI_PERSP` in 17 and in 15; and, not refused, both without a texture's flag and with any address. `gputest refuse`: G1's refusals hold here too |
| `racer` | the racer (`racer3d`) on a machine with GPU v2 (`racer.gpu2`), short enough for the RTL: the first picture, gas twice, the wheel by a letter and by an arrow key, `p`, `c`, the brake, `q`; then the console has the screen back. 9 pictures, all stored, on the model and on the RTL. `racer3d --demo` is not run on the RTL here: it does not wait between pictures, and the testbench needs a whole frame after each |
| `racer_keys` | every key, reference model only (it is long for the RTL: a million idle clock cycles a key beside the drawing): gas over the line; the wheel both ways by letters and by arrow keys; `p` and back; `c` and back; a key that is none; the brake; `r`; into the lane of the rival ahead and gas until the player is held behind it; `q`; then `racer3d --demo 12`, and two wrong command lines. 80 pictures, every one hashed and twelve kept whole |
| `racer_grass` | by hand, reference model only: to full speed, on to the grass until it has slowed the car and the car is as far out as it gets (twelve metres: the last keys to the right move it no further), back across the road, the brake to a stop. 103 pictures, every one hashed, eight kept whole |
| `racer_rival` | by hand, reference model only: into the left lane behind the blue rival and held at its speed, then gas alone; the first curve carries the player out to the left-hand grass, and from there the rivals are in view, a few pixels each, through the left-hand curve 400 m from the grid. It is there for one injected bug (a rival pushed to the right that does not steer back), which it catches at picture 119 and no other session sees. 134 pictures, every one hashed, six kept whole |
| `racer_lap` | `racer3d --demo 600`, reference model only: three laps among the rivals, from fourth place to first, the finish, both switches twice, both arches. 600 pictures, every one hashed, eight kept whole |
| `racer_g1` | the racer on G1's machine: one line saying that it needs GPU v2, no picture |
| `racer_finish` | G2d: `racer3d --step` with the 565 keys the demo presses (the finish is at the 562nd), then `x`, the space bar, the up arrow and `w`, each answered by the same picture; `r`, the grid again; gas twice, `q`. Reference model only, 573 pictures |
| `racer_live` | G2d: `racer3d` running by itself. Typed 100,000 clock cycles after each form feed (`racer_live.idle`; `scripts/os_gfx.py` says why each line then meets the same picture whatever a picture costs: the same 60 pictures came with 40,000 and with 300,000): nothing moves on the grid; gas once and twelve pictures with no key; the wheel's hold; a key and its letting go in one line; brake, `p`, `c`; `r` and the grid waits again; `q`. Reference model only: the testbench records a picture from the video signal in the frame after the form feed, when this program is already drawing the next |
| `racer_live_finish` | G2d: the race running by itself to its finish (558 pictures, a key for each, captured once from a driver built in for the purpose and not in the program), then `www`, `x` and the up arrow with no picture asking for them, which must be thrown away; `r`, gas, `q`. Reference model only, 564 pictures |
| `novideo` | the reference model without the device (`+video=0`): `/etc/fbcon`, `fbcon`, `fbtest` and `gputest` say so and nothing breaks. Not run on the RTL, whose testbench always has the device |

The game's sessions have too many pictures to store: every picture's
colours are hashed into `NAME.sums` (the model's and the RTL's must both
match), and a few named in `NAME.keep` are kept whole. Before its sessions the script compiles the
game's rules for the host (`os/tests/lampshost.c`; `make lamps-host` does
only this) and checks each rule on a town small enough to work out by
hand (a lamp's reach, walls, a shade's step, waiting at the light,
stepping onto you, being walked onto, dying in new light, two shades and
one cell, lamps running out), and that the keys in
`os/tests/lamps_solution.txt` clear all three levels.

The stored pictures were written by `--update` from the reference model
and looked at (`--png` writes them as pictures); the console's are right
because someone read them, not because a second implementation agrees.
The RTL and the model agreeing says the kernel computes the same on both,
not that the font is pretty. Mutants whose names start with `g_`
(`tests/os_mutants.txt`) are judged by these sessions, on the reference
model: 105 of them, 15 in the GPU's driver (`g_gpu_`), 11 in what it does for
GPU v2's triangles (`g_gpu2_`), 6 in the game's
drawing with the GPU (`g_lampsgpu_`) and 34 in the racer (`g_racer_`: its
cuts, the order of drawing, back faces, the textures' mode, the physics,
the keys, the question to the kernel, the rivals, the player's place,
arches, trees, mountains; and G2d's six: a key after the finish leaving
the game, with a step for each key and in the race that runs by itself,
the race waiting for keys, the gas never let go, the capital letter
ignored, no wait on the grid), and one in the console's `CONS_AVAIL`
(`g_cons_avail_none`; its refusal, `cons_avail_any_arg`, is judged by the
kernel's tests). The reference
model's GPU is never busy, so a driver that does not wait for it is not
among them; that bug was put in by hand once and the session on the RTL
caught it (PROGRESS.md, fourteenth run).

### Lua

Roadmap S4. `third_party/lua` is Lua 5.4.7 as its authors publish it,
source, manual and test suite, unchanged (`VENDORED.txt` says from where).
`scripts/build_lua.py` compiles its 33 source files against `os/libc`
with the flags of every other program here and links `lua` (about 230
KiB); nothing in Lua's source or its `luaconf.h` is adapted, so it is
configured as for a bare C89/C99 system: no `dlopen`, no `popen`, no
`readline`, 64-bit integers and doubles on a 32-bit machine without a
floating-point unit. It is not on the standard disk: `scripts/os_lua_test.py`
(`make lua-test`, in `make os-check`) puts it there for its own tests.

**Lua's own test suite** (`third_party/lua/testes`), file by file: the
system is booted afresh for each file with all of `testes/` in `/t`, and
`lua -e '_port=true _soft=true' NAME.lua; echo status $?` is typed at the
shell. Everything the console shows must equal
`os/tests/lua/suite/NAME.expected`, which is only ever written from a run
that ended with status 0, and the disk must be consistent afterwards.
`_port` ("avoid non-portable tests") and `_soft` ("avoid long or memory
consuming tests") are the suite's own switches; its user mode sets both.

- **On the reference model, all 31 files of the suite pass**: `main gc
  db calls strings literals tpack attrib gengc locals constructs code
  cstack nextvar pm utf8 api events vararg closure coroutine goto errors
  math sort bitwise verybig files` (the 28 that `all.lua` runs, in its
  order) and `bwcoercion`, `heavy` and `big`, which it does not run, all
  on a machine with 64 MiB of RAM and an 8 MiB disk.
- **`locals.lua` and `cstack.lua` needed more until the twelfth run.**
  Both make Lua's stack overflow on purpose, several times, in the main
  thread and in coroutines: each time it grows to its limit of 1,000,000
  slots (16 MB) with some 300,000 call records beside it. The C library
  never gave memory back to the kernel, so the heap's *span* only grew,
  and the kernel refuses a heap that spans more than the machine's RAM:
  Lua answered "not enough memory" where the tests want "stack overflow",
  and the two files were run on a machine that promised 256 MiB of heap.
  The allocator now returns the free end of the heap to the kernel and
  enlarges a block at the end of the heap where it is (`os/libc/malloc.c`),
  and both pass on the 64 MiB machine like the rest.
- **`all.lua`**, the suite as its authors run it in one go (`lua -e
  '_U=true' all.lua`), is `make lua-test-full`, on the same 64 MiB
  machine, and is not in the gate (seven minutes). It ends with "final OK
  !!!"; PROGRESS.md (twelfth run) has the run.
- **On the RTL** (the OS's SoC in Verilator, 4 MiB of RAM, 2 MiB disk):
  six of the files, `goto bitwise events strings vararg tpack`, chosen
  because they are short and print nothing that depends on the machine's
  size or clock. Same expected files as on the model.

What the suite's own switches leave out, so that "passes" is not read as
more than it is:

- Everything that needs the Lua team's instrumented interpreter
  (`ltests.c`, the object `T` in the tests): `api.lua` and `code.lua`
  consist of nothing else and only print that they are skipped; ten more
  blocks in other files say the same (`grep testC
  os/tests/lua/suite/*.expected`).
- `main.lua` (the `lua` command driven through a Unix shell with
  environment variables in front of commands and `2>&1` tricks): skipped
  whole by `_port`. Lua's command line is exercised a little by the
  sessions below instead.
- `big.lua` and the longer loops of other files: skipped by `_soft`.
- In `files.lua`: `io.popen`, `os.execute` with a shell's exit codes,
  dates beyond 32 bits of seconds, other locales (`_port`; one block says
  "pt_BR locale not available").

**Sessions with Lua on the disk** (`os/tests/lua/NAME.txt`, the format and
the checks of the sessions at the shell above, editor screens included),
on the reference model and on the RTL in Verilator:

| session | |
|---|---|
| `first` | `lua -v`, arithmetic on integers and doubles, `string.format`, `os.date`, a recursive function from a file, a run-time error with its traceback and exit status |
| `program` | **a program written in the editor, saved and run** (a sieve; `lua primes.lua`, with an argument, into a pipe); the editor again to change it (find, delete, insert two lines), run again; a file with a syntax error and what Lua says; a program from standard input; a filter in a pipeline; a file written with `io.open` and read with `cat`; and Lua's interactive prompt, typed at, left with `os.exit(3)` |

`make os-mutants` judges ten bugs in the C library by these tests (the
`l_` ones in `tests/os_mutants.txt`: rounding, `floor`, `fmod`, `strcoll`,
`memchr`, `strpbrk`, `ungetc`, `ftell`, the locale's decimal point).

## What is not there

No signal handlers, no stopping and continuing of jobs, no `mmap`, no
floating-point unit (doubles are computed in software), no keyboard (the
screen's terminal takes its input from the UART), textures for the GPU
only up to one page and no way to keep a program's GPU lists from
holding the machine for ten time slices at a go ("The GPU"), no users or
permissions, no clock that knows the date, one processor. The
userland's own gaps are listed with the library and the shell above. Kernel stacks have no guard page. The
kernel's own code and data are writable by the kernel (one megapage). The
console sends each character through the firmware, which waits for the
UART's transmitter with interrupts off. The filesystem has no permissions,
no times, no symbolic links, no `rename` (`link` then `unlink` does it), and
its disk is a simulated memory. None of it has run on hardware.
