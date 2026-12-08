#!/usr/bin/env python3
"""The demo's cube by the GPU and by the processor: 'make gpu-demo'.

sw/gpudemo draws four of the cube pictures of the demo (sw/demo), each
three times: with the GPU from a command list; with the processor from the
same list, by a rasteriser written for the processor; and with the demo's
own code, which is compiled into the program unchanged. It runs on the RTL
of the SoC the operating system uses (tb/tb_soc.v with 4 MiB of RAM; the
iterative multiplier, as on the board) and on the reference model of the
machine.

Required:
  - the program's output matches sw/gpudemo/expected.txt on both (the
    cycle counts are free). That includes its own findings: the
    processor's picture from the list equals the GPU's in every pixel, and
    the demo's own picture differs from the GPU's in a stated number of
    pixels, all of them pixels of faces where the GPU left the background
    (the demo's rule for an edge is fatter);
  - twelve pictures from the RTL's video signals, each equal to the
    reference model's framebuffer at that moment; each frame's first two
    (GPU, processor from the list) equal to each other; the frames
    different from each other.

Prints the cycle counts of the RTL run. Nothing is required of them: which
way is faster is a result, not a condition. The GPU has not been placed and
routed: that it would run at 27 MHz in an FPGA is an assumption.

--docs writes docs/gpu-demo.png (the second frame: the GPU's picture and
the demo's own side by side, from the reference model); with --check it
must be current. --sim-dir: another build of the RTL.
"""
import argparse
import re
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import run_isa_tests as isa  # noqa: E402
import run_soc  # noqa: E402
import video  # noqa: E402
import os_gfx  # noqa: E402
import gpu_bench  # noqa: E402

OUT = isa.BUILD / "gpu_demo"
RAM = 4 << 20
FRAMES = 4
MAX_CYCLES = 200_000_000
CLOCK_HZ = 27_000_000


def check_output(who, result, output):
    problems = []
    if not result.startswith("RESULT EXIT leds=00"):
        problems.append(f"{who}: did not end with exit(0): {result}")
    want = (run_soc.SW / "gpudemo/expected.txt").read_text().splitlines()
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
    ap.add_argument("-v", action="store_true", help="show the program's output on the RTL")
    args = ap.parse_args()
    OUT.mkdir(parents=True, exist_ok=True)
    hexf, size = run_soc.build(isa.find_prefix(), "gpudemo", ram_bytes=RAM)
    for old in list(OUT.glob("ref_*")) + list(OUT.glob("rtl_*")):
        old.unlink()

    result, out_ref = gpu_bench.run([str(isa.BUILD / "ref/rv32_ref"), "+soc=1", f"+ram={RAM}", f"+hex={hexf}",
                                     f"+frames={OUT / 'ref_'}", f"+max_cycles={MAX_CYCLES}"])
    problems = check_output("reference model", result, out_ref)
    ref = [os_gfx.read_fb(f) for f in sorted(OUT.glob("ref_[0-9][0-9][0-9][0-9].fb"))]

    result, out_rtl = gpu_bench.run([str(Path(args.sim_dir) / "Vtb_soc"), f"+hex={hexf}", f"+frames={OUT / 'rtl_'}",
                                     f"+max_cycles={MAX_CYCLES}"])
    if args.v:
        sys.stdout.write(out_rtl.replace("\f", ""))
    problems += check_output("RTL", result, out_rtl)
    rtl = []
    for f in video.frames(OUT / "rtl_"):
        fr = video.Frame(f)
        problems += fr.check_timing("cea480p")
        rows, bad = fr.framebuffer("cea480p")
        problems += bad
        rtl.append(rows)
    if len(ref) != 3 * FRAMES or None in ref or len(rtl) != 3 * FRAMES:
        problems.append(f"{len(ref)} pictures from the reference model and {len(rtl)} from the RTL, "
                        f"expected {3 * FRAMES} of each")
    else:
        for n in range(3 * FRAMES):
            if rtl[n] != ref[n]:
                problems.append(f"picture {n}: the RTL's video output is not the reference model's framebuffer: "
                                + os_gfx.first_diff(rtl[n], ref[n]))
        for n in range(FRAMES):
            if rtl[3 * n] != rtl[3 * n + 1]:
                problems.append(f"frame {n}: the GPU's picture and the processor's from the same list differ: "
                                + os_gfx.first_diff(rtl[3 * n], rtl[3 * n + 1]))
        if len({os_gfx.picture_sum(rtl[3 * n]) for n in range(FRAMES)}) != FRAMES:
            problems.append("the frames are not four different pictures")

    times = [tuple(map(int, m)) for m in
             re.findall(r"frame \d+ cycles: list (\d+), gpu (\d+), cpu (\d+), demo (\d+), demo copy (\d+)", out_rtl)]
    if len(times) != FRAMES:
        problems.append("the RTL run did not print its four lines of cycle counts")

    if args.docs and not problems:
        tmp = OUT / "gpu-demo.png"
        gap = [(255, 255, 255)] * 8
        video.write_png(tmp, [a + gap + b for a, b in zip(ref[3], ref[5])], 3)
        doc = isa.ROOT / "docs/gpu-demo.png"
        if args.check:
            if not doc.exists() or doc.read_bytes() != tmp.read_bytes():
                problems.append("docs/gpu-demo.png is not the picture the reference model draws "
                                "(scripts/gpu_demo.py --docs writes it)")
        else:
            doc.write_bytes(tmp.read_bytes())

    if problems:
        print("GPU demo: FAILED")
        for p in problems:
            print("  " + p)
        sys.exit(1)
    n = len(times)
    lst, gpu, cpu, demo, copy = (sum(t[i] for t in times) / n for i in range(5))
    fat = [int(x) for x in re.findall(r"the demo's own: (\d+) pixels of faces more", out_rtl)]
    two = [int(x) for x in re.findall(r"(\d+) of another face", out_rtl)]
    print(f"GPU demo (sw/gpudemo, {size} bytes, RTL in Verilator): the program's output as expected on the RTL and on "
          f"the reference model; 12 pictures from the RTL's video output equal to the model's framebuffer; each "
          f"frame's picture by the GPU equal to the processor's from the same list; the demo's own cube has "
          f"{min(fat)} to {max(fat)} pixels more at the faces' edges, gives up to {max(two)} pixels between two "
          f"faces to the other face, and is otherwise the same")
    print(f"  clock cycles per frame, mean of {n} frames (each frame: " +
          "; ".join(f"{a}+{b} / {a}+{c} / {d}+{e}" for a, b, c, d, e in times) + ")")
    print(f"    building the list (the corners, triangle setup; the processor): {lst:.0f}")
    print(f"    drawing the list, GPU:                                           {gpu:.0f}")
    print(f"    drawing the list, processor (spans, straight to the screen):     {cpu:.0f}")
    print(f"    the demo's own way: its picture in memory + copy to the screen:  {demo:.0f} + {copy:.0f}")
    f1, f2, f3 = CLOCK_HZ / (lst + gpu), CLOCK_HZ / (lst + cpu), CLOCK_HZ / (demo + copy)
    print(f"  at 27 MHz that is {f1:.1f} frames per second with the GPU, {f2:.1f} with the processor drawing the "
          f"same list, {f3:.1f} the demo's own way. Drawing alone, the GPU is {cpu / gpu:.1f} times the processor "
          f"on the same list; with the GPU, {100 * lst / (lst + gpu):.0f}% of a frame is the processor building "
          f"the list.")


if __name__ == "__main__":
    main()
