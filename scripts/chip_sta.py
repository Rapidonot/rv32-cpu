#!/usr/bin/env python3
"""A small static timing analysis of the chip's netlist after synthesis
(make chip, docs/CHIP.md), from the cells' Liberty tables.

What it computes: for every path from a flip-flop's clock (or an input
pin) through logic to a flip-flop's data input (or an output pin), the
delay from the cells' NLDM tables, with each net's load the sum of the
input capacitances it drives and each cell's input transition the one
computed at its driver; plus the capturing flip-flop's setup time. The
worst path gives the shortest clock period.

What it leaves out, so that its figure is an estimate of the logic's
speed and not a timing sign-off: wires (no placement, so no wire
capacitance or resistance: the figure is optimistic), clock skew and the
clock tree (an ideal clock), on-chip variation, and the difference
between rising and falling edges (each arc takes the worse of the two,
which is pessimistic). OpenSTA on a placed and routed design would
replace all of it; it could not be installed here (PROGRESS.md, Blocked).

Usage: chip_sta.py --lib X.lib --netlist N.v [--clock-slew NS] [--paths N]
"""
import argparse
import bisect
import re
import sys
from collections import defaultdict
from pathlib import Path


# ---- Liberty -------------------------------------------------------------

TOKEN = re.compile(r'\s*(?:(/\*.*?\*/)|("(?:[^"\\]|\\.)*")|([{}();:,])|([^\s{}();:,"]+))', re.S)


def tokens(text):
    text = text.replace("\\\n", " ")
    pos = 0
    n = len(text)
    while pos < n:
        m = TOKEN.match(text, pos)
        if not m or m.end() == pos:
            break
        pos = m.end()
        if m.group(1):
            continue
        yield m.group(2) or m.group(3) or m.group(4)


class Group:
    __slots__ = ("kind", "args", "attrs", "groups")

    def __init__(self, kind, args):
        self.kind, self.args, self.attrs, self.groups = kind, args, {}, []

    def sub(self, kind):
        return [g for g in self.groups if g.kind == kind]


def parse_liberty(text):
    toks = list(tokens(text))
    i = 0

    def group(kind, args):
        nonlocal i
        g = Group(kind, args)
        while True:
            t = toks[i]
            if t == "}":
                i += 1
                return g
            name = t
            i += 1
            if toks[i] == ":":
                v = toks[i + 1]
                i += 2
                if toks[i] == ";":
                    i += 1
                g.attrs[name] = v.strip('"')
            elif toks[i] == "(":
                i += 1
                a = []
                while toks[i] != ")":
                    if toks[i] != ",":
                        a.append(toks[i].strip('"'))
                    i += 1
                i += 1
                if toks[i] == "{":
                    i += 1
                    g.groups.append(group(name, a))
                else:
                    if toks[i] == ";":
                        i += 1
                    g.attrs.setdefault(name, a)
            else:
                i += 1
    assert toks[0] == "library"
    i = 5   # library ( name ) {
    return group("library", [toks[2]])


def floats(s):
    return [float(x) for x in s.replace("\\", "").split(",") if x.strip()]


class Table:
    def __init__(self, g, templates):
        self.vals = [floats(v) for v in g.attrs["values"]]
        tmpl = templates.get(g.args[0] if g.args else "", {})
        i1 = g.attrs.get("index_1") or tmpl.get("index_1")
        i2 = g.attrs.get("index_2") or tmpl.get("index_2")
        self.x = floats(i1[0]) if i1 else [0.0]
        self.y = floats(i2[0]) if i2 else None
        self.v1 = tmpl.get("variable_1", "")
        if len(self.vals) == 1 and self.y is None:
            self.vals = [self.vals[0]] if len(self.x) == len(self.vals[0]) else [[v] for v in self.vals[0]]

    @staticmethod
    def _interp(xs, x):
        if len(xs) == 1:
            return 0, 0, 0.0
        k = min(max(bisect.bisect_left(xs, x) - 1, 0), len(xs) - 2)
        return k, k + 1, (x - xs[k]) / (xs[k + 1] - xs[k])

    def look(self, a, b):
        """a: the first variable, b: the second (both extrapolated linearly)."""
        if self.y is None:
            row = self.vals[0] if len(self.vals) == 1 else [r[0] for r in self.vals]
            k0, k1, t = self._interp(self.x, a)
            return row[k0] + (row[k1] - row[k0]) * t
        i0, i1, t = self._interp(self.x, a)
        j0, j1, u = self._interp(self.y, b)
        v = self.vals
        top = v[i0][j0] + (v[i0][j1] - v[i0][j0]) * u
        bot = v[i1][j0] + (v[i1][j1] - v[i1][j0]) * u
        return top + (bot - top) * t


