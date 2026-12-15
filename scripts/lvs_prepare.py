#!/usr/bin/env python3
"""Prepare two SPICE netlists for Netgen the way asic/lvs_compare.py prepares
them for KLayout's comparer, in plain Python (make chip2-layout, docs/CHIP.md).

Why this exists: on the second chip (about 100,000 cells), asic/lvs_compare.py
spent more than 40 minutes inside KLayout's Netlist.purge_nets() without
finishing (thirteenth backup run, gdb), so the comparison never started. The
same steps on the SPICE text take seconds:

  1. keep the top circuit and what it uses;
  2. dissolve the antenna cell into its parents (the deck extracts its diodes
     in the chip's top cell, the schematic has them inside the cell);
  3. tie every transistor's body to its supply (p-channel to VDD, n-channel
     to VSS) and the antenna diodes' well or substrate side likewise
     (asic/lvs_compare.py says why: the deck extracts each n-well as a net
     of its own);
  4. drop every pin whose net then connects nothing inside its circuit, and
     the matching connection of every instance of that circuit, until
     nothing changes (KLayout's purge_nets, after which its writer leaves
     such pins out). A top-level port whose wire was cut off in the layout
     therefore loses its pin there, which Netgen reports: chip_lvs.py treats
     a pin that one side lacks as a mismatch;
  5. dissolve cells that are left with no devices and no pins (fillers, end
     caps, well taps);
  6. combine parallel devices: transistors of one model with the same gate,
     body, length and the same pair of source and drain (either way round)
     become one, their widths added; diodes of one model between the same
     two nets, their areas and perimeters added.

Names are written in capitals (as KLayout's writer does); two names in one
circuit that differ only in case are refused rather than silently joined.

    lvs_prepare.py LAYOUT.cir SCHEMATIC.spice TOP OUTDIR [--pad-esd-unextracted]
writes OUTDIR/layout.spice and OUTDIR/schematic.spice.
"""
import re
import sys
from pathlib import Path

SCALE = {"f": 1e-15, "p": 1e-12, "n": 1e-9, "u": 1e-6, "m": 1e-3, "k": 1e3, "meg": 1e6, "g": 1e9}


def value(s):
    m = re.fullmatch(r"([-+]?[0-9.]+(?:e[-+]?\d+)?)(meg|[fpnumkg])?", s.lower())
    if not m:
        raise ValueError(f"not a number: {s}")
    return float(m.group(1)) * SCALE.get(m.group(2) or "", 1.0)


class Circuit:
    def __init__(self, name, pins):
        self.name = name
        self.pins = pins            # [net]
        self.elems = []             # [kind, name, nets, model, {param: float}]


