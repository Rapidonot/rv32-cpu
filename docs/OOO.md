# The out-of-order core

Roadmap X1. A second core, `rtl_ooo/rv32_core.v`, with the ports and
parameters of the pipeline (`rtl/rv32_core.v`) and the same module name,
so that a build takes one file or the other and nothing else changes:
`make ... OOO=1`.

**State (seventeenth run): roadmap X1 is done; X4 (making it wide and
modern) has its front half.** `make ooo` takes the core through what the
pipeline goes through and is part of `make check`. X4 so far: branch
prediction (TAGE, a return stack, indirect targets); a fetch unit of
its own with an instruction cache; four instructions renamed and four
retired a cycle; three ALUs. Not begun: everything on the data side
(loads, stores, the multiplier and the data bus are X1's, one of each
at a time), a branch target buffer, a larger window. "X4: the plan and
what each step gained" has the figures of every step and what is to do
next; "Simulating it with Icarus Verilog" is about what the width cost
there. Nothing is known about its clock frequency, and it has not been
placed or routed for any FPGA.

## What it is

Up to four instructions a cycle are fetched, renamed and retired; in
between, instructions execute as their operands arrive.

| | |
|---|---|
| front end | `ooo_fetch.v`: an instruction cache read four words a cycle, a buffer of 16-bit parcels, up to four instructions cut from its head a cycle ("The front end" below). The translation of the fetch address and `rv32_decode` are the pipeline's, the decoder four times. Prediction at decode by `ooo_bpred.v`, a return stack and, where those know nothing, the pipeline's static rule ("Branch prediction") |
| rename | up to four a cycle ("Renaming several"): 32 registers onto 64 physical ones (`rat`, a free list that is a ring); an entry in the reorder buffer (`rob`, 32); for most instructions an entry in the issue queue (16, kept in order of age) |
| execute | out of the issue queue, the oldest ready entries of each kind: three ALUs, the first of which also does branches and jumps and takes the oldest of those that is ready; multiply and divide in `rv32_muldiv`, one at a time; loads and stores below, one a cycle |
| retire | at the head of the reorder buffer, in order, up to four a cycle ("Retiring several"); the retire port (`rvfi_*`) one cycle later, as in the pipeline, and the other three in `wbx_*` |

Each width is a switch (`OOO_FETCH`, `OOO_DISPATCH_W`, `OOO_MORE_ALUS`,
`OOO_RETIRE_W`, as `VEXTRA="-D..."`); with the pipeline's fetch unit,
one renamed, one ALU and one retired, the core is the one-wide core of
X1 with branch prediction.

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

### The data cache

`rtl_ooo/ooo_dcache.v` (eighteenth run; `OOO_DCACHE=0` leaves it out,
`DC_BITS` is its size). 512 lines of eight words, direct-mapped, a valid
bit for every word, addressed by physical word: the instruction cache's
shape. It holds words of plain memory only, the region in which the core
may read before it knows that a load retires (`SPEC_BASE`/`SPEC_MASK`).

A load that is ready, whose address is one word, translated and
permitted, and that no older store in the reorder buffer touches, looks
there first. If the word is there, the load has its value in that cycle,
as it has from an older store that covers it, and nothing goes to the
bus. If not, it reads the word from the bus as before, and the answer is
kept.

