# Roadmap

Work top to bottom. A milestone is done only when its **Done when** line is
true and its checks are part of `make check`. Tick the box, then move on.
Targets marked "aim" are goals to measure against, not gates.

## CPU

- [x] **M0 - Baseline.** Single-cycle RV32I core, Verilator + Icarus harness,
  official riscv-tests `rv32ui` bodies in a bare environment.
  *Done when:* `make check` passes (42 of 43 rv32ui; `ma_data` waits for M3).

- [x] **M1 - Reference model and differential testing.**
  - `ref/`: an instruction-set simulator in plain C (no dependencies) that
    loads the same hex images and prints the same `RESULT` line. It is the
    golden model from here on; extend it with every later feature.
  - Retire trace: the core exposes RVFI-style signals (valid, pc, insn,
    rd, rd value, memory address/mask/data, next pc). The testbench writes one
    line per retired instruction with `+trace=<file>`; the reference model
    writes the same format. `scripts/difftest.py` reports the first mismatch.
  - `scripts/gen_random.py`: seeded generator of random legal programs
    (arithmetic, forward branches, bounded loops, loads/stores in a data
    region, jumps).
  *Done when:* `make check` also runs the ISA suite on the reference model and
  a fixed set of at least 200 random seeds with zero trace mismatches, and
  five different injected RTL bugs were each caught (listed in PROGRESS.md).

- [x] **M2 - Five-stage pipeline.** IF/ID/EX/MEM/WB with forwarding, load-use
  stall and branch flush. Memories become synchronous-read (block-RAM
  friendly) behind a valid/ready interface, and the testbench can insert
  random wait states. Write `docs/ARCHITECTURE.md` with a pipeline diagram.
  Remove the single-cycle core once the pipeline passes everything.
  *Done when:* all M1 checks pass on the pipeline, with and without random
  memory stalls.

- [x] **M3 - Privileged architecture.** Zicsr; machine-mode traps (illegal
  instruction, ecall, ebreak, misaligned and access faults); `mret`, `wfi`;
  the standard M-mode CSRs including `mcycle`/`minstret`; timer, software and
  external interrupts with a CLINT-style timer.
  Steps (added by the agent; the Done-when line is unchanged):
  - [x] Zicsr, machine-mode CSRs, synchronous exceptions, `mret`, `wfi` as a
    no-op; `rv32ui` in the `p` environment; random programs with CSR
    instructions and exceptions.
  - [x] Hardware support for misaligned loads and stores. `rv32ui/ma_data`
    requires them to succeed; `tests/isa_skip.txt` is now empty.
  - [x] Interrupts: `mip`/`mie`, timer/software/external inputs, vectored
    `mtvec`, CLINT-style timer in the testbench; random programs with
    randomly timed interrupts against the reference model. (`wfi` stays a
    no-op, which the spec allows: `rv32mi/illegal` executes it with nothing
    pending on a machine-mode-only core and must get past it.)
  - [x] PMP: 4 entries by default (parameter), TOR/NA4/NAPOT, locking,
    enforced on fetches, loads and stores. `rv32mi` is in
    `tests/isa_suites.txt`.
  *Done when:* `rv32ui` runs in the official `p` environment with no skips,
  `rv32mi` passes, and random programs with randomly timed interrupts match
  the reference model.

- [x] **M4 - M extension.** Multiply and divide (iterative divider;
  multiplier selectable between single-cycle and multi-cycle).
  *Done when:* `rv32um` passes and the random generator covers M.

- [x] **M5 - SoC and C programs.** `soc/`: RAM, UART, timer, GPIO, documented
  memory map. `sw/`: crt0, linker script, small libc (printf, memcpy, ...).
  Run Hello World and the programs in `third_party/riscv-tests/benchmarks`,
  plus CoreMark if its source can be obtained.
  Steps (added by the agent; the Done-when line is unchanged):
  - [x] `soc/` with RAM, UART transmitter, CLINT-style timer and GPIO;
    memory map in `docs/SOC.md`; `sw/common` (crt0, linker script, small
    libc); Hello World in C on both simulators, in the gate (`make hello`).
  - [x] UART receiver and its interrupt; `sw/echo` reads lines the
    testbench types, by polling and by interrupt (`make soc-test`).
  - [x] Dhrystone (the vendored source, unmodified) on the simulated SoC;
    `make bench` prints DMIPS/MHz after verifying the program's output;
    numbers in the README.
  - [x] The other programs in `third_party/riscv-tests/benchmarks` that
    this core can run: median, multiply, qsort, rsort, towers, vvadd,
    memcpy and spmv (with software floating point), each verifying its own
    result, in `make bench`. Left out, with reasons in
    `sw/rvbench/benchmarks.txt`: mm (needs a fuller C library), mt-*
    (several harts), vec-* (vector extension), pmp (user mode).
  - [x] CoreMark: vendored unmodified into `third_party/coremark` with its
    licence, port in `sw/coremark`, in `make bench`. The figure is from a
    short simulation and is not a reportable CoreMark score; a real one
    needs a ten-second run on the board (M9).
  *Done when:* `make bench` prints Dhrystone DMIPS/MHz (and CoreMark/MHz if
  available) from simulation, and the README shows those numbers.

- [x] **M6 - A and C extensions.** Atomics and compressed instructions, giving
  RV32IMAC_Zicsr_Zifencei.
  Steps (added by the agent; the Done-when line is unchanged):
  - [x] A: LR.W, SC.W and the nine AMOs in the core and the reference
    model; `rv32ua` in `tests/isa_suites.txt`; directed tests; the random
    generator emits all of them.
  - [x] C: a fetch unit that works in 16-bit parcels, an expander in front
    of the decoder, core parameter `RVC` (default 1); `rv32uc` in
    `tests/isa_suites.txt`; directed tests; random programs are assembled
    as RV32IMAC and emit every RV32C instruction explicitly; the SoC
    programs and benchmarks also run compiled to compressed code.
  - [x] `make norvc` (in `make check`): the core built with `RVC = 0`,
    where the tests of misaligned-jump traps still apply.
  *Done when:* `rv32ua` and `rv32uc` pass and the random generator covers both.

- [x] **M7 - Performance.** Branch prediction (BTB, direction predictor,
  return stack) and any pipeline changes that pay for themselves. Keep a
  change only if the benchmarks improve and every check still passes; record
  before/after in PROGRESS.md.
  Steps (added by the agent; the aim is unchanged):
  - [x] Profile first: where the cycles of Dhrystone and CoreMark go
    (PROGRESS.md, 2026-12-06, third run).
  - [x] Library: word-at-a-time `strcpy`, `strcmp`, `strlen`, `memcpy`,
    `memset` in `sw/common/libc.c`, tested by `sw/strtest`.
  - [x] Static branch prediction in ID (`BPRED`): JAL and backward branches
    cost no cycle when predicted right. Cycle budgets in
    `tests/perf_budget.txt` make `make bench` fail if a gain is lost.
  - [x] The iterative multiplier (45% of CoreMark's cycles in the
    configuration that fits the board): four bits per cycle (`MUL_BITS`)
    and a short cut when an operand is below 2^16; the divider skips the
    leading zeros of dividends below 2^16 and 2^8. CoreMark 1.523 to 2.541
    iterations/s per MHz, Dhrystone 1.062 to 1.176 DMIPS/MHz.
  - [x] Jumps to 32-bit instructions at 2 mod 4 (compressed code): the extra
    lost cycle cannot be removed in the fetch unit; compressed programs are
    compiled with their jump targets on word boundaries instead. Compressed
    CoreMark 2.467 to 2.503 iterations/s per MHz, Dhrystone 1.125 to 1.161
    DMIPS/MHz, for 2% more code.
  - Moved to M9, because both are decisions about LUTs and timing that only
    place and route can inform (they are listed there): dynamic prediction
    (counters, return stack; the possible gain is measured in
    `docs/ARCHITECTURE.md`, "Branch prediction"), and the load-use cycle
    (6% of Dhrystone's cycles; removing it needs a path from the data bus
    through the ALU).
  *Aim:* at least 2.5 CoreMark/MHz or 1.5 DMIPS/MHz. Reached on the first
  count, in the configuration that fits the board: 2.541 CoreMark
  iterations/s per MHz (2.503 with compressed code; simulation, not a
  reportable score). Dhrystone is at 1.176 DMIPS/MHz, short of the second.

- [x] **M8 - Formal verification.** Add a full RVFI port and run
  YosysHQ riscv-formal (yosys + SymbiYosys + a solver). If the tools cannot
  be installed, record that under Blocked and instead widen the differential
  testing (longer runs, coverage report of instruction and hazard pairs).
  Steps (added by the agent; the Done-when line is unchanged):
  - [x] Retire port completed to what RVFI needs (source registers and
    their values); `formal/wrapper.sv` for riscv-formal.
  - [x] `make formal`, in `make check`: riscv-formal's 62 instruction checks
    for RV32IC and its `reg`, `pc_fwd`, `pc_bwd`, `unique` and `causal`
    checks, bounded to 20 cycles (details and limits in `docs/FORMAL.md`).
    SymbiYosys could not be used on the build machines (the blocker is in
    `docs/FORMAL.md` and under Blocked in PROGRESS.md); the same jobs run
    through yosys and ABC directly.
  - [x] The fallback as well, since the bounded proof leaves out M, A, CSRs
    and long runs: `make coverage` in the gate (every instruction, 645
    forwarding situations, 288 instruction pairs in the random programs'
    traces), and `make random-long` (5,000 more programs), which found a
    bus-protocol bug.
  - Known limit: the formal checks do not cover the M instructions
    against a real multiplier, riscv-formal's CSR checks or liveness
    (`docs/FORMAL.md`, under "What is proved", says what is not); a full run builds one
    model for each check and one for its reach job.
  *Done when:* the riscv-formal instruction and consistency checks pass, with
  a `make formal` target, or the blocker is documented and the fallback is in.

- [x] **M9 - Tang Nano 9K.** The owner's board is a Sipeed Tang Nano 9K
  (see "Target board" in CLAUDE.md). Synthesize with the open-source Gowin
  flow (yosys `synth_gowin`, nextpnr for Gowin, apicula `gowin_pack`).
  `fpga/tangnano9k/`: top level with the 27 MHz clock, reset button, UART over
  the on-board USB bridge and the 6 LEDs; a constraints file; a UART
  bootloader in block RAM so programs load without re-flashing; and
  `docs/FPGA.md` with exact step-by-step commands for the owner to build,
  flash with openFPGALoader and see Hello World on the serial port. The agent
  cannot touch the hardware, so everything up to the bitstream must be proven
  in simulation, including a gate-level or post-synthesis simulation of the
  top level booting over UART.
  Carried over from M7, to decide once there are real LUT and timing
  figures: dynamic branch prediction (counters, return stack), and removing
  the load-use cycle.
  Steps (added by the agent; the Done-when line is unchanged):
  - [x] `fpga/tangnano9k/`: top level, constraints with every pin taken from
    Sipeed's published example files; boot ROM in the SoC with a UART
    bootloader (`sw/boot`); `scripts/upload.py`; `docs/FPGA.md`.
  - [x] `make synth`: bitstream and report. 6,162 of 8,640 LUT sites
    (28.7% spare), 1,487 flip-flops, 18 of 26 block RAMs, 38.49 MHz against
    27 (36.00 and 36.42 on two other seeds).
  - [x] `make board-test` and `make board-gate`, in `make check`: the top
    level loading programs over its UART, as RTL and as the netlist after
    synthesis.
  - [x] The two items carried over, decided with the figures: not now.
    Both would add delay where the critical path ends, and M10 needs LUTs
    and block RAM first; there is room to reopen them after M10
    (`docs/FPGA.md`, "Other configurations").
  - **Known limit, and not the agent's to do: the design has never run on
    a board** (the one box the owner keeps open, for January). `README.md`, "Needs owner". If it does not work there, this
    milestone is open again.
  - Known limit: the board builds use the slow multiplier. The
    single-cycle one (`MUL_FAST=1`) is 210 LUT sites smaller there, in a
    DSP block, but no simulation model of that block was written, so it
    was never switched on (`docs/FPGA.md`, "Other configurations").
  *Done when:* `make synth` produces a bitstream and reports LUTs, flip-flops,
  block RAMs and fmax for the GW1NR-9, the design fits with at least 15% of
  LUTs spare, timing is met at the chosen clock, and the README shows the
  numbers.

- [x] **M10 - Showpiece demo.** A framebuffer peripheral and an original
  graphical demo program written for this project (for example a Mandelbrot
  zoom and a spinning 3D object). In simulation the testbench dumps frames as
  images; put an animated capture in `docs/` and the README. Then make the
  same demo drive the Tang Nano 9K's HDMI connector (DVI/TMDS output generated
  in the FPGA), sized to fit the board's block RAM, with flashing steps added
  to `docs/FPGA.md`.
  Steps (added by the agent; the Done-when line is unchanged):
  - [x] `soc/soc_video.v`: framebuffer of 160 x 120 pixels, sixteen colours
    through a palette, 720x480p timing (pixel clock 27 MHz, the board's
    oscillator); `sw/fbtest`; the testbenches record frames from the video
    signals (`tb/video_capture.v`); `make video-test` in the gate.
  - [x] `sw/demo`: Mandelbrot zoom and a spinning shaded cube, written for
    this project. `make demo` records its 48 pictures from the simulated
    video output and requires each to equal, pixel for pixel, the same C
    source run on the host; `docs/demo.gif`. `make demo-quick` (4
    pictures) is in the gate.
  - [x] `fpga/tangnano9k/tn9k_video_top.v`: the board design with DVI on
    the HDMI connector (PLL, TMDS encoders, serialisers). `make synth`
    builds it too: 6,781 of 8,640 LUT sites (21.5% spare), 23 of 26 block
    RAMs, 36.68 MHz against 27. `make board-test` and `make board-gate`
    decode its HDMI pins with a DVI receiver in the testbench, as RTL and
    as netlist. Steps for the board in `docs/FPGA.md`, "Video".
  - Known limit: the whole picture demo has not been run on the board
    design in simulation (it would take about an hour and a half there;
    `sw/fbtest` is what runs on it), only on the SoC. And, as with M9,
    nothing has been on a board.
  *Done when:* `make demo` regenerates the frames from simulation, and the
  HDMI build passes synthesis, place-and-route and timing. If the HDMI build
  cannot be made to fit or meet timing, document why and keep the simulated
  demo.

## January kit (after M10, before the operating system)

- [x] **K1 - January kit.** As specified in CLAUDE.md, "The board arrives in
  January 2027": `january/` with prebuilt bitstreams, the ladder of bring-up
  tests, verified fallbacks and `START_HERE.md`. Keep it current afterwards.
  Steps (added by the agent; the Done-when line is unchanged):
  - [x] Ladder steps 1 to 3 (`january/src/`: blink, UART echo, block RAM
    test without a processor), simulated as RTL and as netlists; steps 4
    and 5 are the two board designs.
  - [x] `january/bitstreams/` (8) and `january/programs/` (6) with
    manifests; `make january` rebuilds them, `make january-test` in the
    gate, which also fails when the sources have changed since.
  - [x] Fallbacks (`fpga/tangnano9k/tn9k_fallbacks.v`): RAM in blocks of
    2,048 x 8, no block RAM at all, half the clock; each built, and
    simulated as RTL (in the gate) and as netlist (`make fallback-gate`).
  - [x] `january/START_HERE.md` with the handoff section.
  - [x] `make january` after every change to the design: the gate
    insists (`january-test` fails until the kit is rebuilt and
    committed). The further ladder step came with S7: step 6, the
    monitor from ROM (`january/bitstreams/step6_demo.fs`).
  - Known limit: the operating system itself is not a ladder step; it
    needs more memory than the board's block RAM (S7's notes in
    `january/START_HERE.md`).
  *Done when:* every bitstream in `january/` is rebuilt by one make target,
  each ladder step passes in simulation as RTL and as synthesized netlist,
  and the fallbacks pass the same.

## The operating system (after K1)

The goal is an OS a stranger can sit down at and use, not a toy kernel. The
full system targets simulation and the browser demo, with as much memory as
it needs; a cut-down build for the Tang Nano 9K comes last. Every stage adds
its tests to `make check` (or to a separate `make os-check` that `make check`
calls if time allows; otherwise it must run at the end of every run that
touched the OS).

