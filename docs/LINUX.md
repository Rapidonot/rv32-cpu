# Linux on the SoC (ROADMAP L1)

Mainline Linux 6.12, unmodified, boots on this project's SoC under OpenSBI
1.5.1, unmodified, to a BusyBox 1.36.1 shell linked with musl 1.2.5, runs
a typed session (pipes, awk, sed, grep, find, files in tmpfs, shell
arithmetic) and powers off, on the reference model and on the pipeline's
RTL, with the same output from the first process on. All four sources
(OpenSBI, Linux, musl, BusyBox) are unmodified, fetched at fixed commits.
Built by the backup builder, 2026-12-09 (two runs). On the out-of-order
core, and on four of either core, see "Not done" and "Several harts".

## What is where

| | |
|---|---|
| `scripts/linux_build.py` (`make linux`) | fetches OpenSBI v1.5.1, Linux v6.12, musl v1.2.5 and BusyBox 1_36_1 from GitHub at fixed commits into `build/linux/src` (shallow clones, checked against the commits, never changed), builds everything with LLVM 15, writes `build/linux/linux.hex` |
| `linux/opensbi/` | an OpenSBI platform for the SoC, built with `PLATFORM_DIR` (OpenSBI's tree is not changed) |
| `linux/kernel.config` | merged into `make tinyconfig`; the initramfs is built into the kernel |
| `linux/rv32soc.dts` | the device tree: one hart, Sv32, 32 MiB of RAM |
| `linux/busybox.config` | BusyBox's configuration: `allnoconfig` plus these values (init, ash, about 55 programs), static |
| `linux/rootfs/` | copied into the initramfs: init's table, the boot script (mounts `/proc`, `/sys`, a tmpfs on `/tmp`), the shell's profile |
| `scripts/linux_boot.py` (`make linux-boot`) | boots the image on the reference model and on the RTL (Verilator) and types `linux/tests/session.txt`; the output from `/init` on must equal `linux/tests/session.expected` |

## How the pieces fit the SoC

- **The machine.** The core with supervisor and user modes and Sv32
  (`SUPERVISOR=1`) and four PMP entries, as for this project's own OS, with
  32 MiB of RAM (`RAM_WORDS` = 8 Mi). Nothing in `rtl/` or `soc/` was
  changed for Linux; the RTL build only sets these parameters.
- **OpenSBI** runs in machine mode from 0x8000_0000 and starts the kernel
  at 0x8040_0000 in supervisor mode with the device tree at 0x81f0_0000
  (`fw_payload`, everything in one image loaded with `+hex`). Its platform
  drives the SoC's UART (the console), the CLINT-layout timer and the
  software interrupt itself. OpenSBI's own ACLINT drivers are not used:
  each adds a region to the root domain, and with them the regions are
  five while the core has four PMP entries; OpenSBI then leaves out the
  last one, the region that lets supervisor mode reach memory, and the
  kernel's first fetch was an access fault (seen on the model). Power-off
  and reset send the byte 0x04 on the UART, which ends a simulation
  (`RESULT EXIT`); on a board it would only be a byte.
- **The core has no `time` CSR**; OpenSBI emulates reads of it from the
  illegal-instruction trap. Misaligned accesses that the core does not do
  are emulated by OpenSBI too.
- **Linux** has no driver for any device of the SoC. Its console is SBI's
  (`hvc0`, earlycon `sbi`), its timer is set through SBI, and its root
  filesystem is the initramfs inside the kernel image. The A and D bits of
  page-table entries are never set by the core or the model (a page fault
  instead, which the privileged architecture allows); Linux handles those
  faults.

## The userland

- **musl 1.2.5** (`kraj/musl`, the GitHub mirror, at the commit of its
  v1.2.5 tag, 0784374d; the owner approved this source on 2026-12-09) is
  built by clang 15 for `riscv32-linux-musl`, soft float (`rv32imac`,
  `ilp32`), static only, into `build/linux/sysroot`. The kernel's UAPI
  headers are added from Linux's `make headers` (`headers_install` wants
  rsync, which is not installed). The compiler's runtime is Ubuntu's
  rv32imac libgcc with its debug sections removed: lld 15 cannot read
  their relocations.
