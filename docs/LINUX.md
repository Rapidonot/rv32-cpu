# Linux on the SoC (ROADMAP L1)

Mainline Linux 6.12, unmodified, boots on this project's SoC under OpenSBI
1.5.1, unmodified, to a BusyBox 1.36.1 shell linked with musl 1.2.5, runs
a typed session (pipes, awk, sed, grep, find, files in tmpfs, shell
arithmetic) and powers off, on the reference model and on the pipeline's
RTL, with the same output from the first process on. All four sources
(OpenSBI, Linux, musl, BusyBox) are unmodified, fetched at fixed commits.
Built by the backup builder, 2026-12-09 (two runs). The out-of-order core
boots it but loses typed input (`REQUESTS.md`, 1).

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

`make linux-boot` (image md5 8569af0d6f7346966473c2c1928ea0cb; the build
is reproducible, so the same tree gives the same image and the same
counts):

| | to boot, run the 20-line session and power off |
|---|---|
| reference model | 78,428,222 instructions |
| RTL (the pipeline), Verilator, 32 MiB of RAM | 177,474,670 clock cycles; 0 typed bytes lost |
| out-of-order core (`OOO=1`), same SoC (`scripts/linux_boot.py --on ooo`, not in the gate) | 141,669,110 clock cycles, but 13 typed bytes lost and the session garbled from its tenth line (`REQUESTS.md`, 1); with the earlier image the kernel oopsed instead |

Both runs together took 125 s of wall-clock time on the cloud machine
with the image already built (sharing the machine with `make check`); a
build from nothing (fetching, musl, BusyBox, the kernel, OpenSBI) took
about 3 minutes.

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

## Not done

- On the out-of-order core Linux boots and runs the session but loses
  typed bytes (`REQUESTS.md`, 1): `--on ooo` shows it.
- No disk, no network, no framebuffer under Linux; no drivers were written.
