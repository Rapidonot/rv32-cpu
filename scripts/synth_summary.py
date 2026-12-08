#!/usr/bin/env python3
"""Summarise a yosys `stat` report for the Gowin target.

Usage: scripts/synth_summary.py <stat.txt> [label]

Prints one line: how many LUT cells (LUT1..LUT4), wide-mux cells
(MUX2_LUT5..8), carry cells (ALU), flip-flops, distributed-RAM cells,
block RAMs and multipliers yosys produced. These are synthesis cell counts
before place and route: nextpnr packs and may duplicate cells, so the
numbers say roughly how big the design is, not whether it fits or how fast
it runs. The real figures come from `make synth` (milestone M9).
"""
import re
import sys


def main():
    if len(sys.argv) < 2:
        sys.exit(__doc__)
    cells = {}
    for line in open(sys.argv[1]):
        m = re.match(r"\s+(\w+)\s+(\d+)\s*$", line)
        if m:
            cells[m.group(1)] = int(m.group(2))     # the last (top-level) section wins

    def total(pred):
        return sum(n for name, n in cells.items() if pred(name))

    label = sys.argv[2] + ": " if len(sys.argv) > 2 else ""
    print(f"{label}LUT cells {total(lambda n: re.fullmatch(r'LUT[1-4]', n))}"
          f" (of which LUT1 {cells.get('LUT1', 0)}),"
          f" wide-mux cells {total(lambda n: n.startswith('MUX2_LUT'))},"
          f" carry cells {cells.get('ALU', 0)},"
          f" flip-flops {total(lambda n: n.startswith('DFF'))},"
          f" RAM16 cells {total(lambda n: n.startswith('RAM16'))},"
          f" block RAMs {total(lambda n: re.fullmatch(r'(SP|SPX9|SDPB|SDPX9B|DPB|DPX9B|pROM|pROMX9)', n))},"
          f" multipliers {total(lambda n: n.startswith('MULT'))}")


if __name__ == "__main__":
    main()