- `build/linux/bin/rv32-linux-cc` (written by the build) is clang with
  musl's start files and libraries around the program.
- **BusyBox 1.36.1** (`mirror/busybox`, tag 1_36_1) is built with it,
  static, about 320 KB. One switch matters: `-DBB_GLOBAL_CONST=`, which
  BusyBox's `libbb.h` names for toolchains that break its trick of
  declaring global pointers `const`. With clang 15 the trick does break:
  `awk` read its globals pointer before setting it and died at address 4
  (found on the model; the disassembly showed the stale load).
- `/init` is BusyBox's init; `poweroff` signals it, it stops every
  process and asks the kernel to power off, which asks OpenSBI.
- In the session files `^` is the notation's escape character
  (`tb/tb_soc.v`): a caret is typed as `^^`. A typed `^A` is Ctrl-A, which
  made `sed 's/^A/a/'` look broken for a while.

## Measured

`make linux-boot` (image `build/linux/linux.hex` md5
50b08a8e75449bc7654574295d8f02f8, with Lua; the build is reproducible, so
the same tree gives the same image and the same counts), 2026-12-15:

| | to boot, run the 24-line session and power off |
|---|---|
| reference model | 85,783,665 instructions |
| RTL (the pipeline), Verilator, 32 MiB of RAM, typed at the board's rate | 196,048,356 clock cycles; 0 typed bytes lost |

The image before Lua (md5 8569af0d6f7346966473c2c1928ea0cb, the 20-line
session) took 78,428,222 instructions and 177,474,670 cycles, typed at
the testbench's faster rate; on the out-of-order core, at that rate, 13
typed bytes were lost (`REQUESTS.md`, 1, answered: the rate, not the
core). With Lua in the image the pipeline too lost a byte at that rate
(at the first typed line, while an SBI call was under way), so since
2026-12-15 `linux_boot.py` types at the board's rate (`+uart_pause=2300`)
on both cores. The RTL's run took 3 min 35 s of wall-clock time at the
lowest priority beside the quick gate; a build from nothing (fetching,
musl, BusyBox, Lua, the kernel, OpenSBI) about 8 minutes beside it.

## Lua (ROADMAP L2)

