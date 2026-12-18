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
there. *(That paragraph is the seventeenth run's. Since then: a data
cache, a store buffer, a model of a memory with a latency, and, in the
twenty-second run, the refill of whole lines; each has its section
below; in the twenty-fourth several refills at a time, a prefetcher
and a second-level cache; in the twenty-fifth a branch target buffer.)*
Nothing is known about its clock frequency, and it has not been
placed or routed for any FPGA.

## What it is

Up to four instructions a cycle are fetched, renamed and retired; in
between, instructions execute as their operands arrive.

| | |
|---|---|
| front end | `ooo_fetch.v`: an instruction cache read four words a cycle, a buffer of 16-bit parcels, up to four instructions cut from its head a cycle ("The front end" below). The translation of the fetch address and `rv32_decode` are the pipeline's, the decoder four times. Prediction at decode by `ooo_bpred.v`, a return stack and, where those know nothing, the pipeline's static rule ("Branch prediction") |
| rename | up to four a cycle ("Renaming several"): 32 registers onto 128 physical ones (`rat`, a free list that is a ring); an entry in the reorder buffer (`rob`, 64); for most instructions an entry in the issue queue (32, kept in order of age); the sizes are of the thirty-first run, "A larger window" |
| execute | out of the issue queue, the oldest ready entries of each kind: three ALUs, the first of which also does branches and jumps and takes the oldest of those that is ready; multiply and divide in `rv32_muldiv`, one at a time; loads and stores one a cycle: a load takes its word from an older store in the buffer, else from the data cache, else from the bus ("The data cache"); stores are written when they retire |
| retire | at the head of the reorder buffer, in order, up to four a cycle ("Retiring several"); the retire port (`rvfi_*`) one cycle later, as in the pipeline, and the other three in `wbx_*` |

Each width is a switch (`OOO_FETCH`, `OOO_DISPATCH_W`, `OOO_MORE_ALUS`,
`OOO_RETIRE_W`, as `VEXTRA="-D..."`), and so are the data cache
(`OOO_DCACHE`) and the reorder buffer's size (`OOO_ROB_BITS`); with the pipeline's fetch unit,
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
  `0x8xxx_xxxx`, the RAM of every design here. Until the twenty-seventh
  run such a load never went past an older store whose address was not
  known; now it may, and is made again if it was that store's ("Loads
  past stores"; `-DOOO_MDP=0`: as before). It still never goes past an
  AMO, an SC, or a store whose address is known and is not one plain
  word. If the youngest older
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

The undo is a loop over all 64 entries in one cycle. In hardware that is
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

