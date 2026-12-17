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
| `linux/kernel-net.config`, `linux/busybox-net.config`, `linux/rootfs-net/` | networking in the one-hart system (L2): IPv4 and six-bit SLIP; `slattach`, `ifconfig`, `nc`; `slip-answer` and its Lua `answer` ("Networking") |
| `scripts/linux_slip.py` | the host's end of the SLIP link: its frame for the session, the decoding and checking of Linux's |
| `scripts/linux_boottime.py` (`make linux-boottime`) | where the boot's instructions go, from the model's trace ("Boot time") |
| `scripts/web_build.py --linux` (`make web`), `scripts/web_linux_test.py` (`make web-linux-test`), `linux/tests/web.txt` | the one-hart image in a web page on the model, and its test ("In the browser") |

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
3b17def2a9e6bd97ef85bf9535200512, with Lua and networking and, since
2026-12-16, without the legacy ptys ("Boot time"); the build is
reproducible, so the same tree gives the same image and the same counts),
2026-12-16:

| | to boot, run the 26-line session (with the SLIP exchange) and power off |
|---|---|
| reference model | 71,261,567 instructions |
| RTL (the pipeline), Verilator, 32 MiB of RAM, typed at the board's rate | 227,496,555 clock cycles; 0 typed bytes lost |
| RTL (one out-of-order core), Verilator, 32 MiB of RAM, typed at the board's rate (`scripts/linux_boot.py --on ooo`, by hand, not in a gate; backup builder, 2026-12-17, same image) | 197,448,552 clock cycles; 0 typed bytes lost |

Both include the 30 million cycles (instructions on the model) of
silence before the host's frame ("Networking"). The image of 2026-12-15,
with the legacy ptys (md5 44d8e056a7bd39e179a89f27475e13bf): 101,230,131
instructions and 267,094,191 cycles; every figure below this paragraph
is from that image or an earlier one, as each says. With Lua but before
networking (md5 50b08a8e75449bc7654574295d8f02f8, 24 lines): 85,783,665
instructions and 196,048,356 cycles.

The image before Lua (md5 8569af0d6f7346966473c2c1928ea0cb, the 20-line
session) took 78,428,222 instructions and 177,474,670 cycles, typed at
the testbench's faster rate; on the out-of-order core, at that rate, 13
typed bytes were lost (`REQUESTS.md`, 1, answered: the rate, not the
core). With Lua in the image the pipeline too lost a byte at that rate
(at the first typed line, while an SBI call was under way), so since
2026-12-15 `linux_boot.py` types at the board's rate (`+uart_pause=2300`)
on both cores. The RTL's run took 5 min 10 s of wall-clock time at the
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

