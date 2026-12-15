# def2gds.py - KLayout batch script (make chip-layout, docs/CHIP.md): turn the
# routed DEF into the chip's GDS, with each standard cell's own layout from
# the PDK in place of its LEF abstract, and draw pictures of it.
#
#   klayout -b -r asic/def2gds.py -rd pdk=... -rd def_in=... -rd gds_out=... -rd png=...
#
# Fails if a cell of the DEF has no layout in the PDK's GDS.
import sys
import pya

lib = "gf180mcu_fd_sc_mcu7t5v0"
ref = f"{pdk}/libs.ref/{lib}"
tech = pya.Technology()
tech.load(f"{pdk}/libs.tech/klayout/tech/gf180mcu.lyt")
opt = tech.load_layout_options
cfg = opt.lefdef_config
cfg.map_file = f"{pdk}/libs.tech/klayout/tech/gf180mcu.map"
cfg.lef_files = [f"{ref}/techlef/{lib}__nom.tlef", f"{ref}/lef/{lib}.lef"]
# With a pad ring (roadmap X7): io_lef=<scripts/chip_padring.py's io_lef>;
# the pads' layouts come from the PDK's gf180mcu_fd_io GDS.
io = "gf180mcu_fd_io"
try:
    io_lef
except NameError:
    io_lef = ""
if io_lef:
    import glob
    cfg.lef_files = cfg.lef_files + sorted(glob.glob(f"{io_lef}/{io}__*.lef"))
cfg.read_lef_with_def = False
cfg.dbu = 0.0005
# The cells come in as empty shells named after their LEF macros, filled
# below from the PDK's GDS.
cfg.macro_resolution_mode = 1

ly = pya.Layout()
ly.dbu = 0.0005
ly.read(def_in, opt)
top = ly.top_cell()
# The standard cells (the others are the vias the DEF defines, drawn already).
used = {ly.cell(ci).name for ci in top.each_child_cell()
        if ly.cell(ci).name.startswith(lib + "__") or ly.cell(ci).name.startswith(io + "__")}

cells = pya.Layout()
cells.read(f"{ref}/gds/{lib}.gds")
if io_lef:
    cells.read(f"{pdk}/libs.ref/{io}/gds/{io}.gds")
missing = []
for name in sorted(used):
    src = cells.cell(name)
    if src is None:
        missing.append(name)
        continue
    dst = ly.cell(name)
    dst.clear()
    dst.copy_tree(src)
if missing:
    print("def2gds: cells without layout in the PDK: " + " ".join(missing))
    sys.exit(1)
ly.write(gds_out)
print(f"def2gds: {gds_out}: top cell {top.name}, {len(used)} kinds of cell, "
      f"die {top.dbbox().width():.1f} x {top.dbbox().height():.1f} um")

# Pictures: the whole chip, and its lower left corner (80 um square) close up.
if png:
    view = pya.LayoutView()
    view.load_layout(gds_out, False)
    view.load_layer_props(f"{pdk}/libs.tech/klayout/tech/gf180mcu.lyp")
    view.max_hier()
    view.set_config("background-color", "#000000")
    view.set_config("grid-visible", "false")
    view.zoom_fit()
    view.save_image(png + "_full.png", 1600, 1600)
    b = top.dbbox()
    view.zoom_box(pya.DBox(b.left, b.bottom, b.left + 80, b.bottom + 80))
    view.save_image(png + "_corner.png", 1600, 1600)
    print(f"def2gds: pictures {png}_full.png, {png}_corner.png")
