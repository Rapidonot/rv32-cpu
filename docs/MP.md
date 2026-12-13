# Several cores (roadmap X5)

State (thirty-ninth run, 2026-12-13): **on `claude/dev` there is only the
reference model with several harts and its test programs (`make mp-ref`).
Everything else is on the branch `claude/wip-mp`, where this file is the
full description**: 1, 2 or 4 pipelines (`rtl/rv32_core.v`) on one data bus,
every run compared with the model; the SoC with 2 or 4 cores; the operating
system on it, its kernel tests and sessions passing with 2 and 4 processors
on the model and on the RTL; a parallel workload 3.81 times as fast with
four cores as with one. It passes its own checks there (`make mp`) and has
not been through the whole gate, which is why it is not here.
`PROGRESS.md`, thirty-ninth run, has what was found on the way and what is
left. Below, from "Several pipelines on one data bus" on, is the
thirty-eighth run's text, which the branch's copy replaces. The
out-of-order core is always alone.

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

## Not done

In order: a SoC with several cores
(`soc_timer.v` has one `msip` and one `mtimecmp`; block RAM has two ports,
so the instruction ports of more than one core need thought); the kernel
made safe for several processors; a parallel workload and its speed-up.