**The legacy ptys are off since 2026-12-16** (`CONFIG_LEGACY_PTYS=n` in
`linux/kernel.config`, the owner's suggestion; the first of "the biggest
costs" below, which is kept as it was measured): **to the first prompt
62,774,667 instructions before, 32,753,109 after**, both measured in the
fifty-seventh run by `make linux-boottime` on the two images built from
the same tree but for that line:

| phase, without the legacy ptys | instructions (model) | in OpenSBI | in the kernel | in user mode |
|---|---:|---:|---:|---:|
| OpenSBI, to the kernel's first line | 569,796 | 295,248 | 274,548 | 0 |
| the kernel, to "Run /init" | 27,167,338 | 3,324,893 | 23,842,445 | 0 |
| BusyBox's init and boot script, to the first prompt | 5,015,975 | 683,295 | 3,997,145 | 335,535 |
| **to the first prompt** | **32,753,109** | | | |

`pty_init` is now 4.1 million instructions (the Unix98 ptys' side and
the devices' names); the costliest initcall is `blake2s_mod_init` (8.7
million, 27% of this shorter boot), then `chr_dev_init` (4.7 million).
The kernel stamps "Run /init" at 0.952 s on the model (2.067 s before).
Every Linux test passes with it and no expected output changed: `make
linux-boot` on the model and the RTL ("Measured"), `make linux-smp` on
the model and four pipelines ("Several harts"), the browser's test ("In
the browser"). Linux on one and on four out-of-order cores was run
again on this image on 2026-12-17, by hand: one core passed ("Measured");
four failed first at the session's end on a race in the shutdown's
output, and passed once the session ended with `poweroff -f` ("Several
harts").

With the legacy ptys, measured 2026-12-15 on the image of that day (with
networking):

| phase | instructions (model) | in OpenSBI | in the kernel | in user mode |
|---|---:|---:|---:|---:|
| OpenSBI, to the kernel's first line | 569,601 | 295,248 | 274,353 | 0 |
| the kernel, to "Run /init" | 57,263,707 | 8,191,859 | 49,071,848 | 0 |
| BusyBox's init and boot script, to the first prompt | 4,941,359 | 669,013 | 3,943,654 | 328,692 |
| **to the first prompt** | **62,774,667** | | | |

On the RTL the kernel stamps "Run /init" at 2.566977 s, which is
69.3 million clock cycles from reset (2.066984 s on the model, where the
timer counts instructions: 55.8 million); so the pipeline boots the
kernel at about 1.24 cycles per instruction. Before networking the
kernel's phase was 52.1 million instructions: IPv4, netlink, SLIP and
the rest of the network's initcalls add 5.2 million (8%).

**The biggest costs:**

1. **`pty_init`: 34.2 million instructions, 54% of the boot.** tinyconfig
   leaves `CONFIG_LEGACY_PTYS=y` with 256 pairs, so the kernel registers
   512 BSD pseudo-terminal devices that nothing here uses (the shell has
   the console; Unix98 ptys are separate). Measured by building with
   `CONFIG_LEGACY_PTYS=n` (an experiment on the image before networking,
   not committed): the kernel's phase fell from 52.1 to 23.4 million
   instructions, `pty_init` to 3.8 million, the stamp at "Run /init" from
   1.88 to 0.82 s on the model. Not changed then because the four-hart
   system (X10) merges the same file; changed on 2026-12-16 with that
   system's test run again (above).
2. **BLAKE2s, the random pool's hash: 14.9 million instructions, 24% of
   the boot**, spread over every initcall that registers devices (20% of
   `pty_init`, 19% of `chr_dev_init`, 54% of `netlink_proto_init`) and,
   as 8.7 million (14%), `blake2s_mod_init`, which runs BLAKE2s's
   self-test at boot (`CONFIG_CRYPTO_MANAGER_DISABLE_TESTS` cannot be set
   without the crypto manager, which tinyconfig leaves out).
3. **OpenSBI during the kernel's boot: 8.2 million instructions (14% of
   that phase)**, mostly its trap handler: the core has no `time` CSR, so
   every `rdtime` traps to OpenSBI and is emulated, as are misaligned
   accesses (the kernel's own probe of them, `check_unaligned_access`,
   is 0.7 million).
4. `chr_dev_init` (the memory devices, 4.7 million, 7%); everything else
   under 2% each: `inet_init` 0.9 million, `memset`/`memcpy` (5% each,
   over the whole boot), `printk`'s formatting (`format_decode`,
   `vsnprintf`, 5%), the early page tables (`create_pgd_mapping`, 0.3
   million).

BusyBox's init and the boot script (`mount`, `hostname`, the banner
line, which runs `busybox | head | cut`) are 4.9 million, 8%.

## Networking (ROADMAP L2)

Linux on this SoC has one line to the world: the UART, which it reaches
only through SBI as its console (`hvc0`). A device of its own would be a
change to `soc/` and the reference model, so the network runs over that
line, as SLIP, the serial-line IP of the 1980s:

