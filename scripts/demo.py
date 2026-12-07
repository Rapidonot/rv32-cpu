#!/usr/bin/env python3
"""The showpiece demo (sw/demo) on the simulated SoC, checked against the
same program compiled for this computer: 'make demo', 'make demo-quick'.

  1. sw/demo/demo.c is compiled with the host's C compiler and
     sw/demo/host/plat_host.c, a model of the framebuffer; it writes each
     picture it presents as build/demo/<full|quick>/host_NNNN.ppm.
  2. The same demo.c is compiled for the SoC and run on the Verilator
     simulation (tb/tb_soc.v) with the video output recorded
     (tb/video_capture.v): one frame after each picture is presented.
  3. Every recorded frame must have the video mode's sync timing, and its
     pixels, reduced to the framebuffer's 160 x 120, must equal the host's
     picture exactly. The UART output must equal the host program's output
     and, in the full run, sw/demo/expected.txt.
  4. The full run writes the frames as build/demo/full/frame_NNNN.png and
     the animation docs/demo.gif, twice enlarged.

--quick shows 1 Mandelbrot picture and 3 of the cube instead of 16 and 32
(a few seconds instead of minutes); it is the version in 'make check'.
"""
import argparse
import os
import subprocess
import sys
import time
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import run_isa_tests as isa  # noqa: E402
import run_soc  # noqa: E402
import video  # noqa: E402

OUT = isa.BUILD / "demo"
SRC = run_soc.SW / "demo"
W, H = 160, 120


def read_ppm(path):
    data = path.read_bytes()
    head, _, body = data.partition(b"\n255\n")
    assert head.split() == [b"P6", str(W).encode(), str(H).encode()], path
    px = [tuple(body[i:i + 3]) for i in range(0, len(body), 3)]
    return [px[y * W:(y + 1) * W] for y in range(H)]


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--quick", action="store_true")
    ap.add_argument("--march", default="rv32im")
    ap.add_argument("--max-cycles", type=int, default=4_000_000_000)
    a = ap.parse_args()

    defs = ["-DMANDEL_FRAMES=1", "-DCUBE_FRAMES=3"] if a.quick else []
    n_frames = 4 if a.quick else 48
    out = OUT / ("quick" if a.quick else "full")
    out.mkdir(parents=True, exist_ok=True)
    for old in list(out.glob("host_*.ppm")) + list(out.glob("sim_*.txt")) + list(out.glob("frame_*.png")):
        old.unlink()

    # 1. The host's version.
    host = out / "demo_host"
    r = subprocess.run([os.environ.get("CC", "cc"), "-O2", "-Wall", "-Wextra", "-Werror", *defs,
                        "-o", str(host), str(SRC / "demo.c"), str(SRC / "host/plat_host.c")],
                       capture_output=True, text=True)
    if r.returncode != 0:
        sys.exit("Demo: FAILED: the host build failed\n" + r.stderr[-2000:])
    host_out = subprocess.run([str(host), str(out)], capture_output=True, check=True).stdout.decode()
    host_frames = sorted(out.glob("host_*.ppm"))

    # 2. The SoC's version, on the simulator.
    os.environ["SW_CFLAGS"] = " ".join(defs)
    hexf, size = run_soc.build(isa.find_prefix(), "demo", a.march)
    t = time.time()
    r = subprocess.run([str(isa.BUILD / "sim_soc/Vtb_soc"), f"+hex={hexf}",
                        f"+max_cycles={a.max_cycles}", f"+frames={out / 'sim_'}"],
                       capture_output=True, timeout=7200)
    took = time.time() - t
    lines = r.stdout.decode("latin-1").splitlines(keepends=True)
    result = next((l.strip() for l in lines if l.startswith("RESULT ")), "RESULT NONE")
    cut = next((i for i, l in enumerate(lines) if l.startswith("RESULT ")), len(lines))
    sim_out = "".join(lines[:cut])

    # 3. Compare.
    bad = []
    if not result.startswith("RESULT EXIT"):
        bad.append(f"the program did not finish: {result}")
    if sim_out != host_out + "[exit 0]\n":
        bad.append("the UART output differs from the host program's output")
    if not a.quick and sim_out != (SRC / "expected.txt").read_text():
        bad.append("the UART output differs from sw/demo/expected.txt")
    sim_frames = video.frames(out / "sim_")
    if len(sim_frames) != n_frames or len(host_frames) != n_frames:
        bad.append(f"expected {n_frames} pictures: the simulation recorded {len(sim_frames)}, "
                   f"the host program wrote {len(host_frames)}")
    pictures = []
    for s, h in zip(sim_frames, host_frames):
        fr = video.Frame(s)
        bad += fr.check_timing("cea480p")
        got, problems = fr.framebuffer("cea480p")
        bad += problems
        want = read_ppm(h)
        if got and got != want:
            n = sum(got[y][x] != want[y][x] for y in range(H) for x in range(W))
            bad.append(f"{s.name}: {n} pixels differ from {h.name}")
        pictures.append(got)
        if len(bad) > 8:
            break
    label = f"Demo ({'quick, ' if a.quick else ''}{a.march})"
    if bad:
        print(f"{label}: FAILED")
        for b in bad[:10]:
            print("  " + b)
        sys.exit(1)

    # 4. Pictures for people.
    made = ""
    if not a.quick:
        for i, pic in enumerate(pictures):
            video.write_png(out / f"frame_{i:04d}.png", pic, scale=2)
        gif = isa.ROOT / "docs/demo.gif"
        video.write_gif(gif, pictures, delay_cs=12, scale=2)
        made = f"; wrote {gif.relative_to(isa.ROOT)} and {out.relative_to(isa.ROOT)}/frame_*.png"
    print(f"{label}: {n_frames} frames recorded from the simulated video output, each with "
          f"720x480p timing and equal, pixel for pixel, to the host build's picture; "
          f"{size} bytes of program, {result.split('cycles=')[-1]} cycles, {took:.0f} s{made}")


if __name__ == "__main__":
    main()
