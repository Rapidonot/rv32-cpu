# Pictures of the chip's layout for docs/ (make chip-pictures, docs/CHIP.md).
#
#   klayout -b -r asic/chip_pictures.py -rd gds=build/chip_layout/chip.gds \
#           -rd out=docs [-rd die_px=2400] [-rd close_px=1600] [-rd close=25]
#           [-rd prefix=chip2]
#
# Writes <out>/chip-layout.png (the whole die: the routing layers only, one
# colour each, so the wires' density and the power grid show; every cell
# layer drawn at that scale is a uniform wash) and <out>/chip-closeup.png (a
# square of <close> um at the centre of the die, every layer: the cells'
# diffusion, polysilicon and Metal1 with the routed wires and vias over
# them). The layers' numbers are GF180MCU's (the PDK's gf180mcu.lyp).
import pya

die_px = int(globals().get("die_px", "2400"))
close_px = int(globals().get("close_px", "1600"))
close = float(globals().get("close", "25"))
prefix = globals().get("prefix", "chip")    # chip2 for the second chip (X6)

# name, layer/datatype, colour, dither pattern (0 solid, 1 hollow, 2.. hatched)
CELL_LAYERS = [
    ("Nwell", 21, 0, 0x404870, 1),
    ("COMP", 22, 0, 0x2e8b3e, 0),
    ("Poly2", 30, 0, 0xd03030, 0),
    ("Contact", 33, 0, 0xffffff, 0),
    ("Metal1", 34, 0, 0x4f7fe0, 0),
]
ROUTE_LAYERS = [
    ("Metal2", 36, 0, 0xffe020, 1),
    ("Via1", 35, 0, 0xffffff, 0),
    ("Metal3", 42, 0, 0xff50f0, 1),
    ("Via2", 38, 0, 0xffffff, 0),
    ("Metal4", 46, 0, 0x30e0e0, 1),
    ("Via3", 40, 0, 0xffffff, 0),
    ("Metal5", 81, 0, 0xff8020, 1),
    ("Via4", 41, 0, 0xffffff, 0),
]


def show(view, layers, transparent, solid=False):
    view.clear_layers()
    for name, l, d, colour, dither in layers:
        if solid:
            dither = 0
        p = pya.LayerPropertiesNode()
        p.source = f"{l}/{d}@1"
        p.name = name
        p.fill_color = colour
        p.frame_color = colour
        p.dither_pattern = dither
        p.transparent = transparent
        p.width = 1 if solid or dither != 1 else 3
        view.insert_layer(view.end_layers(), p)


view = pya.LayoutView()
view.load_layout(gds, False)
view.max_hier()
view.set_config("background-color", "#000000")
view.set_config("grid-visible", "false")
view.set_config("text-visible", "false")
view.set_config("cell-box-visible", "false")
top = view.cellview(0).layout().top_cell()
b = top.dbbox()

# The whole die: routing only. Metal2 is drawn first, so the straps of the
# power grid on Metal4 and Metal5 lie over the signal wiring.
show(view, [x for x in ROUTE_LAYERS if not x[0].startswith("Via")], False, solid=True)
view.zoom_box(b)
view.save_image(f"{out}/{prefix}-layout.png", die_px, die_px)

# The close-up: the cells' layers solid, the wires above them hatched or
# in outline so that what lies under them shows through.
show(view, CELL_LAYERS + ROUTE_LAYERS, False)
c = b.center()
view.zoom_box(pya.DBox(c.x - close / 2, c.y - close / 2, c.x + close / 2, c.y + close / 2))
view.save_image(f"{out}/{prefix}-closeup.png", close_px, close_px)
print(f"chip_pictures: {out}/{prefix}-layout.png (die {b.width():.1f} x {b.height():.1f} um), "
      f"{out}/{prefix}-closeup.png ({close:g} x {close:g} um at the centre)")
