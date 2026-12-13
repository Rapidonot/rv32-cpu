#!/usr/bin/env python3
"""Run the benchmarks on the simulated SoC and print the scores.

Usage: scripts/bench.py [--sim-dir DIR] [--label TEXT]

Dhrystone (the vendored, unmodified source in third_party/riscv-tests/
benchmarks/dhrystone, built by scripts/run_soc.py with the flags in
sw/dhrystone/build.txt) runs on the Verilator model of the SoC. The run only
counts if the program's output matches sw/dhrystone/expected.txt, which
includes the benchmark's own list of final values against what they "should
be". The score comes from the exact cycle count the program reports for its
timed region (mcycle, read just inside it):

    Dhrystones per second per MHz = 1,000,000 * runs / cycles
    DMIPS/MHz                     = that / 1757

(1757 Dhrystones per second is the VAX 11/780, the 1 MIPS reference.)
CoreMark (third_party/coremark, unmodified, with the port in sw/coremark)
runs 100 iterations; its output must match sw/coremark/expected.txt, which
includes the benchmark's own "Correct operation validated" and its CRCs.
Printed: iterations per second per MHz = 1,000,000 * iterations / cycles,
from the "Total ticks" the program reports (ticks are clock cycles). That
is the quantity usually quoted as CoreMark/MHz, but it is NOT a reportable
CoreMark score: EEMBC's run rules (third_party/coremark/README.md) require
a run of at least ten seconds on the real system, and this is a few million
cycles of simulation.

After that come the small benchmarks listed in sw/rvbench/
benchmarks.txt (also vendored and unmodified). Each verifies its own result
and must exit with 0; for those only cycle and instruction counts of the
measured region are printed, since they have no score of their own.

These are simulation figures: cycles, not seconds. They say nothing about
the clock frequency the design reaches on the FPGA.
"""
import argparse
import re
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import run_soc  # noqa: E402

