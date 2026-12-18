# The long gate on the owner's laptop, `de17aee` (2026-12-18)

Run by the owner's session (ROADMAP, "Ending finished": "The long gate runs
on the owner's laptop"), because three scheduled runs in a row could not
finish `scripts/gate.sh --long` on a four-processor cloud machine. **This
file is the long gate's record for rule 7.**

**Result: all 64 targets of `make check-long` (the five pieces of
`scripts/gate.sh --long`) passed on `de17aee`.** Two targets that read what
was merged after it were run again on `b0f524a` (below).

## How it was run

- **Machine:** the owner's laptop, Apple silicon, 14 processors. Docker
  Desktop with 14 processors and 20 GiB of memory.
- **Container for every target but two:** Ubuntu 24.04.5 on arm64, the
  repository's `scripts/setup.sh` ("all tools present"), Verilator 5.020,
  Icarus Verilog 12.0, Yosys 0.33, KLayout 0.28.16, riscv64-unknown-elf-gcc
  13.2.0, Emscripten 3.1.6, Node.js 18.19.1 with Playwright 1.49.1 and its
  Chromium headless shell 131 (Playwright's newest needs Node 20;
  `NODE_PATH` set to npm's global modules, as `setup.sh` says for machines
  other than the cloud's). Python 3.12.3, the system's.
- **`chip-layout-selftest` and `chip-padring-check`** ran in a second
  container, Ubuntu 24.04 on **amd64 under emulation**: the OpenROAD of
  `scripts/chip_tools.py` (conda, litex-hub) exists for linux-64 only and
  dies with SIGTRAP on arm64. Same `setup.sh`, KLayout 0.28.16, Netgen
  1.5.133.
- **More chains than five.** `scripts/gate.sh --long de17aee <dir>` as
  written, plus the same script with `GATE_PIECES` and `GATE_FROM4` /
  `GATE_FROM5` in further directories, each a worktree of `de17aee`. A
  small watcher stopped a chain once the target before the next chain's
  first had passed (the next target had started, which `&&` allows only
  after a pass); those chains have a `.cut` file in place of a `.rc`.
  Every other chain ended with status 0. The column "chain" says where each
  target ran: `gate/gN` is gate.sh's own piece N; `gate-b` (piece 4 from
  `formal`), `gate-c` (piece 4 from `gpu-test`), `gate-d` (piece 5 from
  `chip`), `gate-e` (piece 5 from `cc-test`), `gate-g` (piece 5 from
  `linux-boot`, then from `web-linux-test`), `intel-emulated/gate-f`
  (piece 5 from `chip-layout-selftest`).
