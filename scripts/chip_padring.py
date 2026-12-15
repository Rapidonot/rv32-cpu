#!/usr/bin/env python3
"""The pad ring of roadmap X7 (docs/CHIP.md, "The pad ring"): puts a
synthesized core inside a ring of the PDK's pad cells (gf180mcu_fd_io).

    chip_padring.py --netlist core.v --top chip_top --out DIR [--per-side N]

writes into DIR:

- pads_wrap.v: module chip_pads, the chip with pads. Every input of the core
  goes through an input pad (gf180mcu_fd_io__in_c: Schmitt-trigger input,
  CMOS levels), every output through a bidirectional pad used as an output
  (gf180mcu_fd_io__bi_t: OE=1, IE=0, 4 mA, fast slew). The chip's pins are
  the pads' PAD terminals and keep the core's port names, so a testbench of
  the core can drive the padded chip unchanged.
- pads.v: chip_pads and the core's netlist as it was (its hierarchy kept:
  OpenROAD flattens it, so the core's cells are named u_core/<their name>),
  the constants of the pads' control pins from tie cells (yosys).
- padring.tcl: sourced by asic/layout.tcl (PADRING=...) in place of the
  floorplan's pin placement: I/O rows round the die, the pads spread evenly
  on the four sides, corner cells, filler between pads, the pads' supply
  rings joined by abutment, the PAD terminals as the chip's pins.

Supplies: one 5 V supply. The pad library has four rings (DVDD and DVSS
for the pads' drivers, VDD and VSS for the core side); its DVDD supply pad
joins VDD to DVDD inside the cell and its DVSS pad joins VSS to DVSS (their
LEF pins: docs/CHIP.md), so with both kinds in the ring there are two nets,
VDD and VSS. Two of each on every side: sixteen supply pads.
"""
import argparse
import math
import re
import subprocess
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
BUILD = ROOT / "build"
LIB = "gf180mcu_fd_sc_mcu7t5v0"
IO = "gf180mcu_fd_io"
PAD_W, PAD_H, COR = 75.0, 350.0, 355.0

# The pads' signal pins, as blackboxes for yosys (power pins are joined by
# OpenROAD's global connections, as the standard cells' are).
STUBS = f"""(* blackbox *)
module {IO}__in_c (input PU, input PD, inout PAD, output Y);
endmodule
(* blackbox *)
module {IO}__bi_t (input CS, input SL, input IE, input OE, input PU, input PD,
                   input A, input PDRV0, input PDRV1, inout PAD, output Y);
endmodule
"""


def core_ports(netlist, top):
    """The core's ports in order: (name, direction, width)."""
    text = Path(netlist).read_text()
    m = re.search(r"\bmodule\s+" + re.escape(top) + r"\s*\((.*?)\);(.*?)\bendmodule", text, re.S)
    if not m:
        sys.exit(f"chip_padring: no module {top} in {netlist}")
    order = [p.strip() for p in m.group(1).split(",") if p.strip()]
    decl = {}
    for d in re.finditer(r"^\s*(input|output|inout)\s+(?:wire\s+)?(?:\[(\d+):(\d+)\]\s*)?([\w$\\]+)\s*;",
                         m.group(2), re.M):
        hi, lo = d.group(2), d.group(3)
        w = abs(int(hi) - int(lo)) + 1 if hi is not None else 1
        decl[d.group(4)] = (d.group(1), w, hi, lo)
    ports = []
    for p in order:
        if p not in decl:
            sys.exit(f"chip_padring: port {p} of {top} has no declaration")
        if decl[p][0] == "inout":
            sys.exit(f"chip_padring: inout port {p}: not supported")
        ports.append((p, *decl[p]))
    return ports


def bits(ports):
    """One entry per pad: (pad instance name, port reference, direction)."""
    out = []
    for name, d, w, hi, lo in ports:
        if w == 1:
            out.append((f"pad_{name}", name, d))
        else:
            step = 1 if int(hi) >= int(lo) else -1
            for i in range(int(lo), int(hi) + step, step):
                out.append((f"pad_{name}_{i}", f"{name}[{i}]", d))
    return out


