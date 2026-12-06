# Roadmap

Work top to bottom. A milestone is done only when its **Done when** line is
true and its checks are part of `make check`. Tick the box, then move on.
Targets marked "aim" are goals to measure against, not gates.

## CPU

- [x] **M0 - Baseline.** Single-cycle RV32I core, Verilator + Icarus harness,
  official riscv-tests `rv32ui` bodies in a bare environment.
  *Done when:* `make check` passes (42 of 43 rv32ui; `ma_data` waits for M3).

- [ ] **M1 - Reference model and differential testing.**
  - `ref/`: an instruction-set simulator in plain C (no dependencies) that
    loads the same hex images and prints the same `RESULT` line. It is the
    golden model from here on; extend it with every later feature.
  - Retire trace: the core exposes RVFI-style signals (valid, pc, insn,
    rd, rd value, memory address/mask/data, next pc). The testbench writes one
    line per retired instruction with `+trace=<file>`; the reference model
    writes the same format. `scripts/difftest.py` reports the first mismatch.
  - `scripts/gen_random.py`: seeded generator of random legal programs
    (arithmetic, forward branches, bounded loops, loads/stores in a data
    region, jumps).
  *Done when:* `make check` also runs the ISA suite on the reference model and
  a fixed set of at least 200 random seeds with zero trace mismatches, and
  five different injected RTL bugs were each caught (listed in PROGRESS.md).

- [ ] **M2 - Five-stage pipeline.** IF/ID/EX/MEM/WB with forwarding, load-use
  stall and branch flush. Memories become synchronous-read (block-RAM
  friendly) behind a valid/ready interface, and the testbench can insert
  random wait states. Write `docs/ARCHITECTURE.md` with a pipeline diagram.
  Remove the single-cycle core once the pipeline passes everything.
  *Done when:* all M1 checks pass on the pipeline, with and without random
  memory stalls.

- [ ] **M3 - Privileged architecture.** Zicsr; machine-mode traps (illegal
  instruction, ecall, ebreak, misaligned and access faults); `mret`, `wfi`;
  the standard M-mode CSRs including `mcycle`/`minstret`; timer, software and
  external interrupts with a CLINT-style timer.
  *Done when:* `rv32ui` runs in the official `p` environment with no skips,
  `rv32mi` passes, and random programs with randomly timed interrupts match
  the reference model.

- [ ] **M4 - M extension.** Multiply and divide (iterative divider;
  multiplier selectable between single-cycle and multi-cycle).
  *Done when:* `rv32um` passes and the random generator covers M.

- [ ] **M5 - SoC and C programs.** `soc/`: RAM, UART, timer, GPIO, documented
  memory map. `sw/`: crt0, linker script, small libc (printf, memcpy, ...).
  Run Hello World and the programs in `third_party/riscv-tests/benchmarks`,
  plus CoreMark if its source can be obtained.
  *Done when:* `make bench` prints Dhrystone DMIPS/MHz (and CoreMark/MHz if
  available) from simulation, and the README shows those numbers.

- [ ] **M6 - A and C extensions.** Atomics and compressed instructions, giving
  RV32IMAC_Zicsr_Zifencei.
  *Done when:* `rv32ua` and `rv32uc` pass and the random generator covers both.

- [ ] **M7 - Performance.** Branch prediction (BTB, direction predictor,
  return stack) and any pipeline changes that pay for themselves. Keep a
  change only if the benchmarks improve and every check still passes; record
  before/after in PROGRESS.md.
  *Aim:* at least 2.5 CoreMark/MHz or 1.5 DMIPS/MHz.

- [ ] **M8 - Formal verification.** Add a full RVFI port and run
  YosysHQ riscv-formal (yosys + SymbiYosys + a solver). If the tools cannot
  be installed, record that under Blocked and instead widen the differential
  testing (longer runs, coverage report of instruction and hazard pairs).
  *Done when:* the riscv-formal instruction and consistency checks pass, with
  a `make formal` target, or the blocker is documented and the fallback is in.

- [ ] **M9 - FPGA readiness.** Synthesize with yosys for iCE40 and ECP5; run
  nextpnr for fmax if available. `fpga/top.v` with clock, reset, UART and
  LEDs, a UART bootloader, and `docs/FPGA.md` explaining how to bring it up on
  a board. The owner's board is not known yet: keep it board-agnostic and add
  the question to `Needs owner`.
  *Done when:* `make synth` reports LUTs, flip-flops, block RAMs and fmax,
  and the README shows them.

- [ ] **M10 - Showpiece demo.** A framebuffer peripheral in the simulated SoC
  (the testbench dumps frames as images) and an original graphical demo
  program written for this project (for example a Mandelbrot zoom and a
  spinning 3D object). Put an animated capture in `docs/` and the README.
  *Done when:* `make demo` regenerates the frames from simulation.

## Stretch: a small operating system (only after M0-M10)

- [ ] **S0 - Core support.** User mode and PMP in the core, with tests.
- [ ] **S1 - Kernel boots.** Machine-mode kernel in C and assembly on the SoC:
  UART console, trap handling, timer tick, page allocator, kernel printf.
- [ ] **S2 - Processes.** User-mode processes isolated with PMP, system calls
  through `ecall`, preemptive round-robin scheduling.
- [ ] **S3 - Shell.** RAM filesystem, a shell, and a few user programs.
  *Done when:* `make os-test` boots the OS in simulation, runs scripted shell
  commands and checks their output.
- [ ] **S4 - Virtual memory (optional).** Supervisor mode and Sv32 paging.
