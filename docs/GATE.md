# The two gates

The owner's split of 2026-12-14 (ROADMAP.md, "The gate made shorter").

- **`make check`, the quick gate**: every kind of check, in a shorter form
  where the full one is long. `claude/dev` always passes it; every merge
  needs it green on the merge's tree. As four pieces side by side:
  `scripts/gate.sh [commit] [directory]`, then `scripts/gate.sh --status`.
  Its limit is 45 minutes of wall-clock time on four processors.
- **`make check-long`, the long gate**: every check whole, what `make
  check` was until the split (`CHECK_LONG` in the Makefile is that list,
  unchanged). As five pieces: `scripts/gate.sh --long`. About 2 h 15 min.
  It runs on `claude/dev` at least once a day and before a milestone's box
  is ticked; its result and commit go in `PROGRESS.md`. A red long gate is
  fixed first, like a red quick one.

Nothing is in neither: each `q-*` target of the Makefile is a part of a
long target or the long target itself, and its comment says what it leaves
to `make check-long`. `scripts/gate.sh` refuses to start if its pieces are
not the Makefile's lists.

## What the quick gate keeps, and what it leaves to the long one

| quick target | what it runs | left to `make check-long` |
|---|---|---|
| `lint`, `mutants-apply`, `isa-ref`, `mp-ref` | whole | nothing |
| `q-core` (and `q-ooo`: the same on the out-of-order core) | official and directed tests on both simulators; the 200 random programs and their coverage on Verilator; 40 of them (`QSEEDS`) on Icarus Verilog, with wait states and on the two builds with the other multipliers | the other 160 seeds there |
| `q-smode` | the supervisor build: official tests (with the `v` environment) and directed tests on both simulators, 40 random and 30 random paging programs (`QPSEEDS`) on Verilator, 6 paging programs on Icarus Verilog, the TLB of two entries | the other seeds; official, directed and random tests with wait states on this build |
| `q-ooo-smode` | the out-of-order core's supervisor build: the same on Verilator; on Icarus Verilog 2 paging programs only; the TLB of two entries with 10 paging programs (`QPSEEDS_TLB2`) | what `q-smode` leaves, and this build's official and directed tests on Icarus Verilog, the other paging programs with the small TLB |
| `q-soc` | the SoC's four programs on Verilator and `hello` on Icarus Verilog; `video-test`, `demo-quick`, `bench` whole | the other programs on Icarus Verilog |
| `q-board` | `board-test`, `january-test` whole | synthesis and the netlists (`board-gate`), `board-demo`, `chip`, `chip-layout-selftest`, `chip-padring-check` |
| `q-formal` | the 5 consistency checks and 12 of the 62 instruction checks, each with its proof of not being empty | the other 50 instructions |
| `q-gpu` | `gpu-test`, `gpu-soc-test` whole | nothing |
| `npu-test` | whole (the neural engine, merged 2026-12-14) | nothing |
| `q-npu-soc` (and in `q-ooo-soc`: the same on the out-of-order core) | the engine in the SoC (X14): `sw/nputest` on the model and on both simulators, the demo on the model and on Verilator | the demo on Icarus Verilog (`npu-soc-test`) |
| `q-os` | the kernel's tests on the model and the RTL, the short session on both simulators, the filesystem's tests with 6 power cuts restarted and 12 checked on the host (`Q_FS_CUTS`, `Q_FS_QUICK_CUTS`; the long gate: 24 and 40) and the shell sessions on the model, one shell session and the short picture sessions on the RTL (`Q_GFX`), the racer driving itself for twelve pictures on the RTL with `gpu2.v` | the other power cuts on the model, the filesystem and the other sessions on the RTL, the other picture sessions, Lua, the racer's figures on four GPUs (`racer-bench`) |
| `q-web` | `web-test` whole | Linux's boots (`linux-boot`, and `linux-smp`: four harts on the model and on four pipelines) and Linux in the web page (`web-linux-test`, in the long gate since 2026-12-16, after `linux-boot` in piece 5; about 3 minutes with the image built) |
| `q-cc` | rcc's own tests and its bootstrap; the system's assembler (`os/bin/as.c`) against the GNU assembler on the host, and inside the system in a short form (three programs built there in 4 MiB; since 2026-12-16, half a minute more) | the operating system's sessions with rcc's programs, on the model and on the RTL (`cc-rtl`); the assembler inside the system in full (eight programs, the shell and itself among them; in `cc-test`, five minutes more) |
| `q-mp` | 1 and 2 pipelines: `tests/mp` and 10 random programs (a few on Icarus Verilog), the bare program on the SoC, the kernel's tests and the short session on 2 processors on the model and the RTL, the parallel workload on 1 and 2 (at least 1.8 times as fast) | 4 cores everywhere, the other random programs, the shell's sessions on several processors |
| `q-ooo-builds` | four of the out-of-order core's nine other builds (`ooo-small`, `ooo-late`, `ooo-memlat`, `ooo-l2`), with 40 random programs | `ooo-rob64`, `ooo-mulp`, `ooo-nomdp`, `ooo-noload2`, `ooo-nost2`, `ooo-smode-memlat`, the other seeds |
| `q-ooo-soc` | the out-of-order core in the SoC: the programs as `q-soc`, the benchmarks' budgets on the core as it is and at 30 cycles behind the second level, the kernel's tests and the short session, `q-npu-soc` | the budgets of the other five builds, the shell's sessions and the pictures on it (`ooo-os`) |
| `q-pe` | fast cores and small cores (X11): on the model the kernel's tests and the short session on two fast cores and two small, the mixed workload on 2 + 2 and 2 + 4 under twelve orders of the harts, and the command `pe` typed at the shell on 2 + 2 under four; on the RTL of 2 + 2 `sw/pesoc` (the cores the register calls fast must be the faster ones) and `sw/mpsoc` | the operating system on the RTL of such a machine: its tests, the session, the workload on four small, 2 + 2 and four fast, and the command `pe` on 2 + 2 (`pe`) |
| `q-ooo-mp` | 2 out-of-order cores: `tests/mp` and 10 random programs, the bare program on the SoC, the kernel's tests and short session, 20 random programs with a memory after four cycles; the second level the cores share (`q-ooo-l2s`): its two testbenches whole, 2 cores with 20 random programs | 4 cores, the other random programs; with the shared second level 4 cores, the other programs and the operating system (`ooo-l2s`) |

