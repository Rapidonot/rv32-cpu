# The backup builder's run log (Opus track)

Newest entry first. Since 2026-12-14 the backup builder works on its own
branch, `claude/wip-opus`, under its own lock `OPUSLOCK`, beside the main
builder (ROADMAP.md, "From here on", the owner's note of 2026-12-14). Its
entries before that are in `PROGRESS.md`, headed "backup run (Opus)".

## 2026-12-18, thirty-third backup run (10:44 to about 12:05 UTC): the CHIP.md row for N2 gated and merged into `claude/dev` (`e1ebbcb`); nothing of the Opus track left, the last state reached but for this entry

- **Lock:** OPUSLOCK taken 10:44:35Z; `claude/dev` merged in (`6d52b08`:
  the main builder's `scripts/linux_boot.py` fix for Python 3.12,
  `c82d133`). `scripts/setup.sh`: "all tools present".
- **Gate and merge:** `scripts/gate.sh 6d52b08`, 10:46:29Z to 11:54Z:
  **GATE PASSED (quick: 4 pieces)**, every `.rc` 0 (piece 4 11:08:37Z,
  pieces 2 and 3 by 11:26Z, piece 1 by 11:54Z), nothing beside it.
  `claude/dev` had moved to `fb90238` (the main builder's seventy-fourth
  run's documents, the laptop's record of `linux-boot` and `linux-smp` on
  Python 3.12, and the release of its lock: "the main builder is stopped
  (owner)"): documents only, no conflict. Merged with `OPUSLOCK` left out
  as **`e1ebbcb`**, PROGRESS entry "backup builder (Opus), merge": the
  neural engine's row in `docs/CHIP.md`'s table beside well-known
  processors (`bf5d003`).
- **State after it:** `claude/wip-opus` fast-forwarded to `e1ebbcb` (which
  takes `OPUSLOCK` out, so the lock was released by that, at about
  12:02Z); this entry is the only difference from `claude/dev`.
  `REQUESTS.md`: nothing open. `RUNLOCK`: gone. The main builder's
  schedule is off.
- **Measured:** the gate above. **Blocked:** nothing.
- **Next:** this entry is a document no command reads. A next run may gate
  the branch and merge it (then the branch and `claude/dev` hold the same
  tree); otherwise, as ROADMAP's "Ending finished" 7 says, nothing is red
  and nothing else is unmerged, and a run stops without changing anything.

## 2026-12-18, thirty-second backup run (07:44 to about 09:55 UTC): two gated merges of documents into `claude/dev` (`a6d7a43`, `bf0265b`); stale figures mended; nothing of the Opus track left

- **Lock:** OPUSLOCK taken 07:44:55Z; `claude/dev` merged in (`7ac95b6`:
  the main builder's `docs/gate-laptop-de17aee.md`, `docs/GPU.md`,
  `docs/MP.md`, its lock). `scripts/setup.sh`: "all tools present".
  `rtl_ooo/` unchanged since every verdict of `docs/OOO.md`'s table and
  `os/` unchanged since `faf6c49` (judged after it), so upkeep.
- **Gate and merge 1:** `scripts/gate.sh 7ac95b6`, 07:46:42Z to 08:42:56Z:
  **GATE PASSED (quick: 4 pieces)**. `claude/dev` had not moved; merged
  with `OPUSLOCK` left out as **`a6d7a43`**: the thirty-first run's
  documents (os-mutants 325 of 325 in README known issue 6, `STATUS.md`,
  `OS.md`).
- **Stale figures found and mended** (`7555632`): `docs/OOO.md`'s
  final-sweep table still had the `fl_` row of the old name
  `fl_parked_forever` (9 caught, 1 survived; all 283 and 2) though the
  file has `fl_parked_in_wake_cycle` in its place, caught on `6e925bf`
  (`git diff 6e925bf 515a768 -- rtl_ooo/` and `515a768 HEAD`: empty):
  now `fl_` 10 of 10, all **284 caught, 1 explained survivor**, as the
  README row said. The README's "Do the checks catch bugs?" row and
  `STATUS.md`'s operating-system row still said OS 237 of 237 of
  2026-12-10: now 325 of 325 on the `os/` of 2026-12-18.
- **Gate and merge 2:** `scripts/gate.sh 7555632`, 08:47:43Z to
  09:46:14Z: **GATE PASSED (quick: 4 pieces)**. `claude/dev` had moved to
  `4b76266` (the main builder's seventy-third run's documents and its
  lock): one conflict, in the README row above, resolved by keeping the
  main builder's row with only the OS figure changed; merged as
  **`bf0265b`**, PROGRESS entry "backup builder (Opus), merge".
- **On the branch, not merged:** `bf5d003`, `docs/CHIP.md`: the neural
  engine (N2) added to the table beside well-known processors (2,350,104
  MOS, 1,121,730 without decoupling capacitors, 13,640 diodes: N2's own
  table's figures, `scripts/chip_transistors.py --chip npu`). A document
  outside README/ROADMAP/PROGRESS, so it needs a quick gate (about an
  hour), which does not fit before this run's end.
- `scripts/os_mutants.py --check`: "all 325 apply". `claude/wip-*`
  branches ahead of `claude/dev`: all in `docs/STATUS.md` but
  `claude/wip-linux-py312` (the main builder's, made 08:02Z today; not
  mine to list or touch).
- **Measured:** the two gates above. **Blocked:** nothing.
- **Next:** (1) gate the branch (`bf5d003` or later) and merge the CHIP.md
  row. (2) Nothing of the Opus track is left; upkeep, or, if "Ending
  finished" 7 is reached, stop without changing anything.

## 2026-12-18, thirty-first backup run (04:44 to 07:36 UTC): `q-pe` under twelve orders gated and merged into `claude/dev` (`4fac50a`); `make os-mutants` finished on today's `os/`: **325 of 325 judged, all caught**

- **Lock:** OPUSLOCK taken 04:44:45Z; `claude/dev` had not moved since my
  last merge (merge: "Already up to date"). `scripts/setup.sh`: "all
  tools present". The out-of-order core's injected bugs: all 285 judged
  (`docs/OOO.md`'s table; `rtl_ooo/` last changed `b4c3928`,
  2026-12-15, before every verdict there), so this run is the gate of the
  last change and upkeep.
- **Gate and merge:** `scripts/gate.sh d2361cf` (the branch with
  `5c169b2`, the `q-pe` change), 04:46:26Z to 05:59:55Z: **GATE PASSED
  (quick: 4 pieces)**, all `.rc` 0 (piece 4 05:13:49Z, pieces 2 and 3
  05:24Z, piece 1 05:59:55Z). `claude/dev` had moved to `872a034` (the
  main builder's documents, its lock, and the owner's note that the long
  gate runs on the owner's laptop): documents and lock only. Merged with
  `OPUSLOCK` left out; PROGRESS entry "backup builder (Opus), merge"
  naming the long gate's target that reads the change (`pe`, through
  `q-pe`; and `make os-mutants`, in neither gate); pushed as
  **`4fac50a`** at about 06:03Z. `OPUSLOCK` written again with its time
  afterwards (`c60ff24`), the fast-forward having taken it out.
- **`make os-mutants`, the rest of the `g_` list** (88 not reached last
  run): first `-j 1` at the lowest priority beside the gate (13 judged,
  13 caught), then, once pieces 2 to 4 had ended, the 75 left with `-j 3`
  (05:32 to 06:34Z): **"OS mutants: 75 of 75 caught"**. So: 88 of 88.
  `scripts/os_mutants.py --check`: "all 325 apply".
- **So on the `os/` of today** (unchanged since `faf6c49` but for the
  `jobs` session, which the twenty-ninth run changed before its lists
  were judged): **325 of 325 judged, 325 caught** over the twenty-ninth,
  thirtieth and this run, two of them only after a test was mended
  (`u_sh_kill_does_not_wait`, `pe_not_left_for_fast`; no change to the
  kernel). README's known issue 6, `docs/STATUS.md` (6 and the table's
  row) and `docs/OS.md` said 237 of 237 (2026-12-10): now say this. A
  change to documents other than README/ROADMAP/PROGRESS, so it waits on
  the branch for the next gated merge (a quick gate, about 75 min, does
  not fit before this run's end).
- **Gate of these documents:** `scripts/gate.sh 4a7d07c`, begun 06:35:49Z
  with nothing beside it: pieces 4 (06:58:58Z), 3 (07:08:34Z) and 2
  (07:10:18Z) ended with 0; piece 1 was in `gpu_bench.py --cores` (then
  `npu-test`, `q-npu-soc`) at 07:31Z, about 25 minutes from its end, when
  the run had to end to leave `OPUSLOCK` free for the next run: **not
  gated whole, not merged.**
- **Measured:** above. **Blocked:** nothing.
- **Next:** (1) gate the branch (these documents; or piece 1 alone,
  `GATE_PIECES=1`, on `4a7d07c` if the machine keeps the others' `.rc`)
  and merge into `claude/dev`. (2) Nothing of the Opus track is left; then upkeep, or,
  if "Ending finished" 7 is reached, stop without changing anything.

## 2026-12-18, thirtieth backup run (01:44 to 04:35 UTC): the jobs session gated and merged into `claude/dev` (`7d8b299`); `make os-mutants`' `mp_`, `pe_`, `pev_`, `l_` lists judged: one survivor, `pe_not_left_for_fast`, caught again by twelve orders of the harts in `q-pe` (on the branch, its gate begun)

- **Lock:** OPUSLOCK taken 01:44:52Z; `claude/dev` merged in (`6c8a890`:
  its `ooo-os` fix, `fd28d40`). `scripts/setup.sh`: "all tools present".
  The injected bugs of the out-of-order core: all judged (`rtl_ooo/`
  unchanged since their verdicts), so this run is upkeep.
- **Gate and merge:** `scripts/gate.sh 6c8a890`, 01:46:24Z to 03:03:15Z:
  **GATE PASSED (quick: 4 pieces)**, all `.rc` 0. `claude/dev` had moved
  to `6c62b2c` (the main builder's documents and lock only); merged with
  `OPUSLOCK` left out, PROGRESS entry "backup builder (Opus), merge",
  pushed as **`7d8b299`** at about 03:06Z: the jobs session (`kill %1;
  jobs`) that catches `u_sh_kill_does_not_wait` (twenty-ninth run).
- **`make os-mutants`, the lists not reached last run**
  (`scripts/os_mutants.py --only <the 33 names of mp_, pe_, pev_, l_> -j 2`,
  at the lowest priority beside the gate): baseline passed, **32 of 33
  caught**; survivor **`pe_not_left_for_fast`** (a busy process is not
  left for a fast core that runs a waiter; `docs/MP.md` said it was
  caught by the workload).
- **The survivor, explained and caught.** With the bug, under the four
  orders of the harts `PE_REF` ran (`--interleave 0,1,2,3`), the busy
  processes' turns on fast cores were 0.92 to 0.97 on 2 + 2 and 2 + 4:
  above the 0.85 asked. Run by hand under orders 4 to 15: on 2 + 2 the
  bug gives **0.69 (order 5) and 0.70 (order 10)**, 0.93 to 0.96 at the
  others; the unchanged kernel gives **0.93 to 0.96 at every order 0 to
  15 on 2 + 2 and 0.91 to 0.97 on 2 + 4**. So the bug only shows under
  some orders, and today's `os/` moved it out of the four. Fixed in the
  test: `PE_REF` (Makefile) and `PE_ARGS` (`scripts/os_mutants.py`, kept
  in step) now run orders 0 to 11 (`5c169b2`); `docs/MP.md` and
  `docs/GATE.md` say so. Checked: `scripts/os_mutants.py --only <the 8
  pe_ names> -j 4`: baseline passed, **8 of 8 caught**
  (`pe_not_left_for_fast`: "the busy processes' share on fast cores is
  below 0.85", 2 + 2 order 5); `make q-pe` passes (4 min 38 s, was 3 min
  51 s in the gate; its piece ends long before piece 1). (On 2 + 1 and
  4 + 4, not in `PE_REF`, the unchanged kernel fails the 0.85 asked of
  the waiters at some orders: those machines are not judged and I did
  not change that.)
- **Gate of the change:** `scripts/gate.sh` on `5c169b2` started 03:22Z;
  pieces 2, 3 and 4 ended with 0 (03:51 to 04:06Z); piece 1 was still in
  `q-gpu` (`gpu_bench.py --cores`, then `npu-test` and `q-npu-soc` to go)
  at 04:33Z, when the run had to end: **not gated, not merged**.
- **`g_` list** (105, at the lowest priority with `-j 1` beside the gate):
  **17 judged, 17 caught** (the `g_gpu_` and `g_gpu2_` ones in list order,
  from `g_gpu_kernel_addresses` to `g_gpu2_texture_size_not_looked_at`),
  then stopped at 04:27Z for the run's end; 88 not reached.
- **So far on today's `os/`:** 187 (twenty-ninth run) + 33 + 17 = **237 of
  325 judged**, all caught once the two tests were mended (the `pe_` one
  on the branch); 88 of the `g_` list not reached.
- **Blocked:** nothing.
- **Next:** (1) the gate of `5c169b2` did not finish here: run it
  again on that commit (or on it with `claude/dev` merged in); green:
  merge into `claude/dev`. (2) The rest of the `g_` list.

## 2026-12-17/18, twenty-ninth backup run (22:45 to 01:20 UTC): N2's timing gated and merged into `claude/dev` (`1a66445`); `make os-mutants` begun: one survivor, `u_sh_kill_does_not_wait`, caught again by a test change

- **Lock:** OPUSLOCK taken 22:45:17Z (`cc17547`); `claude/dev` merged in
  (`d73ace3`: only its `RUNLOCK`). `scripts/setup.sh` on a new machine:
  "all tools present".
- **Gate:** `scripts/gate.sh d73ace3`, 22:46:56 to 23:56:51Z: **GATE
  PASSED (quick: 4 pieces)**, every `.rc` 0 (piece 1, `q-gpu` its
  longest, ended last). Then `make chip-layout-selftest` on the same
  commit (a long-gate target whose script N2's timing changes): passed
  (2 min 43 s).
- **Merge:** `claude/dev` had moved to `8a806c8` (the main builder's
  seventieth run's documents, `docs/gate-times-2114f1a.md` and its
  seventy-first run's lock: documents and the lock only). `claude/wip-opus`
  merged into it with `OPUSLOCK` left out; the merged tree differs from
  the gated `d73ace3` in `PROGRESS.md`, `README.md`, `RUNLOCK` and that
  new document only. PROGRESS entry "backup builder (Opus), merge";
  pushed as **`1a66445`** at about 00:03Z. ROADMAP's deadline for N2's
  timing (merged by 2026-12-20T00:00Z) is met.
- **`OPUSLOCK` again:** bringing `claude/dev` back into my branch was a
  fast-forward to `1a66445`, which has no `OPUSLOCK`; written again with
  the time it was taken (`d67f079`).
- **Upkeep, `make os-mutants`** (`scripts/os_mutants.py -j 4`, 325 bugs
  in `tests/os_mutants.txt`, on `1a66445`'s `os/`): the baseline passed,
  then **129 judged in list order, 128 caught, 1 survived**, before I
  stopped it at 00:37Z to deal with the survivor (the rest, mostly the
  pictures' `g_` 105 and Lua's 7, take hours).
- **The survivor, `u_sh_kill_does_not_wait`** (`kill %N` no longer takes
  the job in before the next prompt). Caught in the full run of
  2026-12-10, it now survived: the `jobs` session typed `kill %1` and
  then `jobs` at the next prompt, and on the model the killed `sleep`
  happens to end before the shell's look at its jobs before that prompt,
  so with or without the bug the report comes in the same place. A test
  that only works by the moment, not a fault of the shell. **Fixed in the
  test** (`os/tests/sessions/jobs.txt` and `.expected`, my territory; no
  change to `os/bin/sh.c` or the kernel): the line is now `kill %1;
  jobs`, so `jobs` looks right after the kill with no system call between
  that could let the job run; only a `kill` that took the job in shows
  `[1] Terminated` there. Expected output written by hand (one line
  more: `[2] Running  sleep 200000`) and then checked:
  - the session on the model: as expected (10,138,131 instructions), and
    with `OS_HARTS=2` and `4`, each also with `OS_INTERLEAVE=1`: as
    expected;
  - on the RTL in Verilator: the pipeline SoC 38,764,349 cycles; the
    out-of-order core's SoC (`OOO=1`) 34,965,592; two harts 38,361,074;
    four harts 38,399,131: **as expected, each**;
  - **the mutant:** `scripts/os_mutants.py --only u_sh_kill -j 2`:
    "caught ... line 13: got '[1] Running  sleep 100000', expected '[1]
    Terminated  sleep 100000'", **1 of 1 caught**.
  `docs/OS.md` says what the session types. Not yet through the gate
  (`q-os`, `os-test`, `os-mp`, `ooo-os` run this session): to be gated
  and merged next run.
- **Then, on the branch with the new session:** the 58 not yet reached
  of the `u_`, `cons_`, `fs_` and `npu_` lists (`scripts/os_mutants.py
  --only <their names> -j 4`, 00:53 to 01:13Z, after a first try was lost
  to a restart of this session's machine): baseline passed, **"OS
  mutants: 58 of 58 caught"**. So far on today's `os/`: **187 of 325
  judged, 187 caught** (counting `u_sh_kill_does_not_wait` as caught by
  the new session). Not reached: `g_` 105, `mp_` 11, `pe_` 8, `pev_` 7,
  `l_` 7 (138; their last verdicts are those of the main builder's runs
  that added or changed them, `PROGRESS.md`).
- **Measured:** above. **Blocked:** nothing.
- **Next:** (1) merge `claude/dev` in, `scripts/gate.sh` on it; green:
  merge into `claude/dev` (the jobs session, its mutant caught), before
  2026-12-19T00:00Z if it can be. (2) The rest of `make os-mutants`
  (the `g_`, `l_`, `mp_`, `pe_`, `pev_` lists, 138), in order, survivors explained or caught.

## 2026-12-17, twenty-eighth backup run (19:44 to 22:05 UTC): N2's timing done: the engine laid out again with hold met at every corner, every corner met at 17.39 MHz; not gated, not merged

- **Lock:** OPUSLOCK taken 19:44Z; `claude/dev` merged in (`8143a48`;
  one conflict, `OPUSLOCK` deleted there, kept here). The injected bugs
  are all judged (`docs/OOO.md`'s table; `rtl_ooo/` unchanged since), so
  this run took the last run's "Next" 1: N2's timing for the engine.
- **New machine:** `scripts/setup.sh`, then `chip_tools.py` (OpenROAD,
  53 packages) and `chip_pdk.py --signoff`, as approved for N2.
  `make npu-chip`: 21 of 21 on the netlist (4 min 57 s).
- **The change:** instead of a larger margin before routing (8,324 hold
  buffers that did not route in 45 minutes, last run), a second hold
  repair right after the first global route, with its wires in the
  delays: `chip_layout.py --hold-grt-margin` (`asic/layout.tcl`,
  `HOLD_GRT_MARGIN`; unset, the flow is unchanged). With 0.15 ns it found
  **1 endpoint and inserted 1 buffer**. Layout 19:52 to 20:54Z: router
  67,335 after the first pass, **0** after the eighteenth.
- **Timing, fresh session:** at 50 ns typical +19.870, slow −7.044
  (17.5 MHz at most), fast +24.390 ns; **hold +0.256, +0.843, +0.003 ns:
  met at every corner**. At **57.5 ns (17.39 MHz) every corner met**
  (slow +0.456 ns).
- **One net's extraction in pieces:** `sta` refused the layout: OpenRCX's
  SPEF joins `net672`'s driver to 1 of its 15 loads. Its DEF wires are
  one piece reaching all 16 pins (checked by a script) and LVS matches,
  so the fault is the extraction's. Added `sta --partial-net NET`: it
  clears such a net only if its DEF wires are one piece and, at every
  corner, the setup slack through it less 5 x R x C (0.637 ns) is above
  the design's worst (+8.548 against −7.044 at slow). **Both rules shown
  to fail:** one wire taken out of a copy of the DEF gave "2 pieces, NOT
  cleared" and the run failed; `net41` (on the slow corner's worst path)
  "NOT cleared". Without the option the run fails as before.
- **Checks on the new layout:** routed netlist **21 of 21** (`npu_test.py
  --netlist`); **DRC 0** in 53 rule tables (KLayout, 21:03 to 21:52, three
  threads); **LVS: netlists match** (Netgen 725 s, run beside DRC); 1,023
  antenna nets (was 1,032); **2,350,104 MOS transistors**, 13,640 diodes
  (`chip_transistors.py --chip npu`; the two counts agree); new
  `docs/npu-layout.png` and `npu-closeup.png`. So it replaces the
  published layout: `docs/CHIP.md` (state, figures table, the reasons,
  the clock line), the README's chip row, a note under ROADMAP's "N2's
  timing". `make npu-chip-layout` now passes `--hold-grt-margin 0.15
  --partial-net net672`. `make chip-layout-selftest` passes.
- **Not done:** the gate and the merge (the quick gate is about an hour
  and did not fit after the layout and its checks; the main builder's
  seventieth run holds RUNLOCK for its long gate). Not re-run: the whole
  `make npu-chip-layout` in one go (its steps were run one by one, above,
  on the same commit's scripts, with DRC and LVS beside each other).
- **Measured:** above. **Blocked:** nothing.
- **Next:** (1) merge `claude/dev` in, `scripts/gate.sh` on that commit,
  and if it passes merge into `claude/dev` with a PROGRESS entry, **by
  2026-12-20T00:00Z** (ROADMAP: N2's timing merged by then or left out).
  (2) Then upkeep in my territory; `make os-mutants`.

## 2026-12-17, twenty-seventh backup run (16:44 to 19:30 UTC): `make linux-smp-ooo` passes with `poweroff -f` (79,742,068 cycles, 3.25); REQUESTS 6 done; quick gate passed on `6f90702`; merged into `claude/dev` (`fe732f9`)

- **Lock:** OPUSLOCK taken 16:44Z (`1cc1c55`); `claude/dev` merged in
  (`51a7866`, G2c's last steps; no conflicts). The injected bugs are all
  judged (twenty-fourth run; ROADMAP's N2's timing says "done,
  2026-12-17"), so this run took the last run's "Next" in order.
- **`make linux-smp-ooo`** on `51a7866`, alone (16:46 to 17:14, 28 min
  15 s with the image's build; image md5
  `8df89f8c966c1e1367c8e621ea8cf5e4`, the same as before): **"booted to
  the shell, 7 lines typed, powered off; 79742068 clock cycles; four jobs
  one after another 0.78 s, at once 0.24 s of the system's time: speed-up
  3.25"**, exit 0. Into `docs/LINUX.md` ("Several harts": the row, the
  paragraph, "Not done"; "Boot time"'s summary), `docs/OOO.md` ("Linux on
  this core"), my README Linux row; REQUESTS 6 moved to "Done", "Open"
  empty.
- **Gate:** `claude/dev` merged in again (`6f90702`: PROGRESS, README,
  RUNLOCK of the main builder's sixty-ninth run); `scripts/gate.sh
  6f90702`, 17:17 to 18:21Z: **GATE PASSED** (four pieces, every `.rc`
  0). `make linux-smp` (which uses `linux/tests/smp.*`) is in the long
  gate, not the quick one; it passed by hand in the last run.
- **Merge:** `claude/dev` at `f0fedd3` + `claude/wip-opus` (`OPUSLOCK`
  left out), PROGRESS entry "backup builder (Opus), merge", pushed as
  `fe732f9` (first try). Came in with it: the first chip's layout of the
  twenty-fifth run (every corner met at 19.23 MHz, 968,745 MOS), the
  `--hold-margin` option, the Linux test's `poweroff -f`.
- **`make npu-chip`** on today's tree, to know the engine's synthesis
  still passes before the next run lays it out (`npu/npu.v` and
  `asic/synth_npu.ys` unchanged since N2): **21 of 21 cases pass** on
  the netlist (4 min 42 s; every cell model equals the PDK's).
- **A trial of the engine's layout with `--hold-margin 0.4`** (OpenROAD
  only, `chip_layout.py --chip npu run --threads 4`, 18:38Z, under a
  time limit of 2,900 s so as to end the run on time): placement and
  clock tree in 3 minutes; the repair after the clock tree **found 8,268
  endpoints with hold violations and inserted 8,324 hold buffers**;
  global routing from 18:41 still running (1,722 antenna violations
  found) when the limit stopped it at about 19:26. No routed layout, so
  nothing to time: whether 0.4 ns meets hold at the fast corner is not
  known. The published layout stays.
- **Not done:** N2's timing for the engine (its layout with DRC and LVS
  is about 2 h 30 min, more with 8,324 extra buffers to route; it did not
  fit after the Linux run and the gate).
- **Measured:** above. **Blocked:** nothing.
- **Next:** (1) the engine, alone on the machine: `make npu-chip`, then
  `scripts/chip_layout.py --chip npu run --threads 4 --hold-margin 0.4`,
  `sta` at 50 ns and at the slow corner's period, the routed netlist's 21
  cases; it replaces the published layout only if router 0, 21 of 21,
  DRC 0, LVS matching, then pictures and counts again; else a line in
  `docs/CHIP.md` on what was tried, and the engine's line there says the
  clock at which every corner is met on the old layout if one exists
  (hold fails at fast on it: then say so). (2) The quick gate and the
  merge, by 2026-12-20T00:00Z, or N2's timing is left out.

## 2026-12-17, twenty-sixth backup run (13:45 to 16:13 UTC; head `bd40f04`): Linux on one and on four out-of-order cores run again on today's image, as the owner asked first; one core passes, four fail at the end on the shutdown's race (REQUESTS 6); the session changed to `poweroff -f`; not gated, not merged

- **Lock:** OPUSLOCK taken 13:45Z; `claude/dev` merged in (`61183f5`:
  the main builder's sixty-sixth entry, G2c steps 2 and 3; no
  conflicts). **The owner's note of 2026-12-17 in "The final sweep"**
  (`b3c90f3`, added while my last run was on N2's timing) puts Linux on
  the out-of-order cores first, before N2's timing: so this run did that,
  with nothing heavy beside it.
- **`make linux`:** image `build/linux/linux.hex` md5
  `3b17def2a9e6bd97ef85bf9535200512`, the one `docs/LINUX.md` names (the
  build is reproducible).
- **One out-of-order core** (`scripts/linux_boot.py --on ooo`, 13:51 to
  14:04, idle machine): "booted to the shell, 26 lines typed, powered
  off; **197448552 clock cycles**", 0 bytes lost (the script checks).
  Into `docs/LINUX.md` ("Measured", a row; "Not done"), `docs/OOO.md`
  ("Linux on this core") and my README row.
- **Four out-of-order cores** (`make linux-smp-ooo`, 14:10 to 15:03;
  image `linux-smp.hex` md5 `8df89f8c966c1e1367c8e621ea8cf5e4`, the one
  `docs/LINUX.md` names for the pipelines' rows): **FAILED after
  134205499 clock cycles: "differs from smp.expected at line 34: got '$
  ', expected ''"**. Run again with `-v` (15:05 to 15:51; Verilator is
  deterministic: the same count) to keep the console: 4 CPUs, the
  session right to the end, `TIMES 78 24` (3.25), 0 bytes lost, powered
  off; after `poweroff` the shell's prompt comes before init's "Sent
  SIGTERM" where the model's comes before "Sent SIGKILL". **The race the
  main builder found in W3 part 5** and avoided in the browser with
  `poweroff -f`. Recorded as the owner said: `REQUESTS.md` 6 with the
  evidence; `docs/LINUX.md` a row "this image: the session FAILED at its
  end" with its figures beside the earlier image's passing row, which
  stays; my README row says so.
- **The fix, begun (Linux tests are my territory):** `linux/tests/smp.txt`
  ends with `poweroff -f` (a comment says why), `smp.expected` written
  again from the model (`--harts 4 --on ref --update`): the diff is the
  five lines from `$ poweroff` to init's "Requesting system poweroff"
  become `$ poweroff -f`, nothing else. Model: "booted to the shell, 7
  lines typed, powered off; 362943057 instructions" (580,151,929 with
  init's shutdown). **Four pipelines** (`scripts/linux_boot.py --harts 4
  --min-speedup 2.5`, i.e. `make linux-smp`, 15:55 to 16:07): "booted to
  the shell, 7 lines typed, powered off; 151410428 clock cycles ...
  speed-up 3.48". The new figures into `docs/LINUX.md` ("Several harts",
  the plain `poweroff`'s rows kept below them) and my README row.
- **Not done:** `make linux-smp-ooo` with `poweroff -f` (53 minutes);
  the gate and the merge (the quick gate is about 80 minutes; neither
  fitted after the two Linux runs on four out-of-order cores); N2's
  timing for the engine. The Makefile's comment over `linux-smp` still
  says "not run again since" (the Makefile is the main builder's file;
  left).
- **Measured:** above. **Blocked:** nothing.
- **Next:** (1) `make linux-smp-ooo` on this branch, alone; if it passes,
  its row in `docs/LINUX.md` and the README replaces the earlier
  image's, and REQUESTS 6 goes to "Done"; (2) the quick gate on that
  commit, then merge into `claude/dev` (this brings the first chip's
  timing line of the twenty-fifth run too; N2's timing is due merged by
  2026-12-20T00:00Z); `linux/tests/smp.*` changes `make linux-smp`, which
  is in the long gate (`check-long`), not the quick one: say so in the
  merge entry; (3) the engine's layout, if a run is free.


## 2026-12-17, twenty-fifth backup run (10:44 to 13:13 UTC): N2's timing, the first chip laid out again on today's flow with every check passing: every corner met at 19.23 MHz; its pictures and transistor count redone; `--hold-margin` for the engine; not gated, not merged

- **Lock:** OPUSLOCK taken 10:44Z; `claude/dev` merged in: already up to
  date (`7f0b2b4`). The sweep's lists are all judged (last run), so this
  run is N2's timing, alone on the machine (no runner, no gate beside it).
- **The first chip, `make chip-layout NPROC=4`** on a fresh machine
  (setup, micromamba/OpenROAD and the PDK fetched by the scripts, `make
  chip`): OpenROAD 10:47 to 11:04, **router 0 violations**; **DRC 0** in
  the 53 tables (no connectivity rules, as before); the deck's extraction,
  wells and substrate tie fine; **KLayout's comparer was still comparing
  at 12:47 (70 minutes) when my background job's 2-hour limit stopped
  `make`**. So LVS was finished by **Netgen** on the same extraction
  (`chip_lvs.py --reuse-extraction --comparer netgen`, 174 s): **netlists
  match**. Then the make target's remaining steps by hand: the routed
  netlist's cells checked against the PDK, `sw/tiny` 327,270 cycles and
  `sw/chipcheck` 1,357,212 cycles, both as expected; `chip_layout.py
  report`; `chip_transistors.py --chip chip`: **968,745 MOS, 1,162
  diodes**, the two counts agreeing (33 `clkbuf_1`, as before).
- **Timing** (`chip_layout.py sta`, identical to the picosecond to last
  run's layout: the flow is deterministic): 40 ns slow −11.622 (19.4 MHz
  at most); 50 ns slow −1.622, not met; **52 ns (19.23 MHz): typical
  +23.499, slow +0.378, fast +33.799, hold +0.558, +1.295, +0.234: every
  corner met.**
- **So this layout replaces the one of 2026-12-10** (whose files are
  gone and which today's flow no longer makes): `docs/CHIP.md`, "Laid out
  again on today's flow" (its table), the pictures (`make chip-pictures`'s
  step, GDS md5 `a8512a63...`; the dense block now in the upper half, the
  text says so), the transistor table, "Beside well-known processors",
  `docs/STATUS.md`'s two rows and my README row. Worse than before in two
  known limits: antenna 208 nets (was 189), 4 outputs over their load
  capacitance (was 1); better in fan-out (312, was 736). New section
  **"The clock at which every corner is met"**: first chip 19.23 MHz,
  second chip 13.89 MHz, the engine none yet.
- **`scripts/chip_layout.py --hold-margin`** (`HOLD_MARGIN` in
  `asic/layout.tcl`, default 0.1 as before): shown to act on the
  self-test block (2.0: 90 hold buffers, which that small block then
  cannot place; 0.1: none); `make chip-layout-selftest` passes.
- **`make chip-layout` now compares with Netgen for the first chip too**
  (`scripts/chip_layout.py`): the step as the script now runs it, fresh
  extraction and Netgen, 12:58 to 13:11: "Circuits match uniquely", LVS
  matches (Netgen 161 s, 13 min in all against over 70 for KLayout's
  comparer). `docs/CHIP.md` says so.
- **Not done:** the gate and the merge (the quick gate is about 80
  minutes and did not fit after the layout); the engine's layout.
- **Measured:** above. **Blocked:** nothing.
- **Next:** (1) the gate on this branch's head (quick gate, `scripts/gate.sh`),
  then merge into `claude/dev` (N2's timing is due merged by
  2026-12-20T00:00Z); (2) the engine: `make npu-chip`, then
  `scripts/chip_layout.py --chip npu run --threads 4 --hold-margin 0.4`
  (about 2 h 30 min with DRC and LVS), `sta` at 50 ns and at the slow
  corner's period, the routed netlist's 21 cases; it replaces the
  published layout only if router 0, 21 of 21, DRC 0, LVS matching, then
  pictures and counts again; else a line on what was tried. Not beside the
  gate. 
## 2026-12-17, twenty-fourth backup run (07:44 to about 10:35 UTC): the last 17 injected bugs judged on today's core, 17 caught; every list judged, the table in `docs/OOO.md`; gated and merged (`abce710`); N2's timing begun (the first chip laid out again: every corner met at 52 ns, not yet at 50)

- **Lock:** OPUSLOCK taken 07:44Z; `claude/dev` merged in (57cb463, no
  conflicts; the main builder's sixty-fourth entry and the owner's notes).
- **The list this run does:** the last 17 whose verdict is from an older
  core (`908b43f`): `st2_` 16 and `stf_whole_line`. The main builder's
  sixty-fourth entry judges none and is judging none of the sweep's lists
  (it has `fl_parked_in_wake_cycle` only). Runner: `scripts/run_mutants.py
  --ooo --first --beside --match '^(st2_.*|stf_whole_line)$'` in a
  worktree of `515a768` (`rtl_ooo/` as `5a073b1`), 07:47 to 08:33Z, `-j 3`.
- **Result:** baseline "the unchanged RTL passes every check here";
  **"Mutants: 17 of 17 caught, 0 survived, 0 broken"**. By the first
  check: directed 8, bench 3 (`st2_never`, `st2_not_held`,
  `stf_whole_line`), stall 3, isa 3. **`st2_not_held`, which survived the
  runner on `908b43f`, is caught by the runner now** (bench).
- **So all 285 have a runner verdict on a core whose `rtl_ooo/` is
  today's** (apart from the `OOO_L2S` additions, which the default build
  lacks): 283 caught, 2 survivors explained (`fl_parked_forever`, no
  fault by reading, REQUESTS 5; `bt_stack_behind_call`, costs only time).
  `docs/ooo-mutant-verdicts.tsv` updated; **the sweep's table is in
  `docs/OOO.md`, "Injected bugs", "The final sweep"** (one row per list).
- **Gate and merge:** the quick gate on **`e396d16`** (08:34 to 09:54Z):
  **GATE PASSED**, pieces 0 0 0 0. `claude/dev` had moved (G2c step 1,
  `c7fc443`); merged as **`abce710`** with a PROGRESS.md entry, touching
  only `docs/OOO.md`, `docs/OPUS-LOG.md`, `docs/ooo-mutant-verdicts.tsv`
  and PROGRESS.md, no conflicts, OPUSLOCK left out (restored here after).
- **N2's timing, begun (ROADMAP; not beside the runner or the gate: begun
  at 09:56 after both).** `scripts/chip_tools.py` (micromamba 2.10.0 and
  OpenROAD from litex-hub, checksums as in `docs/CHIP.md`, into
  `build/eda`; an earlier call of mine with `--help`, which the script
  does not take, started the same install and was cut off by a pipe, then
  rerun whole) and `chip_pdk.py --signoff`; `make chip`; then
  `scripts/chip_layout.py run --threads 4` for the **first chip** on
  today's tree (OpenROAD 10:02 to 10:12, the GDS and pictures; the
  design-rule check was running when the run ended and was stopped: **no
  DRC, LVS or routed-netlist simulation of this layout**).
  `scripts/chip_layout.py sta` on it:
  - at **40 ns**: typical +11.499, **slow −11.622** (at most 19.4 MHz),
    fast +21.799; hold +0.558, +1.295, +0.234 ns;
  - at **50 ns (20 MHz)**: slow **−1.622 ns, not met**; the rest met;
  - at **52 ns (19.23 MHz)**: typical +23.499, slow **+0.378**, fast
    +33.799; hold +0.558, +1.295, +0.234: **every corner met**.
  **This is not the published layout:** `docs/CHIP.md` has, at 40 ns,
  typical +12.76 and slow −9.67 (at most 20.1 MHz) for the layout of
  2026-12-11. The flow has changed since (`asic/layout.tcl`, N2's
  commits of 2026-12-16, e.g. `070d23f`), which may be why; not checked.
  So **nothing in `docs/CHIP.md` is changed**: the published layout's
  line ("every corner met at ...") needs either that layout's own
  `sta` at 50 ns (its files are not on this machine) or this new layout
  with DRC, LVS and the routed simulations passing and the pictures and
  counts made again from it.
- **Measured:** above. **Blocked:** nothing.
- **Next:** N2's timing (ROADMAP; merged by 2026-12-20T00:00Z or left
  out): (1) the first chip: `make chip-layout` whole (about 1 h 40 min:
  DRC, LVS, simulations) on today's flow, then `sta --period 52`, and
  only if everything passes, its line in `docs/CHIP.md` with this
  layout's figures; else try the old flow's `asic/layout.tcl` from
  before `070d23f`; (2) the engine's hold at the fast corner (a larger
  hold margin in the repair), its layout made again with every check;
  (3) the second chip's line (13.89 MHz, already in `docs/CHIP.md`). If
  the main builder's sweep is not done, upkeep in my territory and `make
  os-mutants` (prompt) come after.

## 2026-12-17, twenty-third backup run (04:44 UTC): 138 of the 155 injected bugs whose last verdict was from an older core judged again on today's core, 138 caught; 17 left (`st2_`, `stf_whole_line`)

- **Lock:** OPUSLOCK taken 04:44Z (0b30216); `claude/dev` merged in
  (5a073b1: the owner's ROADMAP notes of 2026-12-17, no conflicts).
- **The list this run starts on, first named wrongly:** the 32 names
  from `bt_stack_behind_call` to `md_guess_past_sc`, taken from the last
  run's "untried". **They are not untried:** my fourteenth run judged
  `bt_` 5 and `mp_` 9 (worktree `b811bf9`), my fifteenth `mp_` 6 and
  `md_` 10 (`f371760`), the main builder's fiftieth and fifty-first runs
  every `ld2_`, `md_never_guess` and `md_guess_past_sc` (`3f8a909`,
  `abe6e5e`), all through the runner and all on today's core (`git diff
  --stat <those> 9012195 -- rtl_ooo/` empty; since `9012195` `rtl_ooo/`
  has only gained `ooo_l2s.v`, `ooo_memlat2.v` and 28 lines under ``ifdef
  OOO_L2S``). My twenty-first and twenty-second runs lost track of my
  fourteenth and fifteenth; ten names judged in the twenty-second were
  judged twice. The runner on the 32 was stopped after 5 minutes, before
  its baseline.
- **`docs/ooo-mutant-verdicts.tsv`** (new): for each of the 285 names its
  last runner verdict, run, date, commit and where it is written,
  compiled from `PROGRESS.md`, `docs/OOO.md` and this log (by a helper
  that only read them; rows for the main builder's thirty-fifth and
  thirty-sixth runs infer which names were in each pass from the counts,
  and say so). **130 have their last verdict on today's core, 155 on an
  older one** (commits `d9eb2b7`, `4132946`, `adce252`, `3ddad82`,
  `0592c2d`, `e99731e`, `908b43f`), none by hand only, none never.
- **The list this run does (the final sweep's "then those whose last
  verdict is from an older core"):** those 155, in the file's order from
  `o_rat_not_updated` on (`o_` 48, `o_` prediction/wide/group/alu2 27,
  `g_` 6, `f_` 9, `d_` 14, `st_` 6, `ml_` 6, `sb_` 13, `rf_` 7,
  `fp_kills_one`, `s_ld2_other_page`, `st2_` 16, `stf_whole_line`). The
  main builder, if it comes to them, takes them from the last back
  (`stf_whole_line`, `st2_`...). Runner: `scripts/run_mutants.py --ooo
  --first --beside -j 3 --match <the 155>` in a worktree of `5a073b1`,
  from 04:52Z.

- **The runner** (04:52 to 07:27, `-j 3`, nothing else heavy beside it):
  baseline "the unchanged RTL passes every check here" (about 05:40).
  **138 judged, 138 caught, none survived**, by the first check that
  failed: isa 69, directed 28, bench 12, memlat 10, stall 9, smode 6,
  random 3, rob64 1. Caught only by the budgets (`bench`):
  `o_history_not_restored`, `o_trained_backwards`,
  `o_return_stack_not_restored`, `o_wide_store_sent_for_wrong`,
  `o_alu2_stays_queued`, `g_two_branches`, `g_never_past_branch`,
  `f_jump_word_not_kept`, `st_address_waits_for_data`,
  `sb_sent_ahead_too`, `sb_never`, `rf_asked_twice`. Worth noting:
  `sb_fencei_does_not_wait`, last judged on its text before `b40c45d`
  rewrote it, is now caught on its present text (directed); the six `s_`
  ones by the supervisor build. Each name's row in
  `docs/ooo-mutant-verdicts.tsv` now says so (run, commit `5a073b1`, the
  check, and the verdict it had before). Stopped at 07:27 for the end of
  the run.
- **Left (17, older core):** `st2_` 16 (from `st2_never` in the file's
  order) and `stf_whole_line`, last judged on `908b43f`; `st2_not_held`
  then survived the runner and was caught by hand by a budget. **With
  them done, all 285 have a verdict on today's core** but
  `fl_parked_forever` (survives; REQUESTS 5; the main builder judged it no
  bug by reading on `claude/wip-fl-parked`, not merged) and
  `bt_stack_behind_call` (survived on `b811bf9`, costs only time).
- **Not merged:** the gate (an hour) did not fit beside the runner.
  Merging matters this time: the main builder's sixty-fourth run named
  the `ld2_` and `md_` lists as untried, and they are not (above).
- **Also:** at the start of this run a push notification with no content
  of use was sent by mistake.
- **Measured:** above. **Blocked:** nothing.
- **Next:** the runner over the 17 (`--match
  '^(st2_.*|stf_whole_line)$'`, worktree of the head, baseline about 50
  minutes beside `-j 3`); then the quick gate on this branch with
  `claude/dev` merged in, and the merge with a PROGRESS entry that says
  the lists are judged and where the table is; then the table for
  `docs/OOO.md` (ROADMAP, "The final sweep") from the TSV, if the main
  builder has not written it; then N2's timing.

## 2026-12-16/17, twenty-second backup run (23:44 UTC): N2 gated and merged; 21 of the out-of-order core's untried injected bugs judged, 20 caught, `fl_parked_forever` survives again (REQUESTS 5)

- **Lock:** OPUSLOCK taken 23:44Z; `claude/dev` merged in (ea60dd7, no
  conflicts).
- **Starting list (ROADMAP, "The injected bugs, shared without
  overlap"):** the first list, `tests/ooo_mutants.txt` in file order, the
  75 of the 104 untried names (fortieth run's definition: three
  `ml_`/`sb_` names and everything from `sb_sent_ahead_too` on as the file
  was at `0592c2d`, without `st2_`/`stf_`) that neither the fortieth run's
  14 nor my sixteenth run's 15 have been through, from `fl_one` to
  `ld2_shown_twice`, plus `fl_parked_forever` again first (it survived in
  my sixteenth run and was never passed on). The main builder takes from
  the last list back. Runner: `scripts/run_mutants.py --ooo --first
  --beside -j 2 --match <these>` in a worktree of `2601f19`.
- **N2 gated and merged:** `chip_lvs.py`'s joining of two ports by an
  assign moved into `assign_nets()` and tested in
  `scripts/lvs_prepare_test.py` (one pin `a|b` matched by Netgen; the two
  ports apart in the layout not matched; with the naming removed three
  checks FAIL, put back): the "not yet shown to fail" of the last run is
  closed. `make chip-layout-selftest` passed (6 min). The quick gate
  (`scripts/gate.sh`) on **`2601f19`**, 23:47 to 00:35: **GATE PASSED**
  (a first start on `ea60dd7` was stopped after 5 minutes to gate the
  commit with the test instead). Merged into `claude/dev` as **`7e33e56`**
  with the PROGRESS.md entry, OPUSLOCK left out (and restored on this
  branch after merging `claude/dev` back, c434b71).
- **The machine's worker restarted at about 00:36** and took the runner
  and my shell with it (the gate had ended). Restarted the runner at
  00:38 from the same worktree.
- **The runner** (`scripts/run_mutants.py --ooo --first --beside -j 2`,
  worktree of `2601f19`, 00:38 to 01:39, nothing else heavy beside it):
  baseline "the unchanged RTL passes every check here" (at about 01:17).
  **21 judged, 20 caught, 1 survived.** `fl_parked_forever` **SURVIVED**
  again (now `REQUESTS.md` 5). Caught, by the first check that failed:
  `fl_one` (bench), `d_evicted_write_lands` (directed), `pf_never`
  (bench), `pf_loads_one_word` (bench), `s_pf_virtual_page` (smode),
  `l2_write_missed`, `l2_old_answer_kept`, `l2_answer_in_write_cycle`,
  `l2_fetch_in_write_cycle`, `l2_line_keeps_others_words`,
  `l2_error_kept`, `l2_overtakes`, `l2_hit_at_once`,
  `l2_answers_unasked`, `l2_never` (all l2), `l2_core_never_asks`
  (bench), `bt_unchecked`, `bt_jump_not_checked` (isa), `bt_cut_in_two`,
  `bt_recut_asks_again` (directed). Stopped at 01:39 to make room for the
  gate. **55 still untried**, from `bt_stack_behind_call` on in the list
  above (`bt_` 7 more, `mp_` 15, `md_` 12, `ld2_` 21: this entry's starting list minus
  the 21 judged, in the file's order). Rate: baseline 39 minutes, then
  20 bugs in 22 minutes with two jobs.
- **Upkeep:** docs/CHIP.md: the LVS row of the engine no longer says "not
  yet shown"; two stale "not yet run" notes on the second chip put right.
- **Second merge:** the quick gate on `e79540c` (01:40 to 02:16): **GATE
  PASSED**; `claude/dev` had moved (main builder's runs 63 and 64, design
  files among them), my side touched only `REQUESTS.md` and two of my
  documents, no conflicts: merged as **`0716cdf`** with a PROGRESS entry.
- **Measured:** above. **Blocked:** nothing.
- **Next** (from 2026-12-18T09:00Z, new machine): the runner over the 55
  untried, from `bt_stack_behind_call` on in `tests/ooo_mutants.txt`'s
  order through the `bt_`, `mp_` and `md_` names (34); **leave the `ld2_`
  ones to the main builder**, whose sixty-fourth run takes them from the
  last back (its PROGRESS, `bb6586f`); read its newest entries first for
  what it has judged. Command: `scripts/run_mutants.py --ooo --first
  --beside -j 2 --match '^(bt_stack_behind_call|...)$'` in a worktree of
  `claude/dev` with `build/{formal/riscv-formal,fpga-venv,eda}` linked
  (baseline about 39 minutes). Survivors to `REQUESTS.md`. Then `make
  os-mutants`. Watch for the main builder's answer to REQUESTS 5.

## 2026-12-16, twenty-first backup run (20:44 UTC): N2 laid out with its 64 units as a grid: router 0, routed netlist 21 of 21, DRC 0, LVS matching, 2,350,094 transistors; not merged yet

- **Lock:** OPUSLOCK taken 20:44Z (9510c35); `claude/dev` merged in
  (a1116c3; conflict only in `Makefile`'s `.PHONY` line: theirs plus my
  `npu-chip npu-chip-layout npu-pictures`). New machine: setup, PDK and
  OpenROAD fetched again (same checksums).
- **Synthesis and netlist:** `make npu-chip` again: 21 of 21 cases.
- **The layout with regions routes** (`chip_layout.py --chip npu run
  --threads 3`, the settings the last run left: 25% utilisation, the
  memories' and control's regions larger, flat global placement then each
  group moved into its region by rank): global route about 18 minutes,
  1,733 antenna violations and 6,820 diodes; detailed router 66,256 ->
  23,459 -> 21,600 -> 2,995 -> ... -> 37 -> 2 (six passes) -> **0** after
  the seventeenth optimisation pass (21:37 to 22:03). A trial beside it at
  22% (1 thread, `build/npu_layout_u22`) was stopped when this one
  finished (18,998 after its second pass).
- **Figures** (docs/CHIP.md, "The neural engine"): die 8.963 mm²,
  cells 3.157 mm² (36%), 93,911 logic cells; timing at 50 ns: typical
  +20.20 (33.6 MHz), slow -6.42 (17.7 MHz, not met), fast +24.37; hold
  not met at the fast corner (-0.136 ns): known limits (the flat trial met
  all). Antenna: 1,032 nets. **Routed netlist: 21 of 21 cases**.
  **DRC: 0 violations**, 53 tables, 3,349 s on 3 threads. **LVS: netlists
  match** (Netgen 713 s). **Transistors: 2,350,094 MOS + 13,640 diodes**
  (1,121,710 without the fill capacitors), layout and netlist counts
  agreeing. Pictures `docs/npu-layout.png`, `docs/npu-closeup.png`: the
  8 x 8 grid with names and cell counts.
- **Found on the way: `chip_lvs.py` refused the netlist** ("ports
  m_addr[1] and m_addr[0] are joined by an assign": both 0, from one tie
  cell). Changed: such ports are one net, named as the deck's extraction
  names it (`m_addr[0]|m_addr[1]`, one pin; seen in the extracted
  netlist). First tried listing the net twice: would not have matched the
  extraction's single pin (stopped before Netgen ended). **Not yet shown to fail:** a copy of the prepared schematic with `m_addr[1]` a pin of its own (on no net) was given to `netgen_run` by hand (`build/npu_layout/lvs/netgen_fault`, script in the scratchpad); it returned "not matched" but wrote no report and no result lines, so Netgen probably stopped on an error, which proves nothing. To do next run, before the merge: run it again and read Netgen's output; better, a case in `scripts/lvs_prepare_test.py` or `chip_lvs.py --netgen-selftest` with two joined ports.
  `lvs_prepare_test.py` passes. Note: the first LVS started by hand died
  on that refusal, and `chip_layout.py run` (whose own LVS in the same
  directory would have overwritten the files) was stopped after its DRC.
- **N2 ticked** on this branch (ROADMAP.md), README's chip row and
  docs/CHIP.md updated. **Not merged:** the gate did not fit in this run.
- **Next** (the next run, tonight from 23:44Z to 02:42Z at the latest, or
  from 2026-12-18T09:00Z): merge `origin/claude/dev` in, run the whole
  gate (`scripts/gate.sh` or `make check`) on that commit, and if every
  target passes merge `claude/wip-opus` into `claude/dev` with the
  PROGRESS.md entry "backup builder (Opus), merge" (N2, the
  `chip_lvs.py` change). `make npu-chip-layout` is not in the gate (about
  2 h 30 min: synthesis 10 min, layout 70, DRC 56, LVS 35; on a new
  machine first `python3 scripts/chip_tools.py; python3
  scripts/chip_pdk.py --signoff`); it reproduces the figures above (the
  flow is deterministic). After the merge: upkeep, then the out-of-order
  core's injected bugs not yet judged (ROADMAP "The injected bugs, shared
  without overlap"), then `make os-mutants`.
- **Blocked:** nothing.

## 2026-12-16, twentieth backup run (17:44 UTC): N2 begun: synthesized, the netlist tested, the units found; placement with regions not yet routable

- **Lock:** OPUSLOCK taken 17:44Z (f697d81); `claude/dev` merged in
  (6842861, no conflicts). New machine: setup, PDK, OpenROAD fetched again
  (same checksums as recorded in docs/CHIP.md).
- **Paused next:** the owner pauses this builder from 2026-12-17T02:00Z to
  2026-12-18T09:00Z; tonight's runs end by 02:42Z.
- **N2, size:** `asic/synth_npu.ys` (npu/npu.v unchanged, `chparam`):
  N = 8, memories A 32 x 8 B (`AW_A=5`), W 64 x 8 B (`AW_W=6`), O 8 x
  32 B (`AW_O=3`), 1 KiB in all, as flip-flops. **82,306 cells, 2.205 mm²,
  13,207 flip-flops** (under the 120,000 limit: N = 8 kept). Synthesis 2
  minutes.
- **N2, the netlist tested:** `scripts/npu_test.py --netlist V --cells V
  --aw 5 6 3` runs the engine's own cases on a gate netlist (through
  `tb/npu_chip_shim.v`, Verilator with `--x-initial 0`, since
  `npu/tb_npu.v` clears the RTL's memories by name): the directed cases,
  12 shape cases made to fit the small memories (one tile of columns,
  biases loaded again per row tile, numpy checks kept), 6 random; each at
  stall 0 and 7. **21 of 21 pass on the synthesized netlist.** Shown to
  fail: `acc[29]` bit 5's flip-flop made to hold its value (D tied to Q)
  in a copy of the netlist: 5 of 17 cases fail. `make npu-test` (the RTL)
  still 41 + 41 + 27 cases and 34 of 34 mutants. New targets: `make
  npu-chip` (synthesis + netlist test, about 10 min), `make
  npu-chip-layout`, `make npu-pictures` (not run to the end yet).
- **N2, the units found:** `scripts/npu_regions.py`: flip-flops grouped by
  their Q nets (`pa[k]`, `pb[k]`, `acc[k]` -> unit k; `amem`/`a_rdata`
  etc. -> the memories; the rest control), logic cells by the backward
  cones of the flip-flops' inputs (one group only -> that group, else
  control), then each row's readout (column multiplexer and
  requantisation, cells reached forward from one row's units only) as
  r0..r7. Result: 64 units of 610 to 664 cells (40,339 in all), readouts
  692 to 713 each, A 6,548, W 12,951, O 5,932, control 10,886.
- **N2, placement: what was tried** (all on 4 cores, beside each other):
  1. Every group a region given to the global placer as a power domain
     (chip2's way): the 64 units converged; the memories and control (at
     the core's edges) stayed at overflow 0.9999 (control 1.2) for 3,500
     iterations. Stopped.
  2. The same with every cell first scattered at random in its region,
     the placer's first placement skipped: the edge groups came down to
     0.6 by iteration 500, then went back to 0.9999 (their nets pull them
     to the grid). Stopped.
  3. **Flat global placement (converges in 520 iterations, under a
     minute), then each group's cells moved into its region** (box scaled
     onto box), the regions made only for detailed placement: detailed
     placement and CTS fine, but **global routing was still maze routing
     (gdb: `FastRouteCore::mazeRouteMSMD`) after 45 minutes** with control
     in the corner (2,048 wires of the sums crossing to it). Stopped.
  4. As 3 with the readouts beside their rows (trial `npu_layout2`), and
     at 20% utilisation (`npu_layout3`), and with each group spread by
     rank instead of by box (`npu_layout4`, displacement 6 um on average
     instead of 19): the first two stopped in global routing after 40
     and 45 minutes; `npu_layout4` was still in it after 47 minutes when
     the run ended. Then the same as `npu_layout4` with `GRT_OPTS="-verbose
     -allow_congestion -overflow_iterations 5"` (`npu_layout7`), to see
     where: overflow 13,763 after 5 iterations (wire 22.8 m), of which
     memory W 4,432, control 4,011, A 2,904, all 64 units 1,915, the
     readouts 500 (`congestion.rpt` against `regions.txt`). **So the
     memories and control are too dense in regions sized by their cell
     area** (their multiplexer trees are wire-heavy; placed flat they are
     spread among the grid). With `NPU_ROOM="wmem=1.7 amem=1.7 omem=1.4
     ctrl=1.6"` (`npu_regions.py --room`: those regions larger than
     their share; `npu_layout8`, the same 5 iterations): **overflow
     4,031**, now mostly in the units (2,706; Metal3), W 817, control
     274, A 15. And with the core at 25% as well (`--util 25`, `npu_layout9`):
     **overflow 891** after the 5 passes (units 733, control 61, W 29;
     usage 55%). These are now chip_layout.py's settings for the engine
     (`NPU_UTIL`, `NPU_ROOM`). Not yet run with the router's full
     iterations.
  5. For comparison, **flat, no regions** (`--no-regions`, `npu_layout5`):
     global route done in about 5 minutes (139 antenna violations, 253
     diodes); **detailed routing ended with 0 violations** (14,135 after
     its first pass, 96, then 0), about 40 minutes after the start on
     one thread beside the others. So the netlist itself routes; it is
     the regions that make it congested. (Its later steps were not
     waited for; the picture step needs regions.txt, which a flat run
     does not write.) Its timing after routing at 50 ns: typical +22.481
     ns (36.3 MHz at most), slow +1.076 ns (20.4 MHz), fast +25.040 ns;
     hold met at all three: **20 MHz met at every corner**, flat. Its
     routed netlist (`chip_layout.v`, cell models checked against the
     PDK's) passes the engine's **21 of 21 cases** (`npu_test.py
     --netlist`), so the test of the routed netlist works. A
     possible fallback picture if regions fail: this flat layout with each
     group's cells coloured (the groups are known from
     `npu_regions.py`), showing where the placer put the units.
  6. Regions for the 64 units only, as power domains, the rest free
     (`--grid-only`): the free cells' domain stuck at overflow 1.02 by
     iteration 560 (the same failure as 1). Stopped.
- **Not done:** no routed layout with regions, so no picture, no
  transistor count, no DRC/LVS; nothing merged; N2 not ticked.
- **Next** (the next run, tonight before 02:00Z or from 2026-12-18T09:00Z;
  on a new machine `scripts/setup.sh`,
  `make npu-chip`, then the layout trials need `python3
  scripts/chip_tools.py; python3 scripts/chip_pdk.py --signoff`):
  (1) `make npu-chip-layout` (synthesis and its 21 cases, then the
  layout with the settings above, its routed netlist's 21 cases, the
  report, the transistors): first see that the global route ends; if it
  still struggles, `GRT_OPTS="-verbose -allow_congestion
  -overflow_iterations 5"` and `congestion.rpt` against `regions.txt`, as
  above, then more room or `--util 22`. DRC and LVS take about an hour
  each at chip2's size and `run` does them one after the other: a run may
  need to start them in parallel by hand (`scripts/chip_drc.py`,
  `scripts/chip_lvs.py --comparer netgen`, as `check()` calls them).
  (2) `make npu-pictures` (check the labels), the transistor count
  (`chip_transistors.py --chip npu`, needs the LVS extraction), finish
  docs/CHIP.md's section and the README's row, gate, merge, tick, by
  2026-12-20T00:00Z. (3) If no layout with regions routes by 2026-12-19,
  the roadmap's fallback (coarse regions: grid, memories, control), or
  the flat layout with the groups coloured, or set N2 aside with what was
  seen.
- **Blocked:** nothing.

## 2026-12-15, nineteenth backup run (11:44 UTC): X7a's corrected words merged; L2 done (Lua, SLIP networking, boot time); W2 begun

- **Lock:** OPUSLOCK taken 11:44Z (b2f68a3); `claude/dev` merged in
  (conflict only on OPUSLOCK, kept on this branch). The main builder's
  run (RUNLOCK) was active beside it; nothing of theirs touched.
- **X7a's fan-out words merged into `claude/dev`** (b10faf0): quick gate
  passed on 9df9d96 (11:47:30 to 12:30:46, four pieces, all 0); OPUSLOCK
  left out; PROGRESS.md entry "backup builder (Opus), merge". Not run on
  it: check-long (`chip-padring-check`, `chip-layout-selftest`).
- **L2, boot time:** `make linux-boottime` (`scripts/linux_boottime.py`):
  the model's trace read through a pipe, split by phase, function,
  console line and initcall; `--check` shown to fail (a misspelt mark).
  On the image with networking: 62,774,667 instructions to the first
  prompt; `pty_init` 54% (512 legacy ptys; `CONFIG_LEGACY_PTYS=n` measured
  as an experiment: the kernel's phase 52.1 -> 23.4 million, not
  committed because X10's kernel shares `linux/kernel.config`), BLAKE2s
  24% (its boot self-test alone 14%), OpenSBI emulating `rdtime` 14% of
  the kernel's phase. RTL: "Run /init" at 69.3 million cycles.
- **L2, Lua:** Lua 5.4.7 (`third_party/lua`, `onelua.c`) static against
  musl, `/usr/bin/lua` in the one-hart image only (X10's image unchanged:
  `make linux-smp` on the model still 736,839,665 instructions); four
  lines of the session; fails without it at line 56 (tried).
- **L2, networking:** six-bit SLIP on the console's line (IPv4 + SLIP in
  `linux/kernel-net.config`, `slattach`/`ifconfig`/`nc` in
  `linux/busybox-net.config`, `linux/rootfs-net/`), the host's UDP
  datagram typed as a frame by `scripts/linux_slip.py`, answered by a Lua
  program under `nc`, the reply decoded and its checksums checked. Shown
  to fail: a flipped bit in the host's UDP checksum (no answer; the run
  times out and the comparison fails). `make linux-boot` passes on the
  model (101,230,131 instructions) and the RTL (267,094,191 cycles).
  Found on the way: the pipeline lost a typed byte at the testbench's
  rate once Lua was in the image (the REQUESTS 1 mechanism), so
  `linux_boot.py` now types at the board's rate on the pipeline too.
  **L2 ticked**, with "no TCP, no web server" stated (a handshake needs a
  live host; fixed input carries a datagram and its answer).
- **Gate for L2:** the quick gate passed on 122815a (Lua and boot time;
  12:42 to 13:26) and on 43a061b (L2 complete, `claude/dev` at 78bccfa
  merged in; 13:31 to 14:14:14, four pieces, all 0). **L2 merged into
  `claude/dev`** (2d2e491, PROGRESS entry 4085733); OPUSLOCK left out.
  The W2 commits after 43a061b are not merged.
- **W2 begun** (before the owner's 2026-12-18T00:00Z): `web_build.py
  --linux` writes `build/web/linux.html` (same page and model, the L1
  image, 32 MiB); `make web-linux-test` (`scripts/web_linux_test.py`)
  passed by hand: headless Chromium, first prompt 37.9 s after loading
  (beside the gate), four lines typed, console from /init equal to the
  model's on the command line. `web/index.html` now has its title,
  heading and hints as parts; `web_test.js` reports step times and takes
  `WEB_TIMEOUT_MS`. Not gated, not merged.
- **Next** (the owner pauses this builder from 14:40Z to 2026-12-18T09:00Z): (1) W2: put `web-linux-test` in the gate (and `make web` building
  linux.html, or a separate target in check-long), show it failing on an
  injected fault (a model built with a bug, or a page with the wrong
  image), measure the boot time on an idle machine, document it
  (web/README.md, docs/LINUX.md), tick, merge; (2) then upkeep, the
  out-of-order core's unrun injected bugs, `make os-mutants`.
- **Blocked:** nothing.

## 2026-12-15, eighteenth backup run (08:44 UTC): X7 split; X7a (the pad ring, signed off on a block) done and merged into `claude/dev`; X7b set aside

- **Lock:** OPUSLOCK taken 08:44:50Z; `claude/dev` merged in (62c2fd0;
  conflict only in `Makefile`'s `.PHONY` line: theirs plus my
  `chip-padring-check`), again before the gate (no conflicts). New
  machine: PDK, pad cells, OpenROAD fetched again (same checksums).
- **Fan-out on the clock tree:** `clock_tree_synthesis
  -sink_clustering_size 10`, then `repair_clock_nets` and `repair_design`
  after CTS. chip3's clock-tree fan-out violations 2,174 -> 93 (11 to 22
  loads each); the other 502 of its 595 fan-out violations count antenna
  diodes as loads, none has more than 10 logic loads
  (`scripts/chip_fanout.py`, which sorts them).
- **The output pads' edges:** `PDRV0`/`PDRV1` both 1 (strongest drive):
  1.93 -> 1.13 ns into 5 pF at the worst corner; the pad library's 1 ns
  at PAD cannot be met with a board load (its own table: 1.08 ns at
  14.8 pF, typical); stated as a known limit, the load not lowered.
- **The pads' ESD diodes in LVS: cause found.** The deck extracts
  `diode_nd2ps_06v0` only with LVPWELL (204/0) as its P side; the pads'
  diodes sit in the bare substrate (measured on the pad GDS: 2 per
  `bi_t`/`in_c`, 4 per `dvdd`/`dvss`, none in LVPWELL).
- **The substrate's tie to VSS** (`scripts/chip_subtie.py`, run by
  `chip_lvs.py` for every chip): every p+ substrate tap traced on the GDS
  to a labelled net. Padded self-test block: 19,283 tap shapes all on
  VSS; self-test block: 126. **Fault:** the taps' contacts cut: none on
  VSS, it fails (in `make chip-padring-check`).
- **Antenna diodes after CTS:** the post-CTS `repair_design` made a buffer
  (`fanout1`) the diode rounds could not find (1 net left after 3 rounds,
  which the check would now refuse); diodes now placed after CTS: 0. On a
  chip with regions they join their region (chip3: 170 of 378 unplaceable
  before), and a pad control pin's diode goes to the nearest row (13 more).
- **`make chip-padring-check --signoff`, in check-long (gate piece 5):**
  passed in full (antenna 0 after 3 rounds; LVS with pads, wells and
  substrate matching; the three faults caught; then fill and, on the
  filled layout, DRC with connectivity 0, density 0, antenna deck 0;
  about 25 minutes on two threads, 33 beside other work).
- **X7 split** (owner's rule 4): **X7a ticked** (the pad ring signed off
  on the self-test block); **X7b set aside** (the second chip through the
  same sign-off: a pass, the whole chip's DRC and LVS need about five
  hours; what was seen is in ROADMAP.md and CHIP.md).
- **Merged into `claude/dev`** (f96a4e0): the quick gate passed on
  eeb70b1 (10:12:30 to 10:52:04, four pieces, all 0); OPUSLOCK left out;
  PROGRESS.md entry "backup builder (Opus), merge". The main builder's
  run (RUNLOCK ab13612) was active; nothing of theirs touched.
- **chip3 this run:** first pass routed 0 violations, timing met at every
  corner (slow +23.2 ns at 13.89 MHz), 348 antenna nets (378 gates, kept
  in `asic/chip3_antenna.txt`). The pass with the diodes failed twice in
  detailed placement (mended above, a694c55, after the gate; not merged
  yet); the third try (11:00 to 11:16, at the lowest priority beside the
  gate) **placed all 378 diodes, routed with 0 violations, met timing at
  every corner** (in-session, 13.89 MHz: typical +45.0 ns, slow +22.4 ns,
  fast +49.5 ns; hold +0.36, +1.06, +0.15 ns), **antenna 292 nets** (from
  348: one round is far from enough on this chip); fan-out 756 by
  OpenSTA, which `chip_fanout.py` sorts as 93 clock-tree buffers, 663
  that count antenna diodes, 0 over 10 logic loads; 87 slew and 2
  capacitance violations. Stopped before its GDS, DRC and LVS (no time).
- **Correction to what was merged:** X7a's words on `claude/dev` say
  "fan-out 0"; OpenSTA lists one pin on the padded block, `padbuf_rst`,
  with 11 loads, 9 cells and 2 antenna diodes (found after the merge, when
  `chip_fanout.py`'s pattern was mended to read a blank slack). The words
  now say "no net over 10 logic loads", and `chip-padring-check` checks
  that with `chip_fanout.py` (shown to fail: with its limit set to 5 it
  reports `padbuf_rst`'s 9 logic loads and exits 1); this reaches `claude/dev` with the next
  merge (it needs a gate run first). The first thing for the next run.
- **Next:** (1) gate and merge this branch (the X7a wording, a694c55,
  `chip_fanout.py` in the check); (2) L2 (More Linux): networking over the UART (SLIP) or a request
  for a device, programs under Linux (Lua, a small web server), boot time
  and its costs; then W2 (begin before 2026-12-18T00:00Z). a694c55 and this
  log reach `claude/dev` with the next merge.
- **Blocked:** nothing.

## 2026-12-15, seventeenth backup run (05:44 UTC): X7: the antenna rounds' DRC errors explained, LVS with the pads working (it found the core unpowered), well ties checked

- **Lock:** OPUSLOCK taken 05:44Z (44f2c24); `claude/dev` merged in
  without conflicts (02422c7). New machine: the PDK, its pad cells and
  OpenROAD fetched again (`chip_pdk.py --signoff`, `--io`,
  `chip_tools.py`; same checksums).
- **The antenna rounds' 187 M2.3 violations: found.** OpenROAD's
  `check_antennas` reorders the routed wires and drops the router's
  minimum-area patches (the DEF's `RECT`s: 252 in the layout without
  diodes, 0 in the one with); in the rounds it ran before `write_def`.
  Now it runs only at sign-off, after everything is written (a0c8b64).
- **`scripts/chip_padproto.py`**: the padded self-test block by script
  (it was by hand); `make chip-padring-check` (4 minutes, not in the gate
  yet).
- **LVS with the pads works** (`chip_lvs.py --io --comparer netgen`):
  `lvs_prepare.py` reads resistors and capacitors, multiplicities,
  `AREA`/`PJ`, joins series resistors, dissolves the pads on both sides;
  Netgen permutes resistor/capacitor ends and ignores CDL-only properties.
  **Its first finding: the core's VDD and VSS were not joined to the
  pads' supply at all** (`-connect_to_pads` made no straps: the supply
  pads' core-side pins are Metal2 fingers, the ring is Metal4/5).
  `connect_supply_pads` (in `padring.tcl`, after `pdngen`): a Metal2 strap
  from each finger to its ring with a via stack (78 of 96 on the block,
  96 of 96 on chip3). Then **LVS matches**, with one counted exception:
  the pads' `diode_nd2ps_06v0` (43), which the deck extracts none of
  (cause not found; refused if the layout ever has them). The layout
  without straps, and the strapped one with its VDD straps cut out, do
  not match.
- **Well ties** (`chip_lvs.py`, every chip): after flattening, every
  p-channel body must be on VDD, every n-channel one on the substrate;
  213,481 transistors tied on the block; without taps and end cells
  101,579 untied and LVS fails. `make chip-layout-selftest` passes with
  it. The substrate's tie to VSS is not checked (the deck keeps the
  substrate apart).
- **The padded block with one diode round and the straps:** router 0,
  antenna 0 (OpenROAD and the PDK's antenna deck), **DRC 0 with the
  connectivity rules**, **density 0 after fill**, LVS with pads and wells
  matching.
- **Load and fan-out:** with pads, inputs now arrive with 0.5 ns edges and
  outputs drive 5 pF (the smallest inverter driving the pads' 3 pF gave
  87 ns edges); left: 17 output pads' edges 1.93 ns, over the library's
  1 ns.
- **Shuttle rules:** CHIP.md says what was checked (the PDK's decks) and
  what was not (wafer.space's precheck and padframe; its pages not
  reachable from here).
- **chip3** (the second chip in the ring): laid out (OpenROAD 06:09 to 06:53, flow 122a2c7): all 96 supply straps, **router 0 violations**, **timing after routing met at every corner at 13.89 MHz** (slow +0.262 ns; `sta` needed to learn that pad pins without wires are not loads, its fix in this run); **antenna 329 nets** (352 gates listed); load and fan-out: 2,174 fan-out (clock buffers), 82 slew, 22 capacitance violations; GDS 210 MB; pictures in docs/ (chip3-layout.png, chip3-closeup.png). **DRC not finished** (still running at 08:33 after 80 minutes), LVS and the transistor count not run. Two false starts: 06:01 started before the straps (stopped by me), and 06:09 failed in detailed placement (DPL-0036: the pad buffers moved into the blocks' regions; now left where global placement puts them on a chip with regions).
- **Not merged** into `claude/dev`: X7 not done.
- **Next:** (1) at the start of the run, detached: `make chip2`, then `chip_layout.py --chip chip3 --rounds 1 --threads 4 run` (one diode round for the 352 gates; about 1 h 40 min of OpenROAD), DRC with and without connectivity, LVS with pads (Netgen), the transistor count for X7; (2) chip3's fan-out and slew violations (repair_design limits after CTS; the output pads' buffers on a chip with regions); (3) the output pads' 1.93 ns edges (stronger PDRV or a stated slower edge); (4) why the deck extracts none of the pads' nd2ps ESD diodes; (5) `make chip-padring-check` into the gate when X7 is done. X7 then L2, W2; from 2026-12-19 no new features.
- **Blocked:** nothing.

## 2026-12-15, sixteenth backup run (02:44 UTC): X6 merged into `claude/dev`; X7 begun: a pad ring, antenna diodes, metal fill

- **Lock:** OPUSLOCK taken 02:44:52Z; `claude/dev` (401c8d8) merged into
  the branch (1ce5617; conflicts in `Makefile`'s `.PHONY` line, both
  sides' targets kept, and `docs/NPU.md`'s "Not done", where the main
  builder's X14 had done my first item: their text kept with my size
  figures).
- **X6 merged into `claude/dev`** (be48053): the quick gate
  (`scripts/gate.sh`, four pieces) passed on 1ce5617, 02:46 to 03:24;
  `claude/dev` had not moved; OPUSLOCK left out; PROGRESS.md entry
  "backup builder (Opus), merge". (Fast-forwarding my branch to it took
  OPUSLOCK off the branch; put back with its timestamp, c3fb1f8.)
- **X7, the pad ring** (`scripts/chip_padring.py`, `asic/io_sites.lef`,
  `asic/layout.tcl` with `PADRING`; docs/CHIP.md "The pad ring"): the
  PDK's `in_c` and `bi_t` pads, one 5 V supply (the DVDD pad joins the
  VDD ring to DVDD, the DVSS pad VSS to DVSS: their LEF), 16 supply pads,
  corners, filler pads; sites the package lacks defined; the pads' signal
  pins cut to their last 2 um for the router (GRT-0119 otherwise); a
  buffer at the core's edge in front of each pad. **On the self-test
  block** (27 signal pads, 1.8 mm die, by hand in build/padproto*):
  router 0 violations; **DRC 0** (53 tables with the connectivity rules);
  **density deck 0**; with fill (`asic/fill.py`) **DRC 0 and density 0**;
  a deliberately bad fill (0.15 um from the wiring) gives 129,653
  violations against 20 without fill, so the DRC sees bad fill.
- **X7, antenna**: 8 nets over the Metal2 ratio, which OpenROAD's global
  repair does not see (0 at margins of 20% and 75%); 5 with the pad
  buffers. OpenROAD's post-route repair fails in this build (GRT-0221).
  Diodes re-routed in a resumed session reached 0 but left **189 DRC
  violations** (M2.3 181): dropped. **Kept: the whole flow again from the
  netlist with a diode beside each gate the previous check listed
  (`ANT_DIODES`, `ANT_LIST`): 5 nets -> 0 in one round, router 0, the
  PDK's antenna deck 0**; **but its DRC: 197 violations** (228 without
  the pad buffers), M2.3 minimum-area via landings mostly at the core's
  north-east corner, not at the diodes; the block laid out once without
  diode rounds had 0. The corner holds a clump of the tie cells for the
  pads' control pins (one per pin). The same netlist by the current flow
  without diode rounds: **DRC 0** (05:30), so the diodes bring them,
  though not at their own places. Not usable until settled.
- **X7, LVS with pads: not working yet.** `chip_lvs.py --io`: each kind
  of pad flattened inside itself and its labels removed, so the deck
  extracts the padded layout (KLayout refused the pads' rail sub-cells:
  "must-connect"); the project's comparer cannot read the pads' CDL
  resistor and capacitor lines (the deck's own reader can). Flattening
  whole pads into the top instead: 750 MB, not finished in 25 minutes.
- **The second chip in the ring** (`chip_layout.py --chip chip3`, 4.13 mm
  die, launched 03:41 from dcf68bf, before the pad buffers and the
  antenna rounds): regions placed, **detailed route 0 violations**, then
  it stopped (`wrong # args`): OpenROAD reads its script as it goes and I
  had edited `asic/layout.tcl` under it. Nothing written out. My mistake;
  `chip_layout.py` now runs a copy of the script (4b2c3a5).
- **Also:** `chip_drc.py --deck antenna|density`; `chip_lvs.py`'s CDL
  reader no longer takes a device's continuation lines for pins;
  README/STATUS rows for X6 brought up to date; `make
  chip-layout-selftest` passes after every change to the flow (last on
  ed6936d).
- **Not merged into `claude/dev`** after X6: X7 is not done.
- **Next:** (1) why the diode rounds' layouts have M2.3 via landings at
  the core's corner (compare the DEF of build/padproto with
  build/padproto5 there; the antenna cell's LEF; the power ring's
  `-connect_to_pads` straps); (2) the padded second chip from the start
  of a run, detached (`python3 scripts/chip_layout.py --chip chip3 run`
  after `make chip2`), then GDS, fill, DRC with connectivity, density,
  antenna, timing, pictures; (3) LVS with pads: read the pads' CDL as the
  deck does and flatten the pads on both sides before comparing (or
  Netgen); (4) fan-out and load; wells in LVS; the shuttle's rules.
- **Blocked:** nothing.

## 2026-12-14/15, fifteenth backup run (23:44 UTC): chip2 laid out again, its DRC rerun alone; 26 more of the out-of-order core's untried bugs judged, the runner's blind spot for `ooo-l2` mended

- **Lock:** OPUSLOCK taken 23:44:47Z; `claude/dev` merged into the branch
  (f371760; README conflict: the main builder cut the README to 16 KB and
  moved the rows to `docs/STATUS.md`, so their README was kept and my N1
  row's size figures moved into `docs/STATUS.md`; Makefile: their `.PHONY`
  line kept, `npu-synth-stat` added).
- **X6, layout again** (new machine; `make chip2-layout`, detached):
  `make chip2` passed (RTL `sw/chip2gpu`, netlist `sw/tiny`); OpenROAD
  00:02 to 00:45, router 0 violations; the same timing as the last two
  layouts to the picosecond (50 ns: typical +11.127, slow −20.828, fast
  +25.178 ns), so the same layout as the fourteenth run's, whose LVS
  matched. DRC started at 00:48 inside the flow; **the session's worker
  was restarted at about 01:09 and killed it** (and the mutant runner).
  DRC restarted alone at 01:15 (`scripts/chip_drc.py`, 4 threads):
  **0 violations** in the 53 rule tables (without the connectivity rules,
  as X3), 57 minutes. Timing in a fresh session at 72 ns: **every corner
  met at 13.89 MHz** (slow +1.172 ns). LVS not rerun on this build (it
  matched on the fourteenth run's build, whose timing was identical).
  Routed netlist: cell models checked (127 cells, 0 mismatches); its
  simulations rerun by hand (the Makefile's steps): **`sw/tiny` 327,270 cycles and `sw/chip2gpu` the model's picture, 3,611,652 cycles: pass**. **X6 ticked** on the branch: everything of its Done-when on this build except LVS, which matched on a build with identical timing. Not merged: the gate on the branch did not fit (next run).
- **The out-of-order core's untried bugs** (`run_mutants.py --ooo --first
  --beside -j 1 --match <the 51>`, worktree of f371760, 23:48 to the
  restart): baseline passed; **26 judged, 26 caught**: `mp_flush_first_stage`
  mulp, `mp_flush_later_stage` mulp, `mp_flush_start` stall,
  `mp_mulhsu_both_signed` isa, `mp_mulh_first_unsigned` isa,
  `mp_low_half_always` isa, `md_no_check` isa, `md_replay_keeps_younger`
  isa, `md_not_made_again` isa, `md_plain_store_unchecked` isa,
  `md_odd_store_by_first_word` directed, `md_cached_not_marked` directed,
  `md_bus_not_marked` directed, **`md_older_too` bench** (the twenty-seventh
  run's survivor: caught now by a budget), `md_table_not_set` bench,
  `md_table_ignored` bench; and the ten `l2_` ones (`l2_write_missed`,
  `l2_old_answer_kept`, `l2_answer_in_write_cycle`,
  `l2_fetch_in_write_cycle`, `l2_line_keeps_others_words`, `l2_error_kept`,
  `l2_overtakes`, `l2_hit_at_once`, `l2_answers_unasked`, `l2_never`),
  which the runner reported BROKEN: their check, `make ooo-l2`, ran and
  failed on every one ("L2 FAIL ...: wrong word or error bit", "answer in
  the wrong cycle", "answered from the cache unasked", "did not have
  enough of each kind"), but its output has none of the signs the runner
  takes as proof that a check ran. **Mended** (2f35125: "L2 FAIL" counts);
  judged here from the logs, not yet by the mended runner. **25 still
  untried:** `md_never_guess`, `md_guess_past_sc` and the 23 `ld2_` ones;
  and the 17 `xmp_`/`l2_other_core_` ones.
- **Next:** if X6's evidence is enough (DRC and timing on this build, LVS
  and the routed netlist's programs on builds with identical timing; see
  ROADMAP), run the quick gate on the branch with `claude/dev` merged in,
  then merge into `claude/dev`. Then the l2_ bugs again through the
  mended runner, the 25 untried, then X7 (pad ring: `chip_pdk.py --io`).
- **Blocked:** nothing. (The worker restart at ~01:09 cost the flow's
  DRC, LVS and routed simulations and the runner.)

## 2026-12-14, fourteenth backup run (20:44 UTC): LVS's preparation moved out of KLayout (chip2's in seconds, was >40 min); chip2 laid out again; 14 more of the out-of-order core's untried bugs judged

- **Lock:** OPUSLOCK taken 20:44:3xZ; `claude/dev` merged into the branch
  (6d7c81e, no conflict: ROADMAP, RUNLOCK and two others of the main
  builder's). Nothing merged into `claude/dev` (no item finished).
- **X6, LVS preparation** (b811bf9): `scripts/lvs_prepare.py` does on the
  SPICE text what `asic/lvs_compare.py` did in KLayout for Netgen (bodies
  and antenna diodes tied, antenna cell dissolved, pins that connect
  nothing dropped from cells and instances until nothing changes, empty
  cells dissolved, parallel devices combined, names in capitals with
  case-only collisions refused). `scripts/chip_lvs.py --comparer netgen`
  uses it. On the self-test's block: the same cells, pins and 345
  transistors a side as KLayout's dump; `make chip-layout-selftest`
  passes (clean match, swapped schematic and cut wire not matched, 4 of 4
  of Netgen's faults). New `scripts/lvs_prepare_test.py` (in that target):
  antenna diodes, fingers, well pins, a cut port, case collisions, with
  Netgen; three faults put into the preparation (no combining, the well
  diode tied on the wrong side, the antenna cell not dissolved) each fail
  it; leaving out the tying of bodies or the dropping of pins fails the
  self-test's clean block. **On chip2: the preparation took seconds**
  (KLayout's had not finished in 40 minutes); both sides 133 circuits,
  2,664 devices in the cells' definitions, 250,355 instances and 1,272
  antenna diodes in the top.
- **X6, layout again** (new machine): `make chip2` passed (RTL, netlist:
  `sw/tiny`, `sw/chip2gpu`); OpenROAD 42 minutes (21:04 to 21:47);
  timing as the thirteenth run's (at 50 ns slow −20.828 ns; met at 72 ns
  then, not rerun now). The deck's extraction: 1,220 s.
- **X6, DRC: not established.** It ran 48 minutes inside the flow and was
  stopped with it by the tool's two-hour limit on a background command
  (mine, my mistake: the flow should have been detached). Next run: DRC
  detached, alone.
- **X6, LVS: established — the netlists match.** On this layout (the deck's
  extraction 1,220 s, the Python preparation seconds, Netgen 1,056 s):
  every one of the 133 cells matched, the top's instance counts equal for
  every cell, "Result: Circuits match uniquely", cell pin lists
  equivalent, no "(no matching pin)"; `scripts/chip_lvs.py --comparer
  netgen` printed "LVS: netlists match" (build/chip2_layout/lvs/, not
  committed: build output). As before, what is compared is every
  transistor and diode, its size and every connection; that the wells
  and substrate are tied to the supplies is not (docs/CHIP.md).
- **The out-of-order core's untried injected bugs** (`run_mutants.py --ooo
  --first --beside -j 1`, a worktree of b811bf9; the 75 names: the 104 of
  the thirty-ninth run's list less the fortieth's 14 and the thirteenth
  backup run's 15): baseline passed; **24 judged by 23:25, 23 caught, 1 survived**
  (by the first check that failed): `fl_one` bench, `d_evicted_write_lands`
  directed, `pf_never` bench, `pf_loads_one_word` bench, `s_pf_virtual_page`
  smode, `l2_core_never_asks` bench, `bt_unchecked` isa,
  `bt_jump_not_checked` isa, `bt_cut_in_two` directed,
  `bt_recut_asks_again` directed, `bt_label_straight_on` isa,
  `bt_queue_newest` directed, `bt_target_not_queued` rob64, `bt_never`
  bench, `mp_writes_x0` isa, `mp_starts_behind_wrong_branch` directed,
  `mp_stays_in_queue` isa, `mp_not_marked_done` isa, `mp_wakes_nobody` isa,
  `mp_takes_divisions` isa, `mp_first_stage_survives` directed,
  `mp_later_stage_survives` mulp, `mp_older_dropped` isa. **SURVIVED:
  `bt_stack_behind_call`**, the survivor the README already names (it
  costs at most a wrongly predicted return after a trap). Stopped at the
  end of the run; **51 of the 75 still untried** (the 75 less these 24),
  and the 17 `xmp_`/`l2_other_core_` ones.
- **Also:** `scripts/chip_pdk.py --io` unpacks the PDK's pad cells
  (`gf180mcu_fd_io`: LEF, Liberty at the 5 V corners, Verilog, GDS, CDL,
  SPICE), all present in the package already approved; for X7. Committed
  untried (the layout was reading the PDK); the default is unchanged.
- **Next:** DRC on this layout (detached, alone; on a new machine the
  layout must be rebuilt first, about 1 h 10 min). X6's Done-when then
  lacks nothing else (timing met at every corner at 13.89 MHz, the routed
  netlist's test, LVS, the labelled picture): close it, run the gate on
  the branch and merge. Then X7 with the pad ring. 51 of the untried bugs
  remain for the owner's hour.
- **Blocked:** nothing.

## 2026-12-14, thirteenth backup run (17:44 UTC): X6 nearer (timing met at 13.89 MHz, Netgen as a second LVS comparer); LVS's slow step found; 16 of the out-of-order core's 90 untried bugs judged, one survives

- **Lock:** OPUSLOCK taken 17:44:43Z; `claude/dev` had nothing new for the
  branch ("Already up to date"). Nothing merged into `claude/dev` in this run
  (no item finished).
- **X6, LVS comparer:** `scripts/chip_lvs.py --comparer netgen` (apt's
  `netgen-lvs` 1.5.133, approved; added to `scripts/setup.sh`) compares the
  netlists exactly as `asic/lvs_compare.py` prepares them (`-rd dump=DIR`).
  In `make chip-layout-selftest` (in the gate): match on the clean block, no
  match on the swapped schematic and on the cut wire, and 4 of 4 faults put
  into the extracted netlist caught. Its first version passed the cut wire
  (Netgen "altered the pin lists" when CLK had gone): now a mismatch.
  `make chip2-layout` uses Netgen.
- **X6, layout again** (new machine): OpenROAD 48 minutes, router 0
  violations; timing in a fresh session: 50 ns slow −20.828 ns (14.1 MHz),
  **72 ns: all three corners met** (slow +1.172 ns, hold met). The timing
  check now accepts unannotated drivers only on nets without a load (306,
  the core's unused trace outputs), checked in the routed netlist (it had
  refused this layout). Routed netlist: `sw/tiny` and `sw/chip2gpu` pass
  (the model's picture). `docs/chip2-layout.png` and the close-up redrawn.
  DRC not rerun on this layout; transistor count not rerun.
- **X6, LVS: not established.** Extraction 21 minutes; then
  `lvs_compare.py`'s preparation ran 40 minutes inside KLayout's
  `purge_nets()` (gdb) without finishing: **the slow part of every earlier
  attempt was very likely this, not the comparison.** Skipping the purge for
  Netgen broke the self-test's clean match; taken back, not committed.
  **Next run, first:** do the preparation (bodies tied, floating nets
  dropped, antenna and empty cells dissolved) in the SPICE text or in Netgen
  rather than KLayout's purge, keep the self-test green, then run it on
  `build/chip2_layout` (rebuild needed on a new machine: about 1 h 15 min
  for synthesis, layout and extraction). Then DRC on the new layout, and X6
  can be closed with timing stated at 13.89 MHz.
- **The out-of-order core's 90 untried injected bugs** (`scripts/run_mutants.py
  --ooo --first --beside -j 1 --match <the 90>`, a worktree of 9012195,
  beside the layout): baseline passed; **16 judged, 15 caught**
  (`fp_flushed_word_kept`, `fp_back_to_lookups_early`,
  `fp_bus_two_requests`, `s_fp_fault_overtakes`, `s_fp_pmp_newest_word`,
  `fp_never`, `fl_wrong_buffer`, `fl_reuses_busy`, `fl_write_does_not_wake`,
  `fl_held_buffer_lost`, `fl_store_fill_any_address`,
  `fl_store_waits_forever`, `fl_no_store_fill`, `fl_store_does_not_wait`),
  **one SURVIVED: `fl_parked_forever`** (a load set aside in the cycle the
  last thing that would wake it happens): an open hole, not looked into.
  Stopped at 20:21 for the end of the run; **74 still untried** (the list is
  the 90 old names in `tests/ooo_mutants.txt` from `sb_sent_ahead_too` on,
  without `st2_`/`stf_`, plus the three `ml_`/`sb_` ones, minus the
  fortieth run's 14 and these 16). The 17 newer `xmp_`/`l2_other_core_`
  ones are not tried either.
- **Measured:** above. **Blocked:** nothing.

## 2026-12-14, twelfth backup run (14:44 UTC): N1, the neural engine, done on the branch; the gate started on it

- **Lock:** `claude/wip-opus` did not exist; created from `origin/claude/dev`
  (8559754) and pushed, `OPUSLOCK` taken. `claude/dev` had not moved since.
- **Done (N1):** `npu/npu.v` (an 8 x 8 int8 systolic array, A/W/O memories of
  8, 16 and 2 KiB, DMA, sixteen registers, the GPU's memory port with
  writes), `scripts/npu_test.py` (reference model in Python and numpy; 41
  cases on both simulators at N = 8, 27 on Icarus at N = 4; passed by hand
  at 4, 8, 16), `tests/npu_mutants.txt` (**34 of 34 caught**; five had
  survived the first tests and the tests were extended; one equivalent
  mutant replaced, docs/NPU.md says which), `npu/npu_soc.v` (the pipeline
  core with the engine, `soc/` unchanged), `sw/npudemo` and
  `scripts/npu_train.py`. `make npu-test` (3 min 22 s) is in `make check`
  and in `scripts/gate.sh` piece 5.
- **Measured:** the demo, 64 digits: processor alone 3,868,255 cycles,
  with the engine 83,178 (engine busy 25,360): **46.5 times**; outputs
  identical both ways and to the script's integer network; identical on
  Verilator and Icarus. Network 256-32-10 int8: **94.95%** on 4,000
  held-out drawings, **91.10%** on 2,000 in three unseen fonts.
- **Requests:** `REQUESTS.md` 4 (the engine on the SoC, in the reference
  model and in the OS: X14), with the failing test
  (`scripts/run_soc.py npudemo --march rv32imac` traps, checked).
- **Not done:** the engine's synthesis (size, clock); a strided DMA; the
  out-of-order core's untried injected bugs (the owner's hour) were not
  run in this run: the gate needed the machine.
- **Gate and merge:** `claude/dev` had received X9 (37ab126) meanwhile;
  merged into the branch (a conflict in the Makefile's `.PHONY` line only,
  resolved by taking the main builder's line and adding the four `npu-`
  targets): **a73c472**. The whole gate (`scripts/gate.sh`, five pieces)
  on a73c472, 15:20 to 16:55 UTC: **all five passed** (piece 5 with `make
  npu-test`: 34 of 34, the demo PASS). Nothing heavy ran beside it.
  `claude/dev` had moved meanwhile only in PROGRESS, README, ROADMAP and
  RUNLOCK; **merged a73c472 into `claude/dev` (856711a, with the PROGRESS
  entry), OPUSLOCK left out of the merge.**
- **Found:** that leaving OPUSLOCK out made the next merge of `claude/dev`
  into this branch delete it (restored by hand, ff0fca4's successor). Next
  time: expect a modify/delete conflict on OPUSLOCK when merging
  `claude/dev` in, and keep the branch's version.
- **After the gated commit** (on the branch only, not merged): ff0fca4,
  a picture of the demo's digits (`docs/npu-digits.png`,
  `npu_train.py --picture`); it goes to `claude/dev` with the next merge.
- **Not done:** the out-of-order core's 90 untried injected bugs (the
  owner's hour): the gate took the machine until 16:55, and the runner's
  baseline alone takes about 35 minutes, so nothing could have been judged
  before the end of the run. **First thing next run**, before anything
  heavy: `scripts/run_mutants.py --ooo --first --beside -j 2 --match <the
  90 names>` (the 104 names minus the 14 of PROGRESS.md's fortieth entry).
- **Next:** that hour; then X6 (LVS in a run of its own, the slow corner),
  X7, L2, W2 in the roadmap's order.
- **After the lock was released** (16:56 to 17:00, nothing else running):
  the engine's size, `make npu-synth-stat` (new): 28,649 LUT4 cells and
  4,667 flip-flops beside its memories (docs/NPU.md, README row). On the
  branch only; it reaches `claude/dev` with the next gated merge.
