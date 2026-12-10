#!/usr/bin/env python3
"""Simulation models of the GF180 standard cells a netlist uses, written
from the cells' Liberty description (their `function` and `ff` groups).

Why: the PDK's own Verilog models (libs.ref/<lib>/verilog) are built from
user-defined primitives, which Icarus simulates but Verilator does not, and
Icarus is far too slow for the bootloader test on a netlist of 36,000
cells. So the netlist runs on Verilator with these models, and `--check`
proves each of them equal to the PDK's own model under Icarus: every input
combination of each combinational cell, and a random sequence of inputs
for each flip-flop.

Usage:
  chip_cells.py --lib X.lib --netlist N.v --out cells.v
  chip_cells.py --lib X.lib --netlist N.v --out cells.v --check PDK_VERILOG_DIR
"""
import argparse
import itertools
import random
import re
import subprocess
import sys
import tempfile
from pathlib import Path


def parse_lib(text):
    """{cell: {"inputs": [...], "outputs": {pin: function}, "ff": (clk, next) or None}}"""
    cells = {}
    for m in re.finditer(r"\n\s*cell\s*\(\s*\"?([A-Za-z0-9_]+)\"?\s*\)\s*\{", text):
        name = m.group(1)
        start = m.end()
        nxt = text.find("\n  cell(", start)
        body = text[start:nxt if nxt > 0 else len(text)]
        c = {"inputs": [], "outputs": {}, "ff": None}
        f = re.search(r"\bff\s*\(\s*\"?(\w+)\"?\s*,\s*\"?(\w+)\"?\s*\)\s*\{(.*?)\}", body, re.S)
        if f:
            clk = re.search(r'clocked_on\s*:\s*"([^"]+)"', f.group(3)).group(1)
            nx = re.search(r'next_state\s*:\s*"([^"]+)"', f.group(3)).group(1)
            extra = re.findall(r"\b(clear|preset)\s*:", f.group(3))
            c["ff"] = (f.group(1), f.group(2), clk, nx, extra)
        if re.search(r"\b(latch|statetable)\s*\(", body):
            c["unsupported"] = True
        for p in re.finditer(r"\n\s*pin\s*\(\s*\"?(\w+)\"?\s*\)\s*\{", body):
            seg = body[p.end():p.end() + 4000]
            d = re.search(r"direction\s*:\s*(\w+)", seg).group(1)
            if d == "input":
                c["inputs"].append(p.group(1))
            elif d == "output":
                fn = re.search(r'function\s*:\s*"([^"]+)"', seg)
                c["outputs"][p.group(1)] = fn.group(1) if fn else None
        cells[name] = c
    return cells


def used_cells(netlist):
    return sorted(set(re.findall(r"^\s*(gf180mcu_\w+)\s+\S+\s*\(", netlist, re.M)))


def vexpr(fn):
    # Liberty: ! & | ^ and parentheses, which mean the same in Verilog.
    return fn.replace("!", "~")


def model(name, c):
    if c.get("unsupported"):
        sys.exit(f"error: {name} is a latch or has a state table; no model written for it")
    ports = c["inputs"] + list(c["outputs"])
    # Cells without outputs (the antenna diode, fillers, well taps, end caps
    # that a layout adds) do nothing in a logic simulation: empty modules.
    lines = [f"module {name} ({', '.join(ports)});" if ports else f"module {name};"]
    for p in c["inputs"]:
        lines.append(f"    input  wire {p};")
    if c["ff"]:
        q, qn, clk, nx, extra = c["ff"]
        if extra:
            sys.exit(f"error: {name} has an asynchronous {extra}; the design should not use one")
        lines.append(f"    reg {q};")
        lines.append(f"    wire {qn} = ~{q};")
        lines.append(f"    always @(posedge {clk}) {q} <= {vexpr(nx)};")
    for p, fn in c["outputs"].items():
        lines.append(f"    output wire {p};")
        lines.append(f"    assign {p} = {vexpr(fn) if fn else chr(39) + 'bx'};")
    lines.append("endmodule")
    return "\n".join(lines)


