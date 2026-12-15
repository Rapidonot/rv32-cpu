#!/usr/bin/env python3
"""The self-test block in a pad ring (roadmap X7, docs/CHIP.md, "The pad
ring"): the small block of asic/selftest.v (27 signal pads) inside the
PDK's pad cells on a die of 1.8 mm, through the same flow as the padded
second chip (scripts/chip_layout.py --chip chip3), in minutes instead of
hours. What the sixteenth backup run did by hand in build/padproto*.

    chip_padproto.py [--out DIR] [--diodes] [--threads N] [--no-drc] [--check]

1. synthesis of asic/selftest.v as scripts/chip_selftest.py does it;
2. scripts/chip_padring.py puts it in the ring (module chip_pads);
3. asic/layout.tcl with PADRING; with --diodes the antenna rounds of
   chip_layout.py (ANT_DIODES, ANT_LIST: the whole flow again with a diode
   beside each gate the previous check listed, at most three rounds);
4. the GDS (asic/def2gds.py) and KLayout's DRC with the connectivity
   rules (scripts/chip_drc.py), unless --no-drc.

With --check (make chip-padring-check, in check-long), instead of the
DRC: the router must leave 0 violations and, with --diodes, the antenna
check 0 nets; layout versus schematic with the pads (scripts/chip_lvs.py
--io, Netgen; its well check and scripts/chip_subtie.py's substrate tie
included) must match, and must not match on a copy of the layout whose
Metal2 straps from the supply pads to the core's VDD ring are cut out (the
open that DRC cannot see, which the seventeenth backup run found this
way), nor on a copy without its well taps and the rows' end cells; and the
substrate check must fail with the taps' contacts cut. With --signoff as
well: metal fill (asic/fill.py), then on the filled GDS the PDK's DRC deck
with its connectivity rules, its density deck and its antenna deck, each
0 violations.

Prints the router's last violation count, the antenna check's count and the
DRC's count by rule.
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
    ap.add_argument("--check", action="store_true", help="LVS with the pads, and the fault of cut straps")
    ap.add_argument("--signoff", action="store_true",
                    help="with --check: then metal fill and, on the filled GDS, the full DRC deck with its "
                         "connectivity rules, the density deck and the antenna deck, each to show 0")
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
    if a.check:
        # With --diodes the antenna rounds must leave no violation
        # (roadmap X7: the antenna warnings fixed).
        if a.diodes and (not ant or ant[-1] != "0"):
            sys.exit(f"chip_padproto: FAILED: {ant[-1] if ant else '?'} nets over the antenna ratios after the rounds")
        # Fan-out: no net over the limit of 10 with logic loads alone (an
        # antenna diode is an input pin, which OpenSTA counts as a load;
        # scripts/chip_fanout.py sorts them).
        r = subprocess.run([sys.executable, str(ROOT / "scripts/chip_fanout.py"), str(out)],
                           capture_output=True, text=True)
        print(r.stdout.strip().replace("chip_fanout:", "chip_padproto: fan-out:", 1).splitlines()[0])
        if r.returncode != 0:
            print(r.stdout)
            sys.exit("chip_padproto: FAILED: a net over 10 logic loads")
        check(out, pads, viol[-1], a.threads)
        if a.signoff:
            signoff(out, a.threads)
        return
    if a.no_drc:
        return
    drc = sh([sys.executable, ROOT / "scripts/chip_drc.py", "--pdk", PDK, "--gds", out / "chip.gds",
              "--out", out / "drc", "--top", "chip_pads", "--threads", a.threads])
    print(drc.strip().splitlines()[-1] if drc.strip() else "chip_padproto: DRC printed nothing")
    print(drc[-2000:])


def signoff(out, threads):
    """Metal fill (asic/fill.py), then the PDK's three DRC decks on the
    filled GDS: the rule tables with the connectivity rules, the density
    deck and the antenna deck. Each must report 0 violations; a deck that
    fails to run is a failure too (scripts/chip_drc.py exits 2)."""
    filled = out / "chip_fill.gds"
    sh(["klayout", "-b", "-r", ROOT / "asic/fill.py", "-rd", f"gds_in={out / 'chip.gds'}",
        "-rd", f"gds_out={filled}"])
    for deck in ("main", "density", "antenna"):
        r = subprocess.run([sys.executable, str(ROOT / "scripts/chip_drc.py"), "--pdk", str(PDK), "--gds", str(filled),
                            "--out", str(out / f"drc_fill_{deck}"), "--top", "chip_pads", "--threads", str(threads),
                            "--deck", deck], capture_output=True, text=True)
        first = (r.stdout.strip().splitlines() or ["(nothing printed)"])[0]
        print(f"chip_padproto: filled layout, {first}", flush=True)
        m = re.search(r": (\d+) violations", first)
        if r.returncode != 0 or not m or m.group(1) != "0":
            print(r.stdout[-2000:], r.stderr[-1000:])
            sys.exit(f"chip_padproto: FAILED: the {deck} deck on the filled layout")
    print("chip_padproto: sign-off decks passed")


def lvs(out, gds, d, threads):
    r = subprocess.run([sys.executable, str(ROOT / "scripts/chip_lvs.py"), "--pdk", str(PDK),
                        "--verilog", str(out / "chip_layout_pwr.v"), "--def", str(out / "chip.def"),
                        "--gds", str(gds), "--out", str(out / d), "--threads", str(threads),
                        "--comparer", "netgen", "--io"], capture_output=True, text=True)
    (out / f"{d}.log").write_text(r.stdout + r.stderr)
    return r.returncode == 0 and "LVS: netlists match" in r.stdout, r.stdout


def check(out, pads, viol, threads):
    if viol != "0":
        sys.exit(f"chip_padproto: FAILED: the router left {viol} violations")
    ok, text = lvs(out, out / "chip.gds", "lvs", threads)
    esd = re.findall(r"lvs_prepare: (\d+) diode_nd2ps_06v0", text)
    print(f"chip_padproto: LVS with the pads: {'netlists match' if ok else 'netlists do NOT match'}"
          f" ({esd[0] if esd else '?'} of the pads' ESD diodes left out of the schematic: the deck extracts none)")
    if not ok:
        print(text[-3000:])
        sys.exit("chip_padproto: FAILED: LVS with the pads does not match")
    # The fault: the VDD net's Metal2 straps (its only Metal2 wires; the
    # vias stay) cut out of the DEF, the GDS made again, LVS again.
    lines, cut, net = [], 0, None
    for line in (out / "chip.def").read_text().splitlines():
        m = re.match(r"\s*- (\S+)", line)
        if m:
            net = m.group(1)
        if net == "VDD" and re.match(r"\s*NEW Metal2 \d+ \+ SHAPE STRIPE \( \S+ \S+ \) \( \S+ \S+ \)\s*$", line):
            cut += 1
            continue
        lines.append(line)
    if cut == 0:
        sys.exit("chip_padproto: FAILED: no VDD straps found to cut")
    bad = out / "cut"
    bad.mkdir(exist_ok=True)
    (bad / "chip.def").write_text("\n".join(lines) + "\n")
    sh(["klayout", "-b", "-r", ROOT / "asic/def2gds.py", "-rd", f"pdk={PDK}",
        "-rd", f"def_in={bad / 'chip.def'}", "-rd", f"gds_out={bad / 'chip.gds'}", "-rd", "png=",
        "-rd", f"io_lef={pads / 'io_lef'}"])
    ok, text = lvs(out, bad / "chip.gds", "lvs_cut", threads)
    print(f"chip_padproto: the layout with the {cut} VDD straps cut out: "
          f"{'netlists match' if ok else 'netlists do not match'}")
    if ok:
        sys.exit("chip_padproto: FAILED: LVS did not see the supply cut off")
    # The second fault: the well taps and the rows' end cells (which
    # carry taps too) taken out of the GDS: LVS's well check must fail.
    notap = out / "notap"
    notap.mkdir(exist_ok=True)
    script = notap / "notap.py"
    script.write_text("""import pya
