# Several cores (roadmap X5)

State (forty-first run, 2026-12-14): **merged into `claude/dev` after the
whole gate passed on the branch; `make mp` is in `make check`.** What there is: 1, 2 or
4 pipelines (`rtl/rv32_core.v`) on one data bus in a testbench, every run
compared with the model; the SoC with 2 or 4 of them; the operating system
on it, its kernel tests and sessions passing on 2 and 4 processors on the
model and on the RTL; and a parallel workload with a measured speed-up.
Several out-of-order cores on the same bus (roadmap X9) are in
`docs/OOO.md`, "Several of this core"; what follows is the pipelines.

## The reference model

`ref/rv32_ref.c`, `+harts=<n>` (1 to 8; its header has the details). Every
hart has its own registers, CSRs, privilege mode, PMP and reservation; they
share the memory and the devices. `mhartid` is the hart's number. Per hart:
`msip` at `0x0200_0000 + 4*hart` (writing another hart's is the
inter-processor interrupt), `mtimecmp` at `0x0200_4000 + 8*hart`, and in the
testbench's devices an external request at `0x0300_0000 + 4*hart`.

The model is a sequence of steps, one instruction (or one interrupt taken)
of one hart at a time, each seeing the memory as all earlier steps left it.
LR/SC and the AMOs are therefore atomic by construction, and the model is
sequentially consistent. A store of any kind by one hart to a word ends
every other hart's reservation of that (physical) word. Which hart makes
each step is given from outside: `+order=<file>` (the first field of each
line; a trace is such a file), `+interleave=<seed>` (pseudo-random runs of 1
to 16 steps), or the harts in turn.

With one hart the model is what it was: on 2,442 runs of the gate's
programs (the official tests, the directed tests and the random programs,
with and without supervisor mode) and on the operating system's two images
the model before and after the change printed the same RESULT and wrote the
same trace (thirty-eighth run, by hand).

## The tests

`tests/mp/*.S`, assembled with `-DNHARTS=<n>`; all harts start at `_start`.

| program | what it asks |
|---|---|
| `hartid` | every hart reads a different `mhartid` below NHARTS |
| `amoadd` | 1,000 `amoadd` per hart to one word: none lost, each hart sees the value rise |
| `lrsc` | 500 additions per hart with LR/SC and retry: none lost |
| `spinlock` | an `amoswap` lock around two words updated with plain loads and stores, 300 times per hart |
| `resv_store` | a word store and a byte store by another hart each make SC fail and not write, whatever the interleaving; without one SC succeeds |
| `ipi` | hart 0 interrupts each other hart through its `msip`; per-hart `mtimecmp` |
| `fair` | while hart 0 stores in nearly every cycle the last hart still gets its share of the bus |

And random programs (`scripts/gen_mp_random.py`, `run_mp.py --random`):
every hart runs 400 random operations on its own registers and on sixteen
shared words: loads and stores of words, bytes and halfwords, every AMO, LR
and SC paired, on different words and alone, branches on what was loaded.
They expect nothing; the trace holds every value loaded and every SC's
result, and it must be the model's. No access spans two words.

`make mp-ref` (in `make check`): on the model with 1, 2 and 4 harts, in
turns and with twenty seeds, and the model told to repeat the order of a
trace it wrote. Nine bugs injected into copies of the model were all caught
(PROGRESS.md, thirty-eighth run).

## Several pipelines on one data bus

### What the core got

`rtl/rv32_core.v`: a parameter `HARTID` (what `mhartid` reads) and four
ports. A core that is alone has `mp_lock_grant` tied to 1 and
`mp_snoop_valid` to 0 and is then, cycle for cycle, the core it was.

- `mp_lock_req`, `mp_lock_grant`. While LR, SC or an AMO is in the execute
  stage (and while an LR is in the memory stage) the core asks for the lock
  and makes none of that instruction's bus requests until it is granted.
  (An SC whose reservation is gone already makes no request and does not
  wait.)
- `mp_snoop_valid`, `mp_snoop_word`: another core's write to this physical
  word was accepted in this cycle. It ends the reservation if that is the
  word reserved (the core keeps the physical word of its reservation for
  this; SC still compares the virtual address, as before).

`rtl_ooo/rv32_core.v` has the same ports, unused, so that the one testbench
and SoC take either core.

### The bus: `rtl_mp/mp_bus.v`

