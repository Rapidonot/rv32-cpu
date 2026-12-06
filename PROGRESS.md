# Progress log

Newest entry first. One entry per run: what was done, the evidence, what is
next. Blockers go under **Blocked** at the bottom.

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

**Next:** M1, the reference model and differential testing.

## Blocked

Nothing yet.
