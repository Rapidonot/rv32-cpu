#!/usr/bin/env python3
"""The video device, tested from outside: 'make video-test'.

sw/fbtest runs on the simulated SoC while the testbench records what a
monitor on the video output would see (tb/video_capture.v). For each run:
the program's UART output must equal sw/fbtest/expected.txt (it reads
pixels and registers back and provokes faults), two frames must have been
recorded, their sync timing must be exactly the video mode's, and their
pixels must be the pictures that scripts/video.py computes for itself.

Runs:
  - Verilator, the board's mode (720x480p, 160 x 120 pixels), compiled as
    rv32im and as rv32imac;
  - Verilator and Icarus Verilog in the tiny mode of tb/tb_soc.v (a frame
    is 660 clock cycles instead of 450,450); the two simulators' recordings
    must be identical byte for byte.
"""
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import run_isa_tests as isa  # noqa: E402
import run_soc  # noqa: E402
import video  # noqa: E402

OUT = isa.BUILD / "video"


def run(label, mode, sim, march="rv32im", sim_dir=None, vvp=None):
    prefix = OUT / f"fbtest_{label}_"
    for old in video.frames(prefix):
        old.unlink()
    result, _, _, problems = run_soc.run_program(
        "fbtest", sim, 20_000_000, sim_dir=sim_dir, march=march,
        extra_args=[f"+frames={prefix}"], vvp=vvp)
    problems += video.check_fbtest(prefix, mode)
    name = f"Video test, {sim}, {mode} mode{'' if march == 'rv32im' else ', ' + march}"
    if problems:
        print(f"{name}: FAILED")
        for p in problems:
            print("  " + p)
        return None
    h, v = video.MODES[mode][0], video.MODES[mode][4]
    print(f"{name}: UART output as expected, 2 frames of {h} x {v} with the mode's sync timing, "
          f"both pictures as computed, {result.split('cycles=')[-1]} cycles")
    return prefix


def main():
    OUT.mkdir(parents=True, exist_ok=True)
    small = isa.BUILD / "soc_small"
    runs = [
        run("verilator", "cea480p", "verilator"),
        run("verilator_c", "cea480p", "verilator", march="rv32imac"),
        run("verilator_small", "small", "verilator", sim_dir=small / "sim_soc"),
        run("iverilog_small", "small", "iverilog", vvp=small / "sim_soc_iverilog/tb.vvp"),
    ]
    if None in runs:
        sys.exit(1)
    a, b = video.frames(runs[2]), video.frames(runs[3])
    same = len(a) == len(b) and all(x.read_bytes() == y.read_bytes() for x, y in zip(a, b))
    if not same:
        print("Video test: FAILED: the recordings of Verilator and Icarus Verilog differ")
        sys.exit(1)
    print("Video test: the recordings of Verilator and Icarus Verilog are identical")


if __name__ == "__main__":
    main()
