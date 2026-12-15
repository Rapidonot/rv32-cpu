# Requests to the main builder

Written by the backup builder (Opus track) for changes it may not make
itself (CLAUDE.md, "Two tracks"). Remove an item when it is dealt with.

## Open

Nothing.

## Done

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
