#!/usr/bin/env python3
"""The chip's layout (roadmap X3; make chip-layout, docs/CHIP.md).

    chip_layout.py run      OpenROAD (asic/layout.tcl): floorplan, power grid,
                            placement, clock tree, routing, filler, parasitics,
                            timing at three corners; KLayout: the GDS with the
                            cells' layout (asic/def2gds.py) and pictures; the
                            design-rule check (chip_drc.py) and layout versus
                            schematic (chip_lvs.py)
    chip_layout.py check    only the steps after OpenROAD (GDS, DRC, LVS)
    chip_layout.py sta --period NS
                            the routed layout's timing (asic/sta.tcl, a
                            fresh session; `run` does this at the layout's
                            own clock for its figures)
    chip_layout.py pictures the two pictures of docs/CHIP.md into docs/, from
                            the GDS that `run` left (make chip-pictures)
    chip_layout.py report   build/chip_layout/report.txt from what `run` and
                            the simulations of the routed netlist left

    --chip chip2            the second chip (roadmap X6: the CPU and the GPU,
                            make chip2-layout): build/chip2_layout, the
                            netlist of make chip2, the blocks' regions of
                            asic/regions2.tcl, and docs/chip2-layout.png
                            with the regions named
    --chip chip3            the second chip in a ring of pad cells (roadmap
                            X7, scripts/chip_padring.py): build/chip3_layout
    --chip npu              the neural engine alone (roadmap N2, make
                            npu-chip-layout): build/npu_layout, the netlist
                            of asic/synth_npu.ys, its 64 units and three
                            memories in regions of their own
                            (scripts/npu_regions.py, asic/regions_npu.tcl),
                            and docs/npu-layout.png with the regions named

Everything is under build/chip_layout (build/chip2_layout). `run` fails if a step fails to run,
if the routed design is not complete (unrouted nets, cells not placed) or if
LVS does not match; the counts of remaining violations (design rules,
antenna, timing) are reported as they are, not failed on.
"""
import argparse
import os
import re
import subprocess
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
BUILD = ROOT / "build"
OUT = BUILD / "chip_layout"
CHIP = "chip"
KEEP_LIST = False
GRID_ONLY = False   # --grid-only: regions for the units only (scripts/npu_regions.py; a trial)
NO_REGIONS = False  # --no-regions: the neural engine placed flat (a trial, to compare)
ROUNDS = 3          # --rounds: chip3's antenna rounds at most (each is the whole flow again)
PDK = BUILD / "pdk/gf180mcuC"
OPENROAD = BUILD / "eda/env/bin/openroad"
PERIOD = 40.0       # ns: the clock the layout is built for (25 MHz)
CHIP2_PERIOD = 50.0 # ns: the same for the second chip (20 MHz)
NPU_PERIOD = 50.0   # ns: the neural engine (20 MHz, as the second chip)
# The neural engine's core at 25% and its memories' and control's regions
# larger than their share of the cells (scripts/npu_regions.py --room): at
# 30% and by share, the global router's overflow after five passes was
# 13,763, mostly in the memories and control; with these 891, mostly in
# the units (twentieth backup run, docs/OPUS-LOG.md). NPU_ROOM in the
# environment overrides the room.
NPU_UTIL = 25
NPU_ROOM = "wmem=1.7 amem=1.7 omem=1.4 ctrl=1.6"
CHIP3_PERIOD = 72.0 # ns: the second chip in a pad ring (13.89 MHz, where chip2 met timing)
CHIP3_DIE = 4130    # um: chip2's core (3,288 um at UTIL) and 420 um each side for the pads
CHIP3_MARGIN = 420  # um from the die's edge to the core: pads 350 deep, then room to route
UTIL = 30           # % of the core area filled with cells (40 routes worse: docs/CHIP.md)
DRT_ITERS = 30      # passes of the detailed router at most (OpenROAD's default: 64)
GRT_ADJ_M2 = 0.3    # share of Metal2's tracks the global router may not use
GRT_ADJ = 0.2       # the same for Metal3 to Metal5


