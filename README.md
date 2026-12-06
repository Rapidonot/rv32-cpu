# rv32-cpu

A RISC-V CPU built from scratch in Verilog, verified against the official
RISC-V test suite, with a small operating system as the stretch goal. The work
is done by an unattended AI agent (Claude) on a schedule; see `CLAUDE.md` for
the rules it follows and `ROADMAP.md` for the plan.

## Status

<!-- STATUS:BEGIN (the agent rewrites this block at the end of every run) -->
| | |
|---|---|
| Last run | 2026-12-06 (fourth scheduled run) |
| Current milestone | M9 - Tang Nano 9K (not started). M7 (performance) and M8 (formal verification) were finished in the last run |
| Milestones done | 9 of 11 CPU (M0 to M8), 0 of 5 OS |
| SoC | RAM, UART, CLINT-style timer, GPIO around the core (`docs/SOC.md`); C runtime and small libc in `sw/`; runs in simulation only so far |
| Core | five-stage pipeline, RV32IMAC + Zicsr + Zifencei, machine mode: exceptions, software/timer/external interrupts, vectored `mtvec`, PMP (4 entries), misaligned loads/stores, LR/SC and AMOs, compressed instructions (parameter `RVC`), static branch prediction (parameter `BPRED`); divider with short cuts for small dividends; multiplier single-cycle, or iterative at four bits or one bit per cycle, by parameter |
| Official ISA tests | 78 passed, 0 failed, 0 skipped: rv32ui (43), rv32mi (16), rv32um (8), rv32ua (10), rv32uc (1) in the official `p` environment (`make isa`) |
| Formal verification | YosysHQ riscv-formal, bounded to 20 clock cycles from reset, with buses and interrupts left to the solver: 62 of 62 instruction checks (all of RV32I and RV32C) and the 5 consistency checks (`reg`, `pc_fwd`, `pc_bwd`, `unique`, `causal`) pass, and every one of the 62 instructions is shown to be retirable in the cycle checked (`make formal`, in `make check`). Not covered by it: M, A, CSRs, traps, bus errors, PMP, the path from the data bus to the retire port, anything that needs more than 20 cycles. Run through yosys and ABC, not SymbiYosys. All of this is explained in `docs/FORMAL.md` |
| Other checks in `make check` | 71 directed tests (66 on the default core, 5 that only apply without C); 200 random programs with randomly timed interrupts, PMP regions, M, A and C instructions (588,334 instructions, 15,776 interrupts) compared with the C reference model; a coverage check on their traces: all 94 instructions and encodings, 645 forwarding situations (which kind of instruction wrote a register, how the next, second or third instruction reads it; 3 more are impossible) and 288 pairs of instruction classes must occur (`make coverage`); everything repeated with random bus wait states; all on both simulators; ISA, directed and random again on a build with the four-bit iterative multiplier and no branch prediction, and on a build without C and with the one-bit multiplier; three C programs on the whole SoC (output, input, GPIO, interrupts, faults, the library's string functions), compiled with and without compressed instructions, whose UART output is compared with the expected text; Dhrystone, CoreMark and eight smaller benchmarks with their results verified and their cycle counts held to budgets |
| Longer runs | `make random-long` (not in the gate): 5,000 more random programs, 14,890,591 instructions without and 18,787,996 with bus wait states, all matching the reference model. Before a fix made in the last run, 6 of the 5,000 failed with wait states: the core changed the unused write data of a refused read request, against its own bus rules (PROGRESS.md) |
| Do the checks catch bugs? | 277 injected bugs in `tests/mutants.txt` (254 in the core, 23 in the SoC). The 4 added in the last run are each caught on the RTL as it is; the other 273 were each caught in their latest runs, which were on earlier versions of the RTL (258 before the multiplier change of the third run, the 33 multiply and divide ones after it), and have not been rerun since: a full `make mutants` is due. Separately, 12 injected bugs are each caught by the formal checks, and 3 chosen to lie outside them are not (`scripts/formal_mutants.py`) |
| Cycles per instruction | 1.12 on Dhrystone (1.11 with the single-cycle multiplier), from `make bench` |
| Simulators | Verilator, Icarus Verilog |
| Benchmarks | Dhrystone 2.2, simulation, gcc 13.2 `-O2`, no inlining, this repo's own small libc (whose string functions work a word at a time): **1.176 DMIPS/MHz** with the iterative multiplier (484.1 cycles per run), **1.188 DMIPS/MHz** with the single-cycle multiplier (479.1 cycles per run). CoreMark 1.0 source, 40 iterations in simulation, same compiler: **2.541 iterations/s per MHz** with the iterative multiplier, **2.885** with the single-cycle one; this is the quantity usually called CoreMark/MHz but it is not a reportable CoreMark score (EEMBC requires a run of at least ten seconds on the real system). Compiled to compressed code (rv32imac, with functions, loops and jump targets aligned to words, which this core needs to run compressed code well) the programs are 17 and 24% smaller and 1 to 2% slower: 1.161 and 1.173 DMIPS/MHz, 2.503 and 2.836. All from `make bench`, which also runs median, multiply, qsort, rsort, towers, vvadd, memcpy and spmv from riscv-tests (results verified; cycle counts in `tests/perf_budget.txt`) |
| FPGA target | Sipeed Tang Nano 9K. No place and route yet (M9). Early warning from `make synth-stat` (yosys 0.33 cell counts, core alone), last measured in the third run, before the small RTL changes of the fourth: 7,505 LUT cells for the configuration the SoC builds (`make synth-stat SYNTH_PMP=0 SYNTH_MUL_FAST=0`) and 16,012 for the core's defaults (`make synth-stat`); the device has about 8,640. These counts swing by more than a thousand on small changes, and a different yosys option gives about 4,500 for the SoC's configuration; PROGRESS.md (third run) explains why neither is trusted yet |

**Needs owner:** nothing that blocks the work. One thing to know: the standard SymbiYosys flow for the formal checks could not be installed on the cloud machines (see Blocked in PROGRESS.md); `make formal` does not need it.
<!-- STATUS:END -->

Details of every run are in [PROGRESS.md](PROGRESS.md).

## Try it

```
scripts/setup.sh   # installs verilator, iverilog, yosys and a RISC-V gcc; fetches riscv-formal
make check         # the gate: everything below except `make mutants`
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
| `make bench` | Dhrystone, CoreMark and eight smaller riscv-tests benchmarks on the simulated SoC, two multipliers, with and without compressed code: checks their results, prints cycle counts, DMIPS/MHz and CoreMark iterations/s per MHz, and fails if a cycle count exceeds its budget in `tests/perf_budget.txt` |
| `make mulslow` | ISA, directed and random checks on the core built with the four-bit iterative multiplier and without branch prediction (`MUL_FAST=0 BPRED=0`) |
| `make norvc` | the same on the core built without the C extension and with the one-bit multiplier (`RVC=0 MUL_FAST=0 MUL_BITS=1`), including the tests that only apply without C |
| `make formal` | riscv-formal: 62 instruction checks and 5 consistency checks by bounded model checking, and that each instruction check is not empty ([docs/FORMAL.md](docs/FORMAL.md)); about eight minutes, skipped if nothing it depends on changed since it last passed |
| `make mutants-apply` | every mutant in `tests/mutants.txt` still matches the RTL (quick) |
| `make profile PROG=dhrystone` | not a check: where a program's cycles go, by function and by cause |
| `make synth-stat` | not a check: yosys `synth_gowin` cell counts for the core, to watch its size (needs yosys) |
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
| `soc/` | system on chip around it: RAM, UART, timer, GPIO ([docs/SOC.md](docs/SOC.md)) |
| `sw/` | C runtime (crt0, linker script, small libc) and programs for the SoC |
| `ref/` | reference model in C: the golden model the RTL is compared with |
| `tb/` | simulation testbench (Verilator and Icarus) |
| `tests/` | ISA suite list, skip list (empty), directed tests, mutant list, cycle budgets, coverage waivers |
| `formal/` | riscv-formal wrapper and configuration for the core |
| `scripts/` | setup, test runners, random program generator, trace comparison, coverage and statistics, formal runs, profiler |
| `docs/` | architecture of the core, memory map of the SoC, what the formal checks prove |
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