N cores' data buses in, one bus of the same protocol out. One request is
accepted per cycle, so all accesses are in one order. The core served last
comes last (round robin). A registered lock: while a core holds it and
still asks for it, only its requests are accepted. When a write is accepted
every other core is shown the word.

Why that makes the atomic instructions atomic:

- **AMO.** The lock is held from before the read to after the write; no
  other core's request is accepted in between.
- **SC.** Its write is requested only while the reservation stands, and the
  request is a function of the reservation in that same cycle: a write of
  another core accepted in cycle T ends the reservation at the end of T, so
  an SC that had not been accepted by then no longer asks. That alone would
  make SC atomic, but an SC that was asking and stops has taken a request
  back, which the bus protocol forbids. So SC asks only with the lock held,
  when no other core's write can be accepted; `tb/tb_mp.v` checks every
  core's requests for that rule.
- **LR.** The reservation is made when LR commits, a cycle or more after
  its read. LR holds the lock until then, so no other core's write can fall
  between the read and the reservation (it would not be noticed).

Costs, not measured yet: an atomic instruction waits at least one cycle for
the lock, and every core's loads and stores wait for the one bus.

### The testbench and what the comparison means

`tb/tb_mp.v` (`make mp`, both simulators): NHARTS cores, each with its own
instruction port into one RAM, `mp_bus`, the per-hart interrupt registers.
`+mix=<seed>` keeps a pseudo-random set of cores off the bus in each cycle,
which changes the order of the accesses from seed to seed.

The trace has one line per instruction with the hart in front, written when
the instruction retires; lines of one cycle are in the order of the harts'
numbers. The model is given that trace as its order (`+order`) and the
places where interrupts were taken (`+irqlog`), and must write the same
trace: every register value, every value loaded, every SC result.

That demand is fair only because the order of the lines is the order of the
accesses. The testbench's memory answers every request in the next cycle,
the pipeline commits on the answer and retires one cycle later, so an
access accepted in cycle g is a line of cycle g + 2 for every core, and two
accesses are never accepted in one cycle. An SC that fails makes no access;
it is decided with the lock held two cycles before its line, and any write
that ended its reservation was accepted earlier. An interrupt request
raised by a store accepted in cycle g can be acted on from g + 1 and the
interrupt's line is of g + 3 or later, after the store's.

What it does not cover:

- **Accesses that span two words** are two requests; another core's access
  can fall between them, and the model makes them in one step. The programs
  keep shared data aligned. (The cores do nothing wrong there: such an
  access is not atomic on any machine.)
- **A memory with wait states.** With answers after a varying number of
  cycles the order of the lines is no longer the order of the accesses. The
  testbench has none; a SoC with several cores will need either a fixed
  latency or a trace ordered by the bus.
- **Self-modifying code across cores**: the instruction ports are not on the
  shared bus's order.
- `mtime` and everything that depends on the exact time, as with one core.

## The SoC with several cores

`soc/rv32_soc.v` compiled with the macro `SOC_MP` defined as a number of two
or more (as the GPU is a macro: without it the file reads as it did, and the
board builds cannot come out differently). Then:

- `rtl_mp/mp_cores.v`: that many pipelines and `mp_bus.v`, with the ports
  one core has towards the SoC: one data bus, an instruction port per core.
- `rtl_mp/mp_ram.v`: the SoC's RAM with an instruction port for each core.
  **A memory for simulation**: a block RAM has two ports, and on an FPGA
  this would be as many copies of the memory as there are cores, written
  together. Nothing here has built that.
- `rtl_mp/mp_timer.v`: the timer block with an `msip` and an `mtimecmp` per
  hart, at the model's addresses.
- The UART's interrupt goes to every core; whichever has it enabled takes
  it (the firmware enables it on hart 0 only).
