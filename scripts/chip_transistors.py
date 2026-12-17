#!/usr/bin/env python3
"""The number of transistors in a laid-out chip (docs/CHIP.md, "How many
transistors"), counted two independent ways, which must agree:

  1. from the layout: the transistor netlist the PDK's KLayout LVS deck
     extracted from the GDS (build/<chip>_layout/lvs/<top>_extracted.cir,
     written by scripts/chip_lvs.py), every device of every cell counted
     once per placed instance of that cell (the extracted netlist keeps the
     cells' hierarchy);
  2. from the routed netlist: every instance of chip_layout_pwr.v, plus the
     cells of the routed DEF that are not in it (taps, end caps, fillers,
     decoupling cells), times the devices in that cell's transistor netlist
     in the PDK (libs.ref/gf180mcu_fd_sc_mcu7t5v0/cdl).

MOS transistors and diodes (the antenna-protection diodes) are counted
apart. Exits 1 if the two counts differ.

Then an estimate, stated as one: the chip as it would be with its memories
(RAM; for the second chip also the framebuffer and depth buffer) as
6-transistor SRAM cells instead of flip-flops. The storage flip-flops of
each memory are found by the net on their Q pins in the routed netlist
(MEM_RX), their transistors (from the PDK's netlists) are taken off, and 6 per bit are
added. Everything else is left as laid out, including the memories' read
multiplexers and write-enable decoding, which stand in for an SRAM's
decoders and sense amplifiers (not modelled).

    chip_transistors.py --chip chip       (the first chip, roadmap X3)
    chip_transistors.py --chip chip2      (the second chip, roadmap X6)
    chip_transistors.py --chip npu        (the neural engine, roadmap N2)

Writes build/<chip>_layout/transistors.txt and prints the same.
"""
import argparse
import re
import sys
from collections import Counter, defaultdict
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import chip_lvs  # noqa: E402  (its Verilog and DEF readers)

ROOT = Path(__file__).resolve().parent.parent
LIB = "gf180mcu_fd_sc_mcu7t5v0"

# Each memory: (name, bits, unused). The sizes are asic/chip_top.v's and
# asic/chip2_top.v's parameters; the flip-flops MEM_RX finds must number
# exactly these bits.
MEMS = {
    "chip": [("RAM (128 words of 32 bits, soc/soc_ram_lut.v)", 128 * 32, None)],
    "chip2": [("RAM (256 words of 32 bits, soc/soc_ram_lut.v)", 256 * 32, None),
              ("framebuffer (32 x 16 pixels of 4 bits, soc/soc_video.v)", 32 * 16 * 4, None),
              ("depth buffer (32 x 16 of 16 bits, gpu/rtl/gpu.v)", 32 * 16 * 16, None)],
    # The neural engine (asic/synth_npu.ys): its three memories and the
    # registers they read into.
    "npu": [("memory A (32 words of 8 x 8 bits, npu/npu.v amem)", 32 * 64, None),
            ("memory W (64 words of 8 x 8 bits, npu/npu.v wmem)", 64 * 64, None),
            ("memory O (8 words of 8 x 32 bits, npu/npu.v omem)", 8 * 256, None)],
}


def spice_lines(path):
    """Lines of a SPICE file with '+' continuations joined, comments out."""
    out = []
    for line in Path(path).read_text().splitlines():
        if line.startswith("+") and out:
            out[-1] += " " + line[1:]
        elif line.strip() and not line.startswith("*"):
            out.append(line)
    return out


UNIT = {"": 1e6, "U": 1, "N": 1e-3, "P": 1e-6, "M": 1e3}   # to microns


def microns(v):
    m = re.fullmatch(r"([-+0-9.eE]+)([A-Za-z]?)", v)
    return round(float(m.group(1)) * UNIT[m.group(2).upper()], 4)


