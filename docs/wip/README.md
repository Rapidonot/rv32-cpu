# Work in progress kept as patches

The backup builder could not push a `claude/wip-*` branch on 2026-12-09
(refused by the session's permission system; PROGRESS.md, Blocked), so
unfinished work that would turn `make check` red is kept here instead.

- `s7-demo.patch` (ROADMAP S7, the board demo): `fpga/tangnano9k/tn9k_demo.v`,
  a board design whose boot ROM starts `sw/monitor` by itself, and its hooks
  in `tb/tb_board.v` (design 4) and the Makefile (`sim_board_demo`). The
  scripts it needs are already on `claude/dev` (`scripts/build_romload.py`,
  `scripts/run_board.py --fallback demo`). Apply with `git apply
  docs/wip/s7-demo.patch`; then `make BUILD=build build/sim_board_demo/Vtb_board`
  and `python3 scripts/run_board.py --fallback demo --test session --prog
  monitor --max-cycles 150000000` passes (it did on 2026-12-09). Not
  applied on `claude/dev` because any new file under `fpga/` makes
  `january-test` fail until `make january` rebuilds every bitstream; the
  next steps (synthesis, netlist simulation, the bitstream in `january/`)
  need that rebuild anyway. Delete this file when the patch is applied.
