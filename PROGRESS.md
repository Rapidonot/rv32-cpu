# Progress log

Newest entry first. One entry per run: what was done, the evidence, what is
next. Blockers go under **Blocked** at the bottom.

## 2026-12-06 - first scheduled run: gate fixed, M1 done

**Gate was red on arrival** in the cloud environment (Ubuntu 24.04: Verilator
5.020, Icarus 12.0, riscv64-unknown-elf-gcc 13.2.0 from apt; `scripts/setup.sh`
worked unchanged). Two causes, both fixed:

- Verilator 5.020 resolves a relative C++ source path against `-Mdir`; the
  Makefile now passes an absolute path. It also sometimes aborts after
  `--build` with "attempted to destroy locked Thread Pool", so verilating and
  compiling are now separate steps.
- `rv32ui/fence_i` failed, and it turned out it **had never really been
  tested**: the bare test environment's PASS/FAIL macros defined numeric
  labels `1:`/`2:`, so the test's `2f` reference bound to the FAIL loop
  instead of the test's own code. The self-modifying part of the test was
  patching the wrong place and the M0 "pass" on the Mac was an accident of
  that toolchain's layout. `tests/env/bare/riscv_test.h` no longer defines
  numeric labels; the test now does what its authors meant, and passes.

**M1 (reference model and differential testing) is done.**

- `ref/rv32_ref.c`: RV32I instruction-set simulator in plain C99, same
  arguments, hex images and `RESULT` line as the testbench. `make isa-ref`
  runs the ISA suite on it: 42 passed, 0 failed, 1 skipped.
- Retire trace: the core has RVFI-style outputs; `+trace=<file>` on the
  testbench and on the reference model write the same ten-field format
  (documented in `scripts/difftest.py`, which reports the first mismatch).
- `scripts/gen_random.py <seed>`: random legal programs (all 37 RV32I
  computational/load/store/branch/jump instructions appear; measured over
  seeds 0-199 each conditional branch is both taken and not taken hundreds of
  times). `make random` runs seeds 0-199 on Verilator and Icarus against the
  reference: 200 of 200 match on each, 176,419 instructions compared per
  simulator.
- Every ISA test is now also trace-compared with the reference model
  (`make isa`, `make isa-iverilog`), not just checked for PASS.
- New `tests/directed/` (32 tests, `make directed`): illegal encodings,
  ECALL/EBREAK/CSR (unimplemented until M3), misaligned jumps and accesses,
  bus errors, long branch and JAL offsets. Each must end with the stated
  RESULT and match the reference trace.
- Behaviour change in the core: a jump to a misaligned address and a
  misaligned load/store now raise `trap`. Before, the core executed them
  wrongly without complaint.

**Proof that the checks can fail** - `make mutants` (not part of `make check`,
about 5 minutes): `scripts/run_mutants.py` applies each bug in
`tests/mutants.txt` to a private copy of `rtl/` and requires the ISA, directed
or random check to fail. 19 injected bugs, all caught:

| Injected bug | Caught by |
|---|---|
| SUB computes ADD | isa, random |
| BLT compares unsigned | isa, random |
| SRA/SRAI do not sign-extend | isa, random |
| SLTU is less-or-equal | isa, random |
| JALR keeps bit 0 of the target | directed, random |
| JAL/JALR link pc instead of pc+4 | isa, directed, random |
| AUIPC uses pc+4 | isa, directed, random |
| LB zero-extends | isa, random |
| SH writes one byte | isa, directed, random |
| stores use the I-immediate | isa, directed, random |
| x0 writable | isa, directed, random |
| branch offset bit 11 wrong | directed |
| JAL offset bit 19 wrong | directed |
| JAL offset bit 11 wrong | directed |
| no trap on misaligned jump | directed |
| no trap on misaligned load | directed |
| MUL encoding executes as ADD | directed |
| trapping store still writes memory | directed |
| trapping load still strobes the bus | directed |

  Honest notes on that table. The first mutation run caught only 13 of 16:
  wrong branch-offset bit 11 survived (no test had a branch longer than
  2 KiB), a trapping store that still wrote memory survived (nothing looked),
  and my "x0 writable" mutant was not a real bug as first written. I added
  the long-offset directed tests, a testbench check that only retiring
  instructions touch the data bus, fixed the mutant, and added three more
  mutants. In the final full run 18 were caught and one (AUIPC) was reported
  BROKEN because Verilator itself crashed (the thread-pool abort above); after
  the Makefile workaround it was rerun alone and caught.

`make check` now: lint, ISA on reference, ISA on both simulators with trace
comparison, directed tests on both, 200 random seeds on both. About 10 s.

## 2026-12-06 - setup (run on the owner's Mac)

- Wrote the M0 single-cycle RV32I core (`rtl/rv32_core.v`), the testbench
  (`tb/`), a bare test environment and the ISA test runner.
- Vendored the official riscv-tests sources into `third_party/` (see
  `VENDORED.txt` there for the commits).
- `make check`: lint clean; rv32ui 42 passed, 0 failed, 1 skipped
  (`ma_data`, waits for M3) on both Verilator 5.054 and Icarus Verilog 13.0.
- Proved the harness can fail: with SUB forced to behave as ADD, `rv32ui/sub`
  failed at test 3 (2 failures in total); with BLT using an unsigned compare,
  `rv32ui/blt` failed at test 3. Both reverted.
- Not yet checked: that `scripts/setup.sh` works in the cloud environment.
  The first scheduled run should confirm it and fix the script if needed.

- Owner confirmed the board: Sipeed Tang Nano 9K. M9, M10 and S0 in the
  roadmap and a "Target board" section in CLAUDE.md now reflect that.


## Blocked

Nothing yet.
