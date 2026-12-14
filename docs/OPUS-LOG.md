# The backup builder's run log (Opus track)

Newest entry first. Since 2026-12-14 the backup builder works on its own
branch, `claude/wip-opus`, under its own lock `OPUSLOCK`, beside the main
builder (ROADMAP.md, "From here on", the owner's note of 2026-12-14). Its
entries before that are in `PROGRESS.md`, headed "backup run (Opus)".

## 2026-12-14, twelfth backup run (14:44 UTC): N1, the neural engine, done on the branch; the gate started on it

- **Lock:** `claude/wip-opus` did not exist; created from `origin/claude/dev`
  (8559754) and pushed, `OPUSLOCK` taken. `claude/dev` had not moved since.
- **Done (N1):** `npu/npu.v` (an 8 x 8 int8 systolic array, A/W/O memories of
  8, 16 and 2 KiB, DMA, sixteen registers, the GPU's memory port with
  writes), `scripts/npu_test.py` (reference model in Python and numpy; 41
  cases on both simulators at N = 8, 27 on Icarus at N = 4; passed by hand
  at 4, 8, 16), `tests/npu_mutants.txt` (**34 of 34 caught**; five had
  survived the first tests and the tests were extended; one equivalent
  mutant replaced, docs/NPU.md says which), `npu/npu_soc.v` (the pipeline
  core with the engine, `soc/` unchanged), `sw/npudemo` and
  `scripts/npu_train.py`. `make npu-test` (3 min 22 s) is in `make check`
  and in `scripts/gate.sh` piece 5.
- **Measured:** the demo, 64 digits: processor alone 3,868,255 cycles,
  with the engine 83,178 (engine busy 25,360): **46.5 times**; outputs
  identical both ways and to the script's integer network; identical on
  Verilator and Icarus. Network 256-32-10 int8: **94.95%** on 4,000
  held-out drawings, **91.10%** on 2,000 in three unseen fonts.
- **Requests:** `REQUESTS.md` 4 (the engine on the SoC, in the reference
  model and in the OS: X14), with the failing test
  (`scripts/run_soc.py npudemo --march rv32imac` traps, checked).
- **Not done:** the engine's synthesis (size, clock); a strided DMA; the
  out-of-order core's untried injected bugs (the owner's hour) were not
  run in this run: the gate needed the machine.
- **Gate:** started on this branch's commit for the merge into
  `claude/dev`; its result is in the next entry or below.
