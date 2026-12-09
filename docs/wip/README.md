# Work in progress kept as patches

The backup builder could not push a `claude/wip-*` branch on 2026-12-09
(refused by the session's permission system; PROGRESS.md, Blocked), so
unfinished work that would turn `make check` red is kept here instead.

- `s7-demo.patch` (ROADMAP S7, the board demo): `fpga/tangnano9k/tn9k_demo.v`,
  a board design whose boot ROM starts `sw/monitor` by itself, and its hooks:
  `tb/tb_board.v` (design 4), the Makefile (`sim_board_demo`, and the demo in
  `fallback-synth` and `fallback-gate`), `scripts/synth.py --design demo`
  (with its block RAMs pinned down), and a model of the Gowin `SP` block
  RAM in `tb/gowin_bsram_sim.v` (the demo's ROM is built from it; without
  the model yosys' empty shell stood in and the netlist ran nothing). The scripts it needs are already on
  `claude/dev` (`scripts/build_romload.py`, `scripts/run_board.py --fallback
  demo`). Apply with `git apply docs/wip/s7-demo.patch`. Measured with it
  applied, 2026-12-09:
  - RTL: `make build/sim_board_demo/Vtb_board`, then `python3
    scripts/run_board.py --fallback demo --test session --prog monitor
    --max-cycles 150000000`: three lines, the reset button, the whole
    session, 71,478,913 cycles, passes.
  - `python3 scripts/synth.py --design demo`: 6,179 of 8,640 LUT sites
    (71.5%), 1,487 flip-flops, 16 of 26 block RAMs (8 DPB for the RAM, 8 SP
    for the ROM), fmax 30.53 MHz against 27: fits and meets timing.
  - The netlist (`build/fpga-demo/tn9k_synth.v` with the Gowin cell models,
    built as `fallback-gate` builds the fallbacks', then `run_board.py --sim
    gate --fallback demo --test session --prog monitor --max-cycles
    150000000`): passes, 71,478,913 cycles, the same as the RTL; 9 minutes.
  Not applied on `claude/dev` because any new file under `fpga/` makes
  `january-test` fail until `make january` rebuilds every bitstream. What
  is left for S7: apply, add the demo to `scripts/january.py` (a ladder
  step and its bitstream), `make january`, the gate; the HDMI picture if
  it fits. Delete this file when the patch is applied.