def wrapper(ports, top):
    """chip_pads: the core and its pads, in Verilog."""
    hdr = []
    for name, d, w, hi, lo in ports:
        rng = f"[{hi}:{lo}] " if w > 1 else ""
        hdr.append(f"    {'input ' if d == 'input' else 'output'} wire {rng}{name}")
    lines = ["`default_nettype none",
             "// Made by scripts/chip_padring.py (roadmap X7): the core and its pads.",
             "module chip_pads (", ",\n".join(hdr), ");"]
    conn = []
    for name, d, w, hi, lo in ports:
        rng = f"[{hi}:{lo}] " if w > 1 else ""
        lines.append(f"    wire {rng}c_{name};")
        conn.append(f".{name}(c_{name})")
    lines.append(f"    {top} u_core ({', '.join(conn)});")
    # A buffer between each pad and the core (padbuf_*), placed at the
    # core's edge in front of its pad (padring.tcl, after global placement):
    # the long wire into the core is then a net between standard cells,
    # which the global router's antenna repair treats; it left the nets on
    # the pads' own pins alone (8 of them over the Metal2 ratio on the
    # self-test block before this).
    for inst, ref, d in bits(ports):
        core = "c_" + ref
        pw = "p_" + inst
        lines.append(f"    wire {pw};")
        if d == "input":
            lines.append(f"    {IO}__in_c {inst} (.PAD({ref}), .Y({pw}), .PU(1'b0), .PD(1'b0));")
            lines.append(f"    {LIB}__buf_2 padbuf_{inst[4:]} (.I({pw}), .Z({core}));")
        else:
            lines.append(f"    {LIB}__buf_2 padbuf_{inst[4:]} (.I({core}), .Z({pw}));")
            lines.append(f"    {IO}__bi_t {inst} (.PAD({ref}), .A({pw}), .OE(1'b1), .IE(1'b0),"
                         f" .CS(1'b0), .SL(1'b0), .PU(1'b0), .PD(1'b0), .PDRV0(1'b1), .PDRV1(1'b0), .Y());")
    # The supply pads have no signal pins: padring.tcl creates them.
    lines += ["endmodule", "`default_nettype wire", ""]
    return "\n".join(lines)


def ring(ports, die):
    """padring.tcl: the I/O rows, the pads placed evenly, corners, fill."""
    sig = [inst for inst, _, _ in bits(ports)]
    n = math.ceil(len(sig) / 4)
    sides = [sig[i * n:(i + 1) * n] for i in range(4)]
    rows = ["IO_SOUTH", "IO_EAST", "IO_NORTH", "IO_WEST"]
    span = die - 2 * COR
    tcl = ["# Made by scripts/chip_padring.py (roadmap X7); sourced by asic/layout.tcl.",
           f"read_lef {ROOT}/asic/io_sites.lef",
           "make_io_sites -horizontal_site GF_IO_Site -vertical_site GF_IO_Site"
           " -corner_site GF_COR_Site -offset 0",
           ]
    for k, (row, pads) in enumerate(zip(rows, sides)):
        side = "nesw"[[2, 1, 0, 3][k]]
        order = [f"pwr_{side}0", f"gnd_{side}0"] + pads + [f"gnd_{side}1", f"pwr_{side}1"]
        # Spread over the side: equal gaps, each position a whole micron.
        gap = (span - len(order) * PAD_W) / (len(order) + 1)
        if gap < 0:
            sys.exit(f"chip_padring: {len(order)} pads do not fit a side of {span} um")
        for j, inst in enumerate(order):
            loc = COR + gap * (j + 1) + PAD_W * j
            master = (f"-master {IO}__dvdd " if inst.startswith("pwr_") else
                      f"-master {IO}__dvss " if inst.startswith("gnd_") else "")
            tcl.append(f"place_pad {master}-row {row} -location {math.floor(loc)} {inst}")
    tcl += [f"place_corners {IO}__cor",
            f"place_io_fill -row IO_NORTH {IO}__fill10 {IO}__fill5 {IO}__fill1",
            f"place_io_fill -row IO_SOUTH {IO}__fill10 {IO}__fill5 {IO}__fill1",
            f"place_io_fill -row IO_EAST {IO}__fill10 {IO}__fill5 {IO}__fill1",
            f"place_io_fill -row IO_WEST {IO}__fill10 {IO}__fill5 {IO}__fill1",
            "connect_by_abutment",
            "place_io_terminals */PAD",
            "remove_io_rows",
            "",
            "# Called by asic/layout.tcl after global placement: each pad's buffer",
            "# moved to the core's edge in front of the pad (the detailed placement",
            "# that follows makes it legal).",
            "proc place_pad_buffers {} {",
            "    set block [ord::get_db_block]",
            "    set core [$block getCoreArea]",
            "    set m [expr {10 * [$block getDbUnitsPerMicron]}]",
            "    foreach {buf pad} {" + " ".join(f"padbuf_{i[4:]} {i}" for i in sig) + "} {",
            "        set b [$block findInst $buf]",
            "        set p [[$block findInst $pad] getBBox]",
            "        set px [expr {([$p xMin] + [$p xMax]) / 2}]",
            "        set py [expr {([$p yMin] + [$p yMax]) / 2}]",
            "        # The side the pad is on: the nearest edge of the core.",
            "        set x [expr {max([$core xMin] + $m, min([$core xMax] - $m, $px))}]",
            "        set y [expr {max([$core yMin] + $m, min([$core yMax] - $m, $py))}]",
            "        $b setLocation $x $y",
            "        $b setPlacementStatus PLACED",
            "    }",
            "}",
            ""]
    return "\n".join(tcl)


