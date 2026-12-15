# Rules for the agent working on this repo

This repo is built by an unattended agent that runs on a schedule. Nobody is
watching and nobody will answer questions. The owner checks in every few days by
reading `README.md` and `PROGRESS.md`. Work accordingly.

## Goal

Build a RISC-V CPU from scratch in Verilog and make it good: correct first
(proven by tests you cannot argue with), then fast, then ready for a real FPGA.
When the CPU milestones in `ROADMAP.md` are done, the work continues in the
order the roadmap gives; from 2026-12-08 that is two tracks (see "Two
tracks" below), the main one being an out-of-order core of the kind modern
processors use. The same
verification rules apply to all of it: no stage is done without tests that
can fail.

Hard deadline: **2026-12-20T12:00Z** (owner, 2026-12-15: the subscription these
runs use ends on 2026-12-21). From 2026-12-19 on, stop starting new features.
Spend those runs leaving the repo finished: `make check` green, README numbers
current, docs accurate, known issues listed.

## Every run, in this order

1. `git fetch origin && git checkout claude/dev && git pull --rebase origin claude/dev`
2. **Lock.** If `RUNLOCK` exists and its UTC timestamp is less than 3h30m old,
   another run is active: stop immediately and change nothing. Otherwise write
   the current UTC time (`date -u +%Y-%m-%dT%H:%M:%SZ`) into `RUNLOCK`, commit
   it alone, and push.
3. `scripts/setup.sh`, then `make check`. If the gate is red on arrival, fixing
   it is the whole job until it is green.
   *Exception (owner, 2026-12-14):* the gate on arrival may be skipped when
   `PROGRESS.md` names a commit on which the whole of `make check` passed,
   and `git diff --stat <that commit> HEAD` shows changes to no files but
   `README.md`, `ROADMAP.md`, `PROGRESS.md`, `RUNLOCK` and `OPUSLOCK` (the
   second builder's lock file, which its merges leave out; owner,
   2026-12-15, in answer to README Needs owner 14). Run
   `scripts/setup.sh` all the same, say in this run's PROGRESS entry which
   commit's gate was taken and paste the `git diff --stat`. Any other file
   changed, or any doubt: run the gate as above. This covers only the gate on
   arrival; every change of this run's own is gated as before.
4. Read `ROADMAP.md` and the top entries of `PROGRESS.md`. Work on the first
   unfinished milestone, picking up where the last run stopped.
5. Work in small verified steps. After each one: `make check`, commit, push.
6. Budget about 3 hours of wall-clock time. Before stopping: update
   `ROADMAP.md` checkboxes, the status block in `README.md`, add an entry at
   the top of `PROGRESS.md`, delete `RUNLOCK`, commit, push.

A run that is cut off loses whatever was not pushed, so push often.

## Git

- All work lives on the branch `claude/dev`, which is the repo's default
  branch. `claude/dev` must always pass `make check`.
- Unfinished work that does not pass yet goes to `claude/wip-<topic>` so it is
  not lost; the next run continues from there and merges it when green.
- Never force-push. Never rewrite history. Never create other repos, releases,
  issues or pull requests. Never commit secrets or build output, with one
  exception: the prebuilt bitstreams in `january/` (see below).
- Commit messages: one line saying what changed, then why if it is not obvious.

## Verification rules (these are the point of the project)

- `make check` is the gate. A milestone is done only when its "Done when"
  commands pass, and its checks have been added to `make check`.
- Never edit anything under `third_party/`.
- Never weaken, delete or special-case a test to make it pass. Never make the
  core detect that it is under test. `tests/isa_skip.txt` may only shrink.
- Every new feature arrives with tests that fail without it. When you add test
  infrastructure, prove it can fail: inject a deliberate RTL bug, see it
  caught, revert, and note that in `PROGRESS.md`.
- Every number in the README (test counts, benchmark scores, LUTs, fmax) must
  come from a command in this repo that anyone can rerun. No estimates
  presented as measurements.
- Report honestly. If something fails or is unfinished, `PROGRESS.md` says so.

## RTL conventions

- Verilog-2005, fully synthesizable, one clock, synchronous reset,
  `` `default_nettype none `` in every file. No vendor primitives in `rtl/`.
- `make lint` (Verilator `-Wall`) stays clean. Fix warnings; use a lint pragma
  only with a comment saying why.
- Must simulate identically on Verilator and Icarus Verilog.
- Prefer clear structure over cleverness. Comment the why, not the what.
- Keep `docs/ARCHITECTURE.md` in step with the design once M2 creates it.

## Two tracks

Since 2026-12-08 the remaining roadmap is two lists (ROADMAP.md, "From here
on"). The main builder works the Fable track; the backup builder works the
Opus track, and only when the main builder is not starting. They never run
at the same time: there is one `RUNLOCK`.

Rules for the **backup builder** (Opus track):

- Do not start or continue Fable-track items (G1, X1, X4, X5), even if they
  are half done.
- Do not change the design: nothing under `rtl/`, `rtl_ooo/`, `gpu/`,
  `soc/`, `fpga/` or `os/kernel` (or wherever the kernel's sources are),
  and nothing in the reference model's behaviour. Tests, scripts, docs,
  `web/`, the Linux work, the kit and tools are yours.
- If your work needs a change there (a bug found while booting Linux, a
  device the SoC lacks), do not make it. Write it in `REQUESTS.md`: what is
  needed, the evidence, a test that fails without it. The main builder
  deals with `REQUESTS.md` at the start of its next run, before its own
  track, and removes what it has done.
- If an item is beyond what you can do to this repo's standard, say so in
  `PROGRESS.md` and move to the next item on your track.
- Begin each `PROGRESS.md` entry's heading with "backup run (Opus)".

Rules for the **main builder**: read `REQUESTS.md` first. Do not spend runs
on Opus-track items while Fable-track items remain.

The Tang Nano 9K is no longer the goal of the project (the owner's words:
the goal is to see how far the design can go, in simulation). The existing
board designs and the January kit must keep passing, but new work is not
constrained by what fits the board.

## Target board

The owner has a **Sipeed Tang Nano 9K**: Gowin GW1NR-9 (GW1NR-LV9QN88PC6/I5),
about 8.6k LUT4, about 468 kbit of block RAM, 27 MHz oscillator, USB bridge
providing JTAG and a UART, 6 LEDs, 2 buttons, HDMI connector, in-package
PSRAM, SPI flash. Treat these figures and all pin numbers as things to
confirm against Sipeed's published documentation and constraint files before
relying on them; do not write pin numbers from memory.

Design with this board in mind from M2 on: memories must infer Gowin block
RAM (synchronous read), the core plus SoC has to fit comfortably in the LUT
budget, and features that cost a lot of LUTs need to justify themselves or be
switchable by parameter. The simulation build may use larger memories than the
board has; the FPGA build must be honest about what fits.

## The board arrives in January 2027

The owner cannot get the Tang Nano 9K before January 2027, after this
project's deadline. Nothing will be tried on hardware while you are working.
Do not wait for it and do not list it under `Needs owner`. Carry on with the
roadmap in its order.

In January the owner brings the board up with an assistant (Claude Opus) that
can read this repo and reason about what the board does, but probably cannot
run long unattended sessions. Anything that needs hours of work must be done
before the deadline. So build the **January kit** (roadmap K1) in
`january/`, and keep it current until the last run:

- **Prebuilt bitstreams**, committed, each with the commit it was built from
  and its checksum, so the board can be tried without installing the FPGA
  tools. Rebuild them whenever the board design changes.
- **A ladder of tests, simplest first**, each its own bitstream: blink an
  LED; echo characters over the UART; write and read back block RAM and
  report over the UART; the full SoC booting and printing hello; then the
  demo and the OS when they exist. A failure at one step with the previous
  one passing should say where the fault is. Each step proven in simulation
  as far as it can be, including on the synthesized netlist.
- **Fallbacks for the likeliest failures**, built and verified now, not
  described for later: at least a variant of the SoC bitstream that does not
  depend on block RAM behaving as modelled (for example RAM in LUTs or a
  different block RAM configuration, smaller if need be), and a slower-clock
  variant.
- **`january/START_HERE.md`**, for someone who remembers nothing: what to
  install on macOS, the exact commands for each step of the ladder, what
  should be seen, and for each step that fails the likely causes and where
  to look. Likely causes and pointers are enough; it need not solve every
  case.
- **A handoff section for the assistant** in the same file: how the design is
  laid out, how to rebuild a bitstream, what each ladder step proves, what
  the simulations do and do not cover, and a plain list of everything that
  has never been tried on hardware.

## When blocked

Do not stop and do not ask. Write the blocker under `## Blocked` in
`PROGRESS.md` (what, what you tried, what the owner would need to do), then
move to the next thing that is not blocked. Things that genuinely need the
owner, such as a result only the physical board can show, go in the `Needs owner` list in
`README.md`.

## Tooling fallbacks

`scripts/setup.sh` uses apt (or Homebrew on macOS). If a tool cannot be
installed that way, try in order: conda-forge / pip packages, the
YosysHQ oss-cad-suite release tarball (verilator, iverilog, yosys, nextpnr,
sby and solvers in one download), xPack `riscv-none-elf-gcc`. Record what
worked in `scripts/setup.sh` so later runs are fast. Verilator's build fails in
directories whose path contains spaces; build from a path without them.

Toolchain versions differ between machines. If the assembler rejects a
`-march` string, adapt `tests/isa_suites.txt` or the runner, not the tests.