def subckts(path):
    """{subckt: (Counter of its own devices by kind, Counter of its
    instances by subckt)}; kind is 'nmos', 'pmos' or 'diode'. Also, in
    DEVICES[path][subckt], each MOS device as (kind, drain, gate, source,
    body, L, W) in microns. A MOS device may be written as M (the CDL, the
    extracted netlist) or as X with a model named [np]fet... (the PDK's
    SPICE netlist)."""
    res = {}
    devs = DEVICES.setdefault(str(path), {})
    cur = None
    for line in spice_lines(path):
        w = line.split()
        head = w[0].upper()
        if head == ".SUBCKT":
            cur = w[1]
            res[cur] = (Counter(), Counter())
            devs[cur] = []
        elif head == ".ENDS":
            cur = None
        elif cur is None or head.startswith("."):
            continue
        elif head[0] in "MX" and re.match(r"[np]fet", [t for t in w[1:] if "=" not in t][-1].lower()):
            pos = [t for t in w[1:] if "=" not in t]
            model = pos[-1].lower()
            if len(pos) != 5:
                sys.exit(f"chip_transistors: {path}: a MOS device without four terminals: {line[:60]}")
            kind = "nmos" if model.startswith("n") else "pmos"
            par = dict(t.split("=", 1) for t in w[1:] if "=" in t)
            par = {k.upper(): v for k, v in par.items()}
            if par.get("M", "1") != "1" or par.get("NF", "1") != "1":
                sys.exit(f"chip_transistors: {path}: a device with a multiplier: {line[:60]}")
            res[cur][0][kind] += 1
            devs[cur].append((kind, *pos[:4], microns(par["L"]), microns(par["W"])))
        elif head[0] == "D":
            res[cur][0]["diode"] += 1
        elif head[0] == "X":
            sub = [t for t in w[1:] if "=" not in t][-1]
            res[cur][1][sub] += 1
        else:
            sys.exit(f"chip_transistors: {path}: an element it does not count: {line[:60]}")
    return res


DEVICES = {}


def merged(devs):
    """The devices with those in parallel (same kind, gate, body and
    length, the same two other terminals in either order) made one, their
    widths added: (kind, L, W) sorted."""
    acc = Counter()
    for kind, d, g, s, b, l, w in devs:
        acc[(kind, g, b, l, frozenset((d, s)))] += w
    return sorted((k[0], k[3], round(w, 3)) for k, w in acc.items())


def shapes(devs):
    return sorted((kind, l, round(w, 3)) for kind, d, g, s, b, l, w in devs)


def flatten(cells, top):
    memo = {}

    def total(c):
        if c not in memo:
            own, subs = cells[c]
            t = Counter(own)
            for s, n in subs.items():
                for k, v in total(s).items():
                    t[k] += n * v
            memo[c] = t
        return memo[c]
    return total(top), total


