#!/usr/bin/env python3
"""Size of a core as six-input LUTs, flip-flops and bits of memory ('make pe-synth-stat').

Usage: scripts/synth_mem.py <label> <out-dir> <verilog files...>

Roadmap X11 (docs/MP.md, "Fast cores and small cores"): what a fast core
costs beside a small one. scripts/synth_lut6.py counts a core with every
memory as flip-flops, and yosys does not finish that on the out-of-order
core as it is now (its caches and predictor tables are hundreds of
thousands of bits). Here the memories stay memories:

    hierarchy; proc; flatten; opt; fsm; wreduce; peepopt; alumacc;
    memory -nomap; opt -full; techmap; abc -lut 6; stat

(the passes of `synth` without `share` and without `memory_map`), with PMP_ENTRIES=4 and MUL_FAST=1, on
rv32_core. Printed: LUT cells, flip-flops, and the memories that were
left, in bits (words x width, summed). Arrays that the Verilog front end
turns into registers by itself (it says which in its log) are among the
flip-flops.

What it is: a technology-independent count for comparing the two cores.
What it is not: a fit. No carry chain or multiplier block is used, a
memory's bits say nothing about its ports (several of these are read
without a clock, which no block RAM does), nothing is placed or routed,
and nothing is known about the clock frequency.

Uses the yosys scripts/synth_lut6.py uses (build/fpga-venv/bin/yowasp-yosys,
0.71 when this was written, or $YOSYS). Ubuntu 24.04's yosys 0.33 was
tried first on the out-of-order core: it ran out of memory in `share`,
and without that pass had 11.8 GB in use after `techmap` when it was
stopped.
"""
import os
import re
import subprocess
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
YOSYS = os.environ.get("YOSYS", str(ROOT / "build/fpga-venv/bin/yowasp-yosys"))
PASSES = ("chparam -set PMP_ENTRIES 4 -set MUL_FAST 1 rv32_core; hierarchy -top rv32_core; proc; flatten; "
          "opt_expr; opt_clean; opt -nodffe -nosdff; fsm; opt; wreduce; peepopt; opt_clean; alumacc; opt; "
          "memory -nomap; opt_clean; opt -fast -full; techmap; opt -fast; abc -lut 6; opt_clean")


def main():
    if len(sys.argv) < 4:
        sys.exit(__doc__)
    label, out = sys.argv[1], Path(sys.argv[2])
    files = sys.argv[3:]
    out.mkdir(parents=True, exist_ok=True)
    rel = os.path.relpath(out.resolve(), ROOT)
    script = (f"read_verilog {' '.join(files)}; {PASSES}; tee -o {rel}/stat.txt stat; "
              f"dump -o {rel}/mem.txt t:$mem_v2")
    r = subprocess.run([YOSYS, "-q", "-l", f"{rel}/yosys.log", "-p", script],
                       cwd=ROOT, capture_output=True, text=True)
    if r.returncode != 0:
        sys.exit(f"error: yosys failed for {label}:\n{(r.stdout + r.stderr)[-2000:]}")
    cells = {}
    for line in open(ROOT / rel / "stat.txt"):
        m = re.match(r"\s+(\$\S+)\s+(\d+)\s*$", line) or re.match(r"\s+(\d+)\s+(\$\S+)\s*$", line)
        if m:
            a, b = m.groups()
            name, n = (b, int(a)) if a.isdigit() else (a, int(b))
            cells[name] = n
    luts = cells.get("$lut", 0)
    ffs = sum(n for name, n in cells.items() if "DFF" in name)
    other = {k: v for k, v in cells.items() if k not in ("$lut", "$mem_v2", "$scopeinfo") and "DFF" not in k}
    # (dump writes each memory cell with its parameters: words and width.)
    text = open(ROOT / rel / "mem.txt").read()
    sizes = [int(x) for x in re.findall(r"parameter \\SIZE (\d+)", text)]
    widths = [int(x) for x in re.findall(r"parameter \\WIDTH (\d+)", text)]
    mems = [a * b for a, b in zip(sizes, widths)] if len(sizes) == len(widths) else []
    if not luts or not ffs or len(mems) != cells.get("$mem_v2", 0):
        sys.exit(f"error: no LUTs or flip-flops, or the memories do not add up, in {rel}/stat.txt")
    print(f"Size, {label} (yosys, abc -lut 6; PMP_ENTRIES=4, MUL_FAST=1; memories kept as memories, "
          f"no carry or multiplier cells): {luts} LUT6 cells, {ffs} flip-flops, "
          f"{len(mems)} memories of {sum(mems)} bits together"
          + (f", other cells {other}" if other else ""))


if __name__ == "__main__":
    main()