- No boot ROM (only hart 0's fetches would reach it); the GPU and the disk
  as with one core. Every device still answers in the next cycle.

`sw/mpsoc` (`make mp-soc`; `scripts/run_mp_soc.py`) is a bare program for it:
every hart with its own stack, 2,000 `amoadd` per hart to one counter, 500
additions with LR/SC, 300 updates of a pair of words under a lock built from
`amoswap`, a line printed by every hart in turn, hart 0 interrupting each
other hart through its `msip`, and every hart's own timer interrupt, which
must arrive in the order of the times asked for. Its output does not depend
on the interleaving and must be the same on the RTL with 2 and 4 cores
(Verilator; 2 on Icarus Verilog), on the SoC with one core, which has no
`SOC_MP` at all, and on the model with 1, 2 and 4 harts in turns and under
ten random interleavings.

**It found a fault in `mp_bus.v`** the first time it ran with four cores:
it never ended. A core holding the program's lock was never served. Two
cores trying to take that lock, an `amoswap` in a loop each, hand the bus
lock to each other; the one cycle between two holders is the only one in
which a plain request is served; and the round began again behind the core
served last, which was always one of those two, so the turn fell to hart 0,
reading in a loop, every time, and never to the core that wanted to store
and release. Requests served under the bus lock no longer take a turn in
the round. `tests/mp/starve.S` is that case for `tb/tb_mp.v`: on the bus as
it was, with four cores, `RESULT TIMEOUT`; the random programs and `fair`
had not found it (with two cores it cannot happen, and a random mask on the
cores breaks the pattern).

## The operating system on several processors

The kernel (`os/kernel`) is one critical section. A hart takes the kernel
lock when it enters from user mode and gives it back when it returns there,
or when its scheduler finds nothing to run; a process that gives the
processor away inside the kernel hands the lock to the scheduler it switches
to. Kernel code therefore still runs as on one processor, and what several
harts buy is user code running at the same time. This is the simplest design
that is correct, and its limit is plain: programs that spend their time in
the kernel gain nothing.

- **Per hart**: a `struct cpu` (the running process, the scheduler's
  context, the next timer tick), reached through `tp`. User programs may use
  `tp` for themselves; `trap_entry` reloads the kernel's from a word of the
  trap frame, where `trap_return` leaves it on the way out.
- **Schedulers**: every hart runs the same loop over the one process table.
  A process may run on another hart each time it is scheduled; each switch
  writes `satp` and flushes that hart's TLB, as it did, so no hart keeps
  translations of a process that ran elsewhere in between.
- **Waiting**: WFI is a no-op on this core, so a scheduler with nothing to
  run counts down in registers with interrupts on (`idle_wait`, no loads or
  stores: the idle harts leave the bus to the others), and any interrupt
  ends the wait. When a process becomes runnable, a hart that waits is sent
  an inter-processor interrupt.
- **Time**: every hart has its own timer for its time slices; the time of
  day is counted by hart 0's.
- **The firmware** (`os/fw`): a stack per hart; harts other than 0 wait in
  it after reset until the kernel starts them (`SBI_HART_START`; the kernel
  finds out how many there are by reading the `msip` registers until one is
  a bus error); `SBI_IPI` sets another hart's `msip`, which arrives there as
  the supervisor's software interrupt. The console's interrupt is hart 0's.

With one hart the console output of every test is what it was.

Two tests assumed one processor and were corrected, neither made weaker on
one: `os/user/smoke.c` took one `read` from a pipe for the whole of what a
child writes in two pieces (it reads to the end now), and `ktest.c` required
of the process that waits for the test that it be sleeping or runnable,
which with several processors can also be running.

Eleven bugs injected into the kernel's and the firmware's part of this
(`tests/os_mutants.txt`, names `mp_...`; `scripts/os_mutants.py` judges
them by the kernel tests on the model with two and four harts, in turns and
in a random order, then by the workload below on two): **11 of 11 caught**,
the last (`mp_fw_ipi_to_self`) only after the workload got its third part,
because it had survived.

`make os-mp`: with 2 and with 4 processors, the kernel's test suite (21
tests) and the short session on the model, the harts in turns and in a
random order, and on the RTL; the seven sessions at the shell on the model
and on the RTL; and the workload below. `OS_HARTS=<n>` in the environment
makes `scripts/run_os.py` and `scripts/os_session.py` use such a machine.

### The speed-up

`os/user/par.c` (`scripts/os_par.py`): four processes do the same piece of
work and send their results through a pipe, once with work that stays in
registers (600,000 steps of a generator each) and once with work that loads
and stores in every step (a table of 4,096 words). The results must be the
same on any number of processors (they are also what a few lines of Python
compute). The time is the kernel's own count of timer ticks, 100,000 clock
cycles each, from before the first fork to after the last wait. On the RTL
(Verilator, the SoC of the operating system, every device answering in the
next cycle):

| processors | compute, ticks | memory, ticks | the whole run, clock cycles |
|---|---|---|---|
| 1 | 221 | 247 | 59,021,821 |
| 2 | 111 (1.99 times as fast) | 126 (1.96) | 31,901,877 |
| 4 | 58 (3.81) | 65 (3.80) | 20,706,495 |

