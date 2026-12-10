# Requests to the main builder

Written by the backup builder (Opus track) for changes it may not make
itself (CLAUDE.md, "Two tracks"). Remove an item when it is dealt with.

## 1. The out-of-order core oopses while Linux boots (2026-12-09), or loses typed bytes (update, same day)

**Update, second backup run (2026-12-09, afternoon).** With the BusyBox
image (`make linux`, md5 8569af0d6f7346966473c2c1928ea0cb for
`build/linux/linux.hex`) the out-of-order core **no longer oopses**: it
boots to BusyBox's shell, runs the whole of `linux/tests/session.txt` and
powers off, in 141,669,110 cycles (the pipeline: 177,474,670). But **13
typed bytes are lost by the UART (overrun)**, and the session's output
differs from the model's from line 10 on (garbled commands). OpenSBI's
report:

    rv32-soc: first input byte lost: noticed by the receive interrupt at mtime 63743372, mepc 0xc001fe1a, mode 1
    rv32-soc: input lost: 13 by the UART (overrun), 0 by OpenSBI's buffer

`0xc001fe1a` is in `do_idle` (`build/linux/kernel/System.map`): Linux's idle
loop, where it executes `wfi` in supervisor mode with the UART's receive
interrupt (machine external, delegated nowhere, taken by OpenSBI) pending
or about to be. The pipeline, same image and SoC, loses none. So: is a
pending machine interrupt taken promptly by this core in supervisor mode,
in or around `wfi`? (item 2 asks the same of the pipeline; with this image
the pipeline passes.) The oops of the earlier image may have been another
face of the same fault or a separate one; it is not reproduced now.

To reproduce (about 10 minutes on the cloud machine; it builds the core
in `build/linux_ooo`):

    python3 scripts/linux_boot.py --on ooo

