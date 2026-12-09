# Linux on the SoC (ROADMAP L1, begun)

Mainline Linux 6.12, unmodified, boots on this project's SoC under OpenSBI
1.5.1, unmodified, to a shell, and powers off when told. Begun 2026-12-09
by the backup builder; **not finished**: the shell is a small program of
this project's (`linux/init/init.c`), not BusyBox, because no C library for
rv32 Linux could be built here (PROGRESS.md, Blocked).

## What is where

| | |
|---|---|
| `scripts/linux_build.py` (`make linux`) | fetches OpenSBI v1.5.1 and Linux v6.12 from GitHub at fixed commits into `build/linux/src` (shallow clones, checked against the commits, never changed), builds everything with LLVM 15, writes `build/linux/linux.hex` |
| `linux/opensbi/` | an OpenSBI platform for the SoC, built with `PLATFORM_DIR` (OpenSBI's tree is not changed) |
| `linux/kernel.config` | merged into `make tinyconfig`; the initramfs is built into the kernel |
| `linux/rv32soc.dts` | the device tree: one hart, Sv32, 32 MiB of RAM |
| `linux/init/init.c` | the first process: mounts `/proc` and `/sys`, a shell with `echo ls cat cd pwd mkdir uname poweroff` |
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

## Measured

| | instructions or cycles to boot, run the session and power off | time on this machine |
|---|---|---|
| reference model (`make linux-boot`) | about 52 million instructions | about 11 s |
| RTL, Verilator, 32 MiB of RAM | 70,177,886 clock cycles for a shorter session (three commands and power-off), with an earlier build of the image; the full session does not pass on the RTL (below) | 38 s |
| out-of-order core (`OOO=1`), same SoC | the kernel oopses 1.3 s into the boot (`REQUESTS.md`, 1) | |

## Typed input on the RTL: an open problem

The SoC's UART holds one received byte, and the testbench types a byte
every 2,340 clock cycles. Linux reads the console through SBI only when its
poll timer fires, so at first all but one byte per poll were lost on the RTL
(the reference model's receiver never loses a byte, so the model did not
show it). The platform now takes the UART's receive interrupt in machine
mode into a buffer of 256 bytes, and also drains the receiver while it waits
for the transmitter. That made most sessions on the RTL work, but **not
all: depending on the timing (changing the firmware's code moved it),
bytes at the start of a typed line are still sometimes lost by the UART
(overrun)**, which means the receive interrupt was not served within a
byte's time. Not explained yet. The core takes machine interrupts in
supervisor mode as the specification says (`rtl/rv32_csr.v`), and its WFI
does not sleep. To see it: OpenSBI prints a line at the first lost byte
(the interrupted pc and the time) and, at power-off, how many bytes were
lost; `linux/tests/session.expected` requires none.

With the image built reproducibly (`scripts/linux_build.py` fixes the
kernel's build number, time, user and host), the failure is the same every
time: the first seven lines of the session pass on the RTL and the eighth
loses bytes, its newline among them. The first late interrupt came while
Linux was reading the time (`rdtime`, emulated by OpenSBI, so a trap every
few instructions), and once a byte arrived twice. Both are written up for
the main builder in `REQUESTS.md`, 2; the backup builder may not change
the design and could not narrow it further.

## Not done (L1's "Done when" is not met)

- **BusyBox.** The cloud machines cannot reach busybox.net or musl's own
  git server, and building musl from a GitHub mirror and installing Zig
  (which carries musl) from PyPI were refused by the session's safety
  policy. A C library for rv32 Linux is what is missing; with one, BusyBox
  builds with the same LLVM.
- `make linux-boot` is not in `make check`: it fetches sources over the
  network and takes minutes to build; it belongs there once L1 is done.
- No disk, no network, no framebuffer under Linux; no drivers were written.
