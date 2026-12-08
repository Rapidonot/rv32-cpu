#!/usr/bin/env python3
"""Size of a core as generic six-input LUTs and flip-flops ('make ooo-synth-stat').

Usage: scripts/synth_lut6.py <label> <out-dir> <verilog files...>

Runs yosys (the one scripts/synth.py uses: build/fpga-venv/bin/yowasp-yosys,
or $YOSYS) on rv32_core with PMP_ENTRIES=4 and MUL_FAST=1:

    synth -top rv32_core -flatten; abc -lut 6; opt_clean; stat

and prints one line: LUT cells and flip-flops. This is technology-independent
mapping, for comparing designs with each other and for saying roughly how
large an FPGA with six-input LUTs would have to be. It is not a fit: no
block RAM, distributed RAM, carry chain or multiplier block is used (every
memory is flip-flops and multiplexers, the multiplier is LUTs), nothing is
placed or routed, and nothing is known about the clock frequency.

The yosys that Ubuntu 24.04 packages (0.33) needs more than 14 GB for the
out-of-order core and was killed; 0.71 does it in about 1 GB.
"""
import os
import re
import subprocess
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
YOSYS = os.environ.get("YOSYS", str(ROOT / "build/fpga-venv/bin/yowasp-yosys"))


def main():
    if len(sys.argv) < 4:
        sys.exit(__doc__)
    label, out = sys.argv[1], Path(sys.argv[2])
    files = sys.argv[3:]
    out.mkdir(parents=True, exist_ok=True)
    # Paths relative to the repository: the WebAssembly yosys sees only
    # the directory it is started in.
    rel = os.path.relpath(out.resolve(), ROOT)
    stat = f"{rel}/stat6.txt"
    script = (f"read_verilog {' '.join(files)}; "
              "chparam -set PMP_ENTRIES 4 -set MUL_FAST 1 rv32_core; "
              "synth -top rv32_core -flatten; abc -lut 6; opt_clean; "
              f"tee -o {stat} stat")
    r = subprocess.run([YOSYS, "-q", "-l", f"{rel}/yosys6.log", "-p", script],
                       cwd=ROOT, capture_output=True, text=True)
    if r.returncode != 0:
        sys.exit(f"error: yosys failed for {label}:\n{(r.stdout + r.stderr)[-2000:]}")
    cells = {}
    for line in open(ROOT / stat):
        m = re.match(r"\s+(\d+)\s+(\$\S+)\s*$", line) or re.match(r"\s+(\$\S+)\s+(\d+)\s*$", line)
        if m:
            a, b = m.groups()
            name, n = (b, int(a)) if a.isdigit() else (a, int(b))
            cells[name] = n
    luts = cells.get("$lut", 0)
    ffs = sum(n for name, n in cells.items() if "DFF" in name)
    other = {k: v for k, v in cells.items() if k != "$lut" and "DFF" not in k and k != "$scopeinfo"}
    if not luts or not ffs:
        sys.exit(f"error: no LUTs or flip-flops in {stat}")
    print(f"Size, {label} (yosys synth and abc -lut 6; PMP_ENTRIES=4, MUL_FAST=1; "
          f"memories as flip-flops, no RAM, carry or multiplier cells): "
          f"{luts} LUT6 cells, {ffs} flip-flops"
          + (f", other cells {other}" if other else ""))


if __name__ == "__main__":
    main()
