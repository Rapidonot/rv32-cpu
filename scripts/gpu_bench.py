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

--v2 (ROADMAP G2a): sw/gpubench2, the same program with every triangle
given to the GPU as TRI_VERTS, its three corners, on the SoC built with
gpu/rtl/gpu2.v (build/os2) and the reference model with +gpu2=1. Required
besides: its pictures are those of sw/gpubench on the reference model, and
a frame takes the GPU's way fewer cycles than G1's way took on this run's
own measurement of sw/gpubench (build/os), which is printed beside it.

--persp (G2a step 2): sw/gpubench3, the same with the floor as twelve
large triangles given as TRI_PERSP (perspective-correct textures), on the
same two. Its floor is another picture than the other two programs' (the
pattern where the plane has it, not where 72 affine triangles put it), so
its pictures are compared between the RTL, the reference model and the
program's own run of the GPU's model, not with sw/gpubench's. Printed
beside it: this run's own measurement of sw/gpubench2 on the same RTL.
With --docs it writes docs/gpu-persp.png: the third frame by sw/gpubench2
(left) and by sw/gpubench3 (right), both from the RTL's video output.

--texcache (G2a step 3): sw/gpubench2 and sw/gpubench3 on the SoC with
gpu/rtl/gpu2.v as it is (build/os2) and built without its texture cache
(build/os2n, GPU2_NO_TEX_CACHE), the testbench counting the GPU's reads of
texture words (+gpu_bus=1). Required: each program's output as expected on
both (so the screen equal to the program's own run of the GPU's model in
every frame, cache or none), the same number of texels both ways, fewer
requests with the cache, and no frame slower with it. Prints the table.

