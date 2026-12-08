#!/usr/bin/env python3
"""The same scene by the GPU and by the processor alone: 'make gpu-bench'.

sw/gpubench draws four frames of a scene (a lit cube over a textured
floor, up to 84 triangles with depth), each twice: with the GPU, and with
the processor running the GPU's reference model on the same command list
and copying the picture to the screen. It runs on the RTL of the SoC the
operating system uses (tb/tb_soc.v with 4 MiB of RAM; the iterative
multiplier, as on the board) and on the reference model of the machine.

Required:
  - the program's output matches sw/gpubench/expected.txt on both (the
    cycle counts are free), which includes its own finding that the screen
    after the GPU equals the model's picture in every pixel;
  - eight pictures from the RTL's video signals, each equal to the
    reference model's framebuffer at that moment, and each frame's two
    pictures (GPU, processor) equal to each other;
  - the GPU is faster than the processor (if it were not, the README's
    row would be wrong, and so would the idea).

Prints the cycle counts of the RTL run and what they mean in frames per
second at the SoC's 27 MHz. The GPU has not been synthesized: that it
would run at 27 MHz in an FPGA is an assumption, not a result.

--docs writes docs/gpu-bench.png (the third frame, from the reference
model); with --check it must be current. --sim-dir: another build of the
RTL (for mutants).
"""
import argparse
import re
import subprocess
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import run_isa_tests as isa  # noqa: E402
import run_soc  # noqa: E402
import video  # noqa: E402
import os_gfx  # noqa: E402

OUT = isa.BUILD / "gpu_bench"
RAM = 4 << 20
FRAMES = 4
MAX_CYCLES = 200_000_000
CLOCK_HZ = 27_000_000


def run(cmd, timeout=1800):
    r = subprocess.run(cmd, capture_output=True, timeout=timeout)
    lines = r.stdout.decode("latin-1").splitlines(keepends=True)
    cut = next((i for i, l in enumerate(lines) if l.startswith("RESULT ")), len(lines))
    return (lines[cut].strip() if cut < len(lines) else "RESULT NONE"), "".join(lines[:cut])