def chip_env():
    """What differs between the chips."""
    if CHIP == "chip3":
        # The second chip inside a ring of the PDK's pad cells (roadmap X7,
        # scripts/chip_padring.py): its netlist wrapped as chip_pads.
        pads = OUT / "pads"
        # The pad cells are not in the PDK files `make chip2` fetches.
        subprocess.run([sys.executable, str(ROOT / "scripts/chip_pdk.py"), "--io"], check=True)
        subprocess.run([sys.executable, str(ROOT / "scripts/chip_padring.py"),
                        "--netlist", str(BUILD / "chip2/chip2_synth.v"), "--top", "chip2_top",
                        "--out", str(pads), "--die", str(CHIP3_DIE)], check=True)
        return dict(NETLIST=str(pads / "pads.v"), TOP="chip_pads",
                    REGIONS=str(ROOT / "asic/regions2.tcl"), REGION_PREFIX="u_core/",
                    PADRING=str(pads / "padring.tcl"), IO_LEF=str(pads / "io_lef"),
                    DIE=str(CHIP3_DIE), CORE_MARGIN=str(CHIP3_MARGIN), PL_DENSITY="0.5",
                    ANT_DIODES="1", ANT_LIST=str(OUT / "antenna_list.txt"))
    if CHIP == "npu":
        # The neural engine (roadmap N2): its regions' cells from
        # scripts/npu_regions.py, run on the netlist here.
        subprocess.run([sys.executable, str(ROOT / "scripts/npu_regions.py"),
                        "--netlist", str(BUILD / "npu_chip/npu_synth.v"), "--out", str(OUT)]
                       + (["--grid-only"] if GRID_ONLY else [])
                       + [x for r in os.environ.get("NPU_ROOM", NPU_ROOM).split() for x in ("--room", r)], check=True)
        if NO_REGIONS:
            return dict(NETLIST=str(BUILD / "npu_chip/npu_synth.v"), TOP="npu_chip")
        return dict(NETLIST=str(BUILD / "npu_chip/npu_synth.v"), TOP="npu_chip",
                    REGIONS=str(ROOT / "asic/regions_npu.tcl"),
                    REGION_DATA=str(OUT / "regions_npu_data.tcl"), PL_DENSITY="0.5")
    if CHIP == "chip2":
        # Global placement with regions needs a higher target density than
        # the first chip's (its suggestion at 0.32: 0.47).
        return dict(NETLIST=str(BUILD / "chip2/chip2_synth.v"), TOP="chip2_top",
                    REGIONS=str(ROOT / "asic/regions2.tcl"), PL_DENSITY="0.5")
    return dict(NETLIST=str(BUILD / "chip/chip_synth.v"))


def run(a):
    OUT.mkdir(parents=True, exist_ok=True)
    for f in OUT.glob("*"):
        # --keep-list: the gates the last run's antenna check listed get
        # their diodes from the first pass of this one.
        if f.is_file() and not (KEEP_LIST and f.name == "antenna_list.txt") and f.name != "regions_npu_data.tcl":
            f.unlink()
    env = dict(os.environ, PDK=str(PDK), OUT=str(OUT), UTIL=str(UTIL), PERIOD=str(PERIOD), DRT_ITERS=str(DRT_ITERS),
               GRT_ADJ_M2=str(GRT_ADJ_M2), GRT_ADJ=str(GRT_ADJ),
               THREADS=str(a.threads), HOLD_MARGIN=f"{a.hold_margin:g}", **chip_env(),
               **({"HOLD_GRT_MARGIN": f"{a.hold_grt_margin:g}"} if a.hold_grt_margin is not None else {}),
               RCX_RULES=str(PDK / "libs.tech/openlane/rules.openrcx.gf180mcuC.nom"))
    log = OUT / "layout.log"
    # OpenROAD reads its script as it goes: a change to asic/layout.tcl
    # during a run of an hour reached the running layout and stopped it
    # just after routing (sixteenth backup run). So it runs a copy, taken
    # now, with the regions' script beside it.
    flow = OUT / "flow"
    flow.mkdir(exist_ok=True)
    for f in ("layout.tcl", "regions2.tcl", "regions_npu.tcl"):
        (flow / f).write_bytes((ROOT / "asic" / f).read_bytes())
    if "REGIONS" in env:
        env["REGIONS"] = str(flow / Path(env["REGIONS"]).name)
    print(f"chip_layout: OpenROAD, asic/layout.tcl (a copy in {flow}; log {log})", flush=True)
    with open(log, "w") as lf:
        r = subprocess.run([str(OPENROAD), "-exit", "-no_init", str(flow / "layout.tcl")],
                           cwd=OUT, env=env, stdout=lf, stderr=subprocess.STDOUT)
    text = log.read_text()
    # The antenna rounds (asic/layout.tcl, ANT_DIODES): while the check
    # after routing lists violated gates, the whole flow again, with a
    # diode beside each listed gate; at most three times.
    rnd = 1
    while r.returncode == 0 and "chip-layout: == antenna_again" in text and rnd <= ROUNDS:
        log.rename(OUT / f"layout_{rnd}.log")
        print(f"chip_layout: antenna round {rnd}: the flow again with diodes", flush=True)
        with open(log, "w") as lf:
            r = subprocess.run([str(OPENROAD), "-exit", "-no_init", str(flow / "layout.tcl")],
                               cwd=OUT, env=env, stdout=lf, stderr=subprocess.STDOUT)
        text = log.read_text()
        rnd += 1
    if r.returncode != 0 or "chip-layout: == done" not in text:
        print("\n".join(text.splitlines()[-25:]))
        sys.exit(f"chip_layout: OpenROAD failed (exit {r.returncode})")
    for line in text.splitlines():
        if line.startswith("chip-layout: =="):
            print("  " + line)
    # The timing figures come from a fresh session (asic/sta.tcl explains
    # why the routing session's own are not used).
    sta(argparse.Namespace(period=PERIOD, partial_net=a.partial_net))
    check(a)


