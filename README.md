# rv32-cpu

A RISC-V CPU built from scratch in Verilog, verified against the official
RISC-V test suite, with a small operating system as the stretch goal. The work
is done by an unattended AI agent (Claude) on a schedule; see `CLAUDE.md` for
the rules it follows and `ROADMAP.md` for the plan.

## Status

<!-- STATUS:BEGIN (the agent rewrites this block at the end of every run) -->
| | |
|---|---|
| Last run | 2026-12-06 (setup) |
| Current milestone | M1 - reference model and differential testing |
| Milestones done | 1 of 11 CPU, 0 of 5 OS |
| Core | single-cycle RV32I |
| Official ISA tests | rv32ui: 42 passed, 0 failed, 1 skipped |
| Simulators | Verilator, Icarus Verilog |
| Benchmarks | not yet (M5) |
| FPGA target | Sipeed Tang Nano 9K; size and speed not yet (M9) |

**Needs owner:** nothing yet.
<!-- STATUS:END -->

Details of every run are in [PROGRESS.md](PROGRESS.md).

## Try it

```
scripts/setup.sh   # installs verilator, iverilog and a RISC-V gcc
make check         # lint + all test suites on both simulators
```

On macOS, clone into a path without spaces; Verilator's build cannot handle
them.

## Layout

| Path | What |
|---|---|
| `rtl/` | the CPU |
| `tb/` | simulation testbench (Verilator and Icarus) |
| `tests/` | test environment, suite list, skip list |
| `scripts/` | setup and test runners |
| `third_party/riscv-tests/` | official test sources, unmodified |

## Licence of third-party code

`third_party/riscv-tests` is copyright the Regents of the University of
California, BSD 3-clause; see the LICENSE files there.
