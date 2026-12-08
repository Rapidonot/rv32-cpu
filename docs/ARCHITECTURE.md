# Architecture

This describes the core as it is in `rtl/` now. The system built around it
(memory, UART, timer, GPIO) is described in `docs/SOC.md`. It is updated with every
change to the design; `PROGRESS.md` has the history.

Current state: RV32IMAC + Zicsr + Zifencei, five-stage pipeline, machine mode
only, exceptions, the three machine interrupts and MRET, misaligned loads
and stores, PMP. The C extension is a parameter (`RVC`, default 1). Not yet:
user mode.

**There is a second core.** `rtl_ooo/rv32_core.v` is an out-of-order core
with this one's ports, parameters and module name (roadmap X1); a build
takes it instead of `rtl/rv32_core.v` with `make ... OOO=1` and uses
everything else in `rtl/` as it is. It has its own document,
[`docs/OOO.md`](OOO.md). Everything below is about the pipeline, which is
what the board designs, the January kit and every figure not marked
otherwise use.

## Files

| File | Contents |
|---|---|
| `rtl/rv32_core.v` | The pipeline: stage registers, hazards, forwarding, branch resolution, data-bus master, retire (RVFI-style) outputs |
| `rtl/rv32_fetch.v` | Instruction-bus master and the fetch buffer of 16-bit parcels; finds where each instruction starts and ends |
| `rtl/rv32_cexpand.v` | C extension: a 16-bit instruction to the 32-bit instruction it stands for |
| `rtl/rv32_decode.v` | Combinational decoder: instruction word to control signals and immediate |
| `rtl/rv32_alu.v` | ALU selected by funct3 |
| `rtl/rv32_muldiv.v` | M extension: iterative divider, single-cycle or iterative multiplier |
| `rtl/rv32_csr.v` | CSRs and the privilege mode; trap entry, MRET and SRET state changes; which interrupt is due and where a trap goes |
| `rtl/rv32_mmu.v` | Only with `SUPERVISOR = 1`: the TLB and the page-table walker for Sv32 |
| `rtl/rv32_pmp.v` | PMP registers (`pmpcfg`, `pmpaddr`) and the checks: fetch, data and the page-table walker's reads |
| `rtl/rv32_pmp_match.v` | One PMP check: which entry covers a word, and does it deny the access |
| `ref/rv32_ref.c` | The golden model the RTL is compared against. Shares nothing with the RTL |

## Pipeline

```
             IF                ID                 EX                  MEM               WB
       +-------------+   +-------------+   +----------------+   +--------------+   +-----------+
       | fetch_pc    |   | decode      |   | forward muxes  |   | wait for     |   | write rd  |
  +--->| ibus request|-->| read rs1/rs2|-->| ALU, compare   |-->| dbus response|-->| retire    |
  |    | (address)   |   | (WB bypass) |   | branch target  |   | align load   |   | (rvfi_*)  |
  |    +-------------+   +-------------+   | dbus request   |   +--------------+   +-----------+
  |           ^   instruction ^            +----------------+        |                  |
  |           |   arrives     |               ^    ^   |             |                  |
  |           |   from ibus   | load-use      |    +---|-------------+  forward         |
  |           |               | stall         +--------|--------------------------------+
  |           |               +------------------------+ (EX holds a load that ID needs)
  +-----------+-------------------------------------- flush + new pc (jump leaves EX)
```

| Stage | What happens | Registers at its input |
|---|---|---|
| IF | `rv32_fetch` puts `fetch_pc` on the instruction bus | `fetch_pc`, `pending*` |
| ID | The instruction arrives from the bus (or the fetch buffer). If it is compressed, expand it. Decode; read the register file, bypassing the value WB is writing in this cycle | none: the bus response or fetch buffer is the IF/ID register |
| EX | Forward operands from MEM and WB. ALU; multiply and divide (which wait here). Branch decision and target. Decide whether an interrupt is taken on this instruction. PMP check, then issue the data-bus request; for SC.W test the reservation, for an AMO compute the value to write back | `ex_*` |
| MEM | Wait for the data-bus response; select and extend load data. **Commit point**: traps are taken, CSRs are read and written, MRET returns | `mem_*` |
| WB | Write the register file. The instruction retires and appears on `rvfi_*` | `wb_*` |