def read(path, circuits=None, seen=None):
    """{NAME: Circuit} from a SPICE file and the files it .INCLUDEs."""
    circuits = {} if circuits is None else circuits
    seen = set() if seen is None else seen
    path = Path(path).resolve()
    if path in seen:
        return circuits
    seen.add(path)
    lines = []
    for raw in path.read_text(errors="replace").splitlines():
        if raw.startswith("+") and lines:
            lines[-1] += " " + raw[1:]
        else:
            lines.append(raw)
    cur = None
    for line in lines:
        # The pad cells' CDL (roadmap X7) writes a resistor's or capacitor's
        # model, width and length behind CDL's comment sign: $[model], $W=,
        # $L=; its $SUB= (the resistor's body) is not compared.
        line = re.sub(r"\s\$\[([^\]]+)\]", r" MODEL=\1", line)
        line = re.sub(r"\s\$([WL])=", r" \1=", line)
        line = re.sub(r"\s\$SUB=\S+", "", line)
        line = re.sub(r"\s\$.*$", "", line).strip()       # CDL's inline comments
        if not line or line.startswith("*"):
            continue
        w = line.split()
        key = w[0].upper()
        if key == ".INCLUDE":
            read(path.parent / w[1].strip("\"'"), circuits, seen)
        elif key == ".SUBCKT":
            name = w[1].upper()
            if name in circuits:
                sys.exit(f"lvs_prepare: {path}: circuit {name} defined twice")
            cur = circuits[name] = Circuit(name, [n.upper() for n in w[2:] if "=" not in n])
        elif key == ".ENDS":
            cur = None
        elif key.startswith(".") and key in (".GLOBAL", ".END", ".OPTION", ".OPTIONS", ".PARAM"):
            if key == ".GLOBAL":
                sys.exit(f"lvs_prepare: {path}: .GLOBAL is not handled")
        elif cur is None:
            sys.exit(f"lvs_prepare: {path}: an element outside a circuit: {line[:80]}")
        else:
            kind = key[0]
            pos = [t for t in w[1:] if "=" not in t]
            params = {}
            pmodel = None
            for t in w[1:]:
                if "=" in t:
                    k, v = t.split("=", 1)
                    if k.upper() == "MODEL":
                        pmodel = v
                    else:
                        params[k.upper()] = value(v)
            if kind == "M":
                nets, model = pos[:4], pos[4]
                if len(pos) != 5:
                    sys.exit(f"lvs_prepare: {path}: a transistor that is not D G S B model: {line[:80]}")
            elif kind == "D":
                nets, model = pos[:2], pos[2]
                for k, v in zip(("A", "P"), pos[3:]):      # CDL's positional area, perimeter
                    params[k] = value(v)
                for k, n in (("AREA", "A"), ("PJ", "P")):      # the pad cells' CDL names them
                    if k in params:
                        params[n] = params.pop(k)
                if len(pos) > 5:
                    sys.exit(f"lvs_prepare: {path}: a diode with too many fields: {line[:80]}")
            elif kind == "X":
                nets, model = pos[:-1], pos[-1]
            elif kind == "R":
                # KLayout: a b body value model L= W=; CDL: a b, MODEL from $[..]
                nets = pos[:2]
                model = pmodel or (pos[4] if len(pos) == 5 else None)
                if model is None:
                    sys.exit(f"lvs_prepare: {path}: a resistor without a model: {line[:80]}")
                params = {k: v for k, v in params.items() if k in ("W", "L", "M")}
            elif kind == "C":
                # KLayout: a b value model A= P=; CDL: a b, MODEL, w l m
                nets = pos[:2]
                model = pmodel or (pos[3] if len(pos) == 4 else None)
                if model is None:
                    sys.exit(f"lvs_prepare: {path}: a capacitor without a model: {line[:80]}")
                if "W" in params and "L" in params:
                    params = {"A": params["W"] * params["L"], "P": 2 * (params["W"] + params["L"]),
                              "M": params.get("M", 1.0)}
                params = {k: v for k, v in params.items() if k in ("A", "P", "M")}
            else:
                sys.exit(f"lvs_prepare: {path}: element kind {kind} is not handled: {line[:80]}")
            # A multiplicity m (the pad cells' CDL) is m devices in parallel:
            # widths, areas and perimeters times m. Fingers (NF) are not a
            # property here: the layout's are separate devices, combined later.
            m = params.pop("M", 1.0)
            params.pop("NF", None)
            for k in ("W", "A", "P", "AS", "AD", "PS", "PD"):
                if k in params and not (kind == "R" and k != "W"):
                    params[k] *= m
            cur.elems.append([kind, w[0].upper(), [n.upper() for n in nets], model.upper(), params])
    return circuits


def case_check(path, text_path):
    """Refuse names that differ only in case inside one circuit."""
    seen, cur = {}, None
    for raw in Path(text_path).read_text(errors="replace").splitlines():
        w = raw.split()
        if not w or w[0].startswith("*"):
            continue
        if w[0].upper() == ".SUBCKT":
            seen = {}
        for t in w[1:]:
            if "=" in t:
                continue
            u = t.upper()
            if u in seen and seen[u] != t:
                sys.exit(f"lvs_prepare: {path}: {seen[u]} and {t} differ only in case")
            seen[u] = t


def keep_top(cs, top):
    used, todo = set(), [top]
    while todo:
        n = todo.pop()
        if n in used:
            continue
        if n not in cs:
            sys.exit(f"lvs_prepare: circuit {n} is used but not defined")
        used.add(n)
        todo += [e[3] for e in cs[n].elems if e[0] == "X"]
    return {n: c for n, c in cs.items() if n in used}


