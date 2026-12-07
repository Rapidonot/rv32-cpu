#!/usr/bin/env python3
"""Run the directed tests in tests/directed/ on the RTL and the reference model.

Usage: scripts/run_directed.py [--sim verilator|iverilog] [--stall SEED] [--only SUBSTR] [-v]

Each tests/directed/*.S starts with "// EXPECT: <KIND>" where KIND is the
first word of the RESULT line the run must end with (PASS, FAIL, TRAP,
BUSERR). A second line "// REQUIRES: RVC=0" or "// REQUIRES: RVC=1" marks a
test of behaviour that only exists without, or only with, the C extension
(for example: a jump to an address that is 2 mod 4 traps without C and is
legal with it). Such a test runs only on the matching build: the default one
has C, `make norvc` runs everything on a core built with RVC=0. Likewise
"// REQUIRES: SMODE=0" (machine mode only: mstatus.MPP reads 3, satp does
not exist, SRET is illegal) and "// REQUIRES: SMODE=1" (supervisor and user
modes, paging; `make smode`). Tests are
assembled with -DRVC=<0|1> -DSMODE=<0|1> so that one test can state both expectations. A test passes when the RTL produces that kind AND its RESULT line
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
                        "-nostdlib", "-nostartfiles", f"-DRVC={isa.RVC}", f"-DSMODE={isa.SMODE}",
                        f"-I{SRC}", f"-T{isa.LINK}",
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

    npass, total, other, why = 0, 0, 0, {}
    for src in sorted(SRC.glob("*.S")):
        if a.only not in src.stem:
            continue
        head = src.read_text().splitlines()[:3]
        first = head[0]
        # "// REQUIRES: RVC=<0|1>" and "// REQUIRES: SMODE=<0|1>", on the
        # lines after the first: the test is for such a core only.
        have = {"RVC": isa.RVC, "SMODE": isa.SMODE}
        needs = [l[len("// REQUIRES: "):].split("=") for l in head[1:] if l.startswith("// REQUIRES: ")]
        wrong = [f"{k.strip()}={int(v)}" for k, v in needs if have[k.strip()] != int(v)]
        if wrong:
            other += 1
            why[wrong[0]] = why.get(wrong[0], 0) + 1
            continue
        total += 1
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
    stalls += "" if isa.RVC else ", core without C"
    stalls += ", core with S and U modes" if isa.SMODE else ""
    names = {"RVC=0": "without C", "RVC=1": "with C", "SMODE=0": "without S and U modes",
             "SMODE=1": "with S and U modes"}
    skipped = " (" + ", ".join(f"{n} more are for a core {names[k]}" for k, n in sorted(why.items())) + ")" if other else ""
    print(f"Directed tests ({a.sim} vs ref{stalls}): {npass} of {total} passed{skipped}")
    if total == 0:
        sys.exit("error: no tests selected")
    sys.exit(0 if npass == total else 1)


if __name__ == "__main__":
    main()
