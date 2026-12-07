# rv32-cpu

A RISC-V CPU built from scratch in Verilog, verified against the official
RISC-V test suite, with a small operating system as the stretch goal. The work
is done by an unattended AI agent (Claude) on a schedule; see `CLAUDE.md` for
the rules it follows and `ROADMAP.md` for the plan.

## Status

<!-- STATUS:BEGIN (the agent rewrites this block at the end of every run) -->
| | |
|---|---|
| Last run | 2026-12-07 (sixth scheduled run) |
| Current milestone | K1 - the January kit (`january/`), in progress: see the row below. M10 (framebuffer, demo, HDMI build) was finished in this run. **Nothing has been on a board; the board arrives in January 2027** |
| Milestones done | 11 of 11 CPU (M0 to M10); January kit 0 of 1; operating system 0 of 8 (S0 to S7); beyond 0 of 3 (L1, X1, X2) |
| SoC | RAM, UART, CLINT-style timer, GPIO around the core, optionally a boot ROM with a UART bootloader, and optionally video: a framebuffer of 160 x 120 pixels in sixteen colours from a palette, shown in 720x480p (`docs/SOC.md`); C runtime and small libc in `sw/` |
| Core | five-stage pipeline, RV32IMAC + Zicsr + Zifencei, machine mode: exceptions, software/timer/external interrupts, vectored `mtvec`, PMP (4 entries), misaligned loads/stores, LR/SC and AMOs, compressed instructions (parameter `RVC`), static branch prediction (parameter `BPRED`); divider with short cuts for small dividends; multiplier single-cycle, or iterative at four bits or one bit per cycle, by parameter |
| Official ISA tests | 78 passed, 0 failed, 0 skipped: rv32ui (43), rv32mi (16), rv32um (8), rv32ua (10), rv32uc (1) in the official `p` environment (`make isa`) |
| Formal verification | YosysHQ riscv-formal, bounded to 20 clock cycles from reset, with buses and interrupts left to the solver: 62 of 62 instruction checks (all of RV32I and RV32C) and the 5 consistency checks (`reg`, `pc_fwd`, `pc_bwd`, `unique`, `causal`) pass, and every one of the 62 instructions is shown to be retirable in the cycle checked (`make formal`, in `make check`). Not covered by it: M, A, CSRs, traps, bus errors, PMP, the path from the data bus to the retire port, anything that needs more than 20 cycles. Run through yosys and ABC, not SymbiYosys. All of this is explained in `docs/FORMAL.md` |
| Other checks in `make check` | 71 directed tests (66 on the default core, 5 that only apply without C); 200 random programs with randomly timed interrupts, PMP regions, M, A and C instructions (588,334 instructions, 15,776 interrupts with binutils 2.42; the programs contain code addresses as data, so the count depends on how the assembler lays the code out) compared with the C reference model; a coverage check on their traces: all 94 instructions and encodings, 645 forwarding situations (which kind of instruction wrote a register, how the next, second or third instruction reads it; 3 more are impossible) and 288 pairs of instruction classes must occur (`make coverage`); everything repeated with random bus wait states; all on both simulators; ISA, directed and random again on a build with the four-bit iterative multiplier and no branch prediction, and on a build without C and with the one-bit multiplier; three C programs on the whole SoC (output, input, GPIO, interrupts, faults, the library's string functions), compiled with and without compressed instructions, whose UART output is compared with the expected text; the video device, by recording what a monitor would see: two frames of a test picture with every sync edge and all 345,600 pixels checked, on both simulators (`make video-test`); four pictures of the demo against the same C source run on the host (`make demo-quick`); Dhrystone, CoreMark and eight smaller benchmarks with their results verified and their cycle counts held to budgets; the two board designs loading programs over their UART, as RTL and as synthesized netlists, the one with HDMI watched by a DVI receiver that decodes its output pins back into frames; synthesis, place and route of both with their limits on size, timing and block RAM configuration |
| Longer runs | `make random-long` (not in the gate): 5,000 more random programs, 14,890,591 instructions without and 18,787,996 with bus wait states, all matching the reference model. Before a fix made in the last run, 6 of the 5,000 failed with wait states: the core changed the unused write data of a refused read request, against its own bus rules (PROGRESS.md) |
| Do the checks catch bugs? | 301 injected bugs in `tests/mutants.txt` (254 in the core, 47 in the SoC). The 19 added in this run (video) and one older SoC one that had to be ported were run: see PROGRESS.md for the count caught. Ten more bugs were injected by hand into the DVI encoder and the HDMI top level: nine were caught at once, one survived until the testbench's receiver learnt to reject illegal codes. The other 281 were each caught in their latest runs, which were on earlier versions of the RTL, and have not been rerun since: a full `make mutants` is due. Separately, 12 injected bugs are each caught by the formal checks, and 3 chosen to lie outside them are not (`scripts/formal_mutants.py`) |
| Cycles per instruction | 1.12 on Dhrystone (1.11 with the single-cycle multiplier), from `make bench` |
| Simulators | Verilator, Icarus Verilog |
| Benchmarks | Dhrystone 2.2, simulation, gcc 13.2 `-O2`, no inlining, this repo's own small libc (whose string functions work a word at a time): **1.176 DMIPS/MHz** with the iterative multiplier (484.1 cycles per run), **1.188 DMIPS/MHz** with the single-cycle multiplier (479.1 cycles per run). CoreMark 1.0 source, 40 iterations in simulation, same compiler: **2.541 iterations/s per MHz** with the iterative multiplier, **2.885** with the single-cycle one; this is the quantity usually called CoreMark/MHz but it is not a reportable CoreMark score (EEMBC requires a run of at least ten seconds on the real system). Compiled to compressed code (rv32imac, with functions, loops and jump targets aligned to words, which this core needs to run compressed code well) the programs are 17 and 24% smaller and 1 to 2% slower: 1.161 and 1.173 DMIPS/MHz, 2.503 and 2.836. All from `make bench`, which also runs median, multiply, qsort, rsort, towers, vvadd, memcpy and spmv from riscv-tests (results verified; cycle counts in `tests/perf_budget.txt`) |
| FPGA target | Sipeed Tang Nano 9K (GW1NR-LV9QN88PC6/I5), open-source flow (yosys 0.71, nextpnr-himbaechel 0.11.1, Apicula 0.32), `make synth`, two designs. **Plain** (RV32IMAC core without PMP, iterative multiplier, 32 KiB RAM, boot ROM, UART, LEDs, buttons, 27 MHz): **6,143 of 8,640 LUT sites (71.1%)**, **1,487 of 6,480 flip-flops**, **18 of 26 block RAMs**, **fmax 40.47 MHz** against the 27 MHz needed (the figure moves by several MHz with the placement: 34 to 40 MHz across this run's builds of what is logically the same design). **With HDMI** (the same plus the framebuffer, a PLL and DVI output, `build/fpga-video/`): **6,781 LUT sites (78.5%)**, **1,670 flip-flops**, **23 block RAMs**, **fmax 36.68 MHz**. Bitstreams are produced for both. In simulation both load programs through the bootloader at the real UART rate, as RTL (`make board-test`) and as the netlists after synthesis (`make board-gate`, with this project's own models of the block RAM, PLL and serialiser cells). Not simulated: place and route, the bitstreams, the FPGA. Not on the board: PMP (four entries take 1,043 more LUT sites and miss timing). `docs/FPGA.md` has the steps for the board and what could go wrong |
| Demo | `sw/demo`: a zoom into the Mandelbrot set and a spinning shaded cube, 48 pictures, integer arithmetic only. `make demo` runs it on the simulated SoC (1,322,033,182 clock cycles), records every picture from the video output and requires each to equal the host build's picture exactly; it writes the animation below. Runs in simulation only so far |
| January kit | `january/`: the bring-up ladder for the board. In this run: `january/START_HERE.md` (first version, with the handoff section), designs and testbenches for steps 1 to 3 (blink, UART echo, block RAM test without a processor) passing as RTL, and the step 3 test shown to report 7 of 7 injected memory faults. Not yet: committed bitstreams with manifests, the netlist simulations of steps 1 to 3 in the gate, the three fallback designs |

**Needs owner:**

Nothing that blocks the work. To know, not to do:

1. The standard SymbiYosys flow for the formal checks could not be installed on the cloud machines (see Blocked in PROGRESS.md); `make formal` does not need it.
2. `make check` was red when this run started: the fix for Icarus Verilog 13 had moved two lines that two entries of `tests/mutants.txt` match by their text. It is the kind of thing `make mutants-apply` exists to catch; running `make check` (or at least `make lint mutants-apply`) before pushing a change to `rtl/` avoids it.
<!-- STATUS:END -->

Details of every run are in [PROGRESS.md](PROGRESS.md).

![The demo: a zoom into the Mandelbrot set, then a spinning cube](docs/demo.gif)

The demo (`sw/demo`) as recorded from the simulated video output by
`make demo`: 160 x 120 pixels, sixteen colours, shown here twice enlarged.
Each frame is what a monitor on the SoC's video signals would show, reduced
to the framebuffer's pixels. It has not run on hardware.

## Try it

```
scripts/setup.sh   # installs verilator, iverilog, yosys and a RISC-V gcc; fetches riscv-formal and the Gowin FPGA tools
make check         # the gate: everything below except `make mutants`
make synth         # the Tang Nano 9K bitstream and its size and timing report (docs/FPGA.md)
```

| Command | What it checks |
|---|---|
| `make lint` | Verilator `-Wall` on the RTL, no warnings allowed |
| `make isa-ref` | official riscv-tests on the C reference model |
| `make isa`, `make isa-iverilog` | official riscv-tests on the RTL; every retired instruction compared with the reference model |
| `make directed` | hand-written tests of traps, interrupts, PMP, bus errors, pipeline hazards, atomics and compressed code |
| `make random` | 200 random programs (RV32IMAC, random interrupts), RTL against reference model |
| `make coverage` | the traces of those programs must contain every instruction, every forwarding situation and every pair of instruction classes (`scripts/coverage.py`; exceptions with reasons in `tests/coverage_waive.txt`) |
| `make stall` | all of the above again with random wait states on both buses |
| `make soc-test` | C programs (`sw/hello`, `sw/echo`, `sw/strtest`) on the whole SoC, compiled as rv32im and as rv32imac; their UART output must match `expected.txt` |
| `make video-test` | the framebuffer and video timing: `sw/fbtest` on the SoC with the video signals recorded as a monitor would see them; sync timing and every pixel of two frames checked, on both simulators |
| `make demo-quick` | four pictures of the demo (`sw/demo`), recorded from the simulated video output, must equal the same C source compiled and run on this computer. `make demo` (not in the gate, several minutes) does all 48 and rewrites `docs/demo.gif` |
| `make bench` | Dhrystone, CoreMark and eight smaller riscv-tests benchmarks on the simulated SoC, two multipliers, with and without compressed code: checks their results, prints cycle counts, DMIPS/MHz and CoreMark iterations/s per MHz, and fails if a cycle count exceeds its budget in `tests/perf_budget.txt` |
| `make mulslow` | ISA, directed and random checks on the core built with the four-bit iterative multiplier and without branch prediction (`MUL_FAST=0 BPRED=0`) |
| `make norvc` | the same on the core built without the C extension and with the one-bit multiplier (`RVC=0 MUL_FAST=0 MUL_BITS=1`), including the tests that only apply without C |
| `make formal` | riscv-formal: 62 instruction checks and 5 consistency checks by bounded model checking, and that each instruction check is not empty ([docs/FORMAL.md](docs/FORMAL.md)); about eight minutes, skipped if nothing it depends on changed since it last passed |
| `make board-test` | the Tang Nano 9K design as RTL: programs loaded through its UART bootloader at the real bit rate, after every kind of bad frame; the design with HDMI showing `sw/fbtest`'s pictures, decoded from its HDMI pins by a DVI receiver in the testbench; the upload tool against a stand-in board; the diagnostic design |
| `make synth` | yosys, nextpnr and gowin_pack for the board, for the plain design and for the one with HDMI: bitstream, LUTs, flip-flops, block RAMs, fmax; fails without 15% spare LUTs, timing at 27 MHz and the expected block RAM configuration; about nine minutes, each design skipped if nothing it depends on changed since it last passed |
| `make board-gate` | the board tests again on the netlists that synthesis wrote |
| `make blinky` | not a check: a diagnostic bitstream without a processor, for a board that shows nothing |
| `make mutants-apply` | every mutant in `tests/mutants.txt` still matches the RTL (quick) |
| `make profile PROG=dhrystone` | not a check: where a program's cycles go, by function and by cause |
| `make synth-stat` | not a check: yosys `synth_gowin` cell counts for the core alone, without place and route (`make synth` has the real figures) |
| `make random-long` | not a check in the gate: 5,000 more random programs, with and without wait states (about four minutes, 7 GB of traces) |
| `scripts/formal_mutants.py` | not in the gate: injects 15 bugs and requires the formal checks to catch the 12 they should |
| `make mutants` | injects each bug in `tests/mutants.txt` into a copy of the RTL and requires the checks to catch it (slow, not part of `make check`) |

To look at one failure: `scripts/run_random.py --seeds 17:18 -v` leaves the
program, both traces and the ELF in `build/random/`, and prints the first
instruction where the RTL and the reference model disagree.

On macOS, clone into a path without spaces; Verilator's build cannot handle
them.

## Layout

| Path | What |
|---|---|
| `rtl/` | the CPU ([docs/ARCHITECTURE.md](docs/ARCHITECTURE.md)) |
| `soc/` | system on chip around it: RAM, boot ROM, UART, timer, GPIO, video ([docs/SOC.md](docs/SOC.md)) |
| `fpga/tangnano9k/` | top levels and pin constraints for the Sipeed Tang Nano 9K, plain and with HDMI output, and a diagnostic design ([docs/FPGA.md](docs/FPGA.md)) |
| `january/` | the kit for the day the board arrives: [START_HERE.md](january/START_HERE.md), the bring-up ladder's designs and tests |
| `sw/` | C runtime (crt0, linker script, small libc), programs for the SoC, and the bootloader (`sw/boot`) |
| `ref/` | reference model in C: the golden model the RTL is compared with |
| `tb/` | simulation testbenches (Verilator and Icarus) for the core, the SoC and the board designs; a frame recorder and a DVI receiver for the video output; simulation models of the Gowin block RAM, PLL, clock divider and serialiser cells |
| `tests/` | ISA suite list, skip list (empty), directed tests, mutant list, cycle budgets, coverage waivers |
| `formal/` | riscv-formal wrapper and configuration for the core |
| `scripts/` | setup, test runners, random program generator, trace comparison, coverage and statistics, formal runs, profiler, synthesis, video and demo checks, the January kit, `upload.py` for the board |
| `docs/` | architecture of the core, memory map of the SoC, what the formal checks prove, the FPGA builds, the demo's animation |
| `third_party/riscv-tests/` | official test sources, unmodified |
| `third_party/coremark/` | CoreMark benchmark sources, unmodified |

## Licence of third-party code

`third_party/riscv-tests` is copyright the Regents of the University of
California, BSD 3-clause; see the LICENSE files there.

`third_party/coremark` is copyright EEMBC, under the Apache License 2.0
together with EEMBC's CoreMark Acceptable Use Agreement; both are in
`third_party/coremark/LICENSE.md`. The files there are unmodified. CoreMark
is a registered trademark of EEMBC; the figures in this README are not
certified or reportable CoreMark scores (see the Benchmarks row above).

YosysHQ riscv-formal (ISC licence) is not in this repository:
`scripts/setup.sh` fetches it into `build/` at a fixed commit, and
`make formal` uses it unmodified.
