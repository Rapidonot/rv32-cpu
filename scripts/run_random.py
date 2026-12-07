#!/usr/bin/env python3
"""Differential test: random programs on the RTL against the reference model.

Usage: scripts/run_random.py [--sim verilator|iverilog] [--seeds A:B] [--stall SEED]
                             [--irq SEED] [--size N] [-v]

The testbench's interrupt generator is on (--irq, default 1; each program
uses SEED + its own seed; 0 turns it off), so software, timer and external
interrupts arrive at random times. The reference model takes them where the
RTL did and checks that each one was legal (ref/rv32_ref.c).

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
import gen_random_s  # noqa: E402
import run_isa_tests as isa  # noqa: E402

OUT = isa.BUILD / "random"
OUT_S = isa.BUILD / "random_s"      # the programs of gen_random_s.py (--paging)


def build(prefix, seed, size, paging=False):
    out = OUT_S if paging else OUT
    src, elf = out / f"seed{seed}.S", out / f"seed{seed}.elf"
    binf, hexf = out / f"seed{seed}.bin", out / f"seed{seed}.hex"
    src.write_text(gen_random_s.generate(seed, size) if paging else gen_random.generate(seed, size, rvc=isa.RVC, smode=isa.SMODE))
    cmd = [prefix + "gcc", "-march=rv32imac_zicsr_zifencei" if isa.RVC else "-march=rv32ima_zicsr_zifencei", "-mabi=ilp32", "-static", "-nostdlib",
           "-nostartfiles", f"-T{isa.LINK}", str(src), "-o", str(elf)]
    if paging:
        cmd.insert(3, "-mno-relax")     # see gen_random_s.py: tables at fixed offsets
    r = subprocess.run(cmd, capture_output=True, text=True)
    if r.returncode != 0:
        # Older toolchains do not know the Zicsr name; CSR instructions are in rv32i there.
        cmd[1] = "-march=rv32imac" if isa.RVC else "-march=rv32ima"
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
    if paging:
        if int(tohost, 16) != 0x80008000:
            return None, None, f"BUILD_ERROR tohost at {tohost}: the image is not laid out as generated"
        for h in ("m_handler", "s_handler"):
            at = next(l.split()[0] for l in nm.stdout.splitlines() if l.endswith(" " + h))
            if int(at, 16) & 3:
                return None, None, f"BUILD_ERROR {h} at {at} is not a multiple of four"
        return hexf, tohost[-8:], None
    # The generator's PMP regions assume the data region starts on a 4 KiB
    # boundary (see gen_random.py, pmp_lock).
    rnd_data = next(l.split()[0] for l in nm.stdout.splitlines() if l.endswith(" rnd_data"))
    if int(rnd_data, 16) & 0xfff:
        return None, None, f"BUILD_ERROR rnd_data at {rnd_data} is not 4 KiB aligned"
    return hexf, tohost[-8:], None


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--sim", default="verilator", choices=["verilator", "iverilog"])
    ap.add_argument("--seeds", default="0:200", help="half-open range A:B (default 0:200)")
    ap.add_argument("--size", type=int, default=None,
                    help="blocks per program (default 400, or 250 with --paging)")
    ap.add_argument("--paging", action="store_true",
                    help="the programs of scripts/gen_random_s.py: machine, supervisor and user "
                         "mode under Sv32 paging. Needs a core with SUPERVISOR=1 (SMODE=1)")
    ap.add_argument("--stall", type=int, default=0, metavar="SEED",
                    help="non-zero: random bus wait states; each program uses SEED + its own seed")
    ap.add_argument("--irq", type=int, default=1, metavar="SEED",
                    help="random interrupt requests; each program uses SEED + its own seed (0: none)")
    ap.add_argument("--max-cycles", type=int, default=2_000_000)
    ap.add_argument("-v", "--verbose", action="store_true")
    a = ap.parse_args()
    lo, hi = (int(v) for v in a.seeds.split(":"))
    prefix = isa.find_prefix()
    if a.paging and not (isa.SMODE and isa.RVC):
        sys.exit("error: --paging needs SMODE=1 (a core with SUPERVISOR=1) and the C extension")
    if a.size is None:
        a.size = 250 if a.paging else 400
    (OUT_S if a.paging else OUT).mkdir(parents=True, exist_ok=True)
    causes = {}

    def one(seed):
        hexf, tohost, err = build(prefix, seed, a.size, a.paging)
        if err:
            return seed, err, 0, 0
        res, diff = isa.run_diff(a.sim, hexf, tohost, a.max_cycles, a.stall + seed if a.stall else 0,
                                 a.irq + seed if a.irq else 0)
        if diff:
            return seed, "TRACE_MISMATCH " + diff, 0, 0
        tag = f"{a.sim}-stall" if a.stall else a.sim
        insns = irqs = 0
        for line in open(str(hexf)[:-4] + f".{tag}.trace"):
            insns += 1
            f = line.split()
            irqs += f[10] == "1" and f[11][0] in "89abcdef"     # trap with mcause bit 31
            if f[10] == "1":
                causes[f[11]] = causes.get(f[11], 0) + 1
        if not res.startswith("PASS"):
            return seed, "NOT_PASS " + res, insns, irqs
        return seed, "OK", insns, irqs

    with cf.ThreadPoolExecutor(max_workers=os.cpu_count() or 4) as ex:
        results = list(ex.map(one, range(lo, hi)))

    bad = [(s, r) for s, r, _, _ in results if r != "OK"]
    total = sum(n for _, _, n, _ in results)
    irqs = sum(i for _, _, _, i in results)
    for s, r, n, i in results:
        if a.verbose and r == "OK":
            print(f"  OK   seed {s}: {n} instructions, {i} interrupts")
    for s, r in bad:
        print(f"  FAIL seed {s}: {r}")
    stalls = ", random bus stalls" if a.stall else ""
    stalls += "" if isa.RVC else ", core without C"
    stalls += ", core with S and U modes" if isa.SMODE else ""
    what = "Random paging difftest" if a.paging else "Random difftest"
    print(f"{what} ({a.sim} vs ref{stalls}): {len(results) - len(bad)} of {len(results)} seeds "
          f"match, {total} instructions compared, {irqs} interrupts taken")
    if a.paging:
        # What the programs ran into, so that a generator that stopped
        # producing page faults (say) does not go unnoticed.
        names = {"0000000c": "fetch page faults", "0000000d": "load page faults", "0000000f": "store page faults",
                 "00000001": "fetch access faults", "00000005": "load access faults",
                 "00000007": "store access faults", "00000002": "illegal instructions",
                 "00000008": "ECALLs from U", "00000009": "from S", "0000000b": "from M",
                 "80000001": "supervisor software interrupts"}
        print("  traps: " + ", ".join(f"{causes.get(c, 0)} {n}" for c, n in names.items()))
        missing = [n for c, n in names.items() if not causes.get(c) and not bad and hi - lo >= 50]
        if missing:
            sys.exit("error: none of these happened in any program: " + ", ".join(missing))
    if not results:
        sys.exit("error: empty seed range")
    if a.irq and not bad and irqs == 0:
        sys.exit("error: the interrupt generator is on but no interrupt was taken")
    sys.exit(1 if bad else 0)


if __name__ == "__main__":
    main()