`/usr/bin/lua` is Lua 5.4.7 from `third_party/lua` (the same unmodified
source as the OS's port, S4), compiled by `rv32-linux-cc` as one program
(`onelua.c`, `-DLUA_USE_POSIX`, static against musl, 381 KB stripped;
only in the one-hart system: the four-hart image stays as X10 built it).
The session runs `lua -v`, a table sorted and joined, a coroutine
resumed twice, and a script written by `printf` that reads
`/tmp/fruit` with `io.lines` and prints 64-bit integers (`1 << 40`,
`math.maxinteger`), floor and float division, `math.pi` (soft float) and
its own arguments; the output is in `session.expected` and the same on
the model and the RTL. Without `/usr/bin/lua` in the initramfs the
comparison fails at line 56 (`lua: not found`), tried 2026-12-15.

## Boot time (ROADMAP L2)

`make linux-boottime` (`scripts/linux_boottime.py --check`, about 3
minutes) boots the image on the reference model with its retire trace
written into a pipe (85.8 million lines, never on disk) and splits the
instructions to the first prompt by phase, by function (OpenSBI's ELF
and the kernel's `System.map`), by console line and by kernel initcall
(a call from `do_one_initcall` to outside it starts the next; everything
until then is charged to it, other kernel threads included). With
`--rtl` it also boots the RTL and reads the kernel's stamps there (the
SoC's timer counts clock cycles at the device tree's 27 MHz). `--check`
fails unless the phases are found on the console in order, add up to
the trace and each spends something in its own part of the system;
shown to fail with the mark "Run /init as init process" misspelt.

To the first prompt, measured 2026-12-15 on the image above:

| phase | instructions (model) | in OpenSBI | in the kernel | in user mode |
|---|---:|---:|---:|---:|
| OpenSBI, to the kernel's first line | 560,954 | 295,248 | 265,706 | 0 |
| the kernel, to "Run /init" | 52,083,721 | 7,651,272 | 44,432,449 | 0 |
| BusyBox's init and boot script, to the first prompt | 4,856,100 | 669,179 | 3,857,357 | 329,564 |
| **to the first prompt** | **57,500,775** | | | |

On the RTL the kernel stamps "Run /init" at 2.312141 s, which is
62.4 million clock cycles from reset (1.876170 s on the model, where the
timer counts instructions: 50.7 million); so the pipeline boots the
kernel at about 1.23 cycles per instruction.

**The biggest costs:**

1. **`pty_init`: 32.4 million instructions, 56% of the boot.** tinyconfig
   leaves `CONFIG_LEGACY_PTYS=y` with 256 pairs, so the kernel registers
   512 BSD pseudo-terminal devices that nothing here uses (the shell has
   the console; Unix98 ptys are separate). Measured by building with
   `CONFIG_LEGACY_PTYS=n` (an experiment, not committed): the kernel's
   phase falls from 52.1 to 23.4 million instructions, `pty_init` to
   3.8 million, the stamp at "Run /init" from 1.88 to 0.82 s on the model.
   Not changed in `linux/kernel.config` because the four-hart system
   (X10) merges the same file and its figures stand for that image.
2. **BLAKE2s, the random pool's hash: 14.3 million instructions, 25% of
   the boot**, spread over every initcall that registers devices (21% of
   `pty_init`, 20% of `chr_dev_init`) and, as 8.7 million (15%),
   `blake2s_mod_init`, which runs BLAKE2s's self-test at boot
   (`CONFIG_CRYPTO_MANAGER_DISABLE_TESTS` cannot be set without the
   crypto manager, which tinyconfig leaves out).
3. **OpenSBI during the kernel's boot: 7.7 million instructions (15% of
   that phase)**, mostly its trap handler: the core has no `time` CSR, so
   every `rdtime` traps to OpenSBI and is emulated, as are misaligned
   accesses (the kernel's own probe of them, `check_unaligned_access`,
   is 0.7 million).
4. `chr_dev_init` (the memory devices, 4.4 million, 8%); everything else
   under 2% each: `memset`/`memcpy` (5% each, over the whole boot),
   `printk`'s formatting (`format_decode`, `vsnprintf`, 5%), the early
   page tables (`create_pgd_mapping`, 0.3 million).

BusyBox's init and the boot script (`mount`, `hostname`, the banner
line, which runs `busybox | head | cut`) are 4.9 million, 8%.

## How the test can fail

Proven by hand on 2026-12-09, each caught by `make linux-boot`'s
comparison: the reference model with arithmetic shifts by immediate
losing the sign above 16 places (the boot never finishes); BusyBox built
with 32-bit shell arithmetic (`$((1 << 40))` printed 256, line 45). Two
other injected faults in the model (REMU wrong for large divisors, SRA by
register) were not exercised by the boot at all: the instruction count
did not change. The comparison itself had a fault, caught before it
mattered: the expected file had been read with newline translation, so
the console's carriage returns made every run differ.

## Typed input on the RTL

The SoC's UART holds one received byte, and the testbench types a byte
every 2,340 clock cycles. Linux reads the console through SBI only when its
poll timer fires, so the platform takes the UART's receive interrupt in
machine mode into a buffer of 256 bytes, and also drains the receiver
while it waits for the transmitter. OpenSBI prints a line at the first lost
byte and, at power-off, how many were lost; `linux/tests/session.expected`
requires none.

With the earlier first process (`linux/init/init.c`, removed) bytes were
lost on the RTL at the eighth line of the session, while Linux was reading
the time (`rdtime`, emulated by OpenSBI, a trap every few instructions);
written up as `REQUESTS.md`, 2. With BusyBox the whole session passes on
the RTL with no byte lost. That does not prove the cause gone: the timing
is different. The request stays open for the main builder to judge.

## Several harts (ROADMAP X10)

`scripts/linux_build.py --harts 4` builds a second system beside the first
(`build/linux/linux-smp.hex`; the one-hart image is left as it was): the
same sources, with

