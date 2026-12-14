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
- **Gate and merge:** `claude/dev` had received X9 (37ab126) meanwhile;
  merged into the branch (a conflict in the Makefile's `.PHONY` line only,
  resolved by taking the main builder's line and adding the four `npu-`
  targets): **a73c472**. The whole gate (`scripts/gate.sh`, five pieces)
  on a73c472, 15:20 to 16:55 UTC: **all five passed** (piece 5 with `make
  npu-test`: 34 of 34, the demo PASS). Nothing heavy ran beside it.
  `claude/dev` had moved meanwhile only in PROGRESS, README, ROADMAP and
  RUNLOCK; **merged a73c472 into `claude/dev` (856711a, with the PROGRESS
  entry), OPUSLOCK left out of the merge.**
- **Found:** that leaving OPUSLOCK out made the next merge of `claude/dev`
  into this branch delete it (restored by hand, ff0fca4's successor). Next
  time: expect a modify/delete conflict on OPUSLOCK when merging
  `claude/dev` in, and keep the branch's version.
- **After the gated commit** (on the branch only, not merged): ff0fca4,
  a picture of the demo's digits (`docs/npu-digits.png`,
  `npu_train.py --picture`); it goes to `claude/dev` with the next merge.
- **Not done:** the out-of-order core's 90 untried injected bugs (the
  owner's hour): the gate took the machine until 16:55, and the runner's
  baseline alone takes about 35 minutes, so nothing could have been judged
  before the end of the run. **First thing next run**, before anything
  heavy: `scripts/run_mutants.py --ooo --first --beside -j 2 --match <the
  90 names>` (the 104 names minus the 14 of PROGRESS.md's fortieth entry).
- **Next:** that hour; then X6 (LVS in a run of its own, the slow corner),
  X7, L2, W2 in the roadmap's order.
- **After the lock was released** (16:56 to 17:00, nothing else running):
  the engine's size, `make npu-synth-stat` (new): 28,649 LUT4 cells and
  4,667 flip-flops beside its memories (docs/NPU.md, README row). On the
  branch only; it reaches `claude/dev` with the next gated merge.