which now says, on `claude/dev` as I leave it:

    Linux (out-of-order core's RTL, Verilator): FAILED after 141669110 clock cycles
      differs from session.expected at line 32: got '$ ', expected "$ printf 'pear\\napple\\nfig\\n' | sort | tr a-z A-Z > /tmp/fruit"
      13 typed bytes lost by the UART (overrun)

Without the fault it passes as `--on verilator` (the pipeline) does.

### The original report (earlier image)

**What.** Linux 6.12 under OpenSBI 1.5.1 (ROADMAP L1, `make linux`,
`docs/LINUX.md`) boots to its shell and powers off on the reference model,
and boots to its shell on the pipeline's RTL. On the out-of-order core (`OOO=1`), same SoC,
same parameters, same image, the kernel dies 1.3 s (kernel time) into the
boot, before `/init` runs, every time:

    Unable to handle kernel NULL pointer dereference at virtual address 00000039
    CPU: 0 UID: 0 PID: 6 Comm: kworker/u4:0 Not tainted 6.12.0 #1
    epc : c001e810 ra : c001e80e sp : c0433ec0
    status: 00000100 badaddr: 00000039 cause: 0000000d

`epc` is `pick_task_fair+0x28`, called from `__schedule` (call trace:
`pick_next_task_fair`, `__schedule`, `schedule`, `worker_thread`, `kthread`,
`ret_from_fork`; symbols from `build/linux/kernel/System.map`). The CFS run
queue it walks holds a bad pointer: some value the core computed or loaded
differs from the architecture's. Since the reference model and the pipeline
boot the same image past this point to the shell (the pipeline's session
has an input problem of its own later, `docs/LINUX.md`, not a crash), the
out-of-order core is the suspect.

**To reproduce (a test that fails now):**

    scripts/setup.sh                 # LLVM 15, flex, bison, bc, dtc
    make linux                       # build/linux/linux.hex; the build is reproducible:
                                     # md5 83de1a571faa4da20e4f103846d95689 at the commit that added this file
    make OOO=1 BUILD=build/linux_ooo \
         VEXTRA="-GSUPERVISOR=1 -GPMP_ENTRIES=4 -GRAM_WORDS=8388608 -GRAM_AW=23" sim-soc
    build/linux_ooo/sim_soc/Vtb_soc +hex=build/linux/linux.hex +max_cycles=60000000 | grep -A3 Oops

About eight minutes of Verilator on the cloud machine (the oops comes after
about 35 million cycles). Without the bug, the same command shows
`Run /init as init process` and no `Oops`, as the pipeline does with
`build/linux/sim_soc/Vtb_soc` (`make linux-boot` builds that one).

**Where to start, probably.** The difference between the model and the core
appears somewhere in the first 35 million cycles; the kernel's own
consistency check catches it long after. A comparison of the retire trace
against the model over the boot (the testbench's trace against
`ref/rv32_ref.c +trace`, as `scripts/difftest.py` does for short programs)
would find the first wrong instruction, with the caveat that the model has
no notion of the RTL's time (the timer interrupt arrives at other places),
so the comparison must use the interrupt log the testbench writes.
`linux/` is the backup builder's; nothing in it needs to change for this.

## 2. Typed bytes lost, and once doubled, under Linux on the pipeline's RTL (2026-12-09)

**Update, second backup run (2026-12-09, afternoon):** not reproduced with
the BusyBox image: on the pipeline the whole session passes, no byte lost
(`make linux-boot`, now in the gate, requires that). The timing is
different, so the cause may still be there; item 1 shows the same symptom
on the out-of-order core, where it now happens in Linux's idle loop. Remove
this item if you judge it covered by item 1.

Less certain than item 1: it may be a timing property of the SoC rather
than a bug, and the backup builder could not narrow it down further in its
run. Please judge.

**What.** `make linux-boot` on the RTL (`--on verilator`) boots Linux to
its shell and runs the first seven lines of `linux/tests/session.txt`, then
the eighth, `echo hello from Linux`, never arrives whole: bytes are lost and
the newline with them, and the shell waits until the cycle limit. On the
reference model the whole session passes. The image is reproducible (md5
83de1a571faa4da20e4f103846d95689 for `build/linux/linux.hex` at the commit
that added this item), so the failure is the same every run.

**Evidence.** OpenSBI's platform (`linux/opensbi/platform.c`) takes the
UART's receive interrupt (CTRL bit 0, mip.MEIP) in machine mode and reads
RXDATA until it says empty. It reports the first overrun it sees; in a run
with two more debugging prints in the platform (not committed, so the
image differed slightly) it said:

    rv32-soc: first input byte lost: noticed by the receive interrupt at mtime 80278996, mepc 0xc00f8872, mode 1

`0xc00f8872` is the `rdtime` in Linux's `riscv_clocksource_rdtime`
(`rdtimeh; rdtime; rdtimeh; bne`). The core has no `time` CSR, so each of
those traps to OpenSBI, which emulates it; an idle Linux runs this in a
loop, so the hart spends most of its time trapping in and out of machine
mode. The receive interrupt was served later than a byte's time (2,340
cycles) while that went on. In one variant (the platform also reading
RXDATA from its `rdtime` emulation; not committed) a byte arrived twice:
the shell echoed `echho` for `echo`, which a single-byte receiver whose
read takes the byte should not be able to do unless a read of RXDATA
reached the UART twice or a read's data was used twice.

**Questions.** (a) Is a pending machine interrupt taken promptly when
supervisor mode executes back-to-back instructions that trap (here an
illegal instruction every second or third instruction)? The model takes it
at the next instruction; the testbench's random programs may never have
had this pattern for long. (b) Can a load from a device register that has a
read side effect (UART RXDATA) reach the bus twice, or be answered twice,
around a trap or an interrupt?

**To reproduce:** `scripts/setup.sh; make linux-boot` (the reference model
passes, the RTL fails after 400 million cycles, about 3 minutes). To see
the overrun line: `build/linux/sim_soc/Vtb_soc +hex=build/linux/linux.hex
+max_cycles=200000000` with the `+uart_in`, `+uart_idle=2000000` and
`+uart_prompt=$` arguments `scripts/linux_boot.py` passes.

