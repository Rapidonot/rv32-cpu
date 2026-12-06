# rv32-cpu

A RISC-V CPU built from scratch in Verilog, verified against the official
RISC-V test suite, with a small operating system as the stretch goal. The work
is done by an unattended AI agent (Claude) on a schedule; see `CLAUDE.md` for
the rules it follows and `ROADMAP.md` for the plan.

## Status

<!-- STATUS:BEGIN (the agent rewrites this block at the end of every run) -->
| | |
|---|---|
| Last run | 2026-12-06 (second scheduled run) |
| Current milestone | M4 - M extension (multiply/divide): not started |
| Milestones done | 4 of 11 CPU (M0, M1, M2, M3), 0 of 5 OS |
| Core | five-stage pipeline, RV32I + Zicsr, machine mode: exceptions, software/timer/external interrupts, vectored `mtvec`, PMP (4 entries), misaligned loads/stores |
| Official ISA tests | 59 passed, 0 failed, 0 skipped: rv32ui (43) and rv32mi (16) in the official `p` environment (`make isa`) |
| Other checks in `make check` | 61 directed tests; 200 random programs with randomly timed interrupts and PMP regions (248,783 trace lines, 4,291 interrupts) compared with the C reference model; everything repeated with random bus wait states; all on both simulators |
| Do the checks catch bugs? | 131 injected RTL bugs in `tests/mutants.txt` (`make mutants`); result of the latest full run is in PROGRESS.md |
| Cycles per instruction | no benchmark yet (M5); figures for the random test programs are in PROGRESS.md |
| Simulators | Verilator, Icarus Verilog |
| Benchmarks | not yet (M5) |
| FPGA target | Sipeed Tang Nano 9K; size and speed not yet (M9) |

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
| `make directed` | hand-written tests of traps, interrupts, PMP, bus errors and pipeline hazards |
| `make random` | 200 random programs with random interrupts, RTL against reference model |
| `make stall` | all of the above again with random wait states on both buses |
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
| `ref/` | reference model in C: the golden model the RTL is compared with |
| `tb/` | simulation testbench (Verilator and Icarus) |
| `tests/` | ISA suite list, skip list (empty), directed tests, mutant list |
| `scripts/` | setup, test runners, random program generator, trace comparison |
| `docs/` | architecture description |
| `third_party/riscv-tests/` | official test sources, unmodified |

## Licence of third-party code

`third_party/riscv-tests` is copyright the Regents of the University of
California, BSD 3-clause; see the LICENSE files there.