def check(names, cells, ours, pdk_dir, work):
    """Each model against the PDK's own, under Icarus (the cells with outputs:
    the others have nothing to compare)."""
    used = names
    names = [n for n in names if cells[n]["outputs"]]
    tb = ["`timescale 1ns/1ps", "module tb;", "integer errors = 0;"]
    stim = []
    for k, n in enumerate(names):
        c = cells[n]
        ins, outs = c["inputs"], list(c["outputs"])
        if not ins:
            # A tie cell (tieh, tiel): no inputs, a constant to compare.
            for side in ("a", "b"):
                for o in outs:
                    tb.append(f"wire {side}{k}_{o};")
            tb.append(f"{n} a{k} (" + ", ".join(f".{o}(a{k}_{o})" for o in outs) + ");")
            tb.append(f"pdk_{n} b{k} (" + ", ".join(f".{o}(b{k}_{o})" for o in outs) + ");")
            cmp = " || ".join(f"a{k}_{o} !== b{k}_{o}" for o in outs)
            stim.append(f"  #1; if ({cmp}) begin errors = errors + 1; if (errors < 6) $display(\"MISMATCH {n}\"); end")
            continue
        tb.append(f"reg [{len(ins) - 1}:0] i{k};")
        for side in ("a", "b"):
            for o in outs:
                tb.append(f"wire {side}{k}_{o};")
        conn = ", ".join(f".{p}(i{k}[{j}])" for j, p in enumerate(ins))
        tb.append(f"{n} a{k} ({conn}, " + ", ".join(f".{o}(a{k}_{o})" for o in outs) + ");")
        tb.append(f"pdk_{n} b{k} ({conn}, " + ", ".join(f".{o}(b{k}_{o})" for o in outs) + ");")
        cmp = " || ".join(f"a{k}_{o} !== b{k}_{o}" for o in outs)
        if c["ff"]:
            clk = ins.index(c["ff"][2])
            rng = random.Random(k)
            seq = [rng.randrange(1 << len(ins)) & ~(1 << clk) for _ in range(400)]
            body = []
            for t, v in enumerate(seq):
                body.append(f"  i{k} = {len(ins)}'d{v}; #1; i{k}[{clk}] = 1; #1; i{k}[{clk}] = 0; #1;")
                if t >= 1:      # from the second edge on both hold a known value
                    body.append(f"  if ({cmp}) begin errors = errors + 1; if (errors < 6) $display(\"MISMATCH {n} step {t}\"); end")
            stim.append("\n".join(body))
        else:
            stim.append(f"  for (j = 0; j < {1 << len(ins)}; j = j + 1) begin i{k} = j; #1;"
                        f" if ({cmp}) begin errors = errors + 1; if (errors < 6) $display(\"MISMATCH {n} %b\", i{k}); end end")
    tb.append("integer j;")
    tb.append("initial begin")
    tb += stim
    tb.append(f'  $display("checked {len(names)} cells, %0d mismatches", errors);')
    tb.append("  $finish;")
    tb.append("end")
    tb.append("endmodule")
    (work / "tb.v").write_text("\n".join(tb) + "\n")
    # The PDK's models, renamed pdk_<cell> so that both can be in one design.
    src = (pdk_dir / (pdk_dir.parent.name + ".v")).read_text()
    for n in used:
        src = re.sub(rf"\bmodule\s+{n}\b", f"module pdk_{n}", src)
    (work / "pdk.v").write_text(src)
    (work / "ours.v").write_text(ours)
    vvp = work / "tb.vvp"
    r = subprocess.run(["iverilog", "-g2005", "-DFUNCTIONAL", "-o", str(vvp), "-s", "tb",
                        str(work / "tb.v"), str(work / "ours.v"), str(work / "pdk.v"),
                        str(pdk_dir / "primitives.v")], capture_output=True, text=True)
    if r.returncode:
        sys.exit("iverilog failed:\n" + r.stdout + r.stderr)
    r = subprocess.run(["vvp", "-n", str(vvp)], capture_output=True, text=True)
    print(r.stdout.strip())
    m = re.search(r"checked (\d+) cells, (\d+) mismatches", r.stdout)
    return bool(m) and m.group(2) == "0"


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--lib", required=True)
    ap.add_argument("--netlist", required=True)
    ap.add_argument("--out", required=True)
    ap.add_argument("--check", metavar="PDK_VERILOG_DIR")
    a = ap.parse_args()
    cells = parse_lib(Path(a.lib).read_text())
    names = used_cells(Path(a.netlist).read_text())
    missing = [n for n in names if n not in cells]
    if missing:
        sys.exit(f"error: not in {a.lib}: {missing}")
    ours = "// Written by scripts/chip_cells.py from the Liberty file; do not edit.\n" \
           "`default_nettype none\n" + "\n".join(model(n, cells[n]) for n in names) + "\n`default_nettype wire\n"
    Path(a.out).write_text(ours)
    print(f"{len(names)} cell models written to {a.out}")
    if a.check:
        with tempfile.TemporaryDirectory() as d:
            if not check(names, cells, ours, Path(a.check), Path(d)):
                sys.exit("error: the models differ from the PDK's")
        print("every model equals the PDK's own")


if __name__ == "__main__":
    main()