**The injected bugs, by class** (which gate must catch them; the lists
have not been run against the quick gate, so this is where each class's
catching check now is, not a count):

- caught by official or directed tests, by the coverage check or by the
  benchmarks' budgets on the default builds: `make check`;
- caught only by some of the 200 random seeds beyond the quick share, by
  wait states on the supervisor build, or by one of the builds the quick
  gate leaves out (the multiplier's bugs that need `ooo-mulp`'s eight
  cycles, `ooo-rob64`'s, the switches' builds): `make check-long`;
- several cores, where only four cores show it (`tests/mp/starve.S`'s
  bus bugs among them): `make check-long`;
- the board's netlists, the chip, Lua, Linux, rcc's programs in the
  operating system: `make check-long`.

`make mutants` and `make ooo-mutants` run the checks they always ran;
they do not use either gate's list.

## The long gate's targets, timed

`scripts/gate.sh --long` on commit `bb6dcf2` (forty-fifth run, 2026-12-14,
16:16:40 to 18:29:14 UTC for pieces 1 to 4; four processors, **nothing
beside it**). Wall-clock seconds are with the other pieces beside it (five
pieces on four processors), processor seconds are user and system time
with the target's children. `scripts/gate.sh --times <directory>` prints
this table from a gate's files. Every target passed; piece 5 stopped once
in `chip` on the PDK server's "503 Service Unavailable" after 6,348 s and
was started again from `chip` at 18:13 (the script now tries four times).

