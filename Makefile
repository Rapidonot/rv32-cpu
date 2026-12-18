# rv32-cpu build and test entry points.
#
#   make check   the quick gate: every kind of check in a short form
#                (docs/GATE.md); claude/dev always passes it.
#   make check-long  every check whole; a milestone is only done when
#                this passes too.
#   make isa     ISA tests on Verilator        make isa-iverilog   same on Icarus
#                (each also compared, trace line by trace line, with the
#                reference model)
#   make isa-ref ISA tests on the reference model alone
#   make directed  hand-written tests of traps and bus errors, RTL vs reference
#   make random  random programs, RTL vs reference model, on both simulators
#   make coverage  what the random programs of 'make random' exercised:
#                every instruction, every forwarding situation (producer,
#                consumer, distance) and every pair of instruction classes
#                must occur in their traces (scripts/coverage.py; exceptions,
#                with reasons, in tests/coverage_waive.txt)
#   make formal  YosysHQ riscv-formal on the core: 62 instruction checks
#                (RV32IC) and the register, pc, uniqueness and causality
#                checks, by bounded model checking in ABC, and for every
#                instruction a proof that its check is not empty
#                (scripts/formal.py, formal/, docs/FORMAL.md). Skipped when
#                nothing it depends on has changed since it last passed
#   make random-long  not in check: LONG_SEEDS (default 1000:6000) more random
#                programs, plain and with bus wait states, on Verilator
#   make stall   the ISA, directed and random checks again with pseudo-random
#                wait states on both buses, on both simulators
#   make soc-test  C programs on the whole SoC (soc/), on both simulators;
#                their UART output must equal sw/<name>/expected.txt.
#                hello: output, GPIO, interrupts, faults. echo: UART input
#   make os-check  the operating system (os/, docs/OS.md): its kernel test
#                suite booted on the reference model's SoC and on the RTL of
#                the SoC (Verilator), a short session on Icarus; the console
#                output must equal os/tests/<name>.expected
#                Then the filesystem's tests (reboot, stress, power loss)
#                and os-test
#   make web-test  the reference model as a web page (web/, `make web` builds
#                build/web/index.html): headless Chromium boots the OS in it
#                and types tests/web_session.txt; console and pictures must
#                equal the model's on the command line, the console the RTL's
#   make os-test  sessions at the shell: pipes, redirection, scripts, jobs,
#                control-C and the full-screen editor, typed at the booted
#                system on the reference model and on the RTL; the output
#                must equal os/tests/sessions/<name>.expected
#   make gfx-test  the console drawn on the framebuffer and programs that
#                draw: sessions whose pictures, from the reference model's
#                framebuffer and from the RTL's video signals, must equal
#                os/tests/gfx/<name>.<n>.fb (in os-check)
#   make gpu-test  the GPU (gpu/, docs/GPU.md) alone against its reference
#                model in C: scenes and random command lists, every pixel
#                and every depth equal, on both simulators
#   make gpu-soc-test  the GPU in the SoC: sw/gputest's output and pictures
#                on the RTL against the reference model; then gpu-bench
#   make gpu-bench  sw/gpubench: a scene drawn by the GPU and by the
#                processor alone, the pictures compared, the cycles printed
#   make gpu-mutants  not in check: every deliberate bug in
#                tests/gpu_mutants.txt must make gpu-test's cases differ
#   make os-mutants  not in check: every deliberate bug in
#                tests/os_mutants.txt (kernel, filesystem, userland) must
#                make those tests fail
#   make bench   Dhrystone, CoreMark and the small riscv-tests benchmarks on
#                the simulated SoC, in two core configurations, compiled
#                with and without compressed instructions; checks their
#                output, prints cycle counts, DMIPS/MHz and CoreMark
#                iterations/s per MHz, and fails if a cycle count is above
#                its budget in tests/perf_budget.txt (scripts/bench.py)
#   make mulslow the ISA, directed and random checks on a core built with the
#                multi-cycle multiplier (MUL_FAST=0) and without branch
#                prediction (BPRED=0), on Verilator
#   make norvc   the ISA, directed and random checks on a core built without
#                the C extension (RVC=0) and with the one-bit-per-cycle
#                multiplier (MUL_FAST=0 MUL_BITS=1), on Verilator
#   make smode   the core built with supervisor and user modes and Sv32
#                paging (SUPERVISOR=1), on both simulators: every ISA suite
#                again (rv32ui and the others then run in user mode), plus
#                rv32si and the official tests in the `v` environment (user
#                mode under paging, with a kernel that maps pages on
#                demand); the directed tests, with those for supervisor
#                mode; the random programs of 'make random'; and the random
#                paging programs of scripts/gen_random_s.py (machine,
#                supervisor and user mode, page faults of every kind,
#                interrupts), with and without bus wait states; and the
#                ISA, directed and paging checks once more with a TLB of
#                two entries
#   make mutants prove the checks catch bugs: inject each RTL bug in
#                tests/mutants.txt and require a failure (slow; not in check)
#   make profile PROG=<name>  not a check: cycles by function and lost cycles
#                by cause for a program under sw/ (default dhrystone)
#   make mutants-apply  quick: every mutant still matches the RTL (in check)
#   make synth-stat  size of the core alone by yosys synth_gowin cell counts,
#                without place and route (needs yosys; not in check; 'make
#                synth' has the real figures for the board). SYNTH_PMP=<n>, SYNTH_MUL_FAST=<0|1> and
#                SYNTH_RVC=<0|1> pick the core's parameters.
#   make board-test  the Tang Nano 9K design (fpga/tangnano9k/) as RTL: the
#                testbench is the computer on the serial cable and loads
#                programs through the UART bootloader at the real bit rate,
#                after showing it every kind of bad frame; on Verilator, and
#                a short version on Icarus (scripts/run_board.py)
#   make synth   the bitstream for the board, build/fpga/tn9k.fs, with yosys,
#                nextpnr and gowin_pack; reports LUTs, flip-flops, block RAMs
#                and fmax, and fails unless 15% of the LUTs are spare, timing
#                is met at 27 MHz and the memories are block RAM in the
#                expected configuration (scripts/synth.py). Skipped when
#                nothing it depends on has changed since it last passed
#   make board-gate  the board-test on the netlist that synthesis wrote
#   make blinky  not in check: bitstream of a diagnostic design without a
#                processor (LEDs, buttons, a UART that sends U)
#   make cc-test rcc, the project's C compiler (cc/): its test programs
#                must print what gcc's builds of them print, on the model
#   make cc-rtl  the OS's sessions with rcc's programs, on the RTL
#   make cc-mutants  not in check: bugs put into rcc must fail cc-test
#   make lint    Verilator lint, warnings are errors
#   make clean

