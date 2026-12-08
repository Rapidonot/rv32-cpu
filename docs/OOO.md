# The out-of-order core

Roadmap X1. A second core, `rtl_ooo/rv32_core.v`, with the ports and
parameters of the pipeline (`rtl/rv32_core.v`) and the same module name,
so that a build takes one file or the other and nothing else changes:
`make ... OOO=1`.

**State (fifteenth run): roadmap X1 is done.** The core is on
`claude/dev`; `make ooo` takes it through what the pipeline goes through
and is part of `make check`; all 48 bugs injected into it are caught;
its figures and its size are below and in the README. It is one
instruction wide, so per clock cycle it is only a little ahead of the
pipeline; making it wide is X4. Nothing is known about its clock
frequency, and it has not been placed or routed for any FPGA.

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

`make ooo`, which `make check` runs. In the fifteenth run's final gate
it printed, with nothing failing (the numbers are that run's):

| part of `make ooo` | what passed |
|---|---|
| `isa isa-iverilog` | 78 of 78 official tests (rv32ui, mi, um, ua, uc), traces compared with the reference model, on both simulators |
| `directed` | 67 of 67 directed tests on both simulators |
| `random coverage` | 200 of 200 random programs with interrupts match the reference model on both simulators (585,156 instructions, 15,552 interrupts); every coverage bin that is not waived is hit |
| `stall` | all of the above again with random bus wait states, on both simulators (the random programs: 708,338 instructions, 24,424 interrupts) |
| `mulslow norvc` | official, directed and random again with the four-bit multiplier and no branch prediction, and on a build without C with the one-bit multiplier (77 official, 69 directed, 200 random) |
| `smode` | the supervisor build: 146 of 146 official tests (with the `v` environment), 66 directed, 200 random programs, 200 random paging programs (1,870,978 instructions, 34,435 interrupts) with and without wait states, on both simulators; on Verilator again with a TLB of two entries |
| `soc-test` | the four C programs on the SoC, with and without compressed code, UART output compared |
| `ooo-bench` | Dhrystone, CoreMark and the eight small benchmarks with verified results, cycle counts within the budgets `ooo` and `ooo-fast` of `tests/perf_budget.txt` |
| `ooo-os` | the operating system on the SoC with this core: the 21 kernel tests, the boot, the 7 sessions typed at its shell and the 5 sets of pictures (115 pictures) that are run on the RTL, each as expected |

Not run on this core: Lua's test suite and the Lua session, the
filesystem's stress test as a separate run, the sessions on Icarus,
anything on a netlist, and the formal checks (riscv-formal runs on
`rtl/rv32_core.v` only; one attempt on this core did not finish, see
"Left open after X1").

## Injected bugs

`make ooo-mutants` (`tests/ooo_mutants.txt`, 48 deliberate bugs in
`rtl_ooo/rv32_core.v`; `scripts/run_mutants.py --ooo --first` builds the
core with each and requires one of its checks to fail). Run in full in
the fifteenth run on the core as it is: **48 of 48 caught** (30 by the
official tests, 4 by the directed tests, 5 by the random programs, 5
only with bus wait states, 4 by the supervisor build), after the
unchanged core passed every check in the same machinery. `make check`
itself only checks that all 48 still apply.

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

| | pipeline | out-of-order |
|---|---|---|
| Dhrystone, cycles per run | 484.1 | 478.1 |
| Dhrystone, cycles per instruction | 1.12 | 1.11 |
| Dhrystone, DMIPS/MHz | 1.176 | 1.191 |
| CoreMark, cycles per iteration (40 iterations: not a reportable score) | 393,584 | 343,834 |
| CoreMark, iterations/s per MHz | 2.541 | 2.908 |

It is one instruction wide, so it cannot go below one cycle per
instruction, and that is where three of the eight small benchmarks sit
(`rsort`, `vvadd`, `memcpy`: 1.00). It gains where the pipeline waits:
the iterative multiplier and the divider work while other instructions
go on (CoreMark). It loses a little where a branch depends on a load
(`median` 1.20 against 1.11, `towers` 1.11 against 1.04): the load's data
reaches a waiting branch a cycle later than in the pipeline.

With the single-cycle multiplier (`ooo-fast`): Dhrystone the same 478.1
cycles a run (the pipeline: 479.1, 1.188 DMIPS/MHz), CoreMark 337,578
cycles an iteration, 2.962 iterations/s per MHz, against the pipeline's
346,604 and 2.885.

The operating system's 21 kernel tests take 32,741,141 clock cycles with
this core and 32,805,161 with the pipeline: no difference to speak of.

## Size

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

## Ideas not tried

- Two instructions a cycle (X1 allows it; X4 asks for four).
- Load data forwarded to a waiting instruction in the cycle it arrives.
- A return stack and a branch target buffer: every JALR is a
  misprediction now.
- A second TLB and PMP port, so that the speculative side need not stand
  back while the head is asking.
