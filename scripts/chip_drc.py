#!/usr/bin/env python3
"""Design-rule check of the chip's GDS with the GF180MCU KLayout rule deck
from the PDK (make chip-layout, docs/CHIP.md).

Does what the PDK's own driver (libs.tech/klayout/drc/run_drc.py) does for
`--variant=C --run_mode=deep` (gf180mcuC: 5 metal layers, 9 kA top metal,
MIM option B): joins main.drc, every rule table but antenna and density, and
tail.drc into one deck and runs it in KLayout. Their driver needs Python
packages that are not installed here (docopt); the deck is the same.
Antenna rules are checked by OpenROAD (check_antennas); density rules need
metal fill, which this flow does not add (docs/CHIP.md says so).

Writes <out>/drc.lyrdb and prints the number of violations per rule; the
exit status is 0 whatever the count (the report states it), 2 if KLayout
failed.
"""
import argparse
import subprocess
import sys
import xml.etree.ElementTree as ET
from collections import Counter
from pathlib import Path


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--pdk", required=True)
    ap.add_argument("--gds", required=True)
    ap.add_argument("--top", default="chip_top")
    ap.add_argument("--out", required=True)
    ap.add_argument("--threads", default="4")
    ap.add_argument("--no-connectivity", action="store_true",
                    help="leave out the rules that need the layout's connectivity (as the "
                         "PDK driver's --no_connectivity); on the whole chip they are much slower")
    ap.add_argument("--deck", choices=("main", "antenna", "density"), default="main",
                    help="antenna or density: the PDK's separate antenna or density deck "
                         "(its driver's --antenna_only and --density_only) instead of the rule tables")
    a = ap.parse_args()
    decks = Path(a.pdk) / "libs.tech/klayout/drc/rule_decks"
    out = Path(a.out).resolve()
    out.mkdir(parents=True, exist_ok=True)
    skip = ("antenna", "density", "main", "layers_def", "tail")
    tables = sorted(p.name for p in decks.glob("*.drc") if not any(s in p.name for s in skip))
    deck = out / "main.drc"
    (out / "layers_def.drc").write_bytes((decks / "layers_def.drc").read_bytes())
    if a.deck != "main":
        # A deck of its own, run as the PDK's driver runs it (run_check).
        tables = [f"{a.deck}.drc"]
        deck = out / f"{a.deck}.drc"
        deck.write_bytes((decks / f"{a.deck}.drc").read_bytes())
    else:
        with open(deck, "wb") as f:
            for t in ["main.drc"] + tables + ["tail.drc"]:
                f.write((decks / t).read_bytes())
    report = out / ("drc.lyrdb" if a.deck == "main" else f"drc_{a.deck}.lyrdb")
    sws = dict(thr=a.threads, run_mode="deep", metal_top="9K", mim_option="B",
               metal_level="5LM", verbose="false", feol="true", beol="true",
               offgrid="true", conn_drc="false" if a.no_connectivity else "true",
               density="true" if a.deck == "density" else "false", split_deep="false",
               slow_via="false", topcell=a.top, input=str(Path(a.gds).resolve()),
               report=str(report), table_name="main")
    cmd = ["klayout", "-b", "-r", str(deck)]
    for k, v in sws.items():
        cmd += ["-rd", f"{k}={v}"]
    log = out / ("drc.log" if a.deck == "main" else f"drc_{a.deck}.log")
    with open(log, "w") as lf:
        r = subprocess.run(cmd, cwd=out, stdout=lf, stderr=subprocess.STDOUT)
    if r.returncode != 0 or not report.exists():
        print(f"chip_drc: KLayout failed (exit {r.returncode}), see {log}")
        sys.exit(2)
    root = ET.parse(report).getroot()
    count = Counter(item.findtext("category").strip("'") for item in root.iter("item"))
    total = sum(count.values())
    lines = [f"DRC (KLayout, GF180MCU {'deck' if a.deck == 'main' else a.deck + ' deck'}, variant C): "
             f"{total} violations, {len(tables)} rule tables"
             + (", without the connectivity rules" if a.no_connectivity else "")]
    for rule, n in sorted(count.items(), key=lambda x: -x[1]):
        lines.append(f"  {rule}: {n}")
    (out / f"drc_summary{'' if a.deck == 'main' else '_' + a.deck}.txt").write_text("\n".join(lines) + "\n")
    print("\n".join(lines[:30]))


if __name__ == "__main__":
    main()
