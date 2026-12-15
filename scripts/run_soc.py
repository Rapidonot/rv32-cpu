#!/usr/bin/env python3
"""Build a C program from sw/<name>/ and run it on the simulated SoC.

Usage: scripts/run_soc.py <name> [--sim verilator|iverilog] [--march M] [--max-cycles N] [-v]

--march rv32imac compiles the program (and sw/common) to compressed code,
with functions, loops and jump targets aligned to words (see build());
the default is rv32im.

The program is compiled with sw/common (crt0.S, libc.c, link.ld) for a RAM
of the size the SoC testbench has, loaded into the simulated SoC
(tb/tb_soc.v) and run. What it sends over the UART is compared, byte for
byte, with sw/<name>/expected.txt, and the run must end with "RESULT EXIT"
(the program reached exit()). If sw/<name>/expected_leds.txt exists, the
LED outputs at the end must equal the hex value in it. If
sw/<name>/uart_in.txt exists, the testbench types its contents on the UART
(tb/tb_soc.v explains the format). Exits non-zero otherwise.

In expected.txt, "<n>" stands for any decimal number and "<x>" for any hex
number: for output that depends on timing or on where the linker put
something.

sw/<name>/build.txt, if present, adds to the build: lines "src <file>",
"srcglob <pattern>", "include <dir>" (all relative to the repository) and
"cflags <flags>" (replacing the default "-O2 -Wall -Wextra -Werror",
and "bare" (leave out sw/common: the program brings its own _start).

A name of the form "<name>:<variant>" builds sw/<name>/ with "{bench}" in
its build.txt replaced by <variant>: one recipe for a family of programs
(sw/rvbench, the small benchmarks of riscv-tests).
"""
import argparse
import os
import re
import struct
import subprocess
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import run_isa_tests as isa  # noqa: E402

SW = isa.ROOT / "sw"
OUT = isa.BUILD / "sw"
RAM_BYTES = 16384 * 4       # RAM_WORDS in tb/tb_soc.v


def build(prefix, name, march="rv32im", ram_bytes=RAM_BYTES):
    """Returns (hex file, size); the binary is next to the hex file as .bin.
    ram_bytes other than the testbench's builds into its own directory."""
    name, _, variant = name.partition(":")
    tag = f"{name}-{variant}" if variant else name
    out = OUT / (tag if march == "rv32im" else f"{tag}.{march}")
    if ram_bytes != RAM_BYTES:
        out = out.with_name(out.name + f".ram{ram_bytes}")
    out.mkdir(parents=True, exist_ok=True)
    elf, binf, hexf = out / f"{tag}.elf", out / f"{tag}.bin", out / f"{tag}.hex"
    srcs = ([SW / "common/crt0.S", SW / "common/libc.c"] + sorted((SW / name).glob("*.c")) +
            sorted((SW / name).glob("*.S")))
    cflags, includes = ["-O2", "-Wall", "-Wextra", "-Werror"], []
    extra = SW / name / "build.txt"
    if extra.exists():
        for line in extra.read_text().splitlines():
            key, _, val = line.split("#", 1)[0].strip().partition(" ")
            val = val.replace("{bench}", variant)
            if key == "src":
                srcs.append(isa.ROOT / val.strip())
            elif key == "srcglob":
                found = sorted(isa.ROOT.glob(val.strip()))
                if not found:
                    sys.exit(f"error: nothing matches {val.strip()}")
                srcs += found
            elif key == "include":
                includes.append(f"-I{isa.ROOT / val.strip()}")
            elif key == "cflags":
                cflags = val.split()
            elif key == "bare":
                # No crt0 and no libc: the program has its own _start.
                srcs = [x for x in srcs if x.parent != SW / "common"]
    if "c" in march[4:]:
        # Compressed code: keep the places that are jumped to on word
        # boundaries. A 32-bit instruction that starts at 2 mod 4 lies in two
        # words, and after a jump the core needs a second fetch before it has
        # the whole of it: one lost cycle (docs/ARCHITECTURE.md, "Fetch").
        # Costs about 2% of code size; the return addresses of calls cannot
        # be aligned this way and still pay.
        cflags += ["-falign-functions=4", "-falign-loops=4", "-falign-jumps=4"]
    # SW_CFLAGS in the environment: more flags, for experiments.
    cflags += os.environ.get("SW_CFLAGS", "").split()
    cmd = [prefix + "gcc", f"-march={march}_zicsr", "-mabi=ilp32", *cflags,
           "-ffreestanding", "-fno-builtin", "-nostdlib", "-static", "-ffunction-sections",
           *includes, f"-I{SW / 'common'}", f"-T{SW / 'common/link.ld'}",
           f"-Wl,--defsym=__ram_size={ram_bytes}", "-Wl,--gc-sections",
           *map(str, srcs), "-lgcc", "-o", str(elf)]
    r = subprocess.run(cmd, capture_output=True, text=True)
    if r.returncode != 0:
        sys.exit("error: build failed\n" + r.stderr[-2000:])
    subprocess.run([prefix + "objcopy", "-O", "binary", str(elf), str(binf)], check=True)
    data = binf.read_bytes()
    size = len(data)
    # The image covers the whole RAM: Icarus warns, on standard output, about
    # a file shorter than the memory it is read into.
    data += b"\0" * (ram_bytes - size)
    with hexf.open("w") as f:
        for (w,) in struct.iter_unpack("<I", data):
            f.write(f"{w:08x}\n")
    return hexf, size