- OpenSBI's platform compiled with `SOC_HARTS=4` (`linux/opensbi/`): an
  `msip` and an `mtimecmp` for each hart, as the SoC with several cores has
  them (`rtl_mp/mp_timer.v`, docs/MP.md), OpenSBI's own inter-processor
  interrupts and hart start over them, and the console's buffer and the
  UART under two locks;
- the kernel with `linux/kernel-smp.config` (SMP, four CPUs) and the device
  tree `linux/rv32soc-smp.dts` with four processors;
- BusyBox with `nproc`, and in the initramfs `/dev/null` and the workload
  `par` (`linux/rootfs-smp/bin/par`): four jobs one after another, then
  the same four at once, each a loop in the shell; it prints what they
  computed and the two times from `/proc/uptime`.

`scripts/linux_boot.py --harts 4` runs it on the model (`+harts=4`, the
harts an instruction each in turn) and on the SoC with four pipelines
(`SOC_MP=4`), typing `linux/tests/smp.txt` (`nproc`, the processors in
`/proc/cpuinfo`, the CPUs online, `par 200`, a pipe, `poweroff`). Checked:
everything from `/init` on equals `linux/tests/smp.expected` (the same
file for all three; the two times and the two "starting pid" numbers,
which depend on timing, are hidden), the kernel's log says "Brought up 1
node, 4 CPUs", no typed byte is lost, the system powers off, and on the
RTL the four jobs at once are at least `--min-speedup` times as fast as
one after another. `make linux-smp` is that with 2.5, and is in `make
check-long`; `make linux-smp-ooo` is the same on four out-of-order cores
and is run by hand (56 minutes with the build, beside other work, in the fifty-first run).

Measured (fifty-first run, image md5 5589d6563bcf520235d6211a6552e1f8):

| four harts | to boot, run the session and power off | four jobs one after another | at once | speed-up |
|---|---|---|---|---|
| reference model | 736,839,665 instructions | (1.01 s) | (0.29 s) | not a measurement: the model's time counts every hart's instructions |
| four pipelines, Verilator | 278,411,732 clock cycles | 1.80 s | 0.54 s | **3.33** |
| four out-of-order cores, Verilator (by hand) | 173,663,144 clock cycles | 0.78 s | 0.24 s | **3.25** |

The times are the system's own (`/proc/uptime`, hundredths of a second
at the board's 27 MHz), in simulated time, so the same every run. The
jobs are loops in the shell, a few pages each, so the memory's one bus
costs them little: this is the favourable case, as the kernel's own
parallel workload in registers is in docs/MP.md.

The session is typed at the board's rate (`+uart_pause=2300`, a
character every 2,340 clock cycles) on four of either core: at the
testbench's faster rate four pipelines lost the first typed byte. Every
hart takes the receive interrupt and the four save their registers over
the one data bus, so OpenSBI's read of the byte came later than the 340
cycles to the next one. That cause is from reading the code and from the
session passing at the slower rate; the delay itself was not counted.

**Proved able to fail** (fifty-first run, by hand): with every hart's
software interrupt wired to hart 0's `msip` (the injected bug
`mp_soc_msip_hart0`, in a copy of `rtl_mp/`), the same run on four
pipelines brings up its four CPUs only after 7.46 s of the system's time
(the unchanged SoC is at the shell after 4.4), never starts `/init`, and
ends on the limit of cycles (600 million allowed in that run, twice what
the passing one takes): the check fails on "did not power off" and on
"never ran /init". No injected bug was tried against the bound on the
speed-up by itself.

## Not done

- On one out-of-order core Linux is not in a gate. At the testbench's
  typing rate it lost typed bytes ("Measured"); typed at the board's
  rate, as `--on ooo` has done since, the session passed by hand in the
  main builder's twenty-first run (142,676,690 clock cycles;
  `REQUESTS.md`, "Done", and docs/OOO.md, "Linux on this core"). Not run
  again since, nor with the longer session that has Lua in it.
- Four out-of-order cores under Linux are not in a gate either (`make
  linux-smp-ooo`, by hand: "Several harts").
- No disk, no network, no framebuffer under Linux; no drivers were written.
  Networking (L2) is not done yet.