def dissolve(cs, which):
    """Inline every instance of the circuits named in `which` into its parent."""
    for c in cs.values():
        out = []
        for e in c.elems:
            if e[0] != "X" or e[3] not in which:
                out.append(e)
                continue
            sub = cs[e[3]]
            if len(e[2]) != len(sub.pins):
                sys.exit(f"lvs_prepare: {c.name}/{e[1]}: {len(e[2])} connections, {sub.name} has {len(sub.pins)} pins")
            m = dict(zip(sub.pins, e[2]))
            for se in sub.elems:
                nets = [m.get(n, f"{e[1]}/{n}") for n in se[2]]
                out.append([se[0], f"{se[0]}{e[1]}/{se[1]}", nets, se[3], dict(se[4])])
        c.elems = out
    for n in which:
        cs.pop(n, None)


def tie_bodies(cs):
    for c in cs.values():
        for e in c.elems:
            model = e[3].lower()
            if e[0] == "D" and "nd2ps" in model:
                e[2][0] = "VSS"          # n+ in the substrate: anode on the substrate
            elif e[0] == "D" and "pd2nw" in model:
                e[2][1] = "VDD"          # p+ in an n-well: cathode on the well
            elif e[0] == "M" and "pfet" in model:
                e[2][3] = "VDD"
            elif e[0] == "M" and "nfet" in model:
                e[2][3] = "VSS"
            elif e[0] in "MD":
                sys.exit(f"lvs_prepare: {c.name}/{e[1]}: device model {e[3]} is not known")


def purge_pins(cs):
    """Drop pins whose net connects nothing inside the circuit, and the
    matching connection of every instance, until nothing changes."""
    while True:
        changed = False
        for c in cs.values():
            used = {n for e in c.elems for n in e[2]}
            keep = [i for i, p in enumerate(c.pins) if p in used]
            if len(keep) == len(c.pins):
                continue
            changed = True
            c.pins = [c.pins[i] for i in keep]
            for p in cs.values():
                for e in p.elems:
                    if e[0] == "X" and e[3] == c.name:
                        e[2] = [e[2][i] for i in keep]
        if not changed:
            return


def drop_empty(cs, top):
    while True:
        empty = {n for n, c in cs.items() if n != top and not c.elems}
        if not empty:
            return
        for n in empty:
            if cs[n].pins:
                sys.exit(f"lvs_prepare: {n} has no devices but keeps pins {cs[n].pins}")
        for c in cs.values():
            c.elems = [e for e in c.elems if not (e[0] == "X" and e[3] in empty)]
        for n in empty:
            del cs[n]


def combine(cs):
    for c in cs.values():
        groups, out = {}, []
        for e in c.elems:
            if e[0] == "M":
                d, g, s, b = e[2]
                key = ("M", e[3], g, b, frozenset((d, s)), round(e[4].get("L", 0) * 1e9, 3))
            elif e[0] == "D":
                key = ("D", e[3], e[2][0], e[2][1])
            elif e[0] == "C":
                key = ("C", e[3], frozenset(e[2]))
            elif e[0] == "R":
                key = ("R", e[3], frozenset(e[2]), round(e[4].get("L", 0) * 1e9, 3))
            else:
                out.append(e)
                continue
            if key in groups:
                k = groups[key]
                for p in {"M": ("W", "AS", "AD", "PS", "PD"), "R": ("W",)}.get(e[0], ("A", "P")):
                    if p in e[4] or p in k[4]:
                        k[4][p] = k[4].get(p, 0.0) + e[4].get(p, 0.0)
            else:
                groups[key] = e
                out.append(e)
        c.elems = out


def series(cs):
    """Resistors of one model and width in a chain through a net that joins
    only the two of them (not a pin) become one, their lengths added: the
    layout's extraction and the CDL cut the pads' long resistors into
    pieces at different places."""
    for c in cs.values():
        pins = set(c.pins)
        while True:
            use = {}
            for e in c.elems:
                for n in e[2]:
                    use.setdefault(n, []).append(e)
            done = False
            for n, es in use.items():
                if n in pins or len(es) != 2 or any(e[0] != "R" for e in es):
                    continue
                a, b = es
                if a is b or a[3] != b[3] or round(a[4].get("W", 0) * 1e9) != round(b[4].get("W", 0) * 1e9):
                    continue
                ends = [x for x in a[2] if x != n] + [x for x in b[2] if x != n]
                if len(ends) != 2:
                    continue
                a[2] = ends
                a[4]["L"] = a[4].get("L", 0) + b[4].get("L", 0)
                c.elems.remove(b)
                done = True
                break
            if not done:
                break