(The whole run includes the boot and the program's last part, which
sleeps eighty ticks whatever the machine.)

What this is and is not: four processes that share nothing, on a kernel they
hardly enter, on cores whose data accesses all go through one bus that
serves one request a cycle. The work with a load and a store in every step
was where that bus showed while harts waited for the kernel lock with
`amoswap` (3.63 against 3.81, measured before the lock was changed; below).
A workload that lives in the kernel would show the one lock instead; none
was measured. `make os-mp` fails if either four-core figure falls below
3.5.

The program's last part asks something else: forty times a child waits in
a `read`, the parent sends it a byte, works for a third of a tick without
entering the kernel, and then asks without waiting whether the child has
ended. With several processors and one of them free it must have, all
forty times: the kernel sends the free one an inter-processor interrupt.
(With that interrupt sent to the wrong hart: none of forty, on the model.)

### Waiting for the kernel lock, and the bus

The first kernel waited for its lock with `amoswap` in a loop. On the RTL
with four cores three of the seven sessions then lost typed characters
(`sort-r` for `sort -r`), which the model, having no time, could not show.
An atomic instruction takes the shared bus for itself; two harts waiting
like that pass the bus lock between them and leave every other hart one
plain request in about five cycles, to share. Hart 0's firmware, entering
its trap handler with sixteen stores, did not reach the UART's receive
register before the next character arrived (the testbench types ten times
as fast as the board's 115,200 baud allows). The kernel now looks at the
lock with a plain load, tries `amoswap` only when it reads free, and waits
sixteen rounds in registers between looks; the sessions pass with four
cores.

That is the kernel being polite to a bus that can be hogged, and the bus
is still what it is: **`mp_bus.v` gives atomic instructions priority
without bound**. A bus that served the plain requests already waiting
before it gave the lock to the next core would bound the wait; it was not
built.

## Fast cores and small cores

Roadmap X11: one SoC with out-of-order cores and pipelines, as a phone's
processor has performance cores and efficiency cores.

**The hardware.** `rtl_mp/mp_cores.v` compiled with `MP_BIG=<k>`: of its
N cores, harts 0 to k-1 are out-of-order cores (`rtl_ooo/`) and the rest
pipelines (`rtl/`). Both kinds already kept the rules of the one data bus
(`mp_bus.v`: the lock for atomic instructions, every store shown to the
others), so nothing between them is new; the out-of-order cores have
their caches, the pipelines none. The two cores are modules of the same
name on purpose, so the build reads the pipeline under another
(`scripts/pe_gen.py` writes `rv32_ecore` and `rv32_ecsr` from `rtl/`,
changing the names and nothing else; neither `rtl/` nor `rtl_ooo/` is
touched). `make sim-pe-soc PE_SOCS=4b2` builds the SoC's simulator with
four cores of which two are fast (`build/pe/soc4b2`); `4b4` is a machine
of out-of-order cores alone. Simulation only, like every SoC of several
cores here.

**Which is which.** The timer block has one more register in such a
machine, read only, at `0x0200_8000`: a bit for each hart that is a fast
core (`rtl_mp/mp_timer.v`, parameter `BIG`). In a machine of one kind
nothing is at that address, as before. The reference model has the same
register with `+big=<k>`; that is all it has of this, a model having no
speed.

**The kernel** (`os/kernel/proc.c`, "two kinds of core") reads the
register at boot and, if some cores are fast and some are not, says so
("rv32 kernel: 2 fast cores, 2 small") and schedules by kind. What a
process is, it shows: a turn that a timer tick ends counts it up, going
to sleep sets it back to nothing; after two used-up turns in a row it is
a *busy* process. A fast core takes a busy process if one can run, else
any. A small core takes one that is not busy; a busy one it takes only
if no fast core is free for it or about to be, and otherwise it wakes a
fast core and leaves the process to it. A process that wakes from a
sleep is offered to a small core first. Whatever can run is run by some
core: the rule decides which only when there is a choice. With one kind
of core none of this code is used, and the scheduler is what it was.

Two faults of the first version of that rule, both found by the workload
below on the model under random orders of the harts, neither by the
kernel's tests: a small core that had found a waiter for itself did not
wake a fast core for the busy process it passed over (three busy turns
in ten on small cores); and a busy process stayed on a small core for a
whole run when, at each of its ticks, the fast core happened to be busy
with a waiter (one order in three).

**The workload** (`os/user/pe.c`, `scripts/os_pe.py`): two processes
that compute and four that sleep a tick, work a fraction of one and
sleep again, at the same time. The results are the same on every
machine. The kernel counts for each process the ticks that ended a turn
of its, by the kind of core (`procinfo`), and the script requires that
of the busy processes' at least 85% fell on fast cores and of the
waiters' at least 85% on small ones. On the model, machines of 2 + 2
and 2 + 4, the harts in turns and in three random orders: 92 to 99% and
97% or more. The handful of busy turns on small cores are the first
ones, before a process has shown what it is.

Eight bugs injected into this part of the kernel (`tests/os_mutants.txt`,
names `pe_...`; `scripts/os_mutants.py` judges them by that workload on
the model): **8 of 8 caught**.

**On the RTL** (fifty-third run). Three things, each in a gate:

- *The register is true of the hardware* (`make pe-soc`, in `make check`;
  `sw/pesoc`, `scripts/run_pe_soc.py`). On the SoC of two out-of-order
  cores and two pipelines every hart does the same work alone (a
  generator, a multiplication, a table of 256 words read and written)
  and times it by `mtime`. The result is the same on every hart and is
  the one the script computes for itself; the harts the register calls
  fast took 140,742 and 140,847 clock cycles, the others 361,038 each:
  **a small core takes 2.56 times as long**, and the check requires at
  least 1.5. Before that all four add to shared words at once by AMO and
  by LR/SC and keep a pair of words under a lock: nothing lost, nothing
  torn, between the two kinds as between cores of one. `sw/mpsoc`,
  unchanged, passes on the same machine (an interrupt from hart to hart
  and a timer for each, whatever the kinds). Both also on the model with
  `+big=2`, in turns and under ten random orders.
- *The operating system on it* (`make pe`, in `make check-long`): the
  kernel's 22 tests on two fast cores and two small in 21,089,226 clock
  cycles, the short session, and the mixed workload on three machines of
  four cores.

  | machine | the workload, ticks of 100,000 cycles | busy turns on fast cores | waiters' turns on small cores |
  |---|---|---|---|
  | four pipelines (`4`) | 61 | | |
  | two out-of-order cores and two pipelines (`4b2`) | 40 | 71 of 78 (91%) | 63 of 64 |
  | four out-of-order cores (`4b4`) | 39 | | |

  (The kernel of the fifty-fifth run, which has one system call more.
  With the kernel as X11 was merged the same table read 60, 40 and 38,
  72 of 77 and 64 of 64: a few hundred bytes of kernel move where the
  ticks fall, and that is the size of what these figures cannot tell
  apart.)

  **Two fast cores and two small do the mixed workload in 0.66 of the
  time of four small ones, and take 1.03 times as long as four fast
  ones** (0.67 and 1.05 with the earlier kernel; the check allows 1.2). What that says and does not: the
  workload has exactly two processes that compute, so two fast cores are
  all it can use, and the two cores that cost the most are the two that
  were left out. The time is counted in whole ticks, so 40 against 39 is
  one tick and no finer. With three busy processes the mixed machine
  would fall behind four fast cores by more; that was not measured.
- *Its cost.* `make pe-synth-stat` (`scripts/synth_mem.py`; not in a
  gate): each core by itself through yosys as six-input LUTs, flip-flops
  and bits of memory, the memories left as memories. A count for
  comparing the two, not a fit: the script says what it leaves out. The
  figures are in the README's status block, "Several cores", with the
  date they were taken.

**Injected bugs in the hardware's part** (`tests/mutants.txt`, names
`pe_soc_...`, judged by `make pe-soc` through `scripts/run_mutants.py
--only pe_soc_`): the register missing, naming the pipelines, naming
every hart, naming only hart 0, and answering at every address of the
timer block. **5 of 5 caught** by the runner in the fifty-third run
(when the register's parameter was still set from `soc/rv32_soc.v`; it
is now the timer block's own default, with the same five fragments; the
baseline, the unchanged RTL, passing in the same machinery): the
missing register by hart 0's trap, the two that name the wrong number of
harts by the output, and the one that names the pipelines by the times
alone (the output is as expected; the harts it calls fast are the slower
ones).

