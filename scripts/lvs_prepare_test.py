#!/usr/bin/env python3
"""Tests of scripts/lvs_prepare.py on small hand-written netlists (make
chip-layout-selftest): the paths the layout self-test's block does not
exercise (it has no antenna cells and no fingers that differ), each checked
on the text and then by Netgen, with a fault that Netgen must report.

  1. An antenna cell: in the schematic inside the cell (diodes to the cell's
     VPW and VNW pins), in the layout in the top cell (to the substrate and a
     well net of their own). After preparation both are two diodes in the
     top, tied to VSS and VDD; Netgen matches them, and does not when the
     layout's diode sits on another net.
  2. Fingers: a transistor drawn as two in parallel (source and drain
     exchanged in one) against one of twice the width: combined, they match;
     with one finger's gate on another net they do not.
  3. A cell's well pins, which connect nothing once the bodies are tied:
     dropped from the cell and from its instance, and a top-level port left
     floating is dropped too (so a cut wire shows as a missing pin).
  4. Two names in one circuit that differ only in case: refused.
  5. Two ports joined by an assign (the neural engine's m_addr[1:0], both
     tied to one cell's output): scripts/chip_lvs.py makes them one net and
     one pin named "a|b", as the deck's extraction names it; Netgen matches
     that against a layout with the one pin, and does not when the layout
     has the two ports apart (one of them driven by a cell of its own).
"""
import subprocess
import sys
import tempfile
from pathlib import Path

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))
import chip_lvs        # noqa: E402
import lvs_prepare     # noqa: E402

CELL_SCH = """.SUBCKT lib__antenna I VDD VNW VPW VSS
d0 VPW I diode_nd2ps_06v0 0.2052p 1.86u $m=1
d1 I VNW diode_pd2nw_06v0 0.2052p 1.86u $m=1
.ENDS
.SUBCKT lib__inv I ZN VDD VNW VPW VSS
M_1 ZN I VDD VNW pfet_05v0 W=2.4e-06 L=5e-07
M_2 ZN I VSS VPW nfet_05v0 W=1e-06 L=6e-07
.ENDS
"""
SCH = CELL_SCH + """.SUBCKT top a y q VDD VSS gf180mcu_gnd
Xa a VDD VDD gf180mcu_gnd VSS lib__antenna
X1 a n VDD VDD gf180mcu_gnd VSS lib__inv
X2 n y VDD VDD gf180mcu_gnd VSS lib__inv
X3 y q VDD VDD gf180mcu_gnd VSS lib__inv
.ENDS
"""
# The layout as the deck writes it: cells with well nets of their own as
# pins, one inverter's p-channel transistor drawn as two fingers, the
# antenna's diodes in the top cell.
LAY = """.SUBCKT lib__inv VSS I ZN VDD \\$7 gf180mcu_gnd
M$1 ZN I VDD \\$7 pfet_05v0 L=0.5U W=2.4U AS=1P AD=1P PS=4U PD=4U
M$2 ZN I VSS gf180mcu_gnd nfet_05v0 L=0.6U W=1U AS=1P AD=1P PS=4U PD=4U
.ENDS
.SUBCKT lib__inv2 VSS I ZN VDD \\$7 gf180mcu_gnd
M$1 ZN I VDD \\$7 pfet_05v0 L=0.5U W=1.2U AS=1P AD=1P PS=4U PD=4U
M$3 VDD I ZN \\$7 pfet_05v0 L=0.5U W=1.2U AS=1P AD=1P PS=4U PD=4U
M$2 ZN I VSS gf180mcu_gnd nfet_05v0 L=0.6U W=1U AS=1P AD=1P PS=4U PD=4U
.ENDS
.SUBCKT top a y q VDD VSS gf180mcu_gnd
D$1 gf180mcu_gnd {DNET} diode_nd2ps_06v0 A=0.2052P P=1.86U
D$2 {DNET} \\$9 diode_pd2nw_06v0 A=0.2052P P=1.86U
X$1 VSS a n VDD \\$9 gf180mcu_gnd lib__inv
X$2 VSS n y VDD \\$9 gf180mcu_gnd lib__inv2
X$3 VSS y {QNET} VDD \\$9 gf180mcu_gnd lib__inv
.ENDS
"""
SCH_INV2 = SCH.replace("X2 n y VDD VDD gf180mcu_gnd VSS lib__inv", "X2 n y VDD VDD gf180mcu_gnd VSS lib__inv2") \
    .replace(".SUBCKT top", """.SUBCKT lib__inv2 I ZN VDD VNW VPW VSS
M_1 ZN I VDD VNW pfet_05v0 W=2.4e-06 L=5e-07
M_2 ZN I VSS VPW nfet_05v0 W=1e-06 L=6e-07
.ENDS
.SUBCKT top""")

