# The out-of-order core

Roadmap X1. A second core, `rtl_ooo/rv32_core.v`, with the ports and
parameters of the pipeline (`rtl/rv32_core.v`) and the same module name,
so that a build takes one file or the other and nothing else changes:
`make ... OOO=1`.

**State (sixteenth run): roadmap X1 is done; X4 (making it wide and
modern) has its first step.** The core is on `claude/dev`; `make ooo`
takes it through what the pipeline goes through and is part of `make
check`; its figures and its size are below and in the README. X4 so
far: branch prediction (TAGE, a return stack, indirect targets), on
`claude/dev`; and, on the branch `claude/wip-ooo-wide` only, a core
that fetches, renames and retires four instructions a cycle, which
passes the test suites on Verilator and has not been through the gate.
The core here still renames one instruction a cycle, so it cannot go
below one cycle per instruction; "X4: the plan and what each step
gained" has the figures of both and what is to do next. Nothing is
known about its clock frequency, and it has not been placed or routed
for any FPGA.

## What it is

One instruction a cycle is renamed and one retired; in between,
instructions execute as their operands arrive.

| | |
|---|---|
| front end | `rv32_fetch`, the translation of the fetch address and `rv32_decode` of the pipeline, unchanged; prediction at decode by `ooo_bpred.v`, a return stack and, where those know nothing, the pipeline's static rule ("Branch prediction" below) |
| rename | 32 registers onto 64 physical ones (`rat`, a free list that is a ring); an entry in the reorder buffer (`rob`, 32); for most instructions an entry in the issue queue (16, kept in order of age) |
| execute | out of the issue queue, the oldest ready entry of each kind: ALU, branches and jumps in one cycle; multiply and divide in `rv32_muldiv`, one at a time; loads and stores below |
| retire | at the head of the reorder buffer, in order; the retire port (`rvfi_*`) one cycle later, as in the pipeline |

The rest of `rtl/` is used as it is: `rv32_csr`, `rv32_mmu`, `rv32_pmp`,
`rv32_alu`, `rv32_muldiv`, `rv32_cexpand`. So the privileged architecture
(machine, supervisor and user modes, Sv32, PMP, the CSRs) is the
pipeline's by construction, not by imitation.

### What may happen before an instruction is known to retire

- Physical registers are written.
- **Loads are made**, if the address is in the TLB, the page and PMP allow
  it, it lies in one word, and the physical address is where reading has
  no side effect: `(address & SPEC_MASK) == SPEC_BASE`, by default
  `0x8xxx_xxxx`, the RAM of every design here. Such a load never goes
  past an older store whose address is not known. If the youngest older
  store to any of its bytes covers all of them, the load takes the
  store's data and makes no bus request; if it covers some, the load
  waits for that store to retire.
- **Stores are captured**: address translated and checked, data kept in
  the reorder buffer, for the loads behind them. Nothing is written.