class Arc:
    def __init__(self, frm, kind, delay, slew):
        self.frm, self.kind, self.delay, self.slew = frm, kind, delay, slew


def load_lib(path):
    lib = parse_liberty(Path(path).read_text())
    templates = {}
    for g in lib.groups:
        if g.kind == "lu_table_template":
            templates[g.args[0]] = {k: v for k, v in g.attrs.items()}
    cells = {}
    for c in lib.sub("cell"):
        cap, arcs, setup, outputs, is_ff = {}, defaultdict(list), {}, set(), bool(c.sub("ff"))
        for p in c.sub("pin"):
            name = p.args[0]
            d = p.attrs.get("direction")
            if d == "input":
                cap[name] = float(p.attrs.get("capacitance", 0))
            elif d == "output":
                outputs.add(name)
            for t in p.sub("timing"):
                tt = t.attrs.get("timing_type", "combinational")
                rel = t.attrs.get("related_pin")
                tabs = {g.kind: Table(g, templates) for g in t.groups}
                if tt in ("combinational", "rising_edge") and d == "output":
                    dl = [tabs[k] for k in ("cell_rise", "cell_fall") if k in tabs]
                    sl = [tabs[k] for k in ("rise_transition", "fall_transition") if k in tabs]
                    arcs[name].append(Arc(rel, tt, dl, sl))
                elif tt == "setup_rising":
                    setup[name] = [tabs[k] for k in ("rise_constraint", "fall_constraint") if k in tabs]
        cells[c.args[0]] = dict(cap=cap, arcs=arcs, setup=setup, outputs=outputs, ff=is_ff)
    return cells


# ---- netlist -------------------------------------------------------------

NAME = r'(\\\S+\s|[A-Za-z_][\w$]*(?:\s*\[\d+\])?)'


def norm(n):
    n = n.strip()
    if n.startswith("\\"):
        return n
    return re.sub(r"\s+", "", n)


def load_netlist(path):
    text = Path(path).read_text()
    m = re.search(r"\bmodule\s+(\S+)\s*\((.*?)\);(.*)\bendmodule", text, re.S)
    body = m.group(3)
    inputs, outputs = set(), set()
    for kind, rest in re.findall(r"^\s*(input|output)\s+(?:\[(?:\d+):(?:\d+)\]\s*)?([^;]+);", body, re.M):
        for n in rest.split(","):
            (inputs if kind == "input" else outputs).add(norm(n))
    insts = []
    for cell, inst, pins in re.findall(r"^\s*(gf180mcu_\w+)\s+(\S+)\s*\((.*?)\);", body, re.M | re.S):
        conns = {p: norm(n) for p, n in re.findall(r"\.(\w+)\s*\(\s*(.*?)\s*\)\s*(?=,|$)", pins.strip(), re.S)}
        insts.append((cell, inst, conns))
    alias = {}
    for lhs, rhs in re.findall(r"^\s*assign\s+(.+?)\s*=\s*(.+?)\s*;", body, re.M):
        alias[norm(lhs)] = norm(rhs)
    return inputs, outputs, insts, alias


# ---- analysis ------------------------------------------------------------