# 5: two output ports joined by an assign, both driven by one inverter.
JOIN_V = """module top(a, b, x, y);
  output a;
  output b;
  input x;
  output y;
  wire n;
  lib__inv X1 (.I(x), .ZN(n), .VDD(VDD), .VSS(VSS));
  lib__inv X2 (.I(n), .ZN(a), .VDD(VDD), .VSS(VSS));
  lib__inv X3 (.I(a), .ZN(y), .VDD(VDD), .VSS(VSS));
  assign b = a;
endmodule
"""
JOIN_LAY = """.SUBCKT lib__inv VSS I ZN VDD \\$7 gf180mcu_gnd
M$1 ZN I VDD \\$7 pfet_05v0 L=0.5U W=2.4U AS=1P AD=1P PS=4U PD=4U
M$2 ZN I VSS gf180mcu_gnd nfet_05v0 L=0.6U W=1U AS=1P AD=1P PS=4U PD=4U
.ENDS
.SUBCKT top {PINS} x y VDD VSS gf180mcu_gnd
X$1 VSS x n VDD \\$9 gf180mcu_gnd lib__inv
X$2 VSS n {A} VDD \\$9 gf180mcu_gnd lib__inv
X$3 VSS {A} y VDD \\$9 gf180mcu_gnd lib__inv
{EXTRA}.ENDS
"""

failures = []


def check(what, cond):
    print(f"lvs_prepare_test: {what}: {'ok' if cond else 'FAILED'}")
    if not cond:
        failures.append(what)


def netgen(d, lay_text, sch_text, name):
    nd = d / name
    nd.mkdir()
    (nd / "lay.cir").write_text(lay_text)
    (nd / "sch.spice").write_text(sch_text)
    ok, final, _, _ = chip_lvs.netgen_compare(nd / "lay.cir", nd / "sch.spice", "top", "gf180mcu_gnd", nd / "out")
    return ok


def join_case(d):
    (d / "join.v").write_text(JOIN_V)
    top, ports, insts, joins = chip_lvs.parse_verilog(d / "join.v")
    net, port_nets = chip_lvs.assign_nets(ports, joins)
    check("joined ports: one net named a|b, one pin", port_nets == ["a|b", "x", "y"])
    check("joined ports: the cells' pins on that net",
          [net(c["ZN"]) for _, i, c in insts if i == "X2"] == ["a|b"]
          and [net(c["I"]) for _, i, c in insts if i == "X3"] == ["a|b"])
    # The schematic as chip_lvs writes it (cells' pins in the CDL's order).
    lines = [CELL_SCH.split(".SUBCKT lib__inv ")[0], ".SUBCKT lib__inv " + CELL_SCH.split(".SUBCKT lib__inv ")[1],
             ".SUBCKT top " + " ".join(port_nets) + " VDD VSS gf180mcu_gnd"]
    for _, i, c in insts:
        lines.append(f"X{i} {net(c['I'])} {net(c['ZN'])} VDD VDD gf180mcu_gnd VSS lib__inv")
    sch = "\n".join(lines) + "\n.ENDS\n"
    good = JOIN_LAY.format(PINS="a|b", A="a|b", EXTRA="")
    check("Netgen: two joined ports as one pin match", netgen(d, good, sch, "join"))
    # The layout with a and b apart: b driven by an inverter of its own.
    apart = JOIN_LAY.format(PINS="a b", A="a", EXTRA="X$4 VSS n b VDD \\$9 gf180mcu_gnd lib__inv\n")
    check("Netgen: the two ports apart in the layout do not match", not netgen(d, apart, sch, "apart"))