There is no separate IF/ID register for the instruction: with a
synchronous-read memory the word arrives a cycle after its address, so the
memory's own output register plays that role and the pipeline is five stages
deep, not six. The fetch buffer holds what ID cannot take yet, and the half
word left over when instructions do not line up with words (see "Compressed
instructions").

### Hazards

- **Forwarding.** EX takes each operand from MEM if the instruction there
  writes that register (and is not a load), else from WB, else from the value
  read in ID. ID itself bypasses the value WB is writing.
- **Load-use.** Load data exists only at the end of MEM. If EX holds a load
  and the instruction in ID reads its destination, ID waits one cycle; the
  value is then forwarded from WB. Cost: one cycle.
- **Control.** Jumps and branches are resolved in EX. If the fetch unit is
  not already where the program goes next, it is flushed and restarted there
  in the cycle the instruction leaves EX; the instruction that was in ID is
  discarded, so one cycle is lost. With `BPRED = 1` JAL and backward
  branches are predicted taken in ID and lose nothing when that is right
  (see "Branch prediction").
- **FENCE.I** flushes the same way, to pc+4, so instructions fetched before
  an older store are fetched again.
- **Traps, MRET and CSR instructions** flush from MEM when they commit: the
  three younger instructions are discarded and fetching restarts at mtvec,
  mepc or pc+4. Cost: two lost cycles, one more than a jump because the
  flush comes one stage later. A flush from MEM beats one from EX in the
  same cycle, because it belongs to the older instruction.
- **Stalled EX.** When EX has to wait (the data bus is not ready) while MEM
  and WB move on, the values it was being forwarded would be lost. A stalled
  EX therefore copies its forwarded operands into its own operand registers
  every cycle.

Measured with `make bench`: 1.33 cycles per instruction on Dhrystone with
the iterative multiplier, 1.27 with the single-cycle one (one divide per
run accounts for 34 of the 737 cycles). The smaller benchmarks range from
1.03 to 1.29; `PROGRESS.md` has the table.

### Stage movement

Each stage advances only if the next one can take its instruction:

```
mem_advance = MEM holds no access, or its response is here
ex_advance  = mem_advance and (EX has no request, or the request is accepted)
              and (EX is not waiting for a multiply or divide)
id_advance  = ex_advance and no load-use stall
```

EX issues its data-bus request only in a cycle in which `mem_advance` is true.
That guarantees a request is made exactly once per instruction and that at
most one response is outstanding.

## Compressed instructions (C extension)

With `RVC = 1` (the default) instructions are 16 or 32 bits long and start
at any even address.

**Fetch.** The instruction bus still delivers whole aligned words, in
ascending order. `rv32_fetch` treats each word as two 16-bit *parcels* and
keeps up to four of them, each with a flag saying its word could not be
fetched; the word arriving on the bus counts as two more behind those. The
next instruction is the oldest parcel if its low two bits are not 11, and
the oldest two otherwise, wherever the word boundary falls. So:

- a stream of 32-bit instructions at addresses that are 2 mod 4 still flows
  at one instruction per cycle (one parcel stays in the buffer, one word
  arrives per cycle);
- a stream of compressed instructions uses one fetch for two instructions,
  and the fetch unit simply requests less often;
- after a jump to an address that is 2 mod 4 the lower half of the first
  word is thrown away. If the instruction there is 32 bits long it needs a
  second word, so such a jump loses one cycle more. Nothing in the fetch
  unit can avoid that while the bus delivers one word per cycle, so the
  remedy is in the software: `scripts/run_soc.py` compiles compressed
  programs with `-falign-functions=4 -falign-loops=4 -falign-jumps=4`,
  which puts the places that are jumped to on word boundaries for about
  2% more code. The return addresses of calls cannot be aligned that way
  and still pay. (Figures: `PROGRESS.md`, 2026-12-06, fourth run.)

A request is issued only if both its parcels will have room even if decode
takes nothing in the meantime (at most two parcels left in the buffer).

**Expansion.** `rv32_cexpand` turns a 16-bit instruction into the 32-bit
instruction it is short for, in ID, ahead of the decoder; the rest of the
core works on the expansion. The pipeline carries the instruction as it was
fetched (16 bits, zero-extended) for the retire port and for `mtval`, and
derives the length from its low two bits: next pc and link value are pc + 2.
RV32C without F and D, so the floating-point loads and stores are illegal,
as are shifts with shamt[5] set and the RV64-only encodings. HINT encodings
(for example `c.li` with rd = x0) execute as what their fields say, which
changes nothing.

**What else differs.** No jump can be misaligned (cause 0 does not occur);
`mepc` keeps bit 1; `misa` shows C. A fetch that fails in the second half of
an instruction lying across two words reports `mepc` = the instruction and
`mtval` = pc + 2, the address of the half that failed.

**`RVC = 0`** builds a core without all this: the fetch unit takes every
instruction as 32 bits, a word whose low bits are not 11 is an illegal
instruction (`mtval` = the whole word), a jump to an address that is not a
multiple of four traps on the jump (cause 0, `mtval` = the target), `mepc`
bit 1 reads 0 and `misa` shows RV32IMA. `make norvc` tests this build; the
directed tests marked `// REQUIRES: RVC=0` run only there.

## Branch prediction

With `BPRED = 1` (the default) the core predicts in ID, statically:

| Instruction in ID | Prediction |
|---|---|
| JAL | taken (it always is) |
| conditional branch with a negative offset (a loop's closing branch) | taken |
| conditional branch forwards, JALR | not taken / not predicted |

A prediction of "taken" makes the fetch unit continue at pc + immediate in
the same cycle in which decode passes the instruction on to EX
(`redirect` in `rv32_fetch`): the jump itself is kept, what was fetched
behind it is dropped, and the target arrives in ID in the next cycle. A
correctly predicted jump therefore loses no cycle at all.

EX knows the truth one cycle later and compares it with the prediction
(`ex_pred`). Only the direction can be wrong, never the target, because the
predicted target is the same pc + immediate that EX computes. If the
direction was wrong, either way, EX flushes and restarts the fetch at the
right place exactly as an unpredicted jump does, one lost cycle. So a
branch costs: 0 if predicted right, 1 if predicted wrong; JALR always 1.

Nothing architectural depends on the prediction: a mispredicted path is
discarded before any of its instructions reaches MEM, as wrong-path
instructions always were. An instruction that will trap in ID is never
predicted. If a predicted jump is itself interrupted or its target is
misaligned (`RVC = 0`), it commits as a trap and the trap's flush overrides
the redirect.

What it buys (`make bench`, iterative multiplier, rv32im code): Dhrystone
563.1 to 536.1 cycles per run, CoreMark 682,789 to 656,672 cycles per
iteration, the small loops (vvadd, memcpy) to 1.00 cycles per instruction.
What it costs: a 32-bit adder in ID, a mux in front of the instruction-bus
address, about 30 LUT4 and 31 carry cells by `synth_gowin -nowidelut`; and
a combinational path from the instruction bus's read data through the
expander, the decoder and that adder back to the instruction bus's address.
That path is the price of the zero-cycle redirect; if it limits fmax (M9)
the alternative is to register the prediction and lose the cycle again.

Not built, with the numbers that decided it (lost cycles in a whole
Dhrystone run of 468,285 cycles / a CoreMark run of 27.4 million, measured
before prediction): a return-address stack would save at most 7,658 /
72,955 cycles (1.6% / 0.3%) for four 31-bit registers and a comparator; a
table of two-bit counters could recover part of what static prediction
leaves, at most 8,050 / 432,830 cycles (1.7% / 1.6%). Both wait until
place and route shows how many LUTs are left.

`BPRED = 0` removes the predictor; `make mulslow` tests that build. The
cycle budgets in `tests/perf_budget.txt` (checked by `make bench`) fail if
the predictor stops working, which no other check would notice.

## Atomic instructions (A extension)

LR.W, SC.W and the nine AMO*.W instructions; `aq` and `rl` are ignored (one
hart, strongly ordered memory). The address is rs1 and must be a multiple
of four, otherwise the instruction traps (cause 4 for LR, 6 for SC and the
AMOs, `mtval` = the address); this is checked before anything else.

- **LR.W** is a load of a word that also makes a reservation for that word
  when it commits. **SC.W** stores only if there is a reservation for
  exactly that word, and writes 0 to rd; otherwise it makes no bus request
  at all, cannot fault, and writes 1. Every SC that commits clears the
  reservation. Nothing else does: not a trap, not an interrupt, not a store
  or AMO to the reserved word. The manual allows all of this; a context
  switch must clear the reservation with an SC of its own, as the manual
  recommends anyway. An LR that traps makes no reservation and leaves an
  older one alone.
- The reservation register changes when LR and SC commit (in MEM), but SC
  needs it in EX. Instead of forwarding, an SC waits in EX until MEM is
  empty, which costs one cycle only when it directly follows another
  instruction that is still in MEM.
- **AMOs** use the path that already carries a misaligned access as two bus
  requests: first a read of the word, then a write of the same word. The
  value written is computed in EX from the read data, taken from a register
  rather than straight off the bus, so the write half waits one cycle for
  the read half to leave MEM. rd receives the value read. An AMO needs
  write permission from PMP from the start and a failure of either half is
  a store access fault (cause 7). Like the second half of a split access,
  the write half cannot be interrupted: an interrupt is taken before the
  AMO or after it.
- Nothing between the two halves can change the word: there is one hart and
  the data bus carries one request at a time.

## Multiply and divide

`rtl/rv32_muldiv.v` sits beside the ALU. An M instruction stays in EX until
its result is ready (`md_wait` holds `ex_step` low), then carries it to MEM
like an ALU result, so forwarding needs nothing new. Operands are taken in
the instruction's first cycle in EX, when forwarding is valid.

| Operation | Cycles in EX | How |
|---|---|---|
| DIV, DIVU, REM, REMU | 34; 18 if the dividend's magnitude is below 2^16; 10 if it is below 2^8 | restoring division on magnitudes, one quotient bit per cycle; signs restored at the end |
| MUL, MULH, MULHSU, MULHU with `MUL_FAST = 1` (default) | 1 | one 33 x 33-bit signed multiplier |
| the same with `MUL_FAST = 0`, `MUL_BITS = 4` (default) | 10; 6 if either magnitude is below 2^16 | shift-and-add on magnitudes in the divider's registers, four multiplier bits per cycle; no multiplier |
| the same with `MUL_FAST = 0`, `MUL_BITS = 1` | 34 | one multiplier bit per cycle |

(Cycles in EX: one to load the operands, one per step, one to hand over
the result.)

The short cuts cost little because they only choose where to start:

- A dividend below 2^16 (2^8) has 16 (24) leading zeros. The steps that
  would process them shift zeros into a remainder that stays zero and find
  quotient bits of 0, so the divider starts with the dividend already
  shifted up and 16 (8) steps to go. Not when the divisor is zero: then
  every quotient bit is 1 (the quotient must be all ones), and all 32 steps
  run.
- The 4-bit multiplier adds up to four shifted copies of the multiplicand
  per step. If one operand's magnitude is below 2^16 it is made the
  multiplier (the operands are swapped if necessary), four steps consume
  it, and the product is read 16 bits further up than after eight steps.
- With one bit per cycle there is no short cut: stopping early would need
  a variable shift at the end.

Division by zero (quotient all ones, remainder = dividend) and the signed
overflow -2^31 / -1 (quotient -2^31, remainder 0) fall out of the algorithm;
the only special case in the hardware is that the quotient is not negated
when the divisor is zero.

A multiply or divide in progress can be abandoned: if the instruction is
interrupted (it is then marked as trapping, as any instruction in EX would
be) or discarded by a flush from MEM, the unit is told that the instruction
left and starts from scratch for the next one. The instruction runs again
from the beginning after the handler. So a divide adds nothing to interrupt
latency.

Each of the three multipliers is in `make check` once: the single-cycle one
in the default build, four bits per cycle in `make mulslow`, one bit per
cycle in `make norvc`. `tests/directed/muldiv_sizes.S` runs every M
instruction on every pair of 16 values on both sides of 2^8 and 2^16, of
both signs.

What the four-bit multiplier and the short cuts bought (`make bench`, the
SoC's configuration, rv32im code): CoreMark from 656,672 to 393,584 cycles
per iteration, Dhrystone from 536.1 to 484.1 cycles per run (its one divide
per run has a small dividend), spmv from 2,109,431 to 1,036,919 cycles. What
they cost: about 315 LUT cells by `synth_gowin -nowidelut` (4,178 to 4,493
for the lean core; 4,222 with `MUL_BITS = 1`, which keeps the divider's
short cuts).

## Bus protocol

The core has two masters with the same protocol: `ibus_*` (read only) and
`dbus_*`.

| Signal | Direction | Meaning |
|---|---|---|
| `req_valid` | out | A request is offered |
| `req_ready` | in | The request is accepted in this cycle |
| `req_addr` | out | Byte address. On the data bus always a multiple of 4 |
| `req_wdata` | out | (data bus) write data, already shifted into its byte lanes |
| `req_wstrb` | out | (data bus) byte lanes to write; `0000` means read |
| `rsp_valid` | in | The response to the oldest accepted request; one cycle |
| `rsp_rdata` | in | Read data, valid with `rsp_valid` |
| `rsp_err` | in | The access failed (no device at that address); valid with `rsp_valid` |

Rules:

1. A request is transferred in a cycle where `req_valid` and `req_ready` are
   both high.
2. Every accepted request gets exactly one response, at least one cycle
   later. `rsp_rdata` and `rsp_err` mean nothing outside that cycle. A synchronous-read block RAM answers in the next cycle; slower
   devices may take as long as they need.
3. The core never has more than one request outstanding per bus: it does not
   even offer a request while it waits for a response. It may offer the next
   request in the same cycle the previous response arrives.
   That is what gives one instruction per cycle from a block RAM.
4. A slave may hold `req_ready` low for any number of cycles. `req_ready` and
   `rsp_valid` must not depend combinationally on `req_valid`.
5. On the data bus a request, once offered, stays unchanged until accepted.
   That includes `req_wdata` of a read, which nothing uses: the core
   drives zero there. (Until 2026-12-06 it drove whatever its write-data
   path held, which could change from one cycle to the next; found by
   `make random-long`, tested by `tests/directed/bus_request_stable.S`.)
   On the instruction bus the address may change while `req_ready` is low (a
   jump was resolved in the meantime); only the accepted address counts.
6. Writes carry no data in the response; `rsp_err` on a write means the write
   did not happen.

Every request stays inside one word: `req_addr` is word-aligned and
`req_wstrb` picks the byte lanes. A load or store whose bytes span two words
is made by the core as two requests (see "Misaligned loads and stores").

The testbench (`tb/tb_top.v`) implements this protocol over one RAM array.
With `+stall=<seed>` it holds `req_ready` low one cycle in four and delays
responses by up to three cycles, from an LFSR so that both simulators see the
same sequence. `make stall` reruns every test that way and requires identical
retire traces.

## Misaligned loads and stores

Loads and stores work at any byte address (`rv32ui/ma_data` requires it). A
byte, half or word starting at byte offset 0..3 of a word covers up to eight
byte lanes; if any of lanes 4..7 are used, the access is **split**:

1. EX issues the request for the first word (lanes 0..3) and stays in EX.
   What goes to MEM is a partial operation (`mem_first`): it waits for its
   response like any access, keeps the word it read in `first_rdata`, and
   then disappears without committing or retiring.
2. EX issues the request for the next word (lanes 4..7). This is the
   instruction proper: in MEM a load combines both words, and it commits and
   retires once.

Cost: one extra cycle for a split access, none for any other access.

Faults: each half can get a bus error on its own. If the first half fails
it commits as the instruction's access fault with `mtval` = the access
address. If the second half fails, `mtval` = the start of the second word,
the first byte that could not be accessed. In that case a store has already
written its first half; the privileged spec allows a faulting misaligned
store to be partial, and the reference model does the same. Nothing older can
flush the instruction between its two halves, because the first request is
only issued once everything older has committed.

## Traps and CSRs

An instruction **commits** when it leaves MEM. Before that it has changed no
register and no CSR, and the only thing it may have done is put its load or
store on the data bus, which an instruction marked as trapping never does.
So everything that changes machine state for good happens at one place, in
program order:

| Committing instruction | What happens |
|---|---|
| marked as a trap | `mepc` = its pc, `mcause`, `mtval` written; `MPIE` = `MIE`, `MIE` = 0; fetch restarts at the mtvec base. The instruction itself has no other effect |
| CSRRW/S/C[I] | the CSR is read (the value goes to rd in WB) and written; fetch restarts at pc+4 |
| MRET | `MIE` = `MPIE`, `MPIE` = 1; fetch restarts at `mepc` |
| anything else | counts in `minstret` and moves to WB |

All three special cases discard every younger instruction. That is what makes
it safe: no instruction ever executes, or reaches the data bus, under CSR
state older than its own, and a load or store behind a trap is stopped in EX
by the same condition (`mem_kills_ex`). Refetching after every CSR
instruction loses two cycles; CSR instructions are rare, and it removes any
need to forward CSR results.

Where traps are detected:

| Cause | Detected in | `mtval` |
|---|---|---|
| 1 instruction access fault (`ibus` error, or PMP forbids execution) | per fetched word, reported in ID | the pc, or pc + 2 if only the second half of the instruction could not be fetched |
| 2 illegal instruction (also: CSR that does not exist, write to a read-only CSR) | ID | the instruction word (16 bits for a compressed one) |
| 3 breakpoint (EBREAK), 11 ECALL from M-mode | ID | 0 |
| 0 instruction address misaligned (jump target not a multiple of 4) | only with `RVC = 0`: EX, on the jump; rd is not written | the target |
| 4 / 6 load / store address misaligned | EX; only LR.W (4), SC.W and the AMOs (6) | the address |
| 5 / 7 load / store access fault (`dbus` error) | MEM | the address, or the start of the second word if that half failed |
| 5 / 7 load / store access fault (PMP forbids the access) | EX, before any bus request | the same |

Ordinary loads and stores never raise causes 4 and 6: misaligned accesses
work. Only the A-extension instructions require an aligned address.

CSRs (`rtl/rv32_csr.v`; anything not listed is an illegal instruction):

| CSR | Behaviour |
|---|---|
| `mstatus` | `MIE`, `MPIE` writable; `MPP` reads 3 (there is only machine mode); the rest 0 |
| `mstatush` | reads 0, writes ignored |
| `mip` | `MEIP`, `MTIP`, `MSIP` show the three interrupt inputs as they are in that cycle; writes ignored |
| `misa` | reads `0x40001105` (RV32IMAC), or `0x40001101` with `RVC = 0`; writes ignored |
| `mie` | `MEIE`, `MTIE`, `MSIE` writable |
| `mtvec` | base and mode bit 0 writable (direct and vectored); bit 1 reads 0 |
| `mscratch`, `mtval` | 32 bits writable |
| `mepc` | bit 0 reads 0; so does bit 1 with `RVC = 0` |
| `mcause` | interrupt bit and a 5-bit code |
| `mcycle[h]`, `minstret[h]` | 64-bit counters, writable; a write to `minstret` replaces that instruction's own increment |
| `cycle[h]`, `instret[h]` | read-only views of the above |
| `mvendorid`, `marchid`, `mimpid`, `mhartid`, `mconfigptr` | read 0 |
| `tselect`, `tdata1`, `tdata2` | read 0, writes ignored: there are no debug triggers |
| `pmpcfg0`-`pmpcfg3`, `pmpaddr0`-`pmpaddr15` | see "Physical memory protection"; entries that are not implemented read 0 |

WFI is legal and completes at once, as the privileged spec allows. It does
not wait: `rv32mi/illegal` executes WFI on a machine-mode-only core with no
machine interrupt pending and expects to get past it, so a WFI that stalled
until an interrupt would hang an official test. Software that wants to idle
loops around it. Whether a CSR exists and may be written is decided in ID
from the instruction word alone; this will have to move once user mode makes
it depend on the privilege level.

## Physical memory protection

`rtl/rv32_pmp.v` implements `PMP_ENTRIES` entries (a parameter of the core,
0 to 16, default 4; with 0 the PMP registers do not exist and no logic is
built). Granularity is four bytes, so all three modes exist: TOR, NA4 and
NAPOT. The registers follow the privileged spec:

- A `pmpcfg` byte holds L, A (2 bits), X, W, R. Bits 6:5 read 0. W without R
  is reserved; a write of that combination stores W = 0.
- A locked entry (L) cannot be changed until reset: neither its `pmpcfg`
  byte nor its `pmpaddr`. If it is a TOR entry, the `pmpaddr` below it, its
  lower bound, is frozen too.
- The lowest-numbered entry whose region contains the word decides. There is
  only machine mode, so an entry restricts an access only if it is locked;
  an unlocked match, or no match, allows it.

Where it is checked:

| Access | Checked in | On the address | If denied |
|---|---|---|---|
| instruction | when the word arrives from the instruction bus | the word's address | the word's two parcels are marked as not fetchable, exactly like a bus error; an instruction containing one is an instruction access fault (1). The word has been read from the bus but is not executed |
| LR.W; SC.W with a reservation, AMO | EX | the word | as a load; as a store (an AMO needs W, which implies R) |
| load, store | EX | the word about to be requested | load/store access fault (5/7); **no bus request is made** |

Both buses carry one word per request and no region covers part of a word,
so one check per request is exact. A load or store that spans two words is
checked as the two requests it is made as: if the second word is refused,
the fault reports the start of that word in `mtval`, and a store has already
written its first half. The privileged spec explicitly allows a misaligned
access to be decomposed this way; the reference model does the same.

The checks always see current PMP registers, by the argument used for all
CSR state: a CSR write flushes everything younger when it commits. That
includes every word already fetched, and a word still on its way is thrown
away, so no word checked under the old registers survives the write.

Cost: per entry and per check one 32-bit magnitude comparison (two for TOR),
one equality and a mask. The data check sits between the address adder in EX
and `dbus_req_valid`; see "Decisions to revisit".

## Interrupts

Inputs `irq_software`, `irq_timer` and `irq_external` are levels, synchronous
to `clk`, held by their source until the handler removes the cause. (A pin
from outside the FPGA needs a synchroniser in the SoC, not in the core.) They
show in `mip`; one is **due** when its `mie` bit and `mstatus.MIE` are set.

An interrupt is taken as a trap on an instruction, through the same commit
path as an exception:

1. **Mark, in EX.** While an interrupt is due, the instruction in EX is
   marked as trapping (`ex_irq`). Like any trapping instruction it then makes
   no bus request, writes nothing and does not jump. Two instructions cannot
   be marked, because they are already on the data bus: the second half of a
   split access, and one whose request has been offered but not yet accepted
   (rule 5 of the bus protocol forbids withdrawing it). Those complete, and
   the next instruction is marked instead.
2. **Take, at commit in MEM.** `mepc` = the instruction's pc, so it runs
   again after the handler; `mcause` = interrupt bit plus the code of the
   highest-priority interrupt due *at that moment* (external 11, then
   software 3, then timer 7), `mtval` = 0, `MPIE` = `MIE`, `MIE` = 0. Fetch
   restarts at the mtvec base, or at base + 4 x cause if mtvec is in vectored
   mode. Should no interrupt be due any more at commit (a source that dropped
   its request by itself), the cause seen in EX is used.

The decision in step 1 always uses current CSR state: everything that
changes `mstatus` or `mie` (a CSR write, a trap, MRET) flushes EX when it
commits. An interrupt has priority over an exception of the same instruction;
the exception is raised when the instruction runs again. An interrupted
instruction does not count in `minstret`.

Latency: an interrupt that becomes due is taken on the instruction in EX, or
on the next one if that one is already on the bus; the at most two older
instructions in MEM and WB finish first.

The testbench has a CLINT-style block (`msip`, `mtimecmp`, `mtime`) and a
one-bit external request register; addresses are at the top of
`tb/tb_top.v`. With `+irq=<seed>` it also raises requests at random times.
It logs when requests were raised and which trace line each interrupt was
taken at; the reference model replays that log and refuses an interrupt that
was not pending and enabled, was not the highest-priority one, or came more
than a bounded number of instructions late (`ref/rv32_ref.c`, header
comment). The testbench itself checks that the request line was high when an
interrupt retires.

## Privilege modes and paging

Everything in this section exists only when the core is built with
`SUPERVISOR = 1`. The default is 0: machine mode only, and none of the
logic below is built (the board designs use the default). `make smode`
tests the core with it.

**Modes.** Machine, supervisor and user. The mode is a register in
`rv32_csr.v` next to the CSRs, and changes where they do: when a trap,
MRET or SRET commits. `mstatus` gains SIE, SPIE, SPP, MPP (which holds
0, 1 or 3; writing 2 leaves it), MPRV, SUM, MXR, TVM, TW and TSR. The
supervisor CSRs are `sstatus`, `sie` and `sip` (views of the machine
registers), `stvec`, `scounteren`, `sscratch`, `sepc`, `scause`, `stval`
and `satp`; machine mode gains `medeleg`, `mideleg` and `mcounteren`.
`misa` shows S and U.

**What a mode may not do** is decided in ID, like every illegal
instruction: a CSR whose address (bits 9:8) asks for a higher mode;
`cycle` and `instret` below machine mode without the counter-enable bits;
`satp` and SFENCE.VMA in supervisor mode with TVM; SRET with TSR; WFI in
supervisor mode with TW and always in user mode; MRET below machine mode.
ID may use the mode and those bits as they are because of the rule the
pipeline already had for CSRs: whatever changes them commits in MEM and
discards everything younger, so no instruction that survives was decoded
under older state.

**Where a trap goes.** `medeleg` has a bit for every exception the core
raises except ECALL from machine mode; `mideleg` for the three supervisor
interrupts. A trap from S or U mode whose bit is set is taken in
supervisor mode (`sepc`, `scause`, `stval`, to `stvec`; SPP and SPIE in
place of MPP and MPIE). The decision is made at commit in `rv32_csr.v`
(`trap_to_s`).

**Interrupts.** The three supervisor interrupts (SEIP, STIP, SSIP) are
register bits of `mip`, set and cleared by CSR writes: there are no
inputs for them yet. An interrupt that is not delegated is a machine
interrupt, enabled by `mstatus.MIE` in machine mode and always below it; a
delegated one is taken only from S mode (with `mstatus.SIE`) or U mode.
Priority is the manual's: MEI, MSI, MTI, SEI, SSI, STI.

**PMP below machine mode.** Every entry applies, locked or not, and an
access that matches no entry is denied (`mmode` in `rv32_pmp_match.v`). A
data access is made in the mode in `mstatus.MPP` when MPRV is set in
machine mode (`dpriv` in the core); translation follows the same mode.

**Sv32.** Below machine mode, with `satp.MODE` set, addresses are
translated through a two-level page table with 4 KiB pages and 4 MiB
megapages. `rv32_mmu.v` holds a TLB of `TLB_ENTRIES` translations (16;
fully associative, replaced in turn, no address-space identifiers) and
the walker that fills it.

- *Data addresses* are translated in EX, where the bus request is made.
  The lookup is combinational: on a hit the request goes out to the
  physical address in the same cycle, after the entry's permission bits
  and PMP (on the physical word) have been checked. On a miss the
  instruction waits in EX (`d_wait`) while the walker reads the page
  table. A load or store that spans two words is two requests, each
  translated on its own; the halves may lie in different pages.
- *Fetch addresses* are translated between the fetch unit and the
  instruction bus (`fbus_xlate` in the core). On a miss the fetch unit's
  request is simply not accepted until the walker has finished. A fetch
  that faults never reaches the bus: the fetch unit is answered one cycle
  later as a bus would, with an error, and the kind of error travels in
  the data of the failed word (bit 0 of each half: page fault or access
  fault), so that `rv32_fetch.v` is the same module in both
  configurations. In the cycle in which something commits that changes
  the mode or `satp`, the fetch request for the new address is held back
  for a cycle: it has to be translated under the new state.
- *The walker* reads through the data bus when EX is not using it and no
  response is outstanding (`mmu_grant`); while it is busy EX does not
  start a request, except that one already offered stays until it is
  accepted (bus rule 5) and the walker waits for it. Its reads are checked
  by PMP as supervisor reads (a third matcher). It serves a data miss
  before a fetch miss.
- *A and D bits are never written by the core.* An entry with A clear, or
  with D clear on a store, is a page fault, and software sets the bit. The
  privileged manual allows this; it keeps the walker read-only.
- *Faults.* Page fault: entry not valid or reserved (W without R), a
  pointer at the second level or with D, A or U set, a megapage with low
  page-number bits set, the permission bits (R, W, X, with MXR; U against
  the mode, with SUM; A and D). Access fault: the page table could not be
  read (bus error, PMP, or an address beyond 4 GiB: physical addresses
  have 34 bits, the buses 32), or the page itself lies beyond 4 GiB.
  `mtval`/`stval` is the virtual address, for a spanning access the start
  of the second word if that half failed (as for access faults before).
- *Flushing.* SFENCE.VMA (its two operands are ignored) and every write to
  `satp` empty the TLB. Both commit in MEM and discard the pipeline, and
  a walk in progress is dropped (`kill`), so nothing found under the old
  tables survives. Permissions are not cached as decisions: SUM, MXR, MPRV
  and the mode are looked at on every access.
- *What software must do*, as on any RISC-V machine: execute SFENCE.VMA
  after changing a page-table entry before relying on the change. The
  reference model has no TLB and sees every change at once, so the test
  programs always do. One consequence is specific to this core: fetches
  run ahead of execution, so a page fault on a *fetch* can be found before
  an older store to that page's entry has happened. With the SFENCE.VMA
  the manual asks for in between, it cannot.

The LR/SC reservation is kept as a virtual word address.

Costs, not measured on an FPGA: one cycle more for every trap, xRET and
CSR write (the held-back fetch); a lookup in series with both bus
addresses; a TLB in flip-flops. None of it is meant for the Tang Nano 9K
as it stands; roadmap stage S7 decides what the board gets.

## Retire port

`rvfi_*` follows the RISC-V Formal Interface closely enough that
`formal/wrapper.sv` turns it into a full RVFI port with a counter and two
flags (`docs/FORMAL.md`): one cycle per retired or trapping instruction, with its pc,
the next pc, the source registers it read and the values it used for them
(none for an instruction that trapped), the register written, the memory access (byte address and a mask
of the bytes used, however many bus requests it took), whether it trapped
(and then the cause and mtval; an interrupt has bit 31 of the cause set and
shows no instruction word in the trace), and any CSR write. The testbench writes these as a
trace; `ref/rv32_ref.c` writes the same trace; `scripts/difftest.py` compares
them. The testbench also checks that the data-bus requests correspond, in
order, to the retired loads and stores (one request each, two for a split
access, a read and then a write for an AMO), so an instruction that does not
retire cannot touch memory unnoticed. It checks as well that every source
value reported is the value last retired into that register. A compressed
instruction appears as its 16 bits, zero-extended.

## Decisions to revisit

**There are real figures now.** `make synth` places and routes the board
design for the GW1NR-9 (`docs/FPGA.md`, "Size and speed" and "Other
configurations"): 6,162 of 8,640 LUT sites and 36 to 38 MHz against the
27 MHz needed, in the configuration the board uses (no PMP, iterative
multiplier, C, static prediction). The items below say what those figures
settled and what is still open. The core's own defaults (four PMP entries)
do not fit the board's rules; see "PMP size and timing".

- **Register file.** 32 x 32 flip-flop array with two combinational read
  ports. Settled: yosys maps it to Gowin distributed RAM, 32 `RAM16SDP4`
  cells that occupy 256 LUT sites (3% of the device). Nothing to gain from
  a block RAM, which would also need the reads moved a stage earlier.
- **Redirect path.** The branch target goes from the EX comparator straight
  to the instruction-bus address in the same cycle. It is the critical
  path of the board build (forwarding comparison, branch decision, flush,
  fetch restart: 26 to 28 ns), and 27 MHz leaves it 9 ns of slack. Left as
  it is.
- **Misaligned access hardware** is always present. If its LUT cost matters
  on the GW1NR-9 (M9) it can become a parameter, with trapping as the
  alternative; `rv32ui/ma_data` needs it on.
- **Bus-error path.** `dbus_rsp_err` in MEM redirects the fetch in the same
  cycle, so there is a combinational path from the data-bus response to the
  instruction-bus address. Register it if it shows up in timing.
- **PMP size and timing.** Four entries by default. The data check is in
  series with the EX address adder on the way to the data-bus request; if
  that path limits fmax on the GW1NR-9 (M9), the check can move to a
  registered address at the cost of a cycle per load/store, or the FPGA
  build can set `PMP_ENTRIES` to 0 until user mode (S0) needs it. Measured:
  four entries cost 1,043 LUT sites (7,205 instead of 6,162, less than 15%
  spare) and the build reaches only 23.7 MHz. The board build has no PMP.
  Before S0 the check has to get cheaper or move out of this path.
- **WFI** is a no-op (see "Traps and CSRs"). A WFI that gates the pipeline
  until an interrupt is pending would save power on the board; it needs an
  answer to `rv32mi/illegal` first.
- **Multiplier.** `MUL_FAST = 1` is the default because benchmarks want
  it. Measured: yosys maps the multiply onto one of the GW1NR-9's 36 x 36
  DSP blocks, the design becomes 210 LUT sites smaller than with the
  iterative multiplier, and it meets timing (32 MHz, one run). The board
  build still uses `MUL_FAST = 0` until the plain build has been seen
  working on hardware and the DSP block has a simulation model
  (`docs/FPGA.md`). `MUL_FAST = 0`
  is the fallback and is kept tested. The iterative path negates a 64-bit
  product combinationally; that adder could be shared if it shows in area.
- **Divider speed.** 34 cycles, or 18 or 10 for small dividends (see
  "Multiply and divide"). A full count of leading zeros would shorten the
  cases in between; nothing measured asks for it yet.
- **Branch prediction** is static for now (see "Branch prediction"). A
  return-address stack and a table of counters are measured there. The LUT
  budget is known now (28.7% spare, 8 block RAMs free) and would allow it;
  it is not built before the board has run the plain build and M10 has
  taken what video needs.
- **Prediction path.** Instruction-bus read data to instruction-bus address
  through expander, decoder and an adder, in one cycle. With yosys'
  default mapping (wide multiplexers) this was the critical path and
  missed 27 MHz; with `-nowidelut`, which the build uses, it is not among
  the longest.
- **Jumps to 32-bit instructions at 2 mod 4** lose an extra cycle (see
  "Compressed instructions"). The compiler is now told to align jump
  targets, which leaves compressed code 17 to 24% smaller and 1 to 2%
  slower than uncompressed code on Dhrystone and CoreMark. What remains is
  mostly returns to a 32-bit instruction behind a call.
- **Load-use.** One lost cycle when an instruction needs the result of the
  load in front of it: 6% of Dhrystone's cycles when it was measured
  (`PROGRESS.md`, 2026-12-06, third run). Removing it means forwarding
  data-bus read data into EX in the cycle it arrives, a path from the block
  RAM's output through the ALU to the next address. The timing report says
  the neighbouring path has 9 ns of slack at 27 MHz, and a block RAM's
  clock-to-output delay would have to fit into that; not tried, for the
  reason given under "Branch prediction".
- **Cost of C.** The two yosys mappings tried so far disagree about how
  many LUTs the C extension costs (about 130 or about 2,000; `PROGRESS.md`,
  2026-12-06, third run). Settled by place and route: 206 LUT sites (6,162
  with, 5,956 without). The board build keeps `RVC = 1`.
- **SC.W and AMO wait states.** One cycle each (see "Atomic instructions");
  forwarding the reservation or the read data would remove them. Not worth
  LUTs unless a workload shows it.
