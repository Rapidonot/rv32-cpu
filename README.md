# rv32-cpu

A RISC-V CPU built from scratch in Verilog, verified against the official
RISC-V test suite, with a small operating system as the stretch goal. The work
is done by an unattended AI agent (Claude) on a schedule; see `CLAUDE.md` for
the rules it follows and `ROADMAP.md` for the plan.

## Status

<!-- STATUS:BEGIN (the agent rewrites this block at the end of every run) -->
| | |
|---|---|
| Last run | 2026-12-06 (first scheduled run) |
| Current milestone | M3 - privileged architecture: steps 1 and 2 of 4 done (CSRs, exceptions, MRET, misaligned accesses); interrupts and PMP remain |
| Milestones done | 3 of 11 CPU (M0, M1, M2), 0 of 5 OS |
| Core | five-stage pipeline, RV32I + Zicsr, machine-mode exceptions, misaligned loads/stores |
| Official ISA tests | rv32ui in the official `p` environment: 43 passed, 0 failed, 0 skipped (`make isa`). rv32mi, not gated yet: 15 passed, 1 failed, needs PMP (`scripts/run_isa_tests.py --try-suite rv32mi`) |
| Other checks in `make check` | 48 directed tests; 200 random programs (172,112 trace lines) compared with the C reference model; everything repeated with random bus wait states; all on both simulators |
| Do the checks catch bugs? | 87 of 87 injected RTL bugs caught (`make mutants`) |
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
| `make directed` | hand-written tests of traps, bus errors and pipeline hazards |
| `make random` | 200 random programs, RTL against reference model |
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
