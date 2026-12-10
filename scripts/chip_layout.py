#!/usr/bin/env python3
"""The chip's layout (roadmap X3; make chip-layout, docs/CHIP.md).

    chip_layout.py run      OpenROAD (asic/layout.tcl): floorplan, power grid,
                            placement, clock tree, routing, filler, parasitics,
                            timing at three corners; KLayout: the GDS with the
                            cells' layout (asic/def2gds.py) and pictures; the
                            design-rule check (chip_drc.py) and layout versus
                            schematic (chip_lvs.py)
    chip_layout.py check    only the steps after OpenROAD (GDS, DRC, LVS)
    chip_layout.py pictures the two pictures of docs/CHIP.md into docs/, from
                            the GDS that `run` left (make chip-pictures)
    chip_layout.py report   build/chip_layout/report.txt from what `run` and
                            the simulations of the routed netlist left

Everything is under build/chip_layout. `run` fails if a step fails to run,
if the routed design is not complete (unrouted nets, cells not placed) or if
LVS does not match; the counts of remaining violations (design rules,
antenna, timing) are reported as they are, not failed on.
"""
import argparse
import os
import re
import subprocess
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
BUILD = ROOT / "build"
OUT = BUILD / "chip_layout"
PDK = BUILD / "pdk/gf180mcuC"
OPENROAD = BUILD / "eda/env/bin/openroad"
PERIOD = 40.0       # ns: the clock the layout is built for (25 MHz)
UTIL = 30           # % of the core area filled with cells (40 routes worse: docs/CHIP.md)
DRT_ITERS = 30      # passes of the detailed router at most (OpenROAD's default: 64)
GRT_ADJ_M2 = 0.3    # share of Metal2's tracks the global router may not use
GRT_ADJ = 0.2       # the same for Metal3 to Metal5


def run(a):
    OUT.mkdir(parents=True, exist_ok=True)
    for f in OUT.glob("*"):
        if f.is_file():
            f.unlink()
    env = dict(os.environ, PDK=str(PDK), OUT=str(OUT), UTIL=str(UTIL), PERIOD=str(PERIOD), DRT_ITERS=str(DRT_ITERS),
               GRT_ADJ_M2=str(GRT_ADJ_M2), GRT_ADJ=str(GRT_ADJ),
               THREADS=str(a.threads), NETLIST=str(BUILD / "chip/chip_synth.v"),
               RCX_RULES=str(PDK / "libs.tech/openlane/rules.openrcx.gf180mcuC.nom"))
    log = OUT / "layout.log"
    print(f"chip_layout: OpenROAD, asic/layout.tcl (log {log})", flush=True)
    with open(log, "w") as lf:
        r = subprocess.run([str(OPENROAD), "-exit", "-no_init", str(ROOT / "asic/layout.tcl")],
                           cwd=OUT, env=env, stdout=lf, stderr=subprocess.STDOUT)
    text = log.read_text()
    if r.returncode != 0 or "chip-layout: == done" not in text:
        print("\n".join(text.splitlines()[-25:]))
        sys.exit(f"chip_layout: OpenROAD failed (exit {r.returncode})")
    for line in text.splitlines():
        if line.startswith("chip-layout: =="):
            print("  " + line)
    check(a)


def check(a):
    """The steps after OpenROAD, on what it left in build/chip_layout."""
    print("chip_layout: GDS and pictures (KLayout, asic/def2gds.py)", flush=True)
    subprocess.run(["klayout", "-b", "-r", str(ROOT / "asic/def2gds.py"),
                    "-rd", f"pdk={PDK}", "-rd", f"def_in={OUT / 'chip.def'}",
                    "-rd", f"gds_out={OUT / 'chip.gds'}", "-rd", f"png={OUT / 'chip'}"],
                   check=True)
    pictures(OUT)
    # Without the deck's connectivity rules (well and diffusion checks that
    # follow nets): on the whole chip, their connectivity step was still
    # running after half an hour on one core (docs/CHIP.md).
    print("chip_layout: design-rule check (KLayout, GF180MCU deck)", flush=True)
    subprocess.run([sys.executable, str(ROOT / "scripts/chip_drc.py"), "--pdk", str(PDK),
                    "--gds", str(OUT / "chip.gds"), "--out", str(OUT / "drc"),
                    "--threads", str(a.threads), "--no-connectivity"], check=True)
    print("chip_layout: layout versus schematic (KLayout, GF180MCU deck)", flush=True)
    subprocess.run([sys.executable, str(ROOT / "scripts/chip_lvs.py"), "--pdk", str(PDK),
                    "--verilog", str(OUT / "chip_layout_pwr.v"), "--def", str(OUT / "chip.def"),
                    "--gds", str(OUT / "chip.gds"), "--out", str(OUT / "lvs"),
                    "--threads", str(a.threads)], check=True)


