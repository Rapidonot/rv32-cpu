# rv32-cpu

A RISC-V CPU built from scratch in Verilog, verified against the official
RISC-V test suite, with a small operating system as the stretch goal. The work is done through a scheduled claude agent through 2 tracks, Fable and Opus

**Start here:** [Live Project Page & Browser Playground](https://rapidonot.github.io/rv32-cpu/) · [Plain-English Tour & Verified Charts](docs/TOUR.md)

## Status

<!-- STATUS:BEGIN (the agent rewrites this block at the end of every run) -->
| | |
|---|---|
| Last run | 2026-12-18 09:14 to 11:07 UTC (main builder, seventy-fourth run). **The long gate (`make check-long`) has passed whole: all 64 targets on `de17aee`, and the two that read what was merged after it (`pe`, `os-check`) again on `b0f524a`, on the owner's laptop** (the owner's session ran it, as ROADMAP.md has it; the record is [docs/gate-laptop-de17aee.md](docs/gate-laptop-de17aee.md)). **Since that record one line that is not a document has changed:** `scripts/linux_boot.py` reads the expected session in a way Python 3.12 has too (the fix the record asks for), merged in this run as `c82d133`. **`make check` (the quick gate) passed on `0a6d3c4`** (2026-12-18, 09:16 to 10:32Z), which holds that line; only documents and the lock files have changed since. The quick gate does not run that script's comparison, so `make linux-boot` and `make linux-smp` were run on `c82d133` here (Python 3.13): both status 0, the Linux rows' figures to the cycle. **The long gate's two targets that run the script (`linux-boot`, `linux-smp`) passed again on the laptop on `6a0c2c2`** (that line and documents), on Python 3.12.3, the same figures (the record's last section). **`tests/mutants.txt`: all 412 injected bugs now judged on the tree as it is, 412 caught** (407 in the last run on `fc2122c`, the last 5 in this one on `4b76266`; nothing but documents and the locks between the two). Nothing has been on a board. |
| Current milestone | **Finished** (ROADMAP, "Ending finished", 5 to 7). Every item of both tracks' lists that was begun is ticked or set aside; nothing is waiting to be merged; both gates have passed (row above). The main builder's schedule was switched off by the owner on 2026-12-18. Left: the run on the real board, in January, the owner's. From 2026-12-19 nothing new; everything pushed by 2026-12-20T12:00Z |
| Milestones done | CPU 11 of 11 (M0 to M10); January kit K1 (kept current); operating system S0 to S5; GPU G1, G2a (GPU v2: set-up in hardware, perspective-correct textures, a texture cache; 2026-12-16), G2b (1, 2 or 4 rasterisers on tiles; 2026-12-17), G2c (the 3D racer `racer3d`; 2026-12-17) and G2d (the racer as a person plays it; 2026-12-17); out-of-order core X1 and several cores X5 done, X4 done, X14 done, X9 done, X10 done, X11 done (with its last step, the command `pe`), X12 and X13 set aside. W2 (Linux in the browser) done 2026-12-16, begun by the backup builder; **W3 (the browser demo as a playground, five parts) done 2026-12-16.** Backup builder: S6, L1, S7, X3, X2, X2b, N1 done; X6 begun. [ROADMAP.md](ROADMAP.md) |
| Core | `rtl/`: five-stage pipeline, RV32IMAC + Zicsr + Zifencei, machine mode with interrupts and PMP; with `SUPERVISOR=1` (simulation only) supervisor and user modes and Sv32 paging. [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md) |
| SoC | RAM, UART, timer, GPIO, optionally a boot ROM with a UART bootloader, a disk (simulation only), video (160 x 120, sixteen colours, shown in 720x480p) and, in simulation, the GPU and the neural engine. [docs/SOC.md](docs/SOC.md) |
| Out-of-order core (X1, X4) | `rtl_ooo/`, simulation only: four instructions a cycle renamed and retired, a reorder buffer of 64, TAGE branch prediction, instruction and data caches, a store buffer, loads past stores. Dhrystone **3.794 DMIPS/MHz** and CoreMark **7.851 iterations/s per MHz** on the SoC's memory, **3.695 and 7.836** with memory at 30 cycles behind a second level (the pipeline: 1.176 and 2.541); never the ideal figure alone: the table is below. 285 injected bugs in `tests/ooo_mutants.txt`, each judged through the runner on a commit whose `rtl_ooo/` is today's: 284 caught, one explained survivor (`bt_stack_behind_call`, costs only time; the table of 2026-12-17 in the document). [docs/OOO.md](docs/OOO.md) |
| Several cores (X5, X9, X11) | `SOC_MP=<n>`: n cores on one bus, simulation only. The OS's parallel workload on pipelines: 1.99 times as fast on two, 3.81 on four ([docs/MP.md](docs/MP.md)). Out-of-order cores (X9): with memory at 30 cycles behind a second level per core, work in registers 1.97 and 3.89, work in memory 1.68 and 2.09 (on the SoC's memory as it is: 2.00 and 3.95, 1.88 and 2.27 with the kernel of 2026-12-16 and 1.54 and 1.47 with the one before it, the memory part moving with where the kernel puts the processes' pages; held to least figures in both gates); the table over the memories is below. **Fast cores and small cores (X11, 2026-12-15):** `MP_BIG=<k>` makes harts 0 to k-1 out-of-order cores and the rest pipelines, a register says which, and the OS's scheduler keeps the processes that compute on the fast cores. On the RTL of 2 + 2 the fast cores do the same work in 140,742 and 140,847 clock cycles and the small ones in 361,038 (2.56 times as long; `make pe-soc`). The mixed workload (two processes that compute, four that mostly wait; `make pe`): **61 ticks of 100,000 cycles on four pipelines, 40 on two out-of-order cores and two pipelines, 39 on four out-of-order cores**; on the mixed machine 71 of the busy processes' 78 used-up turns were on fast cores and 63 of the waiters' 64 on small ones (with the kernel as X11 was merged, a system call smaller: 60, 40 and 38; the figures are no finer than that). **The same workload on the same mixed machine with the scheduler blind to the kinds and then aware of them (the command `pe` typed at the shell; the last command of `make pe`): 57 ticks blind, 40 aware, 1.43 times as long blind.** The aware time is steady; the blind one depends on where chance leaves the two busy processes (52 ticks, and 41 aware, in a build of the command that differed in one line), so: a quarter to a half longer in the two runs made. The workload has exactly two busy processes, which is the case that suits two fast cores. **The cost** (`make pe-synth-stat`, yosys 0.71, six-input LUTs, memories left as memories, nothing placed or routed, not a fit): the pipeline 9,094 LUT6 cells, 1,812 flip-flops and 1,024 bits of memory; the out-of-order core 161,802, 15,478 and 461,932 bits in 63 memories: **17.8 times the logic**. So, the cores alone and summed from those: four pipelines 36,376 LUT6 cells, two and two 341,792, four out-of-order cores 647,208. Linux is not told which core is which; no lock-step comparison of a mixed machine with the model ([docs/MP.md](docs/MP.md), "Fast cores and small cores") |
| Official ISA tests | 78 of 78 on the default core (rv32ui, mi, um, ua, uc); 146 of 146 with `SUPERVISOR=1` (those, rv32si and the `v` environment). `make isa`, `make smode` |
| Formal verification | riscv-formal, bounded to 20 cycles: 62 instruction checks (RV32I, RV32C) and 5 consistency checks pass. Not M, A, CSRs or traps. [docs/FORMAL.md](docs/FORMAL.md) |
| The gate | `make check`: the quick gate, every kind of check in a short form, four pieces: 22 min 46 s measured (2026-12-14, `afeec40`), 29 min 58 s with X14's checks (`bb43dea`, on build directories a restart of the machine had left, so not a time from nothing). `make check-long`: every check whole, five pieces: 2 h 01 min and 2 h 13 min measured, and 2 h 50 min for four of them on 2026-12-15 on a slower machine, the fifth cut in three to fit, and 3 h 15 min whole on 2026-12-16 (`51cda4e`, passed; the last piece's 50 minutes beside a quick gate at idle priority); from 2026-12-18 run on the owner's laptop, where all 64 targets passed ([docs/gate-laptop-de17aee.md](docs/gate-laptop-de17aee.md)). [docs/GATE.md](docs/GATE.md) |
| Other checks | 91 directed tests; 200 random programs and 200 random paging programs against the reference model, with a coverage check, again with bus wait states, on both simulators; C programs on the SoC; video; the board designs as RTL and as netlists. [docs/STATUS.md](docs/STATUS.md) has the counts |
| Do the checks catch bugs? | 412 injected bugs in `tests/mutants.txt`: **all 412 through the runner on the tree as it is at the end (2026-12-18; 407 on `fc2122c`, the last 5 on `4b76266`), all 412 caught** (the 24 for several cores, the 5 for the register that names the fast cores and the 16 of the neural engine in the SoC among them). GPU 74 of 74; GPU v2 168 of 168 on 2026-12-16 (its own 108, and 60 of G1's on its file); GPU v2 with several rasterisers 37 of 37 with four cores and 36 of 36 with two (`make gpu-mc-mutants`, 2026-12-18); OS 325 of 325 on the `os/` of 2026-12-18 (the list has grown from the 237 of 2026-12-10; the 8 for the scheduler of two kinds of core among them; known issue 6), compiler 103 of 103. The out-of-order core's 285: see its row. [docs/STATUS.md](docs/STATUS.md) |
| Benchmarks (pipeline) | Dhrystone **1.176 DMIPS/MHz** (1.188 with the single-cycle multiplier), CoreMark **2.541 iterations/s per MHz** (2.885); 100 iterations in simulation, not a reportable CoreMark score. 1.12 cycles per instruction on Dhrystone. `make bench` |
| GPU (G1, G2a, G2b) | Triangles with depth, shading and textures, against a reference model in C. The benchmark scene at 27 MHz: 57.5 frames a second with the GPU, 8.0 with the processor alone (whose code is the model's, not written to be fast). 3,310 LUTs, 1,385 flip-flops, 19 block RAMs: not for the Tang Nano 9K. **GPU v2 (`gpu/rtl/gpu2.v`, simulation only, used by its tests and benchmark and, through the kernel's driver, by one session of the OS on a machine built with it): the triangle's set-up in the GPU, perspective-correct textures ([picture](docs/gpu-persp.png)) and a texture cache. The same scene at 139.6 frames a second** (the processor's 376,361 cycles a frame of set-up become 18,451, the GPU's 93,392 become 174,962), **97.2 with its floor perspective-correct** (a divide for each textured pixel); the cache takes 94% of the texture reads off the memory bus. 9,210 LUTs, 2,821 flip-flops (10,376 by the same command since G2b added lines to the file and nothing to this circuit: yosys' count is good to one part in eight). **Several rasterisers on tiles (`gpu/rtl/gpu_mc.v`, `GPU_CORES` = 1, 2, 4; simulation only): the same pictures, pixel for pixel, and the same scene at 191.2, 268.8 and 328.8 frames a second** (the table under "GPU v2 with several rasterisers" below, with what limits it). `make gpu-bench`. [docs/GPU.md](docs/GPU.md) |
| Neural engine (N1) | `npu/`: an 8 x 8 int8 systolic array with its own memories and a DMA, in the simulation SoC beside either core (X14: `SOC_NPU`), in the reference model, and in the OS through a system call. The digit demo: outputs identical; 46.5 times the processor alone in its own top with the fast multiplier, 79.25 on the SoC's pipeline (iterative multiplier), 27.37 on the out-of-order core. `make npu-test`, `make npu-soc-test`. [docs/NPU.md](docs/NPU.md) |
| Operating system | `os/`: firmware, a kernel of 2,734 lines (processes, paging, a filesystem, one lock for several processors), C library, shell, editor, a game, 25 tools. 22 kernel tests, 8 shell sessions, 864 pictures on the model and 116 on the RTL, each as stored. Simulation only. [docs/OS.md](docs/OS.md) |
| C compiler (X2, X2b) | `cc/`: rcc, about 4,000 lines; 14 test programs print what gcc's builds print, the OS's 31 programs built by it pass the sessions, and it compiles itself to a fixed point. [docs/CC.md](docs/CC.md) |
| Linux (L1) | Mainline Linux 6.12 under OpenSBI boots to a BusyBox shell on the model and on the pipeline's RTL (227,496,555 cycles with the 26-line session), a typed session's output equal on both. **L2:** Lua 5.4.7 runs under it, and a UDP datagram from the host, sent as six-bit SLIP over the console's line, is answered (decoded and checksums checked by the test); boot to the first prompt 32.8 million instructions (`make linux-boottime`; 62.8 million until 2026-12-16, 54% of them the kernel registering 512 unused legacy ptys, now configured out). On one out-of-order core the 26-line session passes on today's image (197,448,552 cycles; `scripts/linux_boot.py --on ooo`, by hand, 2026-12-17, not in a gate). **With four harts (X10)** the same Linux, built with SMP, brings up 4 CPUs and passes its typed session (`nproc` 4, four jobs at once) on the model (362,943,057 instructions), on four pipelines (151,410,428 cycles, the session ending `poweroff -f` since 2026-12-17; the four jobs at once 3.48 times as fast as one after another; `make linux-smp`, in `make check-long`) and on four out-of-order cores (79,742,068 cycles, speed-up 3.25, on today's image with the session ending `poweroff -f`; `make linux-smp-ooo`, by hand, 2026-12-17, 28 minutes, not in a gate; with the plain `poweroff` it had failed at the end, the shell's prompt falling among the shutdown's lines where the model's does not, a race among the harts and no fault: [REQUESTS.md](REQUESTS.md), Done). [docs/LINUX.md](docs/LINUX.md) |
| In the browser (S6, W2, W3) | `make web`: one file (770 KiB) that boots the OS in a browser, with four buttons and a drawing box (W3: the game drawn by the GPU; **G2c and G2d: a 3D racer drawn by GPU v2, which runs by itself from the first key (a key counts while it is held down; the page shows whole pictures only)**; the GPU's and the framebuffer's pictures; **compile a C program with the project's compiler and assembler inside the system and run it**; **draw a digit and have the neural engine read it**, which can be wrong: the network learned from fonts). A click types the commands at the terminal. Headless Chromium clicks each button and draws with the mouse in `make web-test`; console and pictures must equal the model's on the command line. A second file boots Linux (W2: 7.6 and 8.1 s from loading the page to the shell's prompt in headless Chromium on an idle machine; `make web-linux-test` in `make check-long`), linked from the first and back. **A third boots Linux on four cores** (W3 part 5: 138,800,000 instructions and 37.0 s to the prompt in the same browser on an idle machine, with a bar for the boot's progress; `nproc` says 4; the same test). They run the reference model, not the Verilog. [web/README.md](web/README.md) |
| FPGA target | Sipeed Tang Nano 9K, open-source flow. Plain design: 6,170 of 8,640 LUTs, 18 of 26 block RAMs, fmax 39.33 MHz against 27; with HDMI 6,758 LUTs, 23 block RAMs, 39.82 MHz. **Nothing has been on a board.** [docs/FPGA.md](docs/FPGA.md) |
| January kit, board demo (K1, S7) | [january/START_HERE.md](january/START_HERE.md): 9 prebuilt bitstreams and 7 programs, a ladder of six steps from one LED to a monitor program in ROM, three fallbacks, each simulated as RTL and as a netlist |
| Demo | `sw/demo`: a Mandelbrot zoom and a spinning cube, 48 pictures recorded from the simulated video output, each equal to the host build's (`make demo`) |
| Chip (X3, X6, X7a, N2) | The board's SoC on GF180MCU: 40,139 cells, a layout of 3.579 mm² with 0 design-rule violations and LVS matching, every corner met at 19.23 MHz (35.1 MHz typical; 25 was the aim), 968,745 transistors. A second chip with the GPU (X6): 10.814 mm² without pads, 0 design-rule violations, LVS matching, every corner met at 13.89 MHz, 2,957,709 transistors. A ring of the PDK's pad cells (X7a): on a small test block routed clean, antenna 0, no net over 10 logic loads, metal fill, then DRC 0 with the connectivity rules, antenna and density decks 0, LVS with the pads, the well ties and the substrate's tie matching, each LVS check failing on a fault (`make chip-padring-check`, in check-long); the second chip in the ring set aside (X7b). The neural engine alone (N2), its 64 multiply-accumulate units laid out as an 8 x 8 grid ([picture](docs/npu-layout.png)): 8.963 mm², 0 design-rule violations, LVS matching, the routed netlist passing its 21 cases, every corner met at 17.39 MHz (33.2 MHz typical; 20 was the aim), 2,350,104 transistors. Nothing manufactured. [docs/CHIP.md](docs/CHIP.md) |
| Simulators | Verilator, Icarus Verilog |

**GPU v2 with several rasterisers** (G2b, `gpu/rtl/gpu_mc.v`; `make
gpu-bench`, the RTL of the SoC in Verilator, mean of four frames of the
benchmark's scene; 27 MHz is the board's oscillator and an assumption;
LUT cells are yosys' count from `make gpu-synth-stat`, before place and
route):

| | GPU, clock cycles a frame | frames a second at 27 MHz | the same with the floor perspective-correct | LUT cells |
|---|---:|---:|---:|---:|
| the single rasteriser (`gpu2.v`) | 174,962 | 139.6 | 266,985 cycles, 97.2 | 10,376 |
| 1 core under the dispatcher | 122,756 | 191.2 | 231,602 cycles, 111.4 | 11,350 |
| 2 cores | 82,001 | 268.8 | 146,589 cycles, 171.5 | 21,689 |
| 4 cores | 63,660 | 328.8 | 107,386 cycles, 228.3 | 58,372 |

What limits it: four cores are 1.93 times one, not four times. The
triangles' set-up is done by as many units as there are cores (about
1,400 clock cycles a triangle), and the clear of the screen is one
core's on the framebuffer's one port (19,200 cycles a frame, 30% of the
frame with four cores); together they are two thirds of the four-core
frame. One core under the dispatcher is already faster than the single
rasteriser because the list is read and the next triangle set up while
the one before is drawn. [docs/GPU.md](docs/GPU.md), "GPU v2, several
cores on tiles".