**It is a copy, never the only place a value is.** Every store still
goes to the bus when it retires, exactly as before (write-through). So
memory is always right, and what reads memory without asking the cache
(the page-table walker, the fetch unit, the testbench that compares
memory with the reference model's) needs no care. What has to hold is
the other direction, that a word in the cache equals memory's for every
load that may look at it:

- A word comes in from the answer to a speculative read (also when the
  load it was read for has been dropped: it is memory's word all the
  same), or from a store of all four bytes.
- Every write the bus accepts changes the cache's word too, if it is
  there, in the bytes written. The store is still in the reorder buffer
  until its answer comes, so a load behind it is held to it by the
  buffer's own search, and the loads before it have retired.
- A read's answer that arrives in the cycle in which a write to the same
  word is accepted is older than that write and is not kept. This
  happens: a read on a mispredicted path, slow to be accepted and slow
  to be answered, and at the branch's real target a store to that word,
  which reaches the head of the buffer and gets the bus in the very
  cycle the answer frees it. `ooo_dcache_race` makes it happen (with
  wait states).
- A write answered with an error empties the cache: nobody knows here
  what memory did with it.

Nothing else writes the memory this region is: in the SoC, RAM at
`0x8000_0000` is written through the core's data bus and by nothing
else (the GPU and the video device have the framebuffer, which is not
RAM; the disk is a device). A system with a second writer of RAM (a
second core: X5) needs more than this.

**What it is not, yet.** There is no refill of a line: the bus carries
one word a request, and a miss costs what a load cost before. So a word
is fast the second time it is read, or the first time if it was written
whole, and a loop that reads fresh memory (`memcpy`, `vvadd`) gains
nothing: those two are now held by the bus itself, one request a cycle
for a loop that needs a read and a write per word. And a hit in the
cycle the address is formed is generous: caches of real cores take two
to four cycles from address to data. The figures say what this design
does per clock cycle, not how long its cycle would be.

**Tests.** `tests/directed/ooo_dcache.S` (stores of some bytes of a
cached word read back after they retired; two addresses that share a
line, 16, 8, 4 and 2 KiB apart; an address in memory's region where no
memory is, stored to and loaded from again and again; a load right
behind a store of some of its bytes that is not yet written) and
`ooo_dcache_race.S` (above; 224 cases). Fourteen injected bugs
("Injected bugs"). That the cache does anything at all only the
budgets see: `tests/perf_budget.txt` was lowered to what the core with
the cache takes.

### Stores: the address first

*(Eighteenth run. On the branch `claude/wip-ooo-stores`, not on
`claude/dev`: it has passed the official, directed and random tests on
Verilator, with and without wait states, and nothing else yet.)*

A store used to wait in the issue queue until both its registers were
there, and until then nothing was known about it: every load behind it
waited, whatever its address. In CoreMark a load at the memory port was
waiting for such a store in 1.9 of 19.5 million cycles, and while it
waited it kept the port from everything behind it.

Now a store goes to the memory port as soon as its address register is
there. Its word and byte lanes are kept (`r_aknown`; `r_aok` if it is
one word, translated and permitted), and it stays in the queue, marked
(`q_ad`), until its data register is there; the data is then taken
without the port (the oldest such store a cycle). A load behind it:

- goes ahead if the store's bytes are not its own;
- waits if they are and the data is not there yet (the store counts as
  one that covers none of the load's bytes);
- is served from the store, as before, once the data is there;
- waits, as before, behind a store whose address is not known or is not
  one plain word (and behind an AMO or SC).

`tests/directed/ooo_store_split.S`: stores of every size and place whose
data waits for a divide with loads right behind them, the same with the
address late, a store over two words, a load that takes bytes from two
stores. Six injected bugs (`st_*`); five are caught by the official or
directed tests, tried by hand; the sixth (`st_address_waits_for_data`,
the old behaviour) changes no result and is the budgets' to catch.

## Branch prediction

Roadmap X4's first step (sixteenth run). Predictions are made where the
pipeline makes its static one: at decode, by telling the fetch unit to
continue elsewhere (`redirect`). So a jump predicted taken still costs
the words fetched behind it; a branch target buffer that redirects the
fetch before decode does not exist yet.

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

## The front end

Roadmap X4 (sixteenth run). `rtl_ooo/ooo_fetch.v` replaces the
pipeline's `rv32_fetch` in this core (`OOO_FETCH=0` puts that back).

- **An instruction cache**: 512 lines of eight words, direct-mapped, a
  valid bit for each word, tagged with the address the fetch asked for
  (virtual, if translation is on) and the privilege mode. Only words
  fetched without an error are kept. It is emptied at FENCE.I,
  SFENCE.VMA and writes to satp or the PMP registers (`ic_clear`). It is
  read with a registered address, up to four words a cycle, never across
  the end of a line.
- **Misses** go word by word through the path the pipeline's fetch unit
  uses, with its translation and PMP check, to the end of the line.
- **A buffer of 32 parcels** of 16 bits takes what a lookup or the bus
  brings. From its head, and from what arrives in the same cycle, up to
  four instructions are cut, each one or two parcels, and offered to the
  core with their addresses; the core says how many it took (`take`).
- A redirection (a prediction at decode, a mispredicted branch, a trap)
  empties the buffer and starts a lookup at the new address in the same
  cycle. A request already on the bus is completed and its answer
  dropped.

There is no branch target buffer: a jump predicted taken costs the
words fetched behind it, as in the pipeline.

## Renaming several

Roadmap X4 (sixteenth run). Up to `DISPATCH_W` (4) instructions are
decoded, renamed and put into the reorder buffer in one cycle: as many
of the fetch unit's four, from the first, as are there and have room (an
entry in the reorder buffer, a free physical register if one is written,
an entry in the issue queue if one is needed). The group ends

- behind its first branch or jump: one prediction is made a cycle;
- before anything that is not an ordinary instruction in slots 1 to 3:
  what traps, and what is done at the head of the buffer (CSR
  instructions, returns from traps, SFENCE.VMA, FENCE.I, WFI, LR, SC,
  the AMOs), is only taken as the first of a group, where the logic of
  X1 deals with it unchanged.

Within a group an instruction that reads a register an earlier one of
the group writes gets that instruction's new physical register, marked
not ready; one that writes a register an earlier one writes remembers
the earlier one's as the mapping to restore. Registers come off the
free list in order. Undoing a group, in part or whole, is what undoing
single instructions was: each entry of the reorder buffer knows what its
destination had before.

Three ALUs take the three oldest ready entries of their kind; only the
first does branches and jumps, and it prefers the oldest of those to
anything else, because a wrong guess is cheaper the sooner it is found.

## Retiring several

Roadmap X4 (sixteenth run). Up to `RETIRE_W` (4)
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

**By itself this gains nothing to speak of**: while one instruction a
cycle is all that is renamed, more than one retires only after the head
has kept others waiting. Everything wider needs it, and it changes what
the testbench must be able to read.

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

## Simulating it with Icarus Verilog

Every check runs on Verilator and on Icarus Verilog, and the wide core
was slow on the second: in the SoC, 870 clock cycles a second as the
sixteenth run left it, where the pipeline does 13,000 (40,000 cycles of
`sw/strtest`, timed with two other jobs on the machine). `strtest`, 1.1
million cycles, ran into the 15 minutes `scripts/run_soc.py` allowed a
simulation, which is what kept the wide core off `claude/dev` at the end
of that run. Seventeenth run: where the time goes was measured, and the
core was rewritten in the places it went, without changing what it does
in any cycle, until the simulator had 2.35 times less to do. The
script's limit, which is only there against a hang, is also now the 50
minutes the other runners have.

**Measured** with callgrind on `vvp`, 2,500 clock cycles of `strtest`
from reset in the SoC (thousand million instructions executed by the
simulator), and by counting, in a copy of the core, how often each
`always @*` block ran and each signal changed in 20,000 cycles. Each
row has the ones above it:

| | instructions (10^9) |
|---|---|
| the wide core as the sixteenth run left it | 33.55 |
| the predictor's history folded by one reduction a bit instead of a loop over the bits | 29.10 |
| empty slots, empty queue entries and the store search of something that is not a load not asked every term | 27.98 |
| the fold as a chain of whole pieces (`ooo_fold.v`) | 26.66 |
| blocks give their results once, at their end | 25.96 |
| the testbench's registers (`wbx_*`) not gathered into the lint sink | 23.81 |
| renaming as continuous assignments | 19.42 |
| the forming of the group as continuous assignments | 18.00 |
| **`flush` taken out of the fetch unit's block that cuts instructions** | **14.26** |

The benchmarks' cycle counts on Verilator were, after the fifth row and
again after the last, to the cycle the ones recorded before
(`tests/perf_budget.txt`): the evidence, with the test suites, that
only the writing changed.

**What it was.** Icarus runs an `always @*` block again whenever
anything it reads changes, evaluates every term of an expression, and
shows a variable's new value to the logic behind it at every
assignment. So:

- *A loop over single bits is dear.* The predictor folded up to 52 bits
  of history onto 10, 9 and 8 bits for four tables, twice (lookup and
  training), each bit a statement with a modulus: a seventh of all the
  simulator did.
- *A value built in a loop is shown half-made.* `g_n = g_n + 1` in the
  block that formed the group gave the fetch unit a new count of
  instructions taken at every step: `take` changed 12 times a clock
  cycle, and the fetch unit's block that cuts instructions from its
  buffer ran 12 times. With results assigned once, 4.4 times.
- *A block that reads many late signals runs once for each.* The four
  decoders' outputs arrive one after another; the blocks that read all
  of them, forming the group and renaming it, ran 13 and 11 times a
  clock cycle, whole. As continuous assignments only what changed is
  evaluated again.
- *One late signal can make everything behind a block run again.*
  `flush` reaches the fetch unit late and more than once in a cycle (it
  comes from the back end). The block that cuts instructions began with
  it, so each arrival cut them again, and while it was set the block
  offered different (unused) instructions to the four decoders, and
  through them to the group and the renaming. It is now applied behind
  the block, to `out_valid` alone: a fifth of what was left by then.
- *A sink for unused signals is not free.* Verilator's lint wants unused
  signals named; `rv32_core.v` ended with one wire that gathered them,
  1,200 bits of them the registers the testbench reads, which change in
  every cycle. A twelfth of the simulator's work went into building that
  vector. Those registers are now marked where they are declared.

**Not done:** the fetch unit's blocks made one (the buffer's window
ran 3.5 times a cycle when last counted, before the last three rows);
the loop that closes
the issue queue up at the clock edge; the search of the reorder buffer
for older stores. I could not get a profile by Verilog source line (this
machine's `vvp` has no such thing and its source could not be fetched
here), so which of these is worth it is not known until it is measured
as the table above was.

