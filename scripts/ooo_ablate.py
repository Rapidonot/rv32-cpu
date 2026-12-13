#!/usr/bin/env python3
"""What each technique of the out-of-order core is worth on the core as it
stands: the benchmarks with one technique switched off at a time, at every
memory of the owner's ruling (roadmap X4; docs/OOO.md, "Each technique
taken out of the finished core").

Usage: scripts/ooo_ablate.py [-j N] [--only REGEX] [--mem REGEX] [--table]

For every configuration below and every memory, the SoC is built with the
out-of-order core and the configuration's switches (`make OOO=1
VEXTRA=... sim-soc`) and scripts/bench.py runs on it; bench.py verifies
every program's output, so a configuration that computes something wrong
is reported as FAILED, not measured. The cycle counts are appended to
docs/ooo_ablation.txt, one line a figure:

    <hash> <configuration> <memory> <benchmark> <cycles>

<hash> is of everything the simulated core and the programs are built
from (rtl_ooo/, rtl/, soc/, gpu/rtl/, tb/, sw/common, sw/dhrystone,
sw/coremark, scripts/run_soc.py and ooo_csr.py; third_party/ never
changes): a line is a measurement of that tree with the switches this
script gives the configuration's name. The file also keeps the small
benchmarks' cycles as bench.py printed them; the table does not use them.
A run measures only what the file does not have for the present hash, so
the work can be spread over several runs and stopped at any moment;
lines of another hash are ignored (and removed by --prune). --table
prints the README's table from the file and says what is missing.

Hours of simulation: not in `make check`. `make ooo-ablate`.
"""
import argparse
import concurrent.futures
import hashlib
import re
import shutil
import subprocess
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
RESULTS = ROOT / "docs/ooo_ablation.txt"

# (name, switches, what is taken out). The first is the core as built.
CONFIGS = [
    ("full", "", "the core as it stands"),
    ("no-tage", "-DOOO_BP_TAGE=0", "TAGE (a table of two-bit counters is left)"),
    ("no-ras", "-DOOO_BP_RAS=0", "the return stack"),
    ("no-ind", "-DOOO_BP_IND=0", "the indirect target predictor"),
    ("no-btb", "-DOOO_BTB=0", "the branch target buffer"),
    ("no-pastnt", "-DOOO_PAST_NT=0", "the group going on behind a branch predicted not taken"),
    ("rename2", "-DOOO_DISPATCH_W=2 -DOOO_RETIRE_W=2", "two renamed and retired a cycle, not four"),
    ("rename1", "-DOOO_DISPATCH_W=1 -DOOO_RETIRE_W=1", "one renamed and retired a cycle, not four"),
    ("alu1", "-DOOO_MORE_ALUS=0", "the second and third ALU"),
    ("no-icpipe", "-DOOO_IC_PIPE=0", "the fetch unit asking for a line's words one behind the other"),
    ("mul-iter", "-DOOO_MULP=0", "the multiplier's pipeline (the iterative multiplier, one at a time)"),
    ("no-dcache", "-DOOO_DCACHE=0 -DOOO_SB=0 -DOOO_ST2=0 -DOOO_LD2=0", "the data cache, and with it the store buffer, the second store and the second load"),
    ("no-sb", "-DOOO_SB=0 -DOOO_ST2=0", "the store buffer, and with it the second store a cycle"),
    ("no-st2", "-DOOO_ST2=0", "the second store a cycle"),
    ("no-refill", "-DOOO_DC_REFILL=0", "the refill of whole lines (a load brings its own word)"),
    ("fills1", "-DOOO_DC_FILLS=1", "more than one line on its way at a time"),
    ("no-stfill", "-DOOO_DC_STFILL=0", "a store's word fetched when its address is known"),
    ("no-pf", "-DOOO_DC_PF=0", "the stride prefetcher"),
    ("no-mdp", "-DOOO_MDP=0", "loads going ahead of stores whose address is not known"),
    ("no-ld2", "-DOOO_LD2=0", "the second load a cycle"),
    ("small-window", "-DOOO_ROB_BITS=5 -DOOO_PREG_BITS=6 -DOOO_IQ_SIZE=16",
     "the larger window (a reorder buffer of 32, 64 physical registers, an issue queue of 16)"),
]

# (name, switches, heading). OOO_MEM_LAT is the cycles added to an answer
# that the SoC's memory gives in the next cycle.
MEMS = [
    ("m0", "-DOOO_MEM_LAT=0", "next cycle"),
    ("m3", "-DOOO_MEM_LAT=3", "after 4"),
    ("m9", "-DOOO_MEM_LAT=9", "after 10"),
    ("m29", "-DOOO_MEM_LAT=29", "after 30"),
    ("m29l2", "-DOOO_MEM_LAT=29 -DOOO_L2=1", "after 30, second level after 4"),
]

DHRY_RUNS = 500
SHOWN = ("dhrystone", "coremark")


def rtl_hash():
    h = hashlib.sha256()
    files = []
    # (Of sw/, what the two programs of the table are built from; a new
    # benchmark beside them does not make the figures stale.)
    for d in ("rtl_ooo", "rtl", "soc", "gpu/rtl", "tb", "sw/common", "sw/dhrystone", "sw/coremark"):
        files += [p for p in (ROOT / d).rglob("*") if p.is_file()]
    files += [ROOT / "scripts/ooo_csr.py", ROOT / "scripts/run_soc.py"]
    for p in sorted(files):
        h.update(str(p.relative_to(ROOT)).encode())
        h.update(p.read_bytes())
    return h.hexdigest()[:12]