- **Linux's side** (`linux/kernel-net.config`, `linux/busybox-net.config`,
  `linux/rootfs-net/`, in the one-hart system only; the four-hart system
  of X10 is left as it was): IPv4 (no IPv6) and SLIP in its six-bit form
  (`CONFIG_SLIP_MODE_SLIP6`). The session's line `slip-answer` starts
  `nc -u -l -p 7 -e /usr/bin/answer`, then `slattach -p slip6
  /dev/console` (the console's line now carries SLIP), gives `sl0` the
  addresses 10.0.0.2 (Linux) and 10.0.0.1 (the host), waits for nc, gives
  the line back and prints `slip-answer: one datagram answered`.
  `/usr/bin/answer` is a Lua script: it reads the datagram, and writes
  one back with the kernel's release, the host name, the request and
  the sum of the squares to 100.
- **The host's side** (`scripts/linux_slip.py`) is no live program: the
  simulation's input is fixed before it starts. So the host sends what
  needs no answer from Linux to be built, a UDP datagram ("hello from the
  host", 10.0.0.1:40000 to 10.0.0.2:7, both checksums set), as a SLIP
  frame typed where `session.txt` has the line `<SLIP>`, after 30
  million cycles of silence (the testbench's and the model's
  `+uart_idle_unasked`: nothing on the line says when the link is up but
  the silence after it). Linux's frames are found in the console's
  output afterwards, decoded, their IPv4 and UDP checksums checked, and
  each replaced by a line saying what it carried; that line is in
  `session.expected`, the same on the model and the RTL (a frame's text
  is not: the IPv4 identifier comes from the kernel's random numbers).
- **Why six-bit SLIP:** the line is a console too. The testbench and
  the model end the run at the byte 0x04, OpenSBI puts a carriage return
  before every newline it sends, and the typed notation cannot give
  every byte; six-bit frames (`p`, then each 6 bits as a character from
  `0` to `o`, then `p`) are printable both ways.
- **Why UDP, not a web server:** a TCP connection needs the host to
  answer Linux's SYN-ACK, which holds a random sequence number, so the
  host's side would have to be a live program beside the simulation
  (a change to the testbench and the model's input). A datagram answered
  is the most that fixed input can carry.
- **Shown to fail** (2026-12-15): with one bit of the host's UDP checksum
  flipped, Linux drops the datagram (no answer, the run times out at 400
  million instructions and the comparison fails at the frame's line);
  `linux_slip.describe` reports a reply with a flipped bit as "bad UDP
  checksum" (tried on a frame it made). Two mistakes on the way, both
  caught by the run: the shell's `read` takes a datagram one byte at a
  time and the rest of it is lost (hence Lua), and the host's frame came
  before the link was up when the silence before it was the prompt's 2
  million cycles.

## In the browser (ROADMAP W2)

`make web` writes, beside the operating system's page, `build/web/linux.html`
(`scripts/web_build.py --linux`; 3.6 MiB, one file, no network): the
same page and the same model compiled to WebAssembly (`web/`,
web/README.md), booting the one-hart image above with its 32 MiB of RAM,
with a terminal to type into. **It runs the reference model, not the
Verilog,** and says so at the top. The page has no disk (Linux here has
no driver for it) and the screen stays black (no framebuffer driver).

`make web-linux-test` (`scripts/web_linux_test.py`, in `make check-long`
after `linux-boot`) loads the page in headless Chromium, types the four
lines of `linux/tests/web.txt` on its keyboard (`uname -a`, shell
arithmetic, a Lua one-liner, `poweroff`), each after the prompt and then
silence; the run must power off, and the console from "Run /init" on,
with the kernel's stamps hidden, must equal that of the model on the
command line with the same lines typed.

**Boot time, measured 2026-12-16** in headless Chromium 158 (Playwright)
on the cloud machine with nothing else running (a 2.3 GHz Xeon, four
processors), from loading the page to the shell's first prompt, two
loads each: **7.6 and 8.1 s** (4.4 to 4.8 million instructions a
second); with the legacy ptys, the image of the day before, 15.3 and
16.5 s. Beside the quick gate at the lowest priority it was 25 to 38 s.
No other browser has run it.

**Four cores in the page (ROADMAP W3, part 5; 2026-12-16).** `make web`
also writes `build/web/linux4.html`: the model with `+harts=4` booting
the four-hart system of "Several harts" above, reached by a link from
the two other pages. 138,800,000 instructions (the four harts' steps
together) to the shell's first prompt, **37.0 s** in the same headless
Chromium on the idle cloud machine; a bar shows the boot's progress.
`make web-linux-test` runs it second: `nproc` must answer 4 and the
console from `/init` on must equal the command line's model's with
`+harts=4`. web/README.md, "Linux on four cores", has the rest.

**Shown to fail** (fifty-seventh run, by hand, each put back): a key
lost after every space in `web/ref_web.c` ("the consoles differ at line
11 from /init: page '$ uname a', command line '$ uname -a'"); the page
built with 16 MiB of RAM (no prompt within the time allowed, shortened
to four minutes for the trial: "timed out before step 0"). A change
that is not a fault passed, as it should: keys typed 100 instructions
apart, not 2,340 (the model takes a byte when the receiver is free, so
none is lost).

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
and is run by hand (28 minutes with the build on an idle machine,
2026-12-17).

Measured. Every row is the image without the legacy ptys ("Boot time";
fifty-seventh run, 2026-12-16, md5 8df89f8c966c1e1367c8e621ea8cf5e4).
On the image before that (fifty-first run, md5
5589d6563bcf520235d6211a6552e1f8), with the plain `poweroff`, the model
took 736,839,665 instructions, four pipelines 278,411,732 cycles (1.80
and 0.54 s, 3.33) and four out-of-order cores 173,663,144 cycles (0.78
and 0.24 s, 3.25):

| four harts | to boot, run the session and power off | four jobs one after another | at once | speed-up |
|---|---|---|---|---|
| reference model, the session ending `poweroff -f` (2026-12-17) | 362,943,057 instructions | (1.02 s) | (0.30 s) | not a measurement: the model's time counts every hart's instructions |
| four pipelines, Verilator, the session ending `poweroff -f` (2026-12-17) | 151,410,428 clock cycles | 1.88 s | 0.54 s | **3.48** |
| reference model, the session ending with the plain `poweroff` (before 2026-12-17) | 580,151,929 instructions | (1.02 s) | (0.30 s) | as above |
| four pipelines, the plain `poweroff` | 206,064,600 clock cycles | 1.88 s | 0.54 s | **3.48** |
| four out-of-order cores, Verilator, the session ending `poweroff -f` (`make linux-smp-ooo`, by hand, 2026-12-17) | 79,742,068 clock cycles | 0.78 s | 0.24 s | **3.25** |
| four out-of-order cores, the plain `poweroff`: **the session FAILED at its end** (below) | 134,205,499 clock cycles | 0.78 s | 0.24 s | 3.25 |

**Four out-of-order cores on this image (backup builder, 2026-12-17):
`make linux-smp-ooo` failed first, on a race in the shutdown's output and
nothing else, and passed once the session ended with `poweroff -f`.** Run twice (the second with `-v` to keep the console;
Verilator is deterministic, the same count both times), 53 minutes each
on an idle machine: "FAILED after 134205499 clock cycles / differs from
smp.expected at line 34: got '$ ', expected ''". It booted 4 CPUs, ran
the session to the end with `nproc` 4 and the four jobs right both
ways, lost no byte and powered off; the speed-up of that row is from its
`TIMES 78 24`. After `poweroff` the shell's prompt came before init's
"Sent SIGTERM" where the model's comes before "Sent SIGKILL": the race
the main builder found in the browser's four-hart page and avoided there
with `poweroff -f` ("In the browser"). Evidence:
`REQUESTS.md`, 6. **Since then `linux/tests/smp.txt` ends with
`poweroff -f`** (not through init, as the browser's session does; the
power-off is still checked), `smp.expected` written again from the model
(those five shutdown lines become one), and `make linux-smp` passes with
it on the model and four pipelines (the first two rows). **`make
linux-smp-ooo` passes with it** (the fifth row; 28 minutes of wall-clock
time with the image's build, on an idle machine, on `claude/wip-opus`
at `51a7866`): "booted to the shell, 7 lines typed, powered off;
79742068 clock cycles; four jobs one after another 0.78 s, at once 0.24
s of the system's time: speed-up 3.25".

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
  main builder's twenty-first run (142,676,690 clock cycles with the
  20-line session; `REQUESTS.md`, "Done", and docs/OOO.md, "Linux on this
  core"), and again on 2026-12-17 on today's image with the 26-line
  session, Lua and the SLIP exchange (197,448,552 clock cycles, 0 bytes
  lost; "Measured"; 13 minutes of wall-clock time on an idle machine).
- Four out-of-order cores under Linux are not in a gate either (`make
  linux-smp-ooo`, by hand, 28 minutes: "Several harts"); it passes on
  this image since the session ends with `poweroff -f` (2026-12-17).
- No disk and no framebuffer under Linux; no drivers were written. The
  network is UDP over SLIP on the console's line, with a fixed host
  ("Networking"); no TCP, no live host.