**Needs owner:** nothing that blocks the work. To know, not to do (each at
length in [docs/STATUS.md](docs/STATUS.md), "Needs owner, in full", under
the same number):

1. A change to what the January kit is built from makes `make check` fail until `make january` is run and committed (deliberate).
2. Supervisor mode is a parameter, off by default; the board's figures are the machine-mode core's.
3. The board designs' timing depends on the placement's luck (39.33 and 39.82 MHz now; 31.17 and 33.37 before).
4. SymbiYosys could not be installed; `make formal` does not need it.
5. The twenty-first run's gate passed in parts, not in one invocation.
6. `make os-mutants`: 325 of 325 caught on the `os/` of 2026-12-18 (judged in parts over the backup runs of 2026-12-17/18; two survivors were caught again by mending a test each; docs/OPUS-LOG.md).
7. The game `lamps` has never been played by a person.
8. The GPU: triangle setup is the program's in G1; a texture must lie in one page; G1 is ticked with the browser step open. **New (2026-12-16): GPU v2 is a second file (`gpu/rtl/gpu2.v`), not a parameter of `gpu.v`, so that the second chip keeps its 97,537 cells; yours to overrule** (PROGRESS.md, sixtieth run, item 4; not yet in docs/STATUS.md). **New (2026-12-17): yosys' LUT counts for the GPU move by one part in eight with nothing changed but the file's lines** (9,210 and 10,376 for the same circuit; docs/GPU.md, the last "How big"), so read every such count in this table that way.
9. X1: a testbench rule was changed for the out-of-order core (speculative reads are marked); two more points in the full text.
10. The return stack no longer costs cycles; its two injected bugs are caught by budgets.
11. The mutant runner once counted a timeout as a caught bug (fixed; earlier results not proven unaffected).
12. The gate on arrival may be skipped when only the four record files changed (CLAUDE.md).
13. **X9's caches are valid/invalid over write-through caches, not MSI or MESI**: every store goes to the bus, which is what limits the speed-up of work in memory.
<!-- STATUS:END -->