| piece | wall s | processor s | command |
|---|---|---|---|
| 1 | 22 | 15 | `lint` |
| 1 | 0 | 0 | `mutants-apply` |
| 1 | 2737 | 2070 | `mp` |
| 1 | 45 | 35 | `OOO=1 BUILD=build/ooo isa` |
| 1 | 66 | 53 | `OOO=1 BUILD=build/ooo isa-iverilog` |
| 1 | 186 | 142 | `OOO=1 BUILD=build/ooo directed` |
| 1 | 1379 | 1104 | `OOO=1 BUILD=build/ooo random` |
| 1 | 26 | 20 | `OOO=1 BUILD=build/ooo coverage` |
| 1 | 1681 | 1381 | `OOO=1 BUILD=build/ooo stall` |
| 1 | 64 | 58 | `OOO=1 BUILD=build/ooo mulslow` |
| 1 | 66 | 59 | `OOO=1 BUILD=build/ooo norvc` |
| 1 | 1677 | 1780 | `OOO=1 BUILD=build/ooo ooo-mp` |
| 1 | **7949** | **6717** | the piece |
| 2 | 7678 | 7223 | `OOO=1 BUILD=build/ooo smode` |
| 2 | **7678** | **7223** | the piece |
| 3 | 192 | 162 | `OOO=1 BUILD=build/ooo ooo-rob64` |
| 3 | 195 | 151 | `OOO=1 BUILD=build/ooo ooo-small` |
| 3 | 183 | 145 | `OOO=1 BUILD=build/ooo ooo-late` |
| 3 | 263 | 197 | `OOO=1 BUILD=build/ooo ooo-mulp` |
| 3 | 117 | 91 | `OOO=1 BUILD=build/ooo ooo-nomdp` |
| 3 | 115 | 86 | `OOO=1 BUILD=build/ooo ooo-noload2` |
| 3 | 120 | 90 | `OOO=1 BUILD=build/ooo ooo-nost2` |
| 3 | 210 | 164 | `OOO=1 BUILD=build/ooo ooo-memlat` |
| 3 | 238 | 193 | `OOO=1 BUILD=build/ooo ooo-smode-memlat` |
| 3 | 545 | 426 | `OOO=1 BUILD=build/ooo ooo-l2` |
| 3 | 1498 | 1179 | `OOO=1 BUILD=build/ooo soc-test` |
| 3 | 709 | 553 | `OOO=1 BUILD=build/ooo ooo-bench` |
| 3 | 1601 | 1253 | `OOO=1 BUILD=build/ooo ooo-os` |
| 3 | **5986** | **4690** | the piece |
| 4 | 7 | 4 | `isa-ref` |
| 4 | 16 | 8 | `mp-ref` |
| 4 | 19 | 14 | `isa` |
| 4 | 29 | 24 | `isa-iverilog` |
| 4 | 59 | 40 | `directed` |
| 4 | 242 | 216 | `random` |
| 4 | 20 | 15 | `coverage` |
| 4 | 442 | 369 | `stall` |
| 4 | 40 | 30 | `mulslow` |
| 4 | 40 | 30 | `norvc` |
| 4 | 2745 | 2253 | `smode` |
| 4 | 348 | 274 | `soc-test` |
| 4 | 20 | 15 | `video-test` |
| 4 | 30 | 24 | `demo-quick` |
| 4 | 136 | 103 | `bench` |
| 4 | 158 | 123 | `board-test` |
| 4 | 2291 | 2125 | `formal` |
| 4 | 889 | 894 | `board-gate` |
| 4 | 64 | 60 | `january-test` |
| 4 | 115 | 103 | `gpu-test` |
| 4 | 40 | 45 | `gpu-soc-test` |
| 4 | **7750** | **6769** | the piece |
| 5 | 5059 | 3754 | `os-check` |
| 5 | 87 | 56 | `web-test` |
| 5 | 795 | 571 | `linux-boot` |
| 5 | 341 | 310 | `board-demo` |
| 5 | 273 | 259 | `chip` |
| 5 | 186 | 129 | `chip-layout-selftest` |
| 5 | 459 | 440 | `cc-test` |
| 5 | 165 | 163 | `cc-rtl` |
| 5 | **7365** | **5682** | the piece |

