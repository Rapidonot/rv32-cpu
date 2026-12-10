#!/usr/bin/env python3
"""Faults injected into the chip's netlist (make chip): does the netlist
test notice them?

Each fault replaces one gate of build/chip/chip_synth.v with a gate of
another function and the same pins (an xor2 by an and2, a nand2 by a
nor2, ...), chosen by a fixed seed. For each, the gate-level simulation is
rebuilt in its own directory and the chip's tests are run (the bootloader
with sw/tiny, then sw/chipcheck); a fault is caught when either fails.
Not in the gate: several minutes per fault.

Usage: chip_faults.py [--count N] [--seed S]
"""
import argparse
import random
import re
import shutil
import subprocess
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
CHIP = ROOT / "build/chip"
P = "gf180mcu_fd_sc_mcu7t5v0__"
# Swaps between cells with the same pins.
SWAPS = [("xor2_1", "and2_1"), ("xor2_1", "or2_1"), ("and2_1", "or2_1"), ("or2_1", "xor2_1"),
         ("nand2_1", "nor2_1"), ("nor2_1", "nand2_1"), ("aoi21_1", "oai21_1"),
         ("oai21_1", "aoi21_1"), ("aoi22_1", "oai22_1"), ("nand3_1", "nor3_1")]
TESTS = [["--test", "quick"],
         ["--test", "load", "--prog", "chipcheck", "--march", "rv32imac"]]


def build(netlist, out):
    out.mkdir(parents=True, exist_ok=True)
    (out / "Vtb_board").unlink(missing_ok=True)
    subprocess.run(["verilator", "--cc", "--exe", "-O2", "-Wno-fatal", "-Wno-lint", "-Wno-style",
                    "--top-module", "tb_board", "-GFALLBACK=2", "-Mdir", str(out), "-o", "Vtb_board",
                    str(ROOT / "tb/tb_board.v"), str(ROOT / "tb/chip_shim.v"), str(netlist),
                    str(CHIP / "cells.v"), str(ROOT / "tb/sim_board.cpp")],
                   check=True, capture_output=True)
    subprocess.run(["make", "-s", "-C", str(out), "-f", "Vtb_board.mk", "-j", "2"],
                   check=True, capture_output=True)


def run_tests():
    """None if every test passes, else the first failing test's last line.
    run_board.py runs the simulator in build/sim_board_chip_gate."""
    for t in TESTS:
        r = subprocess.run([sys.executable, str(ROOT / "scripts/run_board.py"), "--sim", "gate",
                            "--fallback", "chip", "--max-cycles", "3000000", *t],
                           capture_output=True, text=True, cwd=ROOT)
        if r.returncode != 0:
            lines = (r.stdout + r.stderr).strip().splitlines()
            return f"{t[1]}: {lines[-1].strip() if lines else 'failed'}"
    return None


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--count", type=int, default=10)
    ap.add_argument("--seed", type=int, default=1)
    a = ap.parse_args()
    good = CHIP / "chip_synth.v"
    text = good.read_text()
    saved = CHIP / "chip_synth.good.v"
    shutil.copy(good, saved)
    sim = ROOT / "build/sim_board_chip_gate"
    rng = random.Random(a.seed)
    caught = 0
    try:
        for n in range(a.count):
            frm, to = SWAPS[n % len(SWAPS)]
            sites = [m.start() for m in re.finditer(rf"^\s*{P}{frm} ", text, re.M)]
            at = rng.choice(sites)
            k = text.index(P + frm, at)
            inst = text[k:].split("(", 1)[0].split()[1]
            good.write_text(text[:k] + P + to + text[k + len(P + frm):])
            build(good, sim)
            why = run_tests()
            caught += why is not None
            print(f"fault {n + 1}: {inst} {frm} -> {to}: " + (f"caught ({why})" if why else "NOT caught"),
                  flush=True)
    finally:
        shutil.copy(saved, good)
        build(good, sim)
    print(f"chip_faults: {caught} of {a.count} caught")


if __name__ == "__main__":
    main()