Details of every run are in [PROGRESS.md](PROGRESS.md); the table above at
full length, as it stood on 2026-12-14, in [docs/STATUS.md](docs/STATUS.md).

![The demo: a zoom into the Mandelbrot set, then a spinning cube](docs/demo.gif)
![The game in the operating system: lamps lighting a town](docs/os-lamps.gif)
![A scene drawn by the GPU](docs/gpu-bench.png)
![The racer drawn by GPU v2: the grid, the first lap, and the textures going from perspective-correct to affine and back](docs/gpu2-racer.gif)
![The chip's layout: the whole die, routing layers only](docs/chip-layout.png)

The demo recorded from the simulated video output (`make demo`); the
operating system's game on the same framebuffer ([docs/OS.md](docs/OS.md),
"Graphics"); a frame of the GPU's benchmark ([docs/GPU.md](docs/GPU.md));
the racer `racer3d` driving itself, as the reference model's GPU v2 draws
it (`scripts/os_gfx.py --docs`; the animation's pace is the game's own
clock of an eighth of a second a step, not a measurement: the game moves
one step for each picture it draws; [docs/OS.md](docs/OS.md), "The racer"; on the RTL in
simulation a picture of that drive takes 1,390,663 clock cycles with
`gpu2.v` and 990,104 with four GPU cores, 776.5 thousand of them the
processor's either way, which would be 19.4 and 27.3 pictures a second
at 27 MHz if the GPUs met that clock, which has not been shown: `make
racer-bench`, [docs/GPU.md](docs/GPU.md), "The racer on the RTL");
the SoC laid out on GF180MCU ([docs/CHIP.md](docs/CHIP.md)). All from
simulation or from the tools: nothing has run on hardware, been seen on a
monitor or been manufactured. More pictures are in `docs/`.