def line_matches(got, want):
    """Compare one output line with one expected line, where <n> in the
    expected line stands for a decimal number and <x> for a hex number."""
    pattern = re.escape(want).replace(re.escape("<n>"), r"-?\d+").replace(re.escape("<x>"), r"[0-9a-f]+")
    return re.fullmatch(pattern, got) is not None


def run_program(name, sim="verilator", max_cycles=5_000_000, sim_dir=None, march="rv32im",
                extra_args=(), vvp=None):
    """Build and run; return (result line, program output, program size, problems).
    extra_args: more plusargs for the testbench; vvp: another Icarus build
    than the default one."""
    hexf, size = build(isa.find_prefix(), name, march)
    args = [f"+hex={hexf}", f"+max_cycles={max_cycles}"]
    args += list(extra_args)
    typed = SW / name.partition(":")[0] / "uart_in.txt"
    if typed.exists():
        # What the testbench types on the UART, see tb/tb_soc.v.
        args.append(f"+uart_in={typed.read_text().strip()}")
    if sim == "ref":
        # The reference model's SoC (ref/rv32_ref.c, +soc=1): its limit is
        # in instructions.
        cmd = [str(isa.BUILD / "ref/rv32_ref"), "+soc=1", f"+ram={RAM_BYTES}"] + args
    elif sim == "verilator":
        cmd = [str((sim_dir or isa.BUILD / "sim_soc") / "Vtb_soc")] + args
    else:
        cmd = ["vvp", "-n", str(vvp or isa.BUILD / "sim_soc_iverilog/tb.vvp")] + args
    # (The limit is against a simulator that hangs, nothing else: what a
    # program may take is max_cycles. The out-of-order core at four wide
    # simulates at a thousand or so clock cycles a second on Icarus Verilog,
    # and sw/strtest is 1.1 million of them.)
    r = subprocess.run(cmd, capture_output=True, timeout=3000)
    lines = r.stdout.decode("latin-1").splitlines(keepends=True)
    result = next((l.strip() for l in lines if l.startswith("RESULT ")), "RESULT NONE")
    # The program's output is everything before the RESULT line (simulators
    # print their own notices after $finish).
    cut = next((i for i, l in enumerate(lines) if l.startswith("RESULT ")), len(lines))
    output = "".join(lines[:cut])

    name = name.partition(":")[0]
    expected = (SW / name / "expected.txt").read_text()
    problems = []
    if not result.startswith("RESULT EXIT"):
        problems.append(f"did not reach exit(): {result}")
    got, want = output.splitlines(), expected.splitlines()
    n = next((i for i, (g, w) in enumerate(zip(got, want)) if not line_matches(g, w)),
             None if len(got) == len(want) else min(len(got), len(want)))
    if n is not None or output.endswith("\n") != expected.endswith("\n"):
        n = n if n is not None else len(want) - 1
        problems.append(f"UART output differs from expected.txt at line {n + 1}:\n"
                        f"      got      {got[n] if n < len(got) else '<nothing>'!r}\n"
                        f"      expected {want[n] if n < len(want) else '<nothing>'!r}")
    leds_file = SW / name / "expected_leds.txt"
    if leds_file.exists() and f"leds={leds_file.read_text().strip()} " not in result + " ":
        problems.append(f"LEDs at exit: expected {leds_file.read_text().strip()}, got '{result}'")
    return result, output, size, problems


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("name")
    ap.add_argument("--sim", default="verilator", choices=["verilator", "iverilog", "ref"],
                    help="ref: the reference model's SoC instead of the RTL (make ref)")
    ap.add_argument("--max-cycles", type=int, default=5_000_000)
    ap.add_argument("--march", default="rv32im", help="rv32im (default) or rv32imac")
    ap.add_argument("-v", "--verbose", action="store_true")
    a = ap.parse_args()

    result, output, size, problems = run_program(a.name, a.sim, a.max_cycles, march=a.march)
    if a.verbose:
        sys.stdout.write(output)
    expected = (SW / a.name.partition(":")[0] / "expected.txt").read_text()

    label = f"SoC program {a.name} ({a.sim}{'' if a.march == 'rv32im' else ', ' + a.march})"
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