The long gate since (`scripts/gate.sh --long` on `401c8d8`, forty-eighth
run, 2026-12-15, 01:16:03 to 03:33:52 UTC, with `npu-test` and
`npu-soc-test` in it; nothing beside it but lint and two small
testbenches at the lowest priority; the machine was not kept, so only the
pieces' totals): pieces 1 to 5 took 7,714, 7,365, 7,666, 7,351 and 8,265
seconds of wall-clock time (6,070, 5,997, 5,998, 5,831 and 6,261 of
processor time). `ooo-l2s` (the second level the cores share) joined
piece 3 after that gate and is not in these times.

With it, and with the bound on the speed-up of several out-of-order cores
in `ooo-mp` (`scripts/gate.sh --long` on `3f8a909`, fiftieth run,
2026-12-15, 07:17:00 to 09:15:38 UTC, 1 h 58 min 38 s, a machine with
nothing built and nothing beside it): pieces 1 to 5 took 7,111, 6,159,
7,065, 6,176 and 7,083 seconds of wall-clock time (5,731, 5,123, 5,583,
4,952 and 5,354 of processor time); `ooo-l2s` 586 s (452), `ooo-mp` 2,160
s (1,923).

The fifty-second run's (`scripts/gate.sh --long` on `90e1373`,
2026-12-15, 13:18:12 to 16:21:27 UTC, a machine with nothing built, and a
slower one: `os-check` 5,871 s where the fiftieth run's took 5,059), with
`linux-smp` and `chip-padring-check` new in piece 5: **every target passed,
in seven parts instead of five.** Piece 5 as it stands would have ended
after 3 h 20 min, so its list was cut in three while it ran, each part in
its own worktree of the same commit (`GATE_PIECES=5 GATE_FROM5=<target>`
with a directory of its own): `os-check` 5,871 s, `web-test` 99,
`linux-boot` 874, `linux-smp` 2,341, `board-demo` 540 (9,725 together);
`chip` 550, `chip-layout-selftest` 312, `chip-padring-check` 1,388;
`cc-test` 601, `cc-rtl` 434, `npu-test` 407, `npu-soc-test` 767. Pieces 1
to 4 took 10,482, 9,898, 10,221 and 9,312 seconds of wall-clock time
(7,956, 7,617, 7,643 and 7,079 of processor time), with the two extra
parts beside them from 15:33. **Piece 5 no longer fits beside the others
in a run of three hours: it wants cutting in two in the script** (the chip
targets and what follows them as a sixth piece); not done yet.

## The quick gate's first run (not complete)

`scripts/gate.sh` on commit `7760769` (forty-fifth run, 18:31:16 UTC;
piece 3 had started at 18:29:30 at the lowest priority beside the long
gate's last target, so its first two minutes are not clean). **Pieces 1,
3 and 4 passed, after 27 min 31 s, 29 min 26 s and 31 min 37 s. Piece 2
was in its last command (`q-mp`'s parallel workload) after 35 minutes
when the run had to stop; nothing had failed in its log.** So the quick
gate has not passed yet and is not merged.

| piece | wall s | processor s | target |
|---|---|---|---|
| 1 | 13 | 12 | `lint` |
| 1 | 15 | 10 | `mutants-apply`, `isa-ref`, `mp-ref` |
| 1 | 310 | 283 | `q-core` |
| 1 | 397 | 412 | `q-smode` |
| 1 | 156 | 131 | `q-soc` |
| 1 | 191 | 181 | `q-board` |
| 1 | 414 | 512 | `q-formal` |
| 1 | 152 | 151 | `q-gpu` |
| 2 | 1442 | 1129 | `q-os` |
| 2 | 72 | 53 | `q-web` |
| 2 | 370 | 366 | `q-cc` |
| 2 | not ended (over 200) | | `q-mp` |
| 3 | 887 | 940 | `q-ooo` |
| 3 | 582 | 607 | `q-ooo-builds` |
| 3 | 296 | 298 | `q-ooo-soc` |
| 4 | 1264 | 1455 | `q-ooo-smode` |
| 4 | 632 | 726 | `q-ooo-mp` |

To do before it is the gate: `q-os` is too long (24 minutes, most of it
the filesystem's power cuts on the model: give `os_fs_test.py` fewer
cuts there and leave the rest to the long gate); `q-ooo-smode` is 21
minutes (fewer tests on Icarus Verilog); move `q-mp` to piece 1 or 3,
which have a quarter of an hour to spare; then a whole run with nothing
beside it, and an injected bug that it must catch.

**Forty-sixth run (2026-12-14): trimmed, still not run.** After the first
run above: `q-os` with 6 and 12 power cuts, `q-ooo-smode` with a list of
its own (table above), `npu-test` (3 min 22 s by the backup builder's
measure) in piece 1; `q-mp` stays in piece 2, which the trim of `q-os`
leaves room in. The long gate had the machine for the whole of that run
(the gate on arrival, below), so the quick gate's passing run, its time
and the injected bug are still owed.

## The quick gate's passing runs

**Forty-sixth run (2026-12-14), `afeec40`, 21:17:07 to 21:39:53 UTC,
nothing beside it: GATE PASSED (quick: 4 pieces) in 22 min 46 s.** Pieces
ended after 22 min 46 s, 18 min 39 s, 21 min 43 s and 13 min 17 s. Wall
seconds per target: `q-core` 230, `q-smode` 270, `q-soc` 121, `q-board`
138, `q-formal` 258, `q-gpu` 109, `npu-test` 204; `q-os` 534, `q-web` 62,
`q-cc` 295, `q-mp` 227; `q-ooo` 709, `q-ooo-builds` 396, `q-ooo-soc` 196;
`q-ooo-smode` 144, `q-ooo-mp` 652. That it can fail (a commit never
pushed, with two bugs from the lists): `sra_as_srl` stopped piece 1 in
`lint` and, by hand, `q-core`; `o_frees_the_new_register` stopped piece 3
in `q-ooo`.

The long gate as the gate on arrival of the same run (`69c2c1f`, 19:16:20
to 21:16:53 UTC): GATE PASSED (long: 5 pieces), ended after 119, 119, 91,
121 and 112 minutes.

Later runs' times are in `PROGRESS.md` (a change to this file would leave
the commit a gate passed on).

## The long gate of the last state (2026-12-18, on the owner's laptop)

From 2026-12-18 the long gate is not run by the scheduled runs: three in
a row could not finish it on four cloud processors (about ten hours of
processor time; nothing failed; `PROGRESS.md`, seventieth to
seventy-second runs). The owner's session ran it on a laptop with 14
processors and wrote the record, which is the long gate's record for the
last state (ROADMAP.md, "Ending finished", 7):
[gate-laptop-de17aee.md](gate-laptop-de17aee.md). **All 64 targets of
`make check-long` passed on `de17aee`**, and the two that read what was
merged after it (`pe`, `os-check`) passed again on `b0f524a`. That file
has every target's wall-clock and processor seconds on that machine; the
cloud machines' times, target by target, are in
[gate-times-bb247ed.md](gate-times-bb247ed.md) (the last whole pass
there, 2026-12-17) and [gate-times-2114f1a.md](gate-times-2114f1a.md).
The quick gate's times: [gate-times-quick-fd28d40.md](gate-times-quick-fd28d40.md)
(62 minutes for its four pieces on 2026-12-18, `fd28d40`, of which
`q-gpu` alone is 36; the 22 min 46 s above is 2026-12-14's, before GPU
v2's checks were in it).

