#!/usr/bin/env python3
"""Self-test of the chip's layout flow (make chip-layout-selftest, in the
gate; docs/CHIP.md), on a small block (asic/selftest.v) so that it takes a
couple of minutes instead of the full chip's hour:

1. the block is synthesized to GF180 cells as the chip is (asic/synth.ys's
   steps), laid out by asic/layout.tcl (OpenROAD), and turned into a GDS;
2. the router must leave no violations, KLayout's design-rule check must
   find none, and layout versus schematic must match;
3. and each check must fail when it should: two Metal2 shapes breaking the
   width and spacing rules are added to the GDS (the DRC must report M2.1
   and M2.2a); two connections of one cell are swapped in the schematic
   (LVS must not match); one routed wire is cut out of the layout (LVS of
   that GDS must not match).
"""
import os
import re
import shutil
import subprocess
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
BUILD = ROOT / "build"
OUT = BUILD / "chip_selftest"
PDK = BUILD / "pdk/gf180mcuC"
LIB = "gf180mcu_fd_sc_mcu7t5v0"
LIBERTY = f"build/pdk/gf180mcuC/libs.ref/{LIB}/lib/{LIB}__tt_025C_5v00.lib"


def sh(cmd, **kw):
    r = subprocess.run(cmd, capture_output=True, text=True, **kw)
    if r.returncode != 0:
        print(r.stdout[-3000:] + r.stderr[-3000:])
        sys.exit(f"chip_selftest: failed: {' '.join(str(c) for c in cmd[:4])} ...")
    return r.stdout


def main():
    if OUT.exists():
        shutil.rmtree(OUT)
    OUT.mkdir(parents=True)
    rel = OUT.relative_to(ROOT)
    # 1. Synthesis: the steps of asic/synth.ys on the block.
    ys = OUT / "synth.ys"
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
write_verilog -noattr -noexpr {rel}/selftest_synth.v
""")
    sh([str(BUILD / "fpga-venv/bin/yowasp-yosys"), "-q", str(ys.relative_to(ROOT))], cwd=ROOT)
    env = dict(os.environ, PDK=str(PDK), OUT=str(OUT), UTIL="40", PERIOD="40", THREADS="2",
               DRT_ITERS="30", GRT_ADJ_M2="0.3", GRT_ADJ="0.2", PL_DENSITY="0.5", NETLIST=str(OUT / "selftest_synth.v"),
               RCX_RULES=str(PDK / "libs.tech/openlane/rules.openrcx.gf180mcuC.nom"))
    log = sh([str(BUILD / "eda/env/bin/openroad"), "-exit", "-no_init",
              str(ROOT / "asic/layout.tcl")], cwd=OUT, env=env)
    (OUT / "layout.log").write_text(log)
    if "chip-layout: == done" not in log:
        sys.exit("chip_selftest: the layout did not finish")
    viol = re.findall(r"Number of violations = (\d+)", log)
    print(f"chip_selftest: layout of asic/selftest.v done; router's violations at the end: {viol[-1]}")
    if viol[-1] != "0":
        sys.exit("chip_selftest: FAILED: the router left violations")
    sh(["klayout", "-b", "-r", str(ROOT / "asic/def2gds.py"), "-rd", f"pdk={PDK}",
        "-rd", f"def_in={OUT / 'chip.def'}", "-rd", f"gds_out={OUT / 'chip.gds'}", "-rd", "png="])

    def drc(gds, out):
        return sh([sys.executable, str(ROOT / "scripts/chip_drc.py"), "--pdk", str(PDK),
                   "--gds", str(gds), "--out", str(out), "--threads", "2"])

    def lvs(gds, out):
        return subprocess.run([sys.executable, str(ROOT / "scripts/chip_lvs.py"), "--pdk", str(PDK),
                               "--verilog", str(OUT / "chip_layout_pwr.v"), "--def", str(OUT / "chip.def"),
                               "--gds", str(gds), "--out", str(out), "--threads", "2"],
                              capture_output=True, text=True)

    # 2. The clean layout passes.
    d = drc(OUT / "chip.gds", OUT / "drc")
    if not d.startswith("DRC (KLayout, GF180MCU deck, variant C): 0 violations"):
        print(d)
        sys.exit("chip_selftest: FAILED: design-rule violations in the clean layout")
    r = lvs(OUT / "chip.gds", OUT / "lvs")
    if r.returncode != 0 or "LVS: netlists match" not in r.stdout:
        print(r.stdout[-3000:])
        sys.exit("chip_selftest: FAILED: LVS does not match on the clean layout")
    print("chip_selftest: clean layout: 0 design-rule violations, LVS matches")

    # 3a. Design rules broken on purpose.
    script = OUT / "inject.py"
    script.write_text("""import pya
