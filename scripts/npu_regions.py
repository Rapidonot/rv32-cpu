#!/usr/bin/env python3
"""The neural engine's floorplan regions (roadmap N2; make npu-chip-layout,
docs/CHIP.md, "The neural engine").

    npu_regions.py --netlist build/npu_chip/npu_synth.v --out DIR

The engine is synthesized flat (asic/synth_npu.ys): npu/npu.v is not to be
edited, and its 64 multiply-accumulate units are a generate loop, not
modules. So the units are found again in the netlist. Each flip-flop is
named by the register it holds (the net on its Q pin): unit k's are
pa[k], pb[k] and acc[k]; memory A's are amem[*] and a_rdata, W's wmem[*]
and w_rdata, O's omem[*] and o_rdata. Every other flip-flop (the
registers, the DMA, the sequencer, the skew registers that feed the grid's
edges, the biases, the requantisation) is "control". A logic cell belongs
to a group when every flip-flop its output reaches before the next
flip-flop (its forward cone) is that group's; a cell whose output reaches
several groups, or an output pin, is control's. So unit k's multiplier and
adder are unit k's, and a decoder shared by all of memory A's words is
memory A's. Then each row's readout (r0..r7: the multiplexer that picks
one of the row's sums and the requantisation after it) is taken out of
control: the cells reached forward from one row's units only (see assign).

Writes DIR/regions_npu_data.tcl for asic/regions_npu.tcl: the regions as
fractions of the core, and each group's instance names; and prints the
groups' cell counts and areas.

The floorplan, the grid's units in the order of npu/npu.v's picture (row i
of the grid is fed from the left by lane i of A, column j from above by
lane j of W, the columns are written out to O and back to A), each row's
readout (r) on its left:

        +---------+--------------------------------------+
        | control |                 W                    |
        +---------+----+----+----+----+----+----+---+----+
        |         | r0 |0,0 |0,1 | .. |    |    |   |0,7 |
        |    A    +----+----+----+----+----+----+---+----+
        |         | r1 |1,0 |    |    |    |    |   |    |
        |         +----+----  ...                        |
        +---------+    |                                 |
        |    O    | r7 |7,0 |    |    |    |    |   |7,7 |
        +---------+----+----+----+----+----+----+---+----+
"""
import argparse
import re
import sys
from collections import defaultdict
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
LIB = ROOT / "build/pdk/gf180mcuC/libs.ref/gf180mcu_fd_sc_mcu7t5v0/lib/gf180mcu_fd_sc_mcu7t5v0__tt_025C_5v00.lib"
N = 8
READOUT = True      # each row's readout in a region beside its row (see assign)
ROOM = {}           # --room G=F: group G's region F times its share of the cells' area
GRID_ONLY = False   # --grid-only: regions for the 64 units only (a trial)


def read_lib(path):
    """Each cell's area and its output pins, from the Liberty file."""
    area, outs, seq = {}, defaultdict(set), set()
    cell = pin = None
    for line in path.read_text().splitlines():
        m = re.match(r'\s*cell\s*\(\s*"?([\w]+)"?\s*\)', line)
        if m:
            cell, pin = m.group(1), None
            continue
        m = re.match(r'\s*pin\s*\(\s*"?(\w+)"?\s*\)', line)
        if m and cell:
            pin = m.group(1)
            continue
        m = re.match(r'\s*area\s*:\s*([\d.]+)', line)
        if m and cell and pin is None:
            area[cell] = float(m.group(1))
        m = re.match(r'\s*direction\s*:\s*"?(\w+)', line)
        if m and cell and pin and m.group(1) == "output":
            outs[cell].add(pin)
        if re.match(r'\s*ff\s*\(', line) and cell:
            seq.add(cell)
    return area, outs, seq


def read_netlist(path):
    """The instances of the one module: (cell, name, {pin: net})."""
    text = path.read_text()
    insts = []
    for m in re.finditer(r'^\s*(gf180mcu_\w+)\s+(\S+)\s*\((.*?)\);', text, re.S | re.M):
        pins = {}
        for p in re.finditer(r'\.(\w+)\s*\(\s*(.*?)\s*\)\s*(?:,|$)', m.group(3), re.S):
            pins[p.group(1)] = re.sub(r'\s+', ' ', p.group(2)).strip()
        insts.append((m.group(1), m.group(2), pins))
    return insts


