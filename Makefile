# rv32-cpu build and test entry points.
#
#   make check   the gate: lint + every test suite on both simulators.
#                A milestone is only done when this passes.
#   make isa     ISA tests on Verilator        make isa-iverilog   same on Icarus
#   make lint    Verilator lint, warnings are errors
#   make clean

RTL      := $(wildcard rtl/*.v)
TB       := tb/tb_top.v
NPROC    := $(shell nproc 2>/dev/null || sysctl -n hw.ncpu 2>/dev/null || echo 4)
VFLAGS   := -Wall -Wno-fatal --top-module tb_top

.PHONY: check lint sim sim-iverilog isa isa-iverilog clean

check: lint isa isa-iverilog
	@echo "CHECK PASSED"

lint:
	verilator --lint-only -Wall --top-module rv32_core $(RTL)

sim: build/sim/Vtb_top
build/sim/Vtb_top: $(RTL) $(TB) tb/sim_main.cpp
	@mkdir -p build/sim
	verilator --cc --exe --build -j $(NPROC) -O2 $(VFLAGS) -Mdir build/sim -o Vtb_top \
		$(TB) $(RTL) $(abspath tb/sim_main.cpp) > build_sim.log 2>&1 || (cat build_sim.log; rm -f build_sim.log; exit 1)
	@rm -f build_sim.log

sim-iverilog: build/sim_iverilog/tb.vvp
build/sim_iverilog/tb.vvp: $(RTL) $(TB) tb/tb_iverilog.v
	@mkdir -p build/sim_iverilog
	iverilog -g2005 -Wall -s tb_iverilog -o $@ tb/tb_iverilog.v $(TB) $(RTL)

isa: sim
	python3 scripts/run_isa_tests.py --sim verilator

isa-iverilog: sim-iverilog
	python3 scripts/run_isa_tests.py --sim iverilog

clean:
	rm -rf build
