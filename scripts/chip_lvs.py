#!/usr/bin/env python3
"""Layout versus schematic for the chip (make chip-layout, docs/CHIP.md).

The schematic is the netlist OpenROAD wrote after routing
(chip_layout_pwr.v: the netlist that `make chip-layout` also simulates
through the bootloader tests) plus the cells that have no logic and so are
not in it (well taps, end caps, filler and decoupling cells), whose
instances are read from the routed DEF. It is written as a SPICE netlist
over the PDK's transistor-level cell netlists (CDL), and the PDK's KLayout
LVS deck (libs.tech/klayout/lvs/gf180mcu.lvs) extracts the transistors and
their connections from the GDS and compares the two.

Prints "LVS: netlists match" or "LVS: netlists do not match" and exits
0 or 1.
"""
import argparse
import re
import subprocess
import sys
from pathlib import Path

TOK = re.compile(r"\\\S+|[A-Za-z_][A-Za-z0-9_$]*|\d+'[bBhHdD][0-9a-fA-FxXzZ_]+|\d+|[()\[\]{},;:.#=]|\S")


def tokens(text):
    text = re.sub(r"//[^\n]*", "", text)
    text = re.sub(r"/\*.*?\*/", "", text, flags=re.S)
    return [t.rstrip() for t in TOK.findall(text)]


def name(t):
    return t[1:] if t.startswith("\\") else t


def parse_verilog(path):
    """The one module of a flat netlist: ports (expanded to bits), and
    instances as (cell, instance, {pin: net}), and the pairs of nets that
    assigns join (single bits: `assign a = b;` or `assign a[i] = b[j];`)."""
    toks = tokens(Path(path).read_text())
    i = toks.index("module")
    top = toks[i + 1]
    j = toks.index(";", i)
    ports, widths, insts, joins = [], {}, [], []
    k = j + 1

    def bits(n):
        if n in widths:
            hi, lo = widths[n]
            step = -1 if hi >= lo else 1
            return [f"{n}[{b}]" for b in range(hi, lo + step, step)]
        return [n]

    while toks[k] != "endmodule":
        t = toks[k]
        if t in ("input", "output", "inout", "wire"):
            k += 1
            rng = None
            if toks[k] == "[":
                rng = (int(toks[k + 1]), int(toks[k + 3]))
                k += 5
            while True:
                n = name(toks[k])
                if rng:
                    widths[n] = rng
                if t != "wire":
                    ports.append(n)
                k += 1
                if toks[k] == ";":
                    break
                k += 1            # ','
            k += 1
        elif t == "assign":
            side = []
            k += 1
            for _ in range(2):
                n = name(toks[k])
                k += 1
                if toks[k] == "[":
                    if toks[k + 2] != "]":
                        sys.exit(f"chip_lvs: {path}: an assign of a range; only bits are handled")
                    n = f"{n}[{toks[k + 1]}]"
                    k += 3
                side.append(n)
                if toks[k] == "=":
                    k += 1
            assert toks[k] == ";", toks[k:k + 4]
            k += 1
            joins.append(tuple(side))
        else:
            cell, inst = t, name(toks[k + 1])
            k += 2
            assert toks[k] == "(", (cell, inst, toks[k])
            k += 1
            conns = {}
            while toks[k] != ")":
                if toks[k] == ",":
                    k += 1
                    continue
                assert toks[k] == ".", toks[k:k + 5]
                pin = toks[k + 1]
                k += 3            # . pin (
                net = None
                if toks[k] != ")":
                    net = name(toks[k])
                    k += 1
                    if toks[k] == "[":
                        net = f"{net}[{toks[k + 1]}]"
                        k += 3
                assert toks[k] == ")", (inst, pin, toks[k:k + 4])
                k += 1
                conns[pin] = net
            k += 2                # ) ;
            insts.append((cell, inst, conns))
    port_bits = [b for p in ports for b in bits(p) if b not in ("VDD", "VSS")]
    return top, port_bits, insts, joins