def group_of_reg(net):
    """The group of a flip-flop, from the net on its Q pin."""
    m = re.match(r'\\?(pa|pb|acc)\[(\d+)\]', net)
    if m:
        return f"u{int(m.group(2)) // N}{int(m.group(2)) % N}"
    for g, pfx in (("amem", ("amem[", "a_rdata")), ("wmem", ("wmem[", "w_rdata")),
                   ("omem", ("omem[", "o_rdata"))):
        if net.lstrip("\\").startswith(pfx):
            return g
    return "ctrl"


def assign(insts, outs, seq):
    """Each instance's group (see the module's description)."""
    driver_of = {}           # net -> instance index
    loads = defaultdict(list)
    for k, (cell, name, pins) in enumerate(insts):
        for p, net in pins.items():
            if p in outs.get(cell, ()):
                driver_of[net] = k
            else:
                loads[net].append(k)
    group = {}
    for k, (cell, name, pins) in enumerate(insts):
        if cell in seq:
            group[k] = group_of_reg(pins.get("Q", ""))
    # Backward from each flip-flop's inputs through the logic: a cell
    # reached from two groups is control's.
    for k in list(group):
        g = group[k]
        cell, name, pins = insts[k]
        stack = [net for p, net in pins.items() if p not in outs.get(cell, ())]
        seen = set()
        while stack:
            net = stack.pop()
            d = driver_of.get(net)
            if d is None or d in seen or insts[d][0] in seq:
                continue
            seen.add(d)
            old = group.get(d)
            if old is None:
                group[d] = g
            elif old != g:
                group[d] = "ctrl"
            dc, _, dp = insts[d]
            stack.extend(n for p, n in dp.items() if p not in outs.get(dc, ()))
    for k in range(len(insts)):
        group.setdefault(k, "ctrl")
    # Each row's readout: the column multiplexer that picks one of the
    # row's eight sums and the requantisation after it reach the memories
    # (O raw, A requantised), so they fall to control above; but each is
    # reached forward from one row's units only. Given control's region,
    # 2,048 wires (every bit of every sum) crossed the core to its corner
    # and the global route was still at its maze routing after 25 minutes (twentieth
    # backup run). As groups r0..r7, beside their rows, they are short.
    if READOUT:
        loads = defaultdict(list)
        for k, (cell, name, pins) in enumerate(insts):
            for p, net in pins.items():
                if p not in outs.get(cell, ()):
                    loads[net].append(k)
        rows = defaultdict(set)
        for k, (cell, name, pins) in enumerate(insts):
            if cell in seq and group[k].startswith("u"):
                r = group[k][1]
                stack, seen = [pins.get("Q")], set()
                while stack:
                    for ld in loads.get(stack.pop(), ()):
                        if ld in seen or insts[ld][0] in seq or group[ld] != "ctrl":
                            continue
                        seen.add(ld)
                        rows[ld].add(r)
                        lc, _, lp = insts[ld]
                        stack.extend(n for p, n in lp.items() if p in outs.get(lc, ()))
        for k, rs in rows.items():
            if len(rs) == 1:
                group[k] = "r" + rs.pop()
    return group