The switches that leave parts out (`OOO_BP_TAGE=0`, `OOO_RETIRE_W=1`,
...) do not measure this: a core that predicts worse or renames less
has less to do in a cycle, and the simulator with it.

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

`make ooo`, which `make check` runs. In the seventeenth run, on the
wide core, it printed, with nothing failing (the numbers are that
run's):

| part of `make ooo` | what passed |
|---|---|
| `isa isa-iverilog` | 78 of 78 official tests (rv32ui, mi, um, ua, uc), traces compared with the reference model, on both simulators |
| `directed` | 68 of 68 directed tests on both simulators |
| `random coverage` | 200 of 200 random programs with interrupts match the reference model on both simulators (605,582 instructions, 17,024 interrupts); every coverage bin that is not waived is hit |
| `stall` | all of the above again with random bus wait states, on both simulators (the random programs: 658,772 instructions, 20,839 interrupts) |
| `mulslow norvc` | official, directed and random again with the four-bit multiplier and no branch prediction, and on a build without C with the one-bit multiplier (77 official, 70 directed, 200 random) |
| `smode` | the supervisor build: 146 of 146 official tests (with the `v` environment), 67 directed, 200 random programs, 200 random paging programs (1,861,465 instructions, 33,953 interrupts) with and without wait states, on both simulators; on Verilator again with a TLB of two entries |
| `soc-test` | the four C programs on the SoC, with and without compressed code, UART output compared (`strtest` on Icarus: 1,126,804 clock cycles) |
| `ooo-bench` | Dhrystone, CoreMark, the eight small benchmarks and `calls` with verified results, cycle counts within the budgets `ooo` and `ooo-fast` of `tests/perf_budget.txt` |
| `ooo-os` | the operating system on the SoC with this core: the 21 kernel tests (24,232,983 clock cycles), the boot, the 7 sessions typed at its shell and the 5 sets of pictures (115 pictures) that are run on the RTL, each as expected |

(The random programs' instruction counts differ from the one-wide
core's. Interrupts are timed in clock cycles there, so a core that is
further along when one arrives runs a different number of instructions;
I take that to be all of it and did not look further.)

Not run on this core: Lua's test suite and the Lua session, the
filesystem's stress test as a separate run, the sessions on Icarus,
anything on a netlist, and the formal checks (riscv-formal runs on
`rtl/rv32_core.v` only; one attempt on this core did not finish, see
"Left open after X1").

## Injected bugs

`make ooo-mutants` (`tests/ooo_mutants.txt`, 83 deliberate bugs in
`rtl_ooo/`; `scripts/run_mutants.py --ooo --first` builds the core with
each and requires one of its checks to fail). `make check` itself only
checks that all of them still apply.

**On the wide core nearly none of this has been done yet, and that is
the largest hole in what is known about it.** Of the 83, 30 are new
with it (9 for retiring several, 21 for renaming several, the other
ALUs and the fetch unit); of the 53 older ones, 9 had to be ported to lines the wide
core rewrote (7 in the sixteenth run, 2 in the seventeenth). In the
seventeenth run 8 were ported, when renaming and the forming of the
group became continuous assignments: those 2 and 6 of the 30.
**Through the runner on the wide core so far: those 8, at the end of
the seventeenth run** (`--match` with
their names, one at a time, with the gate running beside it, after the
unchanged core passed every check in the same machinery): 7 caught, all
by the official tests (`o_queue_overflows`, `o_buffer_overflows`,
`o_group_source_stale`, `o_group_old_mapping`, `o_group_same_register`,
`o_group_past_jump`, `f_take_ignored`), and **one survived:
`o_group_no_free_check`** (a group takes registers the free list does
not have). I believe no test can catch that one in the core as it is
built: there are 64 physical registers for 32 architectural ones and 32
entries in the reorder buffer, every entry holds at most one register,
so the free list cannot run out before the buffer is full, and the
buffer's own check comes first. The check matters only for other sizes
(`ROB_BITS=6` with `PREG_BITS=6`). That is reasoning, not a test: the
bug stays in the list, and what is owed is a build with such sizes in
`make ooo`, in which it must be caught. The other 75 have not been run
on the wide core. One of them is known by hand:
`o_return_stack_not_restored`, the survivor below, was caught on the
wide core by `calls`' budget in the sixteenth run (188,284 cycles
against 187,965), before the seventeenth run's rewriting. What follows
is about the one-wide core of the fifteenth and sixteenth runs.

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