def main():
    with tempfile.TemporaryDirectory() as t:
        d = Path(t)
        good = LAY.format(DNET="a", QNET="q")
        (d / "lay.cir").write_text(good)
        (d / "sch.spice").write_text(SCH_INV2)
        lay = lvs_prepare.prepare(d / "lay.cir", "top")
        sch = lvs_prepare.prepare(d / "sch.spice", "top")
        ld = sorted((e[3], tuple(e[2])) for e in lay["TOP"].elems if e[0] == "D")
        sd = sorted((e[3], tuple(e[2])) for e in sch["TOP"].elems if e[0] == "D")
        check("antenna: the schematic's cell dissolved into the top", "LIB__ANTENNA" not in sch)
        check("antenna: diodes tied the same on both sides",
              ld == sd == [("DIODE_ND2PS_06V0", ("VSS", "A")), ("DIODE_PD2NW_06V0", ("A", "VDD"))])
        sa = [e[4] for e in sch["TOP"].elems if e[0] == "D"]
        check("antenna: the CDL's positional area and perimeter read",
              all(abs(p["A"] - 0.2052e-12) < 1e-18 and abs(p["P"] - 1.86e-6) < 1e-12 for p in sa))
        inv2 = [e for e in lay["LIB__INV2"].elems if e[0] == "M" and e[3] == "PFET_05V0"]
        check("fingers: two parallel transistors combined into one of the summed width",
              len(inv2) == 1 and abs(inv2[0][4]["W"] - 2.4e-6) < 1e-12)
        check("well pins dropped from the cells",
              lay["LIB__INV"].pins == ["VSS", "I", "ZN", "VDD"] and sch["LIB__INV"].pins == ["I", "ZN", "VDD", "VSS"])
        check("well pins dropped from the instances",
              all(len(e[2]) == 4 for c in (lay, sch) for e in c["TOP"].elems if e[0] == "X"))
        check("the substrate pin, floating once the bodies are tied, dropped from the top",
              "GF180MCU_GND" not in lay["TOP"].pins and "GF180MCU_GND" not in sch["TOP"].pins)
        cut = LAY.format(DNET="a", QNET="qq")          # q's wire cut off: q connects nothing
        (d / "cut.cir").write_text(cut)
        check("a top port cut off from its wire loses its pin",
              "Q" not in lvs_prepare.prepare(d / "cut.cir", "top")["TOP"].pins)

        check("Netgen: the clean netlists match", netgen(d, good, SCH_INV2, "clean"))
        check("Netgen: an antenna diode on another net does not match",
              not netgen(d, LAY.format(DNET="n", QNET="q"), SCH_INV2, "diode"))
        check("Netgen: a finger's gate on another net does not match",
              not netgen(d, good.replace("M$3 VDD I ZN", "M$3 VDD y ZN"), SCH_INV2, "finger"))
        check("Netgen: a port cut off its wire does not match", not netgen(d, cut, SCH_INV2, "cut"))
        check("Netgen: a missing antenna diode does not match",
              not netgen(d, good.replace("D$2 a \\$9 diode_pd2nw_06v0 A=0.2052P P=1.86U\n", ""), SCH_INV2, "nodiode"))

        (d / "case.cir").write_text(good.replace("X$3 VSS y q", "X$3 VSS Y q"))
        r = subprocess.run([sys.executable, str(HERE / "lvs_prepare.py"), str(d / "case.cir"),
                            str(d / "sch.spice"), "top", str(d / "caseout")], capture_output=True, text=True)
        check("names differing only in case refused", r.returncode != 0 and "differ only in case" in r.stderr)
        join_case(d)
    if failures:
        sys.exit(f"lvs_prepare_test: {len(failures)} FAILED: " + "; ".join(failures))
    print("lvs_prepare_test: passed")


if __name__ == "__main__":
    main()
