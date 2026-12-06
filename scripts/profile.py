#!/usr/bin/env python3
"""Where do a program's cycles go? Profile a C program on the simulated SoC.

Usage: scripts/profile.py <name> [--march rv32im|rv32imac] [--sim-dir DIR]
                                 [--max-cycles N] [--top N]

Builds sw/<name>/ like scripts/run_soc.py, runs it on the Verilator SoC
simulator with +profile=<file> (tb/tb_soc.v writes one line per retired
instruction: pc, instruction, cycles since the previous retirement), and
prints

  * cycles and instructions by function (symbols from the ELF), and
  * the lost cycles, that is every cycle beyond one per instruction, by
    cause: the multiply/divide's own extra cycles, and otherwise what the
    *previous* instruction was (a taken branch, a JAL, a return, a load,
    ...), since a lost cycle shows up as a gap in front of the instruction
    that follows the one that caused it;
  * conditional branches by direction and outcome, which is what a
    predictor has to work with.

The whole run is profiled, start-up and printing included, so totals are
larger than the timed region the benchmarks report. The profile file is
deleted afterwards (CoreMark's is several hundred megabytes).
"""
import argparse
import bisect
import collections
import os
import subprocess
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import run_soc  # noqa: E402

isa = run_soc.isa


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("name")
    ap.add_argument("--march", default="rv32im")
    ap.add_argument("--sim-dir", default=None, help="directory holding Vtb_soc (default: build/sim_soc)")
    ap.add_argument("--max-cycles", type=int, default=100_000_000)
    ap.add_argument("--top", type=int, default=12, help="functions to list")
    a = ap.parse_args()

    prefix = isa.find_prefix()
    hexf, _ = run_soc.build(prefix, a.name, a.march)
    elf = str(hexf)[:-4] + ".elf"
    prof = str(hexf)[:-4] + ".prof"
    sim = Path(a.sim_dir) if a.sim_dir else isa.BUILD / "sim_soc"
    r = subprocess.run([str(sim / "Vtb_soc"), f"+hex={hexf}", f"+max_cycles={a.max_cycles}",
                        f"+profile={prof}"], capture_output=True)
    out = r.stdout.decode("latin-1")
    if "RESULT EXIT" not in out:
        sys.exit("error: the program did not reach exit(): " + out[-200:])

    nm = subprocess.run([prefix + "nm", "-n", elf], capture_output=True, text=True, check=True).stdout
    syms = [(int(f[0], 16), f[2]) for f in (l.split() for l in nm.splitlines())
            if len(f) == 3 and f[1] in "tT"]
    addrs = [x for x, _ in syms]

    fcyc, fcnt = collections.Counter(), collections.Counter()
    lost, after = collections.Counter(), collections.Counter()
    br = collections.Counter()
    total = n = 0
    prev = None

    def is_muldiv(w):
        return w & 3 == 3 and w & 0x7f == 0x33 and w >> 25 == 1

    for line in open(prof):
        f = line.split()
        pc, insn, c = int(f[0], 16), int(f[1], 16), int(f[2])
        i = bisect.bisect_right(addrs, pc) - 1
        fn = syms[i][1] if i >= 0 else "?"
        fcyc[fn] += c
        fcnt[fn] += 1
        total += c
        n += 1
        if prev:
            ppc, pinsn = prev
            op, full = pinsn & 0x7f, pinsn & 3 == 3
            seq = pc == ppc + (4 if full else 2)
            if not full:
                kind = "a compressed instruction, next one in sequence" if seq else "a compressed jump or branch, taken"
            elif op == 0x63:
                kind = "a conditional branch, not taken" if seq else "a conditional branch, taken"
                br[("backward" if pinsn >> 31 else "forward") + (", not taken" if seq else ", taken")] += 1
            elif op == 0x6f:
                kind = "JAL"
            elif op == 0x67:
                rd, rs1 = (pinsn >> 7) & 31, (pinsn >> 15) & 31
                kind = "a return (JALR x0, ra or t0)" if rd == 0 and rs1 in (1, 5) else "another JALR"
            elif op == 0x03:
                kind = "a load"
            else:
                kind = "anything else"
            own = min(c - 1, 33) if is_muldiv(insn) else 0
            after[kind] += 1
            lost[kind] += c - 1 - own
            lost["(multiply or divide: its own extra cycles)"] += own
        prev = (pc, insn)
    os.remove(prof)

    print(f"{a.name} ({a.march}): {n} instructions, {total} cycles, {total / n:.3f} cycles per instruction")
    print("by function:")
    for fn, c in fcyc.most_common(a.top):
        print(f"  {fn:30} {c:10} cycles {100 * c / total:5.1f}%  {fcnt[fn]:10} instructions  "
              f"{c / fcnt[fn]:.2f} cycles each")
    print(f"lost cycles: {sum(lost.values())} ({100 * sum(lost.values()) / total:.1f}% of all), by what came before:")
    for kind, c in lost.most_common():
        if c:
            times = f" ({after[kind]} times)" if after[kind] else ""
            print(f"  {c:10}  {100 * c / total:5.1f}%  after {kind}{times}" if after[kind]
                  else f"  {c:10}  {100 * c / total:5.1f}%  {kind}")
    print("conditional branches (32-bit encodings): " +
          ", ".join(f"{k} {v}" for k, v in sorted(br.items())))


if __name__ == "__main__":
    main()