| | pipeline | out-of-order, X1 (fifteenth run) | + branch prediction (sixteenth run) | **four wide (now)** |
|---|---|---|---|---|
| Dhrystone, cycles per run | 484.1 | 478.1 | 432.2 | **256.8** |
| Dhrystone, cycles per instruction | 1.12 | 1.11 | 1.00 | **0.59** |
| Dhrystone, DMIPS/MHz | 1.176 | 1.191 | 1.317 | **2.216** |
| CoreMark, cycles per iteration (not a reportable score: the run is too short) | 393,567 | 343,834 | 327,023 | **218,868** |
| CoreMark, iterations/s per MHz | 2.541 | 2.908 | 3.058 | **4.569** |

The pipeline's and the last column are this tree's (`make bench`, `make
ooo-bench`; CoreMark runs 100 iterations since the seventeenth run,
because 40 fell under CoreMark's own ten-second rule on the wide core);
the two columns between are what those runs measured on the core as it
then was, with 40 iterations, and can be had again with the switches in
"X4: the plan and what each step gained".

Cycles per instruction on the small benchmarks: `multiply` 0.46,
`rsort` 0.71, `spmv` 0.71, `memcpy` 0.80, `qsort` 0.82, `vvadd` 0.88,
`median` 0.97, `towers` 1.10, and `calls`, which is made of branches
nobody can predict, 1.18. The memory side is still X1's (one load, one
store and one bus request at a time), which is what holds `memcpy`,
`vvadd` and `towers` where they are.