def load(hash_):
    got = {}
    if RESULTS.exists():
        for line in RESULTS.read_text().splitlines():
            f = line.split("#", 1)[0].split()
            if len(f) == 5 and f[0] == hash_:
                got[(f[1], f[2], f[3])] = f[4]
    return got


def measure(cfg, mem, hash_):
    name = f"{cfg[0]}_{mem[0]}"
    build = f"build/ooo/ablate/{name}"
    vextra = f"{cfg[1]} {mem[1]}".strip()
    r = subprocess.run(["make", "--no-print-directory", "OOO=1", f"BUILD={build}", f"VEXTRA={vextra}", "sim-soc"],
                       cwd=ROOT, capture_output=True, text=True)
    if r.returncode != 0:
        return name, None, "the build failed:\n" + (r.stdout + r.stderr)[-2000:]
    r = subprocess.run([sys.executable, "scripts/bench.py", "--measure", "--sim-dir", f"{build}/sim_soc",
                        "--label", name], cwd=ROOT, capture_output=True, text=True)
    lines = []
    for m in re.finditer(r"^MEASURED\s+(\S+) (\d+)$", r.stdout, re.M):
        lines.append(f"{hash_} {cfg[0]} {mem[0]} {m.group(1)} {m.group(2)}")
    failed = [l for l in r.stdout.splitlines() if "FAILED" in l]
    if r.returncode != 0 and not failed:
        failed = [(r.stdout + r.stderr)[-2000:]]
    for l in failed:
        # A program whose output was wrong on this configuration: recorded,
        # so that it is not tried again and the table can say so.
        b = l.strip().split()[0].lower()
        lines.append(f"{hash_} {cfg[0]} {mem[0]} {b} FAILED")
    shutil.rmtree(ROOT / build, ignore_errors=True)
    return name, lines, "\n".join(failed)


def table(hash_):
    got = load(hash_)
    missing = 0

    def cell(c, m, b):
        nonlocal missing
        v = got.get((c, m, b))
        if v is None:
            missing += 1
            return "not measured"
        if v == "FAILED":
            return "wrong output"
        base = got.get(("full", m, b))
        n = int(v)
        s = f"{n / DHRY_RUNS:.1f}" if b == "dhrystone" else f"{n / 100:,.0f}"
        if c != "full" and base not in (None, "FAILED"):
            s += f" ({100.0 * (n - int(base)) / int(base):+.1f}%)"
        return s

    print(f"<!-- scripts/ooo_ablate.py --table, RTL {hash_} -->")
    for b, title in (("dhrystone", "Dhrystone, cycles a run"), ("coremark", "CoreMark, cycles an iteration")):
        print(f"\n**{title}**, memory answering:\n")
        print("| without | " + " | ".join(m[2] for m in MEMS) + " |")
        print("|---|" + "---|" * len(MEMS))
        for c in CONFIGS:
            what = "**nothing: " + c[2] + "**" if c[0] == "full" else c[2] + f" (`{c[1]}`)"
            print(f"| {what} | " + " | ".join(cell(c[0], m[0], b) for m in MEMS) + " |")
    print(f"\n{missing} figures of {2 * len(CONFIGS) * len(MEMS)} not measured", file=sys.stderr)
    return missing


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("-j", "--jobs", type=int, default=1, help="configurations measured at a time (each build uses four processes)")
    ap.add_argument("--only", default=".", metavar="REGEX", help="only configurations whose name matches")
    ap.add_argument("--mem", default=".", metavar="REGEX", help="only memories whose name matches (m0 m3 m9 m29 m29l2)")
    ap.add_argument("--table", action="store_true", help="print the table from docs/ooo_ablation.txt; exit 1 if figures are missing")
    ap.add_argument("--prune", action="store_true", help="drop the lines of other RTL from docs/ooo_ablation.txt")
    a = ap.parse_args()
    hash_ = rtl_hash()
    if a.prune and RESULTS.exists():
        keep = [l for l in RESULTS.read_text().splitlines() if l.startswith("#") or l.split()[:1] == [hash_]]
        RESULTS.write_text("\n".join(keep) + "\n")
    if a.table:
        sys.exit(1 if table(hash_) else 0)
    got = load(hash_)
    # The memories outermost and the core as built first: the first
    # figures to arrive are the ones every other is compared with.
    todo = [(c, m) for m in MEMS for c in CONFIGS
            if re.search(a.only, c[0]) and re.search(a.mem, m[0])
            and not all((c[0], m[0], b) in got for b in SHOWN)]
    print(f"RTL {hash_}: {len(todo)} builds to measure", flush=True)
    if not RESULTS.exists():
        RESULTS.write_text("# scripts/ooo_ablate.py: <hash of the RTL> <configuration> <memory> <benchmark> <cycles>\n")
    bad = 0
    with concurrent.futures.ThreadPoolExecutor(max_workers=a.jobs) as ex:
        for name, lines, problem in ex.map(lambda cm: measure(cm[0], cm[1], hash_), todo):
            if lines is None:
                bad += 1
                print(f"{name}: {problem}", flush=True)
                continue
            with RESULTS.open("a") as f:
                f.write("\n".join(lines) + "\n")
            if problem:
                bad += 1
            print(f"{name}: {len(lines)} figures" + (f"; {problem}" if problem else ""), flush=True)
    sys.exit(1 if bad else 0)


if __name__ == "__main__":
    main()
