#!/usr/bin/env python3
"""Run sw/mpsoc on the SoC with several cores and on the reference model.

Usage: scripts/run_mp_soc.py [--sim verilator|iverilog] [--harts 1,2,4]
                             [--seeds A:B] [--max-cycles N] [-v]

For each number of harts n the program is built with -DNHARTS=n and run
  - on the RTL: soc/rv32_soc.v compiled with SOC_MP=n in tb/tb_soc.v
    (build/mp/soc<n>; `make sim-mp-soc`), or for n = 1 the ordinary SoC
    (build/sim_soc), which has no SOC_MP at all: the program must be right
    on the machine every other check uses before it says anything about
    the one with several cores;
  - with --sim verilator also on the reference model as the SoC
    (+soc=1 +harts=n): the harts in turns, and with each seed of --seeds
    as a random interleaving.
Every run must reach exit() and print exactly sw/mpsoc/expected.<n>.txt,
whose text does not depend on the interleaving (sw/mpsoc/mpsoc.c says
what the program asks). Exits non-zero otherwise.
"""
import argparse
import subprocess
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import run_isa_tests as isa  # noqa: E402
import run_soc  # noqa: E402

NAME = "mpsoc"


def judge(label, stdout, expected, verbose):
    lines = stdout.decode("latin-1").splitlines(keepends=True)
    cut = next((i for i, l in enumerate(lines) if l.startswith("RESULT ")), len(lines))
    result = lines[cut].strip() if cut < len(lines) else "RESULT NONE"
    output = "".join(lines[:cut])
    if verbose:
        sys.stdout.write(output)
    if not result.startswith("RESULT EXIT"):
        return f"{label}: did not reach exit(): {result}\n{output[-400:]}", None
    if output != expected:
        return f"{label}: output differs from expected:\n--- got\n{output}--- expected\n{expected}", None
    return None, result.split("cycles=")[-1]


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--sim", default="verilator", choices=["verilator", "iverilog"])
    ap.add_argument("--harts", default="1,2,4")
    ap.add_argument("--seeds", default="0:10", help="the model's interleavings: first:end, the end not included")
    ap.add_argument("--max-cycles", type=int, default=20_000_000)
    ap.add_argument("-v", "--verbose", action="store_true")
    a = ap.parse_args()
    lo, hi = (int(x) for x in a.seeds.split(":"))
    prefix = isa.find_prefix()
    failed, runs, notes = [], 0, []
    for n in (int(x) for x in a.harts.split(",")):
        hexf, _ = run_soc.build(prefix, f"{NAME}:{n}", march="rv32ima")
        expected = (run_soc.SW / NAME / f"expected.{n}.txt").read_text()
        args = [f"+hex={hexf}", f"+max_cycles={a.max_cycles}"]
        if a.sim == "verilator":
            d = isa.BUILD / "sim_soc" if n == 1 else isa.BUILD / f"mp/soc{n}"
            cmd = [str(d / "Vtb_soc")] + args
        else:
            d = isa.BUILD / "sim_soc_iverilog" if n == 1 else isa.BUILD / f"mp/soc{n}_iverilog"
            cmd = ["vvp", "-n", str(d / "tb.vvp")] + args
        r = subprocess.run(cmd, capture_output=True, timeout=6000)
        runs += 1
        err, cycles = judge(f"{n} harts, {a.sim}", r.stdout, expected, a.verbose)
        if err:
            failed.append(err)
        else:
            notes.append(f"{n}: {cycles} cycles")
        if a.sim != "verilator":
            continue
        ref = [str(isa.BUILD / "ref/rv32_ref"), "+soc=1", f"+ram={run_soc.RAM_BYTES}", f"+harts={n}",
               f"+hex={hexf}", f"+max_cycles={a.max_cycles * 4}"]
        for extra in [[]] + ([[f"+interleave={s}"] for s in range(lo, hi)] if n > 1 else []):
            r = subprocess.run(ref + extra, capture_output=True, timeout=6000)
            runs += 1
            err, _ = judge(f"{n} harts, the model {' '.join(extra) or 'in turns'}", r.stdout, expected, False)
            if err:
                failed.append(err)
    for f in failed:
        print(f)
    print(f"mpsoc ({a.sim}{', and the model' if a.sim == 'verilator' else ''}; harts {a.harts}): "
          f"{runs} runs, {len(failed)} failed" + (f" ({'; '.join(notes)})" if notes else ""))
    sys.exit(1 if failed else 0)


if __name__ == "__main__":
    main()
