# lvs_compare.py - KLayout batch script (make chip-layout, scripts/chip_lvs.py):
# compare the transistor netlist that the PDK's LVS deck extracted from the
# GDS with the schematic, with every transistor's body tied to its supply
# on both sides (p-channel to VDD, n-channel to VSS).
#
#   klayout -b -r asic/lvs_compare.py -rd layout=... -rd schematic=... -rd top=chip_top [-rd sub=...]
#     [-rd dump=DIR: write both netlists as prepared here to DIR and compare nothing]
#
# Why the bodies: this PDK's KLayout deck extracts each n-well strip as a net
# of its own (it does not join the well taps' n-diffusion to the well) and
# the p-substrate as one global net, while in the schematic the cells' VNW
# and VPW pins are VDD and VSS. So the deck's own comparison cannot match on
# these nets. Everything else (every transistor, its size, and how gates,
# sources and drains connect, inside the cells and between them) is
# compared; whether the wells are tied to the supplies is not (docs/CHIP.md).
import sys
import pya

try:
    sub
except NameError:
    sub = "gf180mcu_gnd"        # the substrate net's name (chip_lvs.py --sub)


def read(path):
    nl = pya.Netlist()
    nl.read(path, pya.NetlistSpiceReader())
    return nl


def tie_bodies(nl):
    for c in nl.each_circuit():
        nets = {n.name: n for n in c.each_net() if n.name}
        vdd, vss = nets.get("VDD"), nets.get("VSS")
        for d in c.each_device():
            cls = d.device_class().name.lower()
            # The antenna cell's diodes: n+ in the substrate (anode on the
            # substrate) and p+ in an n-well (cathode on the well).
            if "nd2ps" in cls:
                if vss is None:
                    vss = c.create_net("VSS")
                d.connect_terminal("A", vss)
                continue
            if "pd2nw" in cls:
                if vdd is None:
                    vdd = c.create_net("VDD")
                d.connect_terminal("C", vdd)
                continue
            if "pfet" in cls:
                if vdd is None:
                    vdd = c.create_net("VDD")
                d.connect_terminal("B", vdd)
            elif "nfet" in cls:
                if vss is None:
                    vss = c.create_net("VSS")
                d.connect_terminal("B", vss)
    nl.purge_nets()


def keep_top(nl):
    """Drop the library's cells that the chip does not use."""
    t = nl.circuit_by_name(top)
    used, todo = set(), [t]
    while todo:
        c = todo.pop()
        if c.name in used:
            continue
        used.add(c.name)
        todo += [sc.circuit_ref() for sc in c.each_subcircuit()]
    for c in [c for c in nl.each_circuit() if c.name not in used]:
        nl.remove(c)


lay = read(layout)
sch = read(schematic)
for nl in (lay, sch):
    keep_top(nl)
    # The deck extracts the antenna cell's diodes in the chip's top cell
    # (their other side is the well or the substrate, which belong to the
    # top), the schematic has them inside the cell: the cell is dissolved
    # on both sides.
    for c in [c for c in nl.each_circuit() if c.name.lower().endswith("__antenna")]:
        nl.flatten_circuit(c)
    tie_bodies(nl)
    nl.make_top_level_pins()
    # Cells without devices (fillers, taps, end caps) are dissolved; nothing
    # else is purged, so that a port left dangling stays a pin and is compared.
    for c in [c for c in nl.each_circuit() if c.name.lower() != top.lower()
              and not any(True for _ in c.each_device())
              and not any(True for _ in c.each_subcircuit())]:
        nl.flatten_circuit(c)
    nl.combine_devices()

try:
    dump
except NameError:
    dump = ""
if dump:
    # Write the two netlists as prepared above (bodies tied, antenna and
    # empty cells dissolved, parallel devices combined) for a second
    # comparer, Netgen (scripts/chip_lvs_netgen.py), and stop.
    w = pya.NetlistSpiceWriter()
    w.use_net_names = True
    lay.write(dump + "/layout.spice", w, "extracted from the GDS, prepared by asic/lvs_compare.py")
    sch.write(dump + "/schematic.spice", w, "the schematic, prepared by asic/lvs_compare.py")
    print(f"lvs_compare: wrote {dump}/layout.spice and {dump}/schematic.spice")
    sys.exit(0)

cmp = pya.NetlistComparer()
xref = pya.NetlistCrossReference()
ok = cmp.compare(lay, sch, xref)
bad = 0
for cp in xref.each_circuit_pair():
    if cp.status() == pya.NetlistCrossReference.Match:
        continue
    a, b = cp.first(), cp.second()
    print(f"lvs_compare: circuit {a.name if a else '-'} / {b.name if b else '-'}: {cp.status()}")
    for kind, it in (("net", xref.each_net_pair(cp)), ("device", xref.each_device_pair(cp)),
                     ("subcircuit", xref.each_subcircuit_pair(cp)), ("pin", xref.each_pin_pair(cp))):
        n = 0
        for p in it:
            if p.status() == pya.NetlistCrossReference.Match:
                continue
            if n < 8:
                f, s = p.first(), p.second()
                print(f"  {kind} {f.expanded_name() if f else '-'} / {s.expanded_name() if s else '-'}: {p.status()}")
            n += 1
        if n:
            print(f"  ({n} {kind}s not matched)")
            bad += n
# KLayout's comparer matches pins by what they connect to and lets a pin
# that one side lacks pass (a port whose wire is cut off in the layout loses
# its pin there): the chip's pins must be the same by name on both sides.
def pin_names(nl):
    # Not the substrate's: with the bodies tied, it connects nothing.
    return {p.name().upper() for p in nl.circuit_by_name(top).each_pin()} - {sub.upper()}


only_lay = pin_names(lay) - pin_names(sch)
only_sch = pin_names(sch) - pin_names(lay)
if only_lay or only_sch:
    ok = False
    print(f"lvs_compare: pins only in the layout: {sorted(only_lay)}; only in the schematic: {sorted(only_sch)}")
cells = sum(1 for _ in lay.each_circuit())
devs = sum(sum(1 for _ in c.each_device()) for c in lay.each_circuit())
print(f"lvs_compare: {cells} circuits, {devs} transistors in the layout's cells: "
      + ("netlists match" if ok else "netlists do NOT match"))
sys.exit(0 if ok else 1)
