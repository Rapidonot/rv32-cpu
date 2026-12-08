#!/usr/bin/env python3
"""The GPU in the SoC: 'make gpu-soc-test'.

sw/gputest draws with the GPU on the whole SoC. It runs on the reference
model (ref/rv32_ref.c with +soc=1, where the GPU is gpu/model/gpu_model.c
and draws a list at once) and on the RTL (tb/tb_soc.v, where the GPU takes
its time beside the processor, and the testbench records what a monitor
would see). Required:

  - on both, the program's UART output equals sw/gputest/expected.txt;
  - the pictures recorded from the RTL's video signals have the mode's
    timing and are, pixel for pixel, the reference model's framebuffer
    through its palette at the same moments;
  - the same with the program compiled to compressed code, and with the
    core that has supervisor mode (the SoC the operating system runs on).

Usage: scripts/gpu_soc_test.py [--png DIR] [--sim-dir DIR] [-q]
With --sim-dir, only the RTL in that directory is run and compared (for
scripts/run_mutants.py).
"""
import argparse
import subprocess
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import run_isa_tests as isa  # noqa: E402
import run_soc  # noqa: E402
import video  # noqa: E402
import os_gfx  # noqa: E402

OUT = isa.BUILD / "gpu_soc"
PICTURES = 4
MAX_CYCLES = 30_000_000


def run_ref(march):
    """(problems, pictures) of the program on the reference model."""
    hexf, _ = run_soc.build(isa.find_prefix(), "gputest", march)
    prefix = OUT / f"ref_{march}_"
    for old in OUT.glob(prefix.name + "*"):
        old.unlink()
    r = subprocess.run([str(isa.BUILD / "ref/rv32_ref"), "+soc=1", f"+ram={run_soc.RAM_BYTES}", f"+hex={hexf}",
                        f"+frames={prefix}", f"+max_cycles={MAX_CYCLES}"], capture_output=True, timeout=600)
    lines = r.stdout.decode("latin-1").splitlines(keepends=True)
    cut = next((i for i, l in enumerate(lines) if l.startswith("RESULT ")), len(lines))
    result = lines[cut].strip() if cut < len(lines) else "RESULT NONE"
    output = "".join(lines[:cut])
    problems = []
    if not result.startswith("RESULT EXIT"):
        problems.append(f"reference model: did not reach exit(): {result}")
    want = (run_soc.SW / "gputest/expected.txt").read_text()
    if output != want:
        got_l, want_l = output.splitlines(), want.splitlines()
        n = next((i for i, (g, w) in enumerate(zip(got_l, want_l)) if g != w), min(len(got_l), len(want_l)))
        problems.append(f"reference model: output differs from expected.txt at line {n + 1}: "
                        f"{got_l[n] if n < len(got_l) else '<nothing>'!r}")
    pictures = [os_gfx.read_fb(f) for f in sorted(OUT.glob(prefix.name + "[0-9][0-9][0-9][0-9].fb"))]
    if len(pictures) != PICTURES or None in pictures:
        problems.append(f"reference model: {len(pictures)} pictures, expected {PICTURES}")
    return problems, pictures


def run_rtl(march, sim_dir, label):
    """(problems, pictures, cycles) of the program on the RTL."""
    prefix = OUT / f"rtl_{label}_{march}_"
    for old in video.frames(prefix):
        old.unlink()
    result, _, _, problems = run_soc.run_program("gputest", "verilator", MAX_CYCLES, sim_dir=sim_dir, march=march,
                                                 extra_args=[f"+frames={prefix}"])
    pictures = []
    for f in video.frames(prefix):
        fr = video.Frame(f)
        problems += fr.check_timing("cea480p")
        rows, bad = fr.framebuffer("cea480p")
        problems += bad
        pictures.append(rows)
    if len(pictures) != PICTURES:
        problems.append(f"{len(pictures)} pictures recorded, expected {PICTURES}")
    cycles = result.split("cycles=")[-1].split()[0] if "cycles=" in result else "?"
    return problems, pictures, cycles


def compare(ref_pics, rtl_pics):
    problems = []
    for n, (a, b) in enumerate(zip(ref_pics, rtl_pics)):
        if a != b:
            problems.append(f"picture {n}: the RTL's video output is not the reference model's framebuffer: "
                            + os_gfx.first_diff(b, a))
    return problems


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--png")
    ap.add_argument("--sim-dir")
    args = ap.parse_args()
    OUT.mkdir(parents=True, exist_ok=True)
    runs = [("rv32im", isa.BUILD / "sim_soc", "soc"), ("rv32imac", isa.BUILD / "sim_soc", "soc"),
            ("rv32im", isa.BUILD / "os/sim_soc", "os")]
    if args.sim_dir:
        runs = [("rv32im", Path(args.sim_dir), "given")]
    failed = False
    ref = {}
    for march, sim_dir, label in runs:
        if march not in ref:
            ref[march] = run_ref(march)
            if ref[march][0]:
                failed = True
                print(f"GPU in the SoC, reference model, {march}: FAILED")
                for p in ref[march][0]:
                    print("  " + p)
        problems, pictures, cycles = run_rtl(march, sim_dir, label)
        problems += compare(ref[march][1], pictures)
        name = f"GPU in the SoC ({'SoC of the operating system' if label == 'os' else 'SoC'}, {march})"
        if problems:
            failed = True
            print(f"{name}: FAILED")
            for p in problems:
                print("  " + p)
        else:
            print(f"{name}: output as expected on the RTL and the reference model, {len(pictures)} pictures from the "
                  f"RTL's video output equal to the model's framebuffer, {cycles} clock cycles")
    if args.png and ref.get("rv32im") and None not in ref["rv32im"][1]:
        Path(args.png).mkdir(parents=True, exist_ok=True)
        for n, pic in enumerate(ref["rv32im"][1]):
            video.write_png(Path(args.png) / f"gputest-{n}.png", pic, 3)
    sys.exit(1 if failed else 0)


if __name__ == "__main__":
    main()
