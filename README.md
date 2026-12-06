# rv32-cpu

A RISC-V CPU built from scratch in Verilog, verified against the official
RISC-V test suite, with a small operating system as the stretch goal. The work
is done by an unattended AI agent (Claude) on a schedule; see `CLAUDE.md` for
the rules it follows and `ROADMAP.md` for the plan.

## Status

<!-- STATUS:BEGIN (the agent rewrites this block at the end of every run) -->
| | |
|---|---|
| Last run | 2026-12-06 (third scheduled run) |
| Current milestone | M7 - Performance: profile, library and static branch prediction done; next the iterative multiplier (steps in `ROADMAP.md`) |
| Milestones done | 7 of 11 CPU (M0 to M6), 0 of 5 OS |
| SoC | RAM, UART, CLINT-style timer, GPIO around the core (`docs/SOC.md`); C runtime and small libc in `sw/`; runs in simulation only so far |
| Core | five-stage pipeline, RV32IMAC + Zicsr + Zifencei, machine mode: exceptions, software/timer/external interrupts, vectored `mtvec`, PMP (4 entries), misaligned loads/stores, LR/SC and AMOs, compressed instructions (parameter `RVC`), static branch prediction (parameter `BPRED`); iterative divider, multiplier single-cycle or iterative by parameter |
| Official ISA tests | 78 passed, 0 failed, 0 skipped: rv32ui (43), rv32mi (16), rv32um (8), rv32ua (10), rv32uc (1) in the official `p` environment (`make isa`) |
| Other checks in `make check` | 69 directed tests (64 on the default core, 5 that only apply without C); 200 random programs with randomly timed interrupts, PMP regions, M, A and C instructions (447,917 trace lines, 12,429 interrupts) compared with the C reference model; everything repeated with random bus wait states; all on both simulators; ISA, directed and random again on a build with the iterative multiplier and no branch prediction, and on a build without C; three C programs on the whole SoC (output, input, GPIO, interrupts, faults, the library's string functions), compiled with and without compressed instructions, whose UART output is compared with the expected text; Dhrystone, CoreMark and eight smaller benchmarks with their results verified and their cycle counts held to budgets |
| Do the checks catch bugs? | 258 injected bugs in `tests/mutants.txt` (235 in the core, 23 in the SoC). The 82 written for the A and C extensions were all caught (`make mutants`, run on the RTL as it was before branch prediction was added); the run of all 258 on the present RTL had not finished when this line was written, see the top entry of PROGRESS.md for its result |
| Cycles per instruction | 1.24 on Dhrystone (1.16 with the single-cycle multiplier), from `make bench` |
| Simulators | Verilator, Icarus Verilog |
| Benchmarks | Dhrystone 2.2, simulation, gcc 13.2 `-O2`, no inlining, this repo's own small libc (whose string functions work a word at a time): **1.062 DMIPS/MHz** with the iterative multiplier (536.1 cycles per run), **1.131 DMIPS/MHz** with the single-cycle multiplier (503.1 cycles per run). CoreMark 1.0 source, 40 iterations in simulation, same compiler: **1.523 iterations/s per MHz** with the iterative multiplier, **2.885** with the single-cycle one; this is the quantity usually called CoreMark/MHz but it is not a reportable CoreMark score (EEMBC requires a run of at least ten seconds on the real system). Compiled to compressed code (rv32imac) the programs are 18 to 26% smaller and slightly slower: 1.020 and 1.084 DMIPS/MHz, 1.496 and 2.790. All from `make bench`, which also runs median, multiply, qsort, rsort, towers, vvadd, memcpy and spmv from riscv-tests (results verified; cycle counts in PROGRESS.md) |
| FPGA target | Sipeed Tang Nano 9K. No place and route yet (M9). Early warning from `make synth-stat` (yosys 0.33 cell counts, core alone): 6,760 LUT cells for the configuration the SoC builds (`make synth-stat SYNTH_PMP=0 SYNTH_MUL_FAST=0`) and 15,664 for the core's defaults (`make synth-stat`); the device has about 8,640. These counts swing by more than a thousand on small changes, and a different yosys option gives about 4,200 for the SoC's configuration; PROGRESS.md explains why neither is trusted yet |

**Needs owner:** nothing yet.
<!-- STATUS:END -->

Details of every run are in [PROGRESS.md](PROGRESS.md).

## Try it

```
scripts/setup.sh   # installs verilator, iverilog and a RISC-V gcc
make check         # the gate: everything below except `make mutants`
```

| Command | What it checks |
|---|---|
| `make lint` | Verilator `-Wall` on the RTL, no warnings allowed |
| `make isa-ref` | official riscv-tests on the C reference model |
| `make isa`, `make isa-iverilog` | official riscv-tests on the RTL; every retired instruction compared with the reference model |
| `make directed` | hand-written tests of traps, interrupts, PMP, bus errors, pipeline hazards, atomics and compressed code |
| `make random` | 200 random programs (RV32IMAC, random interrupts), RTL against reference model |
| `make stall` | all of the above again with random wait states on both buses |
| `make soc-test` | C programs (`sw/hello`, `sw/echo`, `sw/strtest`) on the whole SoC, compiled as rv32im and as rv32imac; their UART output must match `expected.txt` |
| `make bench` | Dhrystone, CoreMark and eight smaller riscv-tests benchmarks on the simulated SoC, two multipliers, with and without compressed code: checks their results, prints cycle counts, DMIPS/MHz and CoreMark iterations/s per MHz, and fails if a cycle count exceeds its budget in `tests/perf_budget.txt` |
| `make mulslow` | ISA, directed and random checks on the core built with the iterative multiplier and without branch prediction (`MUL_FAST=0 BPRED=0`) |
| `make norvc` | the same on the core built without the C extension (`RVC=0`), including the tests that only apply there |
| `make mutants-apply` | every mutant in `tests/mutants.txt` still matches the RTL (quick) |
| `make profile PROG=dhrystone` | not a check: where a program's cycles go, by function and by cause |
| `make synth-stat` | not a check: yosys `synth_gowin` cell counts for the core, to watch its size (needs yosys) |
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
| `soc/` | system on chip around it: RAM, UART, timer, GPIO ([docs/SOC.md](docs/SOC.md)) |
| `sw/` | C runtime (crt0, linker script, small libc) and programs for the SoC |
| `ref/` | reference model in C: the golden model the RTL is compared with |
| `tb/` | simulation testbench (Verilator and Icarus) |
| `tests/` | ISA suite list, skip list (empty), directed tests, mutant list, cycle budgets |
| `scripts/` | setup, test runners, random program generator, trace comparison and statistics, profiler |
| `docs/` | architecture of the core, memory map of the SoC |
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