--cores (G2b): sw/gpubench2 and sw/gpubench3 on the SoC with
gpu/rtl/gpu_mc.v and 1, 2 and 4 rasterisers (build/os2c1, os2c2, os2c4)
and, beside them, with gpu2.v alone (build/os2). Required: each program's
output as expected on every one (so the screen equal to the program's own
run of the GPU's model in every frame, however many cores), and a frame
taking fewer cycles with 2 cores than with 1 and with 4 than with 2.
Prints the table.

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


def check_output(who, result, output, prog="gpubench"):
    problems = []
    if not result.startswith("RESULT EXIT leds=00"):
        problems.append(f"{who}: did not end with exit(0): {result}")
    want = (run_soc.SW / prog / "expected.txt").read_text().splitlines()
    got = output.splitlines()
    n = next((i for i, (g, w) in enumerate(zip(got, want)) if not run_soc.line_matches(g, w)),
             None if len(got) == len(want) else min(len(got), len(want)))
    if n is not None:
        problems.append(f"{who}: output differs from expected.txt at line {n + 1}: "
                        f"{got[n] if n < len(got) else '<nothing>'!r}")
    return problems


def texcache():
    problems, rows = [], []
    for prog in ("gpubench2", "gpubench3"):
        hexf, _ = run_soc.build(isa.find_prefix(), prog, ram_bytes=RAM)
        got = {}
        for how, d in (("without", "os2n"), ("with", "os2")):
            r = subprocess.run([str(isa.BUILD / d / "sim_soc/Vtb_soc"), f"+hex={hexf}", f"+max_cycles={MAX_CYCLES}",
                                "+gpu_bus=1"], capture_output=True, timeout=1800)
            text = r.stdout.decode("latin-1")
            lines = text.splitlines(keepends=True)
            cut = next((i for i, l in enumerate(lines) if l.startswith("RESULT ")), len(lines))
            who = f"sw/{prog}, the RTL {how} the texture cache"
            problems += check_output(who, lines[cut].strip() if cut < len(lines) else "RESULT NONE", "".join(lines[:cut]), prog)
            bus = re.search(r"GPU BUS texels=(\d+) requests=(\d+) waited=(\d+)", text)
            times = [tuple(map(int, m)) for m in re.findall(r"frame \d+ cycles: setup (\d+), gpu (\d+),", text)]
            if not bus or len(times) != FRAMES:
                problems.append(f"{who}: no count of the bus or not four frames")
                continue
            got[how] = (tuple(map(int, bus.groups())), times)
        if len(got) != 2:
            continue
        (b0, t0), (b1, t1) = got["without"], got["with"]
        if b0[0] != b1[0] or b0[0] == 0:
            problems.append(f"sw/{prog}: {b0[0]} texels without the cache and {b1[0]} with it")
        if b0[1] != b0[0]:
            problems.append(f"sw/{prog}: without the cache {b0[1]} requests for {b0[0]} texels")
        if not b1[1] < b0[1] or not b1[2] < b0[2]:
            problems.append(f"sw/{prog}: the cache did not save requests or waiting ({b0[1:]} without, {b1[1:]} with)")
        if any(a[0] + a[1] > b[0] + b[1] for a, b in zip(t1, t0)):
            problems.append(f"sw/{prog}: a frame is slower with the cache")
        rows.append((prog, b0, t0, b1, t1))
    if problems:
        print("GPU texture cache on the SoC: FAILED")
        for p in problems:
            print("  " + p)
        sys.exit(1)
    print("GPU v2's texture cache on the SoC (RTL in Verilator; four frames; each program's output as expected with "
          "and without it):")
    for prog, b0, t0, b1, t1 in rows:
        f0 = sum(s + g for s, g in t0) / FRAMES
        f1 = sum(s + g for s, g in t1) / FRAMES
        g0 = sum(g for _, g in t0) / FRAMES
        g1 = sum(g for _, g in t1) / FRAMES
        print(f"  sw/{prog}: {b0[0]} texels in the four frames")
        print(f"    without the cache: {b0[1]} requests on the memory bus, {b0[2]} cycles waited; the GPU {g0:.0f} cycles "
              f"a frame; {CLOCK_HZ / f0:.1f} frames a second at 27 MHz")
        print(f"    with it:           {b1[1]} requests ({100 * (1 - b1[1] / b0[1]):.1f}% fewer), {b1[2]} cycles waited; "
              f"the GPU {g1:.0f} cycles a frame; {CLOCK_HZ / f1:.1f} frames a second")


def cores():
    problems, rows = [], []
    for prog in ("gpubench2", "gpubench3"):
        hexf, _ = run_soc.build(isa.find_prefix(), prog, ram_bytes=RAM)
        got = []
        for name, d in (("gpu2.v alone", "os2"), ("1 core", "os2c1"), ("2 cores", "os2c2"), ("4 cores", "os2c4")):
            result, out = run([str(isa.BUILD / d / "sim_soc/Vtb_soc"), f"+hex={hexf}", f"+max_cycles={MAX_CYCLES}"])
            problems += check_output(f"sw/{prog}, {name}", result, out, prog)
            times = [tuple(map(int, m)) for m in re.findall(r"frame \d+ cycles: setup (\d+), gpu (\d+),", out)]
            if len(times) != FRAMES:
                problems.append(f"sw/{prog}, {name}: not four frames")
                times = [(0, 0)] * FRAMES
            got.append((name, sum(t[0] for t in times) / FRAMES, sum(t[1] for t in times) / FRAMES))
        for a, b in ((1, 2), (2, 3)):
            if not got[b][2] < got[a][2]:
                problems.append(f"sw/{prog}: {got[b][0]} are not faster than {got[a][0]}")
        rows.append((prog, got))
    if problems:
        print("GPU, several cores on the SoC: FAILED")
        for p in problems:
            print("  " + p)
        sys.exit(1)
    print("GPU v2 with several rasterisers on the SoC (gpu/rtl/gpu_mc.v; RTL in Verilator; mean of four frames; each "
          "program's output as expected on every one):")
    for prog, got in rows:
        print(f"  sw/{prog}: the processor builds the list in {got[0][1]:.0f} cycles")
        for name, setup, gpu in got:
            print(f"    {name:13}the GPU {gpu:7.0f} cycles a frame; {CLOCK_HZ / (setup + gpu):6.1f} frames a second at 27 MHz"
                  + ("" if name != "4 cores" else f"; {got[1][2] / gpu:.2f} times one core's speed in the GPU"))


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--docs", action="store_true")
    ap.add_argument("--check", action="store_true")
    ap.add_argument("--v2", action="store_true")
    ap.add_argument("--persp", action="store_true")
    ap.add_argument("--sim-dir")
    ap.add_argument("--texcache", action="store_true")
    ap.add_argument("--cores", action="store_true")
    args = ap.parse_args()
    if args.cores:
        return cores()
    if args.texcache:
        return texcache()
    global OUT
    prog = "gpubench3" if args.persp else "gpubench2" if args.v2 else "gpubench"
    if args.v2 and args.persp:
        sys.exit("--v2 or --persp")
    if args.v2:
        if args.docs:
            sys.exit("--docs is G1's picture; not with --v2")
        OUT = isa.BUILD / "gpu_bench2"
    if args.persp:
        OUT = isa.BUILD / "gpu_bench3"
    sim_dir = Path(args.sim_dir or isa.BUILD / ("os2/sim_soc" if args.v2 or args.persp else "os/sim_soc"))
    OUT.mkdir(parents=True, exist_ok=True)
    hexf, size = run_soc.build(isa.find_prefix(), prog, ram_bytes=RAM)
    for old in list(OUT.glob("ref_*")) + list(OUT.glob("rtl_*")) + list(OUT.glob("g1_*")):
        old.unlink()

    result, out_ref = run([str(isa.BUILD / "ref/rv32_ref"), "+soc=1", f"+ram={RAM}", f"+hex={hexf}",
                           f"+frames={OUT / 'ref_'}", f"+max_cycles={MAX_CYCLES}"] + (["+gpu2=1"] if args.v2 or args.persp else []))
    problems = check_output("reference model", result, out_ref, prog)
    ref = [os_gfx.read_fb(f) for f in sorted(OUT.glob("ref_[0-9][0-9][0-9][0-9].fb"))]

    result, out_rtl = run([str(sim_dir / "Vtb_soc"), f"+hex={hexf}", f"+frames={OUT / 'rtl_'}",
                           f"+max_cycles={MAX_CYCLES}"])
    problems += check_output("RTL", result, out_rtl, prog)

    g1_times = []
    if args.v2:
        # G1's way, for the comparison: the pictures from the reference
        # model, the cycles from the RTL without the set-up.
        hex1, _ = run_soc.build(isa.find_prefix(), "gpubench", ram_bytes=RAM)
        result, out1 = run([str(isa.BUILD / "ref/rv32_ref"), "+soc=1", f"+ram={RAM}", f"+hex={hex1}",
                            f"+frames={OUT / 'g1_'}", f"+max_cycles={MAX_CYCLES}"])
        problems += check_output("reference model, sw/gpubench", result, out1)
        g1 = [os_gfx.read_fb(f) for f in sorted(OUT.glob("g1_[0-9][0-9][0-9][0-9].fb"))]
        if g1 != ref:
            problems.append("the pictures of sw/gpubench2 (TRI_VERTS) are not those of sw/gpubench (TRI) on the "
                            "reference model")
        result, out1 = run([str(isa.BUILD / "os/sim_soc/Vtb_soc"), f"+hex={hex1}", f"+max_cycles={MAX_CYCLES}"])
        problems += check_output("RTL without the set-up, sw/gpubench", result, out1)
        g1_times = [tuple(map(int, m)) for m in
                    re.findall(r"frame \d+ cycles: setup (\d+), gpu (\d+), cpu (\d+), cpu copy (\d+)", out1)]
        # And a GPU without the set-up must refuse the command: G1 is as it was.
        result, out0 = run([str(isa.BUILD / "os/sim_soc/Vtb_soc"), f"+hex={hexf}", f"+max_cycles={MAX_CYCLES}"])
        if "gpu ctrl 2," not in out0 or "gpu ctrl 0," in out0:
            problems.append("an RTL built without the set-up did not answer TRI_VERTS with its error bit")
    s1_times, s1_rtl = [], []
    if args.persp:
        # Step 1's way, for the comparison: sw/gpubench2 on the same RTL.
        hex2, _ = run_soc.build(isa.find_prefix(), "gpubench2", ram_bytes=RAM)
        for old in OUT.glob("s1_*"):
            old.unlink()
        result, out2 = run([str(sim_dir / "Vtb_soc"), f"+hex={hex2}", f"+frames={OUT / 's1_'}", f"+max_cycles={MAX_CYCLES}"])
        problems += check_output("RTL, sw/gpubench2", result, out2, "gpubench2")
        s1_times = [tuple(map(int, m)) for m in
                    re.findall(r"frame \d+ cycles: setup (\d+), gpu (\d+), cpu (\d+), cpu copy (\d+)", out2)]
        s1_rtl = [video.Frame(f).framebuffer("cea480p")[0] for f in video.frames(OUT / "s1_")]
        if len(s1_times) != FRAMES or len(s1_rtl) != 2 * FRAMES:
            problems.append("sw/gpubench2 on the same RTL did not give its four lines of cycle counts and eight pictures")
        elif s1_rtl[4] == ref[4]:
            problems.append("the floor by TRI_PERSP is the picture of the 72 affine triangles: nothing was compared")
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
    if args.v2 and len(times) == FRAMES:
        if len(g1_times) != FRAMES:
            problems.append("the RTL without the set-up did not print its four lines of cycle counts")
        elif any(t[0] + t[1] >= g[0] + g[1] for t, g in zip(times, g1_times)):
            problems.append("a frame with the GPU's set-up did not take fewer cycles than with the processor's")

    if args.docs and not problems:
        tmp = OUT / "gpu-bench.png"
        video.write_png(tmp, ref[4], 3)
        doc = isa.ROOT / "docs/gpu-bench.png"
        if args.persp:
            # The two side by side, from the RTL's video output; a column of white between.
            tmp = OUT / "gpu-persp.png"
            video.write_png(tmp, [list(a) + [(255, 255, 255)] * 4 + list(b) for a, b in zip(s1_rtl[4], rtl[4])], 3)
            doc = isa.ROOT / "docs/gpu-persp.png"
        if args.check:
            if not doc.exists() or doc.read_bytes() != tmp.read_bytes():
                problems.append(f"docs/{doc.name} is not the picture this run draws "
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
    tris = f"{(int(words) - 5 - 12 * 18) // 15} triangles given to the GPU as TRI_VERTS and 12 as TRI_PERSP" if args.persp else \
        f"{(int(words) - 5) // 15} triangles given to the GPU" if args.v2 else \
        f"{(int(words) - 4) // 26} triangles reach the screen"
    print(f"GPU benchmark (sw/{prog}, {size} bytes, RTL in Verilator; {tris}): the program's output as expected on the RTL and on the reference model; 8 pictures from "
          f"the RTL's video output equal to the model's framebuffer, and each frame's picture by the GPU equal to "
          f"the processor's")
    print(f"  clock cycles per frame, mean of {n} frames (each frame: " +
          "; ".join(f"{s}+{g} / {s}+{c}+{k}" for s, g, c, k in times) + ")")
    if args.v2 or args.persp:
        print(f"    building the list (the scene's arithmetic; the corners as they are): {setup:.0f}")
        print(f"    the GPU, set-up and drawing:                                 {gpu:.0f}")
    else:
        print(f"    building the list (triangle setup, the processor, both ways): {setup:.0f}")
        print(f"    drawing, GPU:                                                {gpu:.0f}")
    print(f"    drawing, processor (the reference model's C) + copy to the screen: {cpu:.0f} + {copy:.0f}")
    fg, fc = CLOCK_HZ / (setup + gpu), CLOCK_HZ / (setup + cpu + copy)
    print(f"  at 27 MHz that is {fg:.1f} frames per second with the GPU and {fc:.1f} without "
          f"({(setup + cpu + copy) / (setup + gpu):.1f} times; drawing alone {(cpu + copy) / gpu:.1f} times). "
          f"With the GPU, {100 * setup / (setup + gpu):.0f}% of a frame is the processor " +
          ("building the list." if args.v2 or args.persp else "setting up triangles."))
    if args.persp:
        s1, g1c = (sum(t[i] for t in s1_times) / n for i in range(2))
        print(f"  Step 1's way (sw/gpubench2, the floor as 72 affine triangles; this run, the same RTL): {s1:.0f} + {g1c:.0f} "
              f"cycles a frame, {CLOCK_HZ / (s1 + g1c):.1f} frames per second. The floors are not the same picture.")
    if args.v2:
        s1, g1c = (sum(t[i] for t in g1_times) / n for i in range(2))
        print(f"  G1's way (sw/gpubench, the processor sets the triangles up; this run, build/os): {s1:.0f} + {g1c:.0f} "
              f"cycles a frame, {CLOCK_HZ / (s1 + g1c):.1f} frames per second; with the GPU's set-up "
              f"{(s1 + g1c) / (setup + gpu):.2f} times that. The pictures are the same (reference model).")


if __name__ == "__main__":
    main()
