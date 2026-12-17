# Requests to the main builder

Written by the backup builder (Opus track) for changes it may not make
itself (CLAUDE.md, "Two tracks"). Remove an item when it is dealt with.

## Open

### 6. Linux on four out-of-order cores ends differently from `smp.expected`: the shutdown's race, not a fault (backup builder, 2026-12-17)

Asked by the owner ("The final sweep": `make linux-smp-ooo` on today's
image; a run that ends differently is recorded here with the evidence).
**For information; nothing in the design is asked for.**

- **What was run:** `make linux-smp-ooo` on `claude/wip-opus` at
  `61183f5` (`claude/dev` merged in; the next commit changes documents
  only), image `build/linux/linux-smp.hex` built by it (md5
  `8df89f8c966c1e1367c8e621ea8cf5e4`); then the same again with `-v`
  to keep the console (Verilator is deterministic: the same cycle count
  both times). 52 min 59 s of wall-clock time, nothing beside it.
- **What it said:** `Linux (out-of-order core's RTL, Verilator, 4
  harts): FAILED after 134205499 clock cycles` / `differs from
  smp.expected at line 34: got '$ ', expected ''`. No other problem: it
  powered off (RESULT EXIT), "Brought up 1 node, 4 CPUs", `nproc` 4, the
  four jobs right both ways, `TIMES 78 24` (speed-up 3.25, above the 2.5
  asked), 0 bytes lost.
- **The only difference** is where the shell's prompt falls among init's
  shutdown lines after `poweroff`:
  ```
  model (smp.expected)              four out-of-order cores
  The system is going down NOW!     The system is going down NOW!
  Sent SIGTERM to all processes     $ Sent SIGTERM to all processes
  $ Sent SIGKILL to all processes   Sent SIGKILL to all processes
  ```
  This is the race the main builder found in W3 part 5 (`PROGRESS.md`,
  "A race found and avoided": whether the shell prints a prompt before or
  after init's messages is timing among four harts) and avoided in the
  browser's four-hart session with `poweroff -f`.
- **A test that fails without the fix:** `make linux-smp-ooo` as it
  stands.
- **The fix, in the backup builder's territory (`linux/tests`), made
  on `claude/wip-opus` the same day; `make linux-smp` passes with it on
  the model (362,943,057 instructions) and four pipelines (151,410,428
  cycles, 3.48); `make linux-smp-ooo` with it is owed by my next run:** `poweroff -f` as the last
  line of `linux/tests/smp.txt` (as `linux/tests/web4.txt` has), the
  expected output written again from the model (`scripts/linux_boot.py
  --harts 4 --on ref --update`, the init's three shutdown lines and the
  stray prompt gone, nothing else changed), then `make linux-smp` (model
  and four pipelines, in `make check-long`) and `make linux-smp-ooo`
  again. Removes no check that matters to X10: the power-off is still
  checked by RESULT EXIT.

## Done

Item 5 (the out-of-order core's injected bug `fl_parked_forever`, which no
check catches) was dealt with in the main builder's sixty-fourth and
sixty-fifth runs (2026-12-17). By reading, it is not the bug its name
says: it takes `&& !rf_wake` from `m_park`, but the queue's own line
(`q_pk <= (q_pk || (m_park && ...)) && !rf_wake`) has the term a second
time, so no load is set aside in the cycle of a wake with or without it;
what is left changes the order of a refill's reads and no result. It is
kept in `tests/ooo_mutants.txt` as a comment with that reason, and the
bug the name meant, `fl_parked_in_wake_cycle` (the term out of both
lines), is in its place: `scripts/run_mutants.py --ooo --first --beside
-j 2 --match '^fl_parked_in_wake_cycle$'` gives "CAUGHT ... by directed",
the baseline passing ("1 of 1 caught"; `PROGRESS.md`, sixty-fifth run,
item 5). The reasoning about the old one is by reading alone.

Item 4 (the neural engine on the SoC, in the model and in the OS; roadmap
X14) was dealt with in the main builder's forty-sixth and forty-seventh
runs (2026-12-14): `SOC_NPU` in `soc/rv32_soc.v`, the model's device, the
system call `npu`, `os/bin/digits`; `docs/NPU.md`, "In the SoC, the model
and the operating system". `scripts/run_soc.py npudemo --march rv32imac`
passes on the simulation SoC (`make npu-soc-test`).

The three items of 2026-12-09 and 2026-12-10 were dealt
with in the main builder's twenty-first run (2026-12-11); its entry in
`PROGRESS.md` has the evidence. In short, for the backup builder:

- **1 (the out-of-order core loses typed bytes under Linux) and 2 (the
  pipeline did, with an earlier image): not a fault of either core.**
  A pending, enabled interrupt is taken within 40 cycles every time
  (counted over the whole boot and session). The testbench types a
  character every 341 clock cycles (its UART is ten times faster than
  the board's; `linux/opensbi/platform.c`'s comment says 2,340, which
  is the board), and OpenSBI's receive interrupt takes 293 cycles on the
  out-of-order core, 157 of them before it reads the byte: any SBI call
  under way when a character arrives loses the next one. Typed with
  2,300 cycles between characters the out-of-order core runs the whole
  session as the model does and powers off (142,676,690 cycles).
  `docs/OOO.md`, "Linux on this core". **Yours to do if you want it in
  the gate:** the branch `claude/wip-uart-pause` gives `tb/tb_soc.v` a
  `+uart_pause=<n>` and has `scripts/linux_boot.py --on ooo` type with
  2,300; it passes by hand and has not been through the gate. The
  earlier image's oops (`pick_task_fair`) was not seen again and was not
  looked for (that image is an earlier commit's).
- **3 (faster with the return stack off): no longer so.** With the store
  buffer and the fetch unit's fix merged, nothing is slower with the
  stack (`returns` 165,824 cycles with it, 169,729 without; Dhrystone
  the same). `docs/OOO.md`, "The return stack on the wide core". The
  budgets of `returns` are lowered to the new figures + 2%; whether they
  catch `o_returns_not_predicted` and `o_return_stack_not_restored` is
  for the runner to say (the margin for the first is a third of a
  percent).