**Shown plainly: the command `pe`** (fifty-fifth run; `os/bin/pe.c`,
on the disk in `/bin`). Typed at the shell of a machine with two kinds
of core, it runs the same workload twice, first with the scheduler
*blind* to the kinds (every core the same to it: the scheduler of a
machine of one kind, which is what the kernel was before X11) and then
*aware* of them, and while it runs draws a line for each core, named P
(fast) or E (small), with what is on it at that moment, again every two
ticks. `pe` draws the picture in place; `pe -l` writes each below the
last. After each run it prints, for each process, how many of its turns
a timer tick ended on a core of each kind (the kernel's counts), and at
the end both times and their ratio. In a machine of one kind it runs
once and names no kinds.

What it needed of the kernel is one system call, `cpu(op, a, b)`
(`os/include/syscall.h`): `CPU_INFO` copies out, for all the cores at
one moment, whether each is a fast one and the process running on it;
`CPU_KINDS` switches the scheduler's heed of the kinds off and on (the
kernel goes on counting each process's ticks by the kind of core either
way; in a machine of one kind the call fails). The kernel's test suite
has checks of both.

On the RTL of two out-of-order cores and two pipelines (`make pe`, its
last command; the whole session 11,760,577 clock cycles), parts of what
the console showed:

```
$ pe -l
pe: 2 busy processes, 4 that mostly wait, on 2 fast cores (P) and 2 small (E)
scheduler blind to the kinds:
core 0 P: waiter 4
core 1 P: pe
core 2 E: busy 1
core 3 E: busy 2
 ...
busy 1: 29 turns ended by a tick on P, 15 on E
busy 2: 7 turns ended by a tick on P, 46 on E
 ...
in the pictures a busy process was on a P core 14 times, on an E core 33 times
scheduler blind to the kinds: 57 ticks
scheduler aware of the kinds:
 ...
core 0 P: busy 2
core 1 P: busy 1
core 2 E: waiter 1
core 3 E: pe
 ...
busy 1: 37 turns ended by a tick on P, 2 on E
busy 2: 36 turns ended by a tick on P, 3 on E
 ...
in the pictures a busy process was on a P core 34 times, on an E core 1 times
scheduler aware of the kinds: 40 ticks
blind 57 ticks, aware 40 ticks: 1.43 times as long blind
```

