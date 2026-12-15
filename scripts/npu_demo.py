#!/usr/bin/env python3
"""The neural engine's demo on the RTL (sw/npudemo on npu/npu_soc.v).

Usage: scripts/npu_demo.py [--sim verilator|iverilog|both] [--rtl DIR]
       scripts/npu_demo.py --on soc [--sim verilator|iverilog]
       scripts/npu_demo.py --on ref

Builds sw/npudemo for the pipeline core, runs it on the core with the
engine beside it, and compares what it prints with sw/npudemo/expected.txt
(written by scripts/npu_train.py from its own integer network): the same
digits read, the same outputs (their checksum), the processor's and the
engine's outputs equal. The lines with cycle counts are not compared; they
are printed, and the speed-up must be above 1.

--rtl takes the core from another directory (a mutant's copy).

--on soc runs the same program on the simulation SoC (soc/rv32_soc.v with
SOC_NPU, tb/tb_soc.v; `make sim-soc sim-soc-iverilog` builds it, and with
BUILD and OOO as the Makefile passes them it is the out-of-order core's),
--on ref on the reference model's SoC, whose engine is ref/rv32_ref.c's
(roadmap X14). Judged the same way.
"""
import argparse
import re
import subprocess
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import run_isa_tests as isa  # noqa: E402
import run_soc    # noqa: E402

ROOT = isa.ROOT
BUILD = ROOT / "build" / "npu" / "soc"
RAM_WORDS = 32768


def sh(cmd, **kw):
    return subprocess.run(cmd, cwd=ROOT, text=True, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, **kw)


def build_sim(sim, rtl_dir, npu_v, out):
    out.mkdir(parents=True, exist_ok=True)
    srcs = sorted(str(p) for p in Path(rtl_dir).glob("*.v")) + \
        [str(ROOT / "soc/soc_ram.v"), str(ROOT / "soc/soc_uart.v"), str(npu_v), str(ROOT / "npu/npu_soc.v"),
         str(ROOT / "npu/tb_npu_soc.v")]
    if sim == "iverilog":
        r = sh(["iverilog", "-g2005", "-s", "tb_npu_soc_iverilog", "-o", str(out / "tb.vvp"),
                str(ROOT / "npu/tb_npu_soc_iverilog.v")] + srcs)
        return (["vvp", "-n", str(out / "tb.vvp")], None) if r.returncode == 0 else (None, r.stdout)
    d = out / "obj"
    r = sh(["verilator", "--cc", "--exe", "-O2", "-Wall", "-Wno-fatal", "--top-module", "tb_npu_soc",
            "-Mdir", str(d), "-o", "Vtb_npu_soc"] + srcs + [str(ROOT / "npu/sim_npu_soc.cpp")])
    if r.returncode == 0:
        r = sh(["make", "-s", "-C", str(d), "-f", "Vtb_npu_soc.mk", "-j", "4"])
    return ([str(d / "Vtb_npu_soc")], None) if r.returncode == 0 else (None, r.stdout)


def run(sim_cmd, hexf):
    r = sh(sim_cmd + [f"+hex={hexf}"], timeout=3600)
    return r.stdout


def judge(out):
    """(ok, message, figures)."""
    if "RESULT EXIT" not in out:
        return False, "no exit: " + out[-400:], None
    text = out[:out.index("RESULT EXIT")]
    lines = [l for l in text.splitlines() if not l.startswith(("cycles:", "speed-up:"))]
    want = (ROOT / "sw/npudemo/expected.txt").read_text().splitlines() + ["[exit 0]"]
    if lines != want:
        diff = next((f"'{a}' where '{b}' was expected" for a, b in zip(lines, want) if a != b),
                    f"{len(lines)} lines where {len(want)} were expected")
        return False, diff, None
    m = re.search(r"cycles: cpu (\d+), engine (\d+) \(loading the weights (\d+) more; the engine busy (\d+)\)", text)
    s = re.search(r"speed-up: (\d+)\.(\d+)", text)
    if not m or not s:
        return False, "no cycle counts", None
    cpu, npu, load, busy = map(int, m.groups())
    if cpu <= npu:
        return False, f"the engine is not faster ({cpu} against {npu} cycles)", None
    return True, "", (cpu, npu, load, busy, s[0])


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--sim", default="verilator", choices=["verilator", "iverilog", "both"])
    ap.add_argument("--rtl", default=str(ROOT / "rtl"))
    ap.add_argument("--npu", default=str(ROOT / "npu/npu.v"))
    ap.add_argument("--on", default="npu_soc", choices=["npu_soc", "soc", "ref"])
    a = ap.parse_args()
    r = sh([sys.executable, "scripts/npu_train.py", "--check"])
    if r.returncode:
        print(r.stdout)
        return 1
    if a.on != "npu_soc":
        hexf, size = run_soc.build(isa.find_prefix(), "npudemo", "rv32imac")
        if a.on == "ref":
            what = "reference model"
            cmd = [str(isa.BUILD / "ref/rv32_ref"), "+soc=1", f"+ram={run_soc.RAM_BYTES}"]
        elif a.sim == "iverilog":
            what, cmd = "SoC, iverilog", ["vvp", "-n", str(isa.BUILD / "sim_soc_iverilog/tb.vvp")]
        else:
            what, cmd = "SoC, verilator", [str(isa.BUILD / "sim_soc/Vtb_soc")]
        out = sh(cmd + [f"+hex={hexf}", "+max_cycles=20000000"], timeout=3600).stdout
        ok, msg, fig = judge(out)
        if not ok:
            print(f"npudemo ({what}): FAIL: {msg}")
            return 1
        cpu, npu, load, busy, speed = fig
        right = re.search(r"right: (\d+ of \d+)", out)[1]
        print(f"npudemo ({what}): PASS ({size} bytes): digits read right: {right}; cpu {cpu} "
              f"{'instructions' if a.on == 'ref' else 'cycles'}, engine {npu} (+{load} to load the weights; "
              f"engine busy {busy}); {speed}")
        return 0
    hexf, size = run_soc.build(isa.find_prefix(), "npudemo", "rv32imac", RAM_WORDS * 4)
    sims = ["verilator", "iverilog"] if a.sim == "both" else [a.sim]
    bad = 0
    for sim in sims:
        other = Path(a.npu).resolve() != ROOT / "npu/npu.v" or Path(a.rtl).resolve() != ROOT / "rtl"
        cmd, err = build_sim(sim, a.rtl, a.npu, BUILD / (sim + ("-other" if other else "")))
        if cmd is None:
            print(f"npudemo ({sim}): does not build:\n{err}")
            return 1
        out = run(cmd, hexf)
        ok, msg, fig = judge(out)
        if not ok:
            print(f"npudemo ({sim}): FAIL: {msg}")
            bad += 1
            continue
        cpu, npu, load, busy, speed = fig
        right = re.search(r"right: (\d+ of \d+)", out)[1]
        print(f"npudemo ({sim}): PASS ({size} bytes): digits read right: {right}; cpu {cpu} cycles, engine {npu} "
              f"(+{load} to load the weights; engine busy {busy}); {speed}")
    return 1 if bad else 0


if __name__ == "__main__":
    sys.exit(main())