**A fault that was here from the eighteenth run to the twenty-second.**
The cache is direct-mapped, so two addresses 16 KiB apart share a line.
If a read's answer for one of them took the line in the very cycle a
store changed a word the cache held of the other, at the same place in
the line, the line got the new address and its word there got the
store's data: the next load of that word of the new address was handed
the other address's store. Both statements in `ooo_dcache.v` were right
by themselves and nothing looked at the two together for this case
(for a write that *brings* a word the case was written out: `both`).
Now a write to a word whose line is going to another address in that
cycle leaves the cache alone (`w_gone`); memory has the write, as
always. It needs a load of one address and a store to its partner, to
the same word of the line, meeting in one cycle; no test had it, and
the official tests, the random programs, the benchmarks and the
operating system never showed it (whether they ever met it I do not
know). `rsort` showed it at once on a branch where lines are fetched
for stores ("Several refills at a
time", on `claude/wip-ooo-fills`), as a store to an address that was
not memory. `tests/directed/ooo_refill.S`, part H, makes it happen on
the core as it is here (60 cases; without the fix the first fails
with the SoC's memory and no wait states: the load is handed
`0x00008d18`, the store's data, where memory has `0x4e004104`), and
the injected bug `d_evicted_write_lands` is the old behaviour. **Every
figure of this core from the eighteenth run on was measured with this
fault in it.** The benchmarks verify their results, so no figure rests
on a wrong computation that was noticed; I cannot say more than that.

Nothing else writes the memory this region is: in the SoC, RAM at
`0x8000_0000` is written through the core's data bus and by nothing
else (the GPU and the video device have the framebuffer, which is not
RAM; the disk is a device). A system with a second writer of RAM (a
second core: X5) needs more than this.

**What it is not, yet.** *(Since the twenty-second run a load that
misses brings the rest of its line: "The refill of a line", below. What
this paragraph said of `memcpy` and `vvadd` was true until then.)* A
store to a line the cache has nothing of still fetches nothing, and
waits at the head for the answer to its write. And a hit in the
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

*(Written in the eighteenth run, merged in the nineteenth.)*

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

### The store buffer

*(Written in the nineteenth run, merged in the twenty-first.)*

Until now every store was written to the bus before it retired and
waited at the head of the reorder buffer for the answer to its write;
with a memory that answers late that was most of what the core did
("A memory with a latency"). Now a store that is known (one word,
translated, permitted) and whose line the data cache has words of
retires into a buffer of `OOO_SB` (8) entries at once and is written to
the bus afterwards, oldest first, one whenever the bus takes a request,
without waiting for the answers of those before it (`-DOOO_SB=0`: no
buffer, as before).

- Why only lines the cache has: a word of the line being there says the
  address is memory that has answered before. A write to it will not be
  refused later, when there is no instruction left to take the trap.
  Stores to devices, over two words, or to memory not read or written
  before go the old way.
- The data cache is written as the store goes into the buffer, so
  loads behind it find it there; the write is not made a second time
  when the bus accepts it.
- While the buffer holds anything, nothing else of the core's goes on
  the data bus: every other access finds memory as the retired stores
  left it. A read already under way when a store to its word goes into
  the buffer is older than the store, and its answer is not kept in the
  cache.
- FENCE.I waits for the buffer to drain: what is fetched after it must
  find every store before it in memory.

The testbench's rule for stores is turned round for these
(`tb/tb_top.v`): a store that retired into the buffer must be followed
on the bus by exactly its write (address, data, byte lanes), in order,
before any other request. `tests/directed/ooo_store_buffer.S`: a load
over two words right behind a store; twenty-four stores one behind the
other (more than the buffer holds) read back from memory; two stores to
the same bytes read back at once, later and from memory; a store of a
byte and a load of it, or of the byte beside it, from the bus around
the moment the store goes into the buffer; the instruction behind a
FENCE.I written by a store in front of it with six more in front of
that. Some of its cases meet their moment only on some bus timings, so
it counts with wait states and at latency 3 as well.
13 injected bugs (`sb_*`; "Injected bugs" says what the
runner made of them).

What it gains: "X4: the plan and what each step gained". On the ideal
memory next to nothing; at four cycles of latency Dhrystone 401.6 to
343.8 cycles a run.

### A memory with a latency

*(Nineteenth run.)* Every figure of this core before this run was
measured with the SoC's memory as it is: it answers in the cycle after
a request. `rtl_ooo/ooo_memlat.v` is a model of a slower one. It stands
inside the core's module, between each of the two buses and the logic
that reads their answers, and hands every answer on `MEM_LAT` cycles
after the bus gave it (`-DOOO_MEM_LAT=n`; 0, the default, is wires). So
with `MEM_LAT` = 3 the memory answers four cycles after a request, on
the instruction bus and on the data bus alike, for reads and writes.
**Since the store buffer (twenty-first run) the model is a line of
registers: it takes a request a cycle and hands each answer on
`MEM_LAT` cycles late, in order.** So it models a memory with a
latency and no limit on how many requests are under way; only the
store buffer's writes use that (everything else of the core's waits
for its answer before the next request). A memory that takes one
request at a time would cost the store buffer its gain; a real one is
somewhere between, and the caches' refill, when it exists, should be
held to something stated. It
is not part of the core and is inside it only because the SoC's files
are what the board designs are built from and must not change for this
core. Devices answer later too, which changes nothing they do.

What it was not until the twenty-second run: a line of words was
fetched one request at a time, each paying the whole latency; a real
memory gives the rest of a line right behind its first word. Both
caches now ask for a line's words one behind the other ("The refill of
a line", next).

What checks it. That the model takes exactly the cycles it says is
nothing a program can show, so it has a test of its own
(`tb/tb_memlat.v`, on both simulators, in `make ooo-memlat`: 300 answers
at each of the latencies 0, 1, 2, 3 and 29). That the core's buses go
through the model is checked by the testbench on every run of a build
with a latency: no request may follow an answer sooner than the latency
allows. `make ooo-memlat` then takes the core with `MEM_LAT` = 3 through
the official tests on both simulators and the directed and random tests
with and without wait states; `make ooo-bench` measures the benchmarks
at 3 against budgets of their own (`ooo-lat3` in
`tests/perf_budget.txt`). Six injected bugs (`ml_`): tried by hand, the
four inside the model fail its own test and the two that take a bus
past the model fail the official tests (17 and 78 of 78) by the
testbench's rule; none has been through the runner yet.

`make ooo-bench-lat LAT=n` (not in the gate) measures at any latency.
What the core did in the nineteenth run: at 3 Dhrystone took 401.6
cycles a run against 235.8, at 29 it took 2,144; most of that was
stores, each written to the bus before it retired and waiting for the
answer, and a jump the fetch unit asked the bus for every time
("The front end"). What it does now is in "Figures": Dhrystone and
CoreMark, which run for long in little memory, hardly notice the
latency once the caches are warm; the small benchmarks, which run once
over memory nothing has touched, pay for every word.

### The refill of a line

*(Twenty-second run.)* Until now a miss in either cache cost a request
and the whole latency of the memory for every word: `memcpy` took
139,783 cycles with a memory answering after thirty cycles against
10,575 on the ideal one. The memory model has taken a request a cycle
since the store buffer; now both caches use that.

**The data cache** (`OOO_DC_REFILL`, 1; 0: as before). A speculative
read that misses, and is offered to the bus while no refill is going
on, starts one: the words of its line (eight words, 32 bytes, aligned)
that the cache does not have are asked for behind it, in order from
the word after the one that missed and round. These are reads nobody
waits for. One goes to the bus whenever the bus takes a request and
nothing else wants it (the order: the store buffer's writes, the head
of the reorder buffer, the page-table walker, a load's own read, then
the refill), and unlike those, without waiting for the answer of the
request before. The answers come in the order of the requests; the
queue that says whose each answer is (`oq_*`) now knows a refill's and
which word of the line it is for. One line at a time: a miss while a
refill is going on fetches its own word only, as before.

A load whose word is on its way with a refill waits for it and does
not ask a second time (`rf_coming`).

What keeps the cache right is the rule it already had, made to cover
answers that are several cycles away: **an answer is kept only if no
write to its word has been seen since the refill began** (`rf_keep`: a
bit a word, cleared by every write the cache is told of, the store
buffer's as they go in and the head's as the bus accepts them, also in
the cycle the refill begins). Such a read may have been taken by the
memory before the write, and its answer would then be the old word.
The word is simply not refilled; nothing waits for it. A read that
memory refuses puts nothing in the cache. A write that memory refuses
empties the cache, as before, and gives up everything a refill has on
its way.

Two things this does that a load's own read did not:

- It reads words no instruction asked for. They are words of the line
  of a load that was translated and permitted, in the region where
  reading has no side effect (`SPEC_BASE`/`SPEC_MASK`); a line never
  leaves that region. The testbench treats them as the speculative
  reads they are (`dut.dbus_req_spec`): they must be reads of RAM.
- It may read a word that PMP or the page tables would not let the
  running program read (a line can lie across the end of a PMP region;
  not across a page). The word is then in the cache under its physical
  address, and nothing can load it from there without being translated
  and permitted first, as every load is before it looks in the cache.
  No test here has a PMP region that ends inside a line with a load on
  the allowed side; this rests on the argument.

**The fetch unit** (`OOO_IC_PIPE`, 1; 0: as before). It already asked
for the rest of a line at a miss, one request at a time. Now the
requests follow each other without waiting for the answers: up to
seven under way (`pq_*` in `ooo_fetch.v`), each only with room in the
buffer for its answer and for those before it. When the unit is sent
elsewhere, every request under way is given up for the buffer
(`pq_kill`). If it was a predicted jump that sent it, the answers still
go into the cache: they are words of that address in that mode. If it
was a flush, or the cache was emptied meanwhile, they do not
(`pq_drop`): what may be fetched may have changed. Two things in the
core's own part of the path had assumed one request: PMP judges an
answer by its physical word, which is now the oldest of a queue of
them, and a fetch that fails in translation, which is answered without
the bus in the next cycle, now waits until no real answer is on its
way that it would overtake.

**The bus itself still has one request at a time** (bus rule 3; the
testbench checks it on both buses): a request is not offered before
the last one was answered there. With the SoC's memory that is a
request a cycle. What is under way together is under way in the memory
model, between the bus and the core: this is a statement about the
memory being modelled (one that takes a new request every cycle and
answers each after its latency), not a change to the bus of this
project.

**What it gained** (cycles; `make ooo-bench`, `make ooo-bench-lat
LAT=9`, `LAT=29`; each column a tree of this run, the first the
twenty-first run's):

| | the memory answers after | before | + the data cache's refill | + the fetch unit's requests together |
|---|---|---|---|---|
| Dhrystone, a run | 1 cycle | 176.8 | 176.8 | 176.8 |
| | 4 | 178.5 | 178.5 | 177.0 |
| | 10 | 182.2 | 182.1 | 177.7 |
| | 30 | 194.4 | 193.9 | 180.3 |
| CoreMark, an iteration | 1 cycle | 175,725 | 175,725 | 175,725 |
| | 30 | 176,085 | 176,085 | 175,825 |
| `memcpy` | 1 cycle | 10,575 | 9,577 | 9,577 |
| | 4 | 21,691 | 10,715 | 10,604 |
| | 10 | 48,943 | 15,508 | 15,165 |
| | 30 | 139,783 | 36,468 | 35,385 |
| `vvadd` | 1 cycle | 1,277 | 1,049 | 1,049 |
| | 4 | 3,206 | 1,299 | 1,249 |
| | 10 | 7,148 | 2,125 | 1,979 |
| | 30 | 20,288 | 5,485 | 5,019 |
| `rsort` | 1 cycle | 68,065 | 66,281 | 66,281 |
| | 30 | 235,840 | 113,049 | 109,090 |
| `median` | 1 cycle | 2,721 | 2,508 | 2,508 |
| | 30 | 17,142 | 6,305 | 5,050 |
| `towers` | 1 cycle | 2,844 | 2,844 | 2,844 |
| | 30 | 10,295 | 10,295 | 4,593 |
| `qsort` | 1 cycle | 71,788 | 72,091 | 72,091 |
| | 30 | 138,033 | 84,560 | 81,877 |

Both kept. One figure is worse: `qsort` on the ideal memory, by 0.4%
(a load that waits for a word on its way with a refill gets it a cycle
or two later than it would have had it by asking itself; I did not
look further). With the fetch unit's change nothing moves on the ideal
memory: there the bus answers in the next cycle anyway.

**What is still wrong**, by the same table: `memcpy` at thirty cycles
is 3.7 times what it is on the ideal memory. A line costs the whole
latency once, when its first word is asked for, and nothing asks
before a load is there to miss (no prefetcher); there is one refill at
a time, so a miss in a second line while the first is on its way
fetches one word; and a store to a line the cache has nothing of
fetches nothing and waits at the head of the reorder buffer for its
write to be answered, once for every line `memcpy` writes. "X4: the
plan" has these next.

**Tests.** `tests/directed/ooo_refill.S`: a store to each word of a
line behind the load that starts the line's refill, at eight distances
from it (whole words, which the cache takes at once, and bytes, which
it does not); a store in front of the load that retires around the
cycle the refill begins; lines of which a word was stored to before;
and a line where no memory is, where every load must trap, also of a
word a refill asked for. 232 lines, none touched before; whether a
case meets its moment depends on when the bus answers, so the test
counts with wait states and at latency 3 as well. Eight injected bugs
for the data cache's refill (`rf_*`) and eight for the fetch unit's
requests (`fp_*`, two of them in the supervisor build's part);
"Injected bugs" says what became of them.

### Several refills at a time

*(Twenty-second run; its injected bugs run in the twenty-fourth: "The
prefetcher", below.)*

Three things on top of "The refill of a line", which fetched one line
at a time and only behind a load's own read:

- **Up to four lines at a time** (`OOO_DC_FILLS`, 4; 1: as before). A
  line being fetched has a fill buffer (`rf_*[0..3]`: its address, the
  words still to ask for, the words still to come); every answer in the
  queue says which buffer it is for. The buffer that asks next is one
  that has asked for nothing yet (somebody waits for its first word),
  else one begun for a load, and one begun for a store last.
- **A load that misses while another load's read is on the bus** no
  longer waits for the bus: if a buffer is free its whole line is
  fetched, its own word first. Such a load, and every load whose word
  is on its way, is **set aside in the issue queue** (`q_pk`) and does
  not hold the memory port against the loads and stores behind it; all
  that are set aside look again whenever an answer of a refill arrives
  or a write gives a word up. (Before, a load that could not go kept
  the port: nothing behind it reached the cache or the bus.)
- **A store's line is fetched when its address is known**
  (`OOO_DC_STFILL`; the whole line with 1, which is what this
  paragraph describes; since the thirty-first run the default is 2,
  the store's own word only: "A larger window"), if the cache has
  nothing of the line: by the
  time the store retires a word of the line is there, which is what
  lets it go into the store buffer instead of waiting at the head for
  its write to be answered. A store at the head whose line is on its
  way waits for the first word of it (`h_rf_wait`). The reads of such a
  line come last on the bus and the stores, as they retire, take the
  words they write off the list: with the other order `memcpy` on the
  ideal memory went from 9,577 cycles to 12,068, the bus carrying eight
  reads a line of words about to be overwritten.

Figures (cycles; the first column is the tree with "The refill of a
line", the second this branch):

| | the memory answers after | one refill at a time | several, and a store's line |
|---|---|---|---|
| Dhrystone, a run | 1 cycle | 176.8 | 176.8 |
| | 30 | 180.3 | 180.2 |
| `memcpy` | 1 cycle | 9,577 | 9,573 |
| | 30 | 35,385 | 24,942 |
| `vvadd` | 1 cycle | 1,049 | 1,014 |
| | 30 | 5,019 | 2,770 |
| `rsort` | 1 cycle | 66,281 | 66,488 |
| | 30 | 109,090 | 97,416 |
| `qsort` | 1 cycle | 72,091 | 72,157 |
| | 30 | 81,877 | 80,205 |
| `median` | 30 | 5,050 | 5,012 |
| `spmv` | 30 | 559,655 | 552,832 |

`rsort` and `qsort` are a little worse on the ideal memory (0.3% and
0.1%); not looked into. `memcpy` at thirty cycles is now what one would
expect of a core that starts fetching a line only when a load or store
first touches it: about 500 pairs of lines, thirty cycles each. A
prefetcher is what is missing there.

Tests: `tests/directed/ooo_refill.S`, parts E to G (misses in six lines
one behind the other with stores into them; stores of words, bytes and
halves to lines nothing has touched, behind a divide and not, and to a
line where no memory is; a load on a mispredicted path whose line the
right path stores into). Ten injected bugs (`fl_*`): 8 caught, 2 survive ("The prefetcher").

**Eight buffers, tried and not kept as the default** *(thirty-fourth
run, 2026-12-13; on the branch `claude/wip-ooo-fill8`, not merged and
not through the gate).* With the window of 64 ("A larger window") four
buffers looked few. The branch widens the buffers' masks and indices so
that `OOO_DC_FILLS` may be up to 8 (the default is still 4; it
lints at 1, 4 and 8, and the six injected bugs whose text it changes
are rewritten and apply). Cycles with 4, 6 and 8 buffers, every answer
of the memory that many cycles later (`sim-soc` built with
`-DOOO_MEM_LAT=<n> -DOOO_DC_FILLS=<n>`, `scripts/bench.py --sim-dir`):

| | next cycle: 4 | 6 | 8 | after 3: 4 | 8 | after 9: 4 | 6 | 8 | after 29: 4 | 6 | 8 |
|---|---|---|---|---|---|---|---|---|---|---|---|
| `memcpy` | 8,648 | 8,591 | 8,594 | 8,735 | 8,637 | 9,114 | 8,706 | 8,721 | 18,753 | 18,353 | 18,101 |
| `vvadd` | 972 | 989 | 986 | 989 | 993 | 1,075 | 1,041 | 1,049 | 2,195 | 2,157 | 2,132 |
| `rsort` | 48,183 | 48,276 | 48,273 | 48,844 | 48,887 | 51,284 | 51,512 | 51,178 | 81,940 | 82,182 | 82,033 |
| `qsort` | 66,950 | 66,950 | 66,950 | 67,053 | 67,053 | 67,371 | 67,371 | 67,371 | 69,283 | 69,164 | 69,164 |

Dhrystone, CoreMark (one cycle in 127,616 at 29) and the seven other
small benchmarks are the same with 4 and with 8 at all four memories.
So eight buffers gain 3 to 4% of `memcpy` and 2 to 3% of `vvadd` on a
slow memory, 1% of `memcpy` on a fast one, and cost `vvadd` 1.4% (14
cycles) and `rsort` 0.2% on a fast one: a trade, not an improvement
everywhere, and the programs the README's headline figures come from do
not move. The default stays 4. Six is no better than eight. The
branch stays as it is, a closed experiment: not gated, not merged.

### The prefetcher

*(Twenty-second run, on a branch and without tests; its tests, injected
bugs and figures are the twenty-fourth run's. `OOO_DC_PF`, 1; 0: none.)*

A stride prefetcher at the memory port. A table of sixteen entries, by
the address of the instruction (bits 4:1, the next ten as a tag), holds
where that instruction's last access was, the step from the one before
and how often the step has repeated (counted to three). An access that
makes the same step again, for the second time at least, has the line
**sixteen steps ahead** (`OOO_DC_PF_SHIFT`, 4) fetched, if

- the address ahead is in the same page as the access. It is a virtual
  address that nothing has translated; the line fetched is the one at
  its place in the *physical* page of the access. Nothing is ever
  fetched from another page, so a prefetch cannot read where no memory
  is or where a device is, if the access itself did not;
- the cache has nothing of that line and it is not on its way;
- two fill buffers are free: one is always left for a load that misses.

What it starts is an ordinary refill ("Several refills at a time") that
nobody waits for: its reads come last on the bus, behind the store
buffer's writes, the reads somebody waits for and the lines begun for
loads; a load that then wants a word of it is set aside as for any line
on its way, and the buffer is moved up in the order. Stores train it as
loads do (a walk of stores has one word of the line ahead fetched: that
shows the line is memory, which is what lets the store go into the
store buffer when it retires). Only accesses of one word to plain
memory train it; an access that waits at the port is seen every cycle
and counted once.

How far ahead (twenty-fourth run; `-DOOO_DC_PF_SHIFT=3` to `6`, cycles;
sixteen steps is what the twenty-second run chose and what is built):

| steps ahead | `memcpy`, memory after 1 cycle | `vvadd` | `rsort` | `qsort` | `memcpy`, after 30 cycles | `vvadd` | `rsort` | `qsort` | `median` |
|---|---|---|---|---|---|---|---|---|---|
| 8 | 8,938 | 1,053 | 66,238 | 71,438 | 20,499 | 2,342 | 93,085 | 75,156 | 3,493 |
| 16 | 8,907 | 1,065 | 66,497 | 71,460 | 21,383 | 2,327 | 94,613 | 73,940 | 3,466 |
| 32 | 9,584 | 1,042 | 66,627 | 71,473 | 21,266 | 2,546 | 95,826 | 74,047 | 3,515 |
| 64 | 10,039 | 1,046 | 66,662 | 71,537 | 21,993 | 2,532 | 96,474 | 74,673 | 3,666 |

No distance is better everywhere: eight steps are a little better for
`memcpy` and `rsort` at thirty cycles and worse for `qsort`; 32 and
64 are worse on the ideal memory. Sixteen is kept. What the table does
say is that the distance is not what holds `memcpy` at thirty cycles
(21,383 cycles against 8,907 on the ideal memory): not looked into
further. A table by more address bits, or more entries, was not tried.

Figures (`make ooo-bench` for the first two columns of each kind, `make
ooo-bench-lat LAT=9` and `LAT=29` for the others; simulation, cycles;
the memory model as before, no second level). "Before" is the tree
with one refill at a time and no prefetcher ("The refill of a line");
"now" has several refills, a store's line fetched, and the prefetcher:

| the memory answers after | Dhrystone, cycles a run | DMIPS/MHz | CoreMark, cycles an iteration | per MHz |
|---|---|---|---|---|
| 1 cycle (the SoC's memory) | 176.8 | 3.220 | 175,725 | 5.691 |
| 4 cycles | 177.0 | 3.216 | 175,729 | 5.691 |
| 10 cycles | 177.7 | 3.203 | 175,741 | 5.690 |
| 30 cycles | 180.2 | 3.158 | 175,825 | 5.687 |

| cycles, the memory answering after | 1 cycle, before | now | 4, before | now | 10, before | now | 30, before | now | 30, now without the prefetcher |
|---|---|---|---|---|---|---|---|---|---|
| `median` | 2,508 | 2,484 | 2,664 | 2,512 | 3,037 | 2,590 | 5,050 | 3,466 | 5,012 |
| `multiply` | 8,223 | 8,204 | 8,271 | 8,225 | 8,386 | 8,259 | 9,235 | 8,478 | 9,207 |
| `qsort` | 72,091 | 71,460 | 72,938 | 71,555 | 74,812 | 71,845 | 81,877 | 73,940 | 80,205 |
| `rsort` | 66,281 | 66,497 | 69,152 | 67,715 | 76,755 | 71,685 | 109,090 | 94,613 | 97,479 |
| `towers` | 2,844 | 2,844 | 2,946 | 2,946 | 3,257 | 3,257 | 4,593 | 4,594 | 4,594 |
| `vvadd` | 1,049 | 1,065 | 1,249 | 1,097 | 1,979 | 1,189 | 5,019 | 2,327 | 2,770 |
| `memcpy` | 9,577 | 8,907 | 10,604 | 8,939 | 15,165 | 9,703 | 35,385 | 21,383 | 25,602 |
| `spmv` | 507,652 | 507,635 | 512,996 | 511,619 | 522,468 | 520,405 | 559,655 | 552,870 | 552,870 |
| `calls` | 173,183 | 173,183 | 173,205 | 173,205 | 173,299 | 173,299 | 173,762 | 173,756 | 173,756 |
| `returns` | 165,824 | 165,822 | 165,852 | 165,847 | 165,921 | 165,922 | 166,210 | 166,213 | 166,213 |

The last column is this tree with `-DOOO_DC_PF=0`. **Two figures are
worse than before on the ideal memory**: `vvadd` (1,049 to 1,065) and
`rsort` (66,281 to 66,497); both stay inside their budgets, which were
not raised. And without the prefetcher this tree is slower at `memcpy`
on the ideal memory than the tree before it (12,068 cycles against
9,577): the order in which the fill buffers ask was changed with the
prefetcher (a buffer somebody waits for asks first), and that order
without the prefetcher's lines is the slow one "Several refills at a
time" describes. The budgets (`tests/perf_budget.txt`) are lowered to
these figures + 2% where the core got faster.

Tests: `tests/directed/ooo_prefetch.S` (walks of loads, of stores and
of copies in steps of 1 to 1024 bytes, up and down; walks with a store
in every round to the line 15, 16 or 17 steps ahead, in front of the
load and behind it; down to the first word of memory; steps that
change, and two instructions sharing an entry) and
`tests/directed/smode_prefetch.S` (machine mode with MPRV over eight
virtual pages that are eight physical pages in another order). Three
injected bugs (`pf_never`, `pf_loads_one_word`, `s_pf_virtual_page`):
through the runner in the twenty-fourth run (beside the gate, on the
tree before the two tests were shortened to fit the directed tests'
100,000 cycles) the ten `fl_*` and `pf_never`: 9 caught (2 by directed
tests, 2 with wait states, 1 by the random programs, 4 by the budgets,
`pf_never` among them), **2 survive: `fl_no_store_fill` and
`fl_store_does_not_wait`**. With the prefetcher there, a core that
fetches no line for a store is *faster* on the SoC's memory (`memcpy`
8,907 to 8,743, `vvadd` 1,065 to 996, `rsort` 66,497 to 66,198) and
mixed at thirty cycles (`memcpy` 21,383 to 20,547, `rsort` 94,613 to
98,049, `median` 3,466 to 3,514): no budget without a latency of
thirty can see a loss. The budgets at thirty cycles behind the second
level (`ooo-l2`, `rsort` + 0.5%) should; **not tried through the
runner**, and whether `OOO_DC_STFILL` stays on is open.
`s_pf_virtual_page` by hand: `smode_prefetch` fails with it (a read
marked speculative at `0x00400bc0`). `pf_loads_one_word`: not run.

Two things that look like bugs and are not, so that nobody injects
them: leaving out the test of the page while the line is still put
together from the access's physical page fetches a line of that same
page that nobody asked for (time, not correctness); and leaving the
word a store writes in the cycle the prefetch begins in the list of
words to fetch changes nothing, because a store that goes into the
store buffer needs a word of its line in the cache or on its way, and
the prefetcher starts on neither kind of line, while a store that goes
to the bus is there before the refill's reads.

### The second level

*(Twenty-fourth run. `OOO_L2`, **0 by default: none**; 1: there.
`OOO_L2_BITS`, 13: 2^13 lines of 32 bytes, 256 KiB. `OOO_L2_LAT`, 3: a
read answered from it is answered four cycles after the request.
`rtl_ooo/ooo_l2.v`, `rtl_ooo/ooo_l2_side.v`.)*

One cache behind both first-level caches, between the core's two sides
and the memory model: direct-mapped, lines of eight words, a valid bit
a word, by physical word, like the data cache and sixteen times its
size. It holds real copies of words: **a read answered from it never
reaches the bus.**

- **What is answered from it:** a read the core may make ahead of
  retirement and whose word is there: a fetch from plain memory, a
  speculative load's read, a read of a refill (the prefetcher's
  included). Everything else goes to the bus as it always did: every
  write (the second level is written through, as the first is), the
  retiring instruction's own reads, the page table walker's, whatever
  is not plain memory. So the testbench's rules hold unchanged and it
  was not touched: every write and every read not marked speculative is
  still held to retirement, and what the memory model hands on
  (`dut.il_rsp_*`, `dut.dl_rsp_*`) is still compared with the bus's
  answers, cycle for cycle. What the core's two sides are given are now
  `ia_rsp_*` and `da_rsp_*`: the second level's, or with none the
  model's.
- **What keeps it right** (a word that is there equals memory's): a
  word comes in only from memory's answer to a read (any read of plain
  memory, from either side); every write the bus accepts changes the
  word there, if it is there, in the cycle it is accepted; and an
  answer that is on its way while a write to its word is accepted (or
  that was asked for, or arrives, in the cycle of such a write) is
  handed to whoever asked and not kept. Stores do not bring words in.
  One cache for both sides means a store to code is in it like any
  other: nothing is flushed at FENCE.I.
- **Order.** Each side is answered in the order of its requests,
  whichever of them went to memory (the core knows whose an answer is
  by counting): an answer from the second level waits behind an older
  one from memory. Sixteen requests a side can be under way, which is
  what the core's own queues allow.
- **A request the bus was offered and did not accept stays on the
  bus**, whatever has arrived meanwhile (bus rule 5). *Nothing tests
  this*: it needs a second read of a word to be under way while the
  first waits at the bus, which the core does not do; it is there
  because the rule is.
- **After a reset** the valid bits are cleared a line a cycle (8,192
  cycles); until then nothing is answered from it or kept.
- **The lookup is answered in the cycle of the request**, as the first
  level's is, from a memory of 65,536 words read without a clock. That
  is the model's honesty and not a circuit's: what a hit costs is
  `OOO_L2_LAT`, a number chosen, and a real second level would spend
  those cycles on the lookup. (`tb/tb_l2.v` checks that a hit is
  answered exactly `OOO_L2_LAT` + 1 cycles after its request.)

**It is off by default** because on the SoC's memory, which answers in
the next cycle, a level that takes four could only lose; every figure
quoted without "second level" is without it.

Figures (`make ooo-bench-lat LAT=9`, `LAT=29`, the same with `L2=1`,
and with `-DOOO_L2_LAT=0` by hand; simulation, cycles of the measured
region; the tree with the prefetcher):

| | memory after 10 cycles, no second level | with it (4 cycles) | memory after 30 cycles, no second level | with it (4 cycles) | with it, answering after 1 cycle |
|---|---|---|---|---|---|
| Dhrystone (500 runs) | 88,847 | 88,837 | 90,115 | 90,085 | 90,082 |
| CoreMark (100 iterations) | 17,574,061 | 17,573,966 | 17,582,503 | 17,581,876 | 17,581,857 |
| `median` | 2,590 | 2,590 | 3,466 | 3,466 | 3,466 |
| `multiply` | 8,259 | 8,259 | 8,478 | 8,478 | 8,478 |
| `qsort` | 71,845 | 71,827 | 73,940 | 73,917 | 73,916 |
| `rsort` | 71,685 | 71,425 | 94,613 | 92,534 | 92,501 |
| `towers` | 3,257 | 3,257 | 4,594 | 4,594 | 4,594 |
| `vvadd` | 1,189 | 1,189 | 2,327 | 2,327 | 2,327 |
| `memcpy` | 9,703 | 9,703 | 21,383 | 21,383 | 21,383 |
| `spmv` | 520,405 | 519,449 | 552,870 | 549,291 | 549,267 |
| `calls` | 173,299 | 173,299 | 173,756 | 173,756 | 173,756 |
| `returns` | 165,922 | 165,922 | 166,213 | 166,213 | 166,213 |

**It gains almost nothing here**: `rsort` 2.2% at thirty cycles,
`spmv` 0.6%, the rest nothing or a few cycles; and a second level that
answered in one cycle instead of four would gain nothing more. These
programs run once over memory nothing has touched: what they wait for
is the first read of each line, which no cache has. Dhrystone and
CoreMark live inside the first level. A second level pays where a
program comes back to more than 16 KiB of something. **The operating
system's 21 kernel tests, memory answering after thirty cycles:
32,478,122 clock cycles without the second level, 25,288,451 with it
(22% fewer).** (`make OOO=1 BUILD=build/x OS_VEXTRA="-GSUPERVISOR=1
-GPMP_ENTRIES=4 -GRAM_WORDS=1048576 -GRAM_AW=20 -DOOO_MEM_LAT=29
-DOOO_L2=1" ref os-verilator`, and the same without `-DOOO_L2=1`.)
**One figure of that same run is worse with it and I do not know why:
the short "smoke" boot that follows takes 527,481 cycles with the
second level and 442,936 without.** A read answered from the second
level is never later than memory's answer would have been, so the
cause is somewhere else (the kernel waiting for a timer tick that then
falls differently is a guess, not something I checked). Not looked
into; it should be before anyone quotes the second level as a gain for
short programs.

Kept, switched off: the roadmap asks for it, every check passes with
it, nothing is slower with it at thirty cycles, and it is the level a
larger program needs. **The row the owner ruled on (main memory at
thirty cycles behind the caches) is the fourth column**, and it is
measured.

Tests: `tb/tb_l2.v` (`make ooo-l2`, in `make ooo`): the cache by
itself, eight lines, between two sides asking at random for a handful
of words and a memory with a latency and wait states; every answer
checked for its order, its word (against the memory's content when the
request was accepted), its error bit and its cycle; 20,000 requests a
side at each of six pairs of latencies, on both simulators. Then the
core with it (memory after ten cycles): the official tests on both
simulators, the directed and random tests with and without wait
states, and the supervisor build the same way. The benchmarks at
thirty cycles with it are in `make ooo-bench` with budgets of their
own (`ooo-l2`). Eleven injected bugs (`l2_*`): with each of the ten in
the cache's own files `tb/tb_l2.v` fails (tried one by one with a
script that applies the fragment and runs the testbench on Icarus; not
through the runner); `l2_core_never_asks`, in the core, has not been
tried.

Three things that look like bugs and are not: a line that both sides'
answers, or an answer and a write, change in one cycle (the code lets
only the first of them change it; without that the later statement
wins and the result is still right, as far as I can see, but I did not
want to depend on the order of statements again: "The data cache");
keeping the answer to a read of what is not plain memory (nothing ever
looks such a word up); and `i_again`/`!held` above.

## Branch prediction

Roadmap X4's first step (sixteenth run). Predictions are made where the
pipeline makes its static one: at decode, by telling the fetch unit to
continue elsewhere (`redirect`). So a jump predicted taken still costs
the rest of its group, unless the fetch unit had gone to the target
before by its branch target buffer (twenty-fifth run; "The branch target
buffer", below).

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

Since the twenty-fifth run there is a branch target buffer in this
unit; "The branch target buffer", below. Without it (`OOO_BTB=0`) a jump
predicted taken costs the words fetched behind it, as in the pipeline.

**A word out of which a jump is taken in the cycle it arrives**
(twentieth run, merged in the twenty-first). A redirection drops the
answer to the request on the bus. But when the word that arrives is
itself the jump that redirects (the first word fetched at another
jump's target, decoded and predicted in the cycle it comes), the
redirect came with it and the word was not written to the cache
either: such a jump was asked of the bus every time it ran. Dhrystone
has one in its loop: 235.8 to 186.8 cycles a run on the ideal memory,
343.8 to 188.5 at four cycles of latency. Now the word is kept.
Injected bug `f_jump_word_not_kept` (the old behaviour) changes no
result and fails ten budgets.

## The branch target buffer

Roadmap X4 (twenty-fifth run). `OOO_BTB` (1 by default; 0: none, and the
core is cycle for cycle the core before it: measured, the same counts
on every benchmark), `OOO_BTB_BITS` (10: 1,024 entries).

**What it is for.** Predictions are still made at decode, and a
prediction at decode already sends the fetch unit to the target in the
cycle the jump is renamed, so that the target's instructions come in
the next cycle: a jump predicted taken never cost an empty cycle here.
What it cost is the rest of its group: nothing could be renamed behind
it in the same cycle, because what the fetch unit had behind it was the
code behind the jump, not the target's ("Where the cycles go now"
below: a group ended behind a jump predicted taken in 14% of CoreMark's
cycles). With the buffer the fetch unit's lookups go on at the target
*before* the jump is decoded, the target's instructions stand behind
the jump in the unit's buffer of parcels, and the group goes on through
the jump.

**The buffer** (`rtl_ooo/ooo_fetch.v`). One entry for each word of code,
found by the word's address (four memories by the two low bits of the
word address, so that the up to four words of a lookup are one read of
each; they are read with the instruction cache, with the registered
address). An entry says: in this half of the word an instruction ends
behind which the fetch goes to this target; a tag (the rest of the word
address and the privilege mode); and a two-bit counter (flip-flops). A
lookup that finds such an entry among the words it brings keeps the
parcels up to that one, marks the last, and the next lookup is at the
target, in the same cycle (no cycle is lost between the two). The
targets of marked parcels wait in a queue of four beside the buffer of
parcels; with four waiting the unit follows no more. Words that come
from the bus (a miss in the instruction cache) are not looked up in
the buffer.

**It is a hint and nothing else.** With every instruction the unit
hands over it says whether it went elsewhere behind it and where
(`out_jmp`, `out_tgt`). The core compares that with where the fetch
*should* be behind the instruction: the prediction made at decode for
the group's branch or jump, as before, and straight on for everything
else (`s_exp`). If they differ, the group ends there and the fetch unit
is redirected, exactly as it is behind a jump predicted taken that it
did not follow. So `r_pnpc`, the address the fetch went to behind an
instruction, which is what a wrong guess is found by when the
instruction executes, is what it was before the buffer existed, and
nothing behind decode knows of the buffer. A wrong entry (another
branch in the same word, a branch that is not taken this time, a return
to another caller, code run from another alignment) costs a redirect at
decode and no more.

One case the core cannot see: the buffer says an instruction ends in a
parcel that is in fact the first half of an instruction of two (the
same bytes run from two alignments; the cache is emptied when code is
written and FENCE.I executed, and the buffer with it, `ic_clear`, so
old code cannot do this). The second half is then not behind it. The
unit does not hand such an instruction over; when it is the oldest, the
unit starts again at it with a lookup that does not ask the buffer
(`miscut`, `f2_nobtb`).

**Learning.** The core tells the unit about every branch or jump it
renames and about every instruction behind which the unit went
somewhere it should not have (`bt_u`): "the fetch should go to this
target here" counts the entry's counter up (and writes the target; a
counter at zero starts at two), "straight on" counts it down. An entry
is followed from two up. Without the counter (an entry dropped at the
first "straight on") a branch that is sometimes not taken costs a
redirect each time it is and another to learn it again: Dhrystone 177.8
cycles a run instead of 176.8. The direction predictor is not asked in
the fetch unit; the counter is all the buffer knows of direction, and
TAGE at decode overrules it.

**The group behind a followed jump** (`rv32_core.v`, `grp[].open`). A
slot behind which the fetch unit went where the instruction is expected
to go does not end the group. There is still one prediction a cycle:
the group ends before a second branch or jump. The return stack's top
kept with each instruction (`r_rsp`) is the top after the call for the
instructions renamed behind a call in its group.

**What it gained** (twenty-fifth run; cycles, `OOO_BTB=0` and the
default, on one tree; Dhrystone the 500 timed runs, CoreMark 100
iterations; `scripts/bench.py --measure` on builds with
`VEXTRA="-DOOO_BTB=<n> -DOOO_MEM_LAT=<n> -DOOO_L2=<n>"`):

| memory answers after | | Dhrystone | CoreMark | `qsort` | `spmv` | `returns` | `towers` | `memcpy` |
|---|---|---|---|---|---|---|---|---|
| 1 cycle | without | 88,381 | 17,572,501 | 71,460 | 507,635 | 165,822 | 2,844 | 8,907 |
| | with | 88,391 | 17,519,745 | 71,031 | 503,374 | 162,211 | 2,854 | 8,908 |
| 4 cycles | without | 88,495 | 17,572,879 | 71,555 | 511,619 | 165,847 | 2,946 | 8,939 |
| | with | 88,503 | 17,520,124 | 71,131 | 507,357 | 162,242 | 2,953 | 8,945 |
| 10 cycles | without | 88,847 | 17,574,061 | 71,845 | 520,405 | 165,922 | 3,257 | 9,703 |
| | with | 88,849 | 17,521,325 | 71,433 | 516,143 | 162,327 | 3,270 | 9,721 |
| 30 cycles | without | 90,115 | 17,582,503 | 73,940 | 552,870 | 166,213 | 4,594 | 21,383 |
| | with (measured again in the twenty-sixth run; see below) | 90,137 | 17,530,111 | 73,758 | 548,643 | 162,659 | 4,594 | 21,441 |
| 30 cycles, behind the second level | without | 90,085 | 17,581,876 | 73,917 | 549,291 | 166,213 | 4,594 | 21,383 |
| | with | 90,107 | 17,529,494 | 73,733 | 545,154 | 162,659 | 4,594 | 21,438 |

So: CoreMark 0.3% fewer cycles at every latency, `spmv` 0.8%, `qsort`
0.3 to 0.6%, `returns` 2.2%; `median`, `multiply`, `calls`, `vvadd` and
`rsort` within a few cycles either way; **worse:** `towers` 0.2 to 0.4%
at one to ten cycles, `memcpy` up to 0.3% with a latency, and Dhrystone
0.02% at thirty cycles (90,115 to 90,137 without the second level).
**Corrected in the twenty-sixth run:** the row "30 cycles, with" stood
here as 90,634, 17,527,617, 73,643, 548,283 and 162,603, and Dhrystone's
loss as 0.6%; the tree that was merged does not give those figures
(they must be an earlier form of the buffer's, measured before the
last change to it). On `claude/dev` as the twenty-fifth run left it,
`VEXTRA="-DOOO_MEM_LAT=29"`, `scripts/bench.py --measure` gives the row
as it stands now; the row without the buffer was measured again too
and is as it was. I have not looked into the losses; the likely
cause of the ones with a latency is that the fetch unit, following
jumps the core then does not take, asks memory for more code that is
never run. It is a small gain, as "Where the cycles go now" said it
would be: the back end, not the front end, is what holds this core up
(a group was cut short for want of room in the buffer or the queue in
44% of CoreMark's cycles). It is kept because the larger part of the
benchmarks gains and because two predictions a cycle, which is where
the front end's width would begin to count, need the fetch unit to be
past the first jump before it is decoded.

Tried and not kept: without the counter (above; Dhrystone 88,888
against 88,391, CoreMark 17,517,649 against 17,519,745, `qsort` 70,913
against 71,031, `spmv` 503,013 against 503,374, `returns` 162,155
against 162,211: half a percent worse on Dhrystone and a tenth of a
percent better on four others; the counter is kept for Dhrystone).

**What checks it.** `tests/directed/ooo_btb.S` (new; it runs on every
build with C): the same bytes run from two alignments, so that what the
buffer learnt is wrong for the other one (an instruction of two parcels
behind whose first half the buffer says the fetch goes elsewhere; a
jump that is the second half of an instruction that does not jump); a
JALR with two targets by a pattern; and a JALR with two targets in
turn, which the predictor gets right and the buffer wrong, in a loop
held up by a division so that the fetch unit is two jumps ahead when
the JALR is renamed. Nine injected bugs (`bt_*`, under "Injected
bugs"). The budget of `returns` is lowered to the new figure + 0.5%
(163,023): without the buffer the benchmark takes 165,822 and fails it.

## The multiplier

Roadmap X4 (twenty-sixth run, 2026-12-12). Until then this core
multiplied as X1 did: in `rtl/rv32_muldiv.v`, which does one
multiplication or division at a time, and in the SoC's build with the
iterative multiplier (four bits a cycle: four or eight cycles a
multiplication, plus one to start and one to hand over). "Where the
cycles go now" had it as the second thing to try: CoreMark multiplies
all the time (its matrix part), and a second multiplication waited for
the first.

`rtl_ooo/ooo_mul.v` (`OOO_MULP`, 3 by default: the number of cycles; 0
takes it out and the core is then cycle for cycle the core of the
twenty-fifth run: the same counts on all twelve benchmarks, which are
now the budgets `ooo-iter`) is a pipeline for MUL, MULH, MULHSU and
MULHU that takes a new multiplication every cycle and delivers each
`OOO_MULP` cycles after it left the issue queue. The issue queue picks
the oldest ready multiplication and the oldest ready division
separately; nothing holds a multiplication back, and a division under
way no longer holds multiplications up. Divisions stay in
`rv32_muldiv`, one at a time. A product is a seventh result that can be
written to a physical register in a cycle (and wake what waits for it),
so a multiplication and a division may finish in the same cycle.

What is dropped: everything in the pipeline on a trap or an interrupt
(`flush`); on a branch found wrong when it executes, every
multiplication in it that is younger than the branch, and one that
would start in that very cycle does not start. The one exception is a
multiplication in its last cycle: it is delivered all the same, as a
division is that finishes in the cycle it is cancelled; its register
and its entry are free by then and are set up again when they are next
given out (nothing is renamed in such a cycle).

**It is a model of a multiplier, not a design of one.** The module
registers the operands, forms the whole 64-bit product in one
expression behind them and carries the result through the remaining
registers: what a synthesis tool that moves registers into the logic
(retiming) is usually given, and what a simulation per clock cycle
needs. Nothing here has been synthesized, and nothing is known about
whether a multiplier of 32 by 32 bits fits three of this core's cycles,
because nothing is known about this core's clock at all ("Size"). Three
is a usual figure for the integer multiplier of an out-of-order core
(as I remember BOOM's default; not checked against a source in this
run, and no figure of another core is quoted for it). It was chosen
for that reason and not derived from anything measured here. The table
says what another choice would cost.

Cycles (Dhrystone a run, CoreMark an iteration; the SoC's memory;
`VEXTRA=-DOOO_MULP=n`):

| | Dhrystone | CoreMark | `spmv` | `returns` |
|---|---|---|---|---|
| `OOO_MULP=0`, the iterative multiplier (the core before) | 176.8 | 175,197 | 503,374 | 162,211 |
| `OOO_MULP=0`, `rv32_muldiv`'s single-cycle one (`-GMUL_FAST=1`) | 172.8 | 133,589 | 311,918 | 113,948 |
| 1 cycle | 172.8 | 133,585 | 284,796 | 113,948 |
| 2 cycles | 172.8 | 133,589 | 285,599 | 117,922 |
| **3 cycles (the default)** | **173.8** | **134,569** | **289,967** | **121,896** |
| 4 cycles | 174.8 | 136,017 | 292,810 | 126,933 |
| 5 cycles | 175.8 | 137,593 | 297,600 | 131,433 |

CoreMark takes 23% fewer cycles than with the iterative multiplier
(5.708 iterations/s per MHz to 7.431), `spmv` 42%, `returns` 25% (its
loop multiplies), Dhrystone 1.7%. The other eight benchmarks do not
multiply in hardware (`multiply` is the one that does it by shifting
and adding, in C) and take exactly the cycles they took. A cycle more
or less in the pipeline is worth about one percent of CoreMark: what
counted was not how long a multiplication takes but that only one was
under way (the single-cycle multiplier of `rv32_muldiv`, one at a time
with a cycle to start, is no better than this pipeline at two cycles
and worse on `spmv` than at five).

At every latency of the memory model (the README's table has the
rows): Dhrystone 173.8 cycles a run on the SoC's memory, 174.0 after
four cycles, 174.7 after ten, 177.3 after thirty, 177.2 after thirty
behind the second level; CoreMark 134,569, 134,573, 134,585, 134,674
and 134,668.

**The builds.** Every build of this core in `make ooo` has the pipeline
except three: `mulslow` and `norvc` are built with `OOO_MULP=0` so that
they go on running the core with `rv32_muldiv`'s iterative multipliers
(four bits and one bit a cycle), and `ooo-late` with `OOO_MULP=0` and
the testbench's `MUL_FAST=1`, the single-cycle one. `make ooo-bench`
runs the benchmarks on the default, on `OOO_MULP=0` with the
single-cycle multiplier (`ooo-fast`, budgets unchanged) and on
`OOO_MULP=0` with the iterative one (`ooo-iter`: the budgets `ooo` had
before).

**Its test and its injected bugs:** `tests/directed/ooo_mul.S`,
`make ooo-mulp` (the core with a multiplier of eight cycles and of one,
in `make ooo`) and fifteen bugs `mp_*`, four of which only the build
with eight cycles can notice ("Injected bugs").

## Loads past stores

*(Twenty-seventh run, 2026-12-12; `OOO_MDP`, on by default.)*

Since "Stores: the address first" a load waited only for older stores
whose address register was not there yet. It still waited for every one
of them, whatever its own address, and nearly always for nothing. Now:

- **A load goes ahead of older stores whose address is not known**
  (`o_guess`): it takes its value from the youngest older store that is
  known to write its bytes, from the cache or from the bus, as if those
  stores were not there, and its entry remembers that it guessed
  (`r_lspec`). Nothing else about a load changes: it still waits behind
  an AMO or an SC, behind a store whose address is known and is not one
  translated, permitted word, and behind a known store to some of its
  bytes whose data is not there.
- **A store whose address arrives looks for the loads that went ahead
  of it**: every younger entry that is a load, guessed, and read the
  store's word (words are compared, not bytes; and if the store is not
  one plain word, over two or not translated or not permitted, every
  younger load that guessed, since nothing then says what the store
  will write). Such a load has the wrong value and has handed it on.
- **Recovery uses what was there.** The load is marked as one that must
  be made at retirement (`r_slow`, as a load that could not be made
  early is: a device, a TLB miss) and as one to restart behind
  (`r_replay`). When it is the head it is read again by the head's
  logic, which by then finds every older store in memory or in the
  cache, retires with the right value, and everything behind it is
  dropped and fetched again (`c_replay`, the mechanism of a CSR
  instruction: "Getting rid of what should not have run"). Its read, if
  still on the bus, is thrown away. Dropping only at retirement is
  later than need be; it is also no new mechanism, and the table below
  keeps it rare.
- **A table of loads that were wrong** (`sw`, the Alpha 21264's
  "store wait" bits as I remember them; I did not look the paper up):
  `2^OOO_MDP_BITS` (64) bits by the load's address in the program, a
  bit set when a load is made again, all cleared every
  `2^OOO_MDP_CLEAR` (32,768) cycles. A load whose bit is set waits for
  every older store's address, as all loads did before. There is no
  prediction of *which* store a load depends on (store sets): one bit
  says wait for all.

Why every store is seen: a store's data is only taken with or after its
address (`r_cap` follows `r_aknown`), and a store is only written with
its data taken, so each store passes the one place where the search is
made before it can retire; and in the cycle it does, no younger load
can retire (stores retire as the head only, and this store has not).

**What it gained** (cycles; `make ooo-bench`, `make ooo-bench-lat`;
before: this tree built with `-DOOO_MDP=0`, measured in this run, which
gives the twenty-sixth run's figures to the cycle on all twelve
benchmarks at all five memories):

| the memory answers after | Dhrystone, a run | CoreMark, an iteration | `qsort` | `rsort` |
|---|---|---|---|---|
| 1 cycle | 173.8 to **172.8** | 134,569 to 134,567 | 71,031 to **69,424** | 66,505 to 66,523 |
| 4 cycles | 174.0 to **173.0** | 134,573 to 134,571 | 71,131 to **69,511** | 67,725 to 67,446 |
| 10 cycles | 174.7 to **173.7** | 134,585 to 134,583 | 71,433 to **69,823** | 71,705 to 70,829 |
| 30 cycles | 177.3 to **176.3** | 134,674 to 134,673 | 73,758 to **72,233** | 94,674 to 94,027 |
| 30, behind the second level | 177.2 to **176.2** | 134,668 to 134,667 | 73,733 to **72,205** | 92,595 to 91,767 |

Dhrystone 0.6% fewer cycles, `qsort` 2.2%, `rsort` up to 1.2% fewer
with a memory that is not ideal and 18 cycles more with the ideal one
(the one figure that is worse); CoreMark two cycles an iteration;
`spmv` 3 to 8 cycles fewer with a memory that is not ideal. `median`,
`multiply`, `towers`, `vvadd`, `memcpy`, `calls` and `returns` take
exactly what they took, at every memory. It is a small gain, and
"Where the cycles go now" did not promise more: since the stores give
their address first, few loads were waiting. **I take it that no load
is made again in any of the twelve benchmarks**: a build in which
stores do not look for such loads at all (which is wrong, and was the
first sketch of this run) gave the same cycle counts on all twelve on
the SoC's memory, to the cycle; nothing counted the loads. So the
table of loads that were wrong does nothing there, and those
benchmarks cannot say whether it works. `sw/aliases` was written for
that (its source says what it does; in `make ooo-bench` with a budget
in each configuration): 96,180 cycles; 128,146 if no load ever goes
ahead (`OOO_MDP=0`, and the injected bug `md_never_guess`: a third
more); 116,162 if the table is never written or never read (a fifth
more: the load of its second loop is the store's in each of 4,000
rounds, and five cycles a round is what making it again costs over
waiting).

**A variant not kept:** only loads that hit the cache go ahead, none is
read from the bus past an unknown store. The same figures within 18
cycles on every benchmark (`rsort` 66,505, `qsort` 69,429), so the
simpler rule stays.

**Tests.** `tests/directed/ooo_mdp.S`: thirteen pairs of a store with a
late address and a load behind it, each with the line in the cache and
not; the wrong value sent on into arithmetic, another load's address, a
branch and a store; an older known store to the same word in front of
the late one; two late stores; a loop of thirty rounds of the same
load behind the same late store. `ooo_store_split.S` already had loads
behind stores with a late address and fails with most of the bugs
below too. `make ooo-nomdp` (in `make ooo`): the official, directed and
random tests with and without wait states on the core built with
`OOO_MDP=0`, so that the old behaviour stays in the gate. Twelve
injected bugs (`md_*`): "Injected bugs".

**Not done, and what this is not.** No store sets: a load that was
wrong once waits for every store for up to 32,768 cycles. The restart
is at retirement, not when the store's address arrives. Bytes are not
compared. Nothing measures how often a load waits because of its bit
when it need not. On the operating system and on Linux nothing was
measured beyond the gate's own runs.

## A second load a cycle

*(Twenty-eighth run, 2026-12-12; `OOO_LD2`, on by default. Merged into
`claude/dev` in the twenty-ninth run, after the whole gate passed on it.)*

"Where the cycles go now" has had it first in its list since the
eighteenth run: two instructions for the memory port were ready at once
in a quarter of CoreMark's cycles, and the port takes one load or one
store's address a cycle. The sketch of that run (a second port without
translation or PMP) gained 2.7% on CoreMark. This is the real thing, in
its smallest form:

- **The second load is the oldest ready load the memory port has not
  taken** (`sel_m2`; the memory port takes the oldest of everything it
  could take, so the second is always younger).
- **It is answered in that cycle or not at all**: from the data cache
  (a second lookup, `m_word` of `ooo_dcache.v`), or from the youngest
  older store in the reorder buffer that writes all its bytes (a second
  search, `o2_*`, the memory port's search over again). **It never goes
  to the bus**, starts no refill and is never set aside. A load it
  cannot answer stays in the queue and comes to the memory port in its
  turn, where everything is as it was.
- **Translation: there is still one TLB port.** `rtl/rv32_mmu.v` has
  one data port and cannot change. The second load is made only if the
  port shows *its* page in this cycle: whoever is asking (the memory
  port's access, or the retiring instruction's) asks about the same
  virtual page, and the port has it. Its frame is then the load's
  frame. The permission is worked out for a read (`m2_perm_ok`),
  whatever the port's owner is doing. With paging off every address is
  its own. So under paging the second load helps a pair in one page
  (the stack, one structure, one array) and nothing else.
- **PMP has a second checker** (`pmp2`, a second `rv32_pmp` written to
  by the same CSR writes as the first), asked about the second load's
  word.
- **The store whose address the memory port takes in the same cycle.**
  That store's search for younger loads that went ahead of it ("Loads
  past stores") looks at what the reorder buffer holds, and the second
  load is not in it as made until the next cycle. So the second load
  looks at that store itself: it waits if the store is not one plain
  word or writes bytes of the load's, and is otherwise not held by it.
  Every other older store whose address is not known is as for the
  memory port's load: the load goes ahead, marked (`r_lspec`, with its
  word in `r_pword`), unless the table of loads that were wrong says
  wait.
- **A second result a cycle from the memory side** (`w_l2`): an eighth
  write to the physical registers and an eighth thing that wakes the
  queue.

**The prefetcher had to change with it**, and that took most of the
run. The first form gained 9% on Dhrystone and lost 5% on `memcpy`.
Three things, found one after the other with counters in a copy of the
core (bus requests by kind, refills by kind, what the prefetcher's
table saw):

1. *The table is trained at the memory port.* A load that comes by the
   second way every other time looks to it like a load whose step has
   doubled. So the second load is shown to the table as the memory
   port's access is (`pf2_*`), and may start a prefetch.
2. *An access that waits at the memory port was shown again.* "Only the
   first time is its address new" was decided by comparing with the
   table's last address, and that is no longer the waiting access's
   once a younger one has been shown. It looked like a step backwards
   and reset the entry (1,801 such resets in `memcpy` after four
   cycles against 531 before). Each issue-queue entry now has a bit: shown (`q_ps`). (With
   the third change in place this one is worth little, and on `vvadd`
   less than nothing: "Injected bugs", `ld2_shown_twice`.)
3. *One prefetch can start a cycle, and two were asking.* In a copy
   loop the load comes by the second way in the very cycle the store
   gives its address, every turn. Whichever went first, the other
   stream fell behind, its loads missed, the misses took the fill
   buffers, and then the first stream's prefetches found none free
   (stores then fetch their whole line instead of one word: 56 such
   lines in the first 3,500 cycles against 8). So one request that
   could not start is kept (`pfq_*`) and tried again in every later
   cycle until it starts or the line is there; who goes first is
   decided by whether a line is to be fetched, not by who asks (the
   memory port's access asks for the same line eight times over).

With `OOO_LD2=0` none of the three is there and the core is the
twenty-seventh run's, to the cycle (the "before" columns below are
that run's figures on every benchmark at every memory).

**What it gained** (cycles; `scripts/bench.py` on builds with
`-DOOO_MEM_LAT=n`, as `make ooo-bench-lat` makes them; before: this
tree with `-DOOO_LD2=0`, measured in this run):

| the memory answers after | Dhrystone, a run (DMIPS/MHz) | CoreMark, an iteration (per MHz) | `rsort` | `towers` | `median` | `memcpy` | `qsort` | `vvadd` | `spmv` |
|---|---|---|---|---|---|---|---|---|---|
| 1 cycle | 172.8 to **156.9** (3.294 to **3.627**) | 134,567 to **127,945** (7.431 to **7.816**) | 66,523 to 56,216 | 2,854 to 1,946 | 2,480 to 2,237 | 8,908 to 8,754 | 69,424 to 66,948 | 1,065 to 1,003 | 289,967 to 285,846 |
| 4 cycles | 173.0 to **157.2** (3.290 to 3.622) | 134,571 to **127,960** (7.431 to 7.815) | 67,446 to 57,309 | 2,953 to 2,056 | 2,508 to 2,268 | 8,945 to 8,707 | 69,511 to 67,059 | 1,097 to 1,067 | 293,943 to 290,176 |
| 10 cycles | 173.7 to **157.9** (3.277 to 3.605) | 134,583 to **127,993** (7.430 to 7.813) | 70,829 to 61,545 | 3,270 to 2,411 | 2,586 to 2,341 | 9,721 to 9,098 | 69,823 to 67,390 | 1,189 to 1,135 | 302,733 to 299,282 |
| 30 cycles | 176.3 to **166.7** (3.229 to 3.415) | 134,673 to **128,190** (7.425 to 7.801) | 94,027 to 88,881 | 4,594 to 4,577 | 3,471 to 3,314 | 21,441 to 19,732 | 72,233 to 69,932 | 2,327 to 2,301 | 335,229 to 332,083 |
| 30, behind the second level | 176.2 to **166.6** (3.230 to 3.416) | 134,667 to **128,184** (7.426 to 7.801) | 91,767 to 86,721 | 4,594 to 4,577 | 3,471 to 3,314 | 21,438 to 19,729 | 72,205 to 69,911 | 2,327 to 2,301 | 331,855 to 328,581 |

On the SoC's memory: Dhrystone 9.2% fewer cycles, CoreMark 4.9%,
`towers` 32%, `rsort` 15.5%, `median` 9.8%, `vvadd` 5.8%, `qsort` 3.6%,
`memcpy` 1.7%, `spmv` 1.4%. **Nothing is worse at any of the five
memories.** `calls`, `returns` and `aliases` take what they took, to
the cycle, and `multiply` within a cycle. After thirty cycles the gain
is smaller (Dhrystone 5.4%): a load that misses the cache is not what
this helps.

**Forms that were not kept** (all measured; `memcpy` on the SoC's
memory, after four cycles, after thirty behind the second level;
before: 8,908, 8,945, 21,438):

| form | `memcpy` | what else |
|---|---|---|
| the prefetcher not shown the second load | 9,334 at one cycle | Dhrystone and CoreMark as in the final form |
| a load whose table entry has seen two steps alike is left to the memory port (and the second load is not shown) | 8,977, 9,416 | |
| the same, and the second load shown | 8,917, 8,994, 22,440 | `median` 2,482 (nothing gained), CoreMark 129,06x: too many loads held back |
| shown, may start a prefetch, the memory port's request first whenever it asks | 8,969, 9,349 | |
| ... and one request kept, tried when the memory port does not ask | 9,077, 9,332 | (the memory port asks nearly every cycle) |
| ... who goes first decided by whether its line is to be fetched; the second load's request first if the memory port's access is a store | the whole program after four cycles: 20,666, against 20,525 without that rule (19,743 before the second load) | |
| ... the kept request first, the second load's kept rather than the memory port's when both are left | 8,747, 8,767, 20,148 | `vvadd` behind the second level 2,398 (3% worse than before) |
| **... the memory port's kept rather than the second load's (the final form)** | **8,754, 8,707, 19,729** | `vvadd` there 2,301 |

**Tests.** `tests/directed/ooo_load2.S`: pairs of loads that become
ready in the same cycle (both wait for one late register), the second
of every width and sign at every place in a word and over two words;
an older store still held, to all of the second load's bytes, some,
others, and with its data later than the load; a store whose address
is known in the very cycle (the load's word, a byte of it, other
bytes, the word beside it, over two words); a store whose address
comes long after both loads, once and thirty times round a loop; an
AMO and an SC in front of the pair; a device register that does not
keep what is written, read back as the second load; and a word in the
cache that PMP then closes to machine mode. `tests/directed/smode_load2.S`
(the supervisor build): pairs in one page and in two, in every order of
four pages mapped out of order, and behind a store to a third page.
`make ooo-noload2` (in `make ooo`): the official, directed and random
tests with and without wait states on the core built with `OOO_LD2=0`.
Twenty-three injected bugs (`ld2_*`, `s_ld2_other_page`): "Injected
bugs".

**Not done, and what this is not.**
- It is not a second memory port: nothing of the second load ever goes
  to the bus, and a second load that misses the cache waits for the
  first port. Two refills started in a cycle, two loads set aside in a
  cycle, are not there.
- Under paging it is half a thing: one TLB port, so two loads in two
  pages are still one a cycle. A second TLB port needs a TLB of this
  core's own (`rtl/` cannot change). Nothing was measured under paging
  beyond the gate's runs (the operating system's kernel tests, the
  sessions); how often a pair is in one page there is not counted.
- Three checks on the second load cannot be told apart from their
  absence by any program, and have no injected bug for that reason:
  that the TLB port has the page at all (without it the frame reads as
  zero, which is not memory, and the load is not made anyway); that the
  page may be read; and that the permission is worked out for a read
  and not as for the port's owner. An older access to the same page
  with the same or stricter needs is always in front (it is what makes
  the port show the page), so a load that should not be made is behind
  an instruction that traps, and is dropped. What such a load could
  leave behind is nothing: it reads the cache and starts no refill.
- A second lookup in the data cache, a second search of the reorder
  buffer and a second PMP checker in one cycle: nothing is known about
  what that does to this core's clock.
- Stores still give one address a cycle, and one store is written a
  cycle.

## A second store a cycle

*(Thirtieth run, 2026-12-12; `OOO_ST2`, on by default. On the branch
`claude/wip-ooo-st2` at the end of that run; the thirty-first run took
it through the whole of `make check` and merged it.)*

"Where the cycles go, measured again" (in "X4: the plan and what each
step gained") found it: a store retired only as the head of the reorder
buffer, so one a cycle, and in `rsort`, `memcpy` and `towers` a store
that had its address and its data and was not the head was the oldest
entry not retiring in four cycles of ten. Retiring several ("Retiring
several") had always stopped at a store.

What there is now:

- **One store among the entries that retire behind the head may retire
  with them**, into the store buffer, on the terms on which a store at
  the head goes there: it is one known word (translated, permitted),
  the data cache has words of its line, and the buffer has room for it
  behind the head's own store if the head is one. It is the first
  store behind the head (`xs_idx`, found from what the entries are
  before it is known how far the group goes; one more lookup of a line
  in the cache, `u_here`). The group goes on behind it with entries of
  the simplest kind, as before, and stops at the next store. So at
  most two stores retire in a cycle: the head and one behind it, or
  one behind a head that is not a store.
- **The store buffer takes two in a cycle** (the head's first), and
  still gives the bus one at a time, oldest first.
- **The data cache has a second write port** (`w2_*` of
  `ooo_dcache.v`) for the store behind the head, the younger of the
  two. Where both write one word, the younger's bytes go over what the
  older leaves, and if the older has just put the word into the cache
  the younger finds it there. The second port never gives a line to
  another address: it marks a word only in a line that is its
  address's already (the store was only let in because the line was
  there). An answer from memory for another address that wants the
  line gives way to a whole word written by either port, and takes the
  line from a part of a word written by either, as it did with one.
- **Everything a store going into the buffer told the rest of the core
  is told for the second too**: a refill does not bring a word either
  has written (`rf_todo`, `rf_keep`, and the words asked for by a
  refill that starts in that cycle), a read under way to either's word
  is marked older than the store and its answer not kept (`ld_stale`),
  loads set aside look again, and no store is sent to the bus a cycle
  ahead past either.
- **It is held back while a refill has a read to put on the bus and
  the buffer holds a store already** (`xs_hold`). The buffer's writes
  go before everything else on the bus; a second store a cycle fills
  the buffer in bursts, and the reads of a refill, which loads are
  waiting for, then wait behind writes nobody is waiting for. Without
  this `memcpy` was slower than before with a memory that answers
  late: the table below.
- **The retire port**: the store shows in the slot it retired in
  (`wbx_st`, its physical word in `wbx_st_pword`; address, lanes and
  data are the slot's `wbx_addr`, `wbx_mask`, `wbx_rs2v`).
  `tb/tb_top.v` writes its line of the trace with address, lanes and
  data like any store's, owes the bus its write after the head's
  (`xs_owed`: the rule "exactly its write, in order, before anything
  else" holds for both), refuses more than one such store in a cycle
  or one that is not a plain store of one word of memory (`xs_bad`),
  and ends the run at it if it is the store to `tohost` (nothing
  behind it in the same cycle is counted or traced).

`-DOOO_ST2=0` gives the core as it was (`make ooo-nost2`, in `make
ooo`: the official, directed and random tests with and without wait
states on that build). `rtl/` did not change.

**What it gained** (cycles of the measured region; `make ooo-bench`,
`make ooo-bench-lat`):

| the memory answers after | Dhrystone, cycles a run | CoreMark, cycles an iteration | `rsort` | `memcpy` | `towers` | `spmv` | `qsort` |
|---|---|---|---|---|---|---|---|
| 1 cycle (the SoC's memory as it is) | 156.9 to **155.9** | 127,945 to **127,906** | 56,216 to **49,890** | 8,754 to **8,735** | 1,946 to **1,903** | 285,846 to **284,378** | 66,948 to **66,954** |
| 4 cycles | 157.2 to **156.2** | 127,960 to **127,921** | 57,309 to **51,281** | 8,707 to **8,726** | 2,056 to **2,008** | 290,176 to **286,303** | 67,059 to **67,055** |
| 10 cycles | 157.9 to **156.9** | 127,993 to **127,955** | 61,545 to **55,237** | 9,098 to **9,192** | 2,411 to **2,363** | 299,282 to **294,750** | 67,390 to **67,385** |
| 30 cycles | 166.7 to **163.7** | 128,190 to **128,152** | 88,881 to **87,230** | 19,732 to **19,730** | (not measured before) **4,573** | (not measured before) **327,586** | 69,932 to **69,916** |
| 30 cycles, behind the second level | 166.6 to **163.6** | 128,184 to **128,146** | 86,721 to **84,458** | 19,729 to **19,727** | 4,577 to **4,573** | 328,581 to **323,914** | 69,911 to **69,887** |

`rsort` takes 11.3% fewer cycles on the SoC's memory (10.5% after four
cycles, 10.2% after ten, 1.9% after thirty, 2.6% behind the second
level); Dhrystone 0.6% (3.627 DMIPS/MHz to 3.650) and 1.8% after thirty
cycles (3.415 to 3.477; behind the second level 3.416 to 3.479);
`towers` 2.2%, `spmv` 0.5% to 1.4%, `calls` 0.5% (173,161 to
172,349); CoreMark 0.03% (7.816 per MHz to 7.818). **Worse:** `memcpy`
after four cycles by 0.2% (19 cycles) and after ten by 1.0% (94
cycles); `qsort` on the SoC's memory by 6 cycles of 66,948; and
`multiply` on the build with the single-cycle multiplier by 6 of 8,196
(`make ooo-bench`, the second of its five builds). The others are as
they were to the cycle (`median`, `vvadd`, `returns`, `aliases`).
The "before" figures are the twenty-eighth run's, in the README until
this run and in `tests/perf_budget.txt`'s comments; those of `towers`
and `spmv` after ten cycles are this run's, from `make ooo-where
WHERE_V="-DOOO_MEM_LAT=9 -DOOO_ST2=0"`.

**How it was arrived at.** Each row is a build of this run, the
benchmarks through `make ooo-where` (cycles of the timed region):

| the second store goes in ... | `memcpy` at 1, 4, 10 cycles and at 30 behind the second level | `rsort` at the same four |
|---|---|---|
| never (the core of the twenty-ninth run, `OOO_ST2=0`) | 8,754, 8,707, 9,098, 19,729 | 56,216, 57,309, 61,545, 86,721 |
| whenever there is room | 8,626, 8,759, 9,509, 19,874 | 48,673, 50,696, 54,988, 84,430 |
| only into an empty buffer | 8,754, 8,707, -, 19,729 | 54,309, 55,695, -, 86,227 |
| only if the buffer then holds two at most | 8,626, 8,759, -, 20,075 | 50,192, 52,092, -, 84,602 |
| only if it then holds four at most | 8,626, 8,759, -, 19,871 | 48,673, 50,696, -, 84,444 |
| not while a refill has a read to ask for | 8,735, 8,726, 9,192, 19,727 | 50,387, 51,469, 55,300, 84,484 |
| **not while a refill has a read to ask for and the buffer holds a store (the final form)** | **8,735, 8,726, 9,192, 19,727** | **49,890, 51,281, 55,237, 84,458** |
| not while any refill is under way | 8,743, 8,734, 9,116, 19,729 | 50,611, 51,951, 56,077, 85,003 |
| not while a refill has a read to ask for and the buffer holds two | 8,626, 8,759, 9,509, 20,075 | 49,091, 51,080, 55,066, 84,512 |

"Whenever there is room" is the most for `rsort` and 4.5% worse than
before for `memcpy` at ten cycles. `memcpy` keeps the bus busy (a write
and a read for every word copied, and the bus takes one request a
cycle), so what goes first on it matters there and nowhere else. The
final form costs `rsort` 2.5% on the SoC's memory against that (49,890
cycles against 48,673) and leaves `memcpy` 0.2% slower than before at four cycles and 1.0% at ten
(19 and 94 cycles), and as fast or faster elsewhere. It is not "nothing
worse": two figures of `memcpy` are, by that much.

**Tests.** `tests/directed/ooo_store2.S`: two stores behind a long
divide, read back at once, late and from memory, every case twice: as
it stands (the first store retires beside the divide and the second
with what follows) and with one more store in front (which retires
beside the divide and leaves the case's two to retire together). Two
stores to one word (word and word, word and byte, byte and word, two
bytes, half and byte; the word in the cache and not), to two words of
a line and to two lines, with instructions between them, three and
four in a row, one of the two lines not in the cache; a pair while a
load of another address takes the second store's line in the cache; a
pair to one word and a load of it from the bus; a store of a byte and
a load of the byte beside it whose read is on the bus when the store
goes in; twenty-four stores in a row; forty turns of a loop. The
first form of the test had no case in which the two stores of a pair
retired in the same cycle (the divide is the head, and takes the first
store with it): the injected bug `st2_cache_word_not_new` survived it
and showed that. Three more forms followed, each because a bug
survived: lines that are in the cache with a word or two and not whole
(every line's last word is written at the start, one line behind the
other, so that the prefetcher fetches a word of each and no more: a
load, or a store's own fetch, brings the whole line); a burst of
twenty-four stores into lines that are whole, which fills the buffer;
and the reads that must be on the bus at a certain moment timed by a
chain of multiplications beside the divide, six to eight of them and
up to three additions (a multiplication in a chain takes four cycles
on this core, the divide thirty-four), with a store of a byte and
nothing behind it where the answer is to take the store's line.
`ooo_store_buffer.S` (its bursts of twenty-four
stores, its two stores to the same bytes) and the random programs with
wait states exercise it too. Injected bugs (`st2_*`): "Injected bugs".

**Not done, and what this is not.**
- One store behind the head, not several: three stores in a row still
  take two cycles. In `rsort` a store with everything that is not the
  head is still the oldest entry not retiring in 15% of the cycles.
- A store still gives its address through the one memory port, one a
  cycle, in turn with the loads. With the second store, the oldest
  entry not retiring in `towers` is a store whose address is being
  taken in that cycle in half the cycles: it got its register late.
  Nothing says a second address port would help that (the oldest is
  not waiting for the port; "Where the cycles go, measured again").
- The buffer's writes still go before every read on the bus, whatever
  the read is for. A read of a line no store in the buffer writes
  could go first; the testbench's rule would have to be said again for
  that, more exactly, and it was not touched.
- Three checks in it cannot be told from their absence and have no
  injected bug: that the second port marks a word only in a line that
  is its address's (the core lets the store in only if it is); that no
  store is sent to the bus a cycle ahead past a second store (the two
  write different words, or the one sent ahead would have gone into
  the buffer as well; memory ends the same); and that a refill which
  starts in the second store's cycle does not ask for the word the
  store writes (its read goes on the bus behind the buffer's write and
  brings what the store wrote). A fourth bug written for it, a second
  store let in before its address and data were taken, was the same as
  the design: a store is marked known only when both have been.
- A second write port on the data cache and a second place in the
  store buffer in one cycle: nothing is known about what that does to
  this core's clock.

## A larger window

*(Thirty-first run; through the whole gate and merged into `claude/dev`
in the thirty-second. `OOO_ROB_BITS` 6, `OOO_PREG_BITS` 7, `OOO_IQ_SIZE`
32, `OOO_DC_STFILL` 2; the core as it was: `-DOOO_ROB_BITS=5
-DOOO_PREG_BITS=6 -DOOO_IQ_SIZE=16 -DOOO_DC_STFILL=1`, which is `make
ooo-small`.)*

The reorder buffer has 64 entries (32 before), there are 128 physical
registers (64) and the issue queue has 32 entries (16). The thirtieth
run measured that the window had become short for Dhrystone once two
loads and two stores a cycle were there. Nothing in the logic changed
for it but the two reset loops over the physical registers, written in
halves: Verilator 5.020 unrolls a loop of nonblocking writes to an
array up to 64 turns and refuses it beyond (`BLKLOOPINIT`). 128 is the
most that form allows; a reorder buffer of 128 does not build for the
same reason at another loop, and was not pursued.

**What the larger window alone did** (`make ooo-where`, cycles of the
timed region, the SoC's memory): Dhrystone 77,940 to 74,989, CoreMark
12,790,642 to 12,737,220, `spmv` 284,378 to 269,214, `rsort` 49,890 to
49,254, `memcpy` 8,735 to 8,687; `towers` 1,903 to 1,922 (worse).
**And with every memory answer three cycles later `memcpy` went from
8,726 to 9,187, 5.3% worse**, and behind the second level from 19,727
to 20,459. The reorder buffer does it, not the registers or the queue
(a buffer of 32 with 128 registers: 8,726; a buffer of 64 with 64
registers and a queue of 16: 9,038).

**Why, and what was changed.** `memcpy` keeps the data bus busy: it
carried a request in 97.5% of the cycles either way. Counted over the
timed region at four cycles (counters put into `tb/ooo_where.vh` for
the measurement and taken out again):

| | buffer of 32 | buffer of 64 |
|---|---|---|
| writes on the bus | 4,003 | 4,003 |
| reads on the bus | 4,570 | 4,959 |
| refills begun by the prefetcher | 954 | 823 |
| ... behind a load's own read | 40 | 80 |
| ... for a store whose line the cache has nothing of | 9 | 100 |
| cycles with no fill buffer free | 109 | 1,372 |
| cycles a store at the head waited for a word of its line | 531 | 811 |

The same 1,003 lines either way, and 389 more reads. With twice as
many loads under way the four fill buffers are busy; the prefetcher
needs two free to start and falls behind on the stream of stores; a
store then reaches the memory port with nothing of its line in the
cache and has the line fetched itself, and that was **the whole line,
eight reads** of words about to be overwritten, where the prefetcher
ahead of a store fetches one word. A longer reach for the prefetcher
(`-DOOO_DC_PF_SHIFT=5`) made it worse (`memcpy` 9,548 at four cycles,
9,198 on the SoC's memory).

So a store whose line the cache has nothing of now has **its own word
fetched and no more** (`OOO_DC_STFILL=2`, `rf_st_one`; 1: the whole
line, as before; 0: nothing): one word shows that the line is memory
that answers, which is all the store needs to go into the store buffer
when it retires. If that word is being written in the same cycle (and
so is not among the words wanted), what is wanted of the line is
fetched as before.

**What both gained** (`make ooo-bench`; cycles, before to after):

| | SoC's memory | every answer three cycles later | 30 cycles, behind the second level |
|---|---|---|---|
| Dhrystone, whole timed region | 77,958 to **75,007** (3.650 to **3.794** DMIPS/MHz) | 78,079 to **75,137** | 81,805 to **77,024** |
| CoreMark, 100 iterations | 12,790,642 to **12,737,220** (7.818 to **7.851** per MHz) | 12,792,104 to **12,738,698** | 12,814,570 to **12,761,023** |
| `spmv` | 284,378 to **269,193** | 286,303 to **270,702** | 323,914 to **299,192** |
| `rsort` | 49,890 to **48,183** | 51,281 to **48,844** | 84,458 to **80,319** |
| `memcpy` | 8,735 to **8,648** | 8,707 to **8,735** | 19,727 to **18,797** |
| `median` | 2,237 to 2,237 | 2,268 to 2,268 | 3,314 to **2,667** |
| `vvadd` | 1,003 to **972** | 1,067 to **989** | 2,301 to **2,195** |
| `towers` | 1,903 to **1,921** | 2,008 to **2,030** | 4,573 to **4,536** |
| `calls` | 172,349 to **165,716** | 172,369 to **165,738** | 172,920 to **166,304** |

Dhrystone takes 3.8% fewer cycles on the SoC's memory and 5.8% behind
the second level; `spmv` 5.3% and 7.6%; `calls` 3.8%; `median` behind
the second level 19.5%. **Worse:** `towers` by 0.9% on the SoC's memory
(18 cycles) and 1.1% at four cycles (22); `memcpy` at four cycles by
0.3% against the thirtieth run's budgeted figure (8,707 to 8,735; that
run's own measurement was 8,726); `qsort` by 2 cycles of 66,948 and
`multiply` on the single-cycle multiplier by 6 of 8,196, as before.
(The "before" column is `tests/perf_budget.txt`'s comments as the
thirtieth run left them.)

**At every latency** (thirty-second run, on the commit that went
through the gate; `make ooo-bench` for one and four cycles and the
second level, `make ooo-bench-lat LAT=9` and `LAT=29` for ten and
thirty; before: the table of "A second store a cycle"):

| the memory answers after | Dhrystone, cycles a run (DMIPS/MHz) | CoreMark, cycles an iteration (per MHz) | `rsort` | `memcpy` | `vvadd` | `qsort` |
|---|---|---|---|---|---|---|
| 1 cycle (the SoC's memory as it is) | 155.9 to **150.0** (3.650 to **3.794**) | 127,906 to **127,372** (7.818 to **7.851**) | 49,890 to **48,183** | 8,735 to **8,648** | 1,003 to **972** | 66,954 to **66,950** |
| 4 cycles | 156.2 to **150.3** (3.645 to **3.787**) | 127,921 to **127,387** (7.817 to **7.850**) | 51,281 to **48,844** | 8,726 to **8,735** | 1,067 to **989** | 67,055 to **67,053** |
| 10 cycles | 156.9 to **151.0** (3.628 to **3.768**) | 127,955 to **127,419** (7.815 to **7.848**) | 55,237 to **51,284** | 9,192 to **9,114** | 1,135 to **1,075** | 67,385 to **67,371** |
| 30 cycles | 163.7 to **154.1** (3.477 to **3.693**) | 128,152 to **127,616** (7.803 to **7.836**) | 87,230 to **81,940** | 19,730 to **18,753** | 2,301 to **2,195** | 69,916 to **69,283** |
| 30 cycles, behind the second level | 163.6 to **154.0** (3.479 to **3.695**) | 128,146 to **127,610** (7.804 to **7.836**) | 84,458 to **80,319** | 19,727 to **18,797** | 2,301 to **2,195** | 69,887 to **69,225** |

**The size was not measured** ("Size" below is still the core of X1).
The reorder buffer's fields, the physical registers and the issue queue
are flip-flops and loops over all entries: twice the entries is about
twice that logic. That is said, not counted.

**Tests.** No program can tell the sizes apart but by cycles, so:
45 budgets lowered to the new figures + 2% (none raised); `make
ooo-rob64` now also says 64 physical registers, so it is still the
build where the free list can run out before the buffer is full
(`o_group_no_free_check`); `make ooo-small` is new in `make ooo`: the
core as it was (the sizes of before and a store's whole line), through
the official tests on both simulators and the directed and random
programs with and without wait states, so that a full buffer and a
full queue, far rarer now, stay in the gate. One injected bug,
`stf_whole_line`: only the budgets can tell (`memcpy` at four cycles
is 9,187 with it, the budget 8,881). Two more were thought of and not
written, because no program can tell them from the design: the one
word being another word of the line (any word shows the line is
memory), and the one word fetched although it is being written in that
cycle (it needs a store retiring by the old way into a line the cache
has nothing of in the cycle another store to the same word has its
address taken, and a fill buffer free then that was not free when the
first store's address was taken; I could not write a program that
meets it).

**Thirty-second run: the holding back of the second store, measured
again on this window.** The runner (`--ooo --first --match
'^(st2|stf)_'`) caught sixteen of seventeen; `st2_not_held` survived
(the second store goes into the buffer though a refill waits for the
bus behind a store: the rule of "A second store a cycle" taken out).
By hand, the rule taken out against the rule in (cycles):

| the memory answers after | `rsort` | `memcpy` |
|---|---|---|
| 1 cycle | 48,183 to 47,385 (1.7% fewer without the rule) | 8,648 to 8,571 (0.9% fewer) |
| 4 cycles | 48,844 to 48,303 (1.1% fewer) | 8,735 to 8,638 (1.1% fewer) |
| 10 cycles | 51,284 to 50,982 (0.6% fewer) | 9,114 to 9,389 (**3.0% more**) |
| 30 cycles | 81,940 to 82,113 (0.2% more) | 18,753 to 18,838 (0.5% more) |
| 30 cycles, behind the second level | 80,319 to 79,887 (0.5% fewer) | 18,797 to 18,835 (0.2% more) |

Nothing else moves by more than six cycles (Dhrystone and CoreMark not
at all). On the thirtieth run's core the rule cost nothing where it
did not gain; on this one it is a trade, and which way is right depends
on the memory. **It is kept** (the default is unchanged); a rule that
holds only when the bus is the scarce thing was not looked for. So that
the gate knows the rule is there, `make ooo-bench` has a build with
every answer nine cycles later and one budget (`ooo-lat9 memcpy`,
9,296): the core passes with 9,114, the injected bug fails with 9,389
(both run).

**Thirty-third run: such a rule looked for, and not found.** Nine
forms of the hold were built (on the branch `claude/wip-ooo-hold`,
switches `OOO_ST2_HOLD`, `OOO_ST2_HOLD_LD`, `OOO_ST2_HOLD_W`; **not
merged**) and `rsort` and `memcpy` measured at the five memories
(cycles; the first column is the core as it is, the second the rule
taken out):

| the memory answers after | | as it is | never | with 2 stores in the buffer or more | only for a refill begun for a load | ... for a store | ... for a store, nothing asked for yet | ... for anyone, nothing asked for yet | the read kept off the bus 2 cycles | ... 4 cycles |
|---|---|---|---|---|---|---|---|---|---|---|
| 1 cycle | `rsort` | 48,183 | 47,385 | 47,682 | 47,962 | 47,749 | 47,435 | **47,319** | 47,401 | 47,362 |
| | `memcpy` | 8,648 | **8,571** | 8,571 | 8,571 | 8,648 | 8,571 | 8,571 | 8,571 | 8,571 |
| 4 cycles | `rsort` | 48,844 | 48,303 | 48,545 | 48,835 | 48,453 | 48,283 | 48,358 | 48,418 | **48,268** |
| | `memcpy` | 8,735 | 8,638 | 8,638 | 8,672 | 8,735 | **8,637** | 8,660 | 8,665 | 8,666 |
| 10 cycles | `rsort` | 51,284 | 50,982 | 51,018 | 51,162 | 51,489 | **50,959** | 51,070 | 51,133 | **50,959** |
| | `memcpy` | **9,114** | 9,389 | 9,389 | 9,360 | 9,226 | 9,364 | 9,346 | 9,245 | 9,382 |
| 30 cycles | `rsort` | 81,940 | 82,113 | not run | not run | 82,187 | 82,076 | **81,527** | 82,251 | 81,887 |
| | `memcpy` | **18,753** | 18,838 | not run | not run | 18,763 | 18,939 | 18,822 | 18,913 | 18,776 |
| 30 cycles, behind the second level | `rsort` | 80,319 | 79,887 | not run | not run | 80,306 | **79,823** | 79,947 | 79,973 | 80,065 |
| | `memcpy` | 18,797 | 18,835 | not run | not run | 18,760 | 18,862 | 18,819 | 18,811 | **18,685** |

(Thresholds of 3, 4 and 6 stores and a wait of one cycle were also run
at one, four and ten cycles: like "never" within 0.6%, and `memcpy`
at ten cycles 9,382 to 9,389 with all of them.) Dhrystone, `qsort`,
`towers`, `vvadd` and `median` are the same with every form at one,
four and ten cycles; CoreMark was not run. What it shows: `memcpy`
after ten cycles has its 3% only with the whole rule (the nearest,
holding for a store's refill only, keeps 1.8% of it and gives back
none of the cost on a fast memory); every form that gives `rsort` and
`memcpy` their 1 to 2% on a fast memory loses that. Counting stores in
the buffer does not separate the cases (the hold that matters is with
one store in it), and nor does how long the read has waited. **No form
is better than the rule at every memory, so the rule stays as it is and
nothing in `rtl_ooo/` changed.** Not tried: a rule that knows how late
the memory answers (a count of the cycles between a request and its
answer), which is what the table says the right choice depends on.

## Renaming several

Roadmap X4 (sixteenth run). Up to `DISPATCH_W` (4) instructions are
decoded, renamed and put into the reorder buffer in one cycle: as many
of the fetch unit's four, from the first, as are there and have room (an
entry in the reorder buffer, a free physical register if one is written,
an entry in the issue queue if one is needed). The group ends

- behind its first jump, or its first branch if that is predicted
  taken; **behind a branch predicted not taken it goes on, up to the
  next branch or jump** (`OOO_PAST_NT`, twentieth run, merged in the
  twenty-first; 0: the group ends behind every branch, as it did). One
  prediction is still made a cycle, for the group's first branch or
  jump (slot `kc`), and a second branch or jump waits for the next
  cycle. Dhrystone 186.8 to 176.8 cycles a run, CoreMark 177,606 to
  175,725 an iteration, `qsort` 5%.
  `tests/directed/ooo_past_branch.S`; six injected bugs (`g_*`);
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
misprediction left for retirement). (Since the thirtieth run one store
among them may retire too, into the store buffer: "A second store a
cycle".) The group ends at the first entry that is not, or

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

## Several of this core

*(Roadmap X9, begun in the forty-second run, 2026-12-14, on the branch
`claude/wip-ooo-mp`. The state of it is at the end of this section.
Through the forty-third run none of it had been through `make check`;
the forty-fourth run put the branch through the gate, and `PROGRESS.md`
(forty-fourth run) says how that ended and whether it was merged.)*

Two or four of these cores on the shared data bus of `rtl_mp/mp_bus.v`
(docs/MP.md), as the pipelines are: one request accepted a cycle, a lock
for the atomic instructions, and every core shown the word of every
other core's write in the cycle the bus accepts it (`mp_snoop_valid`,
`mp_snoop_word`). The pipeline needed that only for its reservation.
This core keeps copies of memory and gives loads their values long
before they retire, so it needs it for four things more.

### What the caches' protocol is, and is not

The roadmap asks for "a protocol of the MSI/MESI kind". **This is not
one, and the reason is how this core's caches were built.** Both levels
are copies and never the only place a value is: every store goes to the
bus (write-through; "The data cache"). So no cache ever holds a word
memory does not, there is no Modified state, and no core ever has to be
asked for a word. What is left of a protocol is two states a word,
valid and invalid:

- a word becomes valid by a read of memory, or by this core's own store
  of all four bytes;
- **another core's write to it makes it invalid** (the snoop), in the
  data cache and in the second level, and an answer that is on its way
  for it (a load's read, a refill's, a prefetch's, a fetch through the
  second level) is not kept: it may be older than the write;
- this core's own write changes it in place, as before.

What an MSI or MESI protocol would add is silence: a core that holds a
line exclusively writes it without the bus. Here every store of every
core is a request on the one bus, and with four cores storing that bus
is what limits them. To get the silence the caches would have to become
the place where a word lives (write-back), and everything that reads
memory past them (the page-table walker, the fetch unit, the
testbenches' comparison of memory) would have to ask them. That is a
different cache, not an addition to this one; it was not begun. The
speed-up table, when it exists, is the measure of what the simple
protocol costs.

The second level is **per core**, inside the core's module, because
that is where it is. A second level shared by the cores would sit behind
the shared bus; whether it would pay has not been measured.

The instruction cache is not told of other cores' writes (through the
second level its refills are, above). Code written by one core and run
by another needs FENCE.I on the core that runs it, which is what the
architecture says of FENCE.I anyway: it is one hart's.

### Which memory model: total store order

Each core has its store buffer ("The store buffer"). A store that has
retired on core A and is still in A's buffer has happened for A (its
loads find it in A's data cache) and has not happened for core B. That
is not sequential consistency. It is **TSO**: every core's stores reach
memory in program order (the buffer is first in, first out, and nothing
else of the core's goes to the bus while it holds anything), a core
reads its own buffered stores, and, by the rule below, a core's loads
read memory in program order. RVWMO, which is all RISC-V asks, allows
more than TSO; nothing here uses the difference. A program that needs a
store seen by the others before it goes on uses an atomic instruction
or FENCE ("FENCE", below).

### Loads made again

A load gets its value when it executes, perhaps sixty instructions
before it retires. If another core writes the word in between, and the
load retired with what it has, then an older load of the same core that
executes later would read the newer value: two loads of one word, the
younger one seeing the older state. No memory model permits that. So,
in the cycle the bus accepts another core's write to a word, every load
of this core that has not retired and

- has its value (from the cache, from the bus, or from an older store
  of its own), or
- has a read on its way, or is answered in this very cycle,

of that physical word is marked: it is made again when it is the head
of the reorder buffer, by a request on the bus, and everything behind it
is dropped then. That is the mechanism of a load that went past a store
it should have waited for (`r_replay`, "Loads past stores"), with a
second cause. Words are compared, not bytes. A load that retires in the
cycle of the write is not made again: it read before the write.

So a load that retires has read memory as it is in the cycle it
retires, and a core's loads are in program order with respect to every
other core's writes. That is the rule the comparison with the model
rests on (below).

### The atomic instructions

LR, SC and the AMOs are made at the head of the reorder buffer. The core
asks for the bus lock for as long as one of them is the head and makes
none of its requests before it has the lock. Its own store buffer is
written first (the buffer's writes go before everything else of the
core's, lock or no lock), so the atomic instruction acts on memory as
all the core's earlier stores left it. The reservation remembers the
physical word and ends when another core's write to that word is
accepted, as in the pipeline.

### How it is compared with the model

`tb/tb_mp.v` with `-DTB_OOO` (`make OOO=1 BUILD=build/ooo sim-mp`). The
pipeline's argument, that the order of the trace's lines is the order of
the accesses, does not hold here: a store is written after it retires, a
load retires long after it read. So:

- **The model has store buffers** (`ref/rv32_ref.c`, `+tso=1`): every
  hart has a first-in-first-out buffer of stores; a read takes each byte
  from the youngest store in the hart's own buffer that has it, else
  from memory.
- **The testbench writes the order** (`+order_out`), one line per event:
  `<hart>` a step, `<hart> s` a step that is a store into the buffer,
  `<hart> w` the oldest store of that hart's buffer is written. Within a
  cycle: the instructions that retired in the cycle before, then the
  request the bus accepted in the cycle before: `w` for a store buffer's
  write; a step for the instruction at the head of that core's reorder
  buffer when its access is accepted (a store written from the head, SC,
  LR, a load made at the head; for an AMO its write). Such an
  instruction has no step when it retires.
- The model decides nothing about time and everything about values: it
  is an ERROR if a step marked `s` is not a store to RAM, if a store is
  written to memory while the hart's buffer holds one, or if a `w` finds
  the buffer empty.
- The model's trace is in the order of the steps, the testbench's in the
  order of retirement: **every hart's own lines are compared**, all of
  them, in order (`scripts/run_mp.py --ooo`).

The first run of `ipi` showed the one thing I had wrong: I gave an AMO
its step at its first access, the read. Between the read and the write
the other cores are locked off the bus, but their loads that already
have the old value go on retiring, rightly, and the model, having made
the whole AMO at the read, said they should have read the new one. The
step is at the write.

What the comparison does not cover: accesses that span two words and
code written by another core (as with the pipelines); and it trusts the
three signals it reads inside each core to say which request is whose
(`req_who`, `hd_fire`, `hs`).

### What has been run (forty-second run)

All of it by hand on the branch `claude/wip-ooo-mp`, on Verilator unless
said, beside the gate on `claude/dev`; **in that run none of it went
through `make check` as a whole** (below; the gate on it is the
forty-fourth run's, `PROGRESS.md`).

- **The programs and the random ones.** `make OOO=1 BUILD=build/ooo
  mp-verilator` (`scripts/run_mp.py --sim verilator --random 0:30
  --ooo`), the ideal memory, no second level: "cores 1,2,4; unmixed and
  mixes 1 to 20: **9 programs and 90 random ones, 747 runs, 0 programs
  failed**" (docs/MP.md has what the programs are; the ninth is
  `tests/mp/peterson.S`, below; with `+mix` a random set of cores is
  kept off the bus in every cycle).
- **Icarus Verilog**, two cores: `hartid`, unmixed and one mix, the same
  RESULT line, trace and order file as Verilator. That is all that was
  run there; `make ooo-mp` asks for two random programs more.
- **A memory that answers after four cycles** (`MEM_LAT` 3), 2 and 4
  cores, the programs with mixes 1 to 5 and 60 random ones: 228 runs,
  none failed. **With mix 6 and four cores `starve` fails there**
  ("RESULT FAIL testnum=1"): its hart 0 counts its reads of a word while
  hart 1 makes 256 stores, and must count fewer than 4,096. On the
  pipeline every read is a turn on the bus and the count measures
  fairness. Here the reads are answered from the cache, one a cycle, and
  use no bus at all, while every one of hart 1's stores waits for
  memory's answer to the one before and for a gap between two cores
  that pass the bus lock to each other: 4,464 cycles on that mix. Hart 1
  is not starved (the run ends); the bound is not this core's. The test
  is as it was. `make ooo-mp-lat` is therefore sixty random programs
  and none of `tests/mp`.
- **The second level with memory after ten cycles** (`OOO_L2=1`,
  `MEM_LAT` 9), 2 and 4 cores, the same 228 runs, **before the caches
  compared addresses (below)**: all passed but `starve` on four cores,
  every mix, for the reason above. **Run again on the core as it is
  (2026-12-17, sixty-eighth run, `7fb184b`, by hand at the lowest
  priority):** `scripts/run_mp.py --sim verilator --harts 2,4 --seeds 0:6
  --random 0:60 --ooo` on a build with `-DOOO_MEM_LAT=9 -DOOO_L2=1`: "9
  programs and 120 random ones, 366 runs, 1 programs failed", the one
  being `starve` on four cores ("RESULT FAIL testnum=1", unmixed and six
  mixes), as before and for the same reason; everything else passed.
- **The SoC with several of this core** (`SOC_MP` with `OOO=1`; `make
  OOO=1 BUILD=build/ooo mp-soc`'s Verilator half): `sw/mpsoc` "harts
  1,2,4: 26 runs, 0 failed (1: 42271 cycles; 2: 84811 cycles; 4: 169657
  cycles)".
- **The operating system** on that SoC: the kernel's 21 tests with 2 and
  with 4 cores ("21 tests ok", 14,231,071 and 14,281,632 clock cycles),
  the short session with both, and the seven sessions at the shell with
  2 and with 4 (all "as expected"). These ran before the caches compared
  addresses. **The sessions at the shell were run again on the core as it
  is (2026-12-17, sixty-eighth run, `7fb184b`, by hand at the lowest
  priority):** `OS_HARTS=2` and `OS_HARTS=4` with `scripts/os_session.py
  --on verilator` on the out-of-order SoC of several cores: all eight
  sessions "as expected" with 2 and with 4 cores. The kernel's tests and
  the short session on 2 and 4 are `make ooo-mp`'s, in the long gate.

### FENCE

The pipeline's decoder calls FENCE a no-op, and for one hart that writes
every store before the next instruction retires it is. This core
retires stores into a buffer, and with a second core that is no longer
nothing: `tests/mp/peterson.S` is Peterson's lock between harts 0 and
1, plain stores and loads with `fence rw,rw` between them, around a
counter that is read, incremented and written back; the lock is a lock
only if each hart's two stores are in memory before it loads the
other's flag. So FENCE now waits at the head of the reorder buffer
until the store buffer has been written (as FENCE.I did already), and
drops nothing. The loads behind it need no holding back: one that read
early is made again if another core writes its word before it retires.
The model is told (`+tso=1`): a FENCE step with stores still in the
hart's buffer is an ERROR. The injected bug `xmp_fence_does_not_wait`
is the core as it was.

A FENCE is now also the first of its group at rename and retires alone,
on one core too: a program that executes FENCE takes a cycle or two
longer than before for each. None of the benchmarks has one; whether
Linux's boot, which has, changes its cycle count I have not looked.

### The speed-up, and what it found

`os/user/par.c` (docs/MP.md, "The speed-up": four processes, once with
work that stays in registers and once with work that loads and stores a
table of 4,096 words in every step; the time in the kernel's ticks of
100,000 cycles), on the SoC of the operating system with 1, 2 and 4 of
this core, the ideal memory, no second level, `BUILD=build/ooo
scripts/os_par.py`:

As first measured (the caches emptying a place whatever address was
there):

| processors | compute, ticks | memory, ticks | the whole run, clock cycles |
|---|---|---|---|
| 1 | 146 | 62 | 29,007,382 |
| 2 | 73 (2.00 times as fast) | 47 (1.32) | 20,097,111 |
| 4 | 37 (3.95) | 50 (1.24) | 16,897,104 |

As it is now (the caches comparing the address):

| processors | compute, ticks | memory, ticks | the whole run, clock cycles |
|---|---|---|---|
| 1 | 146 | 62 | 29,007,382 |
| 2 | 73 (2.00 times as fast) | 38 (1.63) | 19,196,814 |
| 4 | 37 (3.95) | 46 (1.35) | 16,397,146 |

(The pipelines, docs/MP.md: 221, 111 and 58 ticks of compute, 247, 126
and 65 of memory. Four of this core do the memory part in 46 ticks where
four pipelines take 65, and one of this core in 62.)

**The first measurement was the upper table and it was a fault of
mine.** For another core's write I had emptied the cache's place for
that word whatever address was there ("at worst a word of another
address is fetched again"). The four processes' tables are each 16 KiB,
as large as the data cache, so every place of the cache is a place of
every table, and each core's stores emptied the other cores' lines all
the time: four cores were slower than two. Both caches now compare the
address (`x_gone` in `ooo_dcache.v`; the same in `ooo_l2.v`). No test
could have failed on it, since emptying a place is never wrong; the
injected bug `xmp_cache_place_emptied` is the old behaviour and only a
bound on this figure can catch it. **Since the forty-ninth run there
is one** (`make ooo-mp-par`, in `make ooo-mp`; on two cores in the quick
gate's `q-ooo-mp`): the memory part at least 1.45 times as fast on two
cores and 1.3 on four, the part in registers 3.5 on four. Measured that
day (the kernel has grown since the tables above): 2.00 and 1.54 on
two, 3.95 and 1.47 on four; with the injected bug 1.37 and 1.24, so it
fails both. The bounds are close under the figures because the bug is
close under them, and the memory part moves with where the kernel puts
the processes' pages (the tables above, a kernel a page smaller: 1.63
and 1.35, the bug 1.32 and 1.24): a change to the kernel can trip a
bound without anything being slower, and then both are to be measured
again (the Makefile says so at the target).

**Fifty-sixth run (2026-12-16): it went the other way, and the bug got
through.** X11's last step made the kernel a system call larger
(`cpu()`). With that kernel the cores as they are take 75, 40 and 33
ticks for the memory part on one, two and four (**1.88 and 2.27**; the
whole runs 30,207,584, 19,397,033 and 15,197,386 clock cycles), and with
the injected bug 75, 47 and 51 (1.60 and 1.47; 30,207,584, 20,197,468
and 16,897,458): the bug passed the bounds of 1.45 and 1.3, and the
runner said "SURVIVED". The bounds are now halfway between the two
measurements, **1.74 on two cores and 1.85 on four**, and the bug fails
both again ("Injected bugs" below has the runner's verdict). What this
bound is worth, then: it holds for one kernel. The time of one core
moved from 62 ticks (the table above) to 75 with the same core and the
same program, and of four from 46 to 33; a bound on the ratio has to be measured again,
with the bug, after every change to the kernel's size, and the Makefile
now says that at the target. A check that did not depend on the pages'
places (the workload's tables at fixed physical addresses, or a count
of the lines other cores' writes empty) would be the mend; it is not
made.

**Four cores are slower than two on the memory part** (46 ticks
against 38 for the same four processes). The forty-second run guessed
at the reason; the forty-third counted, and the guess was half of it.

### Where the bus's cycles go

`tb/mp_where.vh` (in `tb/tb_soc.v` when `MP_WHERE` is defined, which no
check does) counts for each core, in every million cycles, the reads
and the writes the shared bus accepted from it, the cycles it asked and
was not served, and its writes by bits 13:12 of the address. `make OOO=1
BUILD=build/ooo ooo-mp-where` builds the operating system's SoC with it,
runs `par` and prints the busiest million cycles. In the memory part,
four cores, the ideal memory (the forty-third run, by hand, the same
build and program):

| core | reads | writes | cycles waiting | writes to pages of each quarter of the cache |
|---|---|---|---|---|
| 0 | 126,030 | 126,443 | 743,970 | 63,275 / 500 / 62,328 / 340 |
| 1 | 125,728 | 125,929 | 744,692 | 62,494 / 432 / 62,635 / 368 |
| 2 | 105,828 | 141,182 | 736,455 | 491 / 103,448 / 0 / 37,243 |
| 3 | 85,008 | 163,718 | 739,450 | 39,969 / 391 / 42,650 / 80,708 |

Two things, and the second is the one nobody had guessed:

- **The bus is full.** 999,866 requests in the million cycles; each
  core waits three cycles of four. Every store of every core is a
  request (write-through), and the bus takes one a cycle. The work is
  2,400,000 rounds of a load and a store, so with no reads at all the
  four cores cannot do it in less than 24 ticks: **a speed-up of 2.6 is
  the most this protocol can give this program**, on any number of
  cores. That is the price of the two states, and it is what a protocol
  with an exclusive state would remove.
- **Half of what the bus carries is reads, and they are the loads of
  the table missing the cache**: on cores 0 and 1 a read for every
  write, every load a miss. The data cache is direct-mapped and 16 KiB,
  so a page's place in it is given by bits 13:12 of its physical
  address, four "colours". The kernel gives a forked process its pages
  when it first writes them (copy-on-write), and four processes that
  start together on four cores take their pages from the allocator in
  turn: each gets every fourth page. The last column shows it: the
  16 KiB table of the process on core 0 lies on pages of two colours
  only, so its pages evict each other all the way round, where one
  process alone, or four on one core one after another, get pages next
  to each other, one of each colour, and never miss (one core's time
  does not change with a memory that answers after four cycles: 62
  ticks both ways). Core 3's process has three colours and misses half
  the time. On two cores 38% of the loads miss (130,000 reads to 340,000
  writes a core); two processes share each core there, so one
  process's colours cannot be read from the core's counts, and that
  they take every second page is my inference, not a count.

To tell the two apart, the same run with a data cache of 64 KiB
(`-DOOO_DC_BITS=11`, sixteen colours, so every fourth page has its own):

| processors | memory, ticks, cache of 16 KiB | of 64 KiB |
|---|---|---|
| 1 | 62 | 62 |
| 2 | 38 (1.63) | 33 (1.88) |
| 4 | 46 (1.35) | 26 (2.38) |

and the bus on four cores then carries 247,000 writes and between 500
and 5,000 reads a core in a million cycles: nothing but the stores, one
every cycle. (First in a copy of the tree, then from this branch:
`make OOO=1 BUILD=build/ooo ooo-mp-where WHERE_V=-DOOO_DC_BITS=11`,
the same figures.) **So of the 46 ticks, 20 are the direct-mapped cache
meeting the kernel's allocator, and the rest is the bus, 2 ticks from
its limit.** Which mix of colours the processes get depends on the
cycle each one's first write falls in, so the figure moves with
anything that moves that (with every answer three cycles later four
cores take 41 ticks, less than on the ideal memory; "The table over the
memories").

What would mend each, neither begun: a data cache of two ways (or the
kernel choosing pages by colour, which is the operating system hiding
the cache's fault) for the misses; for the bus, caches that own their
lines (above, "What the caches' protocol is, and is not") or a bus that
takes more than a word a cycle.

### The table over the memories

`make OOO=1 BUILD=build/ooo ooo-mp-table` (not in `make check`: three
builds of the operating system's SoC and three runs of `par` for each
memory; the forty-third run, beside the gate at the lowest priority,
about twenty-five minutes a memory). Ticks of 100,000 cycles; in
brackets the speed-up over one core on the same memory.

| every answer | cores | compute | memory | the whole run, clock cycles |
|---|---|---|---|---|
| the next cycle | 1 | 146 | 62 | 29,007,382 |
| | 2 | 73 (2.00) | 38 (1.63) | 19,196,814 |
| | 4 | 37 (3.95) | 46 (1.35) | 16,397,146 |
| after 4 cycles | 1 | 146 | 62 | 29,012,679 |
| | 2 | 73 (2.00) | 41 (1.51) | 19,702,283 |
| | 4 | 37 (3.95) | 41 (1.51) | 15,903,236 |
| after 10 cycles | 1 | 148 | 63 | 29,324,422 |
| | 2 | 74 (2.00) | 37 (1.70) | 19,315,059 |
| | 4 | 38 (3.89) | 43 (1.47) | 16,214,905 |
| after 30 cycles | 1 | 152 | 73 | 30,806,145 |
| | 2 | 77 (1.97) | 48 (1.52) | 20,696,669 |
| | 4 | 40 (3.80) | 45 (1.62) | 16,792,130 |
| after 30, a second level for each core after 4 | 1 | 148 | 69 | 29,989,640 |
| | 2 | 75 (1.97) | 41 (1.68) | 19,780,037 |
| | 4 | 38 (3.89) | 33 (2.09) | 15,377,460 |

**The last row is of another day and commit** (forty-seventh run,
2026-12-15, `bb43dea`: `make OOO=1 BUILD=build/ooo
OOO_MP_MEMS="m29l2:-DOOO_MEM_LAT=29,-DOOO_L2=1" ooo-mp-table`, 14 min
38 s). The kernel there is a page larger than when the other rows were
measured, and the memory part moves with which pages the processes get
(below), so its 2.09 on four cores is not to be read against the 1.62
above as the second level's gain alone. Prompt wake-ups, printed and
not judged: 0, 26 and 27 of 40.

**One row took a second attempt.**
With every answer after 30 cycles and
two cores, `par` printed what it should and `os_par.py` failed it:
"only 0 of 40 new processes were taken up at once by a processor that
had nothing to run" (`os/user/par.c`, `prompt()`: the parent wakes a
child that waits on a pipe, works for 10,000 empty rounds of a loop and
asks whether the child has ended; on every other memory above it is 40
of 40). **It is the test's measure of "at once", not a late
interrupt:** the same SoC with a `par` whose parent works for 30,000
rounds (a copy outside the repository, by hand) gives 40 of 40, where
an interrupt that did not come would leave it to the free core's own
tick, three times in ten. 10,000 rounds were a third of a tick on the
pipeline; this core does them in about a tenth, and the idle core's way
from the interrupt to the child's exit is longer than that when every
miss costs 30 cycles. That run also gave the figures the row lacks for
two cores the ticks the table has. `par.c` is not changed. `make
ooo-mp-table` now prints that count and does not judge it (`os_par.py
--prompt-not-judged`; `make ooo-mp` and `make os-mp` judge it as
before). The job was stopped by the two hours I had given it, in that
row; the row is from `os_par.py --prompt-not-judged` on the SoCs the
target had built (0 of 40 prompt on two cores, 36 of 40 on four).

What the rows that exist say: the compute part doubles with the cores
on every memory. The memory part does not move with the memory at all
on one core (its loads hit; its stores go through the store buffer),
and on two and four it moves by which pages the processes happen to
get ("Where the bus's cycles go"), not by the memory's latency: 46, 41,
43 and 45 ticks on four cores.

### A second level the cores share

The roadmap asks which pays: a second level for each core, or one that
the cores share. The second exists to be measured against the first
(`OOO_L2S=<n>`: 2^n lines of 32 bytes; no other build has it, and it
is not with `OOO_L2`).

**Where it stands.** `rtl_ooo/ooo_l2s.v`, in `rtl_mp/mp_cores.v`
between the bus the cores share (`mp_bus.v`) and memory, and between
every core's instruction port and memory. The store is the store of
the cache in the core (`ooo_l2.v`): direct-mapped, lines of eight
words, a valid bit a word, addressed by physical word. A read of plain
memory whose word is there is answered there and is not passed on;
everything else is passed on, and memory's answer to a read of plain
memory is kept.

**What is different from a cache in each core:**

- A read on the data side takes its turn on the shared bus whether its
  word is in the cache or not: the bus is in front of it. The cache in
  the core answers its core without the bus. (The instruction ports do
  not go over the bus in either arrangement.)
- There is one copy and it sees every write with its data, in the
  bus's order. So a write changes the word that is there, and nothing
  is emptied because another core wrote; the cores' own second levels
  lose the word (`x_en`). What one core's read brought in, the others'
  reads find.
- Every read of plain memory may be answered there (the retiring
  instruction's own, the page table walker's), not only those a core
  makes ahead of retirement: what it answers is the word as the bus's
  order has it.

**What keeps it right** (the header of `ooo_l2s.v`): a word comes in
only from memory's answer, and only when that comes in the cycle after
the request; a write the bus accepts changes the word in that cycle;
an answer is not kept if its word is written in the cycle of the
request or of the answer; a write that does not come over the bus (the
SoC's neural engine) empties the word. At most one answer goes to a
line in a cycle (two with different tags would leave one's word under
the other's tag).

**The latencies are a model, in the core, as before.** The buses of
the SoC answer in the next cycle, and the memory model in each core
hands the answer on later (`ooo_memlat.v`; "A memory with a latency").
With the shared cache each answer says whether the cache gave it
(`ibus_rsp_fast`, `dbus_rsp_fast`: two ports the core has only in this
build), and `ooo_memlat2.v` hands the cache's on `OOO_L2_LAT` cycles
after it came and memory's `OOO_MEM_LAT` cycles after, in the order
they came, since the core knows whose an answer is by counting: the
cache's answer behind one of memory's waits for it, as in
`ooo_l2_side.v`. So a word in the shared cache costs a turn on the bus
and `OOO_L2_LAT` + 1 cycles; in the core's own it costs
`OOO_L2_LAT` + 1 cycles and no turn.

**The checks** (`make OOO=1 BUILD=build/ooo ooo-l2s`):

- `tb/tb_l2s.v`: the cache by itself, three instruction ports and the
  data bus asking at random, a write behind its back now and then, a
  reset half way with all of memory changed. Every answer must be the
  word memory held when the request was accepted, in the next cycle,
  marked as the cache's only if it may be and was not also passed on.
- `tb/tb_memlat2.v`: the model of the two latencies by itself, six
  pairs of latencies, against a queue kept in the testbench: every
  answer in its cycle and in order.
- 2 and 4 cores with a cache of sixteen lines and memory after ten
  cycles: forty random programs against the model.
- The operating system's kernel tests and short session on two cores
  (memory after 30 cycles, a shared cache of 2^13 lines).

Forty-eighth run (2026-12-15): the whole target passes (both
testbenches on both simulators; 80 random programs, 160 runs, on 2 and
4 cores; the kernel's 22 tests in 25,596,039 cycles and the short
session). Since the forty-ninth run it is in the long gate (`make ooo`,
piece 3 of `scripts/gate.sh --long`; 7 min 6 s by itself with one other
job beside it), and the quick gate has its share (`q-ooo-l2s`, in
`q-ooo-mp`: both testbenches whole, 2 cores with 20 of the random
programs). `make lint` has the SoC with 2 and 4 of this core with the
shared cache, and with 2 without it.

**Its injected bugs** (`tests/ooo_mutants.txt`, `l2s_`, 24 of them: 20
in the cache, 4 in the model of the latencies). By hand, each against
the testbench of its file on Icarus Verilog: **24 of 24 fail it, the
unchanged files pass.** As the testbench first stood, two passed: an
answer with an error kept (the words that answer with an error were
hardly ever read twice; eight of them are now read one time in 32) and
the cache used before its lines are cleared after a reset (the
testbench had one reset, at the start, when nothing is there; it now
resets the cache half way and changes all of memory in that cycle). A
25th, an answer kept before the lines are cleared, changed nothing (the
line is cleared afterwards) and is not listed. **Through
`scripts/run_mutants.py`** (`--ooo --match '^l2s_'`, which judges by
the whole of `make ooo-l2s`; forty-ninth run): **24 of 24 caught.**
Nothing is injected into the wiring in `mp_cores.v` or into the core's
two ports, which only a bound on the figures below could catch.

**The measurement** (`make OOO=1 BUILD=build/ooo ooo-mp-table-l2s`,
with `OOO_L2S_BITS=15` for the larger; the parallel workload as in
"The table over the memories", memory after 30 cycles, either second
level after 4; ticks of 100,000 cycles, in brackets the speed-up over
one core, which has its own second level in every row):

| second level | cores | compute | memory | the whole run, clock cycles |
|---|---|---|---|---|
| (one core, its own, 2^13 lines) | 1 | 148 | 69 | 29,989,640 |
| one for each core, 2^13 lines each | 2 | 75 (1.97) | 41 (1.68) | 19,780,037 |
| | 4 | 38 (3.89) | 33 (2.09) | 15,377,460 |
| shared, 2^13 lines | 2 | 75 (1.97) | 40 (1.73) | 19,774,572 |
| | 4 | 39 (3.79) | 47 (1.47) | 16,778,458 |
| shared, 2^15 lines | 2 | 75 (1.97) | 40 (1.73) | 19,774,376 |
| | 4 | 39 (3.79) | 43 (1.60) | 16,374,702 |

The rows for one each are the forty-seventh run's (`bb43dea`; "The
table over the memories"); the shared rows are of the forty-eighth, on
the branch `claude/wip-ooo-l2s`, whose kernel and one-core figures are
the same (29,989,640 cycles on both days). Prompt wake-ups, printed and
not judged: 40 of 40 on two cores and 39 and 40 of 40 on four with the
shared cache (0 of 40 on one core, where the figure means nothing).

**What it says: one for each core, with this bus.** On two cores the
two arrangements are the same to a tick. On four the shared cache
loses a third in the memory part (47 ticks against 33) and a tick in
the compute part, and making it four times as large, as large as the
four cores' own together, gives back four ticks of the fourteen: it
is not the size. **Why, as far as it was looked into:** the one thing
the shared cache cannot do is answer without the bus, and "Where the
bus's cycles go" found the bus full on four cores in the memory part,
half of what it carries being loads that miss the first level; with a
cache in each core those loads stay off the bus when the word is
there, with the shared one each takes a turn. That the turns are the
whole of the difference is an inference from those two findings: the
bus's counters (`make ooo-mp-where`) were not run with the shared
cache. What the shared cache has for it (no word lost to another
core's write, one core's reads found by the others) does not weigh
against that on this workload. So the core keeps `OOO_L2`, and
`OOO_L2S` stays as the measured alternative.

### Injected bugs

### The final sweep (2026-12-17): every list's last verdict

All 285 bugs of `tests/ooo_mutants.txt`, each by its last verdict through
`scripts/run_mutants.py --ooo` (with the baseline passing in the same
run). For each name, its run, date, commit, the check that caught it and
its verdict before: `docs/ooo-mutant-verdicts.tsv`. A list here is the
names' prefix. **Every commit named has `rtl_ooo/` as it is today** apart
from `ooo_l2s.v`, `ooo_memlat2.v` and 28 lines under `` `ifdef OOO_L2S ``,
which X9 added later and the default build does not have (`git diff
--stat <commit> 515a768 -- rtl_ooo/`: empty for `2601f19`, `a88f4b4`,
`2e8bc3f`, `3f8a909`, `abe6e5e`, `5a073b1`, `6e925bf`, `claude/wip-ooo-l2s`; those
three files only for `9012195`, `b811bf9`, `f371760`). The `l2s_` list
is judged on the build with `OOO_L2S`, as the branch it was run on had
it, whose `rtl_ooo/` is today's.

| list | bugs | last judged on (commit: how many) | caught | survived |
|---|---|---|---|---|
| `o_` | 71 | `5a073b1`: 71 | 71 | 0 |
| `s_` | 8 | `5a073b1`: 5, `9012195`: 2, `2601f19`: 1 | 8 | 0 |
| `g_` | 6 | `5a073b1`: 6 | 6 | 0 |
| `f_` | 9 | `5a073b1`: 9 | 9 | 0 |
| `d_` | 15 | `5a073b1`: 14, `2601f19`: 1 | 15 | 0 |
| `st_` | 6 | `5a073b1`: 6 | 6 | 0 |
| `ml_` | 6 | `5a073b1`: 6 | 6 | 0 |
| `sb_` | 13 | `5a073b1`: 13 | 13 | 0 |
| `rf_` | 7 | `5a073b1`: 7 | 7 | 0 |
| `fp_` | 5 | `5a073b1`: 1, `9012195`: 4 | 5 | 0 |
| `fl_` | 10 | `9012195`: 8, `2601f19`: 1, `6e925bf`: 1 | 10 | 0 |
| `pf_` | 2 | `2601f19`: 2 | 2 | 0 |
| `l2_` | 15 | `2601f19`: 11, `a88f4b4`: 4 | 15 | 0 |
| `bt_` | 9 | `2601f19`: 4, `b811bf9`: 5 | 8 | 1 (`bt_stack_behind_call`) |
| `mp_` | 15 | `b811bf9`: 9, `f371760`: 6 | 15 | 0 |
| `md_` | 12 | `f371760`: 10, `3f8a909`: 2 | 12 | 0 |
| `ld2_` | 22 | `3f8a909`: 21, `abe6e5e`: 1 | 22 | 0 |
| `st2_` | 16 | `515a768`: 16 | 16 | 0 |
| `stf_` | 1 | `515a768`: 1 | 1 | 0 |
| `xmp_` | 13 | `a88f4b4`: 12, `2e8bc3f`: 1 | 13 | 0 |
| `l2s_` | 24 | `claude/wip-ooo-l2s`: 24 | 24 | 0 |
| all | 285 | | 284 | 1 |

**The survivor, and the name it replaced, explained (neither changes a result).** The table is of the file as it is today, whose `fl_` list has `fl_parked_in_wake_cycle` (caught by `directed`, main builder's sixty-fifth run, on `6e925bf`) where `fl_parked_forever` was; until 2026-12-18 its row was the old name's (9 caught, 1 survived) and the whole 283 and 2:

- `fl_parked_forever` (twice through the runner, 2026-12-14 and
  `2601f19`): it takes `&& !rf_wake` from `m_park`, but the queue's line
  sets a load aside under `(m_park && ...) && !rf_wake`, the same term
  again, so no load is set aside in a cycle of a wake with or without it;
  its one other effect is the order of a refill's reads, whose answers
  are told apart by their word. Judged no fault by the main builder by
  reading (PROGRESS.md, sixty-fourth run, 4; `REQUESTS.md` 5); the bug
  that was meant, `fl_parked_in_wake_cycle`, is in the file in its place
  since the sixty-fifth run and is caught by `directed` (`REQUESTS.md`,
  "Done", item 5). The file's 285 names now have it where
  `fl_parked_forever` was (kept there as a comment), so of the 285 in
  the file today 284 are caught and one, `bt_stack_behind_call`, is the
  explained survivor below.
- `bt_stack_behind_call` (`b811bf9`): costs only time, and only when a
  trap or interrupt drops everything just behind an instruction renamed
  behind a call in the call's group; a return is then predicted wrong
  once. No benchmark with interrupts has a budget (the twenty-fifth run's
  table below).

Judged no fault and taken out of the file are written there as comments
with the reason. `st2_not_held`, which survived the runner on `908b43f`
and was caught by hand by a budget, is caught through the runner on
`515a768` by `bench`.

In `tests/ooo_mutants.txt`: thirteen in the core and the data cache
(names `xmp_`; the runner tries them on `make mp-verilator` with
`OOO=1`, then on `make ooo-mp-lat`) and four in the second level
(`l2_other_core_...`).

**The runner, first pass** (`scripts/run_mutants.py --ooo --first
--match '^xmp_'`, eleven bugs, the ideal memory only, its baseline
passing): "9 of 11 caught, 2 survived". Caught by `mp-verilator`:
`xmp_no_lock`, `xmp_lock_dropped`, `xmp_cache_keeps_word`,
`xmp_load_not_made_again`, `xmp_read_under_way_kept`,
`xmp_load_of_the_cycle_kept`, `xmp_resv_not_ended`, `xmp_hartid_zero`,
`xmp_fence_does_not_wait`. Survived: `xmp_stale_answer_cached` and
`xmp_refill_keeps_word`, and rightly: with a memory that answers in the
next cycle an answer is never on its way while another core's write is
accepted, except in the one cycle the cache's own rule covers. *(The
RTL changed under this pass: the caches' comparison of the address went
in while it ran, and each bug is applied to a copy made when its turn
comes. The baseline was the RTL before that change. The catches stand
as catches; the pass should be made again on the RTL as it is.)*

**Second pass**, on the RTL as it is, with `make ooo-mp-lat` as the
second check and the baseline passing both: `xmp_stale_answer_cached` and `xmp_refill_keeps_word` **caught, both
by `ooo-mp-lat`** (and not by `mp-verilator`, again). `xmp_answer_of_the_cycle_cached`
was third in the list and had not been judged when the run ended.

`xmp_cache_place_emptied` (forty-ninth run): through the runner it
passes `mp-verilator` and `ooo-mp-lat`, as it must (emptying a place is
never wrong), and with the bounds first tried (1.2 on four cores, none
on two) it passed `ooo-mp-par` too: "SURVIVED", 1.37 and 1.24. With the
bounds as they are now it fails that target, by hand (the bug in a copy
of `rtl_ooo/`, `OOO_DIR=<copy>`): the runner was not run again on it.

**Third pass, all seventeen, fifty-sixth run (2026-12-16), on the RTL
as it is (`a88f4b4`; nothing under `rtl_ooo/` has changed since).**
Two goes of the runner, because the first had the wrong baseline:

- `scripts/run_mutants.py --ooo --first --beside -j 2 --match
  '^(xmp_|l2_other_core_)'`: "16 of 17 caught, 1 survived". **The four
  `l2_other_core_...` caught by `make ooo-l2`** (`tb/tb_l2.v`), which
  is the runner's verdict where the paragraph below has them by hand.
  The survivor was `xmp_cache_place_emptied`: the speed-up's bounds no
  longer caught it ("Several of this core", "Fifty-sixth run": the
  kernel had grown). And with the two kinds of bug in one list the
  runner's baseline is the single core's (official tests, directed,
  random and the rest), not `mp-verilator`, `ooo-mp-lat` and
  `ooo-mp-par`: the unchanged RTL was not put through the checks that
  caught the thirteen. For the four of the second level no go of the
  runner does that: `ooo-l2` is not among its baseline's checks; the
  unchanged files pass `make ooo-l2` in both gates.
- So again, `--match '^xmp_'` alone, with the bounds raised to 1.74 and
  1.85 (`906af11`): **the unchanged RTL passes `mp-verilator`,
  `ooo-mp-lat` and `ooo-mp-par` in the same machinery** (1.88 and 2.27),
  and then "12 of 13 caught, 0 survived, 1 broken". Caught by
  `mp-verilator`: `xmp_no_lock`, `xmp_lock_dropped`,
  `xmp_cache_keeps_word`, `xmp_load_not_made_again`,
  `xmp_read_under_way_kept`, `xmp_load_of_the_cycle_kept`,
  `xmp_resv_not_ended`, `xmp_hartid_zero`, `xmp_fence_does_not_wait`,
  `xmp_answer_of_the_cycle_cached` (this one had never been judged).
  Caught by `ooo-mp-lat` and not by `mp-verilator`:
  `xmp_stale_answer_cached`, `xmp_refill_keeps_word`. "Broken" was
  `xmp_cache_place_emptied`: it failed `ooo-mp-par` as it should
  ("BELOW the least allowed on two cores (memory 1.74)", 1.60; "BELOW
  the least allowed (3.5, 1.85)", 1.47), and the runner did not know
  that target's lines as a sign that the check had run.
- The runner taught the line, and that one bug again with its baseline
  (`--match '^xmp_cache_place_emptied'`, 03:34 to 03:51 UTC): the
  unchanged RTL passes the three checks, and "CAUGHT
  xmp_cache_place_emptied by par", "1 of 1 caught". That line of the
  runner is on the branch `claude/wip-runner-par` (`2e8bc3f`), not yet
  through the gate.

**So: seventeen of seventeen caught**, the thirteen `xmp_` after a
baseline through their own three checks.

The second level's four against `tb/tb_l2.v` (which now has another
core writing behind the cache's back, at least 500 times a case), by
hand on the RTL as it is: all four fail it ("wrong word or error bit"),
and the unchanged files pass. An earlier fourth changed nothing (a
guard that the statement after it made redundant); the guard went and
the bug with it.

### Not done

- What "Where the bus's cycles go" found is measured and not mended:
  the direct-mapped data cache, and the bus of one request a cycle.
- The bus's counters were not run with the shared second level ("A
  second level the cores share"), and nothing is injected into its
  wiring in `mp_cores.v`.
- The operating system's graphics, filesystem and Lua tests on several
  of this core.
- Icarus Verilog beyond the one program above.
- Whether the write-through protocol should give way to a real MESI.
  The table above is the argument for it; it is a new data cache.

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

Since the twenty-second run the reads of a refill ("The refill of a
line") carry the same mark: they belong to no instruction either. The
testbench was not changed for them. It still holds both buses to one
request at a time; the requests that are under way together are so in
the memory model inside the core, whose answers the testbench compares
with the bus's, cycle for cycle.

## What has been run

`make ooo`, which `make check` runs. In the eighteenth run, on the
wide core with the data cache, it printed, with nothing failing (the
numbers are that run's; in the nineteenth it passed again, with 71
directed tests, and the two builds marked as new; in the twenty-first,
on the merged core, with 73 directed tests, the benchmarks at the new
budgets with `returns` among them, and the 21 kernel tests in
15,826,927 clock cycles):

| part of `make ooo` | what passed |
|---|---|
| `isa isa-iverilog` | 78 of 78 official tests (rv32ui, mi, um, ua, uc), traces compared with the reference model, on both simulators |
| `directed` | 70 of 70 directed tests on both simulators |
| `random coverage` | 200 of 200 random programs with interrupts match the reference model on both simulators (604,745 instructions, 16,960 interrupts); every coverage bin that is not waived is hit |
| `stall` | all of the above again with random bus wait states, on both simulators (the random programs: 657,454 instructions, 20,740 interrupts) |
| `mulslow norvc` | official, directed and random again with the four-bit multiplier and no branch prediction, and on a build without C with the one-bit multiplier (77 official, 72 directed, 200 random) |
| `smode` | the supervisor build: 146 of 146 official tests (with the `v` environment), 69 directed, 200 random programs, 200 random paging programs (1,842,611 instructions, 33,052 interrupts) with and without wait states, on both simulators; on Verilator again with a TLB of two entries |
| `ooo-rob64` | the core with a reorder buffer of 64 entries: the 78 official tests on both simulators, the directed and 200 random programs with and without wait states on Verilator |
| `ooo-late` | new in the nineteenth run: the core that acts on a mispredicted branch only when it retires (`OOO_EARLY=0`), through the same as `ooo-rob64` |
| `ooo-memlat` | new in the nineteenth run: the memory model's own test on both simulators, then the core with every answer three cycles later, through the same as `ooo-rob64` |
| `soc-test` | the four C programs on the SoC, with and without compressed code, UART output compared (`strtest` on Icarus: 1,126,804 clock cycles) |
| `ooo-bench` | Dhrystone, CoreMark, the eight small benchmarks and `calls` with verified results, cycle counts within the budgets `ooo` and `ooo-fast` of `tests/perf_budget.txt` |
| `ooo-os` | the operating system on the SoC with this core: the 21 kernel tests (22,777,035 clock cycles in the nineteenth run), the boot, the 7 sessions typed at its shell and the 5 sets of pictures (115 pictures) that are run on the RTL, each as expected |

(The random programs' instruction counts differ from the one-wide
core's. Interrupts are timed in clock cycles there, so a core that is
further along when one arrives runs a different number of instructions;
I take that to be all of it and did not look further.)

**Twenty-sixth run:** the parts are the same with the multiplier's
pipeline in every build but three ("The multiplier", "The builds"),
78 directed tests on the default build (`ooo_mul` is new), and one new
part, `ooo-mulp`: the official, directed and random tests with and
without wait states on Verilator, on the core with a multiplier of
eight cycles and of one. `ooo-bench` has a fifth configuration,
`ooo-iter`.

Not run on this core: Lua's test suite and the Lua session, the
filesystem's stress test as a separate run, the sessions on Icarus,
anything on a netlist, and the formal checks (riscv-formal runs on
`rtl/rv32_core.v` only; one attempt on this core did not finish, see
"Left open after X1").

## Linux on this core

*(Twenty-first run; `REQUESTS.md` 1 and 2 asked.)* The backup builder's
Linux (`docs/LINUX.md`) booted on this core to BusyBox's shell and then
lost typed bytes (13 on the core of 2026-12-09; on the merged core of
this run the session stopped at its line 42, a line's newline lost), by
the UART's overrun flag, first noticed in Linux's idle loop. The
question was whether this core takes a pending machine interrupt
promptly in supervisor mode. It does; the bytes are lost to arithmetic.
Measured with counters in a copy of the core (not kept), over the whole
boot and session each time:

- **An interrupt that is pending and enabled is taken within 40
  cycles, every time** (the longest wait was under 41 cycles; 383
  receive interrupts).
- The testbench's UART is ten times faster than the board's (4 clock
  cycles a bit) and it types with 300 cycles between characters: **a
  character every 341 cycles**. (The comment in
  `linux/opensbi/platform.c` says 2,340, which is the board's rate.)
- **OpenSBI's receive interrupt takes 293 cycles on this core from the
  trap to the return (median of 383; 400 to 421 for the first character
  of a line, when its code and stack are not in the caches), and reads
  the byte 157 cycles after the trap** (198 cold). That leaves 48 cycles
  in 341.
- The loss, cycle by cycle: a receive interrupt returns; within 46
  cycles Linux is in machine mode again for something else (an SBI call
  or an emulated `rdtime`; the interrupt is masked there); the next
  character arrives; 239 cycles later machine mode returns and the
  interrupt is taken at once; its read comes 157 cycles after that, 55
  cycles after the character behind it has arrived and been dropped.

So nothing is wrong with interrupts, and nothing would be lost at the
board's rate: **typed with 2,300 cycles between characters (a character
every 2,340, as 115,200 baud on the 27 MHz board), the same core boots
the same image, runs the whole session with the output the reference
model gives, loses no byte and powers off after 142,676,690 clock
cycles** (the pipeline: 177,474,670 at the faster typing). The pipeline
gets through at 341 cycles because its handler happens to fit; that is
luck of the same kind, not a property (`REQUESTS.md` 2 saw it lose
bytes with another image).

What is this core's to answer for: little that was measured. Warm, the
handler retires something in 284 of its 293 cycles, so it is not
waiting for memory; it is OpenSBI's path from the trap to the platform's
handler and back that is that long (how many instructions was not
counted). Cold it takes some 110 to 130 cycles more, a word a request
for what is not in a cache, which the refill of lines (the plan below)
would shorten.

On the branch `claude/wip-uart-pause` (not through the gate): the
testbench takes `+uart_pause=<n>`, and `scripts/linux_boot.py --on ooo`
types with 2,300.

**Run again on today's core and image (backup builder, 2026-12-17, by
hand, not in a gate):** `scripts/linux_boot.py --on ooo` with the image
of `docs/LINUX.md`, "Measured" (md5 `3b17def2...`, Lua, the SLIP
exchange, no legacy ptys) and its 26-line session: booted to the shell,
26 lines typed, the output the reference model gives, 0 bytes lost,
powered off after **197,448,552 clock cycles** (the pipeline: 227,496,555
on the same image; both include the 30 million cycles of silence before
the host's frame).

**Four of these cores under Linux (backup builder, 2026-12-17, by hand,
not in a gate):** `make linux-smp-ooo` on today's four-hart image, its
session ending `poweroff -f`: 4 CPUs brought up, the session the model's,
powered off after **79,742,068 clock cycles**, the four jobs at once 3.25
times as fast as one after another (`docs/LINUX.md`, "Several harts").

## Injected bugs

**Thirtieth run (2026-12-12): sixteen for the second store a cycle
(`st2_*`); 243 bugs in the file.** All tried by hand, on the branch
`claude/wip-ooo-st2`: each put into a copy of `rtl_ooo/`, then the
directed tests, the same with wait states, both again on the build with
a latency of three, and the random programs, until one failed. **Not
through the runner** (`scripts/run_mutants.py --ooo --first --match
'^st2_'` is owed; the machine was running the gate), and the two that
only the budgets can tell were judged by figures measured in this run,
not by a run of `make ooo-bench` on the bug.

| the bug | caught by |
|---|---|
| `st2_any_address` (it goes into the buffer whether or not the cache has its line) | `amo_irq`, `dev_registers`, `irq_masked` and others: the testbench (a store to a device went into the buffer) |
| `st2_overflow` (... when the buffer is full) | `ooo_store2` with wait states (its burst of twenty-four stores), the testbench: a write from the buffer is not the next retired store's. Before the store was held back behind a refill, `ooo_predict` and `ooo_store_buffer` caught it too; with that they no longer fill the buffer, and it survived until the burst was written |
| `st2_room_without_head` (the room is counted without the head's store of the same cycle) | the same |
| `st2_not_known` (... though it is not one known word) | `misaligned`, `pmp_tor` |
| `st2_cache_not_written` (not written to the data cache) | `ooo_dcache`, `ooo_dcache_race` |
| `st2_cache_older_lost` (two stores to one word in a cycle: the younger's bytes over the word as it was) | `ooo_store2`, `ooo_store_buffer` |
| `st2_cache_word_not_new` (... the younger does not see that the older has just put the word into the cache) | `ooo_store2` only, and only since its lines have a word or two in the cache and its pairs retire together: it survived the first two forms of the test |
| `st2_cache_part_word` (a second store of part of a word puts the word into the cache) | `ooo_prefetch`, `ooo_refill` |
| `st2_cache_gone_ignored` (it changes a word of a line an answer from memory takes for another address in that cycle) | `ooo_store2` only (case D with a store of a byte and nothing behind it). It survived five forms of that case: the load's read was timed by a chain of multiplications taken to be three cycles each (they are four in a chain), then the store wrote a whole word (which holds the line against the answer), then the pair's second store took the line back before the word was read |
| `st2_fill_over_write` (a read's answer kept although the second store wrote the same word in its cycle) | `ooo_store2`; `ooo_refill` with wait states |
| `st2_buffer_same_place` (put where the head's store of the same cycle goes) | `fencei_next_insn`, `ooo_refill`, `ooo_store2`: the testbench |
| `st2_buffer_not_counted` (not counted among the buffer's) | `amo_pipeline`, `bus_request_stable`: the testbench (a request made while a retired store has not been written) |
| `st2_stale_fill` (the answer to a read the second store has overtaken is kept) | `ooo_store2` only (case G) |
| `st2_refill_not_told` (a refill still brings a word the second store has written) | `ooo_prefetch`; `ooo_refill` with wait states |
| `st2_never` (no second store) | no test; **the budgets**: `rsort` 56,216 cycles against 50,887 allowed (the build with `OOO_ST2=0`, which is this bug) |
| `st2_not_held` (not held back behind a refill) | no test; the budgets: `memcpy` behind the second level 19,874 cycles against 19,825 allowed (+0.5% there, not 2, for this bug; the figure is the build's before the rule was written) |
| `sb_never` (no store ever goes into the store buffer; of the nineteenth run) | given a second fragment, so that it still means what it says: the second store does not go either. Not tried again. |

Two of the nineteenth and twenty-fourth runs' bugs had a fragment this
change rewrote, and were rewritten to mean the same
(`d_fill_over_write`: the first write no longer stops the answer;
`fl_write_does_not_wake`: neither write wakes). Not tried again.
Four more were written for the second store and taken out, because no
program can tell them from the design ("A second store a cycle", "Not
done").

**Twenty-eighth run (2026-12-12): twenty-three for the second load a
cycle (`ld2_*`, `s_ld2_other_page`); 227 bugs in the file.** All tried
by hand (the bug put into a copy of `rtl_ooo/`, `OOO_DIR=<copy>`; `make
directed-verilator`, on the supervisor build for the one that needs
paging; `make ooo-bench` for those that change no result). **None has
been through the runner.** Three older ones were rewritten because
their lines changed (`pf_never`, `pf_loads_one_word`,
`s_pf_virtual_page`: the same bugs).

| bug | what fails with it (by hand) |
|---|---|
| `ld2_together_not_seen` (the second load does not look at the store whose address the memory port takes in the same cycle) | `ooo_store_split`, `ooo_past_branch` and others (the trace differs) |
| `ld2_together_bytes` (... looks, and goes although the store writes bytes of its) | `ooo_store_split`, `ooo_past_branch` |
| `ld2_together_two_words` (... goes although the store is over two words) | `ooo_mdp`, `ooo_store_split` |
| `ld2_older_store_missed` (an older store to its word in the reorder buffer is not found) | `ooo_store_buffer`, `ooo_store_split` |
| `ld2_older_store_part` (an older store's data taken though it does not write all the bytes) | `ooo_store_buffer`, `ooo_store_split` |
| `ld2_older_store_no_data` (... before the store has its data) | `ooo_load2`, `ooo_store_split` |
| `ld2_past_amo` (ahead of an AMO or SC) | `ooo_load2`, `amo_pipeline` |
| `ld2_not_marked` (went ahead of an unknown store and is not marked) | `ooo_mdp`, `ooo_past_branch` |
| `ld2_word_not_kept` (its word is not left for a later store's search) | `ooo_store_split`, `ooo_past_branch` |
| `ld2_two_words` (a load over two words made from its first word) | `ooo_load2`, `bus_request_stable` |
| `ld2_device` (an older store's data taken for a word that is not plain memory) | `ooo_load2` only. It survived the first form of that case, in which the read of the device register was not the second load of its cycle |
| `ld2_pmp_ignored` (not checked by PMP) | `ooo_load2` only (`FAIL testnum=1`: no trap) |
| `ld2_pmp_not_written` (the second PMP checker is not written to) | `ooo_load2` only |
| `ld2_lanes`, `ld2_extend` (the bytes not moved down; extended by the other load's width) | `ooo_refill`, `ooo_store_split` and five others |
| `ld2_not_woken` (what waits for its result is not woken) | `ooo_store_buffer`, `ooo_store_split` (TIMEOUT) |
| `ld2_stays_queued` (stays in the issue queue) | `bus_request_stable` (TIMEOUT) |
| `s_ld2_other_page` (takes the frame the TLB port shows though its page is another) | `smode_load2`, `smode_prefetch` (the supervisor build) |
| `ld2_table_ignored` (a second load the table says should wait goes ahead) | no test; **the budgets**: Dhrystone 85,876 cycles against 80,023 allowed, `towers` 2,205 against 1,984 |
| `ld2_never` (no second load is made) | no test; the budgets: `towers` 2,854 against 1,984, `rsort` 66,503 against 57,340, `qsort` 69,424 against 68,286 |
| `ld2_prefetcher_not_shown` (the prefetcher is not shown the second load) | no test; the budgets: `memcpy` 8,991 against 8,929 (by 0.7%) |
| `ld2_prefetch_not_kept` (a prefetch that could not start is not kept) | no test; the budgets: `memcpy` 8,988 against 8,929 (by 0.7%) |
| **`ld2_shown_twice`** (an access that waits at the memory port is shown to the prefetcher again) | **nothing: a survivor.** `make ooo-bench` passes with it in all five configurations: `memcpy` 8,775 cycles (8,754 without the bug), 8,845 after four cycles (8,707; the budget is 8,881), 19,747 behind the second level (19,729); and `vvadd` is *better* with the bug at two memories (1,054 against 1,067 after four cycles, 2,255 against 2,301 behind the second level; 1,010 against 1,003 on the SoC's memory). So the bit that says "shown" is worth 1.6% on one benchmark at one memory now that a request is kept, and costs 2% on another: it stays because the table is then told the truth, and that is all that can be said for it. **Caught since the fifty-first run** by a budget for `vvadd` with every memory answer nine cycles later (`ooo-lat9`, 1,096: 1,075 measured, 1,100 with the bug; the usual 2%), tried by hand on the two simulators built for it (`OVER BUDGET (ooo-lat9) vvadd: 1100 cycles, budget 1096`; the unchanged core passes); through the runner the bug had survived once more just before (baseline passing), with `memcpy` at 9,214 against 9,114 there, inside its budget |

**Twenty-seventh run (2026-12-12): twelve for loads past stores
(`md_*`); 204 bugs in the file.** All twelve tried by hand (the bug put
into a copy of `rtl_ooo/`, `OOO_DIR=<copy>`; `make directed-verilator`,
then `isa`, `random-verilator` and `stall-verilator` if it passed; the
unchanged core passes all four). **None has been through the runner:**
the gate took the run (the container restarted under it once).

| bug | what fails with it |
|---|---|
| `md_no_check` (a store whose address arrives does not look for loads that went ahead) | `ooo_mdp` and `ooo_store_split`, nothing else among the directed tests |
| `md_replay_keeps_younger` (a load made again does not drop what is behind it) | `ooo_mdp`, `ooo_store_split` |
| `md_not_made_again` (the load is not made again; what is behind it is dropped all the same) | `ooo_mdp`, `ooo_store_split` |
| `md_plain_store_unchecked` (only a store that is not one plain word has loads made again) | `ooo_mdp`, `ooo_store_split` |
| `md_odd_store_by_first_word` (a store over two words is compared by its first word like any other) | `ooo_mdp`, `ooo_store_split` |
| `md_cached_not_marked` (a load served from the cache or a store is not remembered as having guessed) | `ooo_mdp`, `ooo_store_split` |
| `md_bus_not_marked` (a load read from the bus is not remembered as having guessed) | **`ooo_mdp` alone** (its cases whose line is not in the cache) |
| `md_guess_past_sc` (a load goes ahead of an SC) | `amo_pipeline` |
| `md_never_guess` (every load waits, as before) | no test; **the budgets**: `aliases` 128,146 cycles against 98,103 allowed, `qsort` 71,031 against 70,812 |
| `md_table_not_set`, `md_table_ignored` (the table of loads that were wrong is never written; never read) | no test; **the budget of `aliases`**: 116,162 cycles against 98,103. Nothing else: no other benchmark has a load made again |
| **`md_older_too`** (a store has older loads made again as well) | **nothing.** It costs cycles only when a load that guessed is still waiting to retire as a younger store to its word gets its address. A third loop of `sw/aliases` was written to make that happen (a longer chain of multiplications in front of such a load) and did not: with the bug it took the same cycles to the cycle; taken out again. Open |

The budgets' figures for the three were measured on builds with the bug
by hand (`scripts/run_soc.py aliases`); `make ooo-bench` was not run on
them as a whole.

**Two older bugs were rewritten for the changed lines, the same bugs:**
`o_trap_keeps_younger` (the line that says what drops everything has a
term more) and `st_aok_ignored` (the stores a load may not pass are
told apart in two lines now; the bug removes the same term).

**Twenty-sixth run (2026-12-12): fifteen for the multiplier (`mp_*`);
192 bugs in the file.** Eight went through the runner
(`scripts/run_mutants.py --ooo --first --match '^mp_'`, the unchanged
core first, which passed everything) before I stopped it for the gate;
the others were tried by hand: the bug put into a copy of `rtl_ooo/`
(`OOO_DIR=<copy>`), the checks named run on a build from it.

| bug | what fails with it |
|---|---|
| `mp_writes_x0` (a multiplication into x0 writes a register) | runner: the official tests (4 of 78: `rv32um`'s) |
| `mp_stays_in_queue` (it stays in the issue queue after it has started) | runner: the official tests (4) |
| `mp_not_marked_done` (its entry is never marked as executed) | runner: the official tests (4) |
| `mp_wakes_nobody` (the product does not wake what waits for it) | runner: the official tests (4) |
| `mp_takes_divisions` (the pipeline is given divisions too) | runner: the official tests (4) |
| `mp_older_dropped` (a mispredicted branch drops the multiplications before it) | runner: the official tests (4) |
| `mp_starts_behind_wrong_branch` (one that leaves the queue in the cycle a branch before it is found wrong starts all the same) | runner: `ooo_mul` (the trace differs at instruction 279), nothing else among the directed tests; the official tests pass |
| `mp_first_stage_survives` (one in the first stage behind a mispredicted branch goes on) | runner: `ooo_mul` (instruction 458), nothing else; the official tests pass |
| `mp_mulhsu_both_signed`, `mp_mulh_first_unsigned` (the signs of the operands) | by hand: one official test each, two directed tests, 151 and 153 of the 200 random programs |
| `mp_low_half_always` (the upper half is never delivered) | by hand: three official tests, three directed tests, every random program |
| **`mp_later_stage_survives`** (one in a later stage behind a mispredicted branch goes on) | **nothing on the default build** (the runner took it through every check it had: official, directed, random, wait states, `mulslow`, `norvc`, the supervisor build, `ooo-rob64`, `ooo-late`, `ooo-memlat`, the benchmarks, the SoC's programs). By hand, with eight cycles (`make ooo-mulp`'s first build): `ooo_mul` fails |
| **`mp_flush_first_stage`** (one in the first stage survives a trap) | **nothing on the default build** (the runner, through every check, as above). By hand, with eight cycles: `ooo_mul` fails |
| **`mp_flush_later_stage`** (one in a later stage survives a trap) | **nothing on the default build** (by hand: official, directed, random, with and without wait states). By hand, with eight cycles: `ooo_mul` fails, and 37 of the 200 random programs |
| **`mp_flush_start`** (one that starts in the cycle of a trap goes on) | **nothing on the default build** (by hand, as above). By hand, with eight cycles: `ooo_mul` fails |

**Why four survive the default build, and what was done about it.** A
multiplication that should have been dropped and is not delivers its
product a cycle or two later, to the physical register and the
reorder-buffer entry it had. With three cycles that is before the
front end has brought the first instruction from the branch's target
or the trap's handler, so register and entry are still nobody's and
both are set up afresh when they are next given out: nothing can
notice, on any program. (The one case that is noticed at three cycles
is the first stage behind a branch: its product arrives two cycles
after the branch, when the target's instructions are being renamed.)
The dropping is still needed, because the depth is a parameter and
because the front end may get faster; so the gate has a build where it
matters: `make ooo-mulp` (in `make ooo`) runs the official, directed
and random tests with and without wait states on the core with a
multiplier of eight cycles, and again with one cycle (for which the
module is written differently). `tests/directed/ooo_mul.S` has the
cases: multiplications behind a branch found wrong 0 to 5 additions or
a division late, and behind a load that traps, the multiplication
starting before, in and after the trap's cycle; the handler's first
ten instructions write registers that are read only after the return.

**Mistakes of mine on the way, each found because a bug survived that
should not have.** (a) The first trap cases put the additions that
delay the multiplication before the trapping load: the load cannot
retire before them, so the multiplication started a fixed two cycles
before every trap and the "sweep" swept nothing. (b) The handler's
third instruction read a CSR; a CSR instruction empties the core when
it retires, the stale product arrived in exactly that cycle (at eight
cycles), and a product is not written in a cycle that empties the core:
the bug was masked by the test's own layout. Twelve additions stand
before the handler's first CSR instruction now. (c) The handler
overwrote the registers its first instructions had written before
anything read them, so a product landing on one of them was dead.
(d) A sixteenth bug, `mp_operands_follow` (the operand registers
taken again every cycle), is not a bug: the product is taken into the
second stage in the cycle after the start, and nothing reads the
operand registers after that. It was taken out before it was ever on
`claude/dev`.

**Not done:** the runner over the seven it did not reach, and over
the four survivors with its new check (`mulp`, `make ooo-mulp`, which
`scripts/run_mutants.py` has in its list since this run): what is
written above for them is by hand. The older bugs
`o_muldiv_writes_x0` and `o_early_muldiv_survives` now concern
divisions only on the default build (and multiplications on `mulslow`,
`norvc` and `ooo-late`); they have not been run again.

**Twenty-fifth run (2026-12-12): nine for the branch target buffer
(`bt_*`); 177 bugs in the file.** None of them has been through the
runner; each was tried by hand, the bug put into the tree, the check
named run, the tree put back.

| bug | what fails with it (by hand) |
|---|---|
| `bt_unchecked` (the core does not check where the fetch unit went) | `ooo_btb` (`FAIL testnum=1`) and nine other directed tests |
| `bt_jump_not_checked` (... not behind the group's branch or jump) | `ooo_btb` and nine other directed tests |
| `bt_cut_in_two` (an instruction handed over with its second half from the target) | `ooo_btb` only, of the directed tests (`FAIL testnum=258`: an illegal instruction) |
| `bt_recut_asks_again` (the lookup that starts again follows the buffer again) | `ooo_btb` only (no instruction retires any more: TIMEOUT) |
| `bt_label_straight_on` (the instruction behind a followed jump has the address behind the jump) | `ooo_btb` (the trace differs) and ten other directed tests |
| `bt_queue_newest` (the newest followed jump's target reported for the oldest) | `ooo_btb`, its fourth case (`FAIL testnum=1`). It survived three earlier forms of that case; the last of them failed to catch it because the JALR went through `t0`, which makes it a return to the predictor |
| `bt_never` (the buffer is never followed; costs only time) | the budget of `returns` (165,822 cycles against 163,023), from the figure with `OOO_BTB=0`; the bug itself not built |
| `bt_target_not_queued` (a followed jump's target is not kept; costs only time: the core finds about every second one wrong and redirects) | the budget of `returns` (165,825). It passes the directed and the 200 random programs, with and without wait states, and the official tests |
| **`bt_stack_behind_call`** (an instruction renamed behind a call in the call's group remembers the return stack's top before the call) | **nothing: a survivor.** It passes the directed, random and official tests and changes no benchmark's cycle count. The top it gets wrong is only used when a trap or an interrupt drops everything just behind such an instruction; a return is then predicted wrong once. A check would be a benchmark with interrupts and a budget; there is none |

(`f_skip_forgotten` and `o_group_past_jump` are written for the changed
lines, the same bugs as before. A tenth bug, "no counter",
was taken out again before it was ever on `claude/dev`: it is the
design that was tried and not kept, not a bug; its figures are under
"The branch target buffer".)

`make ooo-mutants` (`tests/ooo_mutants.txt`, 192 deliberate bugs in
`rtl_ooo/`; `scripts/run_mutants.py --ooo --first` builds the core with
each and requires one of its checks to fail). `make check` itself only
checks that all of them still apply.

**Twenty-third run (2026-12-11): the four of the fetch unit's requests
that survived the twenty-second run; 144 bugs.** (The twenty-second run
had added 17, for the refill of lines and the data cache's fault: 145.
Of those only what is named here and in PROGRESS.md has been through
the runner.)

- `fp_flushed_word_kept` (a word asked for before FENCE.I emptied the
  cache is kept when it arrives): needed a test.
  `tests/directed/ooo_fetch_stale.S` patches an instruction a few words
  behind the store in the same line, the line being in the data cache
  so that the store goes through the store buffer and FENCE.I retires
  the cycle after its write; the old word, asked for just before the
  write, arrives just after. Only then: a store that waits for its own
  write at the head retires after the answer, and by then every older
  fetch has been answered too.
- `s_fp_pmp_newest_word` (PMP judges a fetch by the newest request's
  address): needed a build. Several fetches are under way only with a
  latency, and the gate had the supervisor build only on the ideal
  memory. `make ooo-smode-memlat` (in `make ooo`): the supervisor build
  with every answer three cycles late; `pmp_exec`, `rvc_fetch_fault`
  and `smode_pmp_modes` fail there with the bug.
- `fp_back_to_lookups_early` changed nothing as written (a lookup waits
  for the answers by a second condition); written again with both.
- `fp_no_room` was not a bug and is taken out: the term it removed is
  caution (the reason, and how it was checked, are in the file). It
  also means the fetch unit asks later than it needs to.

The three through the runner (`--ooo --first -j 1`, the unchanged core
passing every check first): **3 of 3 caught** (memlat: 2; smode-memlat:
1).

**Twenty-first run (2026-12-11), on the merged tree: 129 bugs** (21
new: 13 `sb_*`, 6 `g_*`, `f_jump_word_not_kept`,
`ml_second_answer_lost`; `ml_shown_twice` was taken out with the code
it was in, when the memory model became a line of registers). The three
survivors below and the 21 new ones through the runner (`--ooo --first
-j 1`): **all 24 caught**, by the first check that failed: bench: 7; stall: 6; isa: 5; directed: 4; memlat: 2.
`o_early_load_survives` by the mended `ooo_wrong_path_load` with wait
states; `o_returns_not_predicted` by Dhrystone's and `returns`'
budgets; `o_return_stack_not_restored` by `returns`' budget, held to
+0.5% for it (the bug costs 1.1% there). The other 105 have not been
run again on the merged tree.

**Backup run (Opus), 2026-12-10 (seventh): the 89 through the runner on
the core as it is on `claude/dev` (commit 843e815): 87 caught, 2
survive.** `--ooo --first -j 1`, given the 89 that follow
`o_early_load_survives` in the file's order (every one not run since the
nineteenth run's changes); the unchanged core passed every check first.
Caught, by the first check that failed: 42 by the official tests, 17 by
directed tests, 6 with bus wait states, 6 by the benchmarks' budgets, 5 by
the supervisor build, 4 by the memory model's test, 2 by the random
programs, 1 each by the builds with a reorder buffer of 64, with the slow
multiplier and with branches acted on at retirement. **Survived:
`o_return_stack_not_restored` and `o_returns_not_predicted`** (the return
stack is never used). Both cost only cycles: a return the stack does not
predict is left to the indirect-target table (how often it guesses
right was not measured), and no budget, `calls`' (185,971) included,
notices what is lost. A test that would catch them: a benchmark in which one
function returns to many call sites in turn, which the indirect-target
table cannot guess. With the nineteenth run's 19, **106 of the 109
caught; `o_early_load_survives`, `o_return_stack_not_restored` and
`o_returns_not_predicted` not**. The machine was shared with the gate and
the chip's layout; no timeout was counted as a catch (the runner's check
for that, sixteenth run, is in place).

**Backup run (Opus), 2026-12-10 (eighth): why the two return-stack bugs
survive, and a correction.** A return the stack does not predict is
*not* left to the indirect-target table (`id_ind_ok` requires
`!id_pop`): it is not predicted at all, and is found out when it
executes. Both bugs survive because **they make the core faster**: on
`sw/calls`, 182,325 cycles as it is, 184,951 with
`o_return_stack_not_restored` and 181,167 with `o_returns_not_predicted`
(memory in the next cycle); the core's own switch `OOO_BP_RAS=0` gives
Dhrystone 215.9 cycles a run against 235.8, and 359.6 against 401.6 with
every memory answer three cycles later. The new benchmark `sw/returns`
(short calls from four sites in turn, whose returns only a return stack
can predict; in `make bench` with budgets) shows it most: 233,647
cycles with the stack, 203,322 without. A probe in a scratch copy found
none of the stack's 19,989 predictions on `returns` wrong, so the cycles
are lost elsewhere. Passed to the main builder (`REQUESTS.md`, 3); until
the stack pays, no budget can catch either bug. `sw/returns`' budget does
catch a stack that predicts wrongly: with calls pushing their own address
instead of the next one, 255,785 cycles against its budget of 238,319
(`calls` notices that by 0.5%).

**Backup run (Opus), 2026-12-09: 32 more of the 89 through the runner on
the core as it is on `claude/dev`, 31 caught, 1 survives.** The runner
(`--ooo --first -j 1`) was given the 89 that had not been through it, in
the file's order from `o_early_muldiv_survives`; the unchanged core passed
every check first (twice: the run was restarted once). Caught, by the
first check that failed: 14 by the official tests, 6 by directed tests,
4 by the random programs with bus wait states, 4 by the supervisor build,
2 by the benchmarks' budgets (`o_history_not_restored`,
`o_trained_backwards`), 1 by the build with the slow multiplier
(`o_early_muldiv_survives`). **`o_return_stack_not_restored` survives**
every check of the wide core, as it did on the one-wide core (README,
"Needs owner", 10). The runner was stopped after it to let the gate
finish; **57 have still not been through it**, from `o_returns_not_predicted`
on in the file's order (among them the stores' six, the memory model's
six and the three former survivors).

**Nineteenth run: what became of the three survivors, one more
survivor found, and the runner cut off again.** There are 109 bugs in
the list now (97, six that came with the stores' change, six for the
memory model).

- `f_cache_any_mode` was a missing test. Nothing fetched one address in
  two privilege modes without a change of protection or translation
  between (every such change empties the cache). `tests/directed/
  ooo_icache_modes.S` does: a block machine mode may run and the modes
  below may not (PMP), then one megapage mapped twice, for user and for
  supervisor mode, run by the one and asked for by the other. By hand
  (the bug in a copy of the core, the supervisor build's directed
  tests): that test fails and the other 70 pass. Not yet through the
  runner.
- `o_wide_behind_dropper` could not do harm in the core as built, and
  that is now shown, not assumed: with `EARLY` = 1 nothing that retires
  normally has executed instructions behind it to drop (a mispredicted
  branch has dropped them when it executed, and behind a CSR
  instruction, a return from a trap, SFENCE.VMA or FENCE.I nothing is
  taken in). With `EARLY` = 0, a parameter the core had and no check
  built, wrong-path instructions do stand behind a retiring branch. The
  core with `EARLY` = 0 passed all its tests as it was; with the bug it
  fails 24 of the 78 official tests. `make ooo-late`, in `make ooo` and
  among the runner's checks, is that build.
- `o_wide_store_sent_for_wrong` changes no result (the store is sent a
  cycle later than it could be). With the stores' change merged, the
  budget of `rsort` catches it: 78,552 cycles against 70,917, by hand
  (`scripts/bench.py --config ooo` on a copy with the bug). A benchmark
  I wrote for it (a loop of stores) did not tell the two cores apart
  and is not in the tree: such a loop takes three cycles an iteration
  here for want of a branch target buffer, whatever the stores do.
  **Thirty-sixth and thirty-seventh run (2026-12-13):** on the core
  with the store buffer, the second store and the larger window the
  runner found it surviving again, and measured it is nothing a budget
  of the benchmarks then in the tree could notice: with the bug, at
  the five memories (the SoC's, answers after 4, 10 and 30 cycles, 30
  behind the second level), Dhrystone, CoreMark and eight of the small
  benchmarks take exactly the cycles they take without it; `rsort`
  takes 48,157 against 48,183 (the bug is 26 cycles *faster* there),
  48,879 against 48,844, 51,322 against 51,284, 81,977 against 81,940
  and 80,415 against 80,319 (0.12% at most); `qsort` 29 and 3 cycles
  fewer at thirty cycles, `spmv` 4 to 8 more. The reason: a store to
  memory hardly ever takes this way now (its word is fetched when its
  address is known, so the cache has its line and it retires into the
  store buffer). What still takes it is a store to a device. So
  `sw/devstores` was written (12,000 stores to the timer's compare
  register, one instruction apart, in `make bench` and `make
  ooo-bench` with budgets): 16,035 cycles on the unchanged core and
  28,030 with the bug on the SoC's memory, 52,038 and 64,035 after
  four cycles, 364,114 and 376,113 (3.3%) behind the second level;
  `scripts/bench.py --config` fails on all three with the bug (by
  hand, on a copy), and the runner catches it by the budgets
  (`PROGRESS.md`, thirty-seventh run).
- **A new survivor: `o_early_load_survives`** (a speculative read that
  is on the bus when a mispredicted branch drops its load still
  delivers). On the wide core with the data cache it passed the
  official, directed and random tests with and without wait states,
  both other multipliers, the supervisor build, the builds with 64
  entries, with `EARLY` = 0 and with the latency, and the budgets; the
  machine was restarted while the SoC's programs ran. By hand
  afterwards: `ooo_wrong_path_load`, the test written for this bug,
  passes with it at wait-state seeds 0 to 8. On the one-wide core seeds
  1 to 5 caught it. Counted in a copy of the core: with the data
  cache the test's dropped loads are answered from it after the first
  case (they all read the same three words), so no read is on the bus
  when the branch executes. **The test is mended on the branch
  `claude/wip-ooo-sb`, not on `claude/dev`**: there the dropped loads
  read other words in every case and the cases of a kind share one
  target, which the instruction cache then has; the bug fails it again,
  with wait states only, as before (tried by hand on that branch's
  core). Until that branch is merged the bug is caught by nothing
  here.
- The runner (`--ooo --first -j 1`, all 109, beside the gate): the
  unchanged core passed every check, then **19 of 19 caught** (all X1's
  older ones: 18 by the official tests, 1 by the directed tests), the
  twentieth was the survivor above, and then the machine was restarted
  (03:07 UTC) under the runner and the gate. **89 have not been through
  the runner on the core as it now is**, among them the six of the
  stores' change, the six of the memory model and the three former
  survivors.

**Eighteenth run, on the wide core with the data cache: 49 of the 97
through the runner, 46 caught, 3 survive. The other 48 have not been
run on the wide core.** The 49 are every bug that came with the wide
core and with the data cache, and five older ones about loads behind
stores; they were run in three goes of the runner (none ran to its end: I
stopped two, and the machine was restarted under one), each after the unchanged core had passed every check in the
same machinery, with the gate running beside the runner.

| | run | caught | by |
|---|---|---|---|
| retiring several (`o_wide_`) | 9 | 7 | 5 by the official tests, 2 by the random programs |
| renaming several (`o_group_`) | 9 | 9 | 6 by the official tests, 2 by directed tests, `o_group_no_free_check` by the build with a reorder buffer of 64 (`make ooo-rob64`, written for it: with the default sizes nothing can catch it) |
| the other ALUs (`o_alu2_`) | 4 | 4 | 3 by the official tests, `o_alu2_stays_queued` by the benchmarks' budgets |
| the fetch unit (`f_`) | 8 | 7 | 3 by the official tests, 3 by directed tests, `f_killed_answer_used` only with bus wait states |
| the data cache (`d_`) | 14 | 14 | 6 by the official tests, 6 by directed tests, `d_fill_over_write` only with wait states, `d_never_hit` by the budgets |
| loads behind stores (older ones) | 5 | 5 | 3 by the official tests, 2 by directed tests |

**The three survivors. Each passed every check of the out-of-order
core, and each is a test that is owed:**

- `o_wide_behind_dropper`: instructions retire in the same cycle behind
  one that drops them.
- `o_wide_store_sent_for_wrong`: the store sent to the bus a cycle
  ahead is the one right behind the head, whatever else retires in that
  cycle.
- `f_cache_any_mode`: a word fetched in one privilege mode is handed
  out by the instruction cache in another.

I have not looked into why. For each, either a test is missing, or the
bug cannot do harm in the core as built (as `o_group_no_free_check`
could not), which then has to be shown and not assumed. With the known
survivor from the sixteenth run (`o_return_stack_not_restored`, below,
not run again) `make ooo-mutants` fails on at least these four.

`o_forward_oldest` was mended in this run: since the seventeenth run's
rewriting it read a signal inside the block that computes it, the
simulator stopped with "did not converge", and the runner called that
broken, rightly. It now reads the block's own variable and is caught by
the official tests.

**Not run on the wide core: 48.** The 43 other bugs of X1 (rename
table, free list, recovery, the bus, traps, LR/SC and AMOs, the four of
the supervisor build) and the 5 for branch prediction. They were last
run on the one-wide core, as follows.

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
**The memory behind these figures: it answers every request in the
cycle after it, one word a request, and is always ready.** That is the
SoC's RAM as it is built, and it is kinder than any memory a core of
this kind would really have; a model with a stated latency is still to
come (roadmap X4), and these figures will not survive it unchanged.
The instruction cache and, since the eighteenth run, the data cache
stand in front of that memory. **Since the nineteenth run the same
figures exist for a memory that takes longer** (below the table).

| | pipeline | out-of-order, X1 (fifteenth run) | + branch prediction (sixteenth run) | four wide (seventeenth run) | **+ data cache (now)** |
|---|---|---|---|---|---|
| Dhrystone, cycles per run | 484.1 | 478.1 | 432.2 | 256.8 | **235.9** |
| Dhrystone, cycles per instruction | 1.12 | 1.11 | 1.00 | 0.59 | **0.55** |
| Dhrystone, DMIPS/MHz | 1.176 | 1.191 | 1.317 | 2.216 | **2.413** |
| CoreMark, cycles per iteration (not a reportable score: the run is too short) | 393,567 | 343,834 | 327,023 | 218,868 | **194,491** |
| CoreMark, iterations/s per MHz | 2.541 | 2.908 | 3.058 | 4.569 | **5.142** |

**Nineteenth run:** with a store's address taken before its data
("Stores: the address first", merged) the last column is 235.8 cycles a
run, 2.413 DMIPS/MHz, and CoreMark 189,542 cycles an iteration, **5.276
iterations/s per MHz**. And with the memory model ("A memory with a
latency"; `make ooo-bench` for 4 cycles, `make ooo-bench-lat LAT=n` for
the others):

| the memory answers after | Dhrystone, cycles per run | DMIPS/MHz | CoreMark, cycles per iteration | iterations/s per MHz |
|---|---|---|---|---|
| 1 cycle (the SoC's memory as it is) | 235.8 | 2.413 | 189,542 | 5.276 |
| 4 cycles | 401.6 | 1.417 | 220,404 | 4.537 |
| 10 cycles | 793.6 | 0.717 | 308,414 | 3.242 |
| 30 cycles | 2,144.0 | 0.265 | 621,185 | 1.610 |

(At four cycles that core was ahead of the pipeline on an ideal memory
by a fifth on Dhrystone; at ten it was behind it.)

**Twenty-first run: the core as it is now** (the store buffer, the
fetch unit keeping a jump's word, the group going on behind a branch
predicted not taken; `make ooo-bench` for the first two rows, `make
ooo-bench-lat LAT=9` and `LAT=29` for the others). The memory model
since the store buffer: a request a cycle, each answer late by the
latency ("A memory with a latency"). The caches' hits are answered in
the cycle of the lookup; there is no second level and no refill of
whole lines.

| the memory answers after | Dhrystone, cycles per run | DMIPS/MHz | CoreMark, cycles per iteration | iterations/s per MHz |
|---|---|---|---|---|
| 1 cycle (the SoC's memory as it is) | 176.8 | 3.220 | 175,725 | 5.691 |
| 4 cycles | 178.5 | 3.188 | 175,757 | 5.690 |
| 10 cycles | 182.2 | 3.123 | 175,824 | 5.687 |
| 30 cycles | 194.4 | 2.928 | 176,085 | 5.679 |

**Read this table with the next one.** Dhrystone and CoreMark run for
hundreds of iterations in a few kilobytes: after the first iteration
every instruction is in the instruction cache and every word they read
is in the data cache, and the stores go through the store buffer, so
the memory's latency is paid almost only at the start (and by the two
caches being as large as they are: 16 KiB each, larger than either
program's working set). The small benchmarks run once over arrays
nothing has touched, and there the latency is paid for every word,
because a miss still fetches one word a request:

| cycles, the memory answering after | 1 cycle | 4 | 10 | 30 |
|---|---|---|---|---|
| `median` | 2,721 | 4,128 | 7,133 | 17,142 |
| `multiply` | 8,381 | 9,022 | 10,474 | 15,314 |
| `qsort` | 71,788 | 78,239 | 91,479 | 138,033 |
| `rsort` | 68,065 | 81,535 | 115,668 | 235,840 |
| `towers` | 2,844 | 3,599 | 5,145 | 10,295 |
| `vvadd` | 1,277 | 3,206 | 7,148 | 20,288 |
| `memcpy` | 10,575 | 21,691 | 48,943 | 139,783 |
| `spmv` | 513,706 | 543,247 | 604,449 | 815,853 |
| `calls` | 173,183 | 173,440 | 173,966 | 175,782 |
| `returns` | 165,824 | 165,992 | 166,356 | 167,570 |

`memcpy` at thirty cycles takes seven cycles an instruction. That, not
the first table, is what a memory that is not ideal does to this core
as it stands, and it is what the refill of lines, the second level and
the prefetcher are for.

**Twenty-second run: with the refill of lines** ("The refill of a
line": a load that misses brings the rest of its line, and the fetch
unit asks for a line's words one behind the other; the same commands;
the memory model as before, a request a cycle and each answer late by
the latency; no second level, no prefetcher, one refill at a time):

| the memory answers after | Dhrystone, cycles per run | DMIPS/MHz | CoreMark, cycles per iteration | iterations/s per MHz |
|---|---|---|---|---|
| 1 cycle (the SoC's memory as it is) | 176.8 | 3.220 | 175,725 | 5.691 |
| 4 cycles | 177.0 | 3.216 | 175,729 | 5.691 |
| 10 cycles | 177.7 | 3.203 | 175,741 | 5.690 |
| 30 cycles | 180.3 | 3.157 | 175,825 | 5.687 |

| cycles, the memory answering after | 1 cycle | 4 | 10 | 30 |
|---|---|---|---|---|
| `median` | 2,508 | 2,664 | 3,037 | 5,050 |
| `multiply` | 8,223 | 8,271 | 8,386 | 9,235 |
| `qsort` | 72,091 | 72,938 | 74,812 | 81,877 |
| `rsort` | 66,281 | 69,152 | 76,755 | 109,090 |
| `towers` | 2,844 | 2,946 | 3,257 | 4,593 |
| `vvadd` | 1,049 | 1,249 | 1,979 | 5,019 |
| `memcpy` | 9,577 | 10,604 | 15,165 | 35,385 |
| `spmv` | 507,652 | 512,996 | 522,468 | 559,655 |
| `calls` | 173,183 | 173,205 | 173,299 | 173,762 |
| `returns` | 165,824 | 165,852 | 165,921 | 166,210 |

The first table still flatters the core, for the reason given above;
the second is the one to read. `memcpy` at thirty cycles is now 1.8
cycles an instruction (it was seven), `vvadd` 2.1 (8.4), and both are
still far from what they take on the ideal memory: each line still
costs the whole latency once, there is one refill at a time, and a
store to a line the cache has nothing of waits for its write.

The pipeline's and the last column are this tree's (`make bench`, `make
ooo-bench`; CoreMark runs 100 iterations since the seventeenth run,
because 40 fell under CoreMark's own ten-second rule on the wide core);
the columns between are what those runs measured on the core as it
then was (the first two with 40 iterations), and can be had again with
the switches in "X4: the plan and what each step gained".

Cycles per instruction on the small benchmarks, on the ideal memory
(twenty-first run): `rsort` 0.40, `multiply` 0.40, `vvadd` 0.53,
`memcpy` 0.53, `qsort` 0.58, `returns` 0.61, `median` 0.64, `spmv`
0.64, `towers` 0.76, and `calls`, which is made of branches nobody can
predict, 1.11; Dhrystone 0.41. `memcpy` reads memory it has not
read before and is held by the bus, which carries one word a cycle for
a loop that needs a read and a write for every word.

With the single-cycle multiplier (`ooo-fast`), on the ideal memory:
Dhrystone 172.8 cycles a run, 3.294 DMIPS/MHz (the pipeline: 479.1,
1.188); CoreMark 134,095 cycles an iteration, 7.457 iterations/s per
MHz, against the pipeline's 346,587 and 2.885. (Nineteenth run: 232.8
and 149,386.)

The operating system's 21 kernel tests take 22,777,035 clock cycles with
this core (23,078,369 before the stores' change, 24,232,983 before the data cache, 31,473,775 one wide with
branch prediction, 32,741,141 before it) and 32,805,161 with the pipeline.

## Size

*(Of the core of X1, one wide and without branch prediction. **Not
measured again since**: the predictor's tables, the fetch unit with its
instruction cache, three more decoders, two more ALUs and everything
that renames and retires four are on top of what follows. The wide core
is certainly much larger than this. Tried in the eighteenth run and
not got: yosys stopped with an exception after 28 minutes on the wide
core with its caches as flip-flops.)*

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

(Re-measured on the four-wide core of 2026-12-10, memory in the next
cycle, by the backup builder: without the return stack, `OOO_BP_RAS=0`,
Dhrystone takes 215.9 cycles a run against 235.8 with it, CoreMark
187,172 cycles an iteration against 189,542. On that core the stack
was a loss; on the core of the twenty-first run it is not: "The return
stack on the wide core", below.)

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
| **+ a store's address before its data** ("Stores: the address first") | the default on `claude/dev` since the nineteenth run | **235.8** | **189,542** | **yes: CoreMark 2.5%, `rsort` 20% (86,638 to 69,527 cycles), `vvadd` 28% (2,136 to 1,542)** |
| a larger window on top of that: reorder buffer 64, issue queue 32 | `-DOOO_ROB_BITS=6 -DOOO_IQ_SIZE=32` (the queue's size is a switch only on that branch) | 221.9 | 194,121 (before the stores' change) | not as a default: CoreMark 0.2%, Dhrystone 6%, `calls` 6%; with 128 physical registers as well Dhrystone was 227.9, and with those and the queue left at 16 it was 241.9, worse than the default. Nothing here says the window is what is short |
| reorder buffer 128, 256 registers, issue queue 64 | `-DOOO_ROB_BITS=7 -DOOO_PREG_BITS=8 -DOOO_IQ_SIZE=64`, Verilator with `--unroll-count 512` | 221.9 | 192,360 (before the stores' change) | no: `spmv` 9%, CoreMark 1% |

**A memory with a latency** (nineteenth run; "A memory with a
latency"). The same core, `-DOOO_MEM_LAT=n`: every answer on both buses
n cycles later.

| memory answers after | switches | Dhrystone | CoreMark | |
|---|---|---|---|---|
| 1 cycle (all rows above) | the default | 235.8 | 189,542 | |
| 4 cycles | `-DOOO_MEM_LAT=3` | 401.6 | 220,404 | `towers` 2,849 to 6,087 cycles, `vvadd` 1,542 to 3,996, `rsort` 69,527 to 151,173, `memcpy` 16,088 to 32,191 |
| 10 cycles | `-DOOO_MEM_LAT=9` | 793.6 | 308,414 | |
| 30 cycles | `-DOOO_MEM_LAT=29` | 2,144.0 | 621,185 | `memcpy` 241,257, twelve cycles an instruction |

**The store buffer, the jump's word, the group past a branch**
(nineteenth and twentieth runs, merged and measured again in the
twenty-first; each row on top of the one before; the first three rows'
figures are those runs', the last row and the latency columns this
run's on the merged tree).

| step | switches | Dhrystone, memory after 1 cycle | after 4 | CoreMark, after 1 | after 4 | kept |
|---|---|---|---|---|---|---|
| the nineteenth run's core | `-DOOO_SB=0 -DOOO_PAST_NT=0` and the injected bug `f_jump_word_not_kept` | 235.8 | 401.6 | 189,542 | 220,404 | |
| **+ a store buffer** ("The store buffer") | the default | 235.8 | **343.8** | 189,522 | **212,911** | **yes: nothing on the ideal memory (`rsort`, `qsort` half a percent worse), at four cycles Dhrystone 14%, `towers` 6,087 to 3,682, `rsort` 151,173 to 88,001** |
| **+ the fetch unit keeps a word a jump is taken out of as it arrives** ("The front end") | the default (the old behaviour is the injected bug `f_jump_word_not_kept`) | **186.8** | **188.5** | 177,606 | (not recorded) | **yes: Dhrystone 21% on the ideal memory, 45% at four cycles. It was a fault, not a technique: one jump in Dhrystone's loop went to the bus every time** |
| **+ the group goes on behind a branch predicted not taken** ("Renaming several") | the default; `-DOOO_PAST_NT=0` without | **176.8** | **178.5** | **175,725** | **175,757** | **yes: Dhrystone 5%, CoreMark 1% (177,606 before), `qsort` 5%** |

At ten cycles the last row has 182.2 and 175,824, at thirty 194.4 and
176,085 ("Figures" has the small benchmarks, where the latency still
costs what it costs).

**The return stack on the wide core** (`REQUESTS.md` 3, twenty-first
run). The backup builder found the wide core of 2026-12-10 faster
without its return stack (Dhrystone 215.9 against 235.8; `returns`
203,322 against 233,647; at four cycles 270,363 against 359,719) though
the stack's predictions were right, and guessed that past a predicted
return the core's loads took the data port from the stores waiting at
the head. On the merged core, measured the same way
(`VEXTRA=-DOOO_BP_RAS=0`):

| memory after | benchmark | return stack on (default) | `OOO_BP_RAS=0` |
|---|---|---|---|
| 1 cycle | Dhrystone | 176.8 | 176.8 |
| 1 cycle | CoreMark | **175,725** | 175,981 |
| 1 cycle | `returns` | **165,824** | 169,729 |
| 1 cycle | `towers` | **2,844** | 2,862 |
| 1 cycle | `spmv` | **513,706** | 516,962 |
| 4 cycles | Dhrystone | **178.5** | 178.6 |
| 4 cycles | CoreMark | **175,757** | 176,013 |
| 4 cycles | `returns` | **165,992** | 169,909 |

Nothing is slower with the stack any more; the loss went with the
stores that waited at the head (the store buffer) and the jump that
went to the bus. What the stack gains is small (2.3% on `returns`,
which was written to need it); presumably the indirect-target table
guesses most returns too (not counted). The budget of `returns` (+2%)
is under the figure without the stack by a third of a percent.

Where Dhrystone's cycles go at 4 cycles with the store buffer (counters
in a copy of the core, the whole program): of 276,513 cycles the head of
the reorder buffer was a load waiting to be done at retirement in
41,335. Those are loads over two words (this repo's string functions
read a word at a time from wherever the string starts): 11,141 of them,
each two requests on the bus. A load over two words answered from the
cache is the next thing to try for Dhrystone; for `memcpy` and `vvadd`
it is the refill of a line.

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
over several cycles (with the single-cycle one CoreMark takes 22% fewer
cycles; **done since, twenty-sixth run: "The multiplier"**).
Mispredicted branches are few (675 an iteration). So, in the
order I would try them: a second load a cycle (the port needs a second
translation and PMP check); more than one multiplication under way; a
group that does not end at a branch predicted not taken.

**The multiplier** (twenty-sixth run; "The multiplier"). The second
thing in that list, done before the first because it is contained:

| step | switches | Dhrystone | CoreMark | kept |
|---|---|---|---|---|
| the core of the twenty-fifth run | `-DOOO_MULP=0` | 176.8 | 175,197 | |
| **+ multiplications in a pipeline of three cycles, a new one every cycle** | the default | **173.8** | **134,569** | **yes: CoreMark 23% fewer cycles, `spmv` 42%, `returns` 25%, Dhrystone 1.7%; nothing worse** |

**Loads past stores** (twenty-seventh run; "Loads past stores"). The
fifth thing of the list below, taken before the third (a second load a
cycle) because X4's own list asks for it and it is contained:

| step | switches | Dhrystone | CoreMark | kept |
|---|---|---|---|---|
| the core of the twenty-sixth run | `-DOOO_MDP=0` | 173.8 | 134,569 | |
| **+ loads go ahead of stores whose address is not known, and are made again if one was theirs; a table of loads that were wrong** | the default | **172.8** | **134,567** | **yes: Dhrystone 0.6% fewer cycles, `qsort` 2.2%, `rsort` up to 1.2% with a memory that is not ideal; `rsort` on the ideal memory 18 cycles more (66,505 to 66,523), nothing else worse** |
| the same, only for loads that hit the cache | (a sketch, not in the tree) | 172.8 | 134,567 | no: the same within 18 cycles everywhere |

**A second load a cycle** (twenty-eighth run; "A second load a
cycle"). The first thing of "Where the cycles go now":

| step | switches | Dhrystone | CoreMark | kept |
|---|---|---|---|---|
| the core of the twenty-seventh run | `-DOOO_LD2=0` | 172.8 | 134,567 | |
| **+ the oldest ready load the memory port has not taken is answered beside it, from the cache or an older store; the prefetcher shown both, one request kept** | the default | **156.9** | **127,945** | **yes: Dhrystone 9.2% fewer cycles, CoreMark 4.9%, `towers` 32%, `rsort` 15.5%, `median` 9.8%; nothing worse at any of the five memories** |
| seven other forms of how the prefetcher is told | (not in the tree; the section has the table) | 156.9 | 127,945 to 129,06x | no: `memcpy` or `vvadd` worse than before at some memory |

**Where the cycles go, measured again** (thirtieth run, on the core of
the twenty-ninth, before the second store; `make ooo-where`). The
counters of the earlier runs were in copies of the core and were lost
each time. They are now in the testbench: `tb/ooo_where.vh` reads the
core by hierarchical reference and drives nothing, `tb/tb_soc.v`
includes it only with `-DOOO_WHERE` (which nothing in the gate
defines), and `scripts/ooo_where.py` prints the shares. The counters
are printed each time a read of `mcycle` retires, and the script takes
the two successive readings furthest apart: the benchmarks read
`mcycle` at both ends of what they time, so the shares are of the timed
region (for CoreMark and the small benchmarks its count is the
program's own to the cycle; for Dhrystone 78,436 against the program's
78,454). `make ooo-where PROG="dhrystone coremark rvbench:rsort"
WHERE_V=-DOOO_MEM_LAT=3` for other programs and builds.

What it counts, each as a share of the cycles: how many instructions
were renamed, offered by the fetch unit and retired; why the group
renamed was short of four (the first slot not taken: the fetch unit had
no more, a second branch, behind a jump, the reorder buffer or the
issue queue full, no register); **what the oldest entry that did not
retire was** (a load not answered, a store without its address or its
data, a store that has both but is not at the head, something not
executed), and for those where in the issue queue it was (waiting for
an operand, ready, set aside, gone) and whether, being ready, it was
the one its unit took in that cycle; and what was ready for the memory
port.

On the SoC's memory, in the timed regions:

| | renamed a cycle | retired a cycle | the group was short: fetch had no more / reorder buffer full / issue queue full / second branch | the oldest not retiring: a store with address and data that is not at the head / a store whose address has not been taken / an instruction that is not a load or store and has not executed / a load not answered |
|---|---|---|---|---|
| Dhrystone | 2.76 | 2.75 | 36% / 8% / 10% / 0 | 21% / 11% / 9% / 0.1% |
| CoreMark | 2.47 | 2.45 | 29% / 4% / 26% / 8% | 3% / 5% / 55% / 1% |
| `rsort` | 3.05 | 3.04 | 2% / 42% / 5% / 1% | **43%** / 0.1% / 1% / 3% |
| `memcpy` | 2.29 | 2.29 | 1% / 55% / 0 / 0 | **44%** / 1% / 0.4% / 9% |
| `towers` | 2.12 | 1.93 | 33% / 18% / 19% / 0 | **40%** / 18% / 6% / 7% |
| `qsort` | 2.11 | 1.84 | 60% / 0 / 0 / 16% | 17% / 3% / 35% / 16% |
| `spmv` | 2.91 | 2.81 | 18% / 4% / 27% / 7% | 11% / 2% / 31% / 2% |

What that said, and what was done about it:

- **Stores retired one a cycle, as the head of the reorder buffer and
  no other way**, and in `rsort`, `memcpy` and `towers` a store that had
  everything was the oldest entry not retiring in four cycles of ten;
  in Dhrystone in two of ten. That is the second store a cycle ("A
  second store a cycle", this run).
- **Nobody among the oldest is left waiting for a unit, but loads in
  three benchmarks** (counted on the core with the second store, all
  thirteen benchmarks). When the oldest entry that does not retire is
  ready, it is nearly always the one its unit takes in that very
  cycle: no ALU instruction, branch, multiplication, division or
  store was ever the oldest, ready and not taken; a load was in 14% of
  `vvadd`'s cycles, 6% of `memcpy`'s, 1.7% of `rsort`'s and under
  0.5% elsewhere (a load the port and the second load could not
  answer in that cycle). So the three ALUs, the memory
  port and the multiplier are not what the oldest instruction waits
  for: it waits for its operands, and retires the cycle after it
  executes. In CoreMark half the cycles are that. More units would not
  help it; a shorter path from a result to its reader's retirement
  might (an instruction retires no sooner than the cycle after it
  executes), and so might anything that makes the chain shorter (move
  elimination, the load's value forwarded a cycle sooner).
- **The memory port is busy but not what is short for the oldest.**
  Something was ready for it in 70% of Dhrystone's cycles and two or
  more stores' addresses in 32%, and something ready was left waiting
  in 45%: but those are younger instructions. After the second store
  the oldest entry not retiring in `towers` is a store whose address
  has not been taken in half the cycles, and it is never one that was
  ready and passed over: it got its register late.
- **The front end**: the fetch unit had no fourth instruction in a
  third of Dhrystone's and CoreMark's cycles and in 60% of `qsort`'s,
  and a second branch ended the group in 8% of CoreMark's and 16% of
  `qsort`'s. Two predictions a cycle and a fetch unit that follows
  more than one jump are the candidates there.

**A second store a cycle** (thirtieth run; "A second store a cycle").
What the measurement above named first:

| step | switches | Dhrystone | CoreMark | kept |
|---|---|---|---|---|
| the core of the twenty-ninth run | `-DOOO_ST2=0` | 156.9 | 127,945 | |
| **+ one store behind the head retires with it into the store buffer, held back while a refill waits for the bus behind a store** | the default | **155.9** | **127,906** | **yes: `rsort` 11.3% fewer cycles, `towers` 2.2%, Dhrystone 0.6% (1.8% after thirty cycles); `memcpy` 0.2% worse after four cycles and 1.0% after ten, `qsort` 6 cycles** |
| the same, not held back | (a line of `xs_ok`; the section has the table) | 155.9 | 127,906 | no: `memcpy` 4.5% worse after ten cycles |
| six other rules for when it goes in | (the section has the table) | | | no |

**A larger window** (thirty-first run, merged in the thirty-second; "A
larger window"):

| step | switches | Dhrystone | CoreMark | kept |
|---|---|---|---|---|
| the core of the thirtieth run | `-DOOO_ROB_BITS=5 -DOOO_PREG_BITS=6 -DOOO_IQ_SIZE=16 -DOOO_DC_STFILL=1` | 155.9 | 127,906 | |
| **+ a reorder buffer of 64, 128 physical registers, an issue queue of 32, and a store's own word fetched, not its line** | the default | **150.0** | **127,372** | **yes: Dhrystone 3.8% fewer cycles, `spmv` 5.3%, `calls` 3.8%, `rsort` 3.4%; `towers` 0.9% worse** |
| the sizes alone, a store's whole line fetched | `-DOOO_DC_STFILL=1` | (not measured on the final tree) | | no: `memcpy` 5.3% worse after four cycles |

What the wide core is: "The front end", "Renaming several" and
"Retiring several" above. Loads, stores, divisions and the data bus
are as in X1: one of each at a time (one load or store address a cycle
through the memory port; since the twenty-eighth run a second load
beside it, if the cache or an older store has its value: "A second
load a cycle"; since the thirtieth one store behind the head retires
with it: "A second store a cycle").

**Why retiring several was slower by itself on `towers` (4,103 to 4,189
cycles),** found by comparing the two builds cycle by cycle: not a fault
in it. The data bus carries one request at a time, shared by the stores
being written at the head and the loads made ahead. Retiring a group
earlier brings the next store to the head at a different moment; when
the bus is then busy with a load, the store's write cannot be sent a
cycle ahead (`p_req`) and costs a cycle more. The cure is in the memory
side.

**What is still owed on the wide core:**

1. **Injected bugs** ("Injected bugs"): the runner over the 105 that
   have not been through it on the merged tree (twenty-first run).
2. Its size. `make ooo-synth-stat` was tried on it in the eighteenth
   run: yosys (the WebAssembly build this project installs) stopped
   with an exception after 28 minutes, with the two caches and the
   predictor's tables as flip-flops. A count needs the memories kept as
   memories, which `scripts/synth_lut6.py` does not do.

**Then, in this order** (as the eighteenth run left it):

1. *(Done: the store buffer, merged in the twenty-first run; "The
   store buffer".)*
2. **The rest of a memory that is not ideal.** Done in the
   twenty-second run: the refill of a line in the data cache and the
   fetch unit's requests one behind the other ("The refill of a line"
   has the table of what each gained: `memcpy` at thirty cycles of
   latency 139,783 cycles to 35,385, Dhrystone there 194.4 cycles a run
   to 180.3). Next, in this order, each measured on `memcpy`, `vvadd`
   and `rsort` at ten and thirty cycles:
   - **more than one refill at a time** (a few line buffers, each
     answer in the queue marked with its buffer): everything below
     needs it;
   - **a store's line fetched when its address is known**, so that the
     line is there when the store retires and the store goes into the
     store buffer instead of waiting at the head for its write (once a
     line in `memcpy` now);
   - **a stride prefetcher** that starts the next line's refill before
     a load misses in it;
   - **a second-level cache**, and with it the headline row the owner
     ruled on: main memory at thirty cycles behind the caches.
   Loads over two words from the cache were tried in the twentieth run
   (`claude/wip-ooo-ld2`): no benchmark here has one in its measured
   region, nothing gained, not kept.
   And a cache hit that takes more than the cycle the address is formed
   in.
3. A second load a cycle (**done in the twenty-eighth run**, "A second
   load a cycle": from the cache or an older store only, one TLB port;
   Dhrystone 9.2%, CoreMark 4.9%). Tried as a sketch in the eighteenth run, on
   top of the stores' change, without translation or PMP for the second
   one (so: machine mode only, and not kept anywhere): Dhrystone 235.8
   to 230.9, CoreMark 189,542 to 184,492 (2.7%), `towers` 13%, `median`
   7%. The real thing needs a second translation and a second PMP check
   (`rtl/rv32_mmu.v` has one data port and cannot change; a second
   `rv32_pmp` written to alongside the first would do for PMP).
4. More than one branch a cycle: a branch target buffer in the fetch
   unit (**done in the twenty-fifth run**, "The branch target buffer":
   the group goes on behind a jump the unit followed; CoreMark 0.3%),
   two predictions and two trainings a cycle (not done), a group that goes on behind a
   branch predicted not taken (12% of CoreMark's cycles end a group
   there, 14% behind a jump predicted taken).
5. Loads past stores whose address is not known, with a predictor of
   which may not (**done in the twenty-seventh run**, "Loads past
   stores": a table of loads that were wrong, no store sets; Dhrystone
   0.6%, `qsort` 2.2%); move elimination (not done). A larger window only if something
   then says it is short (the table above: it is not now).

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

## Each technique taken out of the finished core

The table of "X4: the plan and what each step gained" has every step
measured when it was added, on the core of that day, and most of its
early rows with one memory only. The owner's ruling asks for every
figure at the ideal memory and at 4, 10 and 30 cycles, and the note of
2026-12-13 for the table "as the core stands". Neither can be had from
the old rows, so `scripts/ooo_ablate.py` (`make ooo-ablate`, begun in
the thirty-seventh run) measures the other way round: the core as it
is, and the same core with one technique switched off by its switch,
21 configurations at 5 memories, 105 builds of the SoC, each run
through `scripts/bench.py` (which verifies every program's output, so
a combination of switches that computes something wrong would be
reported as such and not measured). The figures go to
`docs/ooo_ablation.txt` with a hash of the sources they were measured
on; `make ooo-ablate-table` prints the two tables (Dhrystone, cycles a
run; CoreMark, cycles an iteration; the difference to the full core in
percent) and says how many figures are missing. It is hours of
simulation and not in `make check`; it takes up where the file stops.

**Complete since the thirty-ninth run (2026-12-13): 210 of 210 figures,
all of one tree (the hash `3b5aafd7b0e8`), and the two tables are in the
README.** One cell has no figure: without a data cache, at thirty
cycles, CoreMark's hundred iterations did not end within the 200,000,000
clock cycles the script allows (`RESULT TIMEOUT`, no wrong output); the
file has `FAILED` there and the table says "no figure". The hash covers
`rtl/`, `rtl_ooo/`, `soc/`, `gpu/rtl/`, `tb/`, the benchmarks' sources
and `scripts/run_soc.py`: after any change to those `--table` counts
these lines as another tree's and prints nothing from them, so the
README's copy then is of commit `1fe1925`'s tree and says so here.
What stands out (Dhrystone, then CoreMark; cycles more without it):
the width most of all (one renamed and retired a cycle: +188% and
+146%; two: +49% and +28%; one ALU: +96% and +86%); the data cache with
what hangs on it +49% and +26% even with the SoC's memory and many
times that with a slow one; TAGE +15% on both at every memory; the
multiplier's pipeline +32.5% on CoreMark and nothing on Dhrystone but
2% at thirty cycles; the second load +7.9% and +4.4%; the group going
on behind a branch +4.7% and +0.9%; the larger window +3.9% (6.2% at
thirty cycles) and +0.4%; the store buffer nothing with the SoC's
memory and +115% to +1,123% on Dhrystone with a slower one. **Two
techniques cost on these two programs:** without the branch target
buffer Dhrystone takes 0.7% fewer cycles (CoreMark 0.4% more), and
without loads going ahead of stores both take 0.1 to 0.5% fewer; they
were kept for what they gain elsewhere ("The branch target buffer",
"Loads past stores"), and this table is the place that says what they
cost here. The return stack, the indirect predictor, the refill of
whole lines, several refills at a time, the store's word and the
prefetcher move Dhrystone by 0.2% at most and CoreMark by 0.5% at most
(the indirect predictor), at any memory: both programs live inside the
caches, and one technique covers for another.
The small benchmarks' cycles are in the file for whoever
wants those rows.

What such a table says and does not say: a row is what the finished
core loses without that one technique, with every other still there.
That is not what the technique gained when it was added (the first
table), and the rows do not add up: two techniques that cover for each
other each look cheap alone. Three rows take more than one switch out
because the others cannot work without it (no data cache: no store
buffer, no second store, no second load; no store buffer: no second
store). The switches' other combinations are not built by `make ooo`
and have no tests of their own beyond the benchmarks' checks of their
own output in this script; `make ooo` builds `ooo-small` (the window),
`ooo-nomdp`, `ooo-noload2`, `ooo-nost2` and `ooo-late` and puts them
through the tests.

## Where X4 stops

The owner's note of 2026-12-13 in `ROADMAP.md`: no more techniques are
added to this core; X4 is finished as it stands and X5 (several cores)
is next. So the following were **left by the owner's choice, not
tried**, and nothing here says what they would gain or cost:

- **Two predictions a cycle** (and two trainings): there is one, so the
  group renamed in a cycle ends at its second branch or jump.
- **Store sets**: which store a load depends on. The table of "Loads
  past stores" only knows that a load was wrong before and makes it
  wait for every older store's address.
- **Move elimination** and any other renaming trick.
- **More memory ports**: a second load that can go to the bus, a
  second TLB port, a second store address a cycle, more than one store
  behind the head retiring with it.
- **Eight fill buffers**: `claude/wip-ooo-fill8` has one commit that
  widens `OOO_DC_FILLS` to 8 (the default still 4). It lints at 1, 4
  and 8 and was measured ("Eight buffers, tried and not kept as the
  default", above: a trade, not a gain everywhere); it was never
  through `make ooo`, is not merged and will not be: a closed
  experiment (`docs/STATUS.md`, "Branches ahead of `claude/dev`").

Also left, not by that note but for want of a tool: the size of the
core with the larger window ("Size" has the smaller one's;
`make ooo-synth-stat` does not finish on this one: `PROGRESS.md`,
thirty-third run).

"Ideas not tried", below, is the older list of smaller things; they are
left in the same way.

## Ideas not tried

- Load data forwarded to a waiting instruction in the cycle it arrives.
- A second TLB and PMP port, so that the speculative side need not stand
  back while the head is asking.
- Putting back the return stack's contents, not only its top, after a
  misprediction.
- Training the plain counter when a new tagged entry is still unproven
  is done; the periodic ageing of the useful counts that TAGE usually
  has is not.