def analyse(cells, inputs, outputs, insts, alias, clock_slew, clock_names):
    def root(n):
        seen = 0
        while n in alias and seen < 100:
            n = alias[n]
            seen += 1
        return n

    driver = {}             # net -> (inst index, pin)
    sinks = defaultdict(list)
    for k, (cell, inst, conns) in enumerate(insts):
        c = cells[cell]
        for p, n in conns.items():
            n = root(n)
            if p in c["outputs"]:
                driver[n] = (k, p)
            else:
                sinks[n].append((k, p))
    load = {n: sum(cells[insts[k][0]]["cap"].get(p, 0.0) for k, p in s) for n, s in sinks.items()}

    arrival, slew, prev = {}, {}, {}
    for n in inputs:
        n = root(n)
        arrival[n], slew[n], prev[n] = 0.0, clock_slew, None
    # Sequential cells start paths: clock to output.
    order_pending = []
    indeg = defaultdict(int)
    comb = []
    for k, (cell, inst, conns) in enumerate(insts):
        c = cells[cell]
        if c["ff"]:
            for out, arcs in c["arcs"].items():
                n = root(conns.get(out, ""))
                if not n:
                    continue
                cl = n and load.get(n, 0.0)
                d = max(t.look(clock_slew, cl) for a in arcs for t in a.delay)
                s = max(t.look(clock_slew, cl) for a in arcs for t in a.slew)
                arrival[n], slew[n], prev[n] = d, s, (k, "clk")
        else:
            comb.append(k)
    # Combinational cells in topological order.
    ins_of = {}
    for k in comb:
        cell, inst, conns = insts[k]
        c = cells[cell]
        ins = [root(conns[p]) for p in c["cap"] if p in conns]
        ins_of[k] = ins
        indeg[k] = sum(1 for n in ins if n in driver and not cells[insts[driver[n][0]][0]]["ff"])
    users = defaultdict(list)
    for k in comb:
        for n in ins_of[k]:
            users[n].append(k)
    ready = [k for k in comb if indeg[k] == 0]
    done = 0
    while ready:
        k = ready.pop()
        done += 1
        cell, inst, conns = insts[k]
        c = cells[cell]
        for out, arcs in c["arcs"].items():
            n = root(conns.get(out, ""))
            if not n:
                continue
            cl = load.get(n, 0.0)
            best = (-1.0, 0.0, None)
            for a in arcs:
                src = root(conns.get(a.frm, ""))
                if src not in arrival:
                    continue
                si = slew[src]
                d = max(t.look(si, cl) for t in a.delay)
                s = max(t.look(si, cl) for t in a.slew)
                if arrival[src] + d > best[0]:
                    best = (arrival[src] + d, s, src)
            if best[2] is not None:
                arrival[n], slew[n], prev[n] = best[0], best[1], (k, best[2])
            for u in users.get(n, []):
                indeg[u] -= 1
                if indeg[u] == 0:
                    ready.append(u)
    if done != len(comb):
        sys.exit(f"chip_sta: {len(comb) - done} cells are on combinational loops")

    ends = []
    for k, (cell, inst, conns) in enumerate(insts):
        c = cells[cell]
        for p, tabs in c["setup"].items():
            n = root(conns.get(p, ""))
            if n in arrival and n not in clock_names:
                su = max(t.look(slew[n], clock_slew) for t in tabs)
                ends.append((arrival[n] + su, f"{inst} ({cell}) {p}, setup {su:.3f} ns", n))
    for o in outputs:
        n = root(o)
        if n in arrival:
            ends.append((arrival[n], f"output {o}", n))
    ends.sort(reverse=True)

    def trace(n):
        steps = []
        while n is not None and n in prev:
            p = prev[n]
            if p is None:
                steps.append(f"  input {n}")
                break
            k, src = p
            steps.append(f"  {arrival[n]:7.3f} ns  {insts[k][1]} ({insts[k][0].split('__')[-1]})")
            if src == "clk":
                break
            n = src
        return list(reversed(steps))
    return ends, trace


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--lib", required=True)
    ap.add_argument("--netlist", required=True)
    ap.add_argument("--clock", default="clk")
    ap.add_argument("--clock-slew", type=float, default=0.1, help="ns, at every flip-flop's clock")
    ap.add_argument("--paths", type=int, default=1)
    a = ap.parse_args()
    cells = load_lib(a.lib)
    inputs, outputs, insts, alias = load_netlist(a.netlist)
    missing = sorted({c for c, _, _ in insts if c not in cells})
    if missing:
        sys.exit(f"chip_sta: cells not in the library: {missing}")
    ends, trace = analyse(cells, inputs, outputs, insts, alias, a.clock_slew, {a.clock})
    corner = Path(a.lib).stem.split("__")[-1]
    worst = ends[0][0]
    print(f"chip_sta ({corner}, no wires, ideal clock): worst path {worst:.3f} ns, "
          f"so at most {1000.0 / worst:.1f} MHz; {len(ends)} endpoints")
    for t, what, n in ends[:a.paths]:
        print(f"{t:.3f} ns to {what}")
        print("\n".join(trace(n)))


if __name__ == "__main__":
    main()