def trim_lef(src, dst, keep=2.0):
    """A copy of a pad cell's LEF whose signal pins keep only the part within
    `keep` um of the core-side edge (y = 350). The pins are long Metal2
    strips reaching 86 um into the cell, under obstructions on every layer
    but a 1.6 um strip along that edge; the global router aimed at their
    middles, inside the pad, where it has no room, and gave up (GRT-0119).
    The cut abstract only tells the router where to arrive; the layout and
    LVS use the PDK's own GDS of the pad, unchanged."""
    out, pin, layer = [], None, None
    for line in Path(src).read_text().splitlines():
        t = line.split()
        if t[:1] == ["PIN"]:
            pin = t[1]
        elif t[:1] == ["END"] and pin and t[1:2] == [pin]:
            pin = None
        elif t[:1] == ["LAYER"]:
            layer = t[1]
        if pin and pin not in ("PAD", "DVDD", "DVSS", "VDD", "VSS") and t[:1] == ["RECT"]:
            x1, y1, x2, y2 = map(float, t[1:5])
            if y2 < PAD_H - 0.01:
                continue                        # a part away from the edge
            y1 = max(y1, PAD_H - keep)
            line = f"        RECT {x1:.3f} {y1:.3f} {x2:.3f} {y2:.3f} ;"
        out.append(line)
    Path(dst).write_text("\n".join(out) + "\n")


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--netlist", required=True)
    ap.add_argument("--top", required=True)
    ap.add_argument("--out", required=True)
    ap.add_argument("--die", type=float, required=True, help="die side in um")
    a = ap.parse_args()
    out = Path(a.out)
    out.mkdir(parents=True, exist_ok=True)
    ports = core_ports(a.netlist, a.top)
    (out / "pads_wrap.v").write_text(wrapper(ports, a.top))
    (out / "pads_stubs.v").write_text(STUBS)
    (out / "padring.tcl").write_text(ring(ports, a.die))
    lefdir = BUILD / f"pdk/gf180mcuC/libs.ref/{IO}/lef"
    (out / "io_lef").mkdir(exist_ok=True)
    for f in sorted(lefdir.glob(f"{IO}__*.lef")):
        trim_lef(f, out / "io_lef" / f.name)
    liberty = BUILD / f"pdk/gf180mcuC/libs.ref/{LIB}/lib/{LIB}__tt_025C_5v00.lib"
    ys = out / "pads.ys"
    ys.write_text(f"""read_liberty -lib {liberty}
read_verilog -lib {out / 'pads_stubs.v'}
read_verilog {Path(a.netlist).resolve()}
read_verilog {out / 'pads_wrap.v'}
hierarchy -top chip_pads
opt_clean
hilomap -hicell {LIB}__tieh Z -locell {LIB}__tiel ZN
opt_clean
check -assert
write_verilog -noattr -noexpr {out / 'pads.v'}
""")
    r = subprocess.run([str(BUILD / "fpga-venv/bin/yowasp-yosys"), "-q", str(ys)],
                       capture_output=True, text=True)
    if r.returncode != 0:
        print(r.stdout[-3000:] + r.stderr[-3000:])
        sys.exit("chip_padring: yosys failed")
    n = len(bits(ports))
    print(f"chip_padring: {a.top}: {n} signal pads and 16 supply pads, die {a.die} um square, in {out}")


if __name__ == "__main__":
    main()