def sta(a):
    """Timing of the routed layout in OUT at the clock --period (ns), with
    the wires extracted after routing (asic/sta.tcl): what a layout built
    for one clock achieves at another. Writes OUT/sta_<period>.txt."""
    if not (OUT / "chip.odb").exists() or not (OUT / "chip.spef").exists():
        sys.exit(f"chip_layout: no {OUT / 'chip.odb'} and chip.spef: run the layout first")
    partial = getattr(a, "partial_net", None) or []
    env = dict(os.environ, PDK=str(PDK), OUT=str(OUT), PERIOD=f"{a.period:g}",
               **({"IO": "1"} if CHIP == "chip3" else {}),
               **({"THROUGH_NETS": " ".join(partial)} if partial else {}))
    r = subprocess.run([str(OPENROAD), "-exit", "-no_init", str(ROOT / "asic/sta.tcl")],
                       cwd=OUT, env=env, capture_output=True, text=True)
    through = [l for l in r.stdout.splitlines() if l.startswith("chip-sta: through ")]
    lines = [l for l in r.stdout.splitlines() if l.startswith("chip-sta:") and l not in through]
    partial_ok, partial_notes = check_partial(partial, r.stdout, lines, through)
    unann = re.findall(r"Found (\d+) unannotated drivers", r.stdout)
    # Unannotated drivers are allowed only where their net has no load
    # (nothing to time; no wire, so nothing in the SPEF), checked in the
    # routed netlist: the driver's output net must appear nowhere else.
    pins = re.findall(r"^ (\S+)/(\w+)$", r.stdout, flags=re.M)
    loaded = []
    if pins:
        v = (OUT / "chip_layout.v").read_text()
        for inst, pin in pins:
            m = re.search(r"(?:\\)?" + re.escape(inst) + r"\s+\((.*?)\);", v, flags=re.S)
            net = m and re.search(r"\." + pin + r"\(([^()]*)\)", m.group(1))
            if m and (not net or not net.group(1).strip()):
                continue                # the pin left unconnected: no load
            # A pad's PAD terminal on a net that is a pin of the chip (chip3):
            # its only load is the chip's pin, inside the pad cell; no wire.
            if net and pin == "PAD" and re.search(r"\b(?:output|inout)\s+(?:\[[^\]]*\]\s*)?" + re.escape(net.group(1).strip().split("[")[0]) + r"\s*;", v):
                continue
            # (an escaped name ends with a space, which may or may not be written)
            if not net or len(re.findall(r"[(,{\s]" + re.escape(net.group(1).strip()) + r"\s*[),}]", v)) != 1:
                loaded.append(f"{inst}/{pin}")
    # chip3: the chip's input pins, each of which reaches only its input
    # pad's PAD terminal (inside the pad cell: no wire to extract).
    ports = re.findall(r"^ (\w+)$", r.stdout, flags=re.M)
    if ports:
        v = (OUT / "chip_layout.v").read_text()
        for p in ports:
            uses = re.findall(r"\.(\w+)\(" + re.escape(p) + r"\)", v)
            if not (CHIP == "chip3" and re.search(r"\binput\s+" + re.escape(p) + r"\s*;", v) and uses == ["PAD"]):
                loaded.append(p)
    # Drivers of the nets that check_partial has cleared (below) pass.
    loaded = [p for p in loaded if p not in partial_ok]
    if loaded:
        print("chip_layout: unannotated drivers with a load: " + " ".join(loaded[:10]))
    # The list holds the unannotated drivers and the partially annotated
    # ones (each followed by its unreached loads, indented further).
    part = re.findall(r"Found (\d+) partially unannotated drivers", r.stdout)
    if unann and int(unann[0]) + (int(part[0]) if part else 0) != len(pins) + len(ports):
        loaded.append("the list of unannotated drivers")
    if r.returncode != 0 or len(lines) != 6 or len(unann) != 1 or loaded:
        print(r.stdout[-3000:], r.stderr[-2000:])
        sys.exit(f"chip_layout: the timing run failed (exit {r.returncode})")
    out = [f"Timing of {OUT.name} (built for {PERIOD:g} ns) at {a.period:g} ns ({1000 / a.period:.2f} MHz), "
           f"wires extracted after routing (asic/sta.tcl; {unann[0]} drivers unannotated, "
           f"all of them on nets without a load):"]
    for c, what in (("tt", "typical (25 C, 5.0 V)"), ("ss", "slow (125 C, 4.5 V)"), ("ff", "fast (-40 C, 5.5 V)")):
        wns = float(next(l for l in lines if l.startswith(f"chip-sta: wns {c} ")).split()[-1])
        hold = next(l for l in lines if l.startswith(f"chip-sta: hold_wns {c} ")).split()[-1]
        out.append(f"  {what}: worst setup slack {wns:.3f} ns (at most {1000 / (a.period - wns):.1f} MHz), "
                   f"worst hold slack {hold} ns{'' if wns >= 0 and float(hold) >= 0 else '  VIOLATED'}")
    out += partial_notes
    (OUT / f"sta_{a.period:g}.txt").write_text("\n".join(out) + "\n")
    print("\n".join(out))