- The fetch runs ahead, as in the pipeline, and may ask for page-table
  walks for addresses that turn out to be on a wrong path (so may the
  pipeline's).

Everything else waits for the head of the reorder buffer and is done
there, one instruction at a time, by logic that is the pipeline's EX and
MEM stages again: stores are written; loads that could not be made
speculatively are made (a TLB miss, a fault, two words, a device); LR, SC
and the AMOs; CSR instructions, MRET, SRET, SFENCE.VMA, FENCE.I, WFI;
exceptions; interrupts (taken on whatever is at the head, before it has
put a request on the bus). Page-table walks for data are only ever asked
for by the instruction at the head.

### Getting rid of what should not have run

Two mechanisms.

- **At retirement** (`flush`): a trap, an interrupt, a CSR instruction, a
  return, SFENCE.VMA, FENCE.I. Everything younger is dropped, the rename
  table becomes the retired one (`crat`), the free list's head goes back
  to where retired instructions left it, the fetch restarts. After such
  an instruction is renamed nothing more is taken in (`halt`), since it
  would be dropped anyway, and decoded under a privilege mode that is
  about to change.
- **At execution** (`early`, parameter `EARLY`, on by default): a branch
  or jump that went the other way. The entries younger than it are taken
  out of the reorder buffer and the issue queue, their renaming is undone
  youngest first (each entry knows which physical register its
  destination had before), their registers return to the free list, a
  multiply or a speculative read that belongs to one of them is cancelled,
  and the fetch restarts at the real target in the same cycle. With
  `EARLY=0` the branch waits for retirement and uses the first mechanism.

The undo is a loop over all 32 entries in one cycle. In hardware that is
a long chain of multiplexers; whether it meets any clock has not been
looked at.

### The data bus

One request at a time, from three places, in this order of priority: the
instruction at the head, the page-table walker, a speculative load. A
request that was offered and not accepted is offered again unchanged
whatever happens meanwhile (bus rule 5): it is kept in registers
(`held_*`). A speculative read whose load has been dropped is completed
and its answer thrown away.

A store that was captured with everything known (one word, translated,
permitted by the page and by PMP) is written from what was kept. If the
instruction at the head retires in this cycle and such a store is next,
its write is put on the bus in the same cycle, a cycle early, so that
stores one after another retire one a cycle. A store that is on the bus
cannot be interrupted, so this is not done while an interrupt is waiting.

## Branch prediction

Roadmap X4's first step (sixteenth run). Predictions are made where the
pipeline makes its static one: at decode, by telling the fetch unit to
continue elsewhere (`redirect`). So a jump predicted taken still costs
the words fetched behind it; a branch target buffer that redirects the
fetch before decode belongs to the wide front end, which does not exist
yet.

| what | how | switch |
|---|---|---|
| direction of a conditional branch | TAGE (`rtl_ooo/ooo_bpred.v`): 4,096 two-bit counters indexed by the address, and four tables of 1,024 entries (9-bit tag, 3-bit counter, 2-bit useful count) indexed by the address hashed with the last 5, 11, 24 and 52 branch outcomes. The longest history that has an entry for this branch decides, unless that entry is new and unproven. Where nothing has been learnt yet: backward taken, as before | `BP_TAGE` |
| target of a return (JALR through `ra` or `t0`, by the specification's table of hints) | a stack of 16 return addresses, pushed by calls at decode | `BP_RAS` |
| target of any other JALR | a table of 512 targets, tagged, indexed by the address and the last 8 branch outcomes | `BP_IND` |

All sizes are parameters. Each part can be left out of a build with
`VEXTRA=-DOOO_BP_TAGE=0` (and `_RAS`, `_IND`); with all three out the
core is cycle for cycle the core of X1 (measured: the same counts).

**What is speculative and how it is put back.** The history (`ghr`, 64
bits) is shifted at decode with the predicted direction, and the return
stack is pushed and popped at decode. Every reorder-buffer entry keeps
the history before it and the stack's top after it. When a mispredicted
branch or jump executes (`early`), both are set to what that instruction
left; when everything is dropped at retirement (`flush`), to what the
retired instructions left (`cghr`, `cras_sp`). The stack's *contents*
are not put back: what dropped calls wrote stays, which can cost a wrong
guess later.

**Training** is at retirement, in order, with the retired history, so no
dropped instruction ever trains anything. The tables are read again for
it; they have no reset (they start as zeros and survive a reset), so
that they can be memories.

**A wrong guess is found** by comparing where the instruction really
goes (`a_npc`) with where the fetch was sent after it (`r_pnpc`, kept
per entry). That replaces X1's comparison of directions, which could not
see a wrong target.

**What checks it.** A predictor cannot produce a wrong result if the
check above is right, so there are two kinds of test. For the check:
the directed test `ooo_predict` (recursion deeper than the stack, a
function returning somewhere else, alternating call sites, two routines
swapping through both link registers, an indirect jump with a
pseudo-random target, branches by pattern and by pseudo-random bits),
compared with the reference model as every test is, and the injected bug
`o_wrong_target_unnoticed`. For the predictor doing its job: the cycle
budgets of `make ooo-bench` (`tests/perf_budget.txt`, lowered to this
run's measurements plus 2%), and four injected bugs that cost only time
(`o_history_not_restored`, `o_trained_backwards`,
`o_return_stack_not_restored`, `o_returns_not_predicted`). What caught
which is under "Injected bugs".

## Retiring several

Roadmap X4's second step (sixteenth run). Up to `RETIRE_W` (4)
instructions leave the reorder buffer in one cycle. The head retires as
it always did, whatever it is. Behind it, in the same cycle, retire as
many of the next entries as are of the simplest kind: executed, with
nothing left to do and nothing to report (so: no store, no load still to
be made, no LR, SC or AMO, no CSR instruction or return, no trap, no
misprediction left for retirement). The group ends at the first entry
that is not, or

- behind a head that drops what follows it, or traps;
- while an interrupt is waiting (it is taken on a head, alone);
- at a second instruction that trains the predictor (one conditional
  branch or indirect jump a cycle: the predictor has one training port).

A store that is known and next behind the group is still sent to the
bus a cycle ahead, as before.

**By itself this gains nothing to speak of**: one instruction a cycle
is still all that is renamed, so more than one retires only after the
head has kept others waiting. It is here first because everything wider
needs it, and because it changes what the testbench must be able to
read.

**The retire port.** The ports (`rvfi_*`) show the first instruction to
retire in a cycle, as before, so nothing that takes either core had to
change. The others are in registers of the core, `wbx_*`, slot *s* for
the instruction *s* behind the first, which `tb/tb_top.v` reads by name
when built with `TB_OOO`: it writes a trace line for each, in order,
counts them, checks the operands each reports against what was last
retired into those registers (by an earlier cycle or by an earlier slot
of the same one), and stops the run if a slot is filled behind nothing
or behind a trap.

**minstret.** `rtl/rv32_csr.v` counts one instruction a cycle, and
`rtl/` is not to change for this core (the board designs and the
January kit are built from it). The build therefore derives this core's
CSR file from the pipeline's: `scripts/ooo_csr.py` replaces the one-bit
`instr_commit` by a count, into `$(BUILD)/ooo_gen/rv32_csr.v`, and
fails if `rtl/rv32_csr.v` no longer has exactly the two fragments it
replaces. Everything else in the CSR file remains the pipeline's.

## What the testbench no longer requires of this core

`tb/tb_top.v` checks that every request on the data bus belongs to an
instruction that retires, in order ("accesses must match retirement"). A
core that reads memory before it knows that the load will retire cannot
pass that as it stands. With `TB_OOO` defined (which `make OOO=1` does):

- reads that the core marks as speculative (`dut.dbus_req_spec`) are not
  entered in the queue, and loads that retire having been done that way
  or from a store's data (`dut.wb_spec`) take nothing from it;
- **every write, and every read that is not marked, is held to the rule
  as before**;
- new: a marked request that is a write, or is outside `0x8xxx_xxxx`,
  ends the run with an error.

For the pipeline (`OOO=0`) the check is what it was. This is a test
changed for a design, and it is stated here because the rules of this
project say tests are not weakened: the old rule forbids what the roadmap
asks this core to do. What the changed rule can no longer see: a
speculative read of RAM that should not have been made at all (wrong
address, or made twice). That costs time, not correctness; the data a
load retires with is still compared with the reference model's.

The marks are the core's own word. A core that marked a device read as
speculative would be caught only by the new check on the address.

## What has been run

`make ooo`, which `make check` runs. In the sixteenth run, on the core
with branch prediction, it printed, with nothing failing (the numbers
are that run's):

| part of `make ooo` | what passed |
|---|---|
| `isa isa-iverilog` | 78 of 78 official tests (rv32ui, mi, um, ua, uc), traces compared with the reference model, on both simulators |
| `directed` | 68 of 68 directed tests on both simulators |
| `random coverage` | 200 of 200 random programs with interrupts match the reference model on both simulators (580,863 instructions, 15,238 interrupts); every coverage bin that is not waived is hit |
| `stall` | all of the above again with random bus wait states, on both simulators (the random programs: 700,005 instructions, 23,829 interrupts) |
| `mulslow norvc` | official, directed and random again with the four-bit multiplier and no branch prediction, and on a build without C with the one-bit multiplier (77 official, 70 directed, 200 random) |
| `smode` | the supervisor build: 146 of 146 official tests (with the `v` environment), 67 directed, 200 random programs, 200 random paging programs (1,864,835 instructions, 34,134 interrupts) with and without wait states, on both simulators; on Verilator again with a TLB of two entries |
| `soc-test` | the four C programs on the SoC, with and without compressed code, UART output compared |
| `ooo-bench` | Dhrystone, CoreMark, the eight small benchmarks and `calls` with verified results, cycle counts within the budgets `ooo` and `ooo-fast` of `tests/perf_budget.txt` |
| `ooo-os` | the operating system on the SoC with this core: the 21 kernel tests, the boot, the 7 sessions typed at its shell and the 5 sets of pictures (115 pictures) that are run on the RTL, each as expected |

Not run on this core: Lua's test suite and the Lua session, the
filesystem's stress test as a separate run, the sessions on Icarus,
anything on a netlist, and the formal checks (riscv-formal runs on
`rtl/rv32_core.v` only; one attempt on this core did not finish, see
"Left open after X1").

## Injected bugs

`make ooo-mutants` (`tests/ooo_mutants.txt`, 53 deliberate bugs in
`rtl_ooo/rv32_core.v`; `scripts/run_mutants.py --ooo --first` builds the
core with each and requires one of its checks to fail). `make check`
itself only checks that all of them still apply.

**The 48 of X1** were run in full in the fifteenth run on the core as it
then was: 48 of 48 caught (30 by the official tests, 4 by the directed
tests, 5 by the random programs, 5 only with bus wait states, 4 by the
supervisor build), after the unchanged core passed every check in the
same machinery. They were run again in the
sixteenth run on the core with branch prediction, the same way: again
48 of 48, with the same split.

**The 5 for branch prediction** (sixteenth run): 4 caught, **1 not**.

| bug | caught by |
|---|---|
| `o_wrong_target_unnoticed` (a jump that went somewhere else than predicted is found out only if the direction was wrong too) | the directed tests, through the mutant runner |
| `o_trained_backwards` | `ooo-bench`'s budgets: Dhrystone 255,502 cycles against a budget of 220,410, CoreMark 16,031,039 against 13,342,545, and six more |
| `o_history_not_restored` | the budgets: `median` 5,141 against 5,029, CoreMark 13,355,415 against 13,342,545 (by 0.1%: it would not take much to lose this one) |
| `o_returns_not_predicted` | the budgets: Dhrystone 225,576 against 220,410 |
| **`o_return_stack_not_restored`** (after a mispredicted branch the return stack's top stays where the dropped calls and returns left it) | **nothing.** |

The last three rows were got by hand: the bug applied to a copy of
`rtl_ooo/`, then `make ooo-bench` on the copy. The mutant runner did
report two of them caught "by soc", and that was false: the machine was
running three other jobs, a check script gave up waiting for Icarus
(`subprocess.TimeoutExpired`), and the runner counted the failed check
as a catch. The runner now takes that for a failure of the machinery,
as it already did for its other signs of one.

**The survivor.** `sw/calls` was written to catch it (a recursion twelve
deep through four call sites, with a call behind a branch that depends
on a divide, so that the core runs far down a wrong path of calls and
returns before it knows). It is a benchmark now (`make bench` and `make
ooo-bench` run it), but the bug costs only 1.2% there (227,175 cycles
against 224,546), inside the budgets' 2%. On this core a displaced
stack mostly rights itself: the returns that are fetched wrongly because
of it pop the stack again before they are found out. Counted in
simulation: in 1,497 of 2,000 mispredictions the stack's top was not
where it should be when the branch executed, so the repair is used all
the time; it just earns little while one instruction a cycle is renamed.
The bug stays in the list, marked as a known survivor, and `make
ooo-mutants` fails on it until something catches it. To be tried again
on the wide core, where wrong paths run further.

One of them had survived the fourteenth run: `o_early_load_survives` (a
speculative read that is still on the bus when a mispredicted branch
drops its load is not cancelled; its answer is then written to a
physical register, and marks as done a buffer entry, that may by then
belong to the instruction at the branch's real target). The directed
test `ooo_wrong_path_load` was written for it: 168 cases of a load
behind a mispredicted branch, the read sent zero to six cycles before
the branch executes, with something slow at the target. **It catches
the bug only with bus wait states** (with seeds 1 to 5 of the
testbench's generator, each tried by hand; the gate uses seed 2), and
not without: on a bus that answers in the next cycle the answer is back
before the target's first instruction is renamed, and then the stale
write lands in an entry and a register nobody owns. So the bug needs a
slow bus to do harm, and the test needs one to see it.

**A difference between the simulators, found by `make ooo` in the
fourteenth run and fixed:** `misaligned_ram_end` passed on Verilator and
hung on Icarus. A branch executed on a register nothing had written yet,
before the trap that would have written it was taken; Icarus has an
unknown value there and everything after it became unknown. All physical
registers are now reset to zero.

## Figures

From `scripts/bench.py` on the SoC with this core (`make ooo-bench`),
iterative multiplier, rv32im code, beside the pipeline's from `make
bench`. Simulation; per clock cycle; nothing is known about the clock.
Memory answers in the cycle after the request and there are no caches.

| | pipeline | out-of-order, X1 (fifteenth run) | out-of-order with branch prediction (sixteenth run) |
|---|---|---|---|
| Dhrystone, cycles per run | 484.1 | 478.1 | 432.2 |
| Dhrystone, cycles per instruction | 1.12 | 1.11 | 1.00 |
| Dhrystone, DMIPS/MHz | 1.176 | 1.191 | 1.317 |
| CoreMark, cycles per iteration (40 iterations: not a reportable score) | 393,584 | 343,834 | 327,023 |
| CoreMark, iterations/s per MHz | 2.541 | 2.908 | 3.058 |

It renames one instruction a cycle, so it cannot go below one cycle per
instruction, and that is where Dhrystone and three of the eight small
benchmarks now sit (`rsort`, `vvadd`, `memcpy`: 1.00). Where it is still
above: `median` 1.16, `spmv` 1.14, `qsort` 1.10, `towers` 1.09, branches
that depend on data just loaded; and `calls` 1.44, which is made of
branches nobody can predict.

With the single-cycle multiplier (`ooo-fast`): Dhrystone the same 432.2
cycles a run (the pipeline: 479.1, 1.188 DMIPS/MHz), CoreMark 320,130
cycles an iteration, 3.124 iterations/s per MHz, against the pipeline's
346,604 and 2.885.

The operating system's 21 kernel tests take 31,473,775 clock cycles with
this core (32,741,141 before branch prediction) and 32,805,161 with the
pipeline.

**On the branch `claude/wip-ooo-wide`, not here** (measured there in the
sixteenth run; the official, directed, random, wait-state, supervisor
and no-C suites pass on Verilator, the first three on Icarus, and the
operating system's kernel tests, sessions and pictures; `make soc-test`
fails there on Icarus's speed, and the injected bugs and the whole gate
have not been run on it):
with the core's own fetch unit and instruction cache, four instructions
renamed and retired a cycle and three ALUs, **Dhrystone 256.8 cycles a
run (0.59 cycles per instruction, 2.216 DMIPS/MHz) and CoreMark 218,868
cycles an iteration (4.569 iterations/s per MHz)**; with the single-cycle
multiplier 2.251 and 5.582. Those are that branch's figures and become
this core's only when it has passed the gate.

## Size

*(Of the core of X1. Not measured again since branch prediction was
added: its tables, 64 bits of history and two more fields per
reorder-buffer entry are on top of what follows.)*

`make ooo-synth-stat` (not in the gate; `scripts/synth_lut6.py`): both
cores through yosys 0.71 `synth -flatten; abc -lut 6`, with
`PMP_ENTRIES=4` and `MUL_FAST=1`, counted as six-input LUTs and
flip-flops.

| | LUT6 cells | flip-flops |
|---|---|---|
| pipeline | 10,605 | 2,806 |
| out-of-order core | 76,743 | 15,296 |

What that is and is not: a technology-independent count for comparing
the two with each other. No block RAM, distributed RAM, carry chain or
multiplier block is used, so every memory is flip-flops and multiplexers
and the multiplier is LUTs; on a real FPGA the pipeline's register file
and both multipliers would not be LUTs. (The pipeline on the Tang Nano
9K, through the real flow and without PMP, is 6,168 four-input LUT
sites.) Nothing was placed or routed and nothing is known about the
clock. Read as an order of magnitude, the out-of-order core as written
wants a device of about a hundred thousand six-input LUTs: that is an
estimate from this count, not a result, and no device was tried.

Why it is seven times the pipeline: nothing in it is written to be
small. The 64 physical registers are read at nine places and written
at four; every field of the 32 reorder-buffer entries is a register
array read at the head, at each execution unit and by loops over all
entries (the store search for a load, the undoing of renaming); the
issue queue is closed up every cycle. A design meant for an FPGA would
keep most of that in RAM.

The yosys that Ubuntu 24.04 packages (0.33) could not do it: it was
killed at 13.8 GB on the out-of-order core. `make synth-stat
OOO=1` (the Gowin mapping, with that yosys) therefore does not work for
this core.

**Found by that synthesis, not fixed in this run:** yosys warns of two
drivers on one 32-bit register. It is the loop variable `i`, which the
core uses both in a combinational block (the selection loop, which
leaves it at -1) and in the clocked block. No logic reads it outside a
loop, both simulators and Verilator's lint accept it, and the netlist is
not affected, but one variable should not be shared between two blocks.
To be given variables of their own at the next change to the core.

How it got there, each step measured on Dhrystone (cycles per run) and
CoreMark (cycles per iteration):

| | Dhrystone | CoreMark | kept |
|---|---|---|---|
| first version: branches acted on at retirement, stores two cycles at the head | 595.1 | 385,215 | |
| the fetch turned round when a mispredicted branch executes, renaming stopped until it retires | 595.1 | 385,215 | no: not one cycle gained. The branch is nearly always at the head when it executes, and renaming could not resume before the table was restored at its retirement |
| younger entries dropped and renaming undone when the branch executes (`EARLY`) | 492.1 | 343,555 | yes |
| known stores written from captured data, a cycle ahead | 478.1 | 343,834 | yes (CoreMark 0.08% worse, Dhrystone 2.8% better) |

## Other open cores, as their authors publish them

Used in the README's comparison. Each figure was read from
the project's own README on 2026-12-08, not remembered; one that I had
remembered (VexRiscv, 1.44 DMIPS/MHz) was wrong.

| core | what it is | DMIPS/MHz | CoreMark/MHz | where it says so |
|---|---|---|---|---|
| PicoRV32 | multi-cycle RV32IMC, built for size | 0.516 (with `ENABLE_FAST_MUL`, `ENABLE_DIV`, `BARREL_SHIFTER`) | not given | `README.md` of github.com/YosysHQ/picorv32, "Dhrystone benchmark results: 0.516 DMIPS/MHz (908 Dhrystones/Second/MHz)" |
| VexRiscv, "full no cache" | five-stage RV32IM pipeline | 1.21 | 2.30 | `README.md` of github.com/SpinalHDL/VexRiscv, "Area usage and maximal frequency" |
| VexRiscv, "full max perf" | the same with 8 KiB caches and its best branch prediction | 1.38 | 2.57 | the same |
| Ibex, "small" | two-stage RV32IMC, 3-cycle multiplier | not given | 2.47 | `README.md` of github.com/lowRISC/ibex, table "Performance (CoreMark/MHz)" |
| Ibex, "maxperf" | the same with 1-cycle multiplier, branch target ALU, writeback stage | not given | 3.13 | the same |
| BOOM v3 (SonicBOOM) | out-of-order RV64GC, several instructions wide | not given | 6.2 | `README.md` of github.com/riscv-boom/riscv-boom, "achieving 6.2 CoreMarks/MHz" |

Not like for like, and the README must say so when it uses these:
different compilers and flags, different memory (caches, latencies);
BOOM is a 64-bit core; and this project's CoreMark figure is from 40
iterations in simulation, which CoreMark's own rules do not accept as a
score.

## Left open after X1

1. The loop variable shared between two blocks (above).
2. The formal checks. Tried once, at the end of the fifteenth run:
   `scripts/formal.py --rtl <a directory with this core in the
   pipeline's place> --only '^(insn_add|reach_add)$'`. The design went
   through yosys, and the model checker (ABC `bmc3`, 20 cycles from
   reset) had not finished the one check for ADD when I stopped it after
   15 minutes; the pipeline's 67 checks together take 6 to 14. So as
   configured they are out of reach, and nothing was proved or refuted.
   Untried: a smaller configuration (the parameters allow a reorder
   buffer of four and fewer physical registers), or more time.
3. Lua and the filesystem's stress run have not been run on it.
4. `make ooo` adds to the gate everything the pipeline's own stages
   cost, again. If the gate becomes too long, the candidates to leave to
   `make ooo` alone are its Icarus runs of the random programs.

## X4: the plan and what each step gained

Every experiment, kept or not. Dhrystone: cycles per run; CoreMark:
cycles per iteration; memory answers in the next cycle, and there is no
data cache yet. The rows of one group were measured in the sixteenth run
on one tree, each by leaving parts out with the switches named
(`VEXTRA="-D..."`).

**On `claude/dev`** (the core with the pipeline's fetch unit, one
instruction renamed and retired a cycle):

| step | switches | Dhrystone | CoreMark | kept |
|---|---|---|---|---|
| the core of X1 | `OOO_BP_TAGE=0 OOO_BP_RAS=0 OOO_BP_IND=0` | 478.1 | 343,834 | |
| + return stack | `OOO_BP_TAGE=0 OOO_BP_IND=0` | 465.1 | 342,111 | yes |
| + indirect targets | `OOO_BP_TAGE=0` | 465.1 | 341,785 | yes (CoreMark 0.1%; nothing else here has indirect jumps that are not returns) |
| TAGE alone | `OOO_BP_RAS=0 OOO_BP_IND=0` | 451.2 | 329,180 | |
| **all three** | the default | **432.2** | **327,023** | **yes: Dhrystone 9.6% fewer cycles, CoreMark 4.9%** |

With all three, Dhrystone runs at 1.00 cycles per instruction: the
floor of a core that renames one instruction a cycle.

**On the branch `claude/wip-ooo-wide`** (not merged: see what is still
to do below). Its switches: `OOO_FETCH` (the core's own fetch unit with
the instruction cache), `OOO_DISPATCH_W` (renamed a cycle),
`OOO_MORE_ALUS` (ALUs besides the first), `OOO_RETIRE_W` (retired a
cycle). CoreMark there runs 100 iterations.

| step | switches | Dhrystone | CoreMark | kept |
|---|---|---|---|---|
| up to four retired a cycle, nothing else | pipeline's fetch, rename 1 | 432.2 | 327,227 | by itself no: nothing gained, `towers` 2% worse (below). Needed by everything after it |
| + own fetch unit and instruction cache, still one renamed | `OOO_DISPATCH_W=1 OOO_MORE_ALUS=0 OOO_RETIRE_W=1` | 436.5 | 327,218 | by itself no: 1% worse on Dhrystone (the cache's first misses). Needed for width |
| + four renamed and retired, one ALU | `OOO_MORE_ALUS=0` | 341.6 | 297,050 | yes |
| + a second ALU | `OOO_MORE_ALUS=1` | 260.8 | 224,952 | yes |
| **+ a third ALU** | the default | **256.8** | **218,868** | **yes: against the core on `claude/dev`, Dhrystone 41% fewer cycles, CoreMark 33%** |
| the same, one retired a cycle | `OOO_RETIRE_W=1` | 432.3 | 319,792 | (shows that retiring several is what the rest stands on) |
| two renamed, two ALUs, two retired | `OOO_DISPATCH_W=2 OOO_MORE_ALUS=1 OOO_RETIRE_W=2` | 292.7 | 238,037 | (for comparison) |

What the wide core on that branch is: `rtl_ooo/ooo_fetch.v` (512 lines
of eight words, direct-mapped, a valid bit per word, tagged with the
address the fetch asked for and the privilege mode; only words fetched
without error are kept; emptied at FENCE.I, SFENCE.VMA and writes to
satp or the PMP registers; read with a registered address, up to four
words a cycle; misses go word by word through the old path with its
translation and PMP check); up to four instructions decoded, renamed
(with the dependencies inside the group) and put into the reorder buffer
a cycle; a group ends at its first branch or jump, because one
prediction is made a cycle; instructions that are done at the head of
the buffer (CSR, traps, atomics, returns from traps) are only taken as
the first of a group; three ALUs, the first of which takes the oldest
ready branch or jump; up to four retired a cycle (the head as before,
then only finished instructions with nothing left to do: no stores).
Loads, stores, the multiplier and the data bus are as in X1: one of each
at a time.

**Why retiring several was slower by itself on `towers` (4,103 to 4,189
cycles),** found by comparing the two builds cycle by cycle: not a fault
in it. The data bus carries one request at a time, shared by the stores
being written at the head and the loads made ahead. Retiring a group
earlier brings the next store to the head at a different moment; when
the bus is then busy with a load, the store's write cannot be sent a
cycle ahead (`p_req`) and costs a cycle more. The cure is in the memory
side.

**What is still to do before that branch can be merged** (next run,
first thing):

1. **`make soc-test` fails on it**: `strtest` on Icarus runs into the
   15-minute limit of `scripts/run_soc.py`. The wide core simulates at
   about 1,200 clock cycles a second on Icarus (the program needs 1.1
   million; on Verilator it passes, as do `hello` and `echo` on both).
   Its combinational blocks read whole arrays, which Icarus evaluates
   again at every change of any element; that is where to look. The
   script itself is under the January kit's rule.
2. Run what has not been run on it: Icarus with wait states, the
   supervisor build on Icarus (`make ooo` as a whole), then the whole
   gate, alone on the machine.
3. Its injected bugs: 83 are in its `tests/ooo_mutants.txt` (the 53 here,
   9 for retiring several, 21 for renaming several, the other ALUs and
   the fetch unit). **None of the 30 new ones has been through the
   runner**, and the 7 that had to be ported to the rewritten rename
   lines have not been run since. (`o_return_stack_not_restored`, the
   survivor here, is caught there by `calls`' budget: 188,284 cycles
   against 187,965, applied by hand.)
4. Documents: this file there still describes the one-wide core in its
   first half.

**Then, in this order:**

1. The memory side, which is now what holds the wide core back
   (`memcpy` and `vvadd` did not gain from the third ALU): a data cache
   with several loads a cycle; stores leaving the reorder buffer into a
   buffer that writes them afterwards, so that they retire several a
   cycle too; a second-level cache; a memory model with a stated latency
   behind them in the testbench and the SoC; a stride prefetcher. The
   testbench's rule for writes must then be turned round: today a write
   on the bus is matched with the instruction that retires after it;
   then, a retired store must be followed by its write, in order.
2. More than one branch a cycle: a branch target buffer in the fetch
   unit (a predicted jump still costs the words fetched behind it), two
   predictions and two trainings a cycle.
3. A larger window (the issue queue's indices are written for 16
   entries), loads past stores whose address is not known with a
   predictor of which may not, move elimination.

Things learnt in the sixteenth run that bind all of this:

- **`rtl/` cannot change for this core.** The gate fails if anything the
  January kit's bitstreams are built from has changed since they were
  built, and rebuilding them is half an hour of place and route whose
  timing is luck (README, "Needs owner"). `scripts/run_soc.py` is under
  the same rule (the kit's programs are built by it). Where this core
  needs a module of `rtl/` to differ, the build derives it
  (`scripts/ooo_csr.py`, on the branch, widens minstret's increment in a
  copy of `rtl/rv32_csr.v`) or the core gets a module of its own.
- The testbench's checks are written for one retirement a cycle and for
  a bus that shows every access. Each widening needs its own honest
  equivalent there (on the branch: `tb/tb_top.v` reads the other
  retirement slots, `dut.wbx_*`, writes their trace lines in order and
  checks their operands), and its own injected bugs.
- CoreMark at 40 iterations falls under its own ten-second rule (at the
  port's nominal 1 MHz) once an iteration takes fewer than 250,000
  cycles; the program then reports an error instead of a result. On the
  branch it runs 100 iterations on every configuration; the pipeline's
  figures per iteration did not change in the three digits given.
- Do not run the mutant runner beside other heavy jobs (above).

## Ideas not tried

- Load data forwarded to a waiting instruction in the cycle it arrives.
- A second TLB and PMP port, so that the speculative side need not stand
  back while the head is asking.
- Putting back the return stack's contents, not only its top, after a
  misprediction.
- Training the plain counter when a new tagged entry is still unproven
  is done; the periodic ageing of the useful counts that TAGE usually
  has is not.