def check_output(who, result, output):
    problems = []
    if not result.startswith("RESULT EXIT leds=00"):
        problems.append(f"{who}: did not end with exit(0): {result}")
    want = (run_soc.SW / "gpubench/expected.txt").read_text().splitlines()
    got = output.splitlines()
    n = next((i for i, (g, w) in enumerate(zip(got, want)) if not run_soc.line_matches(g, w)),
             None if len(got) == len(want) else min(len(got), len(want)))
    if n is not None:
        problems.append(f"{who}: output differs from expected.txt at line {n + 1}: "
                        f"{got[n] if n < len(got) else '<nothing>'!r}")
    return problems


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--docs", action="store_true")
    ap.add_argument("--check", action="store_true")
    ap.add_argument("--sim-dir", default=str(isa.BUILD / "os/sim_soc"))
    args = ap.parse_args()
    OUT.mkdir(parents=True, exist_ok=True)
    hexf, size = run_soc.build(isa.find_prefix(), "gpubench", ram_bytes=RAM)
    for old in list(OUT.glob("ref_*")) + list(OUT.glob("rtl_*")):
        old.unlink()

    result, out_ref = run([str(isa.BUILD / "ref/rv32_ref"), "+soc=1", f"+ram={RAM}", f"+hex={hexf}",
                           f"+frames={OUT / 'ref_'}", f"+max_cycles={MAX_CYCLES}"])
    problems = check_output("reference model", result, out_ref)
    ref = [os_gfx.read_fb(f) for f in sorted(OUT.glob("ref_[0-9][0-9][0-9][0-9].fb"))]

    result, out_rtl = run([str(Path(args.sim_dir) / "Vtb_soc"), f"+hex={hexf}", f"+frames={OUT / 'rtl_'}",
                           f"+max_cycles={MAX_CYCLES}"])
    problems += check_output("RTL", result, out_rtl)
    rtl = []
    for f in video.frames(OUT / "rtl_"):
        fr = video.Frame(f)
        problems += fr.check_timing("cea480p")
        rows, bad = fr.framebuffer("cea480p")
        problems += bad
        rtl.append(rows)
    if len(ref) != 2 * FRAMES or None in ref or len(rtl) != 2 * FRAMES:
        problems.append(f"{len(ref)} pictures from the reference model and {len(rtl)} from the RTL, "
                        f"expected {2 * FRAMES} of each")
    else:
        for n in range(2 * FRAMES):
            if rtl[n] != ref[n]:
                problems.append(f"picture {n}: the RTL's video output is not the reference model's framebuffer: "
                                + os_gfx.first_diff(rtl[n], ref[n]))
        for n in range(FRAMES):
            if rtl[2 * n] != rtl[2 * n + 1]:
                problems.append(f"frame {n}: the GPU's picture and the processor's differ: "
                                + os_gfx.first_diff(rtl[2 * n], rtl[2 * n + 1]))
        if len({os_gfx.picture_sum(p) for p in rtl}) != FRAMES:
            problems.append("the frames are not four different pictures")

    times = [tuple(map(int, m)) for m in
             re.findall(r"frame \d+ cycles: setup (\d+), gpu (\d+), cpu (\d+), cpu copy (\d+)", out_rtl)]
    if len(times) != FRAMES:
        problems.append("the RTL run did not print its four lines of cycle counts")
    elif any(setup + cpu + copy <= setup + gpu for setup, gpu, cpu, copy in times):
        problems.append("the GPU was not faster than the processor in every frame")

    if args.docs and not problems:
        tmp = OUT / "gpu-bench.png"
        video.write_png(tmp, ref[4], 3)
        doc = isa.ROOT / "docs/gpu-bench.png"
        if args.check:
            if not doc.exists() or doc.read_bytes() != tmp.read_bytes():
                problems.append("docs/gpu-bench.png is not the picture the reference model draws "
                                "(scripts/gpu_bench.py --docs writes it)")
        else:
            doc.write_bytes(tmp.read_bytes())

    if problems:
        print("GPU benchmark: FAILED")
        for p in problems:
            print("  " + p)
        sys.exit(1)
    n = len(times)
    setup, gpu, cpu, copy = (sum(t[i] for t in times) / n for i in range(4))
    words = re.search(r"frame 0: (\d+) words", out_rtl)[1]
    print(f"GPU benchmark (sw/gpubench, {size} bytes, RTL in Verilator; {(int(words) - 4) // 26} triangles reach "
          f"the screen): the program's output as expected on the RTL and on the reference model; 8 pictures from "
          f"the RTL's video output equal to the model's framebuffer, and each frame's picture by the GPU equal to "
          f"the processor's")
    print(f"  clock cycles per frame, mean of {n} frames (each frame: " +
          "; ".join(f"{s}+{g} / {s}+{c}+{k}" for s, g, c, k in times) + ")")
    print(f"    building the list (triangle setup, the processor, both ways): {setup:.0f}")
    print(f"    drawing, GPU:                                                {gpu:.0f}")
    print(f"    drawing, processor (the reference model's C) + copy to the screen: {cpu:.0f} + {copy:.0f}")
    fg, fc = CLOCK_HZ / (setup + gpu), CLOCK_HZ / (setup + cpu + copy)
    print(f"  at 27 MHz that is {fg:.1f} frames per second with the GPU and {fc:.1f} without "
          f"({(setup + cpu + copy) / (setup + gpu):.1f} times; drawing alone {(cpu + copy) / gpu:.1f} times). "
          f"With the GPU, {100 * setup / (setup + gpu):.0f}% of a frame is the processor setting up triangles.")


if __name__ == "__main__":
    main()