def def_net_pieces(net):
    """The routed DEF's wires of one net as pieces that touch (segments on
    one layer sharing a point, vias joining their two layers at a point):
    (the number of pieces, the number of the net's pins, the number of
    distinct Metal1-to-Metal2 vias, by which every pin of these cells is
    reached)."""
    text = (OUT / "chip.def").read_text()
    m = re.search(r"^\s+- " + re.escape(net) + r" (.*?);\s*$", text, flags=re.M | re.S)
    if not m:
        sys.exit(f"chip_layout: net {net} not in the routed DEF")
    body = m.group(1)
    npins = len(re.findall(r"\( \S+ \S+ \)", body.split("+ ROUTED")[0]))
    segs, vias = [], []
    for g in re.finditer(r"(?:ROUTED|NEW) Metal(\d) \( (\d+) (\d+) \)(?: \( (\S+) (\S+) \))?(?: (Via\w+))?", body):
        lay, x, y = int(g.group(1)), int(g.group(2)), int(g.group(3))
        if g.group(4):
            x2 = x if g.group(4) == "*" else int(g.group(4))
            y2 = y if g.group(5) == "*" else int(g.group(5))
            segs.append((lay, x, y, x2, y2))
        elif g.group(6):
            vias.append((lay, x, y))
    items = [("s",) + t for t in segs] + [("v",) + t for t in vias]
    par = list(range(len(items)))

    def find(i):
        while par[i] != i:
            par[i] = par[par[i]]
            i = par[i]
        return i

    def on(sg, lay, x, y):
        return sg[1] == lay and min(sg[2], sg[4]) <= x <= max(sg[2], sg[4]) and min(sg[3], sg[5]) <= y <= max(sg[3], sg[5])

    def touch(p, q):
        if p[0] == "v" and q[0] == "s":
            p, q = q, p
        if p[0] == "s" and q[0] == "s":
            return any(on(p, q[1], *pt) for pt in (q[2:4], q[4:6])) or any(on(q, p[1], *pt) for pt in (p[2:4], p[4:6]))
        if p[0] == "s":                     # q a via from layer q[1] to q[1] + 1
            return on(p, q[1], q[2], q[3]) or on(p, q[1] + 1, q[2], q[3])
        return p[2:4] == q[2:4] and abs(p[1] - q[1]) <= 1
    for i in range(len(items)):
        for j in range(i + 1, len(items)):
            if touch(items[i], items[j]):
                par[find(i)] = find(j)
    return len({find(i) for i in range(len(items))}), npins, len({v for v in vias if v[0] == 1})


def spef_net_rc(net):
    """A net's total capacitance (pF) and the sum of its resistances (ohm)
    in the SPEF: R x C bounds the Elmore delay to any of its pins."""
    text = (OUT / "chip.spef").read_text()
    idx = re.search(r"^(\*\d+) " + re.escape(net) + r"$", text, flags=re.M).group(1)
    m = re.search(r"^\*D_NET " + re.escape(idx) + r" (\S+)\n(.*?)^\*END", text, flags=re.M | re.S)
    res = m.group(2).split("*RES", 1)[1]
    return float(m.group(1)), sum(float(l.split()[3]) for l in res.splitlines() if len(l.split()) >= 4)


