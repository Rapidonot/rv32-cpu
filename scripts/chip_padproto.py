#!/usr/bin/env python3
"""The self-test block in a pad ring (roadmap X7, docs/CHIP.md, "The pad
ring"): the small block of asic/selftest.v (27 signal pads) inside the
PDK's pad cells on a die of 1.8 mm, through the same flow as the padded
second chip (scripts/chip_layout.py --chip chip3), in minutes instead of
hours. What the sixteenth backup run did by hand in build/padproto*.

    chip_padproto.py [--out DIR] [--diodes] [--threads N] [--no-drc]

1. synthesis of asic/selftest.v as scripts/chip_selftest.py does it;
2. scripts/chip_padring.py puts it in the ring (module chip_pads);
3. asic/layout.tcl with PADRING; with --diodes the antenna rounds of
   chip_layout.py (ANT_DIODES, ANT_LIST: the whole flow again with a diode
   beside each gate the previous check listed, at most three rounds);
4. the GDS (asic/def2gds.py) and KLayout's DRC with the connectivity
   rules (scripts/chip_drc.py), unless --no-drc.

Prints the router's last violation count, the antenna check's count and the
DRC's count by rule. Nothing here is in the gate; it is a tool for X7.
"""
import argparse
import os
import re
import shutil
import subprocess
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
BUILD = ROOT / "build"
PDK = BUILD / "pdk/gf180mcuC"
LIB = "gf180mcu_fd_sc_mcu7t5v0"
LIBERTY = f"build/pdk/gf180mcuC/libs.ref/{LIB}/lib/{LIB}__tt_025C_5v00.lib"
DIE, MARGIN = 1800, 420


def sh(cmd, **kw):
    r = subprocess.run([str(c) for c in cmd], capture_output=True, text=True, **kw)
    if r.returncode != 0:
        print(r.stdout[-3000:] + r.stderr[-3000:])
        sys.exit(f"chip_padproto: failed: {' '.join(str(c) for c in cmd[:4])} ...")
    return r.stdout


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--out", default=str(BUILD / "padproto"))
    ap.add_argument("--diodes", action="store_true")
    ap.add_argument("--threads", type=int, default=2)
    ap.add_argument("--no-drc", action="store_true")
    a = ap.parse_args()
    out = Path(a.out).resolve()
    if out.exists():
        shutil.rmtree(out)
    out.mkdir(parents=True)
    sh([sys.executable, ROOT / "scripts/chip_pdk.py", "--io"])
    ys = out / "synth.ys"
    ys.write_text(f"""read_verilog -defer asic/selftest.v
read_liberty -lib {LIBERTY}
synth -top selftest -flatten
dfflibmap -liberty {LIBERTY} -dont_use *sdff* -dont_use *icgt*
abc -D 20000 -liberty {LIBERTY} -dont_use *sdff* -dont_use *icgt* -script asic/abc.script
opt_clean -purge
hilomap -singleton -hicell {LIB}__tieh Z -locell {LIB}__tiel ZN
opt_clean
check -assert
rename selftest chip_top
write_verilog -noattr -noexpr {out}/selftest_synth.v
""")
    sh([BUILD / "fpga-venv/bin/yowasp-yosys", "-q", ys], cwd=ROOT)
    pads = out / "pads"
    sh([sys.executable, ROOT / "scripts/chip_padring.py", "--netlist", out / "selftest_synth.v",
        "--top", "chip_top", "--out", pads, "--die", DIE])
    flow = out / "flow"
    flow.mkdir()
    shutil.copy(ROOT / "asic/layout.tcl", flow / "layout.tcl")
    env = dict(os.environ, PDK=str(PDK), OUT=str(out), UTIL="40", PERIOD="40", THREADS=str(a.threads),
               DRT_ITERS="30", GRT_ADJ_M2="0.3", GRT_ADJ="0.2", PL_DENSITY="0.5",
               NETLIST=str(pads / "pads.v"), TOP="chip_pads", PADRING=str(pads / "padring.tcl"),
               IO_LEF=str(pads / "io_lef"), DIE=str(DIE), CORE_MARGIN=str(MARGIN),
               RCX_RULES=str(PDK / "libs.tech/openlane/rules.openrcx.gf180mcuC.nom"))
    if a.diodes:
        env.update(ANT_DIODES="1", ANT_LIST=str(out / "antenna_list.txt"))
    rnd = 0
    while True:
        r = subprocess.run([str(BUILD / "eda/env/bin/openroad"), "-exit", "-no_init", str(flow / "layout.tcl")],
                           cwd=out, env=env, capture_output=True, text=True)
        log = r.stdout + r.stderr
        (out / f"layout_{rnd}.log").write_text(log)
        if r.returncode == 0 and "chip-layout: == antenna_again" in log and rnd < 3:
            rnd += 1
            n = len((out / "antenna_list.txt").read_text().splitlines())
            print(f"chip_padproto: antenna round {rnd}: {n} gates listed so far", flush=True)
            continue
        break
    if r.returncode != 0 or "chip-layout: == done" not in log:
        print(log[-3000:])
        sys.exit("chip_padproto: the layout did not finish")
    viol = re.findall(r"Number of violations = (\d+)", log)
    ant = re.findall(r"Found (\d+) net violations", log)
    print(f"chip_padproto: layout done after {rnd} antenna round(s); router's violations {viol[-1]}; "
          f"antenna check after routing: {ant[-1] if ant else '?'} nets", flush=True)
    sh(["klayout", "-b", "-r", ROOT / "asic/def2gds.py", "-rd", f"pdk={PDK}",
        "-rd", f"def_in={out / 'chip.def'}", "-rd", f"gds_out={out / 'chip.gds'}", "-rd", "png=",
        "-rd", f"io_lef={pads / 'io_lef'}"])
    if a.no_drc:
        return
    drc = sh([sys.executable, ROOT / "scripts/chip_drc.py", "--pdk", PDK, "--gds", out / "chip.gds",
              "--out", out / "drc", "--top", "chip_pads", "--threads", a.threads])
    print(drc.strip().splitlines()[-1] if drc.strip() else "chip_padproto: DRC printed nothing")
    print(drc[-2000:])


if __name__ == "__main__":
    main()
