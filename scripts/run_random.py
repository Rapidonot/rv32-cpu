#!/usr/bin/env python3
"""Differential test: random programs on the RTL against the reference model.

Usage: scripts/run_random.py [--sim verilator|iverilog] [--seeds A:B] [--stall SEED]
                             [--size N] [-v]

For each seed in [A, B): generate a program (scripts/gen_random.py), assemble
it, run it on the RTL simulator and on ref/rv32_ref.c with retire tracing, and
require identical traces and RESULT lines, and RESULT PASS. Exits non-zero on
any mismatch and prints the first differing instruction for each failing seed.

Reproduce one seed by hand:
    scripts/run_random.py --seeds 17:18 -v
    (files are left in build/random/seed17.*)
"""
import argparse
import concurrent.futures as cf
import os
import struct
import subprocess
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import gen_random  # noqa: E402
import run_isa_tests as isa  # noqa: E402

OUT = isa.BUILD / "random"


def build(prefix, seed, size):
    src, elf = OUT / f"seed{seed}.S", OUT / f"seed{seed}.elf"
    binf, hexf = OUT / f"seed{seed}.bin", OUT / f"seed{seed}.hex"
    src.write_text(gen_random.generate(seed, size))
    cmd = [prefix + "gcc", "-march=rv32i_zicsr", "-mabi=ilp32", "-static", "-nostdlib",
           "-nostartfiles", f"-T{isa.LINK}", str(src), "-o", str(elf)]
    r = subprocess.run(cmd, capture_output=True, text=True)
    if r.returncode != 0:
        # Older toolchains do not know the Zicsr name; CSR instructions are in rv32i there.
        cmd[1] = "-march=rv32i"
        r = subprocess.run(cmd, capture_output=True, text=True)
    if r.returncode != 0:
        return None, None, "BUILD_ERROR " + r.stderr.strip()[-300:]
    subprocess.run([prefix + "objcopy", "-O", "binary", str(elf), str(binf)], check=True)
    data = binf.read_bytes()
    data += b"\0" * (-len(data) % 4)
    with hexf.open("w") as f:
        for (w,) in struct.iter_unpack("<I", data):
            f.write(f"{w:08x}\n")
    nm = subprocess.run([prefix + "nm", str(elf)], capture_output=True, text=True, check=True)
    tohost = next(l.split()[0] for l in nm.stdout.splitlines() if l.endswith(" tohost"))
    return hexf, tohost[-8:], None


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--sim", default="verilator", choices=["verilator", "iverilog"])
    ap.add_argument("--seeds", default="0:200", help="half-open range A:B (default 0:200)")
    ap.add_argument("--size", type=int, default=400)
    ap.add_argument("--stall", type=int, default=0, metavar="SEED",
                    help="non-zero: random bus wait states; each program uses SEED + its own seed")
    ap.add_argument("--max-cycles", type=int, default=2_000_000)
    ap.add_argument("-v", "--verbose", action="store_true")
    a = ap.parse_args()
    lo, hi = (int(v) for v in a.seeds.split(":"))
    prefix = isa.find_prefix()
    OUT.mkdir(parents=True, exist_ok=True)

    def one(seed):
        hexf, tohost, err = build(prefix, seed, a.size)
        if err:
            return seed, err, 0
        res, diff = isa.run_diff(a.sim, hexf, tohost, a.max_cycles, a.stall + seed if a.stall else 0)
        if diff:
            return seed, "TRACE_MISMATCH " + diff, 0
        tag = f"{a.sim}-stall" if a.stall else a.sim
        insns = sum(1 for _ in open(str(hexf)[:-4] + f".{tag}.trace"))
        if not res.startswith("PASS"):
            return seed, "NOT_PASS " + res, insns
        return seed, "OK", insns

    with cf.ThreadPoolExecutor(max_workers=os.cpu_count() or 4) as ex:
        results = list(ex.map(one, range(lo, hi)))

    bad = [(s, r) for s, r, _ in results if r != "OK"]
    total = sum(n for _, _, n in results)
    for s, r, n in results:
        if a.verbose and r == "OK":
            print(f"  OK   seed {s}: {n} instructions")
    for s, r in bad:
        print(f"  FAIL seed {s}: {r}")
    stalls = ", random bus stalls" if a.stall else ""
    print(f"Random difftest ({a.sim} vs ref{stalls}): {len(results) - len(bad)} of {len(results)} seeds "
          f"match, {total} instructions compared")
    if not results:
        sys.exit("error: empty seed range")
    sys.exit(1 if bad else 0)


if __name__ == "__main__":
    main()