def check_partial(nets, stdout, lines, through):
    """sta --partial-net NET: a net whose extracted wires (the SPEF) are in
    pieces, so that some of its loads are not reached from its driver
    ("partially unannotated"). It passes only if (1) its routed wires in the
    DEF are one piece reaching a Metal1 via for each load, so the fault is
    the extraction's, and LVS (chip_layout.py check) judges the layout's
    connection independently; and (2) at every corner, the worst setup slack
    of the paths through it, less five times its whole R x C (a bound on the
    wire delay the extraction left out, with room for the slew it changes),
    is still above the design's worst setup slack, so it sets none of the
    figures. Its hold slack is reported; leaving wire delay out can only
    make a hold figure lower. Returns the cleared drivers and the lines for
    the report."""
    ok, notes = [], []
    for net in nets:
        pieces, npins, v1 = def_net_pieces(net)
        cap, res = spef_net_rc(net)
        bound = res * cap * 1e-3            # ohm x pF = ps; in ns
        drv = re.search(r"^ (\S+/\w+)$", stdout, flags=re.M)
        good = pieces == 1 and v1 >= npins - 1
        note = [f"  net {net} (named by --partial-net): routed wires in the DEF {pieces} piece(s), "
                f"{npins} pins, {v1} pin vias; R {res:.0f} ohm, C {cap:.3f} pF, R x C {bound:.3f} ns"]
        for c in ("tt", "ss", "ff"):
            wns = float(next(l for l in lines if l.startswith(f"chip-sta: wns {c} ")).split()[-1])
            smax = next(l for l in through if l.startswith(f"chip-sta: through {net} {c} max ")).split()[-1]
            smin = next(l for l in through if l.startswith(f"chip-sta: through {net} {c} min ")).split()[-1]
            if smax != "none" and float(smax) - 5 * bound <= wns:
                good = False
            note.append(f"    {c}: worst setup slack through it {smax} ns (the design's {wns:.3f}), hold {smin} ns")
        note[0] += ": cleared" if good else ": NOT cleared"
        notes += note
        if good and drv:
            # Its driver, as asic/sta.tcl lists the partially annotated ones.
            for p in re.findall(r"^ (\S+/\w+)$", stdout, flags=re.M):
                v = (OUT / "chip_layout.v").read_text()
                inst, pin = p.split("/")
                m = re.search(r"(?:\\)?" + re.escape(inst) + r"\s+\((.*?)\);", v, flags=re.S)
                if m and re.search(r"\." + pin + r"\(" + re.escape(net) + r"\)", m.group(1)):
                    ok.append(p)
    return ok, notes


def check(a):
    """The steps after OpenROAD, on what it left in build/chip_layout."""
    print("chip_layout: GDS and pictures (KLayout, asic/def2gds.py)", flush=True)
    subprocess.run(["klayout", "-b", "-r", str(ROOT / "asic/def2gds.py"),
                    "-rd", f"pdk={PDK}", "-rd", f"def_in={OUT / 'chip.def'}",
                    "-rd", f"gds_out={OUT / 'chip.gds'}", "-rd", f"png={OUT / 'chip'}"]
                   + (["-rd", f"io_lef={OUT / 'pads/io_lef'}"] if CHIP == "chip3" else []),
                   check=True)
    pictures(OUT)
    # Without the deck's connectivity rules (well and diffusion checks that
    # follow nets): on the whole chip, their connectivity step was still
    # running after half an hour on one core (docs/CHIP.md).
    print("chip_layout: design-rule check (KLayout, GF180MCU deck)", flush=True)
    subprocess.run([sys.executable, str(ROOT / "scripts/chip_drc.py"), "--pdk", str(PDK),
                    "--gds", str(OUT / "chip.gds"), "--out", str(OUT / "drc"),
                    "--top", {"chip2": "chip2_top", "chip3": "chip_pads", "npu": "npu_chip"}.get(CHIP, "chip_top"),
                    "--threads", str(a.threads), "--no-connectivity"], check=True)
    print("chip_layout: layout versus schematic (KLayout, GF180MCU deck)", flush=True)
    subprocess.run([sys.executable, str(ROOT / "scripts/chip_lvs.py"), "--pdk", str(PDK),
                    "--verilog", str(OUT / "chip_layout_pwr.v"), "--def", str(OUT / "chip.def"),
                    "--gds", str(OUT / "chip.gds"), "--out", str(OUT / "lvs"),
                    "--threads", str(a.threads)]
                   # KLayout's comparer did not finish the second chip's top
                   # level in 2 h 20 min; Netgen compares the same netlists
                   # (scripts/chip_lvs.py, docs/CHIP.md). On the first chip
                   # it took about 45 minutes on 2026-12-10 and was still
                   # comparing after 70 on 2026-12-17, where Netgen matched
                   # the same extraction in 174 s: Netgen for every chip.
                   + ["--comparer", "netgen"]
                   + (["--io"] if CHIP == "chip3" else []), check=True)