def parse_def_components(path):
    comps = []
    text = Path(path).read_text()
    sec = text[text.index("\nCOMPONENTS"):text.index("END COMPONENTS")]
    for m in re.finditer(r"^\s*-\s+(\S+)\s+(\S+)", sec, re.M):
        comps.append((m.group(1).replace("\\", ""), m.group(2)))
    return comps


def parse_cdl_pins(path):
    """{cell: pins} and the set of cells that contain no devices."""
    pins, empty = {}, set()
    cur = None
    for line in Path(path).read_text().splitlines():
        if cur and line.startswith("+"):
            pins[cur] += line[1:].split()
            continue
        if line.upper().startswith(".SUBCKT"):
            w = line.split()
            cur = w[1]
            pins[cur] = w[2:]
            empty.add(cur)
        elif line.upper().startswith(".ENDS"):
            cur = None
        elif cur and line.strip() and not line.startswith("*"):
            empty.discard(cur)
    return pins, empty


def spice_name(n):
    return n.replace("\\", "")


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--pdk", required=True)
    ap.add_argument("--verilog", required=True, help="netlist with power pins")
    ap.add_argument("--def", dest="def_", required=True)
    ap.add_argument("--gds", required=True)
    ap.add_argument("--out", required=True)
    ap.add_argument("--threads", default="4")
    ap.add_argument("--sub", default="gf180mcu_gnd", help="name of the substrate net")
    a = ap.parse_args()
    lib = "gf180mcu_fd_sc_mcu7t5v0"
    cdl = Path(a.pdk) / f"libs.ref/{lib}/cdl/{lib}.cdl"
    out = Path(a.out).resolve()
    out.mkdir(parents=True, exist_ok=True)
    # The PDK's CDL writes its one diode cell (the antenna diode) with
    # positional area and perimeter, which KLayout's reader refuses; the
    # same values as named parameters. Nothing else is changed.
    cells = out / f"{lib}.cdl"
    cells.write_text(re.sub(r"^d(\d+) (\S+) (\S+) (\S+) (\S+) (\S+) \$m=1$",
                            r"D\1 \2 \3 \4 A=\5 P=\6", cdl.read_text(), flags=re.M))
    cdl = cells
    pins, empty = parse_cdl_pins(cdl)
    top, ports, insts, joins = parse_verilog(a.verilog)
    # Nets joined by assigns are one net, named after a port if one is among
    # them. Two ports joined so would be one net with two pins, which a
    # SPICE subcircuit cannot say: refused (the chip has none).
    rep = {}

    def find(n):
        while rep.get(n, n) != n:
            n = rep[n]
        return n
    pset = set(ports)
    for x, y in joins:
        x, y = find(x), find(y)
        if x == y:
            continue
        if x in pset and y in pset:
            sys.exit(f"chip_lvs: ports {x} and {y} are joined by an assign")
        if y in pset:
            x, y = y, x
        rep[y] = x
    insts = [(c, i, {p: (find(n) if n else n) for p, n in conns.items()})
             for c, i, conns in insts]
    logical = {i for _, i, _ in insts}
    phys = [(i, c) for i, c in parse_def_components(a.def_) if i not in logical]
    for i, c in phys:
        if set(pins[c]) - {"VDD", "VNW", "VPW", "VSS"}:
            sys.exit(f"chip_lvs: {i} ({c}) is in the DEF but not in the netlist, "
                     f"and has signal pins")
    # The deck extracts the p-substrate, the n-transistors' body, as one
    # global net of its own (named by --sub), which it does not join to VSS
    # through the well taps; so the cells' VPW pins go to that net here, and
    # it is a pin of the chip like VDD and VSS. (Naming it VSS instead makes
    # KLayout require each cell's VSS and substrate to be joined above it,
    # which it then reports as broken at some cells.)
    power = {"VDD": "VDD", "VNW": "VDD", "VSS": "VSS", "VPW": a.sub}
    lines = [f"* {top}: {a.verilog} and the physical cells of {a.def_}",
             f".INCLUDE \"{cdl}\"",
             f".SUBCKT {top} " + " ".join(spice_name(p) for p in ports) + f" VDD VSS {a.sub}"]
    nc = 0
    # Cells without devices (end caps, fillers, well taps) leave nothing in
    # the extracted netlist: they are left out of the schematic too.
    skipped = sum(1 for c, _, _ in insts if c in empty) + sum(1 for _, c in phys if c in empty)
    insts = [x for x in insts if x[0] not in empty]
    phys = [x for x in phys if x[1] not in empty]
    for cell, inst, conns in insts:
        nets = []
        for p in pins[cell]:
            n = conns.get(p)
            if n is None:
                n = power.get(p)
            if n is None:
                nc += 1
                n = f"nc_{nc}"
            nets.append(spice_name(n))
        lines.append(f"X{spice_name(inst)} " + " ".join(nets) + f" {cell}")
    for inst, cell in phys:
        lines.append(f"X{spice_name(inst)} " + " ".join(power[p] for p in pins[cell]) + f" {cell}")
    lines.append(".ENDS")
    sch = out / f"{top}.spice"
    sch.write_text("\n".join(lines) + "\n")
    print(f"chip_lvs: schematic {sch}: {len(insts)} cells of the netlist, "
          f"{len(phys)} physical cells, {len(ports)} port bits; {skipped} cells "
          f"without devices left out")

    deck = Path(a.pdk).resolve() / "libs.tech/klayout/lvs/gf180mcu.lvs"
    sws = dict(input=str(Path(a.gds).resolve()), report=str(out / "lvs.lvsdb"),
               schematic=str(sch), target_netlist=str(out / f"{top}_extracted.cir"),
               thr=a.threads, run_mode="deep", lvs_sub=a.sub, topcell=top,
               spice_net_names="true", spice_comments="false", scale="false",
               verbose="false", schematic_simplify="false", net_only="false",
               top_lvl_pins="true", combine="false", purge="false",
               purge_nets="false", metal_top="9K", metal_level="5LM",
               mim_option="B", poly_res="1k", mim_cap="2")
    cmd = ["klayout", "-b", "-r", str(deck)]
    for k, v in sws.items():
        cmd += ["-rd", f"{k}={v}"]
    log = out / "lvs.log"
    with open(log, "w") as lf:
        subprocess.run(cmd, cwd=out, stdout=lf, stderr=subprocess.STDOUT)
    extracted = out / f"{top}_extracted.cir"
    text = log.read_text()
    if not extracted.exists() or "Errors encountered during netlist extraction" in text:
        print(f"LVS: the deck could not extract the layout's netlist ({log})")
        print("\n".join(text.splitlines()[-10:]))
        sys.exit(1)
    deck_says = "match" if "Congratulations! Netlists match" in text else "do not match"
    print(f"chip_lvs: the deck extracted {extracted.name}; its own comparison: netlists {deck_says} "
          f"(expected not to: the wells, see asic/lvs_compare.py)")
    # The verdict: the same two netlists compared with the transistors'
    # bodies tied to the supplies (asic/lvs_compare.py says why).
    r = subprocess.run(["klayout", "-b", "-r", str(Path(__file__).resolve().parent.parent / "asic/lvs_compare.py"),
                        "-rd", f"layout={extracted}", "-rd", f"schematic={sch}", "-rd", f"top={top}",
                        "-rd", f"sub={a.sub}"],
                       capture_output=True, text=True)
    (out / "compare.log").write_text(r.stdout + r.stderr)
    print("\n".join(r.stdout.splitlines()[-20:]))
    if r.returncode == 0 and "netlists match" in r.stdout:
        print("LVS: netlists match")
        return
    print("LVS: netlists do not match")
    sys.exit(1)


if __name__ == "__main__":
    main()