def floorplan(area):
    """The regions as fractions of the core: (name, x0, y0, x1, y1)."""
    if GRID_ONLY:
        # The units only, as a square in the middle of the core's right
        # side, filled as the core is; the rest placed freely round it.
        tot = sum(area.values())
        side = (sum(v for g, v in area.items() if g.startswith("u")) / tot) ** 0.5
        gx0, gy0 = 1 - side - 0.02, (1 - side) / 2
        return [(f"u{i}{j}", gx0 + side * j / N, gy0 + side * (N - 1 - i) / N,
                 gx0 + side * (j + 1) / N, gy0 + side * (N - i) / N) for i in range(N) for j in range(N)]
    tot = sum(area.values())
    grid = sum(v for g, v in area.items() if re.fullmatch(r"[ur]\d+", g))
    cols = N + 1 if READOUT else N            # the readout's column on the left
    gw = (grid + area["wmem"]) / tot          # the grid's and W's width
    gh = grid / (grid + area["wmem"])         # the grid's height
    lw = 1 - gw
    left = area["ctrl"] + area["amem"] + area["omem"]
    o_h = area["omem"] / left
    a_h = area["amem"] / left
    regs = [("omem", 0, 0, lw, o_h),
            ("amem", 0, o_h, lw, o_h + a_h),
            ("ctrl", 0, o_h + a_h, lw, 1),
            ("wmem", lw, gh, 1, 1)]
    for i in range(N):
        y1 = gh * (N - i) / N                 # row 0 at the top
        if READOUT:
            regs.append((f"r{i}", lw, y1 - gh / N, lw + gw / cols, y1))
        for j in range(N):
            x0 = lw + gw * (j + cols - N) / cols
            regs.append((f"u{i}{j}", x0, y1 - gh / N, x0 + gw / cols, y1))
    return regs


def main():
    ap = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    ap.add_argument("--netlist", type=Path, default=ROOT / "build/npu_chip/npu_synth.v")
    ap.add_argument("--out", type=Path, required=True)
    ap.add_argument("--grid-only", action="store_true", help="regions for the 64 units only (a trial)")
    ap.add_argument("--room", action="append", default=[], metavar="G=F",
                    help="group G's region F times its share (e.g. wmem=1.6); a trial")
    a = ap.parse_args()
    global GRID_ONLY
    GRID_ONLY = a.grid_only
    for r in a.room:
        g, f = r.split("=")
        ROOM[g] = float(f)
    area_of, outs, seq = read_lib(LIB)
    insts = read_netlist(a.netlist)
    if not insts:
        sys.exit("npu_regions: no instances in the netlist")
    group = assign(insts, outs, seq)
    count, area = defaultdict(int), defaultdict(float)
    members = defaultdict(list)
    for k, (cell, name, pins) in enumerate(insts):
        g = group[k]
        count[g] += 1
        area[g] += area_of.get(cell, 0.0)
        members[g].append(name)
    units = [g for g in count if g.startswith("u")]
    if len(units) != N * N:
        sys.exit(f"npu_regions: {len(units)} units found in the netlist, not {N * N}")
    # Room by weight: the memories and the control get more of the core
    # than their cells' share (--room), as their wiring is denser.
    regs = floorplan({g: v * ROOM.get(g, 1.0) for g, v in area.items()})
    a.out.mkdir(parents=True, exist_ok=True)
    with open(a.out / "regions_npu_data.tcl", "w") as f:
        f.write("# Written by scripts/npu_regions.py: the neural engine's regions\n"
                "# (fractions of the core) and each group's instances.\n")
        f.write("set regions {\n")
        for name, x0, y0, x1, y1 in regs:
            f.write(f"    {name} {x0:.4f} {y0:.4f} {x1:.4f} {y1:.4f}\n")
        f.write("}\n")
        for name, *_ in regs:
            if name == "ctrl" or (GRID_ONLY and not name.startswith("u")):
                continue        # control: the cells in no group (asic/regions_npu.tcl)
            f.write(f"set members({name}) {{\n")
            for nm in members[name]:
                f.write("    {" + nm.lstrip("\\") + "}\n" if nm.startswith("\\") else f"    {nm}\n")
            f.write("}\n")
    ua = [area[g] for g in units]
    uc = [count[g] for g in units]
    print(f"npu_regions: {len(insts)} cells; 64 units of {min(uc)} to {max(uc)} cells "
          f"({min(ua):.0f} to {max(ua):.0f} um2), {sum(uc)} in all")
    for g in [f"r{i}" for i in range(N) if READOUT] + ["amem", "wmem", "omem", "ctrl"]:
        print(f"npu_regions: {g}: {count[g]} cells, {area[g]:.0f} um2")
    print(f"npu_regions: wrote {a.out / 'regions_npu_data.tcl'}")


if __name__ == "__main__":
    main()
