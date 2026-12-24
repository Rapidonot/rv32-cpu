# rv32-cpu

> **A complete computer built from scratch in Verilog**, spanning 180 nm silicon mask layouts, multi-core Performance + Efficiency RISC-V processors, a 4-core 3D GPU, an 8×8 neural engine, a custom Unix-like operating system, 4-core mainline Linux 6.12, a self-hosting optimizing C compiler, and a playable 3D racing game.

**Try it live in your browser:** [Project Page](https://rapidonot.github.io/rv32-cpu/) · [Live OS, 3D Racer & NPU](https://rapidonot.github.io/rv32-cpu/playground/index.html) · [Boot Linux 6.12 (~7.6 s)](https://rapidonot.github.io/rv32-cpu/playground/linux.html) · [Boot 4-Core Linux](https://rapidonot.github.io/rv32-cpu/playground/linux4.html) · [Full Technical Tables](docs/TECHNICAL_SUMMARY.md)

---




https://github.com/user-attachments/assets/81f528d3-886a-4caa-8a0b-7f8c155ddd33




## What Is This Project?

Most computer engineering projects focus on a single layer: a small CPU, a tiny kernel, or a toy compiler. **`rv32-cpu` builds the entire vertical stack of a modern computer in one repository and connects the parts together:**

- **Silicon & Chips:** Three physical microchip layouts on GlobalFoundries 180 nm (**6.28 million transistors** combined), passing design-rule checks (0 DRC), layout-vs-schematic (LVS), and timing across every corner.
- **Processors:** Both a compact **5-stage in-order RISC-V core** (`RV32IMAC` + virtual memory) and a **4-wide superscalar out-of-order core** hitting **7.85 CoreMark/MHz**, running alone, in **4-core SMP**, or mixed as **2 Performance + 2 Efficiency cores** (like modern laptop and phone chips).
- **Graphics & AI Accelerators:** A **4-core tile-based 3D GPU** with hardware triangle setup and perspective-correct texturing (**328.8 FPS** at 27 MHz) alongside an **8×8 int8 systolic neural engine** (**79.25×** faster than the pipeline CPU on digit recognition).
- **Software Stack:** A custom **Unix-like operating system** (crash-consistent journaling filesystem, C library, shell, editor, Lua 5.4.7, 3D racer), unmodified **mainline Linux 6.12** (single-core and 4-core SMP with networking), and a **self-hosting optimizing C99 compiler (`rcc`) + assembler (`as`)** that compiles itself *inside* the operating system.
- **Interactive Browser Playground:** One-click WebAssembly demos to race in 3D, compile and run C inside the OS, draw a digit for the neural engine, or boot mainline Linux 6.12 in **~7.6 seconds** right inside a browser tab.

---

## 1. Evolution of the Processors

A processor reads machine instructions from memory and executes them one clock cycle at a time. This project built **two complete RISC-V processors** behind the exact same hardware interface:

1. **The Efficiency Core ([rtl/](rtl)):** A clean 5-stage in-order pipeline implementing `RV32IMAC` + machine/supervisor/user privilege modes, physical memory protection (PMP), and `Sv32` virtual memory paging. Compact enough (~6,170 LUT4 on Gowin) to fit on a small FPGA board.
2. **The Performance Core ([rtl_ooo/](rtl_ooo)):** A **4-wide superscalar out-of-order core** with a 64-entry reorder buffer, 128 physical registers, TAGE branch prediction, instruction & data caches, L2 cache, store buffer, stride prefetcher, 3-cycle pipelined multiplier, dual loads/stores per cycle, and speculative loads past unresolved stores.

Every architectural technique was added step-by-step and measured via ablation before being kept:

![Out-of-Order Core Progression](docs/chart-ooo-progression.svg)

*Even when main memory is slowed down to a realistic **30-cycle latency** behind the L2 cache, the final X4 core holds **7.836 CoreMark/MHz** and **3.695 DMIPS/MHz** ([docs/OOO.md](docs/OOO.md)).*

### Performance + Efficiency Cores (`X11`)

Modern mobile and laptop chips pair a few large, fast **Performance cores** with small, low-area **Efficiency cores**. Because both cores in `rv32-cpu` share the exact same bus interface, the SoC combines **2 Performance cores + 2 Efficiency cores** on one coherent bus, and the OS scheduler learns which core is which:

![Performance + Efficiency Cores vs. 4 Performance Cores](docs/chart-biglittle-pareto.svg)

On a mixed workload (two heavy compute processes plus four waiting processes), **2 Performance + 2 Efficiency cores achieve 97.5% of the speed of 4 Performance cores (40 vs. 39 ticks) using only 53% of the logic area**, and turning the scheduler's P/E awareness off slows the exact same hardware down by **1.43×** ([docs/MP.md](docs/MP.md)).

---

## 2. Graphics & AI Hardware: 4-Core 3D GPU & 8×8 Neural Engine

### Hardware 3D GPU (`G1 → G2a → G2b → G2c`)

The project's first GPU ([gpu/rtl/gpu.v](gpu/rtl/gpu.v)) rendered triangles with depth buffering and textures, but left triangle setup to the CPU (80% of frame time) and used PlayStation-1-style affine texture mapping that bends floors along triangle diagonals.

**GPU v2** ([gpu/rtl/gpu2.v](gpu/rtl/gpu2.v)) moved triangle setup into hardware (cutting CPU work **20×**), added an on-chip texture cache (removing **94%** of texture bus reads), and added per-pixel perspective division. **G2b** ([gpu/rtl/gpu_mc.v](gpu/rtl/gpu_mc.v)) scaled it to **1, 2, or 4 parallel tile-based rasterizer cores**, reaching **328.8 FPS** (**228.3 FPS** perspective-correct) at 27 MHz, pixel-for-pixel identical across every core count.

![Affine PS1 texture warp vs. GPU v2 perspective-correct rendering](docs/gpu-persp.png)
*Left: G1 affine texturing warps the checkerboard along triangle seams. Right: GPU v2 per-pixel perspective correction snaps every line straight ([docs/GPU.md](docs/GPU.md)).*

To put GPU v2 to work inside the operating system and browser playground, **`racer3d`** ([os/bin/racer3d.c](os/bin/racer3d.c)) renders a full 3D hill-and-curve arcade racing circuit with rival cars, overhead arches, and a live `p` toggle between affine and perspective-correct rendering:

![racer3d recorded from simulation](docs/gpu2-racer.gif)
*`racer3d` running inside the custom OS on GPU v2, recorded from simulation output.*

### 8×8 Systolic Neural Engine (`N1` + `X14`)

Alongside the GPU sits a custom **8×8 int8 systolic multiply-accumulate array** ([npu/npu.v](npu/npu.v)) with 26 KiB of local scratchpad memories, DMA, and hardware ReLU/requantization, wired directly into the SoC bus (with cache snooping) and exposed to OS programs through a system call (`os/bin/digits`).

![Handwritten/font digit classification on the 8x8 NPU](docs/npu-digits.png)
*2-layer int8 network (256→32→10) trained from scratch: **94.95%** accuracy on held-out test digits, **91.10%** on unseen fonts, running **79.25× faster** than the SoC pipeline CPU and **27.37× faster** than the 4-wide out-of-order core ([docs/NPU.md](docs/NPU.md)).*

![Parallel Scaling Across the SoC](docs/chart-scaling.svg)

---

## 3. Software Stack: Custom OS, Mainline Linux 6.12 & Self-Hosting C Compiler

Hardware only matters once real software runs on it. This SoC runs **two completely independent operating systems** and compiles its own software:

- **Custom Unix-like OS ([os/](os)):** A 2,734-line preemptive, multi-core kernel with `Sv32` virtual memory, a **crash-consistent journaling filesystem** (tested against 82 simulated sudden power cuts), a full C library (including exact `double`↔text formatting and `math.h`), a job-control shell, text editor, 25 Unix utilities, framebuffer terminal, GPU/NPU drivers, and **unmodified Lua 5.4.7** passing all 31 portable test files ([docs/OS.md](docs/OS.md)).
- **Unmodified Mainline Linux 6.12 ([linux/](linux)):** Boots **OpenSBI 1.5.1 + Linux 6.12 + BusyBox 1.36.1 + musl** on both the pipeline and out-of-order RTL, single-core and 4-core SMP (`nproc` = 4, **3.48×** parallel speedup on 4 pipelines, **3.25×** on 4 OoO cores), running Lua 5.4.7 and answering real UDP network packets over SLIP ([docs/LINUX.md](docs/LINUX.md)).
- **Self-Hosting Optimizing C Compiler & Assembler ([cc/](cc), [os/bin/as.c](os/bin/as.c)):** `rcc` (~4,000 lines of C99) includes liveness analysis, register allocation, and a peephole optimizer getting within **1.85× of `gcc -O2`** cycles (down from 7.23×). It builds all 31 OS userland programs, **compiles itself to a byte-identical fixed point inside the OS**, and pairs with a 611-line in-OS RV32 assembler/linker so visitors can edit, compile, link, and run C programs right inside the browser ([docs/CC.md](docs/CC.md)).

| `lamps -g` inside the custom OS | Bare-metal SoC video demo |
| :---: | :---: |
| ![lamps -g: GPU-accelerated puzzle game inside the custom OS](docs/os-lamps.gif) | ![Bare-metal SoC video demo: Mandelbrot zoom and spinning shaded cube](docs/demo.gif) |

---

## 4. Physical Silicon Layouts: 6.28 Million Transistors on GF180

Using an open-source RTL-to-GDSII ASIC flow (**Yosys + OpenROAD + KLayout + Netgen**) targeting the open GlobalFoundries 180 nm process (`gf180mcuC`), three designs from this repo were synthesized, floorplanned, clock-tree-synthesized, routed, extracted, and verified against foundry design rules (DRC) and layout-vs-schematic (LVS):

| Chip Layout | What's Inside | Die Area | Transistors (MOS) | Max Clock (All Corners Met) | DRC / LVS |
|---|---|---:|---:|---:|---|
| **Chip 1 (`X3`)** | Pipeline CPU + 512 B RAM + Boot ROM + UART/Timer/GPIO | 3.58 mm² | **968,745** | **19.23 MHz** (35.1 typ) | 0 DRC · LVS match |
| **Chip 2 (`X6`)** | Pipeline CPU + 3D GPU + 1 KiB RAM + Framebuffer/Depth | 10.81 mm² | **2,957,709** | **13.89 MHz** (26.0 typ) | 0 DRC · LVS match |
| **Chip N2 (`N2`)** | 8×8 Int8 Systolic Neural Engine (64 MAC grid + SRAMs + DMA) | 8.96 mm² | **2,350,104** | **17.39 MHz** (33.2 typ) | 0 DRC · LVS match |

*A fourth test layout (`X7a`) verified a full GF180 I/O pad ring with metal fill, 0 antenna, 0 density, connectivity DRC, and well/substrate-tied LVS, and placed Chip 2 cleanly inside the pad ring (`chip3-layout.png`).*

| Chip 3: CPU + GPU inside GF180 pad ring | Chip N2: 8×8 systolic NPU grid |
| :---: | :---: |
| ![Chip 3: The 2.96M-transistor CPU + GPU chip placed inside an orange GF180 I/O pad ring](docs/chip3-layout.png) | ![N2: The 2.35M-transistor Neural Engine — all 64 MAC units physically laid out in an 8×8 silicon grid](docs/npu-layout.png) |

| Chip 2: Labeled die regions | 25 µm closeup of routed logic gates |
| :---: | :---: |
| ![Chip 2 labeled die regions: CPU core (17k cells), GPU (36k), RAM (31k), bus spine, and video](docs/chip2-layout.png) | ![25 µm closeup at the center of Chip 3 showing individual logic gates, metal routing tracks, and vias](docs/chip3-closeup.png) |

The reason why the full 4-core OoO + 4-core GPU + NPU SoC is not laid out on one 180 nm die is that this open flow builds memory out of standard-cell flip-flops (~24–32 transistors per bit instead of 6T SRAM macros) on a 180 nm process. Flattening all ~12M+ cells onto one die would span roughly **1,300 mm²**, which is **1.5× larger than the ~858 mm² photolithography reticle limit** of a real chip factory.

---

## 5. Verification: Catching 1,437 / 1,438 Deliberately Injected Bugs

With AI-assisted engineering, the main problem is knowing that the code actually works. Every subsystem in this repo is gated by lockstep comparison against a golden C reference model, dual-simulator equivalence (**Verilator + Icarus Verilog**), formal proofs (`riscv-formal`), all **64/64** targets of `make check-long`, and **fault-injection testing**: deliberately planting real bugs into the Verilog and C sources and verifying that the test suite catches them (**1,437 / 1,438 caught**, 99.93%, with 0 unexplained survivors).

![Verification & Fault-Injection Scorecard](docs/chart-verification.svg)

---

## 6. How This Was Built

This project was orchestrated by me and split into 2 tracks. Both agents mostly ran on cloud machines committing directly to GitHub, with some tests running locally on an M4 Max MacBook Pro.

- **Fable track:** Built the core hardware and heavy RTL: the 5-stage pipeline, the 4-wide out-of-order core (`X1`/`X4`), multi-core SMP (`X5`/`X9`), Performance + Efficiency cores (`X11`), 4-core SMP Linux (`X10`), the 3D GPU (`G1`), GPU v2 with hardware triangle setup, perspective-correct texturing, and 4-core tile rasterization (`G2a`/`G2b`), `racer3d` (`G2c`/`G2d`), SoC/OS integration for the neural engine (`X14`), and the browser playground (`W3`).
- **Opus track:** Built the ecosystem and physical silicon around the core: the WebAssembly browser port (`S6`/`W2`), mainline Linux 6.12 bring-up and SLIP networking (`L1`/`L2`), the self-hosting optimizing C99 compiler (`X2`/`X2b`), the 8×8 neural engine (`N1`), all three GF180 silicon chip layouts and pad-ring verification (`X3`/`X6`/`X7a`/`N2`), the board monitor demo (`S7`), and the full fault-injection sweeps.
- **Human Direction & Rules:** Every milestone, architectural pivot, feature freeze, and quality constraint was set by me in [CLAUDE.md](CLAUDE.md) and [ROADMAP.md](ROADMAP.md): never weaken a test, never edit `third_party/`, prove every new feature catches deliberate injected bugs, report every latency honestly across realistic memory models, and keep `make check` and `make check-long` green on every merge.

---

## Limits

- **No physical hardware runs yet:** Neither the FPGA bitstreams nor the GF180 silicon layouts have been run on a real board or fabricated yet.
- **Browser playground runs the C reference model:** `web/` compiles `ref/rv32_ref.c` to WebAssembly so it runs interactively at ~5M instructions/sec (the Verilog RTL is verified bit-for-bit against that model, but does not run directly inside the browser).
- **Simulation-only advanced features:** The 4-wide OoO core, multi-core SMP, GPU v2, NPU, and full OS run in simulation (the compact machine-mode pipeline + HDMI/monitor target the Tang Nano 9K FPGA).

---

## Try It Locally

```bash
scripts/setup.sh    # verilator, iverilog, yosys, riscv gcc, riscv-formal, emscripten
make check          # quick gate (docs/GATE.md)
make check-long     # full 64-target verification suite (~2h via scripts/gate.sh --long)
make web            # builds build/web/{index,linux,linux4}.html
make synth          # Tang Nano 9K FPGA bitstreams (docs/FPGA.md)
```

For full multi-latency benchmark tables, per-subsystem status logs, and the complete directory reference, see [docs/TECHNICAL_SUMMARY.md](docs/TECHNICAL_SUMMARY.md), [docs/STATUS.md](docs/STATUS.md), and [PROGRESS.md](PROGRESS.md).

## Third-Party Licences

`third_party/riscv-tests` is copyright the Regents of the University of California (BSD 3-clause). `third_party/coremark` is copyright EEMBC (Apache 2.0 + EEMBC CoreMark Acceptable Use Agreement; CoreMark figures in this repo come from simulation and are not certified/reportable EEMBC scores). `third_party/lua` is Lua 5.4.7 (MIT). `riscv-formal` (ISC) is fetched into `build/` at test time by `scripts/setup.sh`.