**Blind 57 ticks of 100,000 clock cycles, aware 40: the same workload on
the same cores takes 1.43 times as long when the scheduler does not know
which cores are fast.** What that figure is and is not. It is one run of
one workload, the one above, not tuned for it. The aware time is steady
(40 here; 40 for the same workload as the first process, in the table
above; 41 in another build of the command). **The blind time is not**: where a blind
scheduler leaves the two busy processes is chance, and a build of the
same program that differed in one line of its last `printf` took 52
ticks blind and 41 aware (1.27). So: somewhere between a quarter and a
half longer in the two runs made, and nothing finer is claimed. `pe`
itself is a seventh process, which wakes every two ticks to draw, and is
in the pictures; a time is that of the last process to end, taken by
that process.

The check (`scripts/os_pe.py --view`; on the model in `make check` as
part of `q-pe`, under four orders of the harts, `pe -l` and `pe` typed
one after the other; on the RTL in `make pe`): every picture has a line
for each core with the kind the machine has there, and no process on two
cores at once; the results are the same in both runs; in the aware run
at least 85% of the busy processes' turns, and of their appearances in
the pictures, are on fast cores, and 60% of the waiters' turns on small
ones (a tick ends a turn of a waiter's only a dozen times in a run);
in the blind run the busy processes' share on fast cores is at least
0.15 below the aware run's, or the switch does nothing; the last line's
ratio is that of the two times. The model has no speed: there the ticks
are printed and not judged, and the command says so in its last lines.
On the model the blind share was 0.23 to 0.52 and the aware 0.94 to
0.96.

Injected bugs, on the model. The eight `pe_` bugs of the scheduler
judged by this check instead of their own (`scripts/os_mutants.py
--pe-by-view --only pe_`): **7 of 8 caught**; `pe_not_left_for_fast`
survives it (it is caught by the workload as the first process, under
the machine of 2 + 4). (On 2026-12-18, on the `os/` of that day, the workload under the four
orders it was run with then no longer caught it: the busy processes'
turns on fast cores were 0.92 to 0.97 with the bug. Under orders 0 to 15
on 2 + 2 the unchanged kernel gives 0.93 to 0.96 and the bug 0.69 and
0.70 at orders 5 and 10; so `PE_REF` runs orders 0 to 11 since, and
catches it.) Seven new ones in the system call and the command
(`tests/os_mutants.txt`, names `pev_...`: the switch that changes
nothing, the one that cannot be switched back on, the kernel naming no
process on any core, naming the next core's, calling the small cores
fast, and the command not switching back or never switching off):
**7 of 7 caught**. Two more that I wrote were not kept, because nothing
on the model can judge them (they change times only): a blind scheduler
that still wakes small cores first, and the time taken when the command
notices the end rather than when the last process ended.

**Not done, and why.**

- *Linux is not told which core is which.* It would take a device tree
  with `capacity-dmips-mhz` for each hart and a `cpu-map`, an image built
  for it and a boot on the mixed machine's RTL (the four-hart boot on
  out-of-order cores is most of an hour of simulation, and Linux's
  scheduler would then have to be shown to act on it). There was not the
  time before the project's end; Linux has never been started on a
  machine of two kinds here, on the model or on the RTL.