def pictures(out):
    """chip-layout.png (the whole die) and chip-closeup.png (25 um at its
    centre) from the GDS: asic/chip_pictures.py. `make chip-pictures` writes
    them into docs/. For the second chip chip2-layout.png and
    chip2-closeup.png, and the die picture gets the regions' names."""
    subprocess.run(["klayout", "-b", "-r", str(ROOT / "asic/chip_pictures.py"),
                    "-rd", f"gds={OUT / 'chip.gds'}", "-rd", f"out={out}", "-rd", f"prefix={CHIP}"], check=True)
    if CHIP in ("chip2", "npu"):
        label(Path(out) / f"{CHIP}-layout.png")


def label(png):
    """Draws each region's box and name on the die picture, from the boxes
    asic/regions2.tcl gave the placer (regions.txt, database units) and the
    core area of the routed DEF; the band between the core and the die's
    edge is the power ring. Nothing is placed by hand: if the regions move,
    the labels move with them."""
    from PIL import Image, ImageDraw, ImageFont
    deftext = (OUT / "chip.def").read_text()
    d = re.search(r"DIEAREA \( (\d+) (\d+) \) \( (\d+) (\d+) \)", deftext)
    dx0, dy0, dx1, dy1 = map(int, d.groups())
    rows = [tuple(map(int, m)) for m in re.findall(r"^ROW \S+ \S+ (\d+) (\d+) N\w* DO (\d+) BY 1 STEP (\d+) 0", deftext, re.M)]
    cx0 = min(r[0] for r in rows)
    cy0 = min(r[1] for r in rows)
    cx1 = max(r[0] + r[2] * r[3] for r in rows)
    ys = sorted({r[1] for r in rows})
    cy1 = ys[-1] + (ys[-1] - ys[-2])
    img = Image.open(png).convert("RGB")
    W, H = img.size
    def px(x, y):
        return ((x - dx0) / (dx1 - dx0) * W, (1 - (y - dy0) / (dy1 - dy0)) * H)
    draw = ImageDraw.Draw(img)
    try:
        font = ImageFont.truetype("DejaVuSans-Bold.ttf", W // 40)
        small = ImageFont.truetype("DejaVuSans-Bold.ttf", W // 70)
    except OSError:
        font = small = ImageFont.load_default()
    names = {"cpu": "CPU core", "ram": "RAM (1 KiB)", "gpu": "GPU (and depth buffer)",
             "video": "video and framebuffer", "bus": "bus",
             # the neural engine (N2): its memories and the control
             "amem": "memory A (256 B)", "wmem": "memory W (512 B)", "omem": "memory O (256 B)",
             "ctrl": "control, DMA,\nskew, requantisation"}
    try:
        tiny = ImageFont.truetype("DejaVuSans-Bold.ttf", W // 110)
    except OSError:
        tiny = small
    for line in (OUT / "regions.txt").read_text().split("\n"):
        if not line.strip():
            continue
        name, x0, y0, x1, y1, n = line.split()
        (ax, ay), (bx, by) = px(int(x0), int(y1)), px(int(x1), int(y0))
        draw.rectangle([ax, ay, bx, by], outline=(255, 255, 255), width=max(2, W // 600))
        text = names.get(name, name)
        cxp, cyp = (ax + bx) / 2, (ay + by) / 2
        f = font if bx - ax > W / 6 else small
        if re.fullmatch(r"r\d", name):
            # Row i's readout: its column multiplexer and requantisation.
            draw.text((cxp, cyp), f"row {name[1]}\nreadout\n{n} cells", font=tiny, fill=(255, 255, 255),
                      anchor="mm", align="center", stroke_width=2, stroke_fill=(0, 0, 0))
            continue
        if re.fullmatch(r"u\d\d", name):
            # One of the neural engine's 64 units: row and column, cells.
            draw.text((cxp, cyp), f"unit {name[1]},{name[2]}\n{n} cells", font=tiny, fill=(255, 255, 255),
                      anchor="mm", align="center", stroke_width=2, stroke_fill=(0, 0, 0))
            continue
        if name == "bus":
            # A narrow strip: its name runs down it.
            t = Image.new("RGBA", (int(by - ay), int((bx - ax))), (0, 0, 0, 0))
            ImageDraw.Draw(t).text((t.size[0] / 2, t.size[1] / 2), f"{text}, {n} cells", font=small,
                                   fill=(255, 255, 255), anchor="mm", stroke_width=3, stroke_fill=(0, 0, 0))
            t = t.rotate(90, expand=True)
            img.paste(t, (int(ax), int(ay)), t)
            continue
        draw.text((cxp, cyp), f"{text}\n{n} cells", font=f, fill=(255, 255, 255), anchor="mm",
                  align="center", stroke_width=4, stroke_fill=(0, 0, 0))
    (ax, ay), (bx, by) = px(cx0, cy1), px(cx1, cy0)
    draw.rectangle([ax, ay, bx, by], outline=(255, 255, 255), width=1)
    # The ring is a few pixels wide at this scale: its name goes just inside
    # the top edge, with a tick up to it.
    ty = ay + W // 40
    draw.line([(W * 0.3, ay), (W * 0.3, ty - W // 120)], fill=(255, 255, 255), width=max(2, W // 600))
    draw.text((W * 0.3, ty), "power ring (between the core's edge and the die's)", font=small,
              fill=(255, 255, 255), anchor="mt", stroke_width=3, stroke_fill=(0, 0, 0))
    img.save(png)


def grab(pattern, text, default="?"):
    m = re.search(pattern, text, re.M)
    return m.group(1) if m else default


def report(a):
    text = (OUT / "layout.log").read_text()
    what = {"chip2": "The second chip's layout, the CPU and the GPU (make chip2-layout)",
            "npu": "The neural engine's layout, 8 x 8 units, memories of 1 KiB (make npu-chip-layout)"}.get(
        CHIP, "The chip's layout (make chip-layout)")
    lines = [what + ": GF180MCU (gf180mcuC), "
             "gf180mcu_fd_sc_mcu7t5v0, OpenROAD " + grab(r"^OpenROAD (\S+)", text, "2.0")]
    m = re.search(r"Design area (\d+) u\^2 (\d+)% utilization", text)
    die = re.search(r"\[INFO IFP-0001\].*|DIEAREA.*", (OUT / "chip.def").read_text())
    d = re.search(r"DIEAREA \( (\d+) (\d+) \) \( (\d+) (\d+) \)", (OUT / "chip.def").read_text())
    units = int(grab(r"UNITS DISTANCE MICRONS (\d+)", (OUT / "chip.def").read_text(), "2000"))
    w = (int(d.group(3)) - int(d.group(1))) / units
    h = (int(d.group(4)) - int(d.group(2))) / units
    lines.append(f"Die: {w:.1f} x {h:.1f} um = {w * h / 1e6:.3f} mm2 (core and power ring; no pads)")
    if m:
        lines.append(f"Cells' area: {int(m.group(1)) / 1e6:.3f} mm2, {m.group(2)}% of the core")
    comps = re.findall(r"^\s*- \S+ (\S+)", (OUT / "chip.def").read_text().split("END COMPONENTS")[0], re.M)
    phys = sum(1 for c in comps if re.search(r"__(fill|endcap|filltie)", c))
    lines.append(f"Instances: {len(comps)}, of which {len(comps) - phys} logic cells "
                 f"(buffers and antenna diodes included) and {phys} taps, end caps and fillers")
    lines.append(f"Clock: designed for {PERIOD:.0f} ns ({1000 / PERIOD:.0f} MHz)")
    stafile = OUT / f"sta_{PERIOD:g}.txt"
    lines += ["Timing after routing (a fresh OpenROAD session on the routed design and its SPEF, asic/sta.tcl):"]
    lines += stafile.read_text().splitlines()[1:] if stafile.exists() else ["  not run (chip_layout.py sta)"]
    drv, sec = {}, None
    for line in (OUT / "drv.rpt").read_text().splitlines():
        if line.startswith("max "):
            sec = line.strip()
        elif "(VIOLATED)" in line and sec:
            drv[sec] = drv.get(sec, 0) + 1
    lines.append("Electrical rules after routing (OpenROAD report_check_types, limits from asic/layout.tcl and the cells): " +
                 (", ".join(f"{k}: {v} pins over the limit" for k, v in drv.items()) or "none violated"))
    route = OUT / "route_drc.rpt"
    nroute = route.read_text().count("violation type") if route.exists() else 0
    lines.append(f"Router's own design-rule violations: {nroute}")
    if (OUT / "drc/drc_summary.txt").exists():
        drc = (OUT / "drc/drc_summary.txt").read_text().splitlines()
        lines += drc[:1] + drc[1:12]
    else:
        lines.append("Design-rule check (KLayout): not run on this layout")
    ant = (OUT / "antenna.rpt").read_text() if (OUT / "antenna.rpt").exists() else text
    lines.append("Antenna (OpenROAD): " + grab(r"(Found \d+ net violations\.?)", ant,
                                                grab(r"\[INFO ANT-0002\] (.*)", text, "see antenna.rpt")))
    lvs = (OUT / "lvs/compare.log").read_text() if (OUT / "lvs/compare.log").exists() else "lvs_compare: not run on this layout"
    lines.append("LVS (KLayout: the GF180MCU deck's extraction, bodies tied to the supplies): " +
                 [l for l in lvs.splitlines() if l.startswith("lvs_compare:")][-1].replace("lvs_compare: ", ""))
    sims = OUT / "sims.txt"
    if sims.exists():
        lines += sims.read_text().splitlines()
    if CHIP in ("chip2", "npu"):
        lines += [f"Regions (asic/{'regions_npu' if CHIP == 'npu' else 'regions2'}.tcl; database units, 2000 a micron): name, box, cells of the netlist in it"]
        lines += ["  " + l for l in (OUT / "regions.txt").read_text().splitlines()]
        lines += [l.replace("chip-layout: ", "  ") for l in text.splitlines() if l.startswith("chip-layout: placed ")]
    lines.append(f"Pictures: {OUT.relative_to(ROOT)}/{CHIP}-layout.png, {CHIP}-closeup.png (make {CHIP}-pictures writes the same into docs/); "
                 "chip_full.png, chip_corner.png in the PDK's colours")
    (OUT / "report.txt").write_text("\n".join(lines) + "\n")
    print("\n".join(lines))


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("what", choices=["run", "check", "pictures", "report", "sta"])
    ap.add_argument("--period", type=float, help="sta: the clock period in ns")
    ap.add_argument("--threads", type=int, default=4)
    ap.add_argument("--grid-only", action="store_true", help="npu: regions for the 64 units only (a trial)")
    ap.add_argument("--no-regions", action="store_true", help="npu: no regions (a trial, to compare)")
    ap.add_argument("--hold-margin", type=float, default=0.1,
                    help="run: the hold slack (ns) the repair after the clock tree aims for (asic/layout.tcl)")
    ap.add_argument("--hold-grt-margin", type=float,
                    help="repair hold once more after the global route, to this margin in ns (asic/layout.tcl)")
    ap.add_argument("--partial-net", action="append", metavar="NET",
                    help="sta: a net the extraction left in pieces, cleared only by the checks of check_partial")
    ap.add_argument("--util", type=int, help="the core's utilisation in percent (default 30)")
    ap.add_argument("--out", type=Path, help="another directory for the layout than build/<chip>_layout (a trial beside it)")
    ap.add_argument("--chip", choices=["chip", "chip2", "chip3", "npu"], default="chip")
    ap.add_argument("--rounds", type=int, default=3,
                    help="chip3: antenna rounds at most (0: one pass of the flow; its check still lists the gates)")
    ap.add_argument("--no-diodes", action="store_true", help="the same as --rounds 0")
    ap.add_argument("--keep-list", action="store_true",
                    help="chip3: keep the antenna list the last run left (its diodes from the first pass)")
    ap.add_argument("--antenna-list", metavar="FILE",
                    help="chip3: start from this antenna list (e.g. asic/chip3_antenna.txt, which an earlier "
                         "run's check wrote): its diodes from the first pass, as with --keep-list")
    a = ap.parse_args()
    global OUT, CHIP, PERIOD, ROUNDS, KEEP_LIST, UTIL, NO_REGIONS, GRID_ONLY
    NO_REGIONS = a.no_regions
    GRID_ONLY = a.grid_only
    CHIP = a.chip
    ROUNDS = 0 if a.no_diodes else a.rounds
    KEEP_LIST = a.keep_list
    if CHIP == "chip2":
        OUT = BUILD / "chip2_layout"
        # The second chip is built for 20 MHz: at 25 MHz its routed layout
        # missed the slow corner (21.6 MHz at most, ninth backup run,
        # PROGRESS.md); the clock is the layout's constraint, not the design's.
        PERIOD = CHIP2_PERIOD
    if CHIP == "npu":
        OUT = BUILD / "npu_layout"
        PERIOD = NPU_PERIOD
        UTIL = NPU_UTIL
    if CHIP == "chip3":
        OUT = BUILD / "chip3_layout"
        PERIOD = CHIP3_PERIOD
        if a.antenna_list and a.what == "run":
            # A fresh machine has no list from a run before: one kept in the
            # repository saves the flow's first pass (about 45 minutes) whose
            # only use would be to write it again. Gates it names that the
            # netlist lacks are counted as missed by asic/layout.tcl; gates
            # it lacks are listed again by the check after routing.
            OUT.mkdir(parents=True, exist_ok=True)
            (OUT / "antenna_list.txt").write_bytes(Path(a.antenna_list).read_bytes())
            KEEP_LIST = True
    if a.out:
        OUT = a.out.resolve()
    if a.util:
        UTIL = a.util
    if a.what == "pictures":
        if not (OUT / "chip.gds").exists():
            sys.exit(f"chip_layout: no {OUT / 'chip.gds'}: run make {CHIP}-layout first")
        pictures(ROOT / "docs")
        return
    if a.what == "sta" and not a.period:
        sys.exit("chip_layout: sta needs --period")
    {"run": run, "check": check, "report": report, "sta": sta}[a.what](a)


if __name__ == "__main__":
    main()
