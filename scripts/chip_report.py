#!/usr/bin/env python3
"""build/chip/report.txt for make chip: the chip's cells and area (from
yosys' stat at the typical corner) and the timing estimate of
scripts/chip_sta.py at three corners."""
import re
import subprocess
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
LIB = ROOT / "build/pdk/gf180mcuC/libs.ref/gf180mcu_fd_sc_mcu7t5v0/lib"
NET = ROOT / "build/chip/chip_synth.v"
CORNERS = ["tt_025C_5v00", "ss_125C_4v50", "ff_n40C_5v50"]

stat = (ROOT / "build/chip/stat.txt").read_text()
cells = int(re.search(r"^\s*(\d+)\s+\S+\s+cells\s*$", stat, re.M).group(1))
area = float(re.search(r"Chip area for module '\\chip_top': ([\d.]+)", stat).group(1))
seq = float(re.search(r"used for sequential elements: ([\d.]+)", stat).group(1))
flops = sum(int(n) for n, c in re.findall(r"^\s*(\d+)\s+\S+\s+gf180mcu_fd_sc_mcu7t5v0__(df\w+)", stat, re.M))
lines = [f"GF180MCU (gf180mcuC, gf180mcu_fd_sc_mcu7t5v0), asic/chip_top.v after synthesis:",
         f"  {cells} cells, {flops} of them flip-flops; cell area {area / 1e6:.3f} mm2 "
         f"({seq / area * 100:.0f}% flip-flops)"]
for c in CORNERS:
    r = subprocess.run([sys.executable, str(ROOT / "scripts/chip_sta.py"), "--lib",
                        str(LIB / f"gf180mcu_fd_sc_mcu7t5v0__{c}.lib"), "--netlist", str(NET)],
                       capture_output=True, text=True, check=True)
    lines.append("  " + r.stdout.splitlines()[0])
lines.append("  No layout: placement, routing and sign-off timing need OpenROAD (docs/CHIP.md).")
out = "\n".join(lines) + "\n"
(ROOT / "build/chip/report.txt").write_text(out)
print(out, end="")
