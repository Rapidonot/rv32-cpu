#!/usr/bin/env python3
"""Run the directed tests in tests/directed/ on the RTL and the reference model.

Usage: scripts/run_directed.py [--sim verilator|iverilog] [--stall SEED] [--only SUBSTR] [-v]

Each tests/directed/*.S starts with "// EXPECT: <KIND>" where KIND is the
first word of the RESULT line the run must end with (PASS, FAIL, TRAP,
BUSERR). A test passes when the RTL produces that kind AND its RESULT line
and retire trace are identical to the reference model's. These tests cover
what the ISA suite and the random programs cannot: how runs end when the
core must refuse an instruction.
"""
import argparse
import os
import struct
import subprocess
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import run_isa_tests as isa  # noqa: E402

SRC = isa.ROOT / "tests/directed"
OUT = isa.BUILD / "directed"


def build(prefix, src):
    elf, binf, hexf = (OUT / (src.stem + ext) for ext in (".elf", ".bin", ".hex"))
    r = subprocess.run([prefix + "gcc", "-march=rv32ima_zicsr_zifencei", "-mabi=ilp32", "-static",
                        "-nostdlib", "-nostartfiles", f"-I{SRC}", f"-T{isa.LINK}",
                        str(src), "-o", str(elf)], capture_output=True, text=True)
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
    ap.add_argument("--only", default="")
    ap.add_argument("--stall", type=int, default=0, metavar="SEED",
                    help="non-zero: random bus wait states with this seed")
    ap.add_argument("-v", "--verbose", action="store_true")
    a = ap.parse_args()
    prefix = isa.find_prefix()
    OUT.mkdir(parents=True, exist_ok=True)

    npass, total = 0, 0
    for src in sorted(SRC.glob("*.S")):
        if a.only not in src.stem:
            continue
        total += 1
        first = src.read_text().splitlines()[0]
        if not first.startswith("// EXPECT: "):
            print(f"  FAIL {src.stem}: first line must be '// EXPECT: <KIND>'")
            continue
        expect = first.split()[2]
        hexf, tohost, err = build(prefix, src)
        if err:
            print(f"  FAIL {src.stem}: {err}")
            continue
        res, diff = isa.run_diff(a.sim, hexf, tohost, 100000, a.stall)
        if res.split()[0] != expect:
            print(f"  FAIL {src.stem}: expected {expect}, got '{res}'")
        elif diff:
            print(f"  FAIL {src.stem}: {diff}")
        else:
            npass += 1
            if a.verbose:
                print(f"  OK   {src.stem}: {res}")
    stalls = ", random bus stalls" if a.stall else ""
    print(f"Directed tests ({a.sim} vs ref{stalls}): {npass} of {total} passed")
    if total == 0:
        sys.exit("error: no tests selected")
    sys.exit(0 if npass == total else 1)


if __name__ == "__main__":
    main()