With the single-cycle multiplier (`ooo-fast`): Dhrystone 252.9 cycles a run, 2.251
DMIPS/MHz (the pipeline: 479.1, 1.188); CoreMark 179,160 cycles an
iteration, 5.582 iterations/s per MHz, against the pipeline's 346,587
and 2.885.

The operating system's 21 kernel tests take 24,232,983 clock cycles with
this core (31,473,775 one wide with branch prediction, 32,741,141
before it) and 32,805,161 with the pipeline.

## Size

*(Of the core of X1, one wide and without branch prediction. **Not
measured again since**: the predictor's tables, the fetch unit with its
instruction cache, three more decoders, two more ALUs and everything
that renames and retires four are on top of what follows. The wide core
is certainly much larger than this.)*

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

**One wide** (the pipeline's fetch unit, one instruction renamed and
retired a cycle: `OOO_FETCH=0 OOO_DISPATCH_W=1 OOO_MORE_ALUS=0
OOO_RETIRE_W=1` now), CoreMark at 40 iterations:

| step | switches | Dhrystone | CoreMark | kept |
|---|---|---|---|---|
| the core of X1 | `OOO_BP_TAGE=0 OOO_BP_RAS=0 OOO_BP_IND=0` | 478.1 | 343,834 | |
| + return stack | `OOO_BP_TAGE=0 OOO_BP_IND=0` | 465.1 | 342,111 | yes |
| + indirect targets | `OOO_BP_TAGE=0` | 465.1 | 341,785 | yes (CoreMark 0.1%; nothing else here has indirect jumps that are not returns) |
| TAGE alone | `OOO_BP_RAS=0 OOO_BP_IND=0` | 451.2 | 329,180 | |
| **all three** | the default | **432.2** | **327,023** | **yes: Dhrystone 9.6% fewer cycles, CoreMark 4.9%** |

