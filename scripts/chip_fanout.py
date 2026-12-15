#!/usr/bin/env python3
"""The fan-out violations of a routed layout, sorted by cause (roadmap X7,
docs/CHIP.md, "Load and fan-out").

    chip_fanout.py [DIR]        (default build/chip3_layout)

OpenSTA's max-fanout check (drv.rpt, report_check_types -max_fanout) counts
every input pin on a net. The antenna diodes (gf180mcu_fd_sc_mcu7t5v0__antenna,
put on nets by repair_antennas and the antenna rounds) are input pins with
no logic behind them; their load is counted by the capacitance and slew
checks, which run beside this one. So each violation in drv.rpt is put in
one of three kinds, from the routed netlist (chip_layout.v):

  clock tree    the driver is a clock-tree buffer (clkbuf_*_c_clk)
  diodes only   without the antenna diodes the net has 10 loads or fewer
  logic         over 10 loads that are not antenna diodes

and the three counts are printed. Exits 1 if there is any of the third kind.
"""
import re
import sys
from pathlib import Path

LIMIT = 10


def main():
    d = Path(sys.argv[1] if len(sys.argv) > 1 else Path(__file__).resolve().parent.parent / "build/chip3_layout")
    rpt = (d / "drv.rpt").read_text()
    v = (d / "chip_layout.v").read_text()
    netpins, drives = {}, {}
    for cell, name, body in re.findall(r"\n\s*(\S+)\s+(\\?\S+)\s+\((.*?)\);", v, flags=re.S):
        name = name.lstrip("\\")
        for pin, net in re.findall(r"\.(\w+)\(([^()]*)\)", body):
            net = net.strip()
            if net:
                netpins.setdefault(net, []).append((cell, name, pin))
                drives[(name, pin)] = net
    if "max fanout" not in rpt:
        print("chip_fanout: no fan-out violations in drv.rpt")
        return 0
    sec = rpt[rpt.index("max fanout"):]
    sec = sec[:sec.index("max capacitance")] if "max capacitance" in sec else sec
    kinds = {"clock tree": 0, "diodes only": 0, "logic": 0}
    worst = []
    for inst, pin, fo in re.findall(r"^(\S+)/(\w+)\s+\d+\s+(\d+)\s+(?:-?\d+\s*)?\(VIOLATED\)", sec, flags=re.M):
        net = drives.get((inst, pin))
        loads = [p for p in netpins.get(net, []) if (p[1], p[2]) != (inst, pin)]
        real = [p for p in loads if not p[0].endswith("__antenna")]
        if re.match(r"clkbuf_.*_c_clk$", inst):
            kinds["clock tree"] += 1
        elif len(real) <= LIMIT:
            kinds["diodes only"] += 1
        else:
            kinds["logic"] += 1
            worst.append((len(real), inst))
    total = sum(kinds.values())
    print(f"chip_fanout: {total} fan-out violations in {d / 'drv.rpt'}: "
          + ", ".join(f"{k} {n}" for k, n in kinds.items()))
    for n, inst in sorted(worst, reverse=True)[:10]:
        print(f"  {inst}: {n} loads that are not antenna diodes")
    return 1 if kinds["logic"] else 0


if __name__ == "__main__":
    sys.exit(main())
