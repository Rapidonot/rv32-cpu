# The out-of-order core

Roadmap X1. A second core, `rtl_ooo/rv32_core.v`, with the ports and
parameters of the pipeline (`rtl/rv32_core.v`) and the same module name,
so that a build takes one file or the other and nothing else changes:
`make ... OOO=1`.

**State (fourteenth run, on the branch `claude/wip-ooo`, not on
`claude/dev`): it exists and passes what is listed under "What has been
run". X1 is not done:** `make ooo` has not been run as one command and is
not in `make check`; the injected bugs (`tests/ooo_mutants.txt`) are
listed but "What has been run" says how many were tried; the README has
no figures for it; its size has not been measured; nothing compares it
with other cores yet. It is one instruction wide. It has never been
synthesized.

## What it is

One instruction a cycle is renamed and one retired; in between,
instructions execute as their operands arrive.

| | |
|---|---|
| front end | `rv32_fetch`, the translation of the fetch address, `rv32_decode` and the static prediction of the pipeline (JAL and backward branches taken), unchanged |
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

## What has been run (fourteenth run)

On the tree as committed at the time; all on `claude/wip-ooo`. Each line
is a command anyone can rerun.

| | |
|---|---|
| `make isa isa-iverilog OOO=1 BUILD=build/ooo` | 78 of 78 official tests (rv32ui, mi, um, ua, uc), traces compared with the reference model, on both simulators |
| `make directed OOO=1 BUILD=build/ooo` | 66 of 66 directed tests, both simulators |
| `python3 scripts/run_random.py --sim verilator --seeds 0:200 [--stall 1000]` with `BUILD=build/ooo` | 200 of 200 random programs with interrupts match the reference model, with and without bus wait states |
| `make smode-verilator OOO=1 BUILD=build/ooo` | supervisor build: 146 of 146 official tests (with the `v` environment), 65 directed, 200 random paging programs with and without wait states; again with a TLB of two entries. (Run before EARLY and the early store write were added; not rerun since) |
| `make os-verilator OOO=1 BUILD=build/ooo` | the operating system boots on the SoC with this core and its 21 kernel tests pass. (Same remark) |
| `make lint` | the core is clean under Verilator `-Wall` in three configurations |

Not run at all: `make ooo` as a whole (it also has the builds with the
iterative multipliers and without C, the random programs on Icarus, the
coverage check, `soc-test`, the sessions and pictures of the operating
system); Lua; the filesystem's tests; anything on a netlist.

`make ooo-mutants` (48 injected bugs, `scripts/run_mutants.py --ooo
--first`), run once in this run: **47 of 48 caught** (30 by the official
tests, 5 by the random programs, 4 by the directed tests, 4 only with
bus wait states, 4 by the supervisor build), after the unchanged core
passed every check in the same machinery. **One survived:**
`o_early_load_survives`. With it, a speculative read that is still on the
bus when a mispredicted branch drops its load is not cancelled, and its
answer is written to a physical register that may by then belong to
another instruction. Nothing in the tests has a load behind a
mispredicted branch whose answer is late enough. That is a hole in the
tests, not a harmless mutant, and X1 is not done before a test catches
it. (The run began before the registers' reset was added, below, and
copies the core afresh for each mutant, so some mutants had it and some
did not; it changes nothing on Verilator, which is what the run uses.)

**A difference between the simulators, found by `make ooo` and fixed:**
`misaligned_ram_end` passed on Verilator and hung on Icarus. A branch
executed on a register nothing had written yet, before the trap that
would have written it was taken; Icarus has an unknown value there and
everything after it became unknown. All physical registers are now reset
to zero.

## Figures so far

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

How it got there, each step measured on Dhrystone (cycles per run) and
CoreMark (cycles per iteration):

| | Dhrystone | CoreMark | kept |
|---|---|---|---|
| first version: branches acted on at retirement, stores two cycles at the head | 595.1 | 385,215 | |
| the fetch turned round when a mispredicted branch executes, renaming stopped until it retires | 595.1 | 385,215 | no: not one cycle gained. The branch is nearly always at the head when it executes, and renaming could not resume before the table was restored at its retirement |
| younger entries dropped and renaming undone when the branch executes (`EARLY`) | 492.1 | 343,555 | yes |
| known stores written from captured data, a cycle ahead | 478.1 | 343,834 | yes (CoreMark 0.08% worse, Dhrystone 2.8% better) |

## Other open cores, as their authors publish them

For the README's comparison (not yet written). Each figure was read from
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

## Still to do for X1

1. `make ooo` green in one run, and in `make check` (it will lengthen the
   gate: measure, and choose what the gate runs of it).
2. Every injected bug caught: a directed test for `o_early_load_survives`
   (a load behind a mispredicted branch, bus wait states, the freed
   register taken again at once), then the whole list again.
3. The supervisor suites, the OS and Icarus again on the final RTL.
4. Size: yosys cell counts for a larger FPGA (`make synth-stat` with this
   core), stated as counts, not as a fit.
5. README: its figures beside the pipeline's and beside published figures
   of other open cores, each with its source. The sources have to be
   read, not remembered.
6. `docs/ARCHITECTURE.md`: a pointer here.
7. The formal checks (riscv-formal) run on `rtl/rv32_core.v` only. Whether
   they can run on this core has not been tried.

## Ideas not tried

- Two instructions a cycle (X1 allows it; X4 asks for four).
- Load data forwarded to a waiting instruction in the cycle it arrives.
- A return stack and a branch target buffer: every JALR is a
  misprediction now.
- A second TLB and PMP port, so that the speculative side need not stand
  back while the head is asking.