- *No lock-step comparison of a mixed machine with the model.*
  `tb/tb_mp.v` compares every retired instruction of several cores with
  the model, but for cores of one kind: the order of effects it writes
  for the model follows one core's rules (when a store is visible, when
  an interrupt is taken), and a testbench for both at once was not
  written. The mixed machine is judged by programs whose output does not
  depend on how the harts' steps fall (`sw/pesoc`, `sw/mpsoc`, the
  kernel's tests, the workload), each compared with what the model
  prints; each kind of core by itself is compared in lock-step as before.
- *Only one mixed shape on the RTL* (two and two). Two and four passes
  on the model only.
- *Nothing about power*, which is what efficiency cores are for in a
  phone: there is no model of it here. What is measured is time and size.

## Injected bugs in the bus and the SoC

`tests/mutants.txt`, names `mp_...`: 18 from the thirty-eighth run (the
lock, the snoop and `mhartid` in the core, `mp_bus.v`), 14 of them judged
by the runner then and caught; `mp_bus_locked_takes_turn`, which is the
bus as it was before the fault above was mended; and five in what the SoC
adds (`mp_soc_...`, judged by `make mp-soc`). In the thirty-ninth run the
runner (`scripts/run_mutants.py --first --match ...`, after its baseline)
judged four and caught four: `mp_bus_answer_misrouted`, `mp_bus_lock_kept`,
`mp_bus_lock_two` and `mp_bus_locked_takes_turn`.

**The last six, in the fifty-sixth run (2026-12-16), on `a88f4b4`:**
`scripts/run_mutants.py --first --beside -j 2 --match
'^(mp_bus_wdata_core0|mp_soc_)'`, the unchanged RTL passing `make
mp-verilator` and `make mp-soc` in the same machinery.
`mp_bus_wdata_core0` (every write carries core 0's data): caught by
`mp-verilator`. The five `mp_soc_...` (`msip_hart0`, `msip_write_all`,
`timer_one_cmp`, `hartid_zero`, `fetch_hart0`): each fails `make mp-soc`
(`sw/mpsoc` runs to its limit of cycles on two and four harts, or prints
something else), but the runner called all five "BROKEN: 'mp-soc' did
not run", because it did not know that target's result line; it was
taught the line (`b00fa1f`) and the five were run again: "5 of 5 caught,
0 survived, 0 broken". **So all 24 bugs about several pipelines have
been judged by the runner, and all 24 were caught**, in three runs on
three states of the RTL (the thirty-eighth, the thirty-ninth and this
one); they have not been run again together on the RTL as it is.

**All 24 together, on the tree as it is at the end (seventy-third run,
2026-12-18, `fc2122c`):** `scripts/run_mutants.py --first --beside -j 2
--match '^mp_'` in a clean worktree, the baseline passing in the same
run: "Mutants: 24 of 24 caught, 0 survived, 0 broken" (19 by `mp`, the
five `mp_soc_...` by `mpsoc`; 8 minutes).

## Not done

- (Done since: the out-of-order core in a system of several, X9:
  `docs/OOO.md`, "Several of this core".)
- An FPGA build with several cores (the memory, above).
- The kernel's graphics, filesystem and Lua tests on several processors
  (the kernel tests and the seven sessions were run; nothing suggests they
  would differ, and nothing shows they do not).
- (Done since: Linux on several cores, X10: `docs/LINUX.md`.)
- Finer locks in the kernel, and any workload that would need them.