def dissolve_tree(cs, roots):
    """Dissolve the circuits in roots and everything they use, deepest first
    (the pad cells, roadmap X7: compared flat, inside the chip's top)."""
    todo, which = list(roots), set()
    while todo:
        n = todo.pop()
        if n in which or n not in cs:
            continue
        which.add(n)
        todo += [e[3] for e in cs[n].elems if e[0] == "X"]
    while which:
        leaves = {n for n in which if not any(e[0] == "X" and e[3] in which for e in cs[n].elems)}
        dissolve(cs, leaves)
        which -= leaves


def fmt(k, v):
    if k in ("A", "AS", "AD"):
        return f"{k}={v * 1e12:.6g}P"
    if k in ("W", "L", "P", "PS", "PD"):
        return f"{k}={v * 1e6:.6g}U"
    return f"{k}={v:.6g}"


def write(cs, top, path, note):
    order = [n for n in cs if n != top] + [top]
    lines = [f"* {note}"]

    def wrap(words):
        out, line = [], ""
        for w in words:
            if line and len(line) + len(w) > 100:
                out.append(line)
                line = "+"
            line = (line + " " + w) if line else w
        return out + [line]
    for n in order:
        c = cs[n]
        lines += wrap([".SUBCKT", n] + c.pins)
        for kind, name, nets, model, params in c.elems:
            if not name.startswith(kind):
                name = kind + name
            lines += wrap([name] + nets + [model] + [fmt(k, v) for k, v in params.items()])
        lines.append(".ENDS")
    Path(path).write_text("\n".join(lines) + "\n")


PAD_ESD = "DIODE_ND2PS_06V0"


def pad_esd(cs):
    """The pad cells' n+/p-substrate diodes (their CDL's ESD diodes): {circuit: count}."""
    return {n: sum(1 for e in c.elems if e[0] == "D" and e[3] == PAD_ESD)
            for n, c in cs.items() if n.startswith("GF180MCU_FD_IO__")}


def prepare(src, top, drop_pad_esd=False):
    """drop_pad_esd (the schematic of a chip with pads, roadmap X7): leave
    out the pad cells' diode_nd2ps_06v0, which the PDK's KLayout deck does
    not extract from the pads' layouts (docs/CHIP.md, "LVS with pads");
    main() refuses it when the layout has any in its pads."""
    case_check(src, src)
    cs = keep_top(read(src), top.upper())
    if drop_pad_esd:
        uses = {}
        for c in cs.values():
            for e in c.elems:
                if e[0] == "X":
                    uses[e[3]] = uses.get(e[3], 0) + 1
        n = sum(k * uses.get(name, 0) for name, k in pad_esd(cs).items())
        for name in pad_esd(cs):
            cs[name].elems = [e for e in cs[name].elems if not (e[0] == "D" and e[3] == PAD_ESD)]
        print(f"lvs_prepare: {n} {PAD_ESD.lower()} of the pad cells left out of the schematic "
              f"(the deck extracts none from the pads' layouts)")
    dissolve(cs, {n for n in cs if n.endswith("__ANTENNA")})
    dissolve_tree(cs, {n for n in cs if n.startswith("GF180MCU_FD_IO__")})
    tie_bodies(cs)
    purge_pins(cs)
    drop_empty(cs, top.upper())
    combine(cs)
    series(cs)
    combine(cs)
    return cs


def main():
    args = [a for a in sys.argv[1:] if a != "--pad-esd-unextracted"]
    drop = len(args) != len(sys.argv) - 1
    if len(args) != 4:
        sys.exit(__doc__)
    lay, sch, top, out = args
    if drop:
        found = {n: k for n, k in pad_esd(keep_top(read(lay), top.upper())).items() if k}
        if found:
            sys.exit(f"lvs_prepare: --pad-esd-unextracted, but the layout has them: {found}")
    out = Path(out)
    out.mkdir(parents=True, exist_ok=True)
    for src, dst, what in ((lay, "layout.spice", "extracted from the GDS"), (sch, "schematic.spice", "the schematic")):
        cs = prepare(src, top, drop and dst == "schematic.spice")
        write(cs, top.upper(), out / dst, f"{what}, prepared by scripts/lvs_prepare.py")
        devs = sum(1 for c in cs.values() for e in c.elems if e[0] in "MD")
        print(f"lvs_prepare: wrote {out / dst}: {len(cs)} circuits, {devs} devices in their definitions")


if __name__ == "__main__":
    main()