RUNS = 500      # NUMBER_OF_RUNS in the vendored dhrystone.h


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--sim-dir", default=None, help="directory holding Vtb_soc (default: build/sim_soc)")
    ap.add_argument("--label", default="SoC as built by default")
    ap.add_argument("--march", default="rv32im", help="rv32im (default) or rv32imac (compressed code)")
    ap.add_argument("--config", default="", metavar="NAME",
                    help="check the cycle counts against the budgets for this "
                         "configuration in tests/perf_budget.txt")
    ap.add_argument("--measure", action="store_true",
                    help="also print 'MEASURED <config> <benchmark> <cycles>' lines, "
                         "from which tests/perf_budget.txt is written")
    a = ap.parse_args()

    # Cycle budgets: "<config> <benchmark> <max cycles>". A performance
    # feature that stops working does not change any result, only the cycle
    # counts; this is what makes the gate notice.
    budgets = {}
    for line in (run_soc.isa.ROOT / "tests/perf_budget.txt").read_text().splitlines():
        f = line.split("#", 1)[0].split()
        if len(f) == 3 and f[0] == a.config:
            budgets[f[1]] = int(f[2])
    over = []

    def budget(name, cycles):
        if a.measure:
            print(f"MEASURED {a.config} {name} {cycles}")
        if name in budgets and cycles > budgets[name]:
            over.append(f"{name}: {cycles} cycles, budget {budgets[name]}")
        budgets.pop(name, None)

    result, output, size, problems = run_soc.run_program(
        "dhrystone", "verilator", sim_dir=Path(a.sim_dir) if a.sim_dir else None, march=a.march)
    m = re.search(r"^BENCH cycles=(\d+) instret=(\d+)$", output, re.M)
    if not m:
        problems.append("no BENCH line in the output")
    if f"Trying {RUNS} runs" not in output:
        problems.append(f"the benchmark did not make {RUNS} runs")
    if problems:
        print(f"Dhrystone ({a.label}): FAILED")
        for p in problems:
            print("  " + p)
        sys.exit(1)
    cycles, instret = int(m.group(1)), int(m.group(2))
    per_mhz = 1e6 * RUNS / cycles
    print(f"Dhrystone ({a.label}): {RUNS} runs, output verified; "
          f"{cycles / RUNS:.1f} cycles and {instret / RUNS:.1f} instructions per run "
          f"({cycles / instret:.2f} cycles per instruction); "
          f"{per_mhz:.0f} Dhrystones/s per MHz = {per_mhz / 1757:.3f} DMIPS/MHz; "
          f"program {size} bytes")
    budget("dhrystone", cycles)

    failed = False
    result, output, size, problems = run_soc.run_program(
        "coremark", "verilator", max_cycles=200_000_000,
        sim_dir=Path(a.sim_dir) if a.sim_dir else None, march=a.march)
    ticks = re.search(r"^Total ticks      : (\d+)$", output, re.M)
    iters = re.search(r"^Iterations       : (\d+)$", output, re.M)
    if problems or not ticks or not iters:
        failed = True
        print(f"CoreMark ({a.label}): FAILED: " + "; ".join(problems or ["no tick count"]).replace("\n", " "))
    else:
        t, n = int(ticks.group(1)), int(iters.group(1))
        print(f"CoreMark ({a.label}): {n} iterations in simulation, output verified; "
              f"{t / n:.0f} cycles per iteration = {1e6 * n / t:.3f} iterations/s per MHz "
              f"(not a reportable CoreMark score: the run is too short); program {size} bytes")
        budget("coremark", t)

    names = [l.split("#", 1)[0].strip() for l in (run_soc.SW / "rvbench/benchmarks.txt").read_text().splitlines()]
    for name in filter(None, names):
        result, output, _, problems = run_soc.run_program(
            f"rvbench:{name}", "verilator", max_cycles=50_000_000,
            sim_dir=Path(a.sim_dir) if a.sim_dir else None, march=a.march)
        m = re.search(r"^BENCH cycles=(\d+) instret=(\d+)$", output, re.M)
        if problems or not m:
            failed = True
            print(f"  {name:9} FAILED: " + "; ".join(problems or ["no BENCH line"]).replace("\n", " "))
            continue
        cycles, instret = int(m.group(1)), int(m.group(2))
        print(f"  {name:9} result verified; {cycles:8} cycles, {instret:8} instructions, "
              f"{cycles / instret:.2f} cycles per instruction")
        budget(name, cycles)
    # This project's own: sw/calls (calls and returns around branches that
    # cannot be predicted) and sw/returns (short calls whose returns only a
    # return stack predicts); their sources say why they exist. Likewise
    # sw/aliases (loads that go ahead of a store to their word) and
    # sw/devstores (stores to a device, one instruction apart).
    for name in ("calls", "returns", "aliases", "devstores"):
        result, output, _, problems = run_soc.run_program(
            name, "verilator", max_cycles=50_000_000,
            sim_dir=Path(a.sim_dir) if a.sim_dir else None, march=a.march)
        m = re.search(r"^BENCH cycles=(\d+) instret=(\d+)$", output, re.M)
        if problems or not m:
            failed = True
            print(f"  {name:9} FAILED: " + "; ".join(problems or ["no BENCH line"]).replace("\n", " "))
            continue
        cycles, instret = int(m.group(1)), int(m.group(2))
        print(f"  {name:9} result verified; {cycles:8} cycles, {instret:8} instructions, "
              f"{cycles / instret:.2f} cycles per instruction")
        budget(name, cycles)
    for line in over:
        print(f"  OVER BUDGET ({a.config}) {line}")
    for name in budgets:
        print(f"  OVER BUDGET ({a.config}) {name}: in tests/perf_budget.txt but not measured")
    sys.exit(1 if failed or over or budgets else 0)


if __name__ == "__main__":
    main()
