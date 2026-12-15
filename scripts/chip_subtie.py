#!/usr/bin/env python3
"""The substrate's tie to VSS (roadmap X7, docs/CHIP.md, "The wells and the
substrate in LVS").

The PDK's LVS deck extracts the p-substrate as a global net of its own
(scripts/chip_lvs.py, --sub) and does not join it to VSS through the taps,
so LVS cannot see a substrate that reaches no supply. This check does that
part by itself, on the GDS: the substrate taps are p+ diffusion outside the
n-wells and the deep n-wells (comp and pplus, not nwell, not dnwell: the
well-tap cells' and the pads' guard rings'); their nets are traced through
contact, Metal1 to Metal5 and the vias (KLayout's LayoutToNetlist, the
deck's layer numbers for gf180mcuC with 5 metals), and named by the top
cell's labels on Metal5 (81/10, where the layout writes VDD and VSS).

Passes when at least one tap is on VSS and none is on another named net
(a tap on VDD, say, would short the supply through the substrate). Taps on
unnamed nets are counted and printed; they are allowed (a cell's own tap
reaching no wire) only up to --max-floating.

--fault cut: the same check with every contact on a tap removed first; it
must fail (no tap reaches VSS), which shows the check can fail.

Run with python3; it runs itself inside KLayout (klayout -b -r).
"""
import subprocess
import sys

try:
    import pya  # noqa: F401  (inside KLayout)
    INSIDE = True
except ImportError:
    INSIDE = False


def outside(argv):
    import argparse
    ap = argparse.ArgumentParser()
    ap.add_argument("--gds", required=True)
    ap.add_argument("--top", default="")
    ap.add_argument("--fault", choices=["none", "cut"], default="none")
    ap.add_argument("--max-floating", type=int, default=0)
    a = ap.parse_args(argv)
    r = subprocess.run(["klayout", "-b", "-r", __file__, "-rd", f"gds={a.gds}", "-rd", f"top={a.top}",
                        "-rd", f"fault={a.fault}", "-rd", f"max_floating={a.max_floating}"],
                       capture_output=True, text=True)
    out = r.stdout + r.stderr
    print("\n".join(l for l in out.splitlines() if l.startswith("chip_subtie")))
    ok = "chip_subtie: substrate tied to VSS" in out and r.returncode == 0
    if not ok and "chip_subtie:" not in out:
        print(out[-2000:])
    return 0 if ok else 1


def inside():
    g = globals()
    gds, top_name, fault = g["gds"], g.get("top", ""), g.get("fault", "none")
    max_floating = int(g.get("max_floating", "0"))
    ly = pya.Layout()
    ly.read(gds)
    top = ly.cell(top_name) if top_name else ly.top_cell()
    l2n = pya.LayoutToNetlist(pya.RecursiveShapeIterator(ly, top, []))

    def P(l, d):
        return l2n.make_polygon_layer(ly.layer(l, d))
    comp, pplus, nwell, dnwell = P(22, 0), P(31, 0), P(21, 0), P(12, 0)
    contact = P(33, 0)
    metals = [P(34, 0) + P(34, 4), P(36, 0) + P(36, 4), P(42, 0) + P(42, 4),
              P(46, 0) + P(46, 4), P(81, 0) + P(81, 4)]
    vias = [P(35, 0), P(38, 0), P(40, 0), P(41, 0)]
    tap = (comp & pplus) - nwell - dnwell
    if fault == "cut":
        contact = contact - tap
    for name, reg in [("tap", tap), ("contact", contact)] + \
            [(f"m{i + 1}", m) for i, m in enumerate(metals)] + [(f"v{i + 1}", v) for i, v in enumerate(vias)]:
        try:
            l2n.register(reg, name)
        except RuntimeError:
            pass                        # a layer straight from the layout: registered already
    lab5 = l2n.make_text_layer(ly.layer(81, 10), "lab5")
    l2n.connect(tap)
    l2n.connect(tap, contact)
    l2n.connect(contact, metals[0])
    for i, v in enumerate(vias):
        l2n.connect(metals[i], v)
        l2n.connect(v, metals[i + 1])
    for m in metals:
        l2n.connect(m)
    l2n.connect(metals[4], lab5)
    l2n.extract_netlist()
    nl = l2n.netlist()
    circ = nl.circuit_by_name(top.name)
    # Taps in the cells below the top reach their nets through pins up the
    # hierarchy: walk from each tap shape's net to the top by flattening.
    nl.flatten()
    circ = nl.circuit_by_name(top.name)
    on = {}
    floating = 0
    total = 0
    for net in circ.each_net():
        shapes = l2n.shapes_of_net(net, tap, True)
        n = shapes.count()
        if n == 0:
            continue
        total += n
        name = net.name or ""
        if not name:
            floating += n
        else:
            on[name] = on.get(name, 0) + n
    print(f"chip_subtie: {total} substrate tap shapes; on named nets: {dict(sorted(on.items()))}; "
          f"on unnamed nets: {floating}" + (" (contacts on the taps cut)" if fault == "cut" else ""))
    others = {k: v for k, v in on.items() if k != "VSS"}
    if on.get("VSS", 0) == 0:
        print("chip_subtie: FAIL: no substrate tap reaches VSS")
    elif others:
        print(f"chip_subtie: FAIL: substrate taps on nets other than VSS: {others}")
    elif floating > max_floating:
        print(f"chip_subtie: FAIL: {floating} tap shapes reach no named net (allowed {max_floating})")
    else:
        print("chip_subtie: substrate tied to VSS")


if INSIDE:
    inside()
elif __name__ == "__main__":
    sys.exit(outside(sys.argv[1:]))
