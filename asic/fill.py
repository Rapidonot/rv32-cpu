# fill.py - KLayout batch script (roadmap X7, docs/CHIP.md "Metal fill"):
# dummy metal on Metal1 to Metal5 wherever the layout leaves room, so that
# each covers more than 30% of the die (the PDK's density deck, rules M1.4
# to M5.4 and MT.4 in density.drc), and the coverage of each before and after.
#
#   klayout -b -r asic/fill.py -rd gds_in=... -rd gds_out=... [-rd keep=2.0]
#
# The fill is squares of SIDE um on each metal's dummy datatype (34/4, 36/4,
# 42/4, 46/4, 81/4: the decks count drawn and dummy metal alike), on a grid
# of PITCH um, placed only where a square lies wholly inside the die and at
# least KEEP um from every drawn shape of that metal, from its blockage
# layer and from every pad cell (the pads are the PDK's own layout and keep
# theirs). Nothing drawn is moved or changed; the fill connects to nothing.
# KEEP (2 um) is above every spacing rule of these metals for the wires
# this layout has, SIDE (3 um) above every minimum width and area.
import pya

KEEP = float(keep) if "keep" in globals() and keep else 2.0
SIDE = 3.0
PITCH = 4.5
METALS = [("Metal1", 34), ("Metal2", 36), ("Metal3", 42), ("Metal4", 46), ("Metal5", 81)]

ly = pya.Layout()
ly.read(gds_in)
top = ly.top_cell()
dbu = ly.dbu
die = pya.Region(top.bbox())
die_area = die.area()


def um(x):
    return int(round(x / dbu))


# The pads' outlines: no fill inside them.
pads = pya.Region()
for inst in top.each_inst():
    if inst.cell.name.startswith("gf180mcu_fd_io__"):
        pads.insert(inst.bbox())


def coverage(layer):
    r = pya.Region()
    for dt in (0, 4):
        li = ly.find_layer(layer, dt)
        if li is not None:
            r += pya.Region(top.begin_shapes_rec(li))
    return r.merged().area() / die_area * 100


lines = []
for name, layer in METALS:
    before = coverage(layer)
    li = ly.layer(layer, 0)
    blk = ly.layer(layer, 5)
    dummy = ly.layer(layer, 4)
    keepout = (pya.Region(top.begin_shapes_rec(li)) + pya.Region(top.begin_shapes_rec(blk))).merged().sized(um(KEEP))
    room = die.sized(-um(KEEP)) - keepout - pads.sized(um(KEEP))
    fc = ly.create_cell(f"FILL_{name}")
    fc.shapes(dummy).insert(pya.Box(0, 0, um(SIDE), um(SIDE)))
    # fill_region places the cell wherever its box (the square plus half
    # the gap on every side) lies inside the room left.
    half = um((PITCH - SIDE) / 2)
    fc_box = pya.Box(-half, -half, um(SIDE) + half, um(SIDE) + half)
    top.fill_region(room, fc.cell_index(), fc_box, pya.Point(0, 0))
    after = coverage(layer)
    lines.append(f"fill: {name}: {before:.1f}% before, {after:.1f}% after")

ly.write(gds_out)
print("\n".join(lines))