With all three, Dhrystone runs at 1.00 cycles per instruction: the
floor of a core that renames one instruction a cycle.

**Wide.** The switches: `OOO_FETCH` (the core's own fetch unit with
the instruction cache), `OOO_DISPATCH_W` (renamed a cycle),
`OOO_MORE_ALUS` (ALUs besides the first), `OOO_RETIRE_W` (retired a
cycle). CoreMark at 100 iterations.

| step | switches | Dhrystone | CoreMark | kept |
|---|---|---|---|---|
| up to four retired a cycle, nothing else | pipeline's fetch, rename 1 | 432.2 | 327,227 | by itself no: nothing gained, `towers` 2% worse (below). Needed by everything after it |
| + own fetch unit and instruction cache, still one renamed | `OOO_DISPATCH_W=1 OOO_MORE_ALUS=0 OOO_RETIRE_W=1` | 436.5 | 327,218 | by itself no: 1% worse on Dhrystone (the cache's first misses). Needed for width |
| + four renamed and retired, one ALU | `OOO_MORE_ALUS=0` | 341.6 | 297,050 | yes |
| + a second ALU | `OOO_MORE_ALUS=1` | 260.8 | 224,952 | yes |
| **+ a third ALU** | the default | **256.8** | **218,868** | **yes: against the one-wide core, Dhrystone 41% fewer cycles, CoreMark 33%** |
| the same, one retired a cycle | `OOO_RETIRE_W=1` | 432.3 | 319,792 | (shows that retiring several is what the rest stands on) |
| two renamed, two ALUs, two retired | `OOO_DISPATCH_W=2 OOO_MORE_ALUS=1 OOO_RETIRE_W=2` | 292.7 | 238,037 | (for comparison) |

**The memory side** (eighteenth run). Memory answers in the next cycle;
the bus carries one word a request.

| step | switches | Dhrystone | CoreMark | kept |
|---|---|---|---|---|
| the wide core as above | `OOO_DCACHE=0` | 256.8 | 218,868 | |
| **+ a data cache** ("The data cache") | the default on `claude/dev` | **235.9** | **194,491** | **yes: Dhrystone 8% fewer cycles, CoreMark 11%; `towers` 31%, `rsort` 29%, `qsort` 22%, `median` 16%; `memcpy`, `vvadd`, `multiply` nothing** |
| + a store's address before its data ("Stores: the address first") | on `claude/wip-ooo-stores` | 235.8 | 189,542 | to be merged when it has been through the gate: CoreMark 2.5%, `rsort` 20% (86,638 to 69,527 cycles), `vvadd` 28% (2,136 to 1,542) |
| a larger window on top of that: reorder buffer 64, issue queue 32 | `-DOOO_ROB_BITS=6 -DOOO_IQ_SIZE=32` (the queue's size is a switch only on that branch) | 221.9 | 194,121 (before the stores' change) | not as a default: CoreMark 0.2%, Dhrystone 6%, `calls` 6%; with 128 physical registers as well Dhrystone was 227.9, and with 64 registers and the queue left at 16 it was 241.9, worse than the default. Nothing here says the window is what is short |
| reorder buffer 128, 256 registers, issue queue 64 | `-DOOO_ROB_BITS=7 -DOOO_PREG_BITS=8 -DOOO_IQ_SIZE=64`, Verilator with `--unroll-count 512` | 221.9 | 192,360 (before the stores' change) | no: `spmv` 9%, CoreMark 1% |

With the single-cycle multiplier: the data cache 232.9 and 151,266
(2.444 DMIPS/MHz, 6.611 CoreMark/MHz); with the stores' change 232.8
and 149,386.

**Where the cycles go now** (counters in a copy of the core, on the core
with the data cache; CoreMark, 19.5 million cycles): four instructions
were renamed in 13% of the cycles, none in 21%, one in 33%. A group was
cut short because the reorder buffer or the issue queue had no room in
44% of all cycles, because the fetch unit had no more in 17%, behind a
jump predicted taken in 14% and behind a branch predicted not taken in
12%. Making the buffer and the queue larger did not change that (the
rows above): the back end is not short of room but of something that
drains it. Two instructions for the memory port were ready at once in
25% of the cycles; the multiplier does one multiplication at a time,
eight cycles each (with the single-cycle one CoreMark takes 22% fewer
cycles). Mispredicted branches are few (675 an iteration). So, in the
order I would try them: a second load a cycle (the port needs a second
translation and PMP check); more than one multiplication under way; a
group that does not end at a branch predicted not taken.

What the wide core is: "The front end", "Renaming several" and
"Retiring several" above. Loads, stores, the multiplier and the data bus
are as in X1: one of each at a time.

**Why retiring several was slower by itself on `towers` (4,103 to 4,189
cycles),** found by comparing the two builds cycle by cycle: not a fault
in it. The data bus carries one request at a time, shared by the stores
being written at the head and the loads made ahead. Retiring a group
earlier brings the next store to the head at a different moment; when
the bus is then busy with a load, the store's write cannot be sent a
cycle ahead (`p_req`) and costs a cycle more. The cure is in the memory
side.

**What is still owed on the wide core:**

1. **Its injected bugs** ("Injected bugs" above): 8 of 83 run, 75 not;
   one survivor that needs a build with other sizes to be caught.
   Through the runner, with nothing else on the machine.
2. Its size (`make ooo-synth-stat`), and the loop variable two blocks
   share ("Size").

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
  a lighter one: the kit's programs are built by it, and after a change
  to it they are collected again (`january.collect_programs()` in
  `scripts/january.py`, a minute; the seventeenth run did, and got the
  same six binaries). Where this core
  needs a module of `rtl/` to differ, the build derives it
  (`scripts/ooo_csr.py` widens minstret's increment in a copy of
  `rtl/rv32_csr.v`) or the core gets a module of its own.
- The testbench's checks are written for one retirement a cycle and for
  a bus that shows every access. Each widening needs its own honest
  equivalent there (`tb/tb_top.v` reads the other retirement slots, `dut.wbx_*`, writes their trace lines in order and
  checks their operands), and its own injected bugs.
- CoreMark at 40 iterations falls under its own ten-second rule (at the
  port's nominal 1 MHz) once an iteration takes fewer than 250,000
  cycles; the program then reports an error instead of a result. It now
  runs 100 iterations on every configuration; the pipeline's figures
  per iteration did not change in the three digits given.
- Do not run the mutant runner beside other heavy jobs (above).
- **Write for the slower simulator too** ("Simulating it with Icarus
  Verilog"): per-slot logic as continuous assignments, not loops in
  `always @*`; a block's results assigned once; late signals (`flush`)
  kept out of blocks that feed much logic.

## Ideas not tried

- Load data forwarded to a waiting instruction in the cycle it arrives.
- A second TLB and PMP port, so that the speculative side need not stand
  back while the head is asking.
- Putting back the return stack's contents, not only its top, after a
  misprediction.
- Training the plain counter when a new tagged entry is still unproven
  is done; the periodic ageing of the useful counts that TAGE usually
  has is not.