- [x] **S0 - Supervisor mode and virtual memory in the core.** User and
  supervisor modes, Sv32 paging with a TLB, the S-mode CSRs, trap
  delegation, `sret`, `sfence.vma`, in the core, the reference model and
  the random program generator. Selectable by parameter so the small
  board build is unaffected.
  Steps (added by the agent; the Done-when line is unchanged):
  - [x] Core parameter `SUPERVISOR` (default 0: machine mode only, as
    before; the board designs are built that way). With 1: the three
    modes, `mstatus` SIE/SPIE/SPP/MPP/MPRV/SUM/MXR/TVM/TW/TSR, `medeleg`,
    `mideleg`, the counter-enable registers, the supervisor CSRs, SRET,
    SFENCE.VMA, PMP below machine mode; in the reference model too
    (`+smode=1`).
  - [x] Sv32: `rtl/rv32_mmu.v`, a TLB of 16 entries (pages and megapages)
    and a page-table walker that reads through the data bus. The A and D
    bits are never written by the core: an access that needs one set is a
    page fault (`docs/ARCHITECTURE.md`, "Privilege modes and paging").
  - [x] `rv32si`, and `rv32ui`, `rv32um`, `rv32ua`, `rv32uc` in the
    official `v` environment (vendored unchanged into
    `third_party/riscv-tests/env/v`), in `tests/isa_suites.txt`.
  - [x] `scripts/gen_random_s.py`: random programs in machine, supervisor
    and user mode under paging, with page faults of every kind, PMP,
    delegation and interrupts; `make smode`, in `make check`, on both
    simulators, with and without bus wait states, and once more with a
    TLB of two entries. 49 bugs injected into the new logic are each
    caught (`tests/mutants.txt`, the `s_` ones).
  - Known limit: the supervisor
    timer and external interrupts have no inputs (they are `mip` bits for
    machine-mode software to set, which is what the firmware of S1 does);
    no address-space identifiers; nothing of this is covered by the formal
    checks or has been synthesized. (The SoC passes `SUPERVISOR` on since
    S1.)
  *Done when:* `rv32si` and the virtual-memory (`v` environment) runs of the
  official tests pass, and random programs running under paging with page
  faults and interrupts match the reference model.

- [x] **S1 - Kernel.** Unix-style kernel in C: each process in its own
  address space, preemptive scheduling, `fork`/`exec`/`wait`/`exit`, pipes,
  signals enough to kill a process, file descriptors, demand-zero and
  copy-on-write pages if time allows. A user program that crashes, loops
  forever, or touches memory it does not own must not harm the system.
  Steps (added by the agent; the Done-when line is unchanged):
  - [x] `os/fw`: machine-mode firmware. It turns the SoC's timer and UART
    interrupts into supervisor interrupts and serves four calls with the
    legacy SBI's numbers (timer, put and get a character, shut down); PMP
    closes its memory to the kernel.
  - [x] `os/kernel`: Sv32 address spaces with the kernel in the upper half
    of each; `fork` (copy-on-write), `exec` (ELF, programs built into the
    image until S2), `exit`, `wait`, `kill`, `pipe`, `dup`, `sbrk`
    (demand-zero heap and stack), `sleep`; round-robin time slices from
    the timer; a console with line editing (`docs/OS.md`).
  - [x] The SoC passes `SUPERVISOR` to the core; the reference model can
    be the whole SoC (`+soc=1`: timer, UART, GPIO), so the same image boots
    on it and on the RTL.
  - [x] `os/user/ktest.c`, 20 tests run as the first process: every system
    call, then 30 forbidden actions that must each end the process with
    the right signal, system calls with pointers the caller has no right
    to, memory exhaustion, a fork bomb; free pages are counted after every
    test. `make os-check`, in `make check`: on the reference model and on
    the RTL (Verilator; Icarus runs a short session, `os/user/smoke.c`).
    33 bugs injected into the kernel and firmware are each caught
    (`tests/os_mutants.txt`, `make os-mutants`).
  - [x] Done since, in S3: control-C (SIGINT to the foreground group),
    process groups and `&` jobs (`docs/OS.md`, "Signals" and the shell).
  - Known limit: a signal ends the process or is refused; no handler
    is ever run. The supervisor timer and the console go through
    firmware calls, a character at a time.
  *Done when:* scripted tests of every system call pass, and tests that
  deliberately crash and misbehave prove the isolation.

- [x] **S2 - Filesystem and block device.** A simulated block device in the
  SoC (and SD card over SPI for the board later), with an on-disk
  filesystem that has directories and survives a reboot. A consistency
  checker run by the tests after stress runs and after simulated power
  loss.
  Steps (added by the agent; the Done-when line is unchanged):
  - [x] The disk: memory that keeps its contents, at `0x3000_0000`, its
    size at `0x1002_0000` (`docs/SOC.md`); SoC parameter `DISK` and ports
    to a memory outside it, which `tb/tb_soc.v` provides; the same device
    in the reference model; both can end a run after the n-th word
    written to the disk (a power loss).
  - [x] `os/kernel/fs.c`: 1 KiB blocks, inodes with direct, indirect and
    double-indirect blocks, directories, hard links, a write-ahead log
    with a checksum so that every system call's change is all or
    nothing, nameless files freed at start; `open` (create, truncate,
    append), `lseek`, `stat`, `fstat`, `mkdir`, `chdir`, `link`,
    `unlink`; `exec` from the disk (`docs/OS.md`, "Filesystem").
  - [x] `scripts/osfs.py`: `mkfs` and the consistency checker, on the
    host. `scripts/os_fs_test.py`, in `make os-check`, on the reference
    model and on the RTL: reboot, stress, power loss (64 cuts on the
    model, 18 on the RTL), log entries written by hand.
  - [x] 27 bugs injected into the filesystem are each caught
    (`tests/os_mutants.txt`, the `fs_` ones; `make os-mutants`).
  - Known limit: the checker does not repair anything the kernel would
    not (a disk damaged otherwise is reported, not mended); no RTL
    mutants for the SoC's disk decoding; no SD card (S7).
  *Done when:* a test writes files, reboots the simulated machine, and
  reads them back; the stress and power-loss tests leave a filesystem the
  checker accepts or repairs.

- [x] **S3 - Userland.** A C library sufficient to compile existing
  software. A shell with pipes, redirection, job control basics and
  scripts; the usual tools (`ls`, `cat`, `cp`, `mv`, `rm`, `mkdir`, `grep`,
  `wc`, `head`, `ps`, `kill`, ...); a full-screen text editor.
  Steps (added by the agent; the Done-when line is unchanged):
  - [x] In the kernel: process groups (`setpgid`, `killpg`), SIGINT and
    SIGTERM refusable (`sigign`), the console as a terminal (`consctl`:
    raw mode, the group in front, control-C), `procinfo` for `ps`; tested
    in `os/user/ktest.c` (21 tests now) and by 11 more mutants.
  - [x] `os/libc`: standard headers and a C library (system calls,
    strings, `malloc`, buffered `stdio`, `printf` without floating point,
    `strtol`, `qsort`, `setjmp`, directories). `os/user/init.c`.
  - [x] `os/bin/sh.c`: pipelines, lists, redirection, quoting, variables,
    `$(...)`, `$((...))`, patterns, `if`/`while`/`for`, scripts, jobs
    (`&`, `jobs`, `fg`, `wait`, `kill %N`, control-C for the job in front).
  - [x] 22 tools in `os/bin` and the editor `os/bin/edit.c`.
  - [x] `make os-test` (`scripts/os_session.py`), in `make os-check` and so
    in `make check`: six typed sessions on the reference model and on
    the RTL (Verilator; Icarus the shortest), console output compared
    byte for byte, the editor's screens too, the disk checked afterwards.
    One of them runs `os/bin/libtest.c`, which tests the C library
    function by function.
    For it the testbench and the reference model learnt to type when the
    system is ready (`+uart_idle`, `tb/tb_soc.v`). 52 userland mutants
    (`u_`), each caught.
  - [x] Done since, in S6: a person can sit at the system, in the
    browser demo (`make web`; the reference model, not the Verilog).
  - Known limit: the shell has no control-Z/`bg`, functions, `case` or
    here-documents. There are no signal handlers and no `scanf`. (What
    S4 needed of the library was added there: see S4.)
  *Done when:* `make os-test` boots, runs scripted sessions that use pipes,
  redirection and the editor, and checks the output.