ly = pya.Layout(); ly.read(src)
n = 0
for c in [c for c in ly.each_cell() if c.name.endswith(("__filltie", "__endcap"))]:
    n += len(list(c.each_parent_inst())); ly.delete_cell(c.cell_index())
ly.write(dst); print(n)
""")
    n = sh(["klayout", "-b", "-r", script, "-rd", f"src={out / 'chip.gds'}", "-rd", f"dst={notap / 'chip.gds'}"]).strip()
    ok, text = lvs(out, notap / "chip.gds", "lvs_notap", threads)
    w = re.findall(r"chip_lvs: wells: (\d+) transistors, (\d+) with", text)
    print(f"chip_padproto: the layout without its {n} well taps and end cells: "
          f"{w[0][1] if w else '?'} transistors' bodies not tied; "
          f"{'netlists match' if ok else 'netlists do not match'}")
    if ok or not w or w[0][1] == "0":
        sys.exit("chip_padproto: FAILED: LVS did not see the wells untied")
    # The third fault: the contacts on every substrate tap removed; the
    # substrate check (scripts/chip_subtie.py, which LVS above ran on the
    # good layout and passed) must then find no tap on VSS.
    r = subprocess.run([sys.executable, str(ROOT / "scripts/chip_subtie.py"), "--gds", str(out / "chip.gds"),
                        "--top", "chip_pads", "--fault", "cut"], capture_output=True, text=True)
    print("chip_padproto: the substrate taps' contacts cut: "
          + ("substrate check passed" if r.returncode == 0 else "substrate check failed"))
    if r.returncode == 0:
        print(r.stdout)
        sys.exit("chip_padproto: FAILED: the substrate check did not see the taps cut off")
    print("chip_padproto: check passed")


if __name__ == "__main__":
    main()