def fmt(c):
    mos = c["nmos"] + c["pmos"]
    return (f"{mos:,} MOS transistors ({c['nmos']:,} n-channel, {c['pmos']:,} p-channel) "
            f"and {c['diode']:,} diodes")


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--chip", choices=["chip", "chip2", "npu"], default="chip")
    ap.add_argument("--extracted", help="another extracted netlist instead of the layout's "
                    "(to show that a difference is caught)")
    a = ap.parse_args()
    out = ROOT / "build" / {"chip2": "chip2_layout", "npu": "npu_layout"}.get(a.chip, "chip_layout")
    top = {"chip2": "chip2_top", "npu": "npu_chip"}.get(a.chip, "chip_top")
    pdk = ROOT / "build/pdk/gf180mcuC"
    cdl = pdk / f"libs.ref/{LIB}/cdl/{LIB}.cdl"
    spice = pdk / f"libs.ref/{LIB}/spice/{LIB}.spice"
    extracted = Path(a.extracted) if a.extracted else out / f"lvs/{top}_extracted.cir"
    for f in (cdl, spice, extracted, out / "chip_layout_pwr.v", out / "chip.def"):
        if not f.exists():
            sys.exit(f"chip_transistors: no {f}: run make {a.chip}-layout first")
    # The PDK's SPICE netlists of the cells; its CDL, which LVS uses, must
    # say the same of every cell. (Both write the diode with positional area
    # and perimeter; only the first letter matters here.)
    lib = subckts(spice)
    lib_cdl = subckts(cdl)
    for c in lib:
        if flatten(lib, c)[0] != flatten(lib_cdl, c)[0] or \
                shapes(DEVICES[str(spice)][c]) != shapes(DEVICES[str(cdl)][c]):
            sys.exit(f"chip_transistors: the PDK's SPICE and CDL netlists differ for {c}")
    lines = [f"Transistors of {top} (scripts/chip_transistors.py)"]

    # 1. The layout's own extraction.
    ext = subckts(extracted)
    if top not in ext:
        sys.exit(f"chip_transistors: {extracted} has no subcircuit {top}")
    from_layout, _ = flatten(ext, top)
    lines.append(f"  from the layout (the LVS deck's extraction of the GDS): {fmt(from_layout)}")

    # 2. The routed netlist times the PDK's cells.
    _, _, insts, _ = chip_lvs.parse_verilog(out / "chip_layout_pwr.v")
    logical = {i for _, i, _ in insts}
    phys = [(i, c) for i, c in chip_lvs.parse_def_components(out / "chip.def") if i not in logical]
    per_cell = {c: flatten(lib, c)[0] for c in lib}
    uses = Counter(c for c, _, _ in insts) + Counter(c for _, c in phys)
    from_netlist = Counter()
    for c, n in uses.items():
        if c not in per_cell:
            sys.exit(f"chip_transistors: cell {c} is not in the PDK's netlists")
        for k, v in per_cell[c].items():
            from_netlist[k] += n * v
    lines.append(f"  from the routed netlist ({sum(uses.values()):,} cell instances, {len(uses)} kinds) "
                 f"times the PDK's cell netlists: {fmt(from_netlist)}")
    agree = all(from_layout[k] == from_netlist[k] for k in ("nmos", "pmos", "diode"))
    if agree:
        lines.append("  the two counts agree")
    else:
        # A difference is accepted only where the PDK's netlist of a cell
        # writes as several devices in parallel what its layout draws as
        # one (one gate over one diffusion): merged in parallel, the PDK's
        # devices must then be exactly the layout's, kind, length and
        # width. Whatever else differs is a failure.
        _, ext_total = flatten(ext, top)
        _, lib_total = flatten(lib, top) if top in lib else (None, lambda c: per_cell[c])
        layout_cells = Counter(ext[top][1])
        explained = Counter()
        for c, n in layout_cells.items():
            a_, b_ = flatten(ext, c)[0], per_cell.get(c)
            if b_ is None:
                sys.exit(f"chip_transistors: the layout has a cell {c} the PDK's netlists do not")
            if a_ == b_:
                continue
            ld, pd = DEVICES[str(extracted)][c], DEVICES[str(spice)][c]
            if c.endswith("__antenna") and not ld and not pd and b_["diode"] == 2:
                continue    # its diodes are extracted in the top cell (see below)
            if ld and merged(ld) == merged(pd) and shapes(ld) == merged(pd) and a_["diode"] == b_["diode"]:
                for k in ("nmos", "pmos"):
                    explained[k] += n * (b_[k] - a_[k])
                lines.append(f"    {c.replace(LIB + '__', '')}: {n} instances; the PDK's netlist has "
                             f"{b_['nmos'] + b_['pmos']} devices, the layout draws {a_['nmos'] + a_['pmos']}: "
                             f"the same devices merged in parallel (widths added), so "
                             f"{n * (b_['nmos'] + b_['pmos'] - a_['nmos'] - a_['pmos'])} fewer in the layout")
            else:
                sys.exit(f"chip_transistors: cell {c}: the layout's devices {shapes(ld)} are not the "
                         f"PDK's {shapes(pd)} merged in parallel")
        # The antenna cell's diodes: the LVS flow dissolves that cell, so
        # they appear in the top cell; they are counted there.
        # And the layout must place the same cells as the netlist, each kind
        # as often (the antenna cells, dissolved, excepted).
        same_cells = all(layout_cells.get(c, 0) == n for c, n in uses.items() if not c.endswith("__antenna")) \
            and set(layout_cells) - set(uses) == set()
        if not same_cells:
            lines.append("  the layout's cells are not the routed netlist's")
        if same_cells and all(from_layout[k] + explained[k] == from_netlist[k] for k in ("nmos", "pmos", "diode")):
            agree = True
            lines.append("  the two counts agree once the cells above are accounted for: "
                         f"the chip as drawn has {fmt(from_layout)}")
        else:
            lines.append("  the two counts DIFFER, and not only by devices drawn as one")

    # Where they are: by kind of cell.
    # (from the layout: each cell's extracted devices times its instances;
    # the antenna cells' diodes are in the top cell)
    groups = defaultdict(Counter)
    groups["antenna diodes"]["diode"] = ext[top][0]["diode"]
    for c, n in ext[top][1].items():
        kind = re.sub(r"^" + LIB + r"__", "", c)
        kind = re.sub(r"_\d+$", "", kind)
        key = ("flip-flops and latches" if re.match(r"(dff|sdff|latq|latrnq|latsnq|icgt)", kind) else
               "antenna diodes" if kind.startswith("antenna") else
               "buffers, inverters, clock tree" if re.match(r"(buf|inv|clkbuf|clkinv|dlyb|dly)", kind) else
               "decoupling capacitors (fillcap: MOS transistors used as capacitors)" if kind.startswith("fillcap") else
               "taps, end caps, fillers (no devices)" if re.match(r"(fill|endcap|filltie)", kind) else
               "logic gates")
        for k, v in flatten(ext, c)[0].items():
            groups[key][k] += n * v
    lines.append("  by kind of cell, as drawn:")
    for key in sorted(groups, key=lambda g: -(groups[g]["nmos"] + groups[g]["pmos"])):
        g = groups[key]
        lines.append(f"    {key}: {g['nmos'] + g['pmos']:,} MOS, {g['diode']:,} diodes")
    decap = groups["decoupling capacitors (fillcap: MOS transistors used as capacitors)"]
    lines.append(f"  without the decoupling capacitors: {from_layout['nmos'] + from_layout['pmos'] - decap['nmos'] - decap['pmos']:,} "
                 f"MOS transistors that switch")

    # 3. The estimate with the memories as 6-transistor SRAM.
    # A flip-flop is known by the net on its Q pin (the register's name in
    # the RTL survives synthesis and layout; the instances' names do not).
    flops = [(c, conns.get("Q") or "") for c, i, conns in insts if re.search(r"__(dff|sdff)", c)]
    mos_total = from_layout["nmos"] + from_layout["pmos"]
    removed = added = 0
    lines.append("  estimate, the memories as 6-transistor SRAM cells instead of flip-flops:")
    for name, bits, _ in MEMS[a.chip]:
        rx = MEM_RX[a.chip][name.split(" (")[0]]
        mine = [(c, i) for c, i in flops if re.search(rx, i)]
        if len(mine) != bits:
            sys.exit(f"chip_transistors: {len(mine)} flip-flops match {rx!r} for the {name}, expected {bits}")
        t = sum(per_cell[c]["nmos"] + per_cell[c]["pmos"] for c, _ in mine)
        kinds = Counter(re.sub(r"^" + LIB + r"__", "", c) for c, _ in mine)
        lines.append(f"    {name}: {bits:,} flip-flops ({', '.join(f'{n:,} {k}' for k, n in kinds.most_common())}) "
                     f"= {t:,} MOS, as SRAM {bits:,} x 6 = {bits * 6:,}")
        removed += t
        added += bits * 6
    est = mos_total - removed + added
    lines.append(f"    {mos_total:,} - {removed:,} + {added:,} = about {est:,} MOS transistors "
                 f"(diodes unchanged; the memories' read multiplexers and write decoding are kept "
                 f"as laid out, standing in for an SRAM's decoders and sense amplifiers, which are not modelled)")
    lines.append(f"    without the decoupling capacitors: {mos_total - decap['nmos'] - decap['pmos'] - removed + added:,}")
    text = "\n".join(lines) + "\n"
    (out / "transistors.txt").write_text(text)
    print(text, end="")
    sys.exit(0 if agree else 1)


# Each memory's storage flip-flops in the routed netlist, by the net on
# their Q pins (the register arrays of soc/soc_ram_lut.v, soc/soc_video.v
# and gpu/rtl/gpu.v).
MEM_RX = {
    "chip": {"RAM": r"^soc\.genblk1\.g_ram\.ram\.lane[0-3]\["},
    # The second chip keeps its blocks as modules, so a block's nets carry
    # its instance's name and a separator before their own.
    "chip2": {"RAM": r"^soc\.genblk1\.g_ram\.ram[./\\]+lane[0-3]\[",
              "framebuffer": r"^soc\.g_video\.video[./\\]+fb\[",
              "depth buffer": r"^soc\.gpu[./\\]+zmem\["},
    "npu": {"memory A": r"^\\?amem\[", "memory W": r"^\\?wmem\[", "memory O": r"^\\?omem\["},
}

if __name__ == "__main__":
    main()