**The out-of-order core's figures** (thirty-second run, commit `908b43f`;
`make ooo-bench`, `make ooo-bench-lat`, `make bench`; simulation, per clock
cycle). The owner's ruling: the ideal memory is never quoted alone, and the
headline row is main memory at 30 cycles behind the second level.

| the memory answers after | Dhrystone, DMIPS/MHz (cycles a run) | CoreMark, iterations/s per MHz (cycles an iteration; 100 iterations, not a reportable score) | `memcpy`, cycles | `vvadd` | `rsort` | `qsort` |
|---|---|---|---|---|---|---|
| 1 cycle (the SoC's memory as it is) | 3.794 (150.0) | 7.851 (127,372) | 8,648 | 972 | 48,183 | 66,950 |
| 4 cycles | 3.787 (150.3) | 7.850 (127,387) | 8,735 | 989 | 48,844 | 67,053 |
| 10 cycles | 3.768 (151.0) | 7.848 (127,419) | 9,114 | 1,075 | 51,284 | 67,371 |
| 30 cycles | 3.693 (154.1) | 7.836 (127,616) | 18,753 | 2,195 | 81,940 | 69,283 |
| 30 cycles, behind the second level | 3.695 (154.0) | 7.836 (127,610) | 18,797 | 2,195 | 80,319 | 69,225 |
| the pipeline, the SoC's memory | 1.176 (484.1) | 2.541 (393,567) | 20,052 | 2,422 | 171,162 | 138,644 |

What each technique gained and is worth (X4's tables), the rows for
earlier forms of the core, and how the memory model works:
[docs/STATUS.md](docs/STATUS.md) and [docs/OOO.md](docs/OOO.md). **Beside
what other open cores publish** (read from each project's own README on
2026-12-08; other compilers, flags and memories, so not like for like):
PicoRV32 0.516 DMIPS/MHz; VexRiscv "full max perf" 1.38 DMIPS/MHz and 2.57
CoreMark/MHz; Ibex "maxperf" 3.13 CoreMark/MHz; BOOM v3 (64-bit) 6.2
CoreMark/MHz ([docs/OOO.md](docs/OOO.md) says where each states it). Size:
the one-wide core of X1 was 76,743 six-input LUTs against the pipeline's
10,605; the wide core has not been measured.

**Several out-of-order cores (X9): the speed-up of the OS's parallel
workload over one core, on each memory** (`make OOO=1 BUILD=build/ooo
ooo-mp-table`, not in a gate; ticks of 100,000 cycles, in brackets the
speed-up over one core on the same memory). The first four memories were
measured in the forty-third run, the last on 2026-12-15 on `bb43dea`, a
later commit whose kernel is a page larger, so its row is not on exactly
the same footing ([docs/OOO.md](docs/OOO.md), "The table over the
memories", has it too, and why the memory part moves with which pages the
processes get).

| every answer | cores | work in registers | work in memory | the whole run, clock cycles |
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
| after 30, behind a second level that each core has to itself | 1 | 148 | 69 | 29,989,640 |
| | 2 | 75 (1.97) | 41 (1.68) | 19,780,037 |
| | 4 | 38 (3.89) | 33 (2.09) | 15,377,460 |
| after 30, behind one second level the cores share, as large as one core's (`make OOO=1 BUILD=build/ooo ooo-mp-table-l2s`; one core: its own) | 2 | 75 (1.97) | 40 (1.73) | 19,774,572 |
| | 4 | 39 (3.79) | 47 (1.47) | 16,778,458 |
| the same, four times as large (`OOO_L2S_BITS=15`) | 2 | 75 (1.97) | 40 (1.73) | 19,774,376 |
| | 4 | 39 (3.79) | 43 (1.60) | 16,374,702 |

The caches are valid/invalid over write-through caches (Needs owner, 13):
every store goes to the one bus, which is what holds the memory part down.
**The second level: one for each core.** Shared, it is the same on two
cores and a third slower in memory on four (47 ticks against 33), and
size does not mend it; the likely reason is that a read the shared cache
answers still takes a turn on the bus (an inference: the bus's counters
were not run with it; [docs/OOO.md](docs/OOO.md), "A second level the
cores share"). The speed-up on the first memory is held to a least
figure in both gates (`make ooo-mp-par`: on 2026-12-16 2.00 and 1.88 on
two cores, 3.95 and 2.27 on four; the memory part moves with where the
kernel puts the processes' pages: 1.54 and 1.47 with the kernel a system
call smaller, which is why the table's rows are each of one kernel).

## Try it

```
scripts/setup.sh    # verilator, iverilog, yosys, a RISC-V gcc, riscv-formal
make check          # the quick gate (docs/GATE.md)
make check-long     # everything, about two hours as scripts/gate.sh --long runs it
make synth          # the Tang Nano 9K bitstream and its report (docs/FPGA.md)
```

The Makefile's first lines describe each target; the table of commands
with what each checks is in [docs/STATUS.md](docs/STATUS.md), "Commands".
To look at one failure: `scripts/run_random.py --seeds 17:18 -v` leaves the
program, both traces and the ELF in `build/random/` and prints the first
instruction where the RTL and the reference model disagree. On macOS,
clone into a path without spaces.

## Layout

| Path | What |
|---|---|
| `rtl/` | the CPU ([docs/ARCHITECTURE.md](docs/ARCHITECTURE.md)) |
| `rtl_ooo/` | the out-of-order core ([docs/OOO.md](docs/OOO.md)): one file that takes the place of `rtl/rv32_core.v` and uses the rest of `rtl/` |
| `soc/` | system on chip around it: RAM, boot ROM, UART, timer, GPIO, video ([docs/SOC.md](docs/SOC.md)) |
| `gpu/` | the GPU ([docs/GPU.md](docs/GPU.md)): its Verilog (`rtl/`), its reference model in C (`model/`), and a header for C programs that builds its command lists (`driver/`) |
| `npu/` | the neural engine ([docs/NPU.md](docs/NPU.md)): its Verilog (`npu.v`), a top with the pipeline core (`npu_soc.v`) and their testbenches |
| `fpga/tangnano9k/` | top levels and pin constraints for the Sipeed Tang Nano 9K, plain and with HDMI output, three fallback variants, and a diagnostic design ([docs/FPGA.md](docs/FPGA.md)) |
| `january/` | the kit for the day the board arrives: [START_HERE.md](january/START_HERE.md), prebuilt bitstreams and programs with manifests, the bring-up ladder's designs and tests |
| `os/` | the operating system: machine-mode firmware (`fw/`), kernel (`kernel/`), C library (`libc/`), shell, tools, editor and the game (`bin/`), init and the kernel's tests (`user/`), expected console output and the typed sessions (`tests/`) ([docs/OS.md](docs/OS.md)) |
| `sw/` | C runtime (crt0, linker script, small libc), programs for the SoC, and the bootloader (`sw/boot`) |
| `ref/` | reference model in C: the golden model the RTL is compared with; with `+soc=1` a model of the whole SoC that boots the operating system |
| `tb/` | simulation testbenches (Verilator and Icarus) for the core, the SoC and the board designs; a frame recorder and a DVI receiver for the video output; simulation models of the Gowin block RAM, PLL, clock divider and serialiser cells |
| `tests/` | ISA suite list, skip list (empty), directed tests, mutant lists (RTL; operating system), cycle budgets, coverage waivers, two header stubs for the `v` test environment |
| `formal/` | riscv-formal wrapper and configuration for the core |
| `scripts/` | setup, test runners, the two random program generators (instruction set; privilege and paging), trace comparison, coverage and statistics, formal runs, profiler, synthesis, video and demo checks, the January kit, `upload.py` for the board |
| `docs/` | architecture of the core, memory map of the SoC, the operating system, the GPU, what the formal checks prove, the FPGA builds, the demo's animation, pictures of the operating system's screen and of the GPU's scenes |
| `third_party/riscv-tests/` | official test sources and test environments (`p`, and `v` for virtual memory), unmodified |
| `third_party/coremark/` | CoreMark benchmark sources, unmodified |

## Licence of third-party code

`third_party/riscv-tests` is copyright the Regents of the University of
California, BSD 3-clause; see the LICENSE files there.

`third_party/coremark` is copyright EEMBC, under the Apache License 2.0
together with EEMBC's CoreMark Acceptable Use Agreement; both are in
`third_party/coremark/LICENSE.md`. The files there are unmodified. CoreMark
is a registered trademark of EEMBC; the figures in this README are not
certified or reportable CoreMark scores (see the Benchmarks row above).

YosysHQ riscv-formal (ISC licence) is not in this repository:
`scripts/setup.sh` fetches it into `build/` at a fixed commit, and
`make formal` uses it unmodified.
