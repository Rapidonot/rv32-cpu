#!/usr/bin/env python3
"""build/chip2/report.txt for make chip2 (roadmap X6, docs/CHIP.md): the
second chip's cells and area, block by block (from yosys' stat at the
typical corner), and the timing estimate of scripts/chip_sta.py at three
corners on the flat copy of its netlist."""
import re
import subprocess
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
LIB = ROOT / "build/pdk/gf180mcuC/libs.ref/gf180mcu_fd_sc_mcu7t5v0/lib"
NET = ROOT / "build/chip2/chip2_flat.v"
CORNERS = ["tt_025C_5v00", "ss_125C_4v50", "ff_n40C_5v50"]
BLOCKS = [("rv32_core", "the core (RV32IMAC pipeline)"),
          ("gpu", "the GPU, with its 32 x 16 x 16-bit depth buffer"),
          ("soc_ram_lut", "the RAM, 1 KiB"),
          ("soc_video", "the video device, with its 32 x 16 x 4-bit framebuffer"),
          ("chip2_top", "the rest: bus, boot ROM, UART, timer, GPIO, reset")]

stat = (ROOT / "build/chip2/stat.txt").read_text()
sections = re.split(r"^=== (.*?) ===$", stat, flags=re.M)
mods = {}
for name, body in zip(sections[1::2], sections[2::2]):
    if name == "design hierarchy":
        continue
    cells = int(re.search(r"^\s*(\d+)\s+\S+\s+cells\s*$", body, re.M).group(1))
    area = float(re.search(r"Chip area for module '.*?': ([\d.]+)", body).group(1))
    flops = sum(int(n) for n in re.findall(r"^\s*(\d+)\s+\S+\s+gf180mcu_fd_sc_mcu7t5v0__df\w+", body, re.M))
    mods[name.split("\\")[-1]] = (cells, flops, area)
lines = ["GF180MCU (gf180mcuC, gf180mcu_fd_sc_mcu7t5v0), asic/chip2_top.v after synthesis:"]
tc = tf = ta = 0
for key, what in BLOCKS:
    c, f, a = mods[key]
    tc, tf, ta = tc + c, tf + f, ta + a
    lines.append(f"  {c:6d} cells, {f:5d} flip-flops, {a / 1e6:.3f} mm2  {what}")
lines.append(f"  {tc:6d} cells, {tf:5d} flip-flops, {ta / 1e6:.3f} mm2  in all (cell area, not the die)")
for c in CORNERS:
    r = subprocess.run([sys.executable, str(ROOT / "scripts/chip_sta.py"), "--lib",
                        str(LIB / f"gf180mcu_fd_sc_mcu7t5v0__{c}.lib"), "--netlist", str(NET)],
                       capture_output=True, text=True)
    if r.returncode:
        # It refuses a netlist with a combinational loop. The flat copy of
        # this one has some, which the first chip's netlist does not
        # (docs/CHIP.md, "The second chip"); the timing is OpenSTA's after
        # the layout.
        lines.append(f"  {c}: no estimate: " + (r.stdout + r.stderr).strip().splitlines()[-1])
        continue
    lines.append("  " + r.stdout.splitlines()[0])
out = "\n".join(lines) + "\n"
(ROOT / "build/chip2/report.txt").write_text(out)
print(out, end="")