- **Two things in the chain from `linux-boot` that were the rig's, not the
  design's, and how they were met:**
  1. `scripts/linux_boot.py` line 172 calls `Path.read_text(newline="")`,
     which Python has only from 3.13; with Ubuntu 24.04's 3.12 it stops with
     a `TypeError` after building Linux. That chain was run with Python
     3.13.18 (uv's build) first in `PATH`, the repository unchanged.
     **For the main builder:** `open(expected, newline="").read()` there
     would run on the 3.12 that `setup.sh` names; one line, a fix, not a
     feature.
  2. Started at `linux-boot`, the worktree had no `build/cc/rcc`, which
     `web-linux-test` wants and which `os-check` / `web-test` build earlier
     in piece 5. `linux-boot` had passed (model: 71,261,567 instructions;
     RTL: 227,496,555 clock cycles, the README's figure); `make
     build/cc/rcc` was run in that worktree and the chain went on from
     `web-linux-test`, which passed.
- Started 2026-12-18T05:50:13Z; the last chain ended about 06:51Z. Wall
  seconds are with up to ten chains beside each other on 14 processors;
  processor seconds are user + system, children included.

## Every target

| piece | target | result | wall s | processor s | chain |
|---|---|---|---|---|---|
| 1 | `lint` | passed | 57 | 32 | gate/g1 |
| 1 | `mutants-apply` | passed | 0 | 0 | gate/g1 |
| 1 | `mp` | passed | 1547 | 1174 | gate/g1 |
| 1 | `ooo: isa` | passed | 9 | 21 | gate/g1 |
| 1 | `ooo: isa-iverilog` | passed | 7 | 33 | gate/g1 |
| 1 | `ooo: directed` | passed | 70 | 69 | gate/g1 |
| 1 | `ooo: random` | passed | 78 | 766 | gate/g1 |
| 1 | `ooo: coverage` | passed | 3 | 11 | gate/g1 |
| 1 | `ooo: stall` | passed | 171 | 944 | gate/g1 |
| 1 | `ooo: mulslow` | passed | 14 | 34 | gate/g1 |
| 1 | `ooo: norvc` | passed | 14 | 32 | gate/g1 |
| 1 | `ooo: ooo-mp` | passed | 1146 | 1477 | gate/g1 |
| 2 | `ooo: smode` | passed | 944 | 4830 | gate/g2 |
| 3 | `ooo: ooo-rob64` | passed | 65 | 92 | gate/g3 |
| 3 | `ooo: ooo-small` | passed | 75 | 84 | gate/g3 |
| 3 | `ooo: ooo-late` | passed | 83 | 93 | gate/g3 |
| 3 | `ooo: ooo-mulp` | passed | 90 | 117 | gate/g3 |
| 3 | `ooo: ooo-nomdp` | passed | 35 | 55 | gate/g3 |
| 3 | `ooo: ooo-noload2` | passed | 20 | 49 | gate/g3 |
| 3 | `ooo: ooo-nost2` | passed | 32 | 51 | gate/g3 |
| 3 | `ooo: ooo-memlat` | passed | 95 | 108 | gate/g3 |
| 3 | `ooo: ooo-smode-memlat` | passed | 78 | 118 | gate/g3 |
| 3 | `ooo: ooo-l2` | passed | 191 | 272 | gate/g3 |
| 3 | `ooo: ooo-l2s` | passed | 384 | 440 | gate/g3 |
| 3 | `ooo: soc-test` | passed | 631 | 629 | gate/g3 |
| 3 | `ooo: ooo-bench` | passed | 236 | 276 | gate/g3 |
| 3 | `ooo: ooo-os` | passed | 611 | 631 | gate/g3 |
| 3 | `ooo: npu-soc-test` | passed | 1005 | 1004 | gate/g3 |
| 4 | `isa-ref` | passed | 1 | 1 | gate/g4 |
| 4 | `mp-ref` | passed | 9 | 3 | gate/g4 |
| 4 | `isa` | passed | 4 | 5 | gate/g4 |
| 4 | `isa-iverilog` | passed | 3 | 11 | gate/g4 |
| 4 | `directed` | passed | 47 | 25 | gate/g4 |
| 4 | `random` | passed | 27 | 127 | gate/g4 |
| 4 | `coverage` | passed | 6 | 9 | gate/g4 |
| 4 | `stall` | passed | 145 | 247 | gate/g4 |
| 4 | `mulslow` | passed | 21 | 18 | gate/g4 |
| 4 | `norvc` | passed | 14 | 20 | gate/g4 |
| 4 | `smode` | passed | 332 | 1523 | gate/g4 |
| 4 | `soc-test` | passed | 364 | 234 | gate/g4 |
| 4 | `video-test` | passed | 6 | 10 | gate/g4 |
| 4 | `demo-quick` | passed | 13 | 13 | gate/g4 |
| 4 | `bench` | passed | 60 | 64 | gate/g4 |
| 4 | `board-test` | passed | 51 | 61 | gate/g4 |
| 4 | `formal` | passed | 320 | 1484 | gate-b/g4 |
| 4 | `board-gate` | passed | 900 | 678 | gate-b/g4 |
| 4 | `january-test` | passed | 35 | 35 | gate-b/g4 |
| 4 | `gpu-test` | passed | 1484 | 1053 | gate-c/g4 |
| 4 | `gpu-soc-test` | passed | 547 | 545 | gate-c/g4 |
| 4 | `pe` | passed | 516 | 637 | gate-c/g4 |
| 5 | `os-check` | passed | 2627 | 2402 | gate/g5 |
| 5 | `web-test` | passed | 213 | 38 | gate/g5 |
| 5 | `linux-boot` | passed | 111 | 111 | gate-g-part1/g5 |
| 5 | `web-linux-test` | passed | 222 | 304 | gate-g/g5 |
| 5 | `linux-smp` | passed | 305 | 314 | gate-g/g5 |
| 5 | `board-demo` | passed | 191 | 197 | gate-g/g5 |
| 5 | `chip` | passed | 439 | 345 | gate-d/g5 |
| 5 | `chip-layout-selftest` | passed | 331 | 341 | intel-emulated/gate-f/g5 |
| 5 | `chip-padring-check` | passed | 1190 | 1399 | intel-emulated/gate-f/g5 |
| 5 | `cc-test` | passed | 1182 | 747 | gate-e/g5 |
| 5 | `cc-rtl` | passed | 110 | 116 | gate-e/g5 |
| 5 | `npu-test` | passed | 179 | 185 | gate-e/g5 |
| 5 | `npu-soc-test` | passed | 516 | 482 | gate-e/g5 |
| 5 | `racer-bench` | passed | 549 | 970 | gate-e/g5 |

## Run again on `b0f524a`

`b0f524a` (the second builder's merge `4fac50a`: `PE_REF` in the Makefile
and `PE_ARGS` in `scripts/os_mutants.py`, twelve orders of the harts in
place of four, and documents) is the head after this gate. The long gate's
targets that read those lines: `pe` (through `q-pe`) and `os-check`
(through `scripts/os_mutants.py --check`). Both were run again there, each
in a clean worktree of `b0f524a`:

| target | result | wall s | where |
|---|---|---|---|
| `pe` | passed | 483 | worktree of `b0f524a`, beside `os-check` only |
| `os-check` | passed | 1739 | worktree of `b0f524a`, beside `pe` only |

**So every target of the long gate has passed on what `b0f524a` holds:**
the 62 that read nothing changed since `de17aee`, on `de17aee`; these two
on `b0f524a`. Until something that changes more than documents is merged,
that is the last state's long gate.

Nothing else changed between `de17aee` and `b0f524a` but documents and
`RUNLOCK`.

## Run again on `6a0c2c2`: the two targets of the Python 3.12 fix

The fix asked for above was merged as `c82d133` (one line of
`scripts/linux_boot.py`); `6a0c2c2` is that and documents. The long gate's
two targets that run the changed line, each in a clean worktree of
`6a0c2c2`, in the same arm64 container, **on the system's Python 3.12.3**,
side by side, started 2026-12-18T11:20:36Z:

| target | result | wall s | what it said |
|---|---|---|---|
| `linux-boot` | passed | 303 | 26 lines typed, powered off; model 71,261,567 instructions, RTL 227,496,555 clock cycles |
| `linux-smp` | passed | 501 | four harts, 7 lines typed, powered off; model 362,943,057 instructions, RTL 151,410,428 clock cycles, speed-up 3.48 |

The README's figures to the cycle. **With these, every target of the long
gate has passed on what `6a0c2c2` holds.**
