#!/usr/bin/env python3
"""Build a C program from sw/<name>/ and run it on the simulated SoC.

Usage: scripts/run_soc.py <name> [--sim verilator|iverilog] [--max-cycles N] [-v]

The program is compiled with sw/common (crt0.S, libc.c, link.ld) for a RAM
of the size the SoC testbench has, loaded into the simulated SoC
(tb/tb_soc.v) and run. What it sends over the UART is compared, byte for
byte, with sw/<name>/expected.txt, and the run must end with "RESULT EXIT"
(the program reached exit()). If sw/<name>/expected_leds.txt exists, the
LED outputs at the end must equal the hex value in it. Exits non-zero
otherwise.
"""
import argparse
import struct
import subprocess
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import run_isa_tests as isa  # noqa: E402

SW = isa.ROOT / "sw"
OUT = isa.BUILD / "sw"
RAM_BYTES = 16384 * 4       # RAM_WORDS in tb/tb_soc.v


def build(prefix, name):
    out = OUT / name
    out.mkdir(parents=True, exist_ok=True)
    elf, binf, hexf = out / f"{name}.elf", out / f"{name}.bin", out / f"{name}.hex"
    srcs = ([SW / "common/crt0.S", SW / "common/libc.c"] + sorted((SW / name).glob("*.c")) +
            sorted((SW / name).glob("*.S")))
    cmd = [prefix + "gcc", "-march=rv32im_zicsr", "-mabi=ilp32", "-O2", "-Wall", "-Wextra", "-Werror",
           "-ffreestanding", "-fno-builtin", "-nostdlib", "-static", "-ffunction-sections",
           f"-I{SW / 'common'}", f"-T{SW / 'common/link.ld'}",
           f"-Wl,--defsym=__ram_size={RAM_BYTES}", "-Wl,--gc-sections",
           *map(str, srcs), "-lgcc", "-o", str(elf)]
    r = subprocess.run(cmd, capture_output=True, text=True)
    if r.returncode != 0:
        sys.exit("error: build failed\n" + r.stderr[-2000:])
    subprocess.run([prefix + "objcopy", "-O", "binary", str(elf), str(binf)], check=True)
    data = binf.read_bytes()
    size = len(data)
    # The image covers the whole RAM: Icarus warns, on standard output, about
    # a file shorter than the memory it is read into.
    data += b"\0" * (RAM_BYTES - size)
    with hexf.open("w") as f:
        for (w,) in struct.iter_unpack("<I", data):
            f.write(f"{w:08x}\n")
    return hexf, size


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("name")
    ap.add_argument("--sim", default="verilator", choices=["verilator", "iverilog"])
    ap.add_argument("--max-cycles", type=int, default=5_000_000)
    ap.add_argument("-v", "--verbose", action="store_true")
    a = ap.parse_args()

    hexf, size = build(isa.find_prefix(), a.name)
    args = [f"+hex={hexf}", f"+max_cycles={a.max_cycles}"]
    if a.sim == "verilator":
        cmd = [str(isa.BUILD / "sim_soc/Vtb_soc")] + args
    else:
        cmd = ["vvp", "-n", str(isa.BUILD / "sim_soc_iverilog/tb.vvp")] + args
    r = subprocess.run(cmd, capture_output=True, timeout=600)
    text = r.stdout.decode("latin-1")
    lines = text.splitlines(keepends=True)
    result = next((l.strip() for l in lines if l.startswith("RESULT ")), "RESULT NONE")
    # The program's output is everything before the RESULT line (simulators
    # print their own notices after $finish).
    cut = next((i for i, l in enumerate(lines) if l.startswith("RESULT ")), len(lines))
    output = "".join(lines[:cut])
    if a.verbose:
        sys.stdout.write(output)

    expected = (SW / a.name / "expected.txt").read_text()
    problems = []
    if not result.startswith("RESULT EXIT"):
        problems.append(f"did not reach exit(): {result}")
    if output != expected:
        got, want = output.splitlines(), expected.splitlines()
        n = next((i for i, (g, w) in enumerate(zip(got, want)) if g != w), min(len(got), len(want)))
        problems.append(f"UART output differs from expected.txt at line {n + 1}:\n"
                        f"      got      {got[n] if n < len(got) else '<nothing>'!r}\n"
                        f"      expected {want[n] if n < len(want) else '<nothing>'!r}")
    leds_file = SW / a.name / "expected_leds.txt"
    if leds_file.exists() and f"leds={leds_file.read_text().strip()} " not in result + " ":
        problems.append(f"LEDs at exit: expected {leds_file.read_text().strip()}, got '{result}'")

    label = f"SoC program {a.name} ({a.sim})"
    if problems:
        print(f"{label}: FAILED")
        for p in problems:
            print("  " + p)
        sys.exit(1)
    cycles = result.split("cycles=")[-1]
    print(f"{label}: UART output matches expected.txt ({len(expected)} bytes), exit reached, "
          f"{size} bytes of program, {cycles} cycles")


if __name__ == "__main__":
    main()