# BUILD, RTL_DIR and SOC_DIR can be overridden; scripts/run_mutants.py uses that to
# test a deliberately broken copy of the RTL without touching rtl/.
BUILD    ?= build
RTL_DIR  ?= rtl
export BUILD
SEEDS    ?= 0:200
RTL      := $(wildcard $(RTL_DIR)/*.v)
# OOO=1: the out-of-order core (rtl_ooo/, docs/OOO.md) instead of the
# pipeline. It is a module of the same name and ports and uses the rest of
# rtl/ as it is, so only the one file changes; the testbench is told
# (-DTB_OOO) that reads of memory may now be speculative.
OOO      ?= 0
OOO_DIR  ?= rtl_ooo
# Its CSR file is the pipeline's with a retirement count instead of a bit,
# made by the build (scripts/ooo_csr.py says why).
OOO_CSR  := $(BUILD)/ooo_gen/rv32_csr.v
OOO_RTL  := $(wildcard $(OOO_DIR)/*.v) $(OOO_CSR) $(filter-out $(RTL_DIR)/rv32_core.v $(RTL_DIR)/rv32_csr.v,$(wildcard $(RTL_DIR)/*.v))
ifeq ($(OOO),1)
RTL      := $(OOO_RTL)
endif
# The pipeline under another module name, for a SoC with both cores
# (scripts/pe_gen.py; the rules are with sim-pe-soc, below).
PE_GEN   := $(BUILD)/pe_gen
PE_RTL   := $(PE_GEN)/rv32_ecore.v $(PE_GEN)/rv32_ecsr.v
SOC_DIR  ?= soc
SOC      := $(wildcard $(SOC_DIR)/*.v)
# The GPU (docs/GPU.md) is in the simulated SoC only: tb/tb_soc.v's builds
# define SOC_GPU and read its file; nothing for the board does.
GPU_DIR  ?= gpu/rtl
GPU_RTL  := $(GPU_DIR)/gpu.v
# The neural engine (docs/NPU.md): in the simulation SoC likewise, behind
# the macro SOC_NPU; nothing for the board has it.
NPU_RTL  := npu/npu.v
TB       := tb/tb_top.v
NPROC    := $(shell nproc 2>/dev/null || sysctl -n hw.ncpu 2>/dev/null || echo 4)
# VEXTRA: extra Verilator options, e.g. -GMUL_FAST=0 to set a testbench parameter.
VEXTRA   ?=
# IVEXTRA: the same for Icarus Verilog, e.g. -Ptb_soc_iverilog.VMODE=1.
IVEXTRA  ?=
# RVC=0 builds the core without the C extension (see 'make norvc'); the test
# scripts read it from the environment.
RVC      ?= 1
export RVC
# SMODE=1 says that the simulators in BUILD have supervisor and user modes
# (VEXTRA=-GSUPERVISOR=1, see 'make smode'); the test scripts read it from
# the environment, as they do RVC.
SMODE    ?= 0
export SMODE
# Seeds of the random paging programs (scripts/gen_random_s.py).
PSEEDS   ?= 0:200
# IVTOP: options for the Icarus build of tb_top, e.g. -Ptb_iverilog.SUPERVISOR=1.
IVTOP    ?=
VFLAGS   := -Wall -Wno-fatal --top-module tb_top -GRVC=$(RVC) $(VEXTRA)
ifeq ($(OOO),1)
VFLAGS   += -DTB_OOO
override IVTOP += -DTB_OOO
endif

.PHONY: racer-bench gpu-verts-test gpu-persp-test npu-soc-test q-npu-soc npu-test npu-mutants npu-demo npu-train npu-synth-stat cc-test cc-rtl cc-bench cc-mutants as-test as-os-test as-mutants chip chip2 chip2-layout chip2-pictures chip-layout chip-layout-selftest chip-transistors chip-pictures npu-chip npu-chip-layout npu-pictures board-demo web web-test web-linux-test linux linux-boot linux-smp linux-smp-ooo ooo ooo-rob64 ooo-small ooo-late ooo-mulp ooo-nomdp ooo-noload2 ooo-nost2 ooo-memlat ooo-smode-memlat ooo-l2 ooo-mp ooo-mp-lat ooo-mp-par ooo-mp-table ooo-l2s q-ooo-l2s ooo-mp-table-l2s ooo-bench-lat check-long q-core q-smode q-soc q-board q-formal q-gpu q-os q-web q-cc q-mp q-ooo q-ooo-smode q-ooo-smode-run q-ooo-builds q-ooo-soc q-ooo-mp q-ooo-mp-run q-soc-test q-ooo-bench ooo-where ooo-ablate ooo-ablate-table ooo-synth-stat ooo-bench ooo-os ooo-mutants gpu-test gpu-mutants gpu2-mutants gpu-mc-mutants gpu-soc-test gpu-bench gpu-demo gpu-synth-stat gfx-test lamps-host lua-test lua-rtl lua-test-full malloc-host fp-host os-test os-check os-verilator os-mutants smode smode-verilator random-paging-verilator random-paging-iverilog fallback-test fallback-synth fallback-gate sim-board-fallbacks january january-test demo demo-quick video-test sim-vboard blinky synth board-test board-gate sim-board sim-board-iverilog formal coverage random-long check lint profile mutants-apply mulslow norvc synth-stat bench soc-test hello sim-soc sim-soc-iverilog sim sim-iverilog ref isa isa-iverilog isa-ref mp-ref mp mp-verilator mp-iverilog mp-soc os-mp q-pe pe-soc pe pe-synth-stat sim-pe-soc sim-mp sim-mp-iverilog sim-mp-soc sim-mp-soc-iverilog directed directed-verilator directed-iverilog random random-verilator random-iverilog stall stall-verilator stall-iverilog mutants clean chip-padring-check

$(OOO_CSR): $(RTL_DIR)/rv32_csr.v scripts/ooo_csr.py
	python3 scripts/ooo_csr.py $< $@

# The two gates (docs/GATE.md; ROADMAP.md, "The gate made shorter").
# `make check-long` is every check, as `make check` was until 2026-12-14:
# about two hours as five pieces side by side (scripts/gate.sh --long). It
# runs on claude/dev at least once a day and before a milestone's box is
# ticked.
CHECK_LONG := lint mutants-apply mp ooo isa-ref mp-ref isa isa-iverilog directed random coverage stall mulslow norvc smode soc-test video-test demo-quick bench board-test formal board-gate january-test gpu-test gpu-soc-test pe os-check web-test linux-boot web-linux-test linux-smp board-demo chip chip-layout-selftest chip-padring-check cc-test cc-rtl npu-test npu-soc-test racer-bench
check-long: $(CHECK_LONG)
	@echo "CHECK-LONG PASSED"

# `make check` is the quick gate: every kind of check, in a shorter form
# where the full one is long (fewer random seeds, shorter sessions, 2 cores
# where the long gate has 4 too, the one build of each kind), to take at
# most 45 minutes as four pieces side by side (scripts/gate.sh). Each q-*
# target below says what it leaves to check-long. Nothing is in neither.
# QSEEDS, QPSEEDS: the random programs and the random paging programs of
# the quick gate where it runs a share (check-long: SEEDS, PSEEDS).
QSEEDS  ?= 0:40
QPSEEDS ?= 0:30
CHECK_QUICK := lint mutants-apply isa-ref mp-ref q-core q-smode q-soc q-board q-formal q-gpu q-os q-web q-cc q-mp q-ooo q-ooo-smode q-ooo-builds q-ooo-soc q-ooo-mp npu-test q-npu-soc q-pe
check: $(CHECK_QUICK)
	@echo "CHECK PASSED"

# The core in its default build, and with OOO=1 the out-of-order core:
# the official and the directed tests and the 200 random programs with
# their coverage whole on Verilator; on Icarus Verilog, with wait states
# and on the builds with the other multipliers a share of the random
# programs. Left to check-long: the other random programs there.
q-core:
	$(MAKE) --no-print-directory isa isa-iverilog directed coverage
	$(MAKE) --no-print-directory SEEDS=$(QSEEDS) random-iverilog stall mulslow norvc

# Supervisor mode and paging: the official tests (with the `v`
# environment) and the directed tests on both simulators, a share of the
# random and the random paging programs with and without wait states on
# Verilator and a few on Icarus Verilog, and the TLB of two entries.
# Left to check-long: the other seeds, and the official, directed and
# random tests with wait states on this build.
QPSEEDS_IV ?= 0:6
q-smode:
	$(SMODE_MAKE) SEEDS=$(QSEEDS) PSEEDS=$(QPSEEDS) isa isa-iverilog directed-verilator directed-iverilog random-verilator random-paging-verilator
	$(SMODE_MAKE) PSEEDS=$(QPSEEDS_IV) random-paging-iverilog
	$(MAKE) --no-print-directory BUILD=$(BUILD)/smode_tlb2 SMODE=1 VEXTRA="-GSUPERVISOR=1 -GTLB_ENTRIES=2" PSEEDS=$(QPSEEDS) \
		isa directed-verilator random-paging-verilator

# The SoC's programs on Verilator and the first of them on Icarus
# Verilog; the video device, the demo's four pictures and the benchmarks
# against their budgets as in check-long. Left to check-long: the other
# programs on Icarus Verilog (soc-test).
q-soc: q-soc-test video-test demo-quick bench
q-soc-test: sim-soc sim-soc-iverilog
	set -e; for p in hello echo strtest memtest; do \
	  python3 scripts/run_soc.py $$p --sim verilator; \
	  python3 scripts/run_soc.py $$p --march rv32imac --sim verilator; \
	done
	python3 scripts/run_soc.py hello --march rv32imac --sim iverilog

# The board designs as RTL and the January kit's files. Left to
# check-long: synthesis and the netlists (board-gate), the monitor's
# sessions (board-demo), the chip (chip, chip-layout-selftest, chip-padring-check).
q-board: board-test january-test

# riscv-formal: the five consistency checks and twelve of the 62
# instruction checks, each with the proof that it is not empty. Left to
# check-long: the other fifty instructions (formal).
Q_FORMAL ?= ^(insn|reach)_(add|sltu|slli|beq|jal|jalr|lw|sb|c_addi|c_j|c_lwsp|c_swsp)$$|^(causal|pc_bwd|pc_fwd|reg|unique)$$
q-formal:
	python3 scripts/formal.py --only '$(Q_FORMAL)'

q-gpu: gpu-test gpu-soc-test

# The operating system: the kernel's tests on the model and on the RTL,
# the short session on both simulators, the filesystem's tests and the
# shell's sessions on the model, one session at the shell and one with
# pictures on the RTL. Left to check-long: the filesystem and the other
# sessions on the RTL, the graphics sessions on the model, Lua.
Q_GFX ?= console,gpu,gpu2,racer,racer_keys,racer_grass,racer_rival,racer_g1,racer_live
# The filesystem's power cuts: 6 with a restart and 12 checked on the
# host (check-long: 24 and 40; the first quick gate spent most of q-os's
# 24 minutes in them).
Q_FS_CUTS ?= 6
Q_FS_QUICK_CUTS ?= 12
q-os: ref os-verilator fp-host malloc-host
	python3 scripts/os_mutants.py --check
	python3 scripts/run_os.py --on ref
	python3 scripts/run_os.py --on ref --init smoke
	$(MAKE) --no-print-directory BUILD=$(BUILD)/os IVEXTRA="$(OS_IVEXTRA)" sim-soc-iverilog
	python3 scripts/run_os.py --on iverilog --init smoke
	python3 scripts/os_fs_test.py --cuts $(Q_FS_CUTS) --quick-cuts $(Q_FS_QUICK_CUTS)
	python3 scripts/os_session.py
	python3 scripts/os_session.py --on verilator --only hello
	python3 scripts/racer_track.py
	python3 scripts/os_gfx.py --only $(Q_GFX)
	@# The SoC with GPU v2 (gpu/rtl/gpu2.v), for the sessions gpu2 and racer (ROADMAP G2c).
	$(MAKE) --no-print-directory BUILD=$(BUILD)/os2 VEXTRA="$(OS_VEXTRA)" GPU_RTL=gpu/rtl/gpu2.v sim-soc
	python3 scripts/os_gfx.py --on verilator --only $(Q_GFX)
	@# The racer driving itself on the RTL with gpu2.v, 12 pictures: it must end as on the model
	@# (the four GPUs, the 200 pictures and the table of docs/racer-bench.md are check-long's: racer-bench).
	python3 scripts/racer_bench.py --pictures 12 --only os2

# The browser test, as in check-long. Linux's boots are check-long's.
q-web: web-test

# rcc: its own tests and its bootstrap. Left to check-long: the
# operating system's sessions with its programs, on the model (cc-test)
# and on the RTL (cc-rtl).
q-cc: ref $(BUILD)/cc/rcc
	python3 scripts/cc_mutants.py --check
	python3 scripts/cc_test.py
	python3 scripts/cc_self_test.py
	python3 scripts/as_mutants.py --check
	python3 scripts/as_test.py
	python3 scripts/as_test.py --os --short

# Several pipelines: 1 and 2 cores on the testbench (a share of the
# random programs; a few on Icarus Verilog), the bare program on the SoC
# with 2, the operating system's kernel tests and short session on 2
# processors on the model and the RTL, and the parallel workload on 1 and
# 2, twice as fast less a margin. Left to check-long: 4 cores everywhere,
# the other random programs, the sessions at the shell on several
# processors.
q-mp: ref sim-soc
	$(MAKE) --no-print-directory MP_N="1 2" sim-mp sim-mp-iverilog
	python3 scripts/run_mp.py --sim verilator --harts 1,2 --random 0:10 $(MP_RUN)
	python3 scripts/run_mp.py --sim iverilog --same-as verilator --harts 1,2 --seeds 0:2 --random 0:2 $(MP_RUN)
	$(MAKE) --no-print-directory MPSOC_N=2 sim-mp-soc
	python3 scripts/run_mp_soc.py --sim verilator --harts 1,2
	$(MAKE) --no-print-directory BUILD=$(BUILD)/os VEXTRA="$(OS_VEXTRA)" MPSOC_N=2 sim-soc sim-mp-soc
	OS_HARTS=2 python3 scripts/run_os.py --on ref
	OS_HARTS=2 OS_INTERLEAVE=1 python3 scripts/run_os.py --on ref
	OS_HARTS=2 python3 scripts/run_os.py --on ref --init smoke
	OS_HARTS=2 python3 scripts/run_os.py --on verilator --max-cycles $(OS_MAX_CYCLES)
	OS_HARTS=2 python3 scripts/run_os.py --on verilator --init smoke
	python3 scripts/os_par.py --harts 1,2 --min-compute $(Q_PAR_MIN) --min-memory $(Q_PAR_MIN)
Q_PAR_MIN ?= 1.8

# The out-of-order core (docs/OOO.md) through q-core and q-smode.
q-ooo:
	$(OOO_MAKE) q-core
q-ooo-smode:
	$(OOO_MAKE) q-ooo-smode-run
# On Icarus Verilog this build runs two random paging programs only, and
# the TLB of two entries a third of the paging programs (the first quick
# gate took 21 minutes here with q-smode's list). Left to check-long
# beyond what q-smode leaves: the official and directed tests of this
# build on Icarus Verilog, the other paging programs with the small TLB.
QPSEEDS_TLB2 ?= 0:10
q-ooo-smode-run:
	$(SMODE_MAKE) SEEDS=$(QSEEDS) PSEEDS=$(QPSEEDS) isa directed-verilator random-verilator random-paging-verilator
	$(SMODE_MAKE) PSEEDS=0:2 random-paging-iverilog
	$(MAKE) --no-print-directory BUILD=$(BUILD)/smode_tlb2 SMODE=1 VEXTRA="-GSUPERVISOR=1 -GTLB_ENTRIES=2" PSEEDS=$(QPSEEDS_TLB2) \
		isa directed-verilator random-paging-verilator

# Its other builds: of the nine of check-long the one with the window of
# before, the one that acts on a branch at retirement, the memory that
# answers late and the second level, each with a share of the random
# programs. Left to check-long: ooo-rob64, ooo-mulp, ooo-nomdp,
# ooo-noload2, ooo-nost2, ooo-smode-memlat and the other seeds.
q-ooo-builds:
	$(OOO_MAKE) SEEDS=$(QSEEDS) PSEEDS=$(QPSEEDS) ooo-small ooo-late ooo-memlat ooo-l2

# The out-of-order core in the SoC: the C programs as in q-soc-test; the
# benchmarks against their budgets on the core as it is, with the SoC's
# memory and with memory after thirty cycles behind the second level (the
# injected bugs that only cost cycles are caught by budgets); and the
# operating system's kernel tests and short session; and the neural
# engine beside this core (q-npu-soc). Left to check-long: its demo on
# Icarus Verilog,
# the budgets of the other five builds (ooo-bench), the sessions at the
# shell and the pictures on this core (ooo-os).
q-ooo-soc:
	$(OOO_MAKE) q-soc-test q-ooo-bench os-verilator q-npu-soc
q-ooo-bench: sim-soc
	python3 scripts/bench.py --config ooo --label "out-of-order core, multiplier of three cycles"
	$(MAKE) --no-print-directory BUILD=$(BUILD)/soc_l2 VEXTRA="-DOOO_MEM_LAT=29 -DOOO_L2=1" sim-soc
	python3 scripts/bench.py --config ooo-l2 --sim-dir $(BUILD)/soc_l2/sim_soc --label "out-of-order core, multiplier of three cycles, memory answers after 30 cycles, the second level after 4"

# Two out-of-order cores: the programs of tests/mp and a share of the
# random ones on the testbench (a few on Icarus Verilog), the bare
# program on the SoC, the operating system's kernel tests and short
# session, the parallel workload on 1 and 2 (at least 1.8 times as fast
# in registers and 1.45 in memory; measured 2.00 and 1.54: ooo-mp-par's
# comment says why so close), random
# programs with a memory that answers after four
# cycles, and the second level the cores share (q-ooo-l2s). Left to
# check-long: 4 cores, the other random programs.
q-ooo-mp:
	$(OOO_MAKE) q-ooo-mp-run
q-ooo-mp-run: ref sim-soc
	$(MAKE) --no-print-directory MP_N="1 2" sim-mp $(BUILD)/mp/sim2_iverilog/tb.vvp
	python3 scripts/run_mp.py --sim verilator --harts 1,2 --random 0:10 --ooo
	python3 scripts/run_mp.py --sim iverilog --same-as verilator --harts 2 --seeds 0:1 --random 0:1 --ooo
	$(MAKE) --no-print-directory MPSOC_N=2 sim-mp-soc
	python3 scripts/run_mp_soc.py --sim verilator --harts 1,2
	$(MAKE) --no-print-directory BUILD=$(BUILD)/os VEXTRA="$(OS_VEXTRA)" MPSOC_N=2 sim-soc sim-mp-soc
	OS_HARTS=2 python3 scripts/run_os.py --on verilator --max-cycles $(OS_MAX_CYCLES)
	OS_HARTS=2 python3 scripts/run_os.py --on verilator --init smoke
	python3 scripts/os_par.py --harts 1,2 --min-compute $(Q_PAR_MIN) --min-memory $(OOO_PAR_MIN_M2)
	$(MAKE) --no-print-directory BUILD=$(BUILD)/mp_lat3 VEXTRA="-DOOO_MEM_LAT=3" $(BUILD)/mp_lat3/mp/sim2/Vtb_mp ref
	BUILD=$(BUILD)/mp_lat3 python3 scripts/run_mp.py --sim verilator --harts 2 --random-only --random 0:20 --ooo
	$(MAKE) --no-print-directory q-ooo-l2s

lint: $(OOO_CSR) $(PE_GEN)/rv32_ecore.v
	verilator --lint-only -Wall --top-module rv32_core $(RTL)
	verilator --lint-only -Wall -GRVC=0 --top-module rv32_core $(RTL)
	verilator --lint-only -Wall -GBPRED=0 --top-module rv32_core $(RTL)
	verilator --lint-only -Wall -GMUL_FAST=0 --top-module rv32_core $(RTL)
	verilator --lint-only -Wall -GMUL_FAST=0 -GMUL_BITS=1 --top-module rv32_core $(RTL)
	verilator --lint-only -Wall -GSUPERVISOR=1 --top-module rv32_core $(RTL)
	verilator --lint-only -Wall -GSUPERVISOR=1 -GRVC=0 -GMUL_FAST=0 --top-module rv32_core $(RTL)
	@# The out-of-order core (rtl_ooo/), with the rest of rtl/ as it uses it.
	verilator --lint-only -Wall --top-module rv32_core $(OOO_RTL)
	verilator --lint-only -Wall -GSUPERVISOR=1 --top-module rv32_core $(OOO_RTL)
	verilator --lint-only -Wall -GSUPERVISOR=1 -DOOO_L2=1 -DOOO_MEM_LAT=9 --top-module rv32_core $(OOO_RTL)
	verilator --lint-only -Wall -GRVC=0 -GBPRED=0 -GMUL_FAST=0 -DOOO_MULP=0 --top-module rv32_core $(OOO_RTL)
	verilator --lint-only -Wall -DOOO_MULP=1 --top-module rv32_core $(OOO_RTL)
	verilator --lint-only -Wall -DOOO_MDP=0 --top-module rv32_core $(OOO_RTL)
	verilator --lint-only -Wall -DOOO_LD2=0 --top-module rv32_core $(OOO_RTL)
	verilator --lint-only -Wall -DOOO_LD2=0 -DOOO_MDP=0 -GSUPERVISOR=1 --top-module rv32_core $(OOO_RTL)
	verilator --lint-only -Wall -DOOO_ST2=0 --top-module rv32_core $(OOO_RTL)
	verilator --lint-only -Wall -DOOO_ST2=0 -DOOO_SB=0 -GSUPERVISOR=1 --top-module rv32_core $(OOO_RTL)
	@# The bus of several cores (docs/MP.md).
	verilator --lint-only -Wall -GN=1 --top-module mp_bus $(MP_DIR)/mp_bus.v
	verilator --lint-only -Wall -GN=2 --top-module mp_bus $(MP_DIR)/mp_bus.v
	verilator --lint-only -Wall -GN=4 --top-module mp_bus $(MP_DIR)/mp_bus.v
	@# The SoC with several cores (docs/MP.md).
	verilator --lint-only -Wall -DSOC_MP=2 -GPMP_ENTRIES=4 -GMUL_FAST=1 -GSUPERVISOR=1 -GDISK=1 --top-module rv32_soc $(MPSOC_RTL) $(SOC)
	verilator --lint-only -Wall -DSOC_MP=4 -DSOC_GPU -GPMP_ENTRIES=4 -GMUL_FAST=1 -GVIDEO=1 -GSUPERVISOR=1 -GDISK=1 --top-module rv32_soc $(MPSOC_RTL) $(SOC) $(GPU_RTL)
	@# Several out-of-order cores in the SoC, and with the second level
	@# they share (docs/OOO.md, "A second level the cores share").
	verilator --lint-only -Wall -DSOC_MP=2 -GPMP_ENTRIES=4 -GMUL_FAST=1 -GSUPERVISOR=1 -GDISK=1 --top-module rv32_soc $(MPSOC_OOO_RTL) $(SOC)
	verilator --lint-only -Wall -DSOC_MP=2 -DOOO_MEM_LAT=9 -DOOO_L2S=4 -GPMP_ENTRIES=4 -GMUL_FAST=1 -GSUPERVISOR=1 -GDISK=1 --top-module rv32_soc $(MPSOC_OOO_RTL) $(SOC)
	verilator --lint-only -Wall -DSOC_MP=4 -DOOO_MEM_LAT=29 -DOOO_L2S=13 -GPMP_ENTRIES=4 -GMUL_FAST=1 -GSUPERVISOR=1 -GDISK=1 --top-module rv32_soc $(MPSOC_OOO_RTL) $(SOC)
	@# Out-of-order cores and pipelines in one SoC (docs/MP.md, "Fast cores
	@# and small cores").
	verilator --lint-only -Wall -DSOC_MP=2 -DMP_BIG=1 -GPMP_ENTRIES=4 -GMUL_FAST=1 -GSUPERVISOR=1 -GDISK=1 --top-module rv32_soc $(MPSOC_OOO_RTL) $(PE_RTL) $(SOC)
	verilator --lint-only -Wall -DSOC_MP=4 -DMP_BIG=2 -GPMP_ENTRIES=4 -GMUL_FAST=1 -GSUPERVISOR=1 -GDISK=1 --top-module rv32_soc $(MPSOC_OOO_RTL) $(PE_RTL) $(SOC)
	verilator --lint-only -Wall -DSOC_MP=4 -DMP_BIG=4 -GPMP_ENTRIES=4 -GMUL_FAST=1 -GSUPERVISOR=1 -GDISK=1 --top-module rv32_soc $(MPSOC_OOO_RTL) $(PE_RTL) $(SOC)
	@# The SoC, with the core in its default configuration. (The core is
	@# not lint-clean yet with PMP_ENTRIES=0 or MUL_FAST=0: unused signals.)
	verilator --lint-only -Wall -GPMP_ENTRIES=4 -GMUL_FAST=1 --top-module rv32_soc $(RTL) $(SOC)
	@# The SoC with the neural engine: alone, with the GPU, with several cores.
	verilator --lint-only -Wall -DSOC_NPU -GPMP_ENTRIES=4 -GMUL_FAST=1 --top-module rv32_soc $(RTL) $(SOC) $(NPU_RTL)
	verilator --lint-only -Wall -DSOC_NPU -DSOC_GPU -GPMP_ENTRIES=4 -GMUL_FAST=1 -GVIDEO=1 -GSUPERVISOR=1 -GDISK=1 --top-module rv32_soc $(RTL) $(SOC) $(GPU_RTL) $(NPU_RTL)
	verilator --lint-only -Wall -DSOC_MP=4 -DSOC_NPU -DSOC_GPU -GPMP_ENTRIES=4 -GMUL_FAST=1 -GVIDEO=1 -GSUPERVISOR=1 -GDISK=1 --top-module rv32_soc $(MPSOC_RTL) $(SOC) $(GPU_RTL) $(NPU_RTL)
	@# The neural engine alone at three sizes, and with the core (npu/).
	verilator --lint-only -Wall --top-module npu npu/npu.v
	verilator --lint-only -Wall -GN=4 --top-module npu npu/npu.v
	verilator --lint-only -Wall -GN=16 --top-module npu npu/npu.v
	verilator --lint-only -Wall -GPMP_ENTRIES=4 --top-module npu_soc $(RTL) soc/soc_ram.v soc/soc_uart.v npu/npu.v npu/npu_soc.v
	@# The SoC the operating system runs on.
	verilator --lint-only -Wall -GPMP_ENTRIES=4 -GMUL_FAST=1 -GSUPERVISOR=1 --top-module rv32_soc $(RTL) $(SOC)
	@# The SoC with the boot ROM, and the board's top level (same remark).
	verilator --lint-only -Wall -GPMP_ENTRIES=4 -GMUL_FAST=1 -GBOOT_ROM=1 --top-module rv32_soc $(RTL) $(SOC)
	verilator --lint-only -Wall -GPMP_ENTRIES=4 -GMUL_FAST=1 --top-module tn9k_top $(FPGA_TOP) $(RTL) $(SOC)
	verilator --lint-only -Wall --top-module tn9k_blinky fpga/tangnano9k/tn9k_blinky.v
	@# The fallback designs.
	verilator --lint-only -Wall -Wno-DECLFILENAME -GPMP_ENTRIES=4 -GMUL_FAST=1 --top-module tn9k_banks fpga/tangnano9k/tn9k_fallbacks.v $(FPGA_TOP) $(RTL) $(SOC)
	verilator --lint-only -Wall -Wno-DECLFILENAME -GPMP_ENTRIES=4 -GMUL_FAST=1 --top-module tn9k_lut fpga/tangnano9k/tn9k_fallbacks.v $(FPGA_TOP) $(RTL) $(SOC)
	verilator --lint-only -Wall -Wno-DECLFILENAME -GPMP_ENTRIES=4 -GMUL_FAST=1 --top-module tn9k_slow fpga/tangnano9k/tn9k_fallbacks.v $(FPGA_TOP) $(RTL) $(SOC)
	@# The SoC with the video device, and the board's top level with HDMI
	@# (its Gowin cells come from this project's simulation models).
	verilator --lint-only -Wall -GPMP_ENTRIES=4 -GMUL_FAST=1 -GVIDEO=1 --top-module rv32_soc $(RTL) $(SOC)
	verilator --lint-only -Wall -GPMP_ENTRIES=4 -GMUL_FAST=1 -DVIDEO_LINT --top-module tn9k_video_top $(FPGA_VIDEO) tb/gowin_video_sim.v $(RTL) $(SOC)
	@# The GPU (roadmap G1) alone, and the SoC with it; and that nothing of
	@# it is left in the SoC's sources when SOC_GPU is not defined.
	verilator --lint-only -Wall --top-module gpu $(GPU_RTL)
	@# GPU v2 (ROADMAP G2a): a second file, which must stay gpu.v with things added.
	verilator --lint-only -Wall --top-module gpu gpu/rtl/gpu2.v
	verilator --lint-only -Wall -DGPU2_NO_TEX_CACHE --top-module gpu gpu/rtl/gpu2.v
	@# Several rasterisers (ROADMAP G2b): gpu_mc.v has the module gpu, gpu2.v with GPU_MC is one core.
	verilator --lint-only -Wall -DGPU_MC -DGPU_CORES=1 --top-module gpu gpu/rtl/gpu2.v gpu/rtl/gpu_mc.v
	verilator --lint-only -Wall -DGPU_MC -DGPU_CORES=2 --top-module gpu gpu/rtl/gpu2.v gpu/rtl/gpu_mc.v
	verilator --lint-only -Wall -DGPU_MC -DGPU_CORES=4 --top-module gpu gpu/rtl/gpu2.v gpu/rtl/gpu_mc.v
	python3 scripts/gpu2_same.py
	verilator --lint-only -Wall -DSOC_GPU -GPMP_ENTRIES=4 -GMUL_FAST=1 -GVIDEO=1 --top-module rv32_soc $(RTL) $(SOC) $(GPU_RTL)
	verilator --lint-only -Wall -DSOC_GPU -GPMP_ENTRIES=4 -GMUL_FAST=1 -GVIDEO=1 -GSUPERVISOR=1 -GDISK=1 --top-module rv32_soc $(RTL) $(SOC) $(GPU_RTL)
	python3 scripts/soc_gpu_inert.py

sim: $(BUILD)/sim/Vtb_top
$(BUILD)/sim/Vtb_top: $(RTL) $(TB) tb/sim_main.cpp
	@mkdir -p $(BUILD)/sim
	@# Verilate and compile as two steps: Verilator 5.020's own --build
	@# sometimes aborts with "attempted to destroy locked Thread Pool".
	verilator --cc --exe -O2 $(VFLAGS) -Mdir $(BUILD)/sim -o Vtb_top \
		$(TB) $(RTL) $(abspath tb/sim_main.cpp) > $(BUILD)/sim/verilate.log 2>&1 || (cat $(BUILD)/sim/verilate.log; exit 1)
	$(MAKE) -s -C $(BUILD)/sim -f Vtb_top.mk -j $(NPROC) > $(BUILD)/sim/compile.log 2>&1 || (cat $(BUILD)/sim/compile.log; exit 1)

sim-iverilog: $(BUILD)/sim_iverilog/tb.vvp
$(BUILD)/sim_iverilog/tb.vvp: $(RTL) $(TB) tb/tb_iverilog.v
	@mkdir -p $(BUILD)/sim_iverilog
	iverilog -g2005 -Wall -s tb_iverilog $(IVTOP) -o $@ tb/tb_iverilog.v $(TB) $(RTL)

sim-soc: $(BUILD)/sim_soc/Vtb_soc
$(BUILD)/sim_soc/Vtb_soc: $(RTL) $(SOC) $(GPU_RTL) $(NPU_RTL) tb/tb_soc.v tb/video_capture.v tb/sim_soc.cpp
	@mkdir -p $(BUILD)/sim_soc
	verilator --cc --exe -O2 -Wall -Wno-fatal -DSOC_GPU -DSOC_NPU --top-module tb_soc $(VEXTRA) -Mdir $(BUILD)/sim_soc -o Vtb_soc \
		tb/tb_soc.v tb/video_capture.v $(SOC) $(GPU_RTL) $(NPU_RTL) $(RTL) $(abspath tb/sim_soc.cpp) > $(BUILD)/sim_soc/verilate.log 2>&1 || (cat $(BUILD)/sim_soc/verilate.log; exit 1)
	$(MAKE) -s -C $(BUILD)/sim_soc -f Vtb_soc.mk -j $(NPROC) > $(BUILD)/sim_soc/compile.log 2>&1 || (cat $(BUILD)/sim_soc/compile.log; exit 1)

sim-soc-iverilog: $(BUILD)/sim_soc_iverilog/tb.vvp
$(BUILD)/sim_soc_iverilog/tb.vvp: $(RTL) $(SOC) $(GPU_RTL) $(NPU_RTL) tb/tb_soc.v tb/video_capture.v tb/tb_soc_iverilog.v
	@mkdir -p $(BUILD)/sim_soc_iverilog
	iverilog -g2005 -Wall -DSOC_GPU -DSOC_NPU -s tb_soc_iverilog $(IVEXTRA) -o $@ tb/tb_soc_iverilog.v tb/tb_soc.v tb/video_capture.v $(SOC) $(GPU_RTL) $(NPU_RTL) $(RTL)

soc-test hello: sim-soc sim-soc-iverilog
	python3 scripts/run_soc.py hello --sim verilator
	python3 scripts/run_soc.py hello --sim iverilog
	python3 scripts/run_soc.py echo --sim verilator
	python3 scripts/run_soc.py echo --sim iverilog
	@# The same programs compiled to compressed code.
	python3 scripts/run_soc.py hello --march rv32imac --sim verilator
	python3 scripts/run_soc.py hello --march rv32imac --sim iverilog
	python3 scripts/run_soc.py echo --march rv32imac --sim verilator
	python3 scripts/run_soc.py echo --march rv32imac --sim iverilog
	@# The library's string functions against byte loops (sw/strtest).
	python3 scripts/run_soc.py strtest --sim verilator
	python3 scripts/run_soc.py strtest --march rv32imac --sim verilator
	python3 scripts/run_soc.py strtest --sim iverilog
	@# All of RAM above the program, word by word and byte by byte (sw/memtest).
	python3 scripts/run_soc.py memtest --sim verilator
	python3 scripts/run_soc.py memtest --march rv32imac --sim verilator

# The operating system. Its SoC is the testbench's with supervisor mode,
# PMP (the firmware closes its own memory with it) and 4 MiB of RAM, in a
# build directory of its own. The whole kernel test suite runs on the
# reference model and on Verilator; Icarus, about a hundred times slower,
# runs a short session (os/user/smoke.c) that forks, execs, pipes, kills
# and reads the console.
OS_VEXTRA  = -GSUPERVISOR=1 -GPMP_ENTRIES=4 -GRAM_WORDS=1048576 -GRAM_AW=20
OS_IVEXTRA = -Ptb_soc_iverilog.SUPERVISOR=1 -Ptb_soc_iverilog.PMP_ENTRIES=4 -Ptb_soc_iverilog.RAM_WORDS=1048576 -Ptb_soc_iverilog.RAM_AW=20
OS_MAX_CYCLES ?= 400000000
# The filesystem (scripts/os_fs_test.py): reboot, stress and power loss, on
# a disk that the model and the testbench provide (-GDISK=1 is not needed:
# tb_soc always has one, empty without +disk). On the RTL with fewer cuts.
OS_FS_RTL_CUTS ?= 12
# Where Linux's boot time goes (ROADMAP L2, scripts/linux_boottime.py): the
# model's trace read through a pipe, the instructions to the first prompt by
# phase, function, console line and kernel initcall; checked (--check) that
# the phases are found and add up. Not in the gate (about 3 minutes).
linux-boottime:
	python3 scripts/linux_boottime.py --check

# Linux in the browser (ROADMAP W2, scripts/web_linux_test.py; in make
# check-long, after linux-boot, which has built the image):
# build/web/linux.html booted in headless Chromium, linux/tests/web.txt typed,
# its console from /init on equal to the model's on the command line.
# Then the same for build/web/linux4.html (ROADMAP W3, part 5): the model
# with four harts booting the system of linux-smp, reached by its link,
# linux/tests/web4.txt typed; nproc says 4, the boot's progress was shown,
# and the wait to the first prompt is under three minutes.
web-linux-test: ref
	python3 scripts/web_linux_test.py
	python3 scripts/web_linux_test.py --harts 4

# Linux (ROADMAP L1, linux/, docs/LINUX.md): OpenSBI 1.5.1, Linux 6.12,
# musl 1.2.5 and BusyBox 1.36.1 fetched at fixed commits into
# build/linux/src (the first run needs the network) and built with LLVM
# (scripts/linux_build.py); linux-boot boots them on the reference model
# and on the RTL (32 MiB of RAM) and types linux/tests/session.txt at
# BusyBox's shell; both must print linux/tests/session.expected.
linux:
	python3 scripts/linux_build.py

linux-boot:
	python3 scripts/linux_boot.py

# Linux on four harts (ROADMAP X10, docs/LINUX.md "Several harts"): the
# system built for four (OpenSBI starting every hart, an msip and an
# mtimecmp each) on the model and on four pipelines, the session
# linux/tests/smp.txt against smp.expected, 4 CPUs brought up, and the
# workload's four jobs at once at least 2.5 times as fast as one after
# another on the RTL (measured 3.48, and 3.33 on the image with the legacy
# ptys; in simulated time, so the same every
# run). In make check-long. linux-smp-ooo is the same on four out-of-order
# cores: most of an hour of simulation, so run by hand and not in either gate
# (passed in the fifty-first run: 173,663,144 cycles, 3.25, on the image
# with the legacy ptys; not run again since).
linux-smp:
	python3 scripts/linux_boot.py --harts 4 --min-speedup 2.5

linux-smp-ooo:
	python3 scripts/linux_boot.py --harts 4 --on ooo --min-speedup 2.5

# The reference model in a web page (ROADMAP S6, web/): build/web/index.html,
# one self-contained file that boots the operating system with a terminal and
# the framebuffer, and (ROADMAP W2) build/web/linux.html, the same page and
# model booting Linux (which fetches and builds Linux as `make linux` does).
# Needs Emscripten (scripts/setup.sh).
web: $(BUILD)/cc/rcc
	python3 scripts/web_build.py --linux

# In the gate: the page in headless Chromium boots the system and runs
# tests/web_session.txt; its console must equal the reference model's on the
# command line and the RTL's, its pictures the model's (scripts/web_test.py).
# Then the page's buttons (ROADMAP W3): clicked by the browser, console and
# pictures against the model typed what they must type (tests/web_game.txt,
# tests/web_pictures.txt).
web-test: ref os-verilator $(BUILD)/cc/rcc
	@# The page's machine has GPU v2 (ROADMAP G2c): the RTL its console is compared with has gpu/rtl/gpu2.v.
	$(MAKE) --no-print-directory BUILD=$(BUILD)/os2 VEXTRA="$(OS_VEXTRA)" GPU_RTL=gpu/rtl/gpu2.v sim-soc
	python3 scripts/web_test.py

os-check: ref os-verilator
	python3 scripts/os_mutants.py --check
	python3 scripts/run_os.py --on ref
	python3 scripts/run_os.py --on ref --init smoke
	$(MAKE) --no-print-directory BUILD=$(BUILD)/os IVEXTRA="$(OS_IVEXTRA)" sim-soc-iverilog
	python3 scripts/run_os.py --on iverilog --init smoke
	python3 scripts/os_fs_test.py
	python3 scripts/os_fs_test.py --on verilator --cuts $(OS_FS_RTL_CUTS) --quick-cuts 6
	$(MAKE) --no-print-directory os-test
	$(MAKE) --no-print-directory gfx-test
	$(MAKE) --no-print-directory lua-test

# Sessions at the shell (scripts/os_session.py, os/tests/sessions): the
# system boots with init, a shell and the programs of os/bin on its disk,
# lines are typed at it, and everything the console shows is compared; the
# editor's screens too. On the reference model and on the RTL (Verilator);
# Icarus runs the shortest one.
os-test: ref fp-host malloc-host
	$(MAKE) --no-print-directory BUILD=$(BUILD)/os VEXTRA="$(OS_VEXTRA)" sim-soc
	$(MAKE) --no-print-directory BUILD=$(BUILD)/os IVEXTRA="$(OS_IVEXTRA)" sim-soc-iverilog
	python3 scripts/os_session.py
	python3 scripts/os_session.py --on verilator
	python3 scripts/os_session.py --on iverilog --only hello

# Roadmap S5 (scripts/os_gfx.py, os/tests/gfx): the console drawn on the
# framebuffer and the video device in a program's address space. Sessions
# as in os-test, and each time the system says "this picture is complete"
# the picture is compared with a stored one: the reference model's
# framebuffer and palette, and what a monitor sees on the RTL's video
# signals in the next whole frame.
gfx-test: ref
	$(MAKE) --no-print-directory BUILD=$(BUILD)/os VEXTRA="$(OS_VEXTRA)" sim-soc
	@# The same SoC with GPU v2 (gpu/rtl/gpu2.v), for the sessions with a file NAME.gpu2 (ROADMAP G2c).
	$(MAKE) --no-print-directory BUILD=$(BUILD)/os2 VEXTRA="$(OS_VEXTRA)" GPU_RTL=gpu/rtl/gpu2.v sim-soc
	@# The racer's circuit: the table in os/bin/racer3d.c is one a road can be laid on (ROADMAP G2c).
	python3 scripts/racer_track.py
	python3 scripts/os_gfx.py
	python3 scripts/os_gfx.py --on verilator
	python3 scripts/os_gfx.py --docs --check

# Roadmap G1 (scripts/gpu_test.py, docs/GPU.md): the GPU alone, in a
# testbench that is its memory and its framebuffer, against its reference
# model in C: directed scenes and random command lists, with and without
# wait states on its memory bus, every framebuffer and depth buffer equal;
# and the model against expectations computed in Python. gpu-mutants (not
# in the gate, about ten minutes): every bug in tests/gpu_mutants.txt must
# make a case differ.
#
# GPU v2 (ROADMAP G2a, step 1), the same with --v2: gpu/rtl/gpu2.v and
# the model with v2, G1's scenes on that file, scenes and random lists
# with TRI_VERTS, and the 26 words of every set-up equal to the model's.
# gpu2-mutants (not in the gate, about a quarter of an hour):
# tests/gpu2_mutants.txt and tests/gpu_mutants.txt on gpu2.v.
# Step 3, the texture cache: the testbench counts the requests for texture
# words and writes memory between lists (the scene texcache); the same
# cases once more on gpu2.v built without the cache.
# Several rasterisers (ROADMAP G2b; docs/GPU.md, "GPU v2, several cores on
# tiles"): the same cases with --cores 1, 2 and 4 (gpu2.v as that many of
# gpu_mc.v's cores), 2 on Icarus too. gpu-mc-mutants (not in the gate):
# tests/gpu_mc_mutants.txt.
gpu-test: gpu-verts-test gpu-persp-test
	python3 scripts/gpu_test.py --docs --check
	python3 scripts/gpu_test.py --sim iverilog --random 4
	python3 scripts/gpu_test.py --mutants --check
	python3 scripts/gpu_test.py --v2 --random 12
	python3 scripts/gpu_test.py --v2 --sim iverilog --random 2
	python3 scripts/gpu_test.py --v2 --no-texcache --random 4
	python3 scripts/gpu_test.py --v2 --cores 1 --random 6
	python3 scripts/gpu_test.py --v2 --cores 2 --random 12
	python3 scripts/gpu_test.py --v2 --cores 4 --random 12
	python3 scripts/gpu_test.py --v2 --cores 2 --sim iverilog --random 1
	@# Every injected bug still names a line that is there once (the runs themselves are gpu-mutants, gpu2-mutants, gpu-mc-mutants).
	python3 scripts/gpu_test.py --mutants --check
	python3 scripts/gpu_test.py --v2 --mutants --check
	python3 scripts/gpu_test.py --v2 --cores 4 --mutants --check
	python3 scripts/gpu_test.py --v2 --mutants --check

# GPU v2 (ROADMAP G2a, step 1): the model's triangle setup (the command
# TRI_VERTS, there only with gpu_model.v2) against the driver's gpu_tri on
# 20,000 random triangles: the same framebuffer, depth buffer, COUNT and
# CTRL; and the command an error without v2 (gpu/model/gpu_verts_test.c).
gpu-verts-test:
	@mkdir -p $(BUILD)/gpu
	$(CC) -std=c99 -O2 -Wall -Wextra -Werror -o $(BUILD)/gpu/gpu_verts_test gpu/model/gpu_verts_test.c gpu/model/gpu_model.c
	$(BUILD)/gpu/gpu_verts_test 20000 1
	$(BUILD)/gpu/gpu_verts_test 20000 2

# GPU v2, step 2, the model alone (TRI_PERSP, there with
# gpu_model.v2 = 2, as gpu/rtl/gpu2.v has it): with q = 1 it must
# draw what TRI_VERTS draws, and with a w at each corner every textured
# pixel must show the exact perspective-correct texel, which the affine
# TRI_VERTS must miss often (gpu/model/gpu_persp_test.c).
gpu-persp-test:
	@mkdir -p $(BUILD)/gpu
	$(CC) -std=c99 -O2 -Wall -Wextra -Werror -o $(BUILD)/gpu/gpu_persp_test gpu/model/gpu_persp_test.c gpu/model/gpu_model.c -lm
	$(BUILD)/gpu/gpu_persp_test 2000 1
	$(BUILD)/gpu/gpu_persp_test 2000 2

gpu-mutants:
	python3 scripts/gpu_test.py --mutants

gpu2-mutants:
	python3 scripts/gpu_test.py --v2 --mutants --random 6

# Several rasterisers (ROADMAP G2b): tests/gpu_mc_mutants.txt, with four
# cores and with two (not in the gate, about ten minutes).
gpu-mc-mutants:
	python3 scripts/gpu_test.py --v2 --cores 4 --mutants --random 6
	python3 scripts/gpu_test.py --v2 --cores 2 --mutants --random 6 --match '^(?!mc_slot_order$$)'

# The neural engine (npu/, docs/NPU.md). Its unit tests on both simulators
# against the reference model in scripts/npu_test.py (and numpy), every
# injected bug of tests/npu_mutants.txt caught, and the demo: the pipeline
# core with the engine (npu/npu_soc.v) reads 64 digits both ways.
npu-test:
	python3 scripts/npu_test.py --random 20
	python3 scripts/npu_test.py --n 4 --sim iverilog --random 6
	python3 scripts/npu_test.py --mutants
	python3 scripts/npu_demo.py --sim verilator

# The engine in the SoC (roadmap X14): sw/nputest (its registers, its
# copies beside the processor and the GPU, its bus errors, its writes
# against the processor's reads and reservations) and the demo, on the
# simulation SoC on both simulators and on the reference model, whose
# device is written from docs/NPU.md. With OOO=1 the out-of-order core reads what the engine
# wrote to RAM past its caches.
# q-npu-soc is the quick gate's share, and what judges the injected bugs
# whose names begin with socnpu_ (scripts/run_mutants.py). Left to
# check-long: the demo on Icarus Verilog (a quarter of an hour on the
# pipeline, more than half an hour on the out-of-order core).
npu-soc-test: q-npu-soc
	python3 scripts/npu_demo.py --on soc --sim iverilog
q-npu-soc: ref sim-soc sim-soc-iverilog
	python3 scripts/run_soc.py nputest --march rv32imac --sim ref
	python3 scripts/run_soc.py nputest --march rv32imac --sim verilator
	python3 scripts/run_soc.py nputest --march rv32imac --sim iverilog
	python3 scripts/npu_demo.py --on ref
	python3 scripts/npu_demo.py --on soc --sim verilator

npu-mutants:
	python3 scripts/npu_test.py --mutants

npu-demo:
	python3 scripts/npu_demo.py --sim both

# Draws the digits, learns the network and writes sw/npudemo/net.h and
# expected.txt (with this machine's fonts; the results are committed).
npu-train:
	python3 scripts/npu_train.py

# Not a check: yosys cell counts for the engine alone (generic 4-input LUTs,
# no DSP blocks; its three memories kept as memories).
npu-synth-stat:
	yosys -q -p "read_verilog npu/npu.v; hierarchy -top npu; proc; flatten; opt; memory -nomap; opt -full; techmap; opt; abc -lut 4; opt_clean; tee -o build/npu/synth-stat.txt stat"
	@grep -E "Number of cells|lut|DFF|mem_v2" build/npu/synth-stat.txt

# The GPU in the SoC (scripts/gpu_soc_test.py): sw/gputest draws with it
# beside the processor; its output and its pictures, from the RTL's video
# signals, must be the reference model's.
gpu-soc-test: ref sim-soc
	$(MAKE) --no-print-directory BUILD=$(BUILD)/os VEXTRA="$(OS_VEXTRA)" sim-soc
	python3 scripts/gpu_soc_test.py
	python3 scripts/gpu_bench.py --docs --check
	python3 scripts/gpu_demo.py --docs --check
	$(MAKE) --no-print-directory BUILD=$(BUILD)/os2 VEXTRA="$(OS_VEXTRA)" GPU_RTL=gpu/rtl/gpu2.v sim-soc
	python3 scripts/gpu_bench.py --v2
	python3 scripts/gpu_bench.py --persp --docs --check
	$(MAKE) --no-print-directory BUILD=$(BUILD)/os2n VEXTRA="$(OS_VEXTRA) -DGPU2_NO_TEX_CACHE" GPU_RTL=gpu/rtl/gpu2.v sim-soc
	python3 scripts/gpu_bench.py --texcache
	$(MAKE) --no-print-directory BUILD=$(BUILD)/os2c1 VEXTRA="$(OS_VEXTRA) -DGPU_MC -DGPU_CORES=1" GPU_RTL="gpu/rtl/gpu2.v gpu/rtl/gpu_mc.v" sim-soc
	$(MAKE) --no-print-directory BUILD=$(BUILD)/os2c2 VEXTRA="$(OS_VEXTRA) -DGPU_MC -DGPU_CORES=2" GPU_RTL="gpu/rtl/gpu2.v gpu/rtl/gpu_mc.v" sim-soc
	$(MAKE) --no-print-directory BUILD=$(BUILD)/os2c4 VEXTRA="$(OS_VEXTRA) -DGPU_MC -DGPU_CORES=4" GPU_RTL="gpu/rtl/gpu2.v gpu/rtl/gpu_mc.v" sim-soc
	python3 scripts/gpu_bench.py --cores

# The racer on the RTL (ROADMAP G2c, step 5; scripts/racer_bench.py):
# racer3d --demo on the SoC with GPU v2 and with 1, 2 and 4 rasterisers:
# clock cycles a picture, the GPU's share of them, and that the game ends
# as on the reference model on each. docs/racer-bench.md must be what
# this measures. RACER_BENCH: the script's switches (the quick gate asks
# for fewer pictures and no table).
RACER_BENCH ?= --docs --check
racer-bench: ref
	$(MAKE) --no-print-directory BUILD=$(BUILD)/os2 VEXTRA="$(OS_VEXTRA)" GPU_RTL=gpu/rtl/gpu2.v sim-soc
	$(MAKE) --no-print-directory BUILD=$(BUILD)/os2c1 VEXTRA="$(OS_VEXTRA) -DGPU_MC -DGPU_CORES=1" GPU_RTL="gpu/rtl/gpu2.v gpu/rtl/gpu_mc.v" sim-soc
	$(MAKE) --no-print-directory BUILD=$(BUILD)/os2c2 VEXTRA="$(OS_VEXTRA) -DGPU_MC -DGPU_CORES=2" GPU_RTL="gpu/rtl/gpu2.v gpu/rtl/gpu_mc.v" sim-soc
	$(MAKE) --no-print-directory BUILD=$(BUILD)/os2c4 VEXTRA="$(OS_VEXTRA) -DGPU_MC -DGPU_CORES=4" GPU_RTL="gpu/rtl/gpu2.v gpu/rtl/gpu_mc.v" sim-soc
	python3 scripts/racer_bench.py $(RACER_BENCH)

# Not a check: yosys synth_gowin cell counts for the GPU alone, without
# place and route (so no clock frequency, and the counts are before packing).
gpu-synth-stat:
	@mkdir -p $(BUILD)/synth
	yosys -q -p "read_verilog $(GPU_RTL); synth_gowin -top gpu; tee -o $(BUILD)/synth/gpu_stat.txt stat" \
		> $(BUILD)/synth/gpu_yosys.log 2>&1 || (tail -20 $(BUILD)/synth/gpu_yosys.log; exit 1)
	@python3 scripts/synth_summary.py $(BUILD)/synth/gpu_stat.txt "the GPU alone (gpu/rtl/gpu.v)"
	yosys -q -p "read_verilog gpu/rtl/gpu2.v; synth_gowin -top gpu; tee -o $(BUILD)/synth/gpu2_stat.txt stat" \
		> $(BUILD)/synth/gpu2_yosys.log 2>&1 || (tail -20 $(BUILD)/synth/gpu2_yosys.log; exit 1)
	@python3 scripts/synth_summary.py $(BUILD)/synth/gpu2_stat.txt "GPU v2, with the triangle's set-up (gpu/rtl/gpu2.v)"
	yosys -q -p "read_verilog -DGPU2_NO_TEX_CACHE gpu/rtl/gpu2.v; synth_gowin -top gpu; tee -o $(BUILD)/synth/gpu2n_stat.txt stat" \
		> $(BUILD)/synth/gpu2n_yosys.log 2>&1 || (tail -20 $(BUILD)/synth/gpu2n_yosys.log; exit 1)
	@python3 scripts/synth_summary.py $(BUILD)/synth/gpu2n_stat.txt "GPU v2 without its texture cache (GPU2_NO_TEX_CACHE)"
	@# Several rasterisers (ROADMAP G2b): the dispatcher with its set-up units, the cores, the depth buffer's banks.
	@for n in 1 2 4; do \
		yosys -q -p "read_verilog -DGPU_MC -DGPU_CORES=$$n gpu/rtl/gpu2.v gpu/rtl/gpu_mc.v; synth_gowin -top gpu; tee -o $(BUILD)/synth/gpu_mc$${n}_stat.txt stat" \
			> $(BUILD)/synth/gpu_mc$${n}_yosys.log 2>&1 || { tail -20 $(BUILD)/synth/gpu_mc$${n}_yosys.log; exit 1; }; \
		python3 scripts/synth_summary.py $(BUILD)/synth/gpu_mc$${n}_stat.txt "GPU v2 with $$n rasterisers (gpu/rtl/gpu_mc.v, GPU_CORES=$$n)" || exit 1; \
	done

# The same scene by the GPU and by the processor alone, and the cycles each
# takes (scripts/gpu_bench.py, sw/gpubench); also the last step of
# gpu-soc-test.
gpu-bench: ref
	$(MAKE) --no-print-directory BUILD=$(BUILD)/os VEXTRA="$(OS_VEXTRA)" sim-soc
	python3 scripts/gpu_bench.py --docs --check
	$(MAKE) --no-print-directory BUILD=$(BUILD)/os2 VEXTRA="$(OS_VEXTRA)" GPU_RTL=gpu/rtl/gpu2.v sim-soc
	python3 scripts/gpu_bench.py --v2
	python3 scripts/gpu_bench.py --persp --docs --check
	$(MAKE) --no-print-directory BUILD=$(BUILD)/os2n VEXTRA="$(OS_VEXTRA) -DGPU2_NO_TEX_CACHE" GPU_RTL=gpu/rtl/gpu2.v sim-soc
	python3 scripts/gpu_bench.py --texcache
	$(MAKE) --no-print-directory BUILD=$(BUILD)/os2c1 VEXTRA="$(OS_VEXTRA) -DGPU_MC -DGPU_CORES=1" GPU_RTL="gpu/rtl/gpu2.v gpu/rtl/gpu_mc.v" sim-soc
	$(MAKE) --no-print-directory BUILD=$(BUILD)/os2c2 VEXTRA="$(OS_VEXTRA) -DGPU_MC -DGPU_CORES=2" GPU_RTL="gpu/rtl/gpu2.v gpu/rtl/gpu_mc.v" sim-soc
	$(MAKE) --no-print-directory BUILD=$(BUILD)/os2c4 VEXTRA="$(OS_VEXTRA) -DGPU_MC -DGPU_CORES=4" GPU_RTL="gpu/rtl/gpu2.v gpu/rtl/gpu_mc.v" sim-soc
	python3 scripts/gpu_bench.py --cores

# The demo's cube (sw/demo) by the GPU, by the processor from the same
# command list, and by the demo's own code (scripts/gpu_demo.py,
# sw/gpudemo); also a step of gpu-soc-test.
gpu-demo: ref
	$(MAKE) --no-print-directory BUILD=$(BUILD)/os VEXTRA="$(OS_VEXTRA)" sim-soc
	python3 scripts/gpu_demo.py --docs --check

# The game's rules compiled for the host (os/tests/lampshost.c): each rule
# on a small town, and the keys in os/tests/lamps_solution.txt (one line
# per level, found by that file's planner) must clear every level with the
# lamps it gives. scripts/os_gfx.py does this before its sessions too.
lamps-host:
	python3 scripts/os_gfx.py --host

# Roadmap S4 (scripts/os_lua_test.py): Lua, compiled from its unmodified
# source in third_party/lua against os/libc, runs the Lua team's own test
# suite inside the system, file by file, in the suite's portable mode: all
# 31 files on the reference model (a machine with 64 MiB), six short ones on
# the RTL as well; and sessions with Lua on the disk, one of which writes a
# program in the editor, saves it and runs it. lua-test-full runs
# testes/all.lua, the suite as its authors run it, in one go on the
# reference model: most of an hour, and not part of the gate.
lua-test: ref
	python3 scripts/os_lua_test.py
	$(MAKE) --no-print-directory lua-rtl

# The part of it on the RTL (scripts/run_mutants.py --lua uses it).
lua-rtl:
	$(MAKE) --no-print-directory BUILD=$(BUILD)/os VEXTRA="$(OS_VEXTRA)" sim-soc
	python3 scripts/os_lua_test.py --on verilator

lua-test-full: ref
	python3 scripts/os_lua_test.py --part all

# The C library's conversions between doubles and text (os/libc/float.c),
# compiled for the host and run against 4,500 results worked out by Python
# (scripts/gen_fptest.py); libtest runs a few hundred inside the system.
# os/libc/math.c the same way, against the host's own library, bit for bit.
FP_RENAME = -Dstrtod=rv_strtod -Datof=rv_atof -Dfabs=rv_fabs -Dfloor=rv_floor -Dceil=rv_ceil -Dtrunc=rv_trunc \
            -Dsqrt=rv_sqrt -Dmodf=rv_modf -Dfrexp=rv_frexp -Dldexp=rv_ldexp -Dfmod=rv_fmod \
            -Dexp=rv_exp -Dlog=rv_log -Dlog2=rv_log2 -Dlog10=rv_log10 -Dpow=rv_pow -Dsin=rv_sin -Dcos=rv_cos -Dtan=rv_tan \
            -Datan=rv_atan -Datan2=rv_atan2 -Dasin=rv_asin -Dacos=rv_acos -ffp-contract=off
fp-host:
	python3 scripts/gen_fptest.py --check
	python3 scripts/gen_mathtab.py --check
	python3 scripts/gen_fptest.py --full $(BUILD)/fphost/fptest_data.h
	$(CC) -std=c99 -O2 -Wall -Wextra -Werror -Dstrtod=rv_strtod -Datof=rv_atof -I$(BUILD)/fphost \
		-o $(BUILD)/fphost/fphost os/tests/fphost.c os/libc/float.c
	$(BUILD)/fphost/fphost
	@# math.c with this library's own math.h (the host's does not survive the renaming), float.c with the host's headers.
	$(CC) -std=c99 -O2 -Wall -Wextra -Werror -fno-builtin -Ios/libc/include $(FP_RENAME) -c os/libc/math.c -o $(BUILD)/fphost/math.o
	$(CC) -std=c99 -O2 -Wall -Wextra -Werror -Dstrtod=rv_strtod -Datof=rv_atof -c os/libc/float.c -o $(BUILD)/fphost/float.o
	$(CC) -std=c99 -O2 -Wall -Wextra -Werror -fno-builtin -o $(BUILD)/fphost/mathhost os/tests/mathhost.c \
		$(BUILD)/fphost/math.o $(BUILD)/fphost/float.o -lm
	$(BUILD)/fphost/mathhost

# The C library's allocator (os/libc/malloc.c) on the host, against a
# simulated sbrk: random work with every byte checked, its own rules
# checked as it goes, out of memory, 400,000 blocks alive at once.
MALLOC_RENAME = -Dmalloc=rv_malloc -Dfree=rv_free -Dcalloc=rv_calloc -Drealloc=rv_realloc -Dsbrk=fake_sbrk
malloc-host:
	@mkdir -p $(BUILD)/fphost
	$(CC) -std=c99 -O2 -Wall -Wextra -Werror -D_DEFAULT_SOURCE $(MALLOC_RENAME) -c os/libc/malloc.c -o $(BUILD)/fphost/malloc.o
	$(CC) -std=c99 -O2 -Wall -Wextra -Werror -o $(BUILD)/fphost/mallochost os/tests/mallochost.c $(BUILD)/fphost/malloc.o
	$(BUILD)/fphost/mallochost

# The part of it that scripts/run_mutants.py --os uses.
os-verilator:
	$(MAKE) --no-print-directory BUILD=$(BUILD)/os VEXTRA="$(OS_VEXTRA)" sim-soc
	python3 scripts/run_os.py --on verilator --max-cycles $(OS_MAX_CYCLES)
	python3 scripts/run_os.py --on verilator --init smoke

os-mutants: ref
	python3 scripts/os_mutants.py

# The video device seen from outside: frames recorded from the simulated
# video output, checked for timing and picture (scripts/run_video.py).
video-test: sim-soc
	$(MAKE) --no-print-directory BUILD=$(BUILD)/soc_small VEXTRA=-GVMODE=1 IVEXTRA=-Ptb_soc_iverilog.VMODE=1 sim-soc sim-soc-iverilog
	python3 scripts/run_video.py

# The showpiece (sw/demo) on the simulated SoC: every picture recorded from
# the video output and compared with the same program compiled for this
# computer (scripts/demo.py). 'demo' is the whole thing, several minutes, and
# rewrites docs/demo.gif; 'demo-quick' shows four pictures and is in check.
demo: sim-soc
	python3 scripts/demo.py

demo-quick: sim-soc
	python3 scripts/demo.py --quick
	python3 scripts/demo.py --quick --march rv32imac

# The SoC as it is built by default (iterative multiplier, no PMP), and with
# the single-cycle multiplier. Benchmark compiler flags: sw/dhrystone/build.txt.
bench: sim-soc
	python3 scripts/bench.py --config small --label "iterative multiplier, MUL_FAST=0"
	python3 scripts/bench.py --config small-c --march rv32imac --label "iterative multiplier, compressed code (rv32imac)"
	$(MAKE) --no-print-directory BUILD=$(BUILD)/soc_mulfast VEXTRA=-GMUL_FAST=1 sim-soc
	python3 scripts/bench.py --config fast --sim-dir $(BUILD)/soc_mulfast/sim_soc --label "single-cycle multiplier, MUL_FAST=1"
	python3 scripts/bench.py --config fast-c --sim-dir $(BUILD)/soc_mulfast/sim_soc --march rv32imac --label "single-cycle multiplier, compressed code (rv32imac)"

# Not a check: where the cycles of a program go. PROG=<name under sw/>.
PROG ?= dhrystone
profile: sim-soc
	python3 scripts/profile.py $(PROG)

ref: $(BUILD)/ref/rv32_ref
$(BUILD)/ref/rv32_ref: ref/rv32_ref.c gpu/model/gpu_model.c gpu/model/gpu_model.h
	@mkdir -p $(BUILD)/ref
	$(CC) -std=c99 -O2 -Wall -Wextra -Werror -o $@ ref/rv32_ref.c gpu/model/gpu_model.c

isa-ref: ref
	python3 scripts/run_isa_tests.py --sim ref

# Several harts, on the reference model only so far (ROADMAP.md, X5): the
# programs in tests/mp/ on 1, 2 and 4 harts, the harts taking turns and
# under twenty random interleavings, and the model told to repeat an order.
mp-ref: ref
	python3 scripts/run_mp.py --random 0:30

# Several cores (docs/MP.md): tb/tb_mp.v, 1, 2 and 4 pipelines behind
# rtl_mp/mp_bus.v, on both simulators; the same programs, every trace
# compared with the model's, which is told the order of its lines.
MP_DIR ?= rtl_mp
MP_SRC := tb/tb_mp.v $(MP_DIR)/mp_bus.v $(RTL)
# With OOO=1 the cores are out-of-order cores (docs/OOO.md, "Several of
# this core"): the testbench is told, and writes the order of what took
# effect for the model itself.
MP_DEF :=
MP_RUN :=
ifeq ($(OOO),1)
MP_DEF := -DTB_OOO
MP_RUN := --ooo
endif
MP_N   ?= 1 2 4
sim-mp: $(foreach n,$(MP_N),$(BUILD)/mp/sim$(n)/Vtb_mp)
$(BUILD)/mp/sim%/Vtb_mp: $(MP_SRC) tb/sim_mp.cpp
	@mkdir -p $(BUILD)/mp/sim$*
	verilator --cc --exe -O2 -Wall -Wno-fatal $(MP_DEF) $(VEXTRA) --top-module tb_mp -GNHARTS=$* -Mdir $(BUILD)/mp/sim$* -o Vtb_mp \
		$(MP_SRC) $(abspath tb/sim_mp.cpp) > $(BUILD)/mp/sim$*/verilate.log 2>&1 || (cat $(BUILD)/mp/sim$*/verilate.log; exit 1)
	$(MAKE) -s -C $(BUILD)/mp/sim$* -f Vtb_mp.mk -j $(NPROC) > $(BUILD)/mp/sim$*/compile.log 2>&1 || (cat $(BUILD)/mp/sim$*/compile.log; exit 1)
sim-mp-iverilog: $(foreach n,$(MP_N),$(BUILD)/mp/sim$(n)_iverilog/tb.vvp)
$(BUILD)/mp/sim%_iverilog/tb.vvp: $(MP_SRC) tb/tb_mp_iverilog.v
	@mkdir -p $(BUILD)/mp/sim$*_iverilog
	iverilog -g2005 -Wall $(MP_DEF) $(IVEXTRA) -s tb_mp_iverilog -Ptb_mp_iverilog.NHARTS=$* -o $@ tb/tb_mp_iverilog.v $(MP_SRC)
# The SoC with several cores (soc/rv32_soc.v with SOC_MP; docs/MP.md):
# tb/tb_soc.v as for one core, the pipeline always (the out-of-order core
# is alone).
MPSOC_N   ?= 2 4
MPSOC_RTL := $(MP_DIR)/mp_bus.v $(MP_DIR)/mp_cores.v $(MP_DIR)/mp_ram.v $(MP_DIR)/mp_timer.v $(RTL)
# The same with the out-of-order core whatever OOO is (for lint).
MPSOC_OOO_RTL := $(MP_DIR)/mp_bus.v $(MP_DIR)/mp_cores.v $(MP_DIR)/mp_ram.v $(MP_DIR)/mp_timer.v $(OOO_RTL)
MPSOC_SRC := tb/tb_soc.v tb/video_capture.v $(SOC) $(GPU_RTL) $(NPU_RTL) $(MPSOC_RTL)
sim-mp-soc: $(foreach n,$(MPSOC_N),$(BUILD)/mp/soc$(n)/Vtb_soc)
$(BUILD)/mp/soc%/Vtb_soc: $(MPSOC_SRC) tb/sim_soc.cpp
	@mkdir -p $(BUILD)/mp/soc$*
	verilator --cc --exe -O2 -Wall -Wno-fatal -DSOC_GPU -DSOC_NPU -DSOC_MP=$* --top-module tb_soc $(VEXTRA) -Mdir $(BUILD)/mp/soc$* -o Vtb_soc \
		$(MPSOC_SRC) $(abspath tb/sim_soc.cpp) > $(BUILD)/mp/soc$*/verilate.log 2>&1 || (cat $(BUILD)/mp/soc$*/verilate.log; exit 1)
	$(MAKE) -s -C $(BUILD)/mp/soc$* -f Vtb_soc.mk -j $(NPROC) > $(BUILD)/mp/soc$*/compile.log 2>&1 || (cat $(BUILD)/mp/soc$*/compile.log; exit 1)
sim-mp-soc-iverilog: $(BUILD)/mp/soc2_iverilog/tb.vvp
$(BUILD)/mp/soc%_iverilog/tb.vvp: $(MPSOC_SRC) tb/tb_soc_iverilog.v
	@mkdir -p $(BUILD)/mp/soc$*_iverilog
	iverilog -g2005 -Wall -DSOC_GPU -DSOC_NPU -DSOC_MP=$* -s tb_soc_iverilog -o $@ tb/tb_soc_iverilog.v $(MPSOC_SRC)
# The SoC with two kinds of core (roadmap X11; docs/MP.md, "Fast cores and
# small cores"): build/pe/soc<n>b<k>/Vtb_soc has n cores of which harts 0
# to k-1 are out-of-order cores and the rest pipelines, whatever OOO is.
# The pipeline is read under another module name, which the build gives a
# copy of it (scripts/pe_gen.py).
$(PE_GEN)/rv32_ecore.v: $(RTL_DIR)/rv32_core.v $(RTL_DIR)/rv32_csr.v scripts/pe_gen.py
	python3 scripts/pe_gen.py $(RTL_DIR)/rv32_core.v $(RTL_DIR)/rv32_csr.v $(PE_GEN)
$(PE_GEN)/rv32_ecsr.v: $(PE_GEN)/rv32_ecore.v
PESOC_SRC := tb/tb_soc.v tb/video_capture.v $(SOC) $(GPU_RTL) $(NPU_RTL) $(MPSOC_OOO_RTL) $(PE_RTL)
PE_SOCS ?= 4b2
sim-pe-soc: $(foreach s,$(PE_SOCS),$(BUILD)/pe/soc$(s)/Vtb_soc)
$(BUILD)/pe/soc%/Vtb_soc: $(PESOC_SRC) tb/sim_soc.cpp
	@mkdir -p $(BUILD)/pe/soc$*
	verilator --cc --exe -O2 -Wall -Wno-fatal -DTB_OOO -DSOC_GPU -DSOC_NPU -DSOC_MP=$(firstword $(subst b, ,$*)) -DMP_BIG=$(lastword $(subst b, ,$*)) --top-module tb_soc $(VEXTRA) -Mdir $(BUILD)/pe/soc$* -o Vtb_soc \
		$(PESOC_SRC) $(abspath tb/sim_soc.cpp) > $(BUILD)/pe/soc$*/verilate.log 2>&1 || (cat $(BUILD)/pe/soc$*/verilate.log; exit 1)
	$(MAKE) -s -C $(BUILD)/pe/soc$* -f Vtb_soc.mk -j $(NPROC) > $(BUILD)/pe/soc$*/compile.log 2>&1 || (cat $(BUILD)/pe/soc$*/compile.log; exit 1)
# The model's part of it and the short part on the RTL, for the quick
# gate: the kernel's tests on a machine of two fast cores and two small,
# and the mixed workload on 2 + 2 and 2 + 4 under twelve orders of the
# harts, the busy processes' turns on fast cores and the waiters' on small
# ones (scripts/os_pe.py; PE_REF is also what scripts/os_mutants.py judges
# the pe_ bugs by; four orders let pe_not_left_for_fast through on
# 2026-12-18, on 2 + 2 it fails at orders 5 and 10); then pe-soc, below. Left to check-long (`make pe`):
# the operating system on the RTL of such a machine.
PE_REF := --machines 4b2,6b2 --interleave 0,1,2,3,4,5,6,7,8,9,10,11 --min-share 0.85 --min-waiters 0.85
# The command `pe` (os/bin/pe.c) typed at the shell on 2 + 2: the workload
# with the scheduler blind to the kinds and then aware, and the pictures
# of what is on each core (scripts/os_pe.py --view; PEV_REF is also what
# scripts/os_mutants.py judges the pev_ bugs by). The waiters' share is
# held lower than above: here a tick ends a turn of theirs a dozen times
# in a run, not sixty.
PEV_REF := --view --interleave 0,1,2,3 --min-share 0.85 --min-waiters 0.6
q-pe: ref
	OS_HARTS=4 OS_BIG=2 python3 scripts/run_os.py --on ref
	OS_HARTS=4 OS_BIG=2 OS_INTERLEAVE=1 python3 scripts/run_os.py --on ref
	OS_HARTS=4 OS_BIG=2 python3 scripts/run_os.py --on ref --init smoke
	python3 scripts/os_pe.py --on ref $(PE_REF)
	python3 scripts/os_pe.py --on ref $(PEV_REF)
	$(MAKE) --no-print-directory pe-soc
# The whole of it (check-long): the above, then the operating system on
# the RTL: the kernel's tests and the short session on two out-of-order
# cores and two pipelines, and the mixed workload on four pipelines, on two
# and two, and on four out-of-order cores, with the shares as on the model
# and the mixed machine at most PE_MAX_MIXED times as long as four fast
# cores (1.05 when this was written: 40 ticks against 38; four small: 60).
# Last, the command `pe` on two and two: its times with the scheduler
# blind and aware are printed, not judged (52 and 41 ticks when this was
# written).
PE_MAX_MIXED ?= 1.2
pe: q-pe
	$(MAKE) --no-print-directory BUILD=$(BUILD)/os VEXTRA="$(OS_VEXTRA)" MPSOC_N=4 sim-mp-soc
	$(MAKE) --no-print-directory BUILD=$(BUILD)/os VEXTRA="$(OS_VEXTRA)" PE_SOCS="4b2 4b4" sim-pe-soc
	OS_HARTS=4 OS_BIG=2 python3 scripts/run_os.py --on verilator --max-cycles $(OS_MAX_CYCLES)
	OS_HARTS=4 OS_BIG=2 python3 scripts/run_os.py --on verilator --init smoke
	python3 scripts/os_pe.py --on verilator --machines 4,4b2,4b4 --min-share 0.85 --min-waiters 0.85 --max-mixed $(PE_MAX_MIXED)
	python3 scripts/os_pe.py --on verilator --view --min-share 0.85 --min-waiters 0.6
# The hardware's part: sw/pesoc and sw/mpsoc on the SoC of two out-of-order
# cores and two pipelines and on the model (scripts/run_pe_soc.py): the
# harts the register calls fast must do the same work in less time than
# the others (2.56 times less when this was written; at least 1.5).
# tests/mutants.txt's pe_soc_ entries are judged by this.
pe-soc: ref
	$(MAKE) --no-print-directory sim-pe-soc PE_SOCS=4b2
	python3 scripts/run_pe_soc.py --machines 4b2 --min-ratio 1.5
# sw/mpsoc on it with 2 and 4 cores, on the one-core SoC and on the model
# under ten interleavings; with 2 cores on Icarus Verilog too.
mp-soc: sim-soc sim-mp-soc sim-mp-soc-iverilog ref
	python3 scripts/run_mp_soc.py --sim verilator
	python3 scripts/run_mp_soc.py --sim iverilog --harts 2

# The operating system on 2 and 4 processors (docs/MP.md): the kernel's
# test suite and the short session on the model (the harts in turns and in
# a random order) and on the RTL, the seven sessions at the shell on both,
# and the parallel workload, whose speed-up on four cores must not fall
# below what was measured less a margin (3.81 and 3.80 in the thirty-ninth
# run).
OS_MP_N := 2 4
os-mp: ref
	$(MAKE) --no-print-directory BUILD=$(BUILD)/os VEXTRA="$(OS_VEXTRA)" sim-soc sim-mp-soc
	set -e; for n in $(OS_MP_N); do \
	  OS_HARTS=$$n python3 scripts/run_os.py --on ref; \
	  OS_HARTS=$$n OS_INTERLEAVE=1 python3 scripts/run_os.py --on ref; \
	  OS_HARTS=$$n python3 scripts/run_os.py --on ref --init smoke; \
	  OS_HARTS=$$n python3 scripts/os_session.py; \
	  OS_HARTS=$$n python3 scripts/run_os.py --on verilator --max-cycles $(OS_MAX_CYCLES); \
	  OS_HARTS=$$n python3 scripts/run_os.py --on verilator --init smoke; \
	  OS_HARTS=$$n python3 scripts/os_session.py --on verilator; \
	done
	python3 scripts/os_par.py --on ref
	python3 scripts/os_par.py --min-compute 3.5 --min-memory 3.5

mp: mp-verilator mp-iverilog mp-soc os-mp
mp-verilator: sim-mp ref
	python3 scripts/run_mp.py --sim verilator --random 0:30 $(MP_RUN)
mp-iverilog: sim-mp sim-mp-iverilog ref
	python3 scripts/run_mp.py --sim iverilog --same-as verilator --seeds 0:3 --random 0:4 $(MP_RUN)

isa: sim ref
	python3 scripts/run_isa_tests.py --sim verilator --diff

isa-iverilog: sim-iverilog ref
	python3 scripts/run_isa_tests.py --sim iverilog --diff

directed: directed-verilator directed-iverilog

directed-verilator: sim ref
	python3 scripts/run_directed.py --sim verilator

directed-iverilog: sim-iverilog ref
	python3 scripts/run_directed.py --sim iverilog

random: random-verilator random-iverilog

random-verilator: sim ref
	python3 scripts/run_random.py --sim verilator --seeds $(SEEDS)

random-iverilog: sim-iverilog ref
	python3 scripts/run_random.py --sim iverilog --seeds $(SEEDS)

# Which situations the traces just compared contain. Only the run without
# wait states: with them, distances in the pipeline are not what they are in
# the program.
coverage: random-verilator
	python3 scripts/coverage.py --report $(BUILD)/coverage.txt $(BUILD)/random/seed*.verilator.trace

formal:
	python3 scripts/formal.py

# More of the same, for an occasional long run (its own build directory, so
# that the traces of the gate's seeds stay as they are).
LONG_SEEDS ?= 1000:6000
random-long:
	$(MAKE) --no-print-directory BUILD=$(BUILD)/long SEEDS=$(LONG_SEEDS) random-verilator
	$(MAKE) --no-print-directory BUILD=$(BUILD)/long sim ref
	BUILD=$(BUILD)/long python3 scripts/run_random.py --sim verilator --seeds $(LONG_SEEDS) --stall 1000

# The same programs with random bus wait states. Traces must be unchanged.
stall: stall-verilator stall-iverilog

stall-verilator: sim ref
	python3 scripts/run_isa_tests.py --sim verilator --diff --stall 1
	python3 scripts/run_directed.py --sim verilator --stall 2
	python3 scripts/run_random.py --sim verilator --seeds $(SEEDS) --stall 1000

stall-iverilog: sim-iverilog ref
	python3 scripts/run_isa_tests.py --sim iverilog --diff --stall 1
	python3 scripts/run_directed.py --sim iverilog --stall 2
	python3 scripts/run_random.py --sim iverilog --seeds $(SEEDS) --stall 1000

# The core's other multiplier, and no branch prediction (BPRED=0): the two
# parameters do not interact, so one extra build tests both alternatives.
# A separate build directory keeps the simulators apart.
# (The out-of-order core multiplies in a pipeline of its own whatever
# MUL_FAST says, rtl_ooo/ooo_mul.v; here and in 'norvc' it is built
# without it, OOO_MULP=0, so that these two builds go on testing it with
# the iterative multipliers. Its build with the single-cycle one of
# rv32_muldiv is 'ooo-late'.)
OOO_ITER = $(if $(filter 1,$(OOO)), -DOOO_MULP=0)
mulslow:
	$(MAKE) --no-print-directory BUILD=$(BUILD)/mulslow VEXTRA="-GMUL_FAST=0 -GBPRED=0$(OOO_ITER)" isa directed-verilator random-verilator

# The core without the C extension (RVC=0): 16-bit encodings are illegal and
# jumps to addresses that are 2 mod 4 trap. The tests of that behaviour only
# run here; rv32uc and the tests of compressed code only on the default build.
# This build also has the smallest multiplier (MUL_FAST=0, MUL_BITS=1), so
# that each of the three multipliers is in the gate once: single-cycle in
# the default build, four bits per cycle in 'mulslow', one bit here.
norvc:
	$(MAKE) --no-print-directory BUILD=$(BUILD)/norvc RVC=0 VEXTRA="-GMUL_FAST=0 -GMUL_BITS=1$(OOO_ITER)" isa directed-verilator random-verilator

# Roadmap X1: the out-of-order core (rtl_ooo/, docs/OOO.md) through what
# the pipeline goes through, in build directories of its own under
# $(BUILD)/ooo: the official tests with traces compared, the directed
# tests, the random programs with interrupts and the coverage of their
# traces, all of it again with bus wait states, on both simulators; the
# builds with the iterative multipliers and without C; the supervisor
# build (the `v` environment, paging, the TLB of two entries); the C
# programs on the SoC; the benchmarks against budgets of its own
# (tests/perf_budget.txt, ooo and ooo-fast); and the operating system's
# kernel tests and sessions on the SoC built with it.
OOO_MAKE = $(MAKE) --no-print-directory OOO=1 BUILD=$(BUILD)/ooo
ooo:
	$(OOO_MAKE) isa isa-iverilog directed random coverage stall
	$(OOO_MAKE) mulslow norvc
	$(OOO_MAKE) ooo-mp
	$(OOO_MAKE) smode
	$(OOO_MAKE) ooo-rob64
	$(OOO_MAKE) ooo-small
	$(OOO_MAKE) ooo-late
	$(OOO_MAKE) ooo-mulp
	$(OOO_MAKE) ooo-nomdp
	$(OOO_MAKE) ooo-noload2
	$(OOO_MAKE) ooo-nost2
	$(OOO_MAKE) ooo-memlat
	$(OOO_MAKE) ooo-smode-memlat
	$(OOO_MAKE) ooo-l2
	$(OOO_MAKE) ooo-l2s
	$(OOO_MAKE) soc-test
	$(OOO_MAKE) ooo-bench
	$(OOO_MAKE) ooo-os
	$(OOO_MAKE) npu-soc-test

# Not in check (five minutes of yosys): how large the two cores are in
# six-input LUTs and flip-flops, mapped the same way (scripts/synth_lut6.py
# says what that does and does not mean).
ooo-synth-stat: $(OOO_CSR)
	python3 scripts/synth_lut6.py "pipeline" $(BUILD)/synth6 $(wildcard $(RTL_DIR)/*.v)
	python3 scripts/synth_lut6.py "out-of-order core" $(BUILD)/ooo/synth6 $(OOO_RTL)

# Not a check (roadmap X11): what a fast core costs beside a small one.
# Both cores as six-input LUTs, flip-flops and bits of memory, the
# memories left as memories (scripts/synth_mem.py says what that is and is
# not). ooo-synth-stat above does not finish on the out-of-order core as
# it is now.
pe-synth-stat: $(OOO_CSR)
	python3 scripts/synth_mem.py "pipeline" $(BUILD)/synthm/pipe $(wildcard $(RTL_DIR)/*.v)
	python3 scripts/synth_mem.py "out-of-order core" $(BUILD)/synthm/ooo $(OOO_RTL)

# The same core with 64 physical registers, as many as the reorder buffer
# has entries (128 is the default since the thirty-first run): only then
# can the free list run out before the buffer is full, and the check that
# a group finds its registers there decide anything (the injected bug
# o_group_no_free_check survives every check on the default sizes;
# docs/OOO.md, "Injected bugs"). The name is from when the buffer of 64
# was what made this build different.
# (Called with OOO=1, by the above and by scripts/run_mutants.py.)
ooo-rob64:
	$(MAKE) --no-print-directory BUILD=$(BUILD)/rob64 VEXTRA="-DOOO_ROB_BITS=6 -DOOO_PREG_BITS=6" IVTOP="-DOOO_ROB_BITS=6 -DOOO_PREG_BITS=6" isa isa-iverilog directed-verilator random-verilator stall-verilator

# The same core as it was until the thirty-first run: a reorder buffer
# of 32, 64 physical registers, an issue queue of 16, and a store's whole
# line fetched, not its one word (OOO_DC_STFILL=1). The buffer and the
# queue are full there far more often than with the default sizes, and
# what the core does when they are stays in the gate, as does the other
# value of the switch.
# (Called with OOO=1, by the above.)
SMALL_V = -DOOO_ROB_BITS=5 -DOOO_PREG_BITS=6 -DOOO_IQ_SIZE=16 -DOOO_DC_STFILL=1
ooo-small:
	$(MAKE) --no-print-directory BUILD=$(BUILD)/small VEXTRA="$(SMALL_V)" IVTOP="$(SMALL_V)" isa isa-iverilog directed-verilator random-verilator stall-verilator

# The same core with every load waiting for the address of every store
# before it (OOO_MDP=0; docs/OOO.md, "Loads past stores"), as it was
# until the twenty-seventh run: the switch stays in the gate.
# (Called with OOO=1, by the above.)
ooo-nomdp:
	$(MAKE) --no-print-directory BUILD=$(BUILD)/nomdp VEXTRA=-DOOO_MDP=0 IVTOP=-DOOO_MDP=0 isa directed-verilator random-verilator stall-verilator

# The same core with one load or store address a cycle (OOO_LD2=0;
# docs/OOO.md, "A second load a cycle"), as it was until the
# twenty-eighth run: the switch stays in the gate.
# (Called with OOO=1, by the above.)
ooo-noload2:
	$(MAKE) --no-print-directory BUILD=$(BUILD)/noload2 VEXTRA=-DOOO_LD2=0 IVTOP=-DOOO_LD2=0 isa directed-verilator random-verilator stall-verilator

# The same core with stores retiring as the head only, one a cycle
# (OOO_ST2=0; docs/OOO.md, "A second store a cycle"), as it was before
# the thirtieth run: the switch must leave a core that works.
# (Called with OOO=1, by the above.)
ooo-nost2:
	$(MAKE) --no-print-directory BUILD=$(BUILD)/nost2 VEXTRA=-DOOO_ST2=0 IVTOP=-DOOO_ST2=0 isa directed-verilator random-verilator stall-verilator

# The same core acting on a mispredicted branch only when the branch
# retires (EARLY=0), not when it executes: only then does an instruction
# that retires normally have executed instructions behind it in the
# buffer that must be dropped, and not retire with it (the injected bug
# o_wide_behind_dropper survives every check on the default build;
# docs/OOO.md, "Injected bugs").
# This build is also the one without the multiplier's pipeline and with
# rv32_muldiv's single-cycle multiplier in its place (OOO_MULP=0 with the
# testbench's MUL_FAST=1), which no other build of this core has since
# the pipeline is the default (docs/OOO.md, "The multiplier").
# (Called with OOO=1, by the above and by scripts/run_mutants.py.)
ooo-late:
	$(MAKE) --no-print-directory BUILD=$(BUILD)/late VEXTRA="-DOOO_EARLY=0 -DOOO_MULP=0" IVTOP="-DOOO_EARLY=0 -DOOO_MULP=0" isa isa-iverilog directed-verilator random-verilator stall-verilator

# The multiplier's pipeline (rtl_ooo/ooo_mul.v; docs/OOO.md, "The
# multiplier") at two other depths than the default three. Eight cycles:
# only when the pipeline is longer than the front end takes to bring the
# first instructions from a mispredicted branch's target (or a trap's
# handler) does a multiplication that should have been dropped deliver to
# a register or an entry that has been given out again; at three it
# delivers before that and nothing notices (three of the injected bugs
# mp_* survive every check on the default build; docs/OOO.md, "Injected
# bugs"). One cycle: the module is written
# differently for it (no stages behind the first), and no other build
# simulates that.
# (Called with OOO=1, by the above and by scripts/run_mutants.py.)
ooo-mulp:
	$(MAKE) --no-print-directory BUILD=$(BUILD)/mulp8 VEXTRA=-DOOO_MULP=8 isa directed-verilator random-verilator stall-verilator
	$(MAKE) --no-print-directory BUILD=$(BUILD)/mulp1 VEXTRA=-DOOO_MULP=1 isa directed-verilator random-verilator stall-verilator

# The memory model (rtl_ooo/ooo_memlat.v; docs/OOO.md, "A memory with a
# latency"). First the model by itself, on both simulators: that it hands
# every answer on exactly as many cycles later as it says (nothing else
# can tell: the figures quoted with a latency rest on it). Then the core
# with every answer on both buses three cycles later, through the
# official tests on both simulators and the directed and random tests
# with and without wait states.
# (Called with OOO=1, by the above and by scripts/run_mutants.py.)
ooo-memlat:
	@mkdir -p $(BUILD)/memlat_unit
	iverilog -g2005 -o $(BUILD)/memlat_unit/tb.vvp tb/tb_memlat.v $(OOO_DIR)/ooo_memlat.v
	vvp -n $(BUILD)/memlat_unit/tb.vvp > $(BUILD)/memlat_unit/iverilog.log; grep "^MEMLAT" $(BUILD)/memlat_unit/iverilog.log; grep -q "^MEMLAT PASS" $(BUILD)/memlat_unit/iverilog.log
	verilator --binary --timing -Wall -Wno-fatal -Wno-DECLFILENAME -Wno-MULTITOP --top-module tb_memlat -Mdir $(BUILD)/memlat_unit/verilator \
		tb/tb_memlat.v $(OOO_DIR)/ooo_memlat.v > $(BUILD)/memlat_unit/verilate.log 2>&1 || (cat $(BUILD)/memlat_unit/verilate.log; exit 1)
	$(BUILD)/memlat_unit/verilator/Vtb_memlat > $(BUILD)/memlat_unit/verilator.log; grep "^MEMLAT" $(BUILD)/memlat_unit/verilator.log; grep -q "^MEMLAT PASS" $(BUILD)/memlat_unit/verilator.log
	$(MAKE) --no-print-directory BUILD=$(BUILD)/memlat VEXTRA=-DOOO_MEM_LAT=3 IVTOP=-DOOO_MEM_LAT=3 isa isa-iverilog directed-verilator random-verilator stall-verilator

# The supervisor build with every answer three cycles later. Only with a
# latency are several fetches under way at a time, and only the
# supervisor build has what judges each of them by its own address (PMP
# on the physical word, the faults of translation held back behind real
# answers): the injected bug s_fp_pmp_newest_word survives the
# supervisor build on the ideal memory and the default build with a
# latency, and fails three directed tests here.
# (Called with OOO=1, by the above and by scripts/run_mutants.py.)
ooo-smode-memlat:
	$(MAKE) --no-print-directory BUILD=$(BUILD)/smode_lat3 SMODE=1 VEXTRA="-GSUPERVISOR=1 -DOOO_MEM_LAT=3" \
		isa directed-verilator random-paging-verilator stall-verilator

# The second-level cache (rtl_ooo/ooo_l2.v; docs/OOO.md, "The second
# level"; OOO_L2=1, which no other build has). First the cache by itself,
# on both simulators (tb/tb_l2.v: every answer the right word in the right
# cycle; the figures quoted with a second level rest on the cycle). Then
# the core with it, memory answering after ten cycles and the second level
# after four: the official tests on both simulators, the directed and
# random tests with and without wait states; then the supervisor build the
# same way (Verilator).
# (Called with OOO=1, by the above and by scripts/run_mutants.py.)
L2_SRC = tb/tb_l2.v $(OOO_DIR)/ooo_l2.v $(OOO_DIR)/ooo_l2_side.v $(OOO_DIR)/ooo_memlat.v
ooo-l2:
	@mkdir -p $(BUILD)/l2_unit
	iverilog -g2005 -o $(BUILD)/l2_unit/tb.vvp $(L2_SRC)
	vvp -n $(BUILD)/l2_unit/tb.vvp > $(BUILD)/l2_unit/iverilog.log; grep "^L2" $(BUILD)/l2_unit/iverilog.log; grep -q "^L2 PASS" $(BUILD)/l2_unit/iverilog.log
	verilator --binary --timing -Wall -Wno-fatal -Wno-DECLFILENAME -Wno-MULTITOP --top-module tb_l2 -Mdir $(BUILD)/l2_unit/verilator \
		$(L2_SRC) > $(BUILD)/l2_unit/verilate.log 2>&1 || (cat $(BUILD)/l2_unit/verilate.log; exit 1)
	$(BUILD)/l2_unit/verilator/Vtb_l2 > $(BUILD)/l2_unit/verilator.log; grep "^L2" $(BUILD)/l2_unit/verilator.log; grep -q "^L2 PASS" $(BUILD)/l2_unit/verilator.log
	$(MAKE) --no-print-directory BUILD=$(BUILD)/l2 VEXTRA="-DOOO_L2=1 -DOOO_MEM_LAT=9" IVTOP="-DOOO_L2=1 -DOOO_MEM_LAT=9" isa isa-iverilog directed-verilator random-verilator stall-verilator
	$(MAKE) --no-print-directory BUILD=$(BUILD)/smode_l2 SMODE=1 VEXTRA="-GSUPERVISOR=1 -DOOO_L2=1 -DOOO_MEM_LAT=9" \
		isa directed-verilator random-paging-verilator stall-verilator

# (Called with OOO=1, by the above.)
ooo-bench: sim-soc
	python3 scripts/bench.py --config ooo --label "out-of-order core, multiplier of three cycles"
	$(MAKE) --no-print-directory BUILD=$(BUILD)/soc_mulfast VEXTRA="-GMUL_FAST=1 -DOOO_MULP=0" sim-soc
	python3 scripts/bench.py --config ooo-fast --sim-dir $(BUILD)/soc_mulfast/sim_soc --label "out-of-order core, single-cycle multiplier (OOO_MULP=0)"
	$(MAKE) --no-print-directory BUILD=$(BUILD)/soc_muliter VEXTRA=-DOOO_MULP=0 sim-soc
	python3 scripts/bench.py --config ooo-iter --sim-dir $(BUILD)/soc_muliter/sim_soc --label "out-of-order core, iterative multiplier (OOO_MULP=0)"
	$(MAKE) --no-print-directory BUILD=$(BUILD)/soc_lat3 VEXTRA=-DOOO_MEM_LAT=3 sim-soc
	python3 scripts/bench.py --config ooo-lat3 --sim-dir $(BUILD)/soc_lat3/sim_soc --label "out-of-order core, multiplier of three cycles, every memory answer 3 cycles later"
	$(MAKE) --no-print-directory BUILD=$(BUILD)/soc_l2 VEXTRA="-DOOO_MEM_LAT=29 -DOOO_L2=1" sim-soc
	$(MAKE) --no-print-directory BUILD=$(BUILD)/soc_lat9 VEXTRA=-DOOO_MEM_LAT=9 sim-soc
	python3 scripts/bench.py --config ooo-lat9 --sim-dir $(BUILD)/soc_lat9/sim_soc --label "out-of-order core, multiplier of three cycles, every memory answer 9 cycles later"
	python3 scripts/bench.py --config ooo-l2 --sim-dir $(BUILD)/soc_l2/sim_soc --label "out-of-order core, multiplier of three cycles, memory answers after 30 cycles, the second level after 4"

# Not in check (minutes of simulation): the benchmarks with the memory
# model at another latency, LAT cycles added to every answer. No budgets:
# it prints what it measures.
#   make ooo-bench-lat LAT=29
#   make ooo-bench-lat LAT=29 L2=1     the same behind the second level
LAT ?= 29
L2  ?= 0
ooo-bench-lat:
	$(OOO_MAKE)/soc_lat$(LAT)_l2$(L2) VEXTRA="-DOOO_MEM_LAT=$(LAT) -DOOO_L2=$(L2)" sim-soc
	python3 scripts/bench.py --sim-dir $(BUILD)/ooo/soc_lat$(LAT)_l2$(L2)/sim_soc --label "out-of-order core, multiplier of three cycles, every memory answer $(LAT) cycles later, second level: $(L2)"

# Not in check (hours of simulation: 105 builds of the SoC): the
# benchmarks with one technique of the out-of-order core switched off at
# a time, at each of the five memories (scripts/ooo_ablate.py; roadmap
# X4's table). It measures what docs/ooo_ablation.txt does not have for
# the tree as it is, so it can be stopped and started again.
#   make ooo-ablate            measure what is missing (ABLATE_J at a time)
#   make ooo-ablate-table      print the table from the file
ABLATE_J ?= 1
ooo-ablate:
	python3 scripts/ooo_ablate.py -j $(ABLATE_J)
ooo-ablate-table:
	python3 scripts/ooo_ablate.py --table

# Not in check (minutes of simulation, no budgets): where the
# out-of-order core's cycles go on PROG (tb/ooo_where.vh, counters in the
# testbench that read the core; scripts/ooo_where.py prints them as
# shares). WHERE_V: more switches for the build, e.g. -DOOO_MEM_LAT=3.
#   make ooo-where PROG="dhrystone coremark rvbench:qsort"
PROG    ?= dhrystone coremark
WHERE_V ?=
ooo-where:
	@# (Built afresh: the rule for the simulator does not know the include.)
	rm -f $(BUILD)/ooo/where/sim_soc/Vtb_soc
	$(OOO_MAKE)/where VEXTRA="-DOOO_WHERE -Itb $(WHERE_V)" sim-soc
	python3 scripts/ooo_where.py --sim-dir $(BUILD)/ooo/where/sim_soc $(PROG)

# Not in check: every deliberate bug in tests/ooo_mutants.txt, injected
# into a copy of the out-of-order core, must make one of its checks fail.
ooo-mutants:
	python3 scripts/run_mutants.py --ooo --first

# Several out-of-order cores (docs/OOO.md, "Several of this core"; called
# with OOO=1, by the above). tb/tb_mp.v with 1, 2 and 4 of them on the
# shared bus: the programs of tests/mp and thirty random ones, every
# hart's trace compared with the model's, which follows the order the
# testbench saw things take effect in and has a store buffer for each hart
# (+tso=1); with two cores on Icarus Verilog too, cycle for cycle (a small
# part: that simulator takes its time with this core). Then the SoC with 2
# and 4 of them: sw/mpsoc, and the operating system's kernel tests and
# short session.
ooo-mp: sim-mp $(BUILD)/mp/sim2_iverilog/tb.vvp sim-soc sim-mp-soc ref
	python3 scripts/run_mp.py --sim verilator --random 0:30 --ooo
	python3 scripts/run_mp.py --sim iverilog --same-as verilator --harts 2 --seeds 0:1 --random 0:2 --ooo
	python3 scripts/run_mp_soc.py --sim verilator
	$(MAKE) --no-print-directory BUILD=$(BUILD)/os VEXTRA="$(OS_VEXTRA)" sim-soc sim-mp-soc
	set -e; for n in $(OS_MP_N); do \
	  OS_HARTS=$$n python3 scripts/run_os.py --on verilator --max-cycles $(OS_MAX_CYCLES); \
	  OS_HARTS=$$n python3 scripts/run_os.py --on verilator --init smoke; \
	done
	$(MAKE) --no-print-directory ooo-mp-par
	$(MAKE) --no-print-directory ooo-mp-lat
# ... and the speed-up of the operating system's parallel workload on 2
# and 4 of them over one, held to least figures (scripts/os_par.py; the
# SoC's memory, every answer the next cycle). Measured (forty-ninth run):
# 3.95 in registers on four; in memory 1.54 on two and 1.47 on four
# (docs/OOO.md, "Several of this core" says why memory's is what it is).
# The memory part's bounds are close under the figures because the
# injected bug they are there for, xmp_cache_place_emptied (the caches as
# they first were), gives 1.37 and 1.24. The figures move with where the
# kernel puts the processes' pages (1.63 and 1.35 with a kernel a page
# smaller; the bug then 1.32 and 1.24): if a change to the kernel trips a
# bound, measure both again before moving it.
# Fifty-sixth run (2026-12-16): the kernel a system call larger (cpu(),
# X11's last step) moved them the other way, and the bug passed the
# bounds as they were (1.45 and 1.3): the cores as they are 1.88 on two
# and 2.27 on four (75, 40 and 33 ticks), with the bug 1.60 and 1.47 (75,
# 47 and 51). The bounds are now halfway between, 1.74 and 1.85. So the
# other direction too: after a change to the kernel, run the bug
# (scripts/run_mutants.py --ooo --first --match '^xmp_cache_place_emptied')
# and see that it still fails.
# (Called with OOO=1, by the above and by scripts/run_mutants.py for the
# xmp_ bugs.)
OOO_PAR_HARTS ?= 1,2,4
OOO_PAR_MIN_C ?= 3.5
OOO_PAR_MIN_M ?= 1.85
OOO_PAR_MIN_M2 ?= 1.74
ooo-mp-par:
	$(MAKE) --no-print-directory BUILD=$(BUILD)/os VEXTRA="$(OS_VEXTRA)" sim-soc sim-mp-soc
	python3 scripts/os_par.py --harts $(OOO_PAR_HARTS) --min-compute $(OOO_PAR_MIN_C) --min-memory $(OOO_PAR_MIN_M) --min-memory-2 $(OOO_PAR_MIN_M2)
# ... and 2 and 4 of them with a memory that answers after four cycles:
# only then is an answer on its way for long enough that another core's
# write overtakes it, which is what three of the core's rules for several
# cores are about (the injected bugs xmp_stale_answer_cached and
# xmp_refill_keeps_word survive the run above). Sixty random programs,
# whose traces hold every value loaded from the words the harts share.
# Not the programs of tests/mp: tests/mp/starve.S counts a hart's reads
# as turns on the bus, which this core's reads from its cache are not, and
# with a slow memory its bound fails on some mixes (docs/OOO.md, "Several
# of this core", says what was seen); the others pass there by hand.
ooo-mp-lat:
	$(MAKE) --no-print-directory BUILD=$(BUILD)/mp_lat3 VEXTRA="-DOOO_MEM_LAT=3" $(BUILD)/mp_lat3/mp/sim2/Vtb_mp $(BUILD)/mp_lat3/mp/sim4/Vtb_mp ref
	BUILD=$(BUILD)/mp_lat3 python3 scripts/run_mp.py --sim verilator --harts 2,4 --random-only --random 0:60 --ooo

# Not in check (fifteen builds of the operating system's SoC and the
# parallel workload on each; the time is in docs/OOO.md): the speed-up
# of 2 and 4 out-of-order cores over one, on each of the memories the
# core's other figures are given for (every answer the next cycle, after
# 4, after 10, after 30, and after 30 behind a second level that each
# core has to itself). Prints what it measures; no bounds, and par's
# check of a prompt wake-up is printed and not judged (its measure of
# "at once" is too short for the slowest memory; docs/OOO.md).
#   make OOO=1 BUILD=build/ooo ooo-mp-table
OOO_MP_MEMS ?= m0: m3:-DOOO_MEM_LAT=3 m9:-DOOO_MEM_LAT=9 m29:-DOOO_MEM_LAT=29 m29l2:-DOOO_MEM_LAT=29,-DOOO_L2=1
ooo-mp-table:
	set -e; for m in $(OOO_MP_MEMS); do \
	  d=$(BUILD)/par_$${m%%:*}; v=$$(echo "$${m#*:}" | tr ',' ' '); \
	  $(MAKE) --no-print-directory BUILD=$$d/os VEXTRA="$(OS_VEXTRA) $$v" sim-soc sim-mp-soc; \
	  echo "== memory $${m%%:*} ($$v)"; \
	  BUILD=$$d python3 scripts/os_par.py --max-cycles 2000000000 --prompt-not-judged; \
	done

# A second level that the cores share (rtl_ooo/ooo_l2s.v, OOO_L2S=<n>:
# 2^n lines; docs/OOO.md, "A second level the cores share"), which no
# other build has. First the cache by itself and the model of its two
# latencies by itself, on both simulators (tb/tb_l2s.v: every answer the
# word memory held; tb/tb_memlat2.v: every answer in its cycle, which the
# figures quoted for it rest on). Then 2 and 4 cores with a small one
# (sixteen lines, so that lines are taken again and again) and a memory
# that answers after ten cycles: forty random programs, every hart's
# trace against the model's. Then the operating system's kernel tests and
# short session on two cores, memory after 30 cycles, the cache as large
# as one core's own.
# (Called with OOO=1; by scripts/run_mutants.py for the l2s_ bugs.)
L2S_UNIT = rm -f $(BUILD)/l2s_unit/$(1).*.log && \
	iverilog -g2005 -o $(BUILD)/l2s_unit/$(1).vvp tb/tb_$(1).v $(OOO_DIR)/ooo_$(1).v && \
	(vvp -n $(BUILD)/l2s_unit/$(1).vvp > $(BUILD)/l2s_unit/$(1).iverilog.log; grep "^$(2)" $(BUILD)/l2s_unit/$(1).iverilog.log; grep -q "^$(2) PASS" $(BUILD)/l2s_unit/$(1).iverilog.log) && \
	(verilator --binary --timing -Wall -Wno-fatal -Wno-DECLFILENAME -Wno-MULTITOP --top-module tb_$(1) -Mdir $(BUILD)/l2s_unit/$(1) \
		tb/tb_$(1).v $(OOO_DIR)/ooo_$(1).v > $(BUILD)/l2s_unit/$(1).verilate.txt 2>&1 || (cat $(BUILD)/l2s_unit/$(1).verilate.txt; exit 1)) && \
	($(BUILD)/l2s_unit/$(1)/Vtb_$(1) > $(BUILD)/l2s_unit/$(1).verilator.log; grep "^$(2)" $(BUILD)/l2s_unit/$(1).verilator.log; grep -q "^$(2) PASS" $(BUILD)/l2s_unit/$(1).verilator.log)
# The quick gate's share (called by q-ooo-mp-run): the two testbenches
# whole, and 2 cores with 20 of the random programs. Left to check-long
# (ooo-l2s): 4 cores, the other programs, the operating system on it.
q-ooo-l2s: ref
	@mkdir -p $(BUILD)/l2s_unit
	$(call L2S_UNIT,memlat2,MEMLAT2)
	$(call L2S_UNIT,l2s,L2S)
	$(MAKE) --no-print-directory BUILD=$(BUILD)/mp_l2s VEXTRA="-DOOO_MEM_LAT=9 -DOOO_L2S=4" $(BUILD)/mp_l2s/mp/sim2/Vtb_mp ref
	BUILD=$(BUILD)/mp_l2s python3 scripts/run_mp.py --sim verilator --harts 2 --random-only --random 0:20 --ooo
ooo-l2s: ref
	@mkdir -p $(BUILD)/l2s_unit
	$(call L2S_UNIT,memlat2,MEMLAT2)
	$(call L2S_UNIT,l2s,L2S)
	$(MAKE) --no-print-directory BUILD=$(BUILD)/mp_l2s VEXTRA="-DOOO_MEM_LAT=9 -DOOO_L2S=4" $(BUILD)/mp_l2s/mp/sim2/Vtb_mp $(BUILD)/mp_l2s/mp/sim4/Vtb_mp ref
	BUILD=$(BUILD)/mp_l2s python3 scripts/run_mp.py --sim verilator --harts 2,4 --random-only --random 0:40 --ooo
	$(MAKE) --no-print-directory BUILD=$(BUILD)/l2s/os VEXTRA="$(OS_VEXTRA) -DOOO_MEM_LAT=29 -DOOO_L2S=13" MPSOC_N=2 sim-mp-soc
	BUILD=$(BUILD)/l2s OS_HARTS=2 python3 scripts/run_os.py --on verilator --max-cycles $(OS_MAX_CYCLES)
	BUILD=$(BUILD)/l2s OS_HARTS=2 python3 scripts/run_os.py --on verilator --init smoke

# Not in check: the row of `ooo-mp-table` for memory after 30 cycles
# behind a second level the cores share, of 2^OOO_L2S_BITS lines (13: as
# large as one core's own; 15: as the four cores' together). The one
# core it is measured against has its own second level (OOO_L2=1: the
# shared one is a part of the SoC of several cores).
#   make OOO=1 BUILD=build/ooo ooo-mp-table-l2s
#   make OOO=1 BUILD=build/ooo ooo-mp-table-l2s OOO_L2S_BITS=15
OOO_L2S_BITS ?= 13
ooo-mp-table-l2s:
	$(MAKE) --no-print-directory BUILD=$(BUILD)/par_m29l2s$(OOO_L2S_BITS)/os VEXTRA="$(OS_VEXTRA) -DOOO_MEM_LAT=29 -DOOO_L2=1" sim-soc
	$(MAKE) --no-print-directory BUILD=$(BUILD)/par_m29l2s$(OOO_L2S_BITS)/os VEXTRA="$(OS_VEXTRA) -DOOO_MEM_LAT=29 -DOOO_L2S=$(OOO_L2S_BITS)" sim-mp-soc
	@echo "== memory m29, a second level of 2^$(OOO_L2S_BITS) lines shared (one core: its own, 2^13)"
	BUILD=$(BUILD)/par_m29l2s$(OOO_L2S_BITS) python3 scripts/os_par.py --max-cycles 2000000000 --prompt-not-judged

# Not in check (two builds and three runs; prints what it counts): what
# the shared bus carries while the parallel workload runs on 2 and 4
# out-of-order cores (tb/mp_where.vh; docs/OOO.md, "Where the bus's
# cycles go"). WHERE_V: more switches for the build.
#   make OOO=1 BUILD=build/ooo ooo-mp-where
#   make OOO=1 BUILD=build/ooo ooo-mp-where WHERE_V=-DOOO_DC_BITS=11
ooo-mp-where:
	rm -f $(BUILD)/mpw/os/mp/soc2/Vtb_soc $(BUILD)/mpw/os/mp/soc4/Vtb_soc
	$(MAKE) --no-print-directory BUILD=$(BUILD)/mpw/os VEXTRA="$(OS_VEXTRA) -DMP_WHERE -Itb $(WHERE_V)" sim-soc sim-mp-soc
	BUILD=$(BUILD)/mpw python3 scripts/os_par.py --where $(BUILD)/mpw/where

ooo-os: ref os-verilator
	python3 scripts/os_session.py --on verilator
	@# The sessions with a file NAME.gpu2 want the SoC with GPU v2, as gfx-test builds it (seventieth run: the long gate failed here for want of it).
	$(MAKE) --no-print-directory BUILD=$(BUILD)/os2 VEXTRA="$(OS_VEXTRA)" GPU_RTL=gpu/rtl/gpu2.v sim-soc
	python3 scripts/os_gfx.py --on verilator

# The core with supervisor and user modes and paging (SUPERVISOR=1), in its
# own build directory. With SMODE=1 the scripts add rv32si and the `v`
# environment to the ISA suites and the supervisor tests to the directed
# ones, and tell the reference model (+smode=1).
SMODE_MAKE = $(MAKE) --no-print-directory BUILD=$(BUILD)/smode SMODE=1 VEXTRA=-GSUPERVISOR=1 IVTOP=-Ptb_iverilog.SUPERVISOR=1
smode: smode-verilator
	$(SMODE_MAKE) isa-iverilog directed-iverilog random-verilator random-paging-iverilog stall-verilator

# The part of it that 'make mutants' uses: Verilator only. Then the same
# core with a TLB of two entries instead of sixteen: translations are
# thrown out all the time, so the page-table walker is at work while the
# pipeline is full, which the larger TLB rarely lets happen.
smode-verilator:
	$(SMODE_MAKE) isa directed-verilator random-paging-verilator
	$(MAKE) --no-print-directory BUILD=$(BUILD)/smode_tlb2 SMODE=1 VEXTRA="-GSUPERVISOR=1 -GTLB_ENTRIES=2" \
		isa directed-verilator random-paging-verilator

# Random programs in machine, supervisor and user mode under paging, against
# the reference model. Only meaningful with SMODE=1 (use 'make smode').
random-paging-verilator: sim ref
	python3 scripts/run_random.py --sim verilator --paging --seeds $(PSEEDS)
	python3 scripts/run_random.py --sim verilator --paging --seeds $(PSEEDS) --stall 1000

random-paging-iverilog: sim-iverilog ref
	python3 scripts/run_random.py --sim iverilog --paging --seeds $(PSEEDS)
	python3 scripts/run_random.py --sim iverilog --paging --seeds $(PSEEDS) --stall 1000

SYNTH_PMP      ?= 4
SYNTH_MUL_FAST ?= 1
SYNTH_RVC      ?= 1
SYNTH_BPRED    ?= 1
SYNTH_MUL_BITS ?= 4
synth-stat:
	@mkdir -p $(BUILD)/synth
	yosys -q -p "read_verilog $(RTL); chparam -set PMP_ENTRIES $(SYNTH_PMP) -set MUL_FAST $(SYNTH_MUL_FAST) -set RVC $(SYNTH_RVC) -set BPRED $(SYNTH_BPRED) -set MUL_BITS $(SYNTH_MUL_BITS) rv32_core; synth_gowin -top rv32_core; tee -o $(BUILD)/synth/stat.txt stat" \
		> $(BUILD)/synth/yosys.log 2>&1 || (tail -20 $(BUILD)/synth/yosys.log; exit 1)
	@python3 scripts/synth_summary.py $(BUILD)/synth/stat.txt "PMP_ENTRIES=$(SYNTH_PMP) MUL_FAST=$(SYNTH_MUL_FAST) RVC=$(SYNTH_RVC) BPRED=$(SYNTH_BPRED) MUL_BITS=$(SYNTH_MUL_BITS)"

# ---------------------------------------------------------------- the board
# The Tang Nano 9K design (fpga/tangnano9k/, docs/FPGA.md).
FPGA_TOP := fpga/tangnano9k/tn9k_top.v
# The design with the HDMI output, and what its testbench adds: the DVI
# receiver, the frame recorder and the models of the Gowin clock and
# serialiser cells.
FPGA_VIDEO := fpga/tangnano9k/tn9k_video_top.v fpga/tangnano9k/tmds_encoder.v
TB_VIDEO   := tb/tb_vboard.v tb/tb_board.v tb/tmds_monitor.v tb/video_capture.v
# The Gowin cells' simulation models that come with the yosys used for
# synthesis, for simulating the netlist it wrote.
GOWIN_SIM = $(shell build/fpga-venv/bin/python3 -c "import yowasp_yosys, os; print(os.path.join(os.path.dirname(yowasp_yosys.__file__), 'share/gowin/cells_sim.v'))" 2>/dev/null)

sim-board: $(BUILD)/sim_board/Vtb_board
$(BUILD)/sim_board/Vtb_board: $(RTL) $(SOC) $(FPGA_TOP) tb/tb_board.v tb/sim_board.cpp
	@mkdir -p $(BUILD)/sim_board
	verilator --cc --exe -O2 -Wall -Wno-fatal --top-module tb_board -Mdir $(BUILD)/sim_board -o Vtb_board \
		tb/tb_board.v $(FPGA_TOP) $(SOC) $(RTL) $(abspath tb/sim_board.cpp) > $(BUILD)/sim_board/verilate.log 2>&1 || (cat $(BUILD)/sim_board/verilate.log; exit 1)
	$(MAKE) -s -C $(BUILD)/sim_board -f Vtb_board.mk -j $(NPROC) > $(BUILD)/sim_board/compile.log 2>&1 || (cat $(BUILD)/sim_board/compile.log; exit 1)

sim-vboard: $(BUILD)/sim_vboard/Vtb_vboard
$(BUILD)/sim_vboard/Vtb_vboard: $(RTL) $(SOC) $(FPGA_TOP) $(FPGA_VIDEO) $(TB_VIDEO) tb/gowin_video_sim.v tb/sim_vboard.cpp
	@mkdir -p $(BUILD)/sim_vboard
	verilator --cc --exe -O2 -Wall -Wno-fatal --top-module tb_vboard -Mdir $(BUILD)/sim_vboard -o Vtb_vboard \
		$(TB_VIDEO) tb/gowin_video_sim.v $(FPGA_VIDEO) $(FPGA_TOP) $(SOC) $(RTL) $(abspath tb/sim_vboard.cpp) > $(BUILD)/sim_vboard/verilate.log 2>&1 || (cat $(BUILD)/sim_vboard/verilate.log; exit 1)
	$(MAKE) -s -C $(BUILD)/sim_vboard -f Vtb_vboard.mk -j $(NPROC) > $(BUILD)/sim_vboard/compile.log 2>&1 || (cat $(BUILD)/sim_vboard/compile.log; exit 1)

# The fallback designs (fpga/tangnano9k/tn9k_fallbacks.v): the same
# testbench with another board in it. $(1): name, $(2): FALLBACK in tb_board.v.
FPGA_FB := fpga/tangnano9k/tn9k_fallbacks.v fpga/tangnano9k/tn9k_demo.v
define SIM_FALLBACK
$(BUILD)/sim_board_$(1)/Vtb_board: $(RTL) $(SOC) $(FPGA_TOP) $(FPGA_FB) tb/tb_board.v tb/sim_board.cpp
	@mkdir -p $(BUILD)/sim_board_$(1)
	verilator --cc --exe -O2 -Wall -Wno-fatal --top-module tb_board -GFALLBACK=$(2) -Mdir $(BUILD)/sim_board_$(1) -o Vtb_board \
		tb/tb_board.v $(FPGA_FB) $(FPGA_TOP) $(SOC) $(RTL) $(abspath tb/sim_board.cpp) > $(BUILD)/sim_board_$(1)/verilate.log 2>&1 || (cat $(BUILD)/sim_board_$(1)/verilate.log; exit 1)
	$(MAKE) -s -C $(BUILD)/sim_board_$(1) -f Vtb_board.mk -j $(NPROC) > $(BUILD)/sim_board_$(1)/compile.log 2>&1 || (cat $(BUILD)/sim_board_$(1)/compile.log; exit 1)
endef
$(eval $(call SIM_FALLBACK,banks,1))
$(eval $(call SIM_FALLBACK,lut,2))
$(eval $(call SIM_FALLBACK,slow,3))
$(eval $(call SIM_FALLBACK,demo,4))
sim-board-fallbacks: $(BUILD)/sim_board_banks/Vtb_board $(BUILD)/sim_board_lut/Vtb_board $(BUILD)/sim_board_slow/Vtb_board $(BUILD)/sim_board_demo/Vtb_board

# The fallbacks as RTL: the full bootloader test on the two that have the
# design's memory size, and sw/tiny on the one with 512 bytes of LUT RAM.
fallback-test: sim-board-fallbacks
	python3 scripts/run_board.py --sim verilator --fallback banks --test full
	@# The banks have to be told apart: sw/hello lives in the first of them.
	python3 scripts/run_board.py --sim verilator --fallback banks --test load --prog memtest
	python3 scripts/run_board.py --sim verilator --fallback slow --test full
	python3 scripts/run_board.py --sim verilator --fallback lut --test quick

# Their bitstreams (build/fpga-banks, -lut, -slow; each skipped when nothing
# it depends on has changed since it last passed), and the same tests on
# the netlists. Not in check: 'make january' runs them.
fallback-synth:
	python3 scripts/synth.py --design banks
	python3 scripts/synth.py --design lut
	python3 scripts/synth.py --design slow
	python3 scripts/synth.py --design demo

define GATE_FALLBACK
	@mkdir -p $(BUILD)/sim_board_$(1)_gate
	verilator --cc --exe -O2 -Wno-fatal -Wno-lint -Wno-style -Wno-TIMESCALEMOD -Wno-MODDUP --top-module tb_board -GFALLBACK=$(2) -Mdir $(BUILD)/sim_board_$(1)_gate -o Vtb_board \
		tb/tb_board.v build/fpga-$(1)/tn9k_synth.v tb/gowin_bsram_sim.v $(GOWIN_SIM) $(abspath tb/sim_board.cpp) > $(BUILD)/sim_board_$(1)_gate/verilate.log 2>&1 || (tail -30 $(BUILD)/sim_board_$(1)_gate/verilate.log; exit 1)
	$(MAKE) -s -C $(BUILD)/sim_board_$(1)_gate -f Vtb_board.mk -j $(NPROC) > $(BUILD)/sim_board_$(1)_gate/compile.log 2>&1 || (tail -30 $(BUILD)/sim_board_$(1)_gate/compile.log; exit 1)
	python3 scripts/run_board.py --sim gate --fallback $(1) --test $(3)
	$(if $(filter banks,$(1)),python3 scripts/run_board.py --sim gate --fallback banks --test load --prog memtest)
endef
fallback-gate: fallback-synth
	@test -n "$(GOWIN_SIM)" || (echo "error: the Gowin simulation models were not found (scripts/setup.sh)"; exit 1)
	$(call GATE_FALLBACK,banks,1,full)
	$(call GATE_FALLBACK,slow,3,full)
	$(call GATE_FALLBACK,lut,2,quick)
	@# The board demo (tn9k_demo.v): the monitor started from the ROM.
	$(call GATE_FALLBACK,demo,4,session --prog monitor --max-cycles 150000000)

sim-board-iverilog: $(BUILD)/sim_board_iverilog/tb.vvp
$(BUILD)/sim_board_iverilog/tb.vvp: $(RTL) $(SOC) $(FPGA_TOP) tb/tb_board.v tb/tb_board_iverilog.v
	@mkdir -p $(BUILD)/sim_board_iverilog
	iverilog -g2005 -Wall -s tb_board_iverilog -o $@ tb/tb_board_iverilog.v tb/tb_board.v $(FPGA_TOP) $(SOC) $(RTL)

# The board design as RTL, with programs loaded through its bootloader over
# the UART at the real bit rate (scripts/run_board.py says what is tried).
board-test: sim-board sim-board-iverilog sim-vboard fallback-test
	python3 scripts/run_board.py --sim verilator --test full
	python3 scripts/run_board.py --sim verilator --test full --prog hello --march rv32im
	python3 scripts/run_board.py --sim iverilog --test quick
	@# The board's 32 KiB, all of it.
	python3 scripts/run_board.py --sim verilator --test load --prog memtest
	@# The design with HDMI: sw/fbtest loaded through the bootloader, its
	@# pictures decoded from the HDMI pins by a DVI receiver (tb/tb_vboard.v).
	python3 scripts/run_board.py --sim verilator --video --test load --prog fbtest
	@# The program that sends to the real board, against a stand-in for it.
	python3 scripts/test_upload.py
	@# The diagnostic design without a processor (tn9k_blinky.v), on Icarus.
	@mkdir -p $(BUILD)/sim_blinky
	iverilog -g2005 -o $(BUILD)/sim_blinky/tb.vvp tb/tb_blinky.v fpga/tangnano9k/tn9k_blinky.v
	vvp -n $(BUILD)/sim_blinky/tb.vvp | grep RESULT | tee $(BUILD)/sim_blinky/result.txt
	@grep -q "RESULT PASS" $(BUILD)/sim_blinky/result.txt

# The board demo (ROADMAP S7, begun): sw/monitor, a command line with a few
# small programs, on the SoC as RTL (both simulators, both instruction
# sets) and on the board design's RTL, loaded through its bootloader and
# typed at a byte at a time (scripts/run_board.py --test session).
board-demo: sim-soc sim-soc-iverilog sim-board $(BUILD)/sim_board_demo/Vtb_board
	python3 scripts/run_soc.py monitor --march rv32imac --max-cycles 40000000
	python3 scripts/run_soc.py monitor --max-cycles 40000000
	python3 scripts/run_soc.py monitor --march rv32imac --sim iverilog --max-cycles 40000000
	python3 scripts/run_board.py --test session --prog monitor
	@# The board demo's own design (tn9k_demo.v): the monitor started from its ROM.
	python3 scripts/run_board.py --fallback demo --test session --prog monitor --max-cycles 150000000

# Bitstream and report: build/fpga/tn9k.fs, build/fpga/summary.txt.
synth:
	python3 scripts/synth.py
	python3 scripts/synth.py --design video

# Not in check: the bitstream of the diagnostic design, for a board that
# shows no sign of life with the real one (docs/FPGA.md, "If nothing works").
FPGA_BIN := build/fpga-venv/bin
blinky:
	@mkdir -p build/fpga-blinky
	$(FPGA_BIN)/yowasp-yosys -q -l build/fpga-blinky/yosys.log -p "read_verilog fpga/tangnano9k/tn9k_blinky.v; synth_gowin -top tn9k_blinky -json build/fpga-blinky/blinky.json"
	$(FPGA_BIN)/yowasp-nextpnr-himbaechel-gowin --json build/fpga-blinky/blinky.json --write build/fpga-blinky/blinky_pnr.json \
		--device GW1NR-LV9QN88PC6/I5 --vopt family=GW1N-9C --vopt cst=fpga/tangnano9k/tn9k.cst --freq 27 > build/fpga-blinky/nextpnr.log 2>&1 || (tail -5 build/fpga-blinky/nextpnr.log; exit 1)
	$(FPGA_BIN)/gowin_pack -d GW1N-9C -o build/fpga-blinky/blinky.fs build/fpga-blinky/blinky_pnr.json
	@grep "Max frequency" build/fpga-blinky/nextpnr.log | tail -1
	@echo "blinky: build/fpga-blinky/blinky.fs"

# The same test on the netlist that synthesis wrote (LUTs, flip-flops, block
# RAMs with their contents), which is what place and route turns into the
# bitstream.
board-gate: synth
	@mkdir -p $(BUILD)/sim_board_gate
	@test -n "$(GOWIN_SIM)" || (echo "error: the Gowin simulation models were not found (scripts/setup.sh)"; exit 1)
	@# tb/gowin_bsram_sim.v comes first: its block RAM models take the place
	@# of the empty ones in yosys' file (hence -Wno-MODDUP).
	verilator --cc --exe -O2 -Wno-fatal -Wno-lint -Wno-style -Wno-TIMESCALEMOD -Wno-MODDUP --top-module tb_board -Mdir $(BUILD)/sim_board_gate -o Vtb_board \
		tb/tb_board.v build/fpga/tn9k_synth.v tb/gowin_bsram_sim.v $(GOWIN_SIM) $(abspath tb/sim_board.cpp) > $(BUILD)/sim_board_gate/verilate.log 2>&1 || (tail -30 $(BUILD)/sim_board_gate/verilate.log; exit 1)
	$(MAKE) -s -C $(BUILD)/sim_board_gate -f Vtb_board.mk -j $(NPROC) > $(BUILD)/sim_board_gate/compile.log 2>&1 || (tail -30 $(BUILD)/sim_board_gate/compile.log; exit 1)
	python3 scripts/run_board.py --sim gate --test full
	@# And the design with HDMI, the same way: its netlist with this
	@# project's models of the block RAM, PLL, clock divider and serialisers.
	@mkdir -p $(BUILD)/sim_vboard_gate
	verilator --cc --exe -O2 -Wno-fatal -Wno-lint -Wno-style -Wno-TIMESCALEMOD -Wno-MODDUP --top-module tb_vboard -Mdir $(BUILD)/sim_vboard_gate -o Vtb_vboard \
		$(TB_VIDEO) build/fpga-video/tn9k_synth.v tb/gowin_video_sim.v tb/gowin_bsram_sim.v $(GOWIN_SIM) $(abspath tb/sim_vboard.cpp) > $(BUILD)/sim_vboard_gate/verilate.log 2>&1 || (tail -30 $(BUILD)/sim_vboard_gate/verilate.log; exit 1)
	$(MAKE) -s -C $(BUILD)/sim_vboard_gate -f Vtb_vboard.mk -j $(NPROC) > $(BUILD)/sim_vboard_gate/compile.log 2>&1 || (tail -30 $(BUILD)/sim_vboard_gate/compile.log; exit 1)
	python3 scripts/run_board.py --sim gate --video --test load --prog fbtest

# ---------------------------------------------------------- the January kit
# january/START_HERE.md: the bring-up ladder for the day the board arrives.
# 'january-test' (in check): steps 1 to 3 in simulation, the proof that step
# 3's memory test reports injected faults, and that the prebuilt files in
# january/ are current. 'january': rebuild every bitstream and program
# there (commit the sources first: the manifests name the commit).
january-test:
	python3 scripts/january.py test
	python3 scripts/january.py prove
	python3 scripts/january.py verify

january: synth fallback-gate
	python3 scripts/january.py test
	python3 scripts/january.py build
	python3 scripts/january.py collect

mutants:
	python3 scripts/run_mutants.py

# Quick: does every mutant in tests/mutants.txt still match the RTL? (A
# mutant that no longer applies tests nothing.)
mutants-apply:
	python3 scripts/run_mutants.py --check
	python3 scripts/run_mutants.py --ooo --check

clean:
	rm -rf $(BUILD)

# rcc, the project's own C compiler (cc/, docs/CC.md; ROADMAP X2), built
# for the host. cc-test: every program in tests/cc/ compiled by rcc and by
# gcc, both run on the reference model as the SoC, must print the same;
# every program in tests/cc/errors/ must be refused with its message; and
# the operating system's shell sessions (scripts/os_session.py) and its
# graphics sessions (scripts/os_gfx.py, except the two that print free
# memory) must pass with os/bin's programs compiled by rcc; and rcc compiled by rcc, run as a
# program of the OS, must turn every test program into the same assembly
# as the host's rcc (scripts/cc_self_test.py).
# cc-mutants (not in check): every deliberate bug in tests/cc_mutants.txt,
# put into a copy of cc/, must make cc-test fail.
$(BUILD)/cc/rcc: cc/rcc.h cc/lex.c cc/parse.c cc/gen.c cc/opt.c cc/main.c
	@mkdir -p $(BUILD)/cc
	$(CC) -std=c99 -O2 -Wall -Wextra -Werror -o $@ cc/lex.c cc/parse.c cc/gen.c cc/opt.c cc/main.c
# RCC_SKIP: programs of os/bin to leave to gcc (none: rcc compiles all).
RCC_SKIP :=
cc-test: ref $(BUILD)/cc/rcc
	python3 scripts/cc_mutants.py --check
	python3 scripts/cc_test.py
	python3 scripts/os_session.py --rcc $(BUILD)/cc/rcc --rcc-skip=$(RCC_SKIP)
	python3 scripts/os_gfx.py --rcc $(BUILD)/cc/rcc --rcc-skip=$(RCC_SKIP)
	python3 scripts/cc_self_test.py
	python3 scripts/as_mutants.py --check
	python3 scripts/as_test.py
	python3 scripts/as_test.py --os
# The system's own assembler and linker for rcc's output (os/bin/as.c;
# ROADMAP W3, part 2; docs/CC.md, "Inside the system"). Both gates run its
# test: on the host its bytes must equal the GNU assembler's and linker's
# for rcc's assembly of every C file of cc/, tests/cc and os/bin and for
# tests/as/directed.s; inside the operating system on the model rcc and it
# build programs, which must print what /bin's print (make check: two
# programs in 4 MiB, half a minute; make check-long: seven, about five
# minutes). These targets are the same by hand.
as-test: $(BUILD)/cc/rcc
	python3 scripts/as_test.py

as-os-test: ref $(BUILD)/cc/rcc
	python3 scripts/as_test.py --os

# Not in check (four minutes): every bug of tests/as_mutants.txt put into
# as.c must make that test fail (the gates check that each still applies).
as-mutants: ref $(BUILD)/cc/rcc
	python3 scripts/as_mutants.py

# Not in check (rcc's CoreMark alone is 380 million cycles of simulation):
# rcc's code against gcc -O2's on the benchmarks that rcc can compile, on
# the pipeline's RTL, each result verified (docs/CC.md, "Against gcc").
cc-bench: $(BUILD)/cc/rcc sim-soc
	python3 scripts/cc_bench.py
cc-mutants: ref
	python3 scripts/cc_mutants.py
# cc-rtl: the OS's shell sessions with os/bin compiled by rcc, on the RTL
# of the SoC (the pipeline with supervisor mode) in Verilator.
cc-rtl: ref $(BUILD)/cc/rcc
	$(MAKE) --no-print-directory BUILD=$(BUILD)/os VEXTRA="$(OS_VEXTRA)" sim-soc
	python3 scripts/os_session.py --rcc $(BUILD)/cc/rcc --rcc-skip=$(RCC_SKIP) --on verilator

# The chip (roadmap X3, docs/CHIP.md): the SoC of the board's fallback
# without block RAM (asic/chip_top.v) synthesized to GF180MCU standard
# cells; the netlist runs the board's bootloader test with cell models
# that scripts/chip_cells.py writes from the Liberty file and proves equal
# to the PDK's own; scripts/chip_sta.py estimates its timing at three
# corners (no wires: there is no placement yet). Report: build/chip/report.txt.
CHIP_LIB := $(BUILD)/pdk/gf180mcuC/libs.ref/gf180mcu_fd_sc_mcu7t5v0
chip: ref
	python3 scripts/chip_pdk.py
	python3 -c "import sys; sys.path.insert(0, 'scripts'); import build_boot, pathlib; build_boot.build(512, 8, pathlib.Path('$(BUILD)/boot-lut'))"
	@mkdir -p $(BUILD)/chip $(BUILD)/sim_board_chip_gate
	$(BUILD)/fpga-venv/bin/yowasp-yosys -q -l $(BUILD)/chip/yosys.log asic/synth.ys > $(BUILD)/chip/yosys.out 2>&1 || (tail -20 $(BUILD)/chip/yosys.log; exit 1)
	python3 scripts/chip_cells.py --lib $(CHIP_LIB)/lib/gf180mcu_fd_sc_mcu7t5v0__tt_025C_5v00.lib --netlist $(BUILD)/chip/chip_synth.v --out $(BUILD)/chip/cells.v --check $(CHIP_LIB)/verilog
	rm -f $(BUILD)/sim_board_chip_gate/Vtb_board
	verilator --cc --exe -O2 -Wno-fatal -Wno-lint -Wno-style --top-module tb_board -GFALLBACK=2 -Mdir $(BUILD)/sim_board_chip_gate -o Vtb_board \
		tb/tb_board.v tb/chip_shim.v $(BUILD)/chip/chip_synth.v $(BUILD)/chip/cells.v $(abspath tb/sim_board.cpp) > $(BUILD)/sim_board_chip_gate/verilate.log 2>&1 || (tail -30 $(BUILD)/sim_board_chip_gate/verilate.log; exit 1)
	$(MAKE) -s -C $(BUILD)/sim_board_chip_gate -f Vtb_board.mk -j $(NPROC) > $(BUILD)/sim_board_chip_gate/compile.log 2>&1 || (tail -30 $(BUILD)/sim_board_chip_gate/compile.log; exit 1)
	python3 scripts/run_board.py --sim gate --fallback chip --test quick --max-cycles 3000000
	@# sw/chipcheck: every kind of instruction, a trap, CSRs, loads and stores
	@# of every width, in the chip's 512 bytes; its expected output must be
	@# the reference model's, and the netlist's must equal it.
	python3 scripts/chip_expected.py
	python3 scripts/run_board.py --sim gate --fallback chip --test load --prog chipcheck --march rv32imac --max-cycles 3000000
	python3 scripts/chip_report.py

# The second chip (roadmap X6, docs/CHIP.md, "The second chip"): the
# pipeline core and the GPU (asic/chip2_top.v, SOC_GPU), synthesized to
# GF180MCU cells with the core, the GPU, the RAM and the video device kept
# as blocks of their own (asic/synth2.ys). sw/chip2gpu has the GPU draw and
# prints the picture read back through the bus; its output must be the
# reference model's, on the RTL and on the netlist. About 15 minutes.
CHIP2_SRC := $(RTL) soc/rv32_soc.v soc/soc_bootrom.v soc/soc_bootrom_logic.v soc/soc_ram.v soc/soc_ram_banks.v soc/soc_ram_lut.v soc/soc_timer.v soc/soc_uart.v soc/soc_video.v $(GPU_RTL)
chip2: ref
	python3 scripts/chip_pdk.py
	python3 -c "import sys; sys.path.insert(0, 'scripts'); import build_boot, pathlib; build_boot.build(1024, 8, pathlib.Path('$(BUILD)/boot-chip2'))"
	python3 scripts/chip2_expected.py
	@mkdir -p $(BUILD)/chip2 $(BUILD)/sim_board_chip2 $(BUILD)/sim_board_chip2_gate
	rm -f $(BUILD)/sim_board_chip2/Vtb_board
	verilator --cc --exe -O2 -Wall -Wno-fatal -DSOC_GPU --top-module tb_board -GFALLBACK=2 -Mdir $(BUILD)/sim_board_chip2 -o Vtb_board \
		tb/tb_board.v tb/chip2_shim.v asic/chip2_top.v $(CHIP2_SRC) $(abspath tb/sim_board.cpp) > $(BUILD)/sim_board_chip2/verilate.log 2>&1 || (tail -30 $(BUILD)/sim_board_chip2/verilate.log; exit 1)
	$(MAKE) -s -C $(BUILD)/sim_board_chip2 -f Vtb_board.mk -j $(NPROC) > $(BUILD)/sim_board_chip2/compile.log 2>&1 || (tail -30 $(BUILD)/sim_board_chip2/compile.log; exit 1)
	python3 scripts/run_board.py --sim verilator --fallback chip2 --test load --prog chip2gpu --march rv32imac --max-cycles 6000000
	$(BUILD)/fpga-venv/bin/yowasp-yosys -q -l $(BUILD)/chip2/yosys.log asic/synth2.ys > $(BUILD)/chip2/yosys.out 2>&1 || (tail -20 $(BUILD)/chip2/yosys.log; exit 1)
	python3 scripts/chip_cells.py --lib $(CHIP_LIB)/lib/gf180mcu_fd_sc_mcu7t5v0__tt_025C_5v00.lib --netlist $(BUILD)/chip2/chip2_synth.v --out $(BUILD)/chip2/cells.v --check $(CHIP_LIB)/verilog
	rm -f $(BUILD)/sim_board_chip2_gate/Vtb_board
	verilator --cc --exe -O2 -Wno-fatal -Wno-lint -Wno-style --top-module tb_board -GFALLBACK=2 -Mdir $(BUILD)/sim_board_chip2_gate -o Vtb_board \
		tb/tb_board.v tb/chip2_shim.v $(BUILD)/chip2/chip2_synth.v $(BUILD)/chip2/cells.v $(abspath tb/sim_board.cpp) > $(BUILD)/sim_board_chip2_gate/verilate.log 2>&1 || (tail -30 $(BUILD)/sim_board_chip2_gate/verilate.log; exit 1)
	$(MAKE) -s -C $(BUILD)/sim_board_chip2_gate -f Vtb_board.mk -j $(NPROC) > $(BUILD)/sim_board_chip2_gate/compile.log 2>&1 || (tail -30 $(BUILD)/sim_board_chip2_gate/compile.log; exit 1)
	python3 scripts/run_board.py --sim gate --fallback chip2 --test quick --max-cycles 3000000
	python3 scripts/run_board.py --sim gate --fallback chip2 --test load --prog chip2gpu --march rv32imac --max-cycles 6000000
	python3 scripts/chip2_report.py

# The layout flow's self-test (in the gate, about 2 minutes): asic/selftest.v,
# a small block, through the same synthesis steps, asic/layout.tcl, the GDS,
# the design-rule check and LVS, which must pass; then faults put into the
# GDS and the schematic, which they must catch (scripts/chip_selftest.py);
# and the Netgen netlists' preparation on small netlists (scripts/lvs_prepare_test.py).
chip-layout-selftest:
	python3 scripts/chip_pdk.py --signoff
	python3 scripts/chip_tools.py
	python3 scripts/chip_selftest.py
	python3 scripts/lvs_prepare_test.py

# The pad ring's check (roadmap X7, docs/CHIP.md, "The pad ring"; in
# check-long, about 25 minutes on two threads): the self-test block inside
# the PDK's pad cells, with the antenna rounds; the router clean, antenna 0,
# LVS with the pads (wells and the substrate's tie included) must match,
# and must fail with the supply pads' straps to the core cut, without the
# well taps, and with the substrate taps' contacts cut; then metal fill and
# the PDK's DRC deck with its connectivity rules, its density deck and its
# antenna deck on the filled layout, each 0.
chip-padring-check:
	python3 scripts/chip_pdk.py --io
	python3 scripts/chip_pdk.py --signoff
	python3 scripts/chip_tools.py
	python3 scripts/chip_padproto.py --diodes --check --signoff

# The chip's layout (roadmap X3, docs/CHIP.md): OpenROAD from conda
# (scripts/chip_tools.py) on the netlist of `make chip`; then the GDS, the
# design-rule check and LVS with KLayout (apt), and the routed netlist
# through the same two bootloader tests as the synthesized one.
# About 1 h 40 min with NPROC=2 beside the gate (2026-12-10): OpenROAD 24
# minutes, DRC 22, LVS 46 (extraction 6, comparison 40), simulations 2.
# The two pictures of the layout in docs/ (docs/CHIP.md), from the GDS that
# `make chip-layout` left; KLayout, a few seconds.
chip-pictures:
	python3 scripts/chip_layout.py pictures

chip-layout: chip
	python3 scripts/chip_tools.py
	python3 scripts/chip_pdk.py --signoff
	python3 scripts/chip_layout.py run --threads $(NPROC)
	@mkdir -p $(BUILD)/sim_board_chip_layout_gate
	python3 scripts/chip_cells.py --lib $(CHIP_LIB)/lib/gf180mcu_fd_sc_mcu7t5v0__tt_025C_5v00.lib --netlist $(BUILD)/chip_layout/chip_layout.v --out $(BUILD)/chip_layout/cells.v --check $(CHIP_LIB)/verilog
	rm -f $(BUILD)/sim_board_chip_layout_gate/Vtb_board
	verilator --cc --exe -O2 -Wno-fatal -Wno-lint -Wno-style --top-module tb_board -GFALLBACK=2 -Mdir $(BUILD)/sim_board_chip_layout_gate -o Vtb_board \
		tb/tb_board.v tb/chip_shim.v $(BUILD)/chip_layout/chip_layout.v $(BUILD)/chip_layout/cells.v $(abspath tb/sim_board.cpp) > $(BUILD)/sim_board_chip_layout_gate/verilate.log 2>&1 || (tail -30 $(BUILD)/sim_board_chip_layout_gate/verilate.log; exit 1)
	$(MAKE) -s -C $(BUILD)/sim_board_chip_layout_gate -f Vtb_board.mk -j $(NPROC) > $(BUILD)/sim_board_chip_layout_gate/compile.log 2>&1 || (tail -30 $(BUILD)/sim_board_chip_layout_gate/compile.log; exit 1)
	python3 scripts/run_board.py --sim gate --fallback chip_layout --test quick --max-cycles 3000000 > $(BUILD)/chip_layout/sim1.txt || (cat $(BUILD)/chip_layout/sim1.txt; exit 1)
	python3 scripts/run_board.py --sim gate --fallback chip_layout --test load --prog chipcheck --march rv32imac --max-cycles 3000000 > $(BUILD)/chip_layout/sim2.txt || (cat $(BUILD)/chip_layout/sim2.txt; exit 1)
	cat $(BUILD)/chip_layout/sim1.txt $(BUILD)/chip_layout/sim2.txt > $(BUILD)/chip_layout/sims.txt
	python3 scripts/chip_layout.py report
	python3 scripts/chip_transistors.py --chip chip

# The neural engine as a chip of its own (roadmap N2, docs/CHIP.md, "The
# neural engine"): npu/npu.v at N=8 with memories of 1 KiB (A 32 x 8 bytes,
# W 64 x 8, O 8 x 32), synthesized to GF180MCU cells (asic/synth_npu.ys);
# the netlist runs the engine's own cases (scripts/npu_test.py --netlist:
# directed, shapes made to fit, random; the bus granting at once and
# refusing about half). About 10 minutes.
NPU_CHIP_AW := 5 6 3
npu-chip:
	python3 scripts/chip_pdk.py
	@mkdir -p $(BUILD)/npu_chip
	$(BUILD)/fpga-venv/bin/yowasp-yosys -q -l $(BUILD)/npu_chip/yosys.log asic/synth_npu.ys > $(BUILD)/npu_chip/yosys.out 2>&1 || (tail -20 $(BUILD)/npu_chip/yosys.log; exit 1)
	python3 scripts/chip_cells.py --lib $(CHIP_LIB)/lib/gf180mcu_fd_sc_mcu7t5v0__tt_025C_5v00.lib --netlist $(BUILD)/npu_chip/npu_synth.v --out $(BUILD)/npu_chip/cells.v --check $(CHIP_LIB)/verilog
	python3 scripts/npu_test.py --netlist $(BUILD)/npu_chip/npu_synth.v --cells $(BUILD)/npu_chip/cells.v --aw $(NPU_CHIP_AW) --random 6 --build $(BUILD)/npu_chip/sim

# Its layout: as chip2-layout, with each of the 64 units, the three
# memories and the control in a region of its own (scripts/npu_regions.py,
# asic/regions_npu.tcl); the routed netlist runs the same cases;
# docs/npu-layout.png (make npu-pictures) names the regions.
npu-pictures:
	python3 scripts/chip_layout.py --chip npu pictures

npu-chip-layout: npu-chip
	python3 scripts/chip_tools.py
	python3 scripts/chip_pdk.py --signoff
	# Hold repaired again after the global route (N2's timing, 2026-12-17);
	# net672: the one net whose extraction is in pieces (docs/CHIP.md).
	python3 scripts/chip_layout.py --chip npu run --threads $(NPROC) --hold-grt-margin 0.15 --partial-net net672
	python3 scripts/chip_cells.py --lib $(CHIP_LIB)/lib/gf180mcu_fd_sc_mcu7t5v0__tt_025C_5v00.lib --netlist $(BUILD)/npu_layout/chip_layout.v --out $(BUILD)/npu_layout/cells.v --check $(CHIP_LIB)/verilog
	python3 scripts/npu_test.py --netlist $(BUILD)/npu_layout/chip_layout.v --cells $(BUILD)/npu_layout/cells.v --aw $(NPU_CHIP_AW) --random 6 --build $(BUILD)/npu_layout/sim > $(BUILD)/npu_layout/sims.txt || (cat $(BUILD)/npu_layout/sims.txt; exit 1)
	python3 scripts/chip_layout.py --chip npu report
	python3 scripts/chip_transistors.py --chip npu

# The second chip's layout (roadmap X6, docs/CHIP.md, "The second chip"):
# as chip-layout, on the netlist of make chip2, with each block placed in
# a region of its own (asic/regions2.tcl); the routed netlist runs the same
# two tests as the synthesized one; docs/chip2-layout.png names the regions.
# The transistors of each laid-out chip, from the layout's extraction and
# from the routed netlist times the PDK's cell netlists (they must agree),
# and an estimate with the memories as 6-transistor SRAM; seconds, after
# make chip-layout and make chip2-layout (docs/CHIP.md, "How many transistors").
chip-transistors:
	python3 scripts/chip_transistors.py --chip chip
	python3 scripts/chip_transistors.py --chip chip2

chip2-pictures:
	python3 scripts/chip_layout.py --chip chip2 pictures

chip2-layout: chip2
	python3 scripts/chip_tools.py
	python3 scripts/chip_pdk.py --signoff
	python3 scripts/chip_layout.py --chip chip2 run --threads $(NPROC)
	@mkdir -p $(BUILD)/sim_board_chip2_layout_gate
	python3 scripts/chip_cells.py --lib $(CHIP_LIB)/lib/gf180mcu_fd_sc_mcu7t5v0__tt_025C_5v00.lib --netlist $(BUILD)/chip2_layout/chip_layout.v --out $(BUILD)/chip2_layout/cells.v --check $(CHIP_LIB)/verilog
	rm -f $(BUILD)/sim_board_chip2_layout_gate/Vtb_board
	verilator --cc --exe -O2 -Wno-fatal -Wno-lint -Wno-style --top-module tb_board -GFALLBACK=2 -Mdir $(BUILD)/sim_board_chip2_layout_gate -o Vtb_board \
		tb/tb_board.v tb/chip2_shim.v $(BUILD)/chip2_layout/chip_layout.v $(BUILD)/chip2_layout/cells.v $(abspath tb/sim_board.cpp) > $(BUILD)/sim_board_chip2_layout_gate/verilate.log 2>&1 || (tail -30 $(BUILD)/sim_board_chip2_layout_gate/verilate.log; exit 1)
	$(MAKE) -s -C $(BUILD)/sim_board_chip2_layout_gate -f Vtb_board.mk -j $(NPROC) > $(BUILD)/sim_board_chip2_layout_gate/compile.log 2>&1 || (tail -30 $(BUILD)/sim_board_chip2_layout_gate/compile.log; exit 1)
	python3 scripts/run_board.py --sim gate --fallback chip2_layout --test quick --max-cycles 3000000 > $(BUILD)/chip2_layout/sim1.txt || (cat $(BUILD)/chip2_layout/sim1.txt; exit 1)
	python3 scripts/run_board.py --sim gate --fallback chip2_layout --test load --prog chip2gpu --march rv32imac --max-cycles 6000000 > $(BUILD)/chip2_layout/sim2.txt || (cat $(BUILD)/chip2_layout/sim2.txt; exit 1)
	cat $(BUILD)/chip2_layout/sim1.txt $(BUILD)/chip2_layout/sim2.txt > $(BUILD)/chip2_layout/sims.txt
	python3 scripts/chip_layout.py --chip chip2 report
	python3 scripts/chip_transistors.py --chip chip2