- [x] **S4 - Real software.** Port a scripting language (Lua preferred) by
  compiling its unmodified source against the C library. A user must be
  able to write a program in the editor, save it and run it, all inside
  the OS. If its source cannot be obtained in the cloud environment, record
  that under Blocked and write a small interpreter for this project
  instead.
  - [x] Lua 5.4.7, unmodified, in `third_party/lua` (from the Lua team's
    repository on GitHub; www.lua.org cannot be reached from here). Its 33
    source files compile against `os/libc` and link into `lua`, 230 KiB.
  - [x] What the C library lacked: doubles to text and back, exactly
    (`float.c`); `math.h` (`math.c`); time without a clock, locale,
    `signal`, `system`, temporary files (`extra.c`); an environment
    (`exec` passes `envp`; `getenv`, `setenv`; `export` in the shell); 32
    open files; streams that report misuse; and an allocator whose cost
    does not grow with the number of blocks (`malloc.c`; the old one
    walked every block at every call, and Lua's tests did not finish).
    Each with tests of its own, on the host where a host can be the
    judge (`make fp-host`, `make malloc-host`) and inside the system
    (`libtest`, 15 groups).
  - [x] `make lua-test` (`scripts/os_lua_test.py`), in `make os-check`
    and so in `make check`: **all 31 files of Lua's own test suite**, each
    run inside the system from the shell in the suite's portable mode
    (`_port`, `_soft`), on the reference model; six short ones on the RTL
    in Verilator as well; and two sessions with Lua on the disk, on both,
    one of which **writes a program in the editor, saves it, runs it,
    changes it and runs it again**.
  - [x] `make lua-test-full`: `testes/all.lua`, the suite as its authors
    run it in one go, in its user mode, on the reference model: "final OK
    !!!". Not in the gate (docs/OS.md, "Lua").
  - [x] Twelfth run: the allocator gives memory back to the kernel and
    enlarges a last block in place, and with that `locals.lua`,
    `cstack.lua` and `all.lua` run on the 64 MiB machine like the rest
    (until then they needed one that promised 256 MiB of heap).
  - Known limit, and what "pass" does not mean. The suite's own switches skip
    everything that needs the Lua team's instrumented interpreter
    (`api.lua` and `code.lua` whole, blocks in ten other files),
    `main.lua` (needs a Unix shell's syntax), `big.lua`, and the
    non-portable parts of `files.lua` (`popen`, locales). Only six short
    files have run on the RTL. Lua is not on the standard disk, nor on the
    browser demo's (S6 did not put it there); Lua under Linux is the
    backup builder's L2.
  *Done when:* the language's own test programs (or a meaningful subset,
  with the subset stated) pass inside the OS in simulation.

- [x] **S5 - Graphics.** Framebuffer console (a terminal drawn in pixels)
  and at least one original game, using the M10 framebuffer.
  - [x] The console on the framebuffer (`os/kernel/fbcon.c`): 20 lines of
    40 characters in a 3 x 5 font drawn for this project, with scrolling,
    wrapping, tabs, the editor's escape sequences and a cursor; switched
    by `fbcon on|off` or `/etc/fbcon`; control-L paints it again. The
    editor takes the screen's size.
  - [x] The video device for programs: `fbmap()` puts the pixels, the
    registers and the palette into the caller's address space.
  - [x] The reference model has the video device (framebuffer, registers,
    palette) and writes its framebuffer at each form feed (`+frames`).
  - [x] A game, `lamps` (LAMPLIGHTER): light every street of a town at
    night with a few lamps while shades come for you through the dark.
    Three levels, turn by turn, nothing random.
  - [x] `make gfx-test` (`scripts/os_gfx.py`), in `make os-check` and so
    in `make check`: five sessions whose pictures are compared with
    stored ones, from the reference model's framebuffer and from the
    RTL's video signals as a monitor would see them (Verilator); the
    whole game on the reference model (374 pictures, by hash); 38
    injected bugs. Captures in `docs/` (`os-console.png`, `os-editor.png`,
    `os-lamps.png`, `os-lamps.gif`) and the README, written by
    `scripts/os_gfx.py --docs` and checked by the gate.
  - Known limit, and what "done" does not mean. The screen has no
    keyboard: input is the UART. The font is crude and 40 columns are
    few. The game has only been played by a planner and by tests typing
    its keys; nobody has judged whether it is any good. The whole game
    runs on the reference model only (the RTL plays 18 keys of it). The
    kernel's probe for a machine without the device is tested on the
    reference model only. Nothing has been on a monitor.
  *Done when:* frames dumped from simulation are checked against stored
  references, and a capture is in `docs/` and the README.

- [x] **G1 - A GPU.** A graphics unit written for this project, beside the
  CPU in the SoC: triangle rasterisation with a depth buffer, flat and
  Gouraud shading, texture mapping, plus 2D fills and copies, driven through
  a command list in memory. A C model of it is the reference, compared
  pixel for pixel with the RTL. A driver in the OS; the cube demo and the
  S5 game use it, with the same scenes drawn by the CPU alone for
  comparison. It need not fit the Tang Nano 9K: report its size and state
  which FPGA it would fit; include it in the browser demo (S6) through the
  C model.
  Steps (added by the agent; the Done-when line is unchanged):
  - [x] The unit by itself (`gpu/rtl/gpu.v`, `docs/GPU.md`): fills, copies
    within the framebuffer, blits from memory, and triangles with a depth
    buffer, flat or Gouraud shading with ordered dither, and textures,
    from a command list; errors and a stop. Its reference model in C
    (`gpu/model/`). `make gpu-test`, in `make check`: ten scenes and 40
    cases of random command lists, with and without wait states on its
    memory bus, every pixel and every depth compared, on Verilator; the
    scenes and four random cases on Icarus; 14 checks of the model
    against expectations computed another way. 63 injected bugs
    (`tests/gpu_mutants.txt`, `make gpu-mutants`).
  - [x] `gpu/driver/gpu_cmd.h`: command lists from C, with triangle setup
    (which the GPU leaves to the driver).
  - [x] In the SoC, beside the processor, when compiled with `SOC_GPU`
    (the simulation testbench; no board design), and in the reference
    model of the machine. `sw/gputest` and `make gpu-soc-test`, in `make
    check`: its output and four pictures from the RTL's video signals
    against the reference model. 11 injected bugs in the connection
    (`tests/mutants.txt`, `socgpu_`).
  - [x] Frames per second with and without it, for one scene: `make
    gpu-bench` (`sw/gpubench`), in the gate; the figures are in the README
    and `docs/GPU.md`, "How fast".
  - [x] Its size by yosys cell counts and which FPGA that points to
    (`make gpu-synth-stat`, `docs/GPU.md`, "How big"). Not placed and
    routed.
  - [x] A driver in the operating system (`os/kernel/gpu.c`, the system
    call `gpu`; `docs/OS.md`, "The GPU"). The GPU reads physical memory,
    so a program's list is copied by the kernel, and every picture's and
    texture's address is looked up in the program's page table before
    the GPU sees it; a picture is split where its pages are not
    neighbours. `os/bin/gputest.c` and the session `gpu` of `make
    gfx-test`, in `make check`, on the reference model and the RTL: what
    is drawn is read back and compared, 19 lists that must be refused
    are. 15 injected bugs (`g_gpu_` in `tests/os_mutants.txt`). Limits: a
    texture must lie in one page (64 x 64); the kernel waits for the GPU
    with interrupts off.
  - [x] The S5 game drawn through it, beside its processor-drawn self:
    `lamps -g` (`docs/OS.md`, "The game"). Every picture of the sessions
    `lamps_gpu` and `lamps_all_gpu` must be the picture the
    processor-drawn game shows at the same key (`make gfx-test`, in `make
    check`: 425 pictures on the reference model, 51 also on the RTL, where
    the difference in clock cycles is printed). 6 injected bugs
    (`g_lampsgpu_`).
  - [x] The cube demo's cube drawn through it, beside its
    processor-drawn selves: `sw/gpudemo`, `make gpu-demo` (in `make
    gpu-soc-test`, in `make check`; `docs/GPU.md`, "The demo's cube and
    the game"). Four of the demo's frames by the GPU, by a span
    rasteriser on the processor from the same list (equal pixel for
    pixel, required), and by the demo's own code compiled in unchanged
    (a different rule for edges: the pixels that differ are counted by
    kind and the counts fixed). Frames per second for the three ways in
    the README.
  - [x] Through the C model in the browser demo: done with S6
    (2026-12-09; `make web-test` draws one picture by the GPU and
    compares it with the model's).
  - Known limit, and what the ticks above do not mean. Triangle setup is
    in the driver, not in the GPU, and is 80% of a frame's time with it
    on the benchmark's scene. Textures are not perspective-correct. The
    processor-alone side of the benchmark is the reference model's C; a
    rasteriser written for speed exists only for flat triangles without
    depth (`sw/gpudemo`). Random command lists run on the GPU alone, not
    in the SoC. Nothing is known about its clock frequency. In the
    operating system a texture must lie in one page and the kernel waits
    for the GPU with interrupts off.
  *Done when:* directed scenes and randomly generated command lists give
  identical frames from the RTL and the C model on both simulators, injected
  bugs in the GPU are caught, and the README gives frames per second in
  simulated time with and without it.

## Ending finished (owner, 2026-12-15) - both builders, over anything below

The subscription ends on 2026-12-21, so everything below is done and pushed
by **2026-12-20T12:00Z**. The owner wants no half-finished branch, no box left open and
no "not run yet". Fewer things, each whole:

1. **What is left, and nothing else.** Main builder: close X4, X9, X10,
   then X11. Second builder: X7, L2, W2, then W3 and, on a
   condition, N2 (both added by the owner later the same day; below). On
   2026-12-16 the owner gave W2 and W3 to the main builder and added G2a and
   G2b to its track, and on 2026-12-17 G2c, the last one (below). The items under "Set aside" below are not to be
   started. No new items of your own.
2. **One item at a time.** Finish, gate, merge and tick one before starting
   the next. X11 is begun only once X9 and X10 are merged and ticked, and
   not after 2026-12-17T12:00Z; W2 only once X7 and L2 are closed, and not
   after 2026-12-18T00:00Z (it was begun on 2026-12-15, so it is to be
   finished). An item not begun by then goes to "Set aside". W3's parts
   have dates of their own.
3. **X4 is closed now:** check its *Done when* against what is there, run
   what is missing, tick it. What was never begun is named under "Set aside".
4. **Nothing is ticked that is not true.** If part of an item cannot be
   finished, do not weaken its *Done when*, and do not tick it as a whole:
   split it. The part that works is gated, merged and ticked under its own
   words; the rest goes to "Set aside" with the reason and what was seen.
5. **From 2026-12-19T00:00Z only finishing** (W3's parts, N2 and N2's timing
   excepted, by the dates they give; this goes over `CLAUDE.md`'s "stop
   starting new features" for those only): every injected bug judged and
   every survivor caught or explained; every `claude/wip-*` branch that is
   ahead of `claude/dev` either merged or listed in `docs/STATUS.md` as a
   closed experiment with its result (`wip-ooo-fill8`, `wip-ooo-hold` and
   `wip-ooo-ld2` are such; delete no branch); no "not run", "to be measured"
   or "not gated" left in README or `docs/` for something in `claude/dev`:
   run it, or say plainly that it was not done and why.
6. **The old open sub-boxes** under M0 to S5, K1 and G1 ("Not done", "For a
   later run"): go through them once. Done since: tick it and say where. Not
   done: make it a plain line "Known limit: ..." without a box. They are
   limits to state, not work to take up.
7. **The last state:** `make check` and `make check-long` green on the last
   commit of `claude/dev` that changes more than documents, named in the
   README; `RUNLOCK` and `OPUSLOCK` gone; `REQUESTS.md` empty or answered.
   Once that state is reached, or after 2026-12-20T12:00Z, a run that finds
   nothing red and nothing unmerged stops without changing anything.

The one box that stays open is the run on the real board: it arrives in
January and is the owner's to do.

**W2 and W3 go to the main builder (owner, 2026-12-16), over the two tracks
and over "second builder" wherever this section says it of them.** The main
builder's track is done and the second builder is paused until
2026-12-18T09:00Z, so nobody else is on them. In this order:

1. The gate on arrival, with `claude/wip-runner-par` merged, as the
   fifty-sixth run's "Next" 1 says.
2. **W2:** merge `claude/wip-opus` (the second builder's branch; its state and
   what is left are in `docs/OPUS-LOG.md`, nineteenth run, "Next", and in
   W2's entry on that branch) into a branch of your own,
   `claude/wip-playground`, finish W2, gate, merge, tick. Do not commit to
   `claude/wip-opus` itself.
3. **W3**, its parts in their order, each gated and merged before the next.
4. **G2a**, then **G2b** (below), by their dates.
5. **G2c** (below; owner, 2026-12-17), merged by 2026-12-18T12:00Z. The long
   gate and the list of injected bugs that the sixty-fourth run has begun may
   end first; no other list is begun before G2c is merged or set aside.
   **Then G2d** (below; owner, 2026-12-17): three faults of the racer, found
   when the owner played it, merged by 2026-12-18T18:00Z and before the long
   gate that counts.
   **The long gate runs on the owner's laptop (owner, 2026-12-18, 05:50Z).**
   Three runs in a row could not finish it on a four-processor cloud machine
   (about ten hours of processor time; nothing failed). From now on the main
   builder does **not** start `scripts/gate.sh --long` and does not run its
   pieces; the owner's session runs it on the laptop (14 processors, Ubuntu
   24.04 in a container, the repository's own `scripts/setup.sh` and
   `scripts/gate.sh --long`), first on `de17aee`, and pushes the result to
   `claude/dev` as `docs/gate-laptop-<commit>.md`: the commit, every
   target's status and times, and any failure with its log. That file is the
   long gate's record for rule 7 and the README's "Last run"; take it as
   such. A target it reports failed is fixed by the builder whose files it
   is, as for any red gate. If a commit that changes more than documents is
   merged after it, the owner's session runs the targets that read it again
   on the new head and says which. **The main builder's runs meanwhile:** the
   quick gate where a merge needs it, and the final sweep's documents.
   **The second builder:** merge into `claude/dev` only what it has gated;
   say in its merge entry which of the long gate's targets read the change.
6. **The final sweep,** straight after G2d:
   - **All 285 bugs of `tests/ooo_mutants.txt` judged on the core as it is at
     the end** (`rtl_ooo/` has changed since many were tried): the untried
     ones first, then those whose last verdict is from an older core. Shared
     between the builders as below. One table in `docs/OOO.md` says for each
     list how many were judged, on which commit, caught, and judged no fault
     with the reason. If the time does not reach all of them, the table says
     which verdicts are from an older core; nothing is called 285 of 285
     that is not.
   - **What was "not run again" is run.** *The second builder's (owner,
     2026-12-17), the first thing in its next run, before N2's timing and
     over any other order it was given:* `make linux-smp-ooo` (about an
     hour) and Linux on one out-of-order core, on the image of today (the
     same one-hart and four-hart images as X10's and W3's, nothing new
     fetched or built beyond them), with nothing heavy beside them. Their
     figures go into `docs/LINUX.md` and the README's Linux rows in place of
     the "earlier image" ones, and come to `claude/dev` with its next merge.
     If a run fails or ends differently from the expected session, that is
     recorded as it is, with the evidence in `REQUESTS.md`; the old figures
     stay, marked as the earlier image's. The main builder does not run
     these.
     *The main builder's, after G2c:* any other "not run yet", "not gated"
     or "earlier image" left in README or `docs/` (rule 5 above).
   - **Last, on the final tree:** `make check` and `make check-long` green,
     the long gate in a run that does little else (rule 7). It has to have
     G2c in it.

**In W2, a quick win (owner, 2026-12-16): the 512 legacy ptys.** `make
linux-boottime` gives `pty_init` 54% of the instructions to the first
prompt. Try `CONFIG_LEGACY_PTYS=n` in `linux/kernel.config`. That file is
also the four-hart kernel's, so it is kept only if every Linux test still
passes with it: `make linux-boot` (L1, L2) and `make linux-smp` (X10) on the
model and the RTL, and W2's browser test. No expected output is rewritten to
make it pass, beyond a line that only names those ptys. Measure before and
after: the instructions to the first prompt and the time to the prompt in
the browser; bring the figures that the new image changes up to date, and
say which image a figure is from where it was not run again (four
out-of-order cores, 56 minutes by hand). If anything breaks, leave the
configuration as it is and write one line on what broke.

**The injected bugs, shared without overlap:** the second builder, once N2
is done or set aside, spends the rest of its runs on the out-of-order core's
untried lists ("Less time lost", 4), from the first list in `docs/OOO.md` on;
the main builder, when it comes to 6, takes them from the last list back.
Each names the list it is starting in its log and pushes that first.
Survivors go to the main builder through `REQUESTS.md`.
*(Owner, 2026-12-17:* the second builder works again from now on, so it begins
the sweep's bugs at once, while the main builder is on G2c: the untried ones
first, less what the main builder's newest entries name as judged or being
judged.*)*

N2 stays the second builder's (begun earlier than planned, see N2). Whatever of W2 and W3
is not merged by then stays with the main builder; the second builder does
not touch it.

**On the owner's laptop (2026-12-15): done, passed.** X10's two RTL
sessions were run there too, from `ac144f5` (Ubuntu 24.04 on arm64,
Verilator 5.020, the repository's own `linux_boot.py` with its checks, but
no time limit): four pipelines 278,411,732 cycles, speed-up 3.33 (6.5
minutes); four out-of-order cores 173,663,144 cycles, 3.25 (27 minutes
beside other work, where the cloud took 56). Both are the main builder's
own figures to the cycle, so nothing is to be repeated. A long run can be
done there while the owner's session is open: ask in `REQUESTS.md`, naming
the commit and the command. For one long simulation of four out-of-order
cores, Verilator's `--threads 3` was 1.4 times as fast there as one thread
(2,000,000 cycles in 14.0 s against 19.5 s, the same output); four or more
threads were slower.

### W3, added by the owner (2026-12-15): second builder, after W2

- [x] **W3 - The browser demo as a playground.** The pages of S6 and W2 get
  buttons, so that a visitor sees what the project does without knowing a
  shell command. Five parts, in this order, each whole by itself: gated,
  merged into `claude/dev` and named here as done before the next is begun.
  A button appears on the page only when its part works; none says "soon".
  1. **The buttons, with what is there already:** one click boots the
     system and starts the game drawn by the GPU (`lamps -g`), with its
     keys shown beside the picture; another runs the GPU's and the
     framebuffer's pictures. A click types the command at the terminal, so
     that the visitor sees what was run.
  2. **Compile C with rcc:** `/bin/rcc` and a short example on the page's
     disk; the button shows the source, compiles it inside the OS and runs
     the result.
  3. **Draw a digit:** a small drawing box; the drawing is centred and
     scaled to the network's 16 x 16 input as its training pictures were,
     handed to a program in the OS (an option of `os/bin/digits`, or one
     beside it), read through the system call `npu`, and the answer shown.
  4. **Linux** from the same page or a link to W2's page, one core.
  5. **Linux on four cores:** X10's image with `+harts=4`, `nproc` saying 4.
     It costs about four times the one-core boot's instructions (`/init`
     starts at about 262 million for all four harts together, against 63
     million to the one-core prompt): measure the wait, show the boot's
     progress on the page and say how long it takes. If it is over three
     minutes in headless Chromium on an idle machine, leave the button out
     and write down the figure.

  **What the page may say.** It runs the reference model, not the Verilog,
  and goes on saying so. The model counts instructions, not clock cycles,
  so no speed-up is shown as if measured live: the engine's 46.5 is quoted
  as the RTL's measured figure, with that label. The digit network learned
  from printed fonts (94.95% on held-out drawings, 91.10% on fonts never
  seen), not from handwriting: the page says that it can be wrong, shows
  its second guess too, and no accuracy is claimed for mouse drawings.

  *Limits as for all of this track:* the kernel, the Verilog and the
  reference model's behaviour are not changed; programs in `os/bin`,
  `web/`, scripts and tests are yours. If a part needs more, it is dropped
  with the reason. One self-contained page as now, no network, published
  nowhere: that is the owner's to do.
  *Done when, for each part:* headless Chromium clicks the button itself
  (and, for part 3, draws fixed strokes with the mouse), the console equals
  the command-line model's for the same input, the test is in a gate and
  has been shown to fail on an injected fault, and `web/README.md` and the
  README say what is there.
  *Dates:* no part begun after 2026-12-19T12:00Z; the last merge by
  2026-12-20T00:00Z. At that time the parts that are done are ticked as
  W3, named one by one, and the others go to "Set aside" with the reason.
  *Parts done:*
  - **Part 1, the buttons: done 2026-12-16** (main builder, fifty-seventh
    run; merged as `3270e79`, quick gate passed on it, 06:01:58 to 06:25:59 UTC).
    Two buttons on the operating system's page: the game drawn by the
    GPU, its keys shown under the picture; the GPU's and the
    framebuffer's pictures, the button typing the key each waits for. A
    click types at the terminal, when the shell's prompt is there. `make
    web-test` (both gates) loads the page twice more: headless Chromium
    clicks each button (the pictures' also while the game has the
    terminal), plays some keys of the game, and console and pictures (21
    and 3) must equal the model's on the command line typed what the
    buttons must type; a button no session clicks fails the test. Six
    injected faults, all caught (the sixth only once the test clicked
    while the game ran). `web/README.md`, "The buttons".
  - **Part 2, compile C with rcc: done 2026-12-16** (main builder,
    fifty-seventh and fifty-eighth runs; merged as `799c0df`, quick gate
    passed on its second parent `b5ac1fe`, 07:57:02 to 08:31:18 UTC). The
    third button shows `/home/fib.c`, compiles it with `/bin/rcc`, makes
    the program with `as` and runs it; each command is typed at the
    terminal. rcc writes assembly and the system had no assembler or
    linker: `os/bin/as.c` is one for rcc's output (no kernel change), the
    C library one file made beforehand (`scripts/os_cc.py`). Its test is
    in both gates (`q-cc`, `cc-test`): its bytes equal the GNU
    assembler's and linker's on rcc's assembly of 52 files and on
    `tests/as/directed.s`; inside the OS rcc and it build programs that
    print what `/bin`'s print (three in `make check`, in the page's 4
    MiB; eight in `make check-long`, the shell and the assembler among
    them). 28 injected bugs in `as.c`, all caught (`make as-mutants`);
    seven survived the first test and each got a test. `make web-test`
    loads the page a fourth time: Chromium clicks the button, the console
    must equal the model's and hold the program's ten lines; five
    injected faults caught. `docs/CC.md`, "Inside the system";
    `web/README.md`, "The third button".

  - **Part 3, draw a digit: done 2026-12-16** (main builder, fifty-eighth
    run; merged as `ee2e797`, quick gate passed on its second parent
    `337b12b`, 08:47:10 to 09:20:52 UTC). A drawing box on the
    operating system's page; the button brings the strokes to 16 x 16,
    centred and scaled as the training pictures were (plain arithmetic,
    no canvas), and types `digits -d` with the picture (171 characters:
    the console holds a line of 256); `os/bin/digits.c -d` gives it to the
    engine through the system call `npu` and prints the picture, the
    digit read, the second guess, and the processor's agreement. The page
    says that the network learned from fonts and can be wrong, claims no
    accuracy for mouse drawings, and quotes 46.5 as the RTL's measured
    figure. `make web-test` loads the page a fifth time: Chromium draws
    fixed strokes with the mouse (a stroke cleared away, a small four in
    a corner, a seven), the model is typed the command that
    `scripts/web_digit.py` computes from the same strokes, the console
    must be equal and hold "reads: 4" and "reads: 7" with the seven's
    picture. `digits -d` is also in the OS's session `npu`, on the model
    and the RTL. Eleven injected faults, all caught (one only after the
    session was made to require the button disabled on an empty box).
    `web/README.md`, "The drawing box".
  - **Part 4, Linux from the same page: done 2026-12-16** (main builder,
    fifty-eighth and fifty-ninth runs; merged as `3bf4568`, quick gate
    passed on its second parent `cdc0c5e`, 10:16:55 to 10:56:14 UTC). A
    link on the operating system's page to Linux's page (W2's, one core)
    and one back, each there only when both pages are built. Its test is
    `make web-linux-test`, in the long gate (`make check-long`), because
    it needs Linux built: headless Chromium clicks the link, must arrive
    at `linux.html`, and the Linux session runs there against the model
    on the command line; then the link back is clicked and the page
    arrived at must boot the operating system and obey `exit`. Passed by
    hand in the fifty-eighth run; **the long gate has not run whole with
    it yet.** Three injected faults, all caught. `web/README.md`, "The
    link to Linux and back".
  - **Part 5, Linux on four cores: done 2026-12-16** (main builder,
    fifty-ninth run; merged as `19816e2`, quick gate passed on its second
    parent `109a4f2`, 11:43:36 to 12:09:46 UTC). A third page,
    `linux4.html`: the model with `+harts=4` booting X10's image, linked
    from the two other pages. **The wait, measured: 138,800,000
    instructions and 37.0 s** from the page's start to the shell's prompt
    in headless Chromium on an idle machine (70 and 88 s beside the quick
    gate): under three minutes, so the page is there. (As first merged
    the page rested during the boot and took 64 to 69 s while its words
    said 38; put right the same day, merged as `dc47774`, quick gate passed
    on `8dcfeec`. PROGRESS.md, fifty-ninth run, item 4.) A bar under
    the console shows the boot's progress, and the page's words give the
    wait as measured there. `nproc` says 4. `make web-linux-test` (long
    gate) runs it second: the link clicked, `linux/tests/web4.txt`
    typed, the console from `/init` on equal to the command line's
    model's with `+harts=4`, the bar seen from start to end, the page's
    figure checked, under 180 s. Passed by hand, whole; **the long gate
    has not run whole with it yet.** Four injected faults, all caught
    (the stale figure only after the test was made to read the page's
    own). `web/README.md`, "Linux on four cores".

  **W3 ticked 2026-12-16: five parts of five,** each gated (the quick
  gate) and merged before the next was begun. What is owed is the long
  gate whole on the tree with parts 4 and 5, whose own test is in it.

  **G2a begun 2026-12-16** (fifty-ninth run, after W3 was ticked):
  `claude/wip-gpu2`, the C model's command `TRI_VERTS` and its test; not
  gated, not merged, no RTL yet. PROGRESS.md, fifty-ninth run, item 5.

### G2a and G2b, added by the owner (2026-12-16): Fable track, after W3

For both, G1 as it is stays whole. Commands 0 to 4, the 160 x 120 default and
`GPU_CORES=1` behave as before, bit for bit. What is new in hardware is
behind parameters that are off by default, because `gpu/rtl/gpu.v` is also
built into the second chip: `make chip2` must give the same cells as before
(97,537), and `asic/`, the January kit and the board designs are not
touched. `make gpu-test`, `gpu-soc-test`, `gfx-test` (with `lamps -g`),
`web-test` and `january-test` stay green with their expected pictures
unchanged.

- [x] **G2a - GPU v2: triangle setup in hardware, perspective-correct
  textures, a texture cache.** Three steps, each gated and merged by itself:
  1. **Triangle setup.** A new command (for example `TRI_VERTS`) takes the
     three corners in place of `TRI`'s 26 words with their planes worked out
     by the processor, which is 80% of a frame in `make gpu-bench` today
     (`docs/GPU.md`).
  2. **Perspective-correct textures:** 1/w interpolated and a divide for
     each pixel, so that a textured surface at an angle no longer bends
     along the triangles' diagonals.
  3. **A small texture cache,** with the stalls on the memory bus counted
     with and without it. It must not give stale texels when a program
     writes a texture between two lists: a test for that.

  The C model (`gpu/model/`) defines each, and the SoC, the machine's
  reference model and the driver follow it bit for bit. Directed scenes and
  random command lists with the new commands, with and without wait states,
  on Verilator and Icarus; injected bugs for each step in
  `tests/gpu_mutants.txt`, judged.
  *Done when:* those pass and are in the gates; `docs/GPU.md` and the README
  give, for one scene drawn by G1's way and by G2a's, the frames a second at
  27 MHz and where the cycles go; a picture of the two side by side made
  from simulation output is in `docs/`; the size from `make gpu-synth-stat`
  with the new parts on and off.
  **Step 1 done and merged, 2026-12-16** (sixtieth run; quick gate on
  `34c0cf5`): `TRI_VERTS` in the model, in `gpu/rtl/gpu2.v`, in the
  SoC's simulation (`build/os2`), the reference model (`+gpu2=1`) and the
  driver; `scripts/gpu_test.py --v2` and `sw/gpubench2` in `make gpu-test`
  and `gpu-soc-test`; 132.8 frames a second for 57.5; 112 of 113 injected
  bugs caught. **Two things are not as written above, and why:** GPU v2
  is a second file, `gpu/rtl/gpu2.v`, not a parameter of `gpu.v` (behind
  a parameter that was off `make chip2` gave 97,464 cells, not 97,537;
  `gpu.v` is unchanged to the byte and `make chip2` gives 97,537); and its
  injected bugs are in `tests/gpu2_mutants.txt`, since `tests/gpu_mutants.txt`
  is applied to `gpu.v` (and, by `make gpu2-mutants`, to `gpu2.v` too).
  `docs/GPU.md`, "GPU v2, step 1".
  **Step 2 done and merged, 2026-12-16** (sixty-first run; quick gate on
  `d4562d2`, merged as `110b16e`): `TRI_PERSP` in the model
  (`gpu_model.v2 = 2`), in `gpu/rtl/gpu2.v` (a fifth plane, q's, in the
  set-up; two dividers for a textured pixel, two bits a cycle, 17 cycles),
  in the reference model (`+gpu2=1`) and the driver (`gpu_tri_persp`);
  scenes, random lists and the set-up's 29 words on Verilator and Icarus
  in `make gpu-test`, `sw/gpubench3` in `make gpu-bench` and
  `gpu-soc-test`; the benchmark's floor as 12 `TRI_PERSP` at 94.7 frames
  a second (132.8 as 72 affine triangles: the divisions cost more than the
  set-ups saved); `docs/gpu-persp.png`, the two side by side from the
  RTL's video output; 9,273 LUT cells for step 1's 6,745; 149 of 149
  injected bugs caught. `docs/GPU.md`, "GPU v2, step 2". Not done in it:
  the operating system's driver and the page do not use either command.
  **Step 3 done and merged, 2026-12-16** (sixty-second run; quick gate on
  `282c0db`, merged as `6d2dfe6`): a texture cache in `gpu/rtl/gpu2.v`,
  eight words, direct-mapped, emptied at every start (`TEX_CACHE = 0` or
  `GPU2_NO_TEX_CACHE` leaves it out); the model does not change. The
  testbench counts the requests for texture words, writes memory between
  lists and requires a request to be held (`scripts/gpu_test.py`, scene
  `texcache`; in `make gpu-test`, with the same cases once more without
  the cache); on the SoC, `scripts/gpu_bench.py --texcache` in `make
  gpu-bench` and `gpu-soc-test`: **1,824 requests for 31,616 texels where
  there were 31,616 (94.2% fewer), 139.6 frames a second for 132.8; with
  the floor as `TRI_PERSP` 1,980 and 97.2 for 94.7.** A texture written
  between two lists is drawn new (the scene, and the random lists write
  textures between their lists). 21 injected bugs, all caught (168 of 168
  with the rest); size with and without from `make gpu-synth-stat` (9,210
  and 9,290 LUT cells). `docs/GPU.md`, "GPU v2, step 3".
  **G2a ticked 2026-12-16.** Its *Done when*, item by item: the tests
  pass and are in both gates (`gpu-test`, `gpu-soc-test`); `docs/GPU.md`
  ("What it saves") and the README give one scene by G1's way and G2a's
  with the frames a second and where the cycles go (57.5; 139.6; 97.2);
  `docs/gpu-persp.png`; the sizes above. Two things stay as said under
  step 1 (a second file, not a parameter; the bugs in
  `tests/gpu2_mutants.txt`). The long gate passed on the tree with
  G2a in it (`bb247ed`, 2026-12-17, sixty-fourth run).
  *Dates:* begun only when W2 and W3 are merged and closed, and not after
  2026-12-18T00:00Z; otherwise to "Set aside". A step not merged by
  2026-12-19T00:00Z is split off by rule 4.
- [x] **G2b - Several GPU cores on tiles** (`GPU_CORES` = 1, 2, 4).
  Begun 2026-12-16 (sixty-second run), done 2026-12-17 (below). That many
  rasterisers side by side, each with a texture cache of its own, given
  tiles by a dispatcher; the framebuffer and the depth buffer reached
  without conflicts, by tiles or banks.
  *The rule:* 1, 2 and 4 cores give exactly the C model's framebuffer and
  depth buffer, pixel for pixel, on every scene and every random command
  list, with the commands' order kept where they overlap. Injected bugs for
  the dispatcher and the arbitration, judged.
  *Done when:* that holds and is in the gates, and the README and
  `docs/GPU.md` have a measured table of the RTL's cycles and frames a second
  at 27 MHz for 1, 2 and 4 cores, as they are, with what limits it.
  *Dates:* begun only once G2a is merged and ticked, and only before
  2026-12-18T12:00Z; merged by 2026-12-19T00:00Z. If not, G2a stays ticked
  and G2b goes to "Set aside" with what was seen, its branch listed as a
  closed experiment (rule 5).
  **Done and merged, 2026-12-17** (sixty-third run; quick gate on
  `a44f189`, and on the merge with N2, `5c79c27`, all of it but `q-gpu`): `gpu/rtl/gpu_mc.v` (the dispatcher with a slot and a
  set-up unit for each core, the queues, the depth buffer's banks, the
  turns on the memory bus and the framebuffer's port) over `gpu2.v`
  compiled with `GPU_MC` as one core. Its *Done when*, item by item:
  1, 2 and 4 cores give the model's framebuffer and depth buffer on
  every scene and random list, with and without wait states
  (`scripts/gpu_test.py --v2 --cores <n>`: 1, 2, 4 on Verilator, 2 on
  Icarus, in `make gpu-test`, so in both gates; the SoC with 1, 2, 4 in
  `make gpu-bench` and `gpu-soc-test`); 37 injected bugs for the dispatcher, the queues, the turns and the banks, all caught with four cores and 36 of 36 with two, six more judged no faults and kept in the file as comments with their reasons (`tests/gpu_mc_mutants.txt`, `make gpu-mc-mutants`, not in the gates); the table is in the
  README and in `docs/GPU.md` ("GPU v2, several cores on tiles"):
  **191.2, 268.8 and 328.8 frames a second for 139.6**, with what limits
  it (the set-up, one unit a core; the clear, one core's). A fault found
  on the way by a new scene and fixed: a set-up unit left running by a
  stopped list wrote into the next list's slots. As with G2a: the
  default build has none of it (`gpu.v` is untouched, and `gpu2.v`
  without `GPU_MC` is the same text after the preprocessor). Not done in
  it: nothing in the operating system, the page or a board uses it; the
  long gate passed on the tree with it (`bb247ed`, 2026-12-17).

### G2c, added by the owner (2026-12-17): Fable track, after G2b, the last new item

*(Changed by the owner the same day: the demo is a game, `racer3d`, in place
of the turning object `scene3d` first asked for here.)*

- [x] **G2c - A playable 3D arcade racer (`racer3d`) on GPU v2, in the OS and
  in the browser playground.** GPU v2 is finished but nothing that a visitor
  can start uses it. Original work: track, cars, name and pictures are this
  project's own, none taken from an existing game. Five steps, each whole by
  itself: gated and merged before the next is begun.
  1. *(Done 2026-12-17, sixty-fifth run: merged as `c7fc443`, quick gate on
     that commit; 11 injected bugs `g_gpu2_`, all caught; the session `gpu2`
     on the model and the RTL. The cost is counted but no test sees it.)*
     **The driver** (`os/kernel/gpu.c`) takes `TRI_VERTS` and `TRI_PERSP`.
     Every field that can make the GPU read memory or hold it for long is
     checked as `TRI`'s is: the texture's address (translated, in one page,
     the caller's own), its size, the command's length, and the cost counted
     for the time slice from the corners, wherever they lie. On a machine
     with G1 the two commands are refused and the program is told so (for
     example by one trial command the first time a program uses them, so that
     sessions with G1's commands alone run as before). G1 stays what the
     machine has by default, in the RTL and in the model (`+gpu2=1`,
     `build/os2`). Injected bugs for these checks (`tests/os_mutants.txt`:
     address, page, bounds, size, length), all caught.
  2. *(Done 2026-12-17, sixty-sixth run: merged with step 3 as `adc12d4`,
     one quick gate on that commit for both. Sessions `racer` (model and
     RTL), `racer_keys`, `racer_lap`, `racer_g1`; 14 injected bugs
     `g_racer_`, all caught; `rcc`'s build with the same pictures by hand,
     `make cc-test` itself not run. The affine mode stretches the line under
     the camera badly: that is the mode, not a fault.)*
     **The game,** `os/bin/racer3d.c`, integers and fixed point only, built
     by gcc and by `rcc` (`make cc-test`) with the same pictures. A closed
     circuit with hills and sweeping curves; textured asphalt with a dashed
     centre line and red and white curbs; grass shoulders; a chequered start
     and finish line; the player's car; triangles cut at the near plane, so
     that nothing wraps or tears when the road passes under the camera.
     Keys: `w` `s` or up and down for gas and brake, `a` `d` or left and
     right to steer, `p` switches the textures between affine and
     perspective-correct while it runs, `c` between the chase and the bumper
     camera, `r` restarts, `q` leaves and gives the console its screen back.
     Speed, lap, position and the two modes are shown on the picture; a line
     on the console at the end says how far you came.
     **No clock in the tests' way of playing:** one key, one fixed step of
     the physics, one picture, one form feed, as `lamps -g`; and
     `racer3d --demo <frames>` drives itself, always the same way, for the
     recording and the measurements. On a machine without GPU v2 it says so
     in one line and ends.
  3. *(Done 2026-12-17, sixty-sixth run: merged as `adc12d4`; `make
     web-test` clicks the button and compares 13 pictures with the model's;
     two faults put in by hand, both caught. No person has clicked it.)*
     **The page** (`web/`): a button **"Race in 3D (GPU v2)"** that starts it,
     as W3's buttons do, with its keys under the 160 x 120 picture. The
     page's model has GPU v2 switched on; the buttons and pictures that are
     there stay as they are. No frames a second are shown as if measured (W3,
     "What the page may say").
  4. *(Done 2026-12-17, sixty-seventh run: merged with step 5 as `96634a5`,
     one quick gate on that commit for both. Three rivals, two arches, 32
     trees, 32 pylons, sixteen mountains; 28 injected bugs `g_racer_`, all
     caught. Cars side by side pass through each other: the only contact
     is from behind.)*
     **The rest of the world:** three rival cars or more with the player's
     position counted among them, overhead arches at the start and at a
     checkpoint, trees and pylons beside the road, mountains on the horizon.
     Sixteen colours and 160 x 120 pixels are what there is: what cannot be
     told apart at that size is left out, and said.
  5. *(Done 2026-12-17, sixty-seventh run: merged as `96634a5`. `make
     racer-bench` in `make check-long`, twelve pictures of it in the quick
     gate; `docs/racer-bench.md`, `docs/GPU.md`, the README. Three faults
     shown to fail it. The optional key for a race that runs by itself was
     not begun: the game moves one step a key, and the README says so.
     `make check-long` has not been run with G2c in it: the final sweep's.)*
     **Figures and recording:** `racer3d --demo` on the RTL: cycles and
     frames a second at 27 MHz for `gpu2.v` and for 1, 2 and 4 cores
     (`gpu_mc.v`), with how much of a frame is the processor's (geometry, the
     driver) and how much the GPU's, in `docs/GPU.md` and the README.
     `docs/gpu2-racer.gif`, under 3 MB, from simulation output by a script in
     the repository: hills, a turn, rivals, and the switch between affine and
     perspective-correct once, so that the difference is seen.

  *If there is time after the five, and not before:* a key that lets the race
  run by itself at a steady pace, the last steering held until the next key,
  so that it plays like a game and not a picture a key. It needs a read of
  the console that does not wait; the kernel's change for that is small,
  tested, and not used by the sessions above. Without it the README says that
  the game moves one step a key.

  *Stays whole:* commands 0 to 4, `gpu/rtl/gpu.v`, `asic/` (`make chip2`
  still 97,537 cells), `lamps -g`, the January kit and every expected
  picture that is there now.
  *Done when:* a typed session (turns, `p`, `c`, `r`) gives the same console
  and the same pictures on the model and on the RTL with `gpu2.v` (a short
  one in `make gfx-test`, the whole in `make check-long`); headless Chromium
  clicks the button, drives a fixed sequence with `p` and `c` in it, and its
  console and every picture equal the command-line model's (`make
  web-test`); the driver's refusals are tested (a texture not the caller's,
  one that crosses a page, a command cut off, G1's machine); the injected
  bugs for the driver and for the page are caught; step 5's figures and the
  recording are in; the quick gate has passed on it and it is merged;
  `docs/OS.md`, `docs/GPU.md`, `web/README.md` and the README say what is
  there. Keep the new cases in the quick gate short: it takes an hour now.
  *Whose:* the main builder's, `web/` included; the second builder does not
  work on it. Branch `claude/wip-racer` for what is not gated yet.
  *Dates:* merged by 2026-12-18T12:00Z. If it is not whole by then, the
  steps that are merged are ticked under their own words (rule 4), the rest
  goes to "Set aside", and the final sweep begins.

### G2d, added by the owner (2026-12-17): Fable track, before the final long gate - the racer as a person plays it

- [x] **G2d - Three faults of `racer3d`, found when the owner played it** (the
  page built from `0d3002b`).
  *(Done 2026-12-17, sixty-eighth and sixty-ninth runs: merged as `ccb40dc`,
  the quick gate whole on that commit and before it on `c42d214`. After the
  finish only `r` and `q` count; the page shows whole pictures only; the
  race runs by itself, `racer3d --step` is the game as it was. In headless
  Chromium (`make web-test`, "live"): 40 pictures with no key after one
  tap, the gas held two minutes, every screen drawn a whole picture, `r`,
  `q`. Nine injected bugs caught: eight in `tests/os_mutants.txt`, the
  page's by hand. **A person has not driven it; the holds of 8, 6 and 3
  pictures are reasoned, not felt; the browser's test does not reach the
  finish of the running race** (the model's session `racer_live_finish`
  does). PROGRESS.md, sixty-eighth run, 4 to 11.)* The owner's words: the race freezes when the
  key is let go, "dont do this"; after a while of holding W "it just stops";
  "a green flash between frames". Seen again and traced the same day, in
  the app's own browser:
  1. **Holding W ends the game.** With W sent 30 times a second the three
     laps were over after about 57 s; the picture said "FINISHED: A KEY",
     and the next W of the held key was that key: `racer3d` left and the
     shell got the rest (`wwww...` at its prompt). *To do:* after the finish
     only `r` (again) and `q` (leave) count, every other key is thrown away,
     and the picture says so.
  2. **The green flash.** `web/index.html`'s `drawScreen()` copies the
     framebuffer whenever it is called, also while the list is being drawn:
     the sky's and the grass's `gpu_fill` are there and the road is not yet.
     In 402 of 768 samples taken while W was held, the row y = 112 was grass
     from edge to edge. *To do:* the page shows only whole pictures of this
     game (it prints a form feed after each; a copy of `fb_pix` taken then,
     in `web/ref_web.c`, would do). What draws without form feeds (the
     console on the framebuffer, `fbtest`, the first game if it has none)
     must look as it does now. **No RTL for this:** on the board the same
     half-drawn picture can be seen, because there is one framebuffer; write
     that as a known limit in `docs/GPU.md`.
  3. **The race runs by itself.** `racer3d` without options waits on the
     grid for the first key and then moves one step for each picture it
     draws, as fast as the machine draws them, whether or not a key came.
     This needs a way to ask the console whether a byte is waiting (a small
     `consctl` request is enough; its refusals tested like the others').
     The controls: a terminal sends no "key let go", so gas, brake and wheel
     hold for a short time after their last byte, long enough to bridge the
     keyboard's first repeat (about half a second), the wheel shorter than
     the gas if that drives better. On the page the browser does know when a
     key is let go: it may tell the game (a byte of its own for it, sent
     only while the racer has the terminal), so that steering is exact
     there. Choose what drives well, and write which.
     **Today's game, a step for each key, stays as `racer3d --step`:** the
     stored sessions and pictures (model, RTL, `rcc`, the page's 13) use
     that and need not change, because a race that runs by itself does not
     meet its keys at the same picture on the RTL as on the model. `--demo`
     stays as it is. The page's button types `racer3d`; the page's words, the keys under the
     picture, `docs/OS.md`, `web/README.md` and the README no longer say
     that it moves one step for each key.
  *Done when:* on the page, in headless Chromium, the button's race moves
  over many pictures with no key sent after the first, gas held for two
  minutes neither ends the program nor types anything at the shell, `r`
  starts again and `q` leaves; no picture the page shows in that time has
  the grass from edge to edge at the bottom row while the car is on the
  road; the `--step` sessions pass with their stored pictures; an injected
  bug for each of the three is caught; the quick gate has passed on it and
  it is merged. A person has not driven it: say so, the owner will.
  *Order and dates:* parts 1 and 2 first, they are small; one gate may serve
  all three. Merged by 2026-12-18T18:00Z. If part 3 is not whole by then,
  parts 1 and 2 are merged and ticked alone and part 3 goes to "Set aside".
  **G2d goes before the long gate (owner, 2026-12-17, 14:35Z: "dont run the
  long tests now just run this first").** The long gate has to run after G2d
  is merged in any case, so a run of it before that is time lost. If
  `scripts/gate.sh --long` is running when you read this, stop it (yours
  only), write in `PROGRESS.md` that it was stopped on the owner's word and
  which pieces had ended with what result, and begin G2d at once. This goes
  over "Next" 2 of the sixty-seventh run's entry. The long gate that counts
  for "The last state" is the one after G2d's merge.
  *Whose:* the main builder's, `web/` included. Branch `claude/wip-racer-live`.

### N2's timing, added by the owner (2026-12-17): second builder, if a run is free

No box: it is extra. The injected bugs (done, 2026-12-17) and Linux on the
out-of-order cores ("The final sweep") go first. The second builder (its pause lifted by the owner,
2026-12-17) may lay the
neural engine out once more so that **its hold times are met at the fast
corner** (now -0.136 ns; for example a larger hold margin in the repair, or a
repair with the wires' extracted delays before the router ends), `npu/npu.v`
and the 8 x 8 grid unchanged. Not beside the mutant runner or the gate.

- Hold does not depend on the clock, the slow corner's setup does: 20 MHz is
  not met there (17.7 MHz at most). So give each of the three laid-out
  designs (first chip, second chip, neural engine) one line in
  `docs/CHIP.md`: the clock at which setup and hold are met at **every**
  corner, from `scripts/chip_layout.py sta` at that period. The second chip
  has it at 13.89 MHz; the first should have it at about 20 MHz, to be
  shown; the engine at what the new layout gives.
- The new layout replaces the old one only when it is as good in everything
  else: router 0, the routed netlist 21 of 21, design rules 0, LVS matching,
  the pictures and the counts made again from it. Otherwise the old one
  stays, with a line on what was tried.
- "Timing met at every corner at that clock" is all it may be called: the
  antenna, fan-out and slew limits listed there stay known limits.
- Merged by 2026-12-20T00:00Z, or left out. The tools are those approved for
  N2, for this and nothing else.
- *Done (twenty-eighth backup run, 2026-12-17; docs/CHIP.md, "The clock
  at which every corner is met"):* the engine laid out again with hold
  repaired once more after the global route (1 buffer); router 0, the
  routed netlist 21 of 21, design rules 0, LVS matching, pictures and
  counts made again (2,350,104 transistors); **every corner met at 17.39
  MHz** (fast-corner hold +0.003 ns). First chip 19.23 MHz, second chip
  13.89 MHz. One net's extraction is in pieces and is cleared by a check
  that can fail (`sta --partial-net`, docs/CHIP.md).

### N2, added by the owner (2026-12-15): second builder, its first item

- [x] **N2 - A die shot of the neural engine.** Lay out the 8 x 8 engine of
  N1 (`npu/npu.v`, read only, `N=8`) as a block of its own on GF180, with
  its memories made small by its parameters (`AW_A`, `AW_W`, `AW_O`; about
  1 KiB in all, say which sizes: they become flip-flops here), so that the
  64 multiply-accumulate units are seen as the grid they are.
  *Condition dropped (owner, 2026-12-16):* it was to wait for W3, which is
  now the main builder's. *Start moved forward (owner, 2026-12-16):*
  the second builder works on N2 in the night of 2026-12-16, until
  2026-12-17T02:42Z, is then paused again, and goes on from
  2026-12-18T09:00Z (the owner lifted that pause on 2026-12-17). Not begun by 2026-12-19T06:30Z, it goes to "Set aside"
  with the reason.
  1. **Size first:** synthesize for the PDK's cells as `asic/synth2.ys`
     does. Over 120,000 cells (the second chip was 97,537): smaller
     memories, then `N=4`; say which was laid out and why.
  2. **The grid:** the placer makes a cloud of cells by itself, so each of
     the 64 units gets a region of its own in an 8 x 8 arrangement, found
     from the names in the netlist (`pa`, `pb`, `acc`) or from modules kept
     whole, with the memories and the control beside it. `npu/npu.v` is not
     edited. If units of their own cannot be had in the time, lay it out in
     regions for grid, memories and control, and say so.
  3. **The picture:** `docs/npu-layout.png` from the GDS, as X6's, with the
     regions' names and their cell counts; the transistor count in
     `docs/CHIP.md` and the README, as for the other chips.
  *Done when:* the router ends with 0 violations; the routed netlist gives
  the engine's right answers on at least one test of `scripts/npu_test.py`'s
  kind at those memory sizes; the picture and the counts are in. The
  design-rule check and LVS are run as X6's were, and `docs/CHIP.md` and
  the picture's caption say what each gave. If one has not finished, the
  caption says "laid out, not signed off": that is the honest name of the
  picture, not a reason to leave the box open.
  *Tools:* the owner's approval of 2026-12-10 for OpenROAD, the GF180MCU
  process data, KLayout and Netgen is extended to N2 (2026-12-15). Nothing
  is submitted anywhere.
  *Dates:* merged by 2026-12-20T00:00Z, or set aside with what was seen.
  *Done (twenty-first backup run, 2026-12-16; docs/CHIP.md, "The neural
  engine"):* N = 8, memories A 32 x 8 B, W 64 x 8 B, O 8 x 32 B (1 KiB,
  flip-flops), 82,306 cells synthesized; every unit, row readout, memory
  and the control in a region of its own; router 0 violations; the routed
  netlist passes the engine's 21 cases; `docs/npu-layout.png`; design rules
  0, LVS matching; 2,350,094 transistors. Known limits: 17.7 MHz at the slow
  corner (20 aimed at), hold not met at the fast corner, 1,032 antenna nets.

### Set aside (owner, 2026-12-15): not started, not owed

- **X12 - A vector unit.** A subset of the RISC-V "V" extension
  (Zve32x: integer vectors; VLEN a parameter, 128 by default) on the
  out-of-order core (or on the pipeline first, if quicker; say which), the
  reference model taught it, the official tests where they exist, gcc's
  vector code; a speed-up on benchmarks with vector loops (memcpy, vvadd,
  a picture filter), as a table over the memories.
- **X13 - Floating point.** F (and D if it pays), on both cores and
  the model, riscv-tests rv32uf (and rv32ud), Linux with the FPU in
  use, a floating-point benchmark.
- **X8 - A die shot of the out-of-order core.** Lay out the
  out-of-order core (`rtl_ooo/`, read only) as a chip of its own on GF180,
  at a commit the main builder has marked stable in PROGRESS.md, or else at
  the newest `claude/dev` commit whose gate passed (say which). Use its
  parameters to fit the cloud machine (smaller caches or predictor tables
  are allowed; say which sizes and why), never edits. Regions for its main
  parts (fetch and instruction cache, branch predictor, rename, reorder
  buffer and issue queue, ALUs, load/store unit and data cache) drawn from
  the placer's boxes, as X6 did, in `docs/chip3-layout.png`; its transistor
  count as for the others; the routed netlist runs at least the official
  tests' smoke set. If it cannot be done on the machine, say so with figures.
- **X7b - The second chip through the pad-ring sign-off** *(set aside by
  the backup builder, 2026-12-15, under the owner's rule 4)*. X7 as
  written: the X6 chip in the pad ring with every warning fixed and every
  deck clean. What was seen (docs/CHIP.md, "The second chip in the ring"):
  chip3 (4.13 mm die) laid out twice, router 0 violations, every corner
  met at 13.89 MHz; one full pass leaves 348 nets over the antenna
  ratios, whose 378 gates are kept in `asic/chip3_antenna.txt` for a diode
  pass; fan-out: 595 pins over 10, of which 93 are clock-tree buffers (11
  to 22 loads) and 502 count antenna diodes as loads, none over 10 logic
  loads (`scripts/chip_fanout.py`); DRC of the whole padded chip without
  the connectivity rules did not finish in 80 minutes, with them it was
  never started; LVS not run. Why set aside: one pass of the flow, the DRC
  and the LVS of this chip need about five hours on the machine the runs
  get, longer than a run, and each run starts on a fresh machine.
- **S8 - A tour for people who are not engineers.** `docs/TOUR.md`: one
  page that shows what the project is and has, in plain words, with the
  pictures the repo already makes (chips, OS, game, GPU, Linux session,
  browser demo) and short animations (GIF or APNG, each under 3 MB) made
  from simulation output: the OS booting, the game played, the GPU drawing.
  Each claim links to the place in the repo that proves it. No numbers
  that are not in the README.
- **X2c - rcc compiles real programs.** Structs passed and returned by
  value; then Lua 5.4.7 and Dhrystone (with a K&R-to-ANSI front only if
  needed, documented) built by rcc, Lua's own test suite passing inside the
  OS as it does with gcc's build; the results on the RTL.
- **O1 - New programs for the OS.** Original programs only (no ports of
  existing games or their art): a calculator with history, a paint program
  that uses the GPU, a small text adventure written for this project, a
  `top`-like process viewer. Each with a typed session in the gate on the
  model and one on the RTL, and a picture for the tour.

## From here on: two tracks, never at the same time

*Owner, 2026-12-14: the two builders now work at the same time.* The main
builder keeps `claude/dev` and its RUNLOCK as before. The backup builder
works on its own branch `claude/wip-opus`, with its own lock file
`OPUSLOCK` there, never takes or touches `RUNLOCK`, and changes only its own
territory (its Opus-track items: `npu/`, its chip, Linux, web, compiler and
docs files; never `rtl/`, `rtl_ooo/`, `rtl_mp/`, `gpu/`, `soc/`, `fpga/`, the
OS kernel or the reference model's behaviour). When one of its items is done
and its branch passes the whole gate, it merges that branch into
`claude/dev` (a merge commit, never a force-push) and says so in a short
`PROGRESS.md` entry headed "backup builder (Opus), merge". The main builder:
leave `claude/wip-opus` alone; treat such a merge like any change to
`claude/dev` (the gate on arrival applies, and so does CLAUDE.md's
exception, from the gated commit its `PROGRESS.md` entry names); answer its `REQUESTS.md` items as
before. Where the text below says "never at the same time", this note
overrides it.

The owner changed the plan on 2026-12-08. The board is no longer the goal;
the question is how far a from-scratch design can go towards what modern
cores do, measured per clock cycle in simulation. The remaining work is in
two lists. Only one run is ever active (one `RUNLOCK`, as before).

- The **main builder** (the task that fires at 14 minutes past) works the
  **Fable track**: G1 above, then the items under "Fable track" below, in
  order. If it finishes them all, it continues with the Opus track.
- The **backup builder** (fires at 44 minutes past, only takes over when the
  main builder is not starting) works the **Opus track** and nothing else.
  CLAUDE.md, "Two tracks", says what it may and may not touch.

### Fable track (after G1)

Each rung must be complete, in `make check`, with its figures in the README,
before the next is begun, so that wherever the work stops, the last finished
rung is a finished result. For every rung the README gives CoreMark/MHz and
Dhrystone DMIPS/MHz and cycles per instruction beside the pipeline's, and
beside published figures for other open cores (with the source of each
figure cited); never a figure that was not measured here presented as this
core's.

- [x] **X1 - Out-of-order core, basic.** A second core, `rtl_ooo/`, behind
  the same bus and trace interfaces and the same privileged architecture
  (machine, supervisor and user modes, Sv32): register renaming, a reorder
  buffer, issue queues, a load/store queue with store-to-load forwarding,
  precise exceptions and interrupts, recovery from mispredicted branches.
  One or two instructions per cycle is enough here. It is not for the Tang
  Nano 9K; report its size for a larger FPGA.
  *Done when:* it passes everything the pipeline passes (official tests in
  the `p` and `v` environments, directed tests, random programs against the
  reference model with interrupts, paging and bus stalls, on both
  simulators), injected bugs in it are caught, it boots this project's OS
  and runs the OS tests, and its figures are in the README.
  *Done 2026-12-08 (fifteenth run):* `rtl_ooo/rv32_core.v`, `make ooo` in
  `make check`, 48 of 48 injected bugs caught, figures and size in the
  README and `docs/OOO.md`. One instruction wide. Not run on it: the
  formal checks, Lua, a netlist (`docs/OOO.md`, "Left open after X1").

- [x] **X4 - Out-of-order core, wide and modern.** Make it a design of the
  kind current cores are: at least four instructions fetched, renamed and
  retired per cycle; a large instruction window; a TAGE-class direction
  predictor with a branch target buffer, return stack and indirect
  predictor; speculative loads past unresolved stores with a memory
  dependence predictor and recovery; instruction and data caches (and a
  second level) in front of a memory with a realistic latency, with a
  stride prefetcher; move elimination and other renaming tricks if they
  pay. Every structure's size is a parameter. Keep a change only if the
  benchmarks improve and every check passes; record each experiment, kept
  or not, in `docs/OOO.md`.
  *Done when:* all of X1's checks pass on it, a table in the README shows
  what each technique gained, and the memory model's latencies are stated
  beside every figure.
  *Begun 2026-12-08 (sixteenth run), not done.* On `claude/dev` since
  the twenty-second run (2026-12-11): branch prediction (TAGE, return
  stack, indirect targets); a fetch unit with an instruction cache;
  four instructions renamed and retired a cycle, the group going on
  behind a branch predicted not taken; three ALUs; a data cache
  (write-through); a store's address before its data; a store buffer;
  a model of a memory with a stated latency (`rtl_ooo/ooo_memlat.v`,
  `OOO_MEM_LAT`: every answer on both buses that many cycles later, a
  request a cycle); **and the refill of whole lines: a load that misses
  the data cache brings the other seven words of its line, and the
  fetch unit asks for a line's words one behind the other** (one line
  at a time). Dhrystone DMIPS/MHz and CoreMark per MHz: **3.220 and
  5.691 with memory answering in the next cycle, 3.216 and 5.691 after
  four cycles, 3.203 and 5.690 after ten, 3.157 and 5.687 after
  thirty**; those two programs live inside the caches, and the small
  benchmarks show what the latency costs where they do not (`memcpy`:
  9,577 cycles, 10,604, 15,165, 35,385; before the refill 10,575,
  21,691, 48,943, 139,783). **A fault in the data cache that had been
  there since the eighteenth run was found and mended in the
  twenty-second** (`docs/OOO.md`, "The data cache"). All of X1's
  checks pass on it (`make ooo`, in the gate), and builds with a
  reorder buffer of 64, with branches acted on at retirement, and with
  a latency of three. The README has the table of what each technique
  gained. It boots Linux to the shell and runs the backup builder's
  session when typed at the board's rate (`+uart_pause`, on
  `claude/dev` since the twenty-fourth run; `scripts/linux_boot.py
  --on ooo`, by hand, not in the gate). Its injected bugs (144):
  README, out-of-order row (168 since the twenty-fourth run). **Since
  the twenty-fourth run (2026-12-11) also on `claude/dev`**
  (`docs/OOO.md`, "Several refills at a time", "The prefetcher", "The
  second level"): up to four lines fetched at a time, a store's line
  fetched when its address is known, loads set aside while their word
  is on its way, a stride prefetcher (`memcpy` after thirty cycles:
  35,385 cycles to 21,383; on the SoC's memory 9,577 to 8,907), and a
  second-level cache, off by default (`OOO_L2`; the operating system's
  kernel tests after thirty cycles: 32,478,122 cycles to 25,288,451;
  the small benchmarks almost nothing). Two of the fills' injected
  bugs survive. **Since the twenty-fifth run (2026-12-12):** a
  branch target buffer in the fetch unit (`OOO_BTB`; `docs/OOO.md`,
  "The branch target buffer"): the fetch goes on at a jump's target
  before the jump is decoded and the group renamed in a cycle goes on
  behind it. CoreMark 5.691 per MHz to 5.708 on the SoC's memory (5.688
  to 5.705 behind the second level at thirty cycles), `returns` 2.2%
  fewer cycles; Dhrystone unchanged but for thirty cycles without the
  second level, where it is 0.6% worse. One of its nine injected bugs
  survives. **Since the twenty-sixth run (2026-12-12):**
  multiplications in a pipeline of three cycles that takes a new one
  every cycle (`rtl_ooo/ooo_mul.v`, `OOO_MULP`; `docs/OOO.md`, "The
  multiplier"), where one multiplication or division at a time went
  through the SoC's iterative multiplier. CoreMark 5.708 per MHz to
  7.431 on the SoC's memory (7.431 after four cycles, 7.430 after ten,
  7.425 after thirty, 7.426 after thirty behind the second level),
  Dhrystone 3.220 DMIPS/MHz to 3.275 (3.271, 3.258, 3.210, 3.212),
  `spmv` 42% fewer cycles, `returns` 25%; the benchmarks that do not
  multiply are unchanged. It is a model of such a multiplier, not a
  design of one: nothing is known about this core's clock. Fifteen
  injected bugs; four of them can only be noticed with a longer
  multiplier and are caught on a build with eight cycles that `make
  ooo` now has (`make ooo-mulp`), by hand so far. **Since the
  twenty-seventh run (2026-12-12):** loads go ahead of older stores
  whose address is not known (`OOO_MDP`; `docs/OOO.md`, "Loads past
  stores"); a store whose address then turns out to be such a load's
  word has the load made again when it retires and everything behind
  it dropped, and a table of 64 bits makes the loads that were wrong
  wait (no store sets; the restart is at retirement, not when the
  store's address arrives). Dhrystone 3.275 DMIPS/MHz to 3.294 on the
  SoC's memory (3.290 after four cycles, 3.277 after ten, 3.229 after
  thirty, 3.230 after thirty behind the second level), `qsort` 2.2%
  fewer cycles, `rsort` up to 1.2% with a memory that is not ideal and
  18 cycles more with the ideal one; CoreMark unchanged (7.431). No
  load is made again in the twelve benchmarks, so `sw/aliases` was
  added, where they are (in `make ooo-bench`, with budgets). Twelve
  injected bugs, tried by hand: eight fail directed tests, three the
  budget of `aliases`, one survives (it only costs cycles, in a case
  no program here has). **Since the twenty-eighth run (2026-12-12):**
  a second load a cycle (`OOO_LD2`; `docs/OOO.md`, "A second load a
  cycle"): the oldest ready load the memory port has not taken is
  answered beside it, from the data cache or from an older store in
  the reorder buffer, never from the bus; one TLB port still (under
  paging: two loads in one page), a second PMP checker; the prefetcher
  is shown both loads and keeps one request that could not start.
  Dhrystone 3.294 DMIPS/MHz to 3.627 on the SoC's memory (3.622 after
  four cycles, 3.605 after ten, 3.415 after thirty, 3.416 after thirty
  behind the second level), CoreMark 7.431 per MHz to 7.816 (7.815,
  7.813, 7.801, 7.801), `towers` 32% fewer cycles, `rsort` 15.5%,
  `median` 9.8%; nothing worse at any of the five memories.
  Twenty-three injected bugs, tried by hand: eighteen fail directed
  tests, four the budgets, one survives (it only moves cycles between
  two benchmarks). **Since the thirtieth run (2026-12-12; through the gate and
  on `claude/dev` since the thirty-first):** a
  second store a cycle (`OOO_ST2`; `docs/OOO.md`, "A second store a
  cycle"): one store behind the head of the reorder buffer retires
  with it into the store buffer, the data cache has a second write
  port, and the store is held back while a refill waits for the bus
  behind a store. Found by `make ooo-where` (counters in the
  testbench that read the core; "Where the cycles go, measured
  again"): a store with everything that was not the head was the
  oldest entry not retiring in four cycles of ten in `rsort`, `memcpy`
  and `towers`. `rsort` 11.3% fewer cycles on the SoC's memory (10.5%
  after four cycles, 10.2% after ten, 1.9% after thirty, 2.6% behind
  the second level), Dhrystone 3.627 DMIPS/MHz to 3.650 (3.645 after
  four cycles, 3.628 after ten, 3.477 after thirty, 3.479 behind the
  second level), CoreMark 7.816 per MHz to 7.818 (7.817, 7.815, 7.803,
  7.804), `towers` 2.2%; **`memcpy` 0.2% worse after four cycles and
  1.0% after ten, `qsort` 6 cycles on the SoC's memory**. Sixteen
  injected bugs, tried by hand: fourteen fail directed tests, two only
  the budgets. **Built in the thirty-first run (2026-12-12), gated and
  merged in the thirty-second:** a larger window (a reorder buffer of 64, 128 physical
  registers, an issue queue of 32) and a store's own word fetched
  instead of its line (`docs/OOO.md`, "A larger
  window"): Dhrystone 3.650 DMIPS/MHz to 3.794, CoreMark 7.818 per
  MHz to 7.851, `spmv` 5.3% fewer cycles; `towers` 0.9% worse.
  **Not begun:**
  a second load that can go to the bus, a second TLB port, a second
  address for stores a cycle and more than one store behind the head,
  two predictions a cycle, store sets (which store a load depends
  on), move elimination, loads over two words from the cache (tried
  on `claude/wip-ooo-ld2`, gained nothing on these benchmarks, not
  kept). **Thirty-third run (2026-12-13):** nothing added. Nine forms
  of the second store's hold measured at five memories, none better
  everywhere, the rule unchanged (`docs/OOO.md`, end of "A larger
  window"); the size of the core with the larger window could not be
  measured (`make ooo-synth-stat` fails on it: `PROGRESS.md`); the
  runner on the larger window has tried 66 of the 244 injected bugs
  (65 caught, the one survivor now caught by a budget). **Thirty-fifth
  run (2026-12-13):** nothing added; 23 more injected bugs tried on
  the larger window, all caught (89 of 244; the caveat about the
  baseline is in `PROGRESS.md`). **Thirty-sixth run
  (2026-12-13):** nothing added; 52 more tried with the baseline
  finished, 51 caught, `o_wide_store_sent_for_wrong` survives (141 of
  244 tried, 104 not; the survivor is an open hole: `PROGRESS.md`). **Thirty-seventh run (2026-12-13):** nothing added to the core;
  the survivor is closed (`sw/devstores`, a benchmark of stores to a
  device with budgets, catches it: 28,030 cycles against 16,035);
  `make ooo-ablate` measures the core with each technique switched
  off at the five memories, 144 of 210 figures so far
  (`docs/ooo_ablation.txt`), the README's table from it is owed;
  `docs/OOO.md`, "Where X4 stops", is written (the note's item 3);
  the runner judged nothing (104 still not tried). **Thirty-eighth run
  (2026-12-13):** nothing of X4 moved (the runner judged nothing
  again, the ablation was not run); X5 was begun beside the gate
  instead, see there. **Thirty-ninth run (2026-12-13):** **the
  ablation is complete (210 of 210 figures) and its two tables are in
  the README**, every technique switched off in turn at the five
  memories (the note's item 2; item 3 was done in the thirty-seventh
  run). The runner judged nothing again (its baseline ran into a host
  time limit beside the gate): 104 still not tried, and that alone
  keeps the box open. **Fortieth run (2026-12-13/14):** the
  runner's baseline passed and 14 of the 104 were tried, 14 caught;
  **90 not tried**, which keeps the box open.

  *Owner, 2026-12-13: X4 stops here; X5 next.* Add no more techniques
  to the out-of-order core. Finish X4 in this order, then begin X5:
  (1) the runner over the out-of-order core's injected bugs not yet
  tried (156 after the thirty-fifth run), each survivor dealt with as
  usual; (2) the README's table of what each technique gained, with the
  memory model's latencies beside every figure, as the core stands;
  (3) in `docs/OOO.md`, what was not begun (two predictions a cycle,
  store sets, move elimination, more memory ports, eight fill buffers)
  marked as left by the owner's choice, not tried. The size of the
  larger core may wait. Then mark X4 done as far as its *Done when*
  is met, saying what is left, and start X5: several cores, on
  whichever core gets the multi-hart tests and the OS on 2 and 4 cores
  passing soonest (the pipeline first if that is quicker, the
  out-of-order core after), to X5's *Done when*.

  *Closed in the fifty-first run (2026-12-15), as far as the owner's
  note above asks.* (1) Every injected bug of this core that was the
  main builder's to try has been through the runner with its baseline
  passing: the last 24 in the fiftieth and fifty-first runs, 23 caught
  at once and `ld2_shown_twice`, which survived, caught since by a
  budget added for it (`ooo-lat9 vvadd`; the runner: "CAUGHT
  ld2_shown_twice by bench", baseline passing). (2) and (3) were done
  in the thirty-ninth and thirty-seventh runs. `make ooo` is in both
  gates. **Left, and said here rather than hidden:** the new budget is
  in `make ooo-bench`, so in the long gate, which has not run since it
  was added (the runner's baseline ran `make bench` with it and
  passed); the 17 `xmp_` and `l2_other_core_` entries are X9's and are
  not yet through the runner; what was never begun is in `docs/OOO.md`,
  "Where X4 stops".

- [x] **X5 - Multi-core.** Several cores (a parameter; test with 2 and 4)
  sharing memory: an interrupt controller with inter-processor interrupts,
  LR/SC and AMOs correct between cores, cache coherence if the caches need
  it. The reference model runs several harts; tests of atomics, locks and
  memory ordering under random interleavings. The OS kernel made safe for
  several processors and scheduling across all of them.
  *Done when:* the multi-hart tests pass against the reference model, the
  OS boots on 2 and 4 cores and its tests pass, and a parallel workload
  shows a measured speed-up, given in the README.
  *Begun 2026-12-13 (thirty-eighth run), not done* (`docs/MP.md`). On
  `claude/dev`: the reference model with several harts (`+harts`, an
  order of steps given from outside) and six programs for them (`make
  mp-ref`, in the gate; nine bugs injected into the model, all caught).
  On `claude/wip-mp`, not merged, not through the gate: the pipeline
  with a hart number, a lock on the data bus for LR, SC and the AMOs
  and a snoop of the other cores' writes; `rtl_mp/mp_bus.v`;
  `tb/tb_mp.v`, where 1, 2 and 4 cores pass seven programs and thirty
  random ones with traces identical to the model's, on both simulators;
  18 injected bugs in `tests/mutants.txt` there, 14 judged by the
  runner and caught, 4 not judged. Not begun: a SoC with several cores,
  the kernel, a workload, any figure.
  **Thirty-ninth run (2026-12-13), all of it on `claude/wip-mp`, not
  merged: the whole gate has not run on the branch.** The SoC with 2
  and 4 cores (`SOC_MP`; a memory with a port per core, simulation
  only) and a bare program on it (`make mp-soc`), which found a core
  that could wait for the bus for ever with four (mended;
  `tests/mp/starve.S`); the kernel and the firmware for several harts
  (one kernel lock, a scheduler per hart, inter-processor interrupts);
  the kernel's 21 tests and the seven sessions at the shell passing
  with 2 and 4 processors on the model and on the RTL (`make os-mp`;
  on the RTL with four only after the kernel stopped waiting for its
  lock with atomic instructions, which had starved the bus until typed
  characters were lost); a parallel workload: 1.99 times as fast with
  two cores and 3.81 with four (3.80 for work that loads and stores in
  every step), measured in the kernel's ticks on the RTL; 17 more
  injected bugs. Every clause of *Done when* is met there. Left before
  the box: the gate on the branch, the January kit rebuilt, the merge,
  the README's figures (`PROGRESS.md`, thirty-ninth run, "Next").
  **Fortieth run (2026-12-13/14), on the branch:** `claude/dev` merged
  into it, the January kit rebuilt (all designs above their clocks),
  `make bench` unchanged for the pipeline, `make mp` passing on the
  merged tree, the README's row written. Left: the gate on the branch,
  the merge, the box.
  **Forty-first run (2026-12-14): done, merged.** The whole gate on the
  branch (`make mp` is in `make check`); it found three stored outputs
  of the OS tests that depended on the kernel's size, written again;
  every target passed (`PROGRESS.md`, forty-first run, for which commit
  each ran on). Not done, and not asked by *Done when*: six injected
  bugs of the bus and the SoC never judged; the graphics, filesystem
  and Lua tests on several processors; the out-of-order core in a
  system of several (X9).

#### The gate made shorter (owner, 2026-12-14) - do this first, before X9's merge

The whole of `make check` now takes over two hours and no longer fits in a
run with work beside it. Split it, measuring rather than guessing:

1. Time every target of `make check` on the run's machine (four processors,
   nothing beside it) and write the table in `docs/GATE.md`.
2. `make check` becomes the quick gate: **at most 45 minutes** of wall-clock
   time with `scripts/gate.sh`'s pieces side by side. It keeps every kind of
   check (official tests, directed, formal, a share of the random programs,
   the OS and the out-of-order core's smoke runs, 2 cores of each kind,
   the browser test) in a shorter form where the full one is long: fewer
   random seeds, shorter sessions, 2 cores instead of 4.
3. Everything else goes in `make check-long` (Linux boots, 4 out-of-order
   cores, the long random sweeps, the full OS sessions on every core, the
   ablation): nothing is dropped, only moved. It runs on `claude/dev` at least
   once a day (about every eighth run, in a run of its own if needed) and
   before any milestone's box is ticked; its result and commit go in
   `PROGRESS.md`. A red `make check-long` is fixed first, like a red gate.
4. Merging needs `make check` green on the merge's tree, and `make
   check-long` green on that tree or on a `claude/dev` commit of the last day
   whose difference does not touch what the failing part would test (say
   which).
5. The rule of CLAUDE.md, "`claude/dev` must always pass `make check`", is
   kept for the quick gate; the injected bugs must still be caught by
   `make check` or `make check-long` (say which, per class).

*Forty-fifth run (2026-12-14): 1 done, 2 and 3 written, not merged.* Every
target of the long gate timed with nothing beside it (all passed, `bb6dcf2`;
`docs/GATE.md` on `claude/wip-gate-split`). `make check` (19 `q-*`
targets, four pieces) and `make check-long` (the old list) are on that
branch; the quick gate's first run: three pieces passed in 28, 30 and 32
minutes, the fourth was in its last command at 35. Left: trim `q-os` and `q-ooo-smode`, a
whole passing run inside 45 minutes, an injected bug it catches, the merge.

*Forty-sixth run (2026-12-14): done and merged* (`afeec40`). The quick
gate passed whole in 22 min 46 s with nothing beside it and stopped on
two injected bugs (one of each core); `make check-long` passed the same
day on `claude/dev` (`69c2c1f`, 2 h 01 min). The times of that run are in
`PROGRESS.md`, not yet in `docs/GATE.md`.

#### Less time lost (owner, 2026-12-14) - for both builders, from now on

1. **Nothing heavy beside the gate.** While `make check` (or `make
   check-long`) runs, run nothing beside it that loads the machine: no mutant
   runner, no long simulations, no builds of your own; only reading its logs
   and light editing. Watch the disk (`df -h`) before anything that writes a
   lot. A rerun caused by your own load is a fault to avoid, not routine.
2. **Shorter records.** A run's `PROGRESS.md` entry is at most about 40
   lines: what was done, measured (the key figures), left, blocked, next.
   Details belong in the `docs/` file of the item. The README stays a
   summary: one or two sentences and a link for each row, the full figures
   in `docs/`; bring the README down to about a third of its present size
   (103 KB) in one go, moving text to `docs/`, not deleting facts.
3. **Experiments measured at two memories.** A change that is being tried
   is measured with the ideal memory and with main memory at 30 cycles
   behind the caches only. The full table over the five memories (the
   ruling of 2026-12-09) is measured once, for a change that is kept and
   merged, and every figure in the README still comes with it.
4. **The out-of-order core's untried injected bugs go to the second
   builder.** The main builder no longer runs the mutant runner over old
   lists; for its new work it tries the new injected bugs by hand (or the
   runner on those alone) as now. The second builder (Opus) spends up to an
   hour of each of its runs on the remaining lists, on its own machine,
   recording the results in `docs/OPUS-LOG.md` and any survivor in
   `REQUESTS.md` for the main builder.

#### Fable track, next list (owner, 2026-12-14)

After X5, in this order. The owner's idea: the out-of-order core made
multi-core first, then used for what follows. The memory-latency ruling
below holds for every figure of the out-of-order core. Where a check on
four out-of-order cores is too slow for `make check`, a smaller one goes in
the gate and the full one is a make target of its own, run and logged every
few runs, its time stated.

- [x] **X9 - The out-of-order core, multi-core.** 2 and 4 out-of-order cores
  (`SOC_MP` with `OOO=1`) sharing memory, their caches kept coherent: a
  protocol of the MSI/MESI kind on the shared bus or a directory, the
  second level shared or per core (measure, say why), LR/SC and the AMOs
  correct between cores, the store buffers and loads past stores correct
  under other cores' writes (the memory model RVWMO, or stronger: say
  which). All of X5's tests (`make mp`'s programs, the random ones, the
  OS) on it against the reference model; injected bugs for the coherence.
  *Done when:* those pass on 2 and 4 out-of-order cores, and the README
  gives the speed-up over one, as a table over the memories.
  *Begun 2026-12-14 (forty-second run), on `claude/wip-ooo-mp`, not
  merged, not through the gate* (`docs/OOO.md` there, "Several of this
  core"). There: the bus lock for LR, SC and the AMOs; another core's
  write empties the word in both caches, drops an answer on its way and
  has the loads that used the word made again (the memory model is TSO;
  the reference model has a store buffer per hart, `+tso=1`, and the
  testbench writes the order things took effect in); FENCE waits for the
  store buffer. `make mp`'s programs, 90 random ones, `sw/mpsoc` and
  the OS's kernel tests and sessions pass on 2 and 4 cores, by hand.
  **The protocol is valid/invalid over write-through caches, not MSI or
  MESI** (README, Needs owner, 13). Speed-up on the ideal memory only:
  compute 2.00 and 3.95, memory 1.63 and 1.35. Left: the gate on the
  branch and the merge; the table over the memories; a bound on the
  speed-up in a check; the second level per core against shared, which
  was not measured; `tests/mp/starve.S`, whose bound these cores do not
  meet with a slow memory (`PROGRESS.md`, forty-second run).
  *Forty-third run (2026-12-14): still not merged; the gate on the
  branch did not end inside the run. On the branch:* counters of what
  the shared bus carries (`make ooo-mp-where`) and the table's target
  (`make ooo-mp-table`; four memories of five measured). **The memory
  part's 1.35 on four cores is two things: the bus is full (its limit
  for that program is 2.6 on any number of cores), and half of what it
  carries is loads missing the direct-mapped data cache, because the
  kernel gives four processes that start together every fourth page
  each. With a data cache of 64 KiB: 1.88 and 2.38** (`PROGRESS.md`,
  forty-third run; `docs/OOO.md` on the branch, "Where the bus's cycles
  go").
  *Forty-fourth run (2026-12-14): merged* (`5b7a266`, the whole gate on
  the branch, five pieces; `make ooo-mp` is in `make check`). Box open:
  the README's table, the second level per core against shared, a bound
  on the speed-up in a check.
  *Forty-seventh run (2026-12-15):* the table's last row measured (30
  cycles behind a second level per core: 1.97 and 3.89 in registers,
  1.68 and 2.09 in memory) and the whole table put in the README. Box
  open: the second level shared, the bound in a check.
  *Forty-eighth run (2026-12-15), on `claude/wip-ooo-l2s`, not merged,
  not gated:* a second level the cores share (`OOO_L2S`), with its own
  checks (`make ooo-l2s`, passing) and 24 injected bugs (all caught, by
  hand). Measured, memory at 30 cycles: on two cores the same as one
  for each core; on four the work in memory takes 47 ticks shared (43
  with a cache four times as large) against 33 with one each, so one
  for each core (`docs/OOO.md` on the branch, "A second level the
  cores share"). Box open: the merge, the bound in a check.
  *Forty-ninth run (2026-12-15):* merged (`789d57a`; the quick gate on
  `51ce69c`): the shared second level with `make ooo-l2s` in both
  gates and its 24 injected bugs caught through the runner; the bound
  on the speed-up (`make ooo-mp-par`, in `make ooo-mp` and on two
  cores in the quick gate), which `xmp_cache_place_emptied` fails.
  Nothing of the *Done when* is left.
  *Fiftieth run (2026-12-15): done.* `make check-long` passed on
  `3f8a909` (the merge `789d57a` and record files; five pieces, 07:17:00
  to 09:15:38 UTC, nothing beside it; `PROGRESS.md`, fiftieth run).
- [x] **X10 - Linux on several cores.** L1's Linux with SMP: OpenSBI
  starting every hart, the timer and the inter-processor interrupts it
  needs, `nproc` saying 4. On the model, on 4 pipelines (in the gate if it
  fits) and on 4 out-of-order cores; the typed session plus a parallel
  workload whose speed-up is measured.
  *Done when:* it boots and its session passes on all three, figures in
  the README.
  *Begun 2026-12-14 (forty-fourth run), on `claude/wip-linux-smp`, not
  gated:* the build for four harts; on the model Linux brings up 4 CPUs
  and `nproc` says 4; the workload has not run right yet; nothing on
  the RTL.
  *Forty-ninth run (2026-12-15), on the branch:* the session passes
  whole on the model (4 CPUs, the workload ends, `smp.expected`
  written). On four pipelines it boots and brings up 4 CPUs, then the
  first typed byte is lost and the session does not run: failing, not
  looked into. Nothing on out-of-order cores.
  *Fifty-first run (2026-12-15): merged* (`abe6e5e`; the quick gate
  passed on `ac144f5`). **The session passes on all three**, typed at
  the board's rate on the RTL: the model (736,839,665 instructions),
  four pipelines (278,411,732 cycles; four jobs at once 3.33 times as
  fast as one after another) and four out-of-order cores (173,663,144
  cycles; 3.25; the main builder's own run, started at 10:38 UTC,
  before the owner's note above asked it not to: not to be repeated
  here). `make linux-smp` (the model and four pipelines, the speed-up
  at least 2.5) is in `make check-long`; four out-of-order cores are
  `make linux-smp-ooo`, by hand, 56 minutes. An injected bug
  (`mp_soc_msip_hart0`) fails the test on four pipelines. Figures in
  the README and `docs/LINUX.md`, "Several harts". **Box open until
  `make check-long` passes with `linux-smp` in it.**
  *Fifty-second run (2026-12-15): done.* `make check-long` passed on
  `90e1373` with `linux-smp` in it (2,341 s there: the model and four
  pipelines, the same figures), the gate's fifth piece run as three
  parts on that commit (`PROGRESS.md`, fifty-second run; `docs/GATE.md`).
- [x] **X11 - Performance and efficiency cores.** One SoC with 2
  out-of-order cores and 2 or 4 pipelines, coherent, as Apple's P- and
  E-cores: the OS (and Linux, as far as it goes) knows which is which, and
  the OS's scheduler puts the busy task on a fast core and the waiting
  ones on the small cores. Measured: a mixed workload's time against all
  small and all large, and the cores' area from synthesis (or the gate
  count, if the LUT mapping still fails) as the cost.
  *Done when:* its tests pass against the model and the figures are in
  the README.
  *Fifty-third run (2026-12-15): finished but for the long gate, merged,
  box open until `make check-long` passes with `pe` in it.* The SoC with
  both kinds of core (`MP_BIG`), a register that says which harts are
  fast, the kernel's scheduler for two kinds, a mixed workload
  (`docs/MP.md`, "Fast cores and small cores"). On the model the busy
  processes' turns are on fast cores 92 to 99% of the time. **On the
  RTL** of two out-of-order cores and two pipelines: the cores the
  register calls fast do the same work 2.56 times as fast (`make
  pe-soc`); the kernel's 22 tests pass; the mixed workload takes 40
  ticks against 60 on four pipelines and 38 on four out-of-order cores,
  94% of the busy processes' turns on the fast cores (`make pe`). 8 of 8
  injected bugs in the scheduler and 5 of 5 in the register caught. The
  cores' size: `make pe-synth-stat`, in the README. `q-pe` is in `make
  check` (every target passed on `af8eabe`, the first piece in two
  parts: PROGRESS.md), `pe` in `make check-long` (passed by hand; the
  long gate has not run with it).
  *Fifty-fourth run (2026-12-15): the long gate on the merge, not whole.*
  One failure (`lua-test`: a printed time of `sort.lua`, a tick later
  with the larger kernel; its expected line written again, `04f6112`,
  and passed); every other target that ended passed; `pe`, and `ooo-mp`
  and `npu-soc-test` of `make ooo` had not ended when the run
  stopped. The box stays open until those three pass.
  *Fifty-fifth run (2026-12-15): ticked.* The three passed on arrival, on
  `70f4dd2` (which differs from `04f6112` in `PROGRESS.md`, `README.md`,
  `ROADMAP.md` and `RUNLOCK` only), side by side on a new machine, 23:16
  to 23:45 UTC: `make pe`, `make OOO=1 BUILD=build/ooo ooo-mp`, `make
  OOO=1 BUILD=build/ooo npu-soc-test`. With them every target of `make
  check-long` has passed on the merge of X11, in parts, over two runs
  (PROGRESS.md, fifty-fourth and fifty-fifth runs, name which on which
  commit).
  - Known limit: Linux is not told which core is which, and has never
    run on a machine of two kinds ("as far as it goes" went no further:
    `docs/MP.md` says what it would take). No lock-step comparison of a
    mixed machine with the model; one mixed shape on the RTL (2 + 2).
  *Then, shown plainly (owner, 2026-12-15): a small last step of X11, not
  an item of its own.* Begun only once X11 is merged and ticked by its
  *Done when* above, which this does not change. One command in the OS
  (`pe` made a program of `os/bin`, or a live view beside `ps`; whichever
  is less) that anyone can run and understand:
  - a line for each core, named fast (P) or small (E), with what runs on it
    now, drawn again a few times a second while the mixed workload runs, so
    that the busy processes are seen on the P-cores and the waiting ones on
    the E-cores; at the end each process's share of turns on each kind,
    from the counts the kernel already keeps (`procinfo`);
  - a before and after: the same workload on the same cores with the
    scheduler blind to the kinds (as it was before X11) and then aware of
    them, both times and the ratio. The figures are the RTL's, in clock
    cycles or ticks, and stand in the README beside X11's against all small
    and all large. The model has no speed: run there, the command shows
    where processes run and says that it measures no time. Whatever the
    ratio is, it is the one given; the workload is not tuned for it.
  A typed session with it on the model in the gate, shown to fail with one
  of the `pe_` bugs; a picture or short text capture of it in `docs/MP.md`.
  Not begun after 2026-12-19T00:00Z; merged by 2026-12-19T18:00Z, or a
  plain line here says that it was not done and why. X11 stays ticked
  either way.
  *Fifty-fifth run (2026-12-15 to 16): done and merged (`0218cd1`).* The
  command is `pe`, a program of `os/bin` (`pe` draws in place, `pe -l`
  one picture below the other); the kernel got one system call for it,
  `cpu()` (what is on each core at one moment; the scheduler's heed of
  the kinds off and on). **On the RTL of two out-of-order cores and two
  pipelines: blind 57 ticks of 100,000 clock cycles, aware 40, 1.43 times
  as long blind** (`make pe`, its last command). The aware time is
  steady; the blind one is not (52, and 41 aware, in a build of the
  command that differed in one line): `docs/MP.md`, "Shown plainly",
  says what the figure is worth and has the capture. On the model the
  command is typed in the gate under four orders of the harts (`q-pe`),
  and says that its ticks mean nothing there. 7 of the 8 `pe_` bugs fail
  it (the eighth is caught by X11's own check), and 7 of 7 new ones in
  the system call and the command (`pev_`). The quick gate passed on the
  work and again on the merge; of the long gate `pe`, `web-test`,
  `cc-test`, `os-test` and `gfx-test` were run on it and passed
  (PROGRESS.md, fifty-fifth run: the rest of the long gate has not run
  on it).
- [x] **X14 - The neural engine joined.** When the backup builder's N1
  leaves its request in `REQUESTS.md`, before the next of these: the
  engine on the SoC's bus, the reference model's device, an OS driver
  and a program that uses it, checked as N1's demo is.
  *Begun 2026-12-14 (forty-sixth run), on `claude/wip-npu-soc`, not
  merged:* all four parts written (`SOC_NPU`, the model's device, the
  system call `npu`, `os/bin/digits`), with `sw/nputest` and 32 injected
  bugs listed. Passes on the model and on the pipeline's RTL on both
  simulators (`make npu-soc-test`, the kernel's tests, the session), on
  the out-of-order core in Verilator so far. Left: the rest on that
  core, the injected bugs, `make january`, the gates.
  *Forty-seventh run (2026-12-14): merged* (`bb43dea`, quick gate
  passed). The injected bugs run: 16 of 16 in the SoC on each core (12
  before `sw/nputest` was made to see four more), 15 of 15 in the driver
  (13 of 16 before; one taken off the list as not visible with this
  engine). The kit rebuilt, unchanged. `q-npu-soc` in `make check` for
  both cores, `npu-soc-test` in `make check-long`. **Box open until
  `make check-long` passes with it.**
  *Forty-eighth run (2026-12-15): `make check-long` passed with it*
  (`scripts/gate.sh --long` on `401c8d8`, five pieces, 2 h 17 min 49 s,
  nothing beside it). Done.

Owner's ruling on memory latency (2026-12-09): every benchmark figure of
the out-of-order core is reported as a table over the ideal memory and
memories answering after 4, 10 and 30 cycles; the ideal figure is never
quoted alone. With a second-level cache in place, the headline row is main
memory at 30 cycles behind the caches.

### Opus track

Between items, and first of all at the start of each run: upkeep. Run the
full `make mutants` when it is overdue and record the result; keep the
January kit, the docs and the README figures current.

- [x] **S6 - Try it in the browser.** Build the C reference model, with the
  SoC's devices, into a self-contained web page (WebAssembly, or a
  JavaScript port if the toolchain cannot be installed) that boots the OS
  with a working terminal and framebuffer. The page must say plainly that
  it runs the reference model, which the Verilog is checked against, not
  the Verilog itself. Put it in `web/` so it can be opened from a file or
  hosted as a static site; do not publish it anywhere yourself.
  *Done when:* a headless test loads the page, boots to a shell prompt and
  runs a command; and booting the same disk image on the RTL in simulation
  reaches the same prompt.
  If G1 is not finished when this is built, build it without the GPU and
  add the GPU's C model when G1 is done.
  *Done 2026-12-09 (backup run, Opus):* `make web` writes
  `build/web/index.html` (one file, no network: the model compiled by
  Emscripten through `web/ref_web.c`, which includes `ref/rv32_ref.c`
  unchanged; a terminal; the framebuffer on a canvas; the GPU's model
  included). `make web-test`, in `make check`: headless Chromium boots it,
  types `tests/web_session.txt` on its keyboard (a pipe, files, two
  pictures by the processor and one by the GPU), and the console must
  equal, byte for byte, the model's on the command line and the RTL's
  with the same image and disk, and each picture the model's. Five
  injected bugs caught (`web/README.md`). Not compared: the terminal's
  handling of escape sequences (tried by hand with the editor).

- [x] **L1 - Boot Linux.** With S0 in place: OpenSBI and an unmodified
  mainline Linux kernel (rv32, with a device tree for this SoC) booting to
  a shell on the RTL in simulation, with a small userland (BusyBox).
  Sources by `git clone`; if they cannot be obtained, record under Blocked.
  *Done when:* `make linux-boot` boots to a shell prompt and runs commands,
  on the reference model and on the RTL.
  *Done 2026-12-09 (backup run, Opus, second run):* OpenSBI 1.5.1,
  Linux 6.12, musl 1.2.5 and BusyBox 1.36.1, unmodified, from GitHub at
  fixed commits, built with LLVM (`make linux`, `linux/`,
  `docs/LINUX.md`). `make linux-boot`, in `make check`, boots to BusyBox's
  shell and runs a 20-line session on the reference model (78.4 million
  instructions) and on the pipeline's RTL (177.5 million cycles), with
  the same output. Faults injected in the model and in BusyBox's build
  are caught. Not booting: the out-of-order core (`REQUESTS.md`, 1).

- [x] **S7 - Board build (a demo, kept simple).** The owner wants only this
  from the board: a cut-down version of the system that boots on the Tang
  Nano 9K and can be shown to someone. Use the existing board core and SoC
  as they are (machine mode, no paging) and what fits in block RAM: a small
  monitor or shell over the UART with a handful of commands and one or two
  small programs, and the picture demo on HDMI if it fits. A PSRAM
  controller is not required; do not build one for this. The backup
  builder may add a new board configuration and its programs under
  `fpga/`, `sw/` and `january/` for this item, without changing the core
  or the existing designs. Add it to the January kit as a further ladder
  step, with honest notes on what the full OS has that this does not.
  *Done when:* it passes in simulation as RTL and as synthesized netlist,
  fits and meets timing, and its bitstream is in `january/`.
  *Done 2026-12-09 (backup run, Opus, third run):* `sw/monitor`, a
  command line with small programs (mandel, life, primes, hanoi, peek and
  poke with faults survived, LEDs, buttons, cycle counts), started by
  itself from the ROM of `fpga/tangnano9k/tn9k_demo.v`
  (`scripts/build_romload.py`). `make board-demo`, in the gate: the
  monitor on the SoC (both simulators), on the plain board design through
  its bootloader, and on the demo design from power-on with the reset
  button pressed half-way. Its netlist passes the same session in the same
  71,478,913 cycles (`make fallback-gate`). 6,179 LUT sites, 16 of 26 block
  RAMs, 30.53 MHz against 27. `january/bitstreams/step6_demo.fs`, step 6
  of `START_HERE.md`. Not done: the HDMI picture.

- [x] **X3 - Chip layout.** Take the pipeline SoC through an
  open-source ASIC flow (OpenROAD/OpenLane or equivalent) on an open
  process (SkyWater 130 nm, GF180 or IHP 130 nm) to a layout: synthesis,
  floorplan, placement, clock tree, routing, timing and design-rule
  checks, with memories as whatever the flow can provide. Nothing is to be
  submitted or manufactured; the owner decides that later. If the tools
  cannot be installed in the cloud environment, record what was tried
  under Blocked and stop there.
  *Done when:* one make target reproduces the layout and a report of area,
  cell count, achieved clock frequency and remaining violations (stated
  honestly, zero or not), and `docs/CHIP.md` explains what a fabrication
  submission would still need.
  *Begun 2026-12-10 (backup run, Opus, fourth run):* `make chip`
  synthesizes the board's SoC without block RAM (`asic/chip_top.v`) to
  GF180MCU cells (39,644 cells) and tests the netlist.
  *Layout 2026-12-10 (backup run, Opus, sixth run), with OpenROAD as the
  owner approved:* `make chip-layout` reproduces it and writes
  `build/chip_layout/report.txt`: die 3.556 mm² without pads, router's
  violations 0, timing after routing **as corrected on 2026-12-11: 36.7 MHz
  typical, 20.1 MHz at the slow corner, so 25 MHz is not met there** (it
  said "met at 25 MHz at all three corners, 47.4 MHz typical, 25.5 MHz
  slow" until the eleventh backup run found those were the routing
  session's estimates; docs/CHIP.md), design rules 0 violations (without the deck's connectivity rules),
  LVS matching (with the bodies tied to the supplies: the wells' ties are not checked); remaining: 189 antenna nets, 736 fan-out and 1
  capacitance violations, no pads or fill. `make chip-layout-selftest`, in
  the gate, proves the DRC and LVS catch injected faults. `docs/CHIP.md`
  says what a submission would still need.
  *Done 2026-12-10 (backup run, Opus, seventh run):* `make chip-layout`
  run end to end in one piece, from a clean checkout (OpenROAD, PDK and
  synthesis installed and built from nothing), exit 0 in 1 h 38 min on two
  threads beside the gate: every figure above reproduced exactly (the flow
  is deterministic), DRC 0, LVS matching, the routed netlist's two
  bootloader tests passing.

- [x] **X2 - Own C compiler (last, if time remains).** A C compiler written for
  this project targeting the CPU, good enough to build programs for the OS.
  *Done 2026-12-10 (backup run, Opus, fifth run):* `cc/`, rcc
  (`docs/CC.md`): C99 with `long long`, `float` and `double` (soft-float),
  the whole ilp32 calling convention, a preprocessor; a stack-machine code
  generator, no optimisation. `make cc-test` (in the gate): 11 programs
  print what gcc's builds print, two of them linked with gcc-compiled
  halves; all 30 programs of `os/bin` built by rcc pass the OS's shell
  sessions and six of its eight graphics sessions; rcc compiled by itself
  runs inside the OS and reaches the bootstrap's fixed point.
  `make cc-rtl` (in the gate): the seven shell sessions with rcc's
  programs on the RTL too. `make cc-mutants`: 67 of 67 caught. Not done:
  structs passed by value, `long double`, any optimisation.

#### Opus track, second list (owner, 2026-12-10)

The first list is done. The owner chose these next, in this order. The same
rules hold: the backup builder lays out, tests and builds around the design
but does not change `rtl/`, `rtl_ooo/`, `gpu/`, `soc/` or the OS kernel;
what it needs changed there goes in `REQUESTS.md`.

- [x] **N1 - A neural engine.** *(Owner, 2026-12-13: this comes first,
  before what is left of X6 and the items below it.)* An accelerator for
  small neural networks, in a directory of its own, `npu/`: a grid of
  multiply-accumulate units (a systolic array; int8 inputs, 32-bit sums;
  its size a parameter, 8x8 by default) with its own memory for weights
  and activations, a DMA that reads and writes main memory, and
  memory-mapped registers to start it and to say it is done, on the same
  bus as the GPU's. Its own unit testbench with a reference in C or
  Python, random matrices of every shape against it, and injected bugs
  that its tests catch, as for the rest of the repo. A top of its own in
  `npu/` that joins the pipeline core (`rtl/`, read only) and the
  engine, the way X6 joined the CPU and the GPU, with no change to
  `soc/`: a bare-metal demo on it that recognises handwritten digits
  with a small network (for example two layers, int8), timed on the
  CPU alone and on the engine, both answers checked against the
  reference, the speed-up stated. The network is trained on the host
  with the tools already installed, on digits the repo makes itself
  (drawn from a few fonts with noise and shifts; say how accurate it is
  on a held-out set); no dataset is downloaded. Joining it to the
  main SoC, the reference model and the OS (a driver and a program
  that uses it) needs the design changed: put that in `REQUESTS.md`
  for the main builder with the engine's interface written down.
  *Done when:* the engine's tests and injected bugs pass in a make
  target in the gate, the demo runs on the RTL with its speed-up and
  accuracy in the README, and `docs/NPU.md` says what it is, with a
  diagram. Its region on a chip is for later (not planned now).
  *Done 2026-12-14 (backup run, Opus, twelfth; on `claude/wip-opus`,
  reaching `claude/dev` with its merge):* `npu/npu.v` (8 x 8, int8,
  A/W/O memories of 8, 16 and 2 KiB, DMA, registers at `0x2005_0000`),
  `make npu-test` in `make check` (41 cases on both simulators against a
  Python reference and numpy; 34 of 34 injected bugs caught), the demo on
  `npu/npu_soc.v`: 64 digits, outputs equal, **46.5 times** the
  processor's speed; the int8 network 94.95% right on held-out drawings,
  91.10% in unseen fonts; `docs/NPU.md`. The SoC, model and OS: request 4
  in `REQUESTS.md` (X14).

- [x] **X6 - A chip with the CPU and the GPU.** Lay out a larger SoC on
  GF180 with the pipeline core and the GPU side by side (the GPU as the
  simulation SoC connects it), each placed in a region of its own so that
  the die shot can be labelled honestly. Same standard as X3: the netlist
  and the routed netlist run a test that uses both (a program that has the
  GPU draw and checks the picture against the reference model), timing after
  routing at every corner, DRC, LVS. A labelled picture of the die
  (`docs/chip2-layout.png`: CPU, GPU, RAM, bus, power ring, each region
  named, the labels drawn from the placement's own region boundaries, not
  by hand). If the whole does not fit the cloud machine's time or memory,
  say so with figures and lay out the largest honest part. The out-of-order
  core may be added later, once the main builder calls it stable.
  *Begun 2026-12-10 (backup run, Opus, ninth run):* `make chip2`
  (`asic/chip2_top.v`: the pipeline core, the GPU, 1 KiB of RAM, a 32 x 16
  framebuffer and depth buffer, all in flip-flops) synthesizes it to
  97,639 GF180 cells (3.197 mm² of cells) with the core, GPU, RAM and
  video device kept as blocks; `sw/chip2gpu` has the GPU draw and prints
  the picture, equal to the reference model's on the RTL and on the
  netlist. The first netlist drew wrong textured pixels (a synthesis
  fault in mapping from memory, cause not found; a round trip through a
  generic netlist avoids it, `docs/CHIP.md`). Laid out with each block
  in its own region (`asic/regions2.tcl`): 10.814 mm², router clean,
  timing after routing met at 25 MHz typical and fast but **not at the
  slow corner (21.6 MHz)**; the routed netlist passes `sw/chip2gpu`;
  `docs/chip2-layout.png` names the regions. **Not yet: DRC and LVS**, a
  run of `make chip2-layout` in one piece, the slow corner.
  *Tenth backup run (2026-12-11):* built for 20 MHz and laid out again
  (router clean; typical and fast met, slow corner −1.61 ns as the flow
  reports it, and a fresh timing session disagrees with the flow, so the
  slow corner is not established: docs/CHIP.md, "The second chip's
  timing"); `sw/chip2gpu` now also catches a texture's height taken from
  its width and equal depths passing, and the RTL, the synthesized and the
  routed netlist all draw the model's picture. Design rules: 0 violations (the deck
  without its connectivity rules). LVS: the comparison had not finished
  after 2 h 20 min on one core when the run ended; not established.
  *Eleventh backup run (2026-12-11):* the timing settled: the flow's own
  figures were mostly the router's estimates (docs/CHIP.md); timed in a
  fresh session with every wire annotated, **14.5 MHz at the slow corner**
  (26.0 typical), so 20 MHz is not met; `chip_layout.py` now takes its
  figures from that session. Transistors: 2,957,709 MOS and 2,338 diodes
  as drawn (`make chip-transistors`). LVS: still not established (the comparison stopped after 48 minutes to
  end the run; it needs a run of its own).
  *Thirteenth backup run (2026-12-14):* laid out again on a new machine
  (router clean); **every corner met at 13.89 MHz** (72 ns: slow +1.17 ns);
  the routed netlist draws the model's picture. Netgen added as a second
  LVS comparer, tested in `make chip-layout-selftest`. LVS still not
  established: the slow step is KLayout's `purge_nets()` in the netlists'
  preparation, not the comparison (docs/CHIP.md).
  *Fourteenth backup run (2026-12-14):* the preparation moved into Python
  (`scripts/lvs_prepare.py`, with tests of its own); laid out again,
  **LVS matches** (Netgen, 1,056 s). Left: DRC on this layout, then the
  gate and the merge.
  *Fifteenth backup run (2026-12-15):* laid out again (the same timing to
  the picosecond); **DRC: 0 violations** (53 rule tables, without the
  connectivity rules, as X3). The routed netlist on this build passes `sw/tiny` (327,270 cycles) and `sw/chip2gpu` (the model's picture, 3,611,652 cycles). LVS matched on the fourteenth run's build, whose timing was identical to the picosecond. **Done** on `claude/wip-opus`; not yet merged (the gate on the branch is next).
- [x] **X7a - The pad ring, signed off on a block.** *(Split from X7
  by the backup builder on 2026-12-15 under the owner's rule 4: X7 as
  written, under "Set aside" above as X7b, could not be finished.)* The
  layout flow with a ring of the PDK's own pad cells (`gf180mcu_fd_io`),
  shown on the self-test block (`asic/selftest.v`, 27 signal pads, a die
  of 1.8 mm): router 0 violations; antenna 0 after the diode rounds
  (OpenROAD's check and the PDK's antenna deck); no net over 10 logic
  loads (one pin, `padbuf_rst`, has 11 loads: 9 cells and 2 antenna
  diodes, which OpenSTA counts as loads); metal fill;
  the PDK's density deck 0; the PDK's full DRC deck with its connectivity
  rules 0 on the filled layout; LVS with the pads matching, with the well
  ties and the substrate's tie to VSS checked; each LVS check shown to fail
  on a fault (supply straps cut, well taps removed, substrate taps'
  contacts cut). `docs/CHIP.md` says which shuttle's rules it was checked
  against (the PDK's decks; not wafer.space's precheck) and what stands
  between it and a submission. Nothing submitted anywhere.
  *Done 2026-12-15 (eighteenth backup run):* `make chip-padring-check`,
  in check-long (gate piece 5), about 25 minutes on two threads.
  Known limits, stated in `docs/CHIP.md`: the 17 output pads' edges into
  an assumed 5 pF are 1.13 ns at the worst corner at the pads' strongest
  drive, over the pad library's 1 ns (which no drive meets with a board
  load); the pads' n+ ESD diodes are not compared (the deck has no device
  for an n+ to bare-substrate diode).
- [x] **X2b - rcc optimises.** Register allocation, constant folding,
  better branches and whatever the measurements point to; the aim is about
  twice gcc -O2's cycles on `make cc-bench` (now about 6.5 times). Every
  step keeps `make cc-test`, `cc-rtl`, the self-compile fixed point and the
  compiler mutants green, with new mutants for each new pass.
  *Done 2026-12-11 (backup run, Opus, tenth):* `cc/opt.c` (docs/CC.md,
  "Optimisation"): a peephole pass over each function with a liveness
  analysis (pushes and pops to moves, copies, constants to immediates and
  folds, addresses into offsets, comparisons into branches, dead code),
  then locals of 1, 2 and 4 bytes in registers (free temporaries in
  functions that call nothing, which also lose their frame; s1..s11
  otherwise). **`make cc-bench`: 1.85 times gcc -O2's cycles** (geometric
  mean over nine benchmarks; 7.23 before; CoreMark 2.76, from 9.67).
  `cc-test`, `cc-rtl` (249.2 million cycles, from 321.7), the fixed point
  and 103 of 103 compiler mutants (34 new) pass. Not done: inlining
  (towers stays at 4.06 times), 64-bit locals in registers; the
  self-compile test inside the OS now takes 3.42 of its 4 billion
  instructions (1.22 before).
- [x] **L2 - More Linux.** Networking through a simulated device the
  reference model and the testbench both provide (only if it needs no
  change to `soc/` or the reference model's behaviour, otherwise a request),
  or else over the UART (SLIP); more programs under Linux (for example Lua,
  a small web server answering a request from the host); boot time measured
  and the biggest costs named.
  *Done 2026-12-15 (backup run, Opus, nineteenth):* networking over the
  UART as six-bit SLIP on the console's line (the SoC has one UART and
  Linux reaches it only through SBI; IPv4 and SLIP in the one-hart
  kernel, `slattach`, `ifconfig`, `nc` in BusyBox): the host's UDP
  datagram, typed as a frame by `scripts/linux_slip.py`, is answered by a
  Lua program under `nc`, and the reply's frame is decoded and its IPv4
  and UDP checksums checked; Lua 5.4.7 under Linux (tables, coroutines,
  a script reading a file); both in `make linux-boot`'s session on the
  model (101,230,131 instructions) and the RTL (267,094,191 cycles), in
  check-long. Boot time measured and its biggest costs named
  (`make linux-boottime`, docs/LINUX.md "Boot time": 62.8 million
  instructions to the first prompt, 54% in `pty_init`'s 512 legacy ptys,
  24% BLAKE2s, 14% of the kernel's phase in OpenSBI emulating `rdtime`).
  Not done: a web server or any TCP (a TCP handshake needs a live host
  beside the simulation; fixed input can carry a datagram and its answer,
  docs/LINUX.md "Networking"); the pipeline's RTL now types at the
  board's rate (`+uart_pause=2300`; at the testbench's faster rate a
  byte was lost once Lua was in the image).
- [x] **W2 - Linux in the browser.** Add to the browser demo (S6) a second
  page, or a switch on the first, that boots the L1 Linux image (OpenSBI,
  Linux, BusyBox) on the reference model compiled to WebAssembly, with a
  terminal to type into. The model unchanged; a headless browser test in
  the gate types a short session and compares it with the command line's.
  State the boot time in a common browser. Nothing is published anywhere:
  the page is built by `make web`, as now.
  *Begun 2026-12-15 (backup run, Opus, nineteenth), finished by the main builder:*
  `scripts/web_build.py --linux` writes `build/web/linux.html`, the same
  page and model (`web/index.html` now has its title, heading and hints as
  parts) with the L1 image (with Lua and SLIP, 3.7 MB) and 32 MiB of RAM.
  Tried by hand in headless Chromium (Playwright): Linux reached its
  prompt after 26 to 32 s of wall-clock time (beside the quick gate, at
  the lowest priority: not a measurement), and `uname -a` typed into the
  page answered `Linux rv32 6.12.0 #1 2026-12-09 riscv32`. Then
  `make web-linux-test` (`scripts/web_linux_test.py`, through
  `scripts/web_test.js`): the page in headless Chromium, the four lines of
  `linux/tests/web.txt` typed, powered off, its console from /init equal
  to the model's on the command line; passed by hand (first prompt 37.9 s
  after loading, beside the quick gate). Left: the test in the gate and
  shown to fail on an injected fault, `make web` building the page, the
  boot time measured on an idle machine, docs (web/README.md).
  *Done 2026-12-16 (main builder, fifty-seventh run; merged as `dbc12bc`,
  quick gate passed on it):* `make web` writes `build/web/linux.html`
  beside the first page; `make web-linux-test` is in `make check-long`
  (piece 5, after `linux-boot`); shown to fail on a key lost after every
  space and on a page built with 16 MiB of RAM. **Boot time in headless
  Chromium 158 on the idle cloud machine: 7.6 and 8.1 s** from loading
  the page to the first prompt. **The owner's quick win is in:**
  `CONFIG_LEGACY_PTYS=n`, to the first prompt 62,774,667 -> 32,753,109
  instructions (15.3 and 16.5 s -> 7.6 and 8.1 s in the browser); with it
  `make linux-boot` (71,261,567 instructions, 227,496,555 cycles), `make
  linux-smp` (580,151,929 instructions; four pipelines 206,064,600
  cycles, speed-up 3.48) and the browser's test pass, no expected output
  changed. Not run again: Linux on out-of-order cores (their figures are
  the earlier image's and say so). The long gate has not run with
  `web-linux-test` in it; the target passed by hand. docs/LINUX.md, "In
  the browser" and "Boot time".