def pictures(out):
    """chip-layout.png (the whole die) and chip-closeup.png (25 um at its
    centre) from the GDS: asic/chip_pictures.py. `make chip-pictures` writes
    them into docs/."""
    subprocess.run(["klayout", "-b", "-r", str(ROOT / "asic/chip_pictures.py"),
                    "-rd", f"gds={OUT / 'chip.gds'}", "-rd", f"out={out}"], check=True)


def grab(pattern, text, default="?"):
    m = re.search(pattern, text, re.M)
    return m.group(1) if m else default


def report(a):
    text = (OUT / "layout.log").read_text()
    lines = ["The chip's layout (make chip-layout): GF180MCU (gf180mcuC), "
             "gf180mcu_fd_sc_mcu7t5v0, OpenROAD " + grab(r"^OpenROAD (\S+)", text, "2.0")]
    m = re.search(r"Design area (\d+) u\^2 (\d+)% utilization", text)
    die = re.search(r"\[INFO IFP-0001\].*|DIEAREA.*", (OUT / "chip.def").read_text())
    d = re.search(r"DIEAREA \( (\d+) (\d+) \) \( (\d+) (\d+) \)", (OUT / "chip.def").read_text())
    units = int(grab(r"UNITS DISTANCE MICRONS (\d+)", (OUT / "chip.def").read_text(), "2000"))
    w = (int(d.group(3)) - int(d.group(1))) / units
    h = (int(d.group(4)) - int(d.group(2))) / units
    lines.append(f"Die: {w:.1f} x {h:.1f} um = {w * h / 1e6:.3f} mm2 (core and power ring; no pads)")
    if m:
        lines.append(f"Cells' area: {int(m.group(1)) / 1e6:.3f} mm2, {m.group(2)}% of the core")
    comps = re.findall(r"^\s*- \S+ (\S+)", (OUT / "chip.def").read_text().split("END COMPONENTS")[0], re.M)
    phys = sum(1 for c in comps if re.search(r"__(fill|endcap|filltie)", c))
    lines.append(f"Instances: {len(comps)}, of which {len(comps) - phys} logic cells "
                 f"(buffers and antenna diodes included) and {phys} taps, end caps and fillers")
    lines.append(f"Clock: designed for {PERIOD:.0f} ns ({1000 / PERIOD:.0f} MHz)")
    for c, what in (("tt", "typical (25 C, 5.0 V)"), ("ss", "slow (125 C, 4.5 V)"),
                    ("ff", "fast (-40 C, 5.5 V)")):
        wns = float(grab(rf"^chip-layout: wns {c} (\S+)", text, "nan"))
        fmax = 1000 / (PERIOD - wns) if wns == wns else float("nan")
        hold = grab(rf"^chip-layout: hold_wns {c} (\S+)", text)
        lines.append(f"Timing after routing, {what}: worst setup slack {wns:.2f} ns, "
                     f"at most {fmax:.1f} MHz; worst hold slack {hold} ns")
    drv, sec = {}, None
    for line in (OUT / "drv.rpt").read_text().splitlines():
        if line.startswith("max "):
            sec = line.strip()
        elif "(VIOLATED)" in line and sec:
            drv[sec] = drv.get(sec, 0) + 1
    lines.append("Electrical rules after routing (OpenROAD report_check_types, limits from asic/layout.tcl and the cells): " +
                 (", ".join(f"{k}: {v} pins over the limit" for k, v in drv.items()) or "none violated"))
    route = OUT / "route_drc.rpt"
    nroute = route.read_text().count("violation type") if route.exists() else 0
    lines.append(f"Router's own design-rule violations: {nroute}")
    drc = (OUT / "drc/drc_summary.txt").read_text().splitlines()
    lines += drc[:1] + drc[1:12]
    ant = (OUT / "antenna.rpt").read_text() if (OUT / "antenna.rpt").exists() else text
    lines.append("Antenna (OpenROAD): " + grab(r"(Found \d+ net violations\.?)", ant,
                                                grab(r"\[INFO ANT-0002\] (.*)", text, "see antenna.rpt")))
    lvs = (OUT / "lvs/compare.log").read_text()
    lines.append("LVS (KLayout: the GF180MCU deck's extraction, bodies tied to the supplies): " +
                 [l for l in lvs.splitlines() if l.startswith("lvs_compare:")][-1].replace("lvs_compare: ", ""))
    sims = OUT / "sims.txt"
    if sims.exists():
        lines += sims.read_text().splitlines()
    lines.append("Pictures: build/chip_layout/chip-layout.png, chip-closeup.png (make chip-pictures writes the same into docs/); "
                 "chip_full.png, chip_corner.png in the PDK's colours")
    (OUT / "report.txt").write_text("\n".join(lines) + "\n")
    print("\n".join(lines))


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("what", choices=["run", "check", "pictures", "report"])
    ap.add_argument("--threads", type=int, default=4)
    a = ap.parse_args()
    if a.what == "pictures":
        if not (OUT / "chip.gds").exists():
            sys.exit("chip_layout: no build/chip_layout/chip.gds: run make chip-layout first")
        pictures(ROOT / "docs")
        return
    {"run": run, "check": check, "report": report}[a.what](a)


if __name__ == "__main__":
    main()