ly = pya.Layout(); ly.read(src); top = ly.top_cell()
if mode == "drc":
    li = ly.layer(36, 0)                                # Metal2
    top.shapes(li).insert(pya.DBox(1.0, 1.0, 3.0, 1.5))
    top.shapes(li).insert(pya.DBox(1.0, 1.6, 3.0, 2.1))  # 0.1 um apart
    top.shapes(li).insert(pya.DBox(4.0, 1.0, 4.1, 3.0))  # 0.1 um wide
else:
    # Cut the longest Metal2 wire of the routing out of the layout.
    li = ly.layer(36, 0)
    best = max(top.shapes(li).each(), key=lambda s: max(s.dbbox().width(), s.dbbox().height()))
    print(best.dbbox())
    top.shapes(li).erase(best)
ly.write(dst)
""")
    sh(["klayout", "-b", "-r", str(script), "-rd", f"src={OUT / 'chip.gds'}",
        "-rd", f"dst={OUT / 'bad_drc.gds'}", "-rd", "mode=drc"])
    d = drc(OUT / "bad_drc.gds", OUT / "drc_bad")
    if "M2.1:" not in d or "M2.2a:" not in d:
        print(d)
        sys.exit("chip_selftest: FAILED: the injected Metal2 violations were not reported")
    print("chip_selftest: injected Metal2 width and spacing violations: reported (M2.1, M2.2a)")

    # 3b. A schematic with two connections of one cell swapped.
    sch = (OUT / "lvs/chip_top.spice").read_text().split("\n")
    for i, line in enumerate(sch):
        if line.startswith("X") and f"{LIB}__nand2_1" in line:
            w = line.split()
            w[1], w[2] = w[2], w[1]
            sch[i] = " ".join(w)
            break
    else:
        sys.exit("chip_selftest: no nand2_1 in the block to swap")
    (OUT / "bad_schematic.spice").write_text("\n".join(sch))
    r = subprocess.run(["klayout", "-b", "-r", str(ROOT / "asic/lvs_compare.py"),
                        "-rd", f"layout={OUT / 'lvs/chip_top_extracted.cir'}",
                        "-rd", f"schematic={OUT / 'bad_schematic.spice'}", "-rd", "top=chip_top"],
                       capture_output=True, text=True)
    if r.returncode == 0 or "netlists do NOT match" not in r.stdout:
        print(r.stdout[-2000:])
        sys.exit("chip_selftest: FAILED: LVS matched a schematic with a swapped connection")
    print("chip_selftest: schematic with two inputs of a nand2 swapped: LVS does not match")

    # 3c. A layout with a wire cut out.
    cut = sh(["klayout", "-b", "-r", str(script), "-rd", f"src={OUT / 'chip.gds'}",
              "-rd", f"dst={OUT / 'bad_open.gds'}", "-rd", "mode=open"]).strip()
    r = lvs(OUT / "bad_open.gds", OUT / "lvs_open")
    if r.returncode == 0 or "LVS: netlists match" in r.stdout:
        print(r.stdout[-2000:])
        sys.exit("chip_selftest: FAILED: LVS matched a layout with a wire cut out")
    print(f"chip_selftest: layout with a Metal2 wire cut out ({cut}): LVS does not match")

    # 4. The second comparer, Netgen (scripts/chip_lvs.py --comparer netgen,
    # used where KLayout's is too slow: the second chip), on the same three
    # cases, and its own four faults in the layout's netlist.
    sys.path.insert(0, str(ROOT / "scripts"))
    import chip_lvs
    ext = OUT / "lvs/chip_top_extracted.cir"
    for what, e, s, want in (("clean layout", ext, OUT / "lvs/chip_top.spice", True),
                             ("schematic with two inputs of a nand2 swapped", ext, OUT / "bad_schematic.spice", False),
                             ("layout with a Metal2 wire cut out", OUT / "lvs_open/chip_top_extracted.cir",
                              OUT / "lvs_open/chip_top.spice", False)):
        ok, final, _, files = chip_lvs.netgen_compare(e, s, "chip_top", "gf180mcu_gnd", OUT / "netgen" / what.split()[0])
        if ok != want:
            print("\n".join(final))
            sys.exit(f"chip_selftest: FAILED: Netgen {'did not match' if want else 'matched'} the {what}")
        print(f"chip_selftest: Netgen, {what}: netlists {'match' if ok else 'do not match'}")
        if want:
            chip_lvs.selftest(*files, OUT / "netgen" / "clean")
    print("chip_selftest: passed")


if __name__ == "__main__":
    main()