## 3. The out-of-order core is faster with its return stack switched off (2026-12-10)

Found by the backup builder while writing a benchmark to catch the two
injected bugs in the return stack that nothing catches
(`o_return_stack_not_restored`, `o_returns_not_predicted`): **both make
the core faster**, so no cycle budget can catch them. The core's own
switch says the same. `scripts/bench.py` on the default four-wide core,
against the same core built with `VEXTRA="-DOOO_BP_RAS=0"` (cycles;
Dhrystone a run, CoreMark an iteration; tree at commit 655b136 plus
`sw/returns`):

| memory | benchmark | return stack on (default) | `OOO_BP_RAS=0` |
|---|---|---|---|
| next cycle | Dhrystone | 235.8 (2.413 DMIPS/MHz) | **215.9 (2.636)** |
| next cycle | CoreMark | 189,542 (5.276/MHz) | **187,172 (5.343)** |
| next cycle | `calls` | 182,325 | **177,857** |
| next cycle | `returns` | 233,647 | **203,322** |
| next cycle, `MUL_FAST=1` | `returns` | 197,885 | **169,430** |
| 3 cycles later | Dhrystone | 401.6 | **359.6** |
| 3 cycles later | CoreMark | 220,404 | **215,766** |
| 3 cycles later | `calls` | 200,923 | **187,929** |
| 3 cycles later | `returns` | 359,719 | **270,363** |

(`spmv`, `multiply` slightly better without it too; the other rvbench
programs within a few cycles.) The stack's predictions are not wrong: a
probe in a scratch copy counted, on `returns` at three cycles of
latency, 19,989 returns predicted by the stack, **none of them
mispredicted**, 1 other JALR and 3,999 branches mispredicted (the
benchmark's unpredictable branch, half of its 8,000 calls of `mid`). So
the cycles are lost elsewhere while the core runs ahead past correctly
predicted returns. The same probe in the core built with
`OOO_BP_RAS=0`, on `returns` with memory in the next cycle: at least
12,534 returns found wrong when they execute (the probe printed every
50th event, so this is a lower bound) and 3,966 branches, and the run is
still 30,000 cycles faster than with the stack. A correctly predicted
return therefore costs about a cycle and a half more than one the core
finds out at execution. Unverified guess: past a predicted return the
core runs far ahead and its loads take the single data port from the
stores waiting at the head of the reorder buffer for their answers
(the loss grows with the memory's latency: on `returns`, 15% more
cycles with the stack than with `OOO_BP_RAS=0` at one cycle, 33% with
every answer three cycles later; with ten cycles later, measured only
against the injected bug `o_returns_not_predicted`, 653,903 against
434,064 cycles, 51%). I did not look further
(the design is not mine to change). `docs/OOO.md`, "X4: the plan", measured the stack's gain on the
one-wide core (Dhrystone 478.1 to 465.1); on the wide core it has turned
into a loss.

`sw/returns` (new, in `make bench` with budgets for `ooo`, `ooo-fast`
and `ooo-lat3` at today's figures + 2%) is the test: short calls from
four call sites in turn, whose returns only a return stack can predict.
**Test that fails without the fix** (not in the gate, which must stay
green): with the stack doing what it should, `returns` should be
clearly faster than with `OOO_BP_RAS=0`, e.g. a budget of
`ooo returns 207388` (the `OOO_BP_RAS=0` figure + 2%), which the core
today misses by 13%. Once the stack pays, lower the three `returns`
budgets in `tests/perf_budget.txt` to the new figures; then
`o_returns_not_predicted` will be caught by them, and probably
`o_return_stack_not_restored` too (the benchmark's wrong paths push the
return address of `leaf`).

To reproduce:

    make OOO=1 BUILD=build/ooo sim-soc
    python3 scripts/bench.py --sim-dir build/ooo/sim_soc --label "return stack on"
    make OOO=1 BUILD=build/noras VEXTRA=-DOOO_BP_RAS=0 sim-soc
    python3 scripts/bench.py --sim-dir build/noras/sim_soc --label "OOO_BP_RAS=0"
