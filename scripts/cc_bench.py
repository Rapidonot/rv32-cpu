#!/usr/bin/env python3
"""rcc's code against gcc's on the benchmarks (make cc-bench; docs/CC.md).

Usage: scripts/cc_bench.py [--rcc PATH] [--sim-dir DIR] [-k NAME]

The vendored benchmarks that `make bench` runs (Dhrystone, CoreMark, the
rvbench programs) are built twice, as scripts/run_soc.py builds them: once
as they always are (gcc, the build.txt's flags, -O2), and once with the
benchmark's own C files, the ones under third_party/, compiled by rcc (cc/,
this project's compiler) with the same include directories and -D
definitions. The rest stays gcc's in both: the library and start-up code
(sw/common), as in `make cc-test`, and each benchmark's port in sw/ (which
reads the cycle counter with inline assembly, which rcc does not have; it
is also why sw/calls and sw/returns are not here). Both builds run on the pipeline's RTL (Verilator,
build/sim_soc unless --sim-dir), and each must pass the checks `make bench`
makes (the program's own verification of its result, its expected output).
The table gives the cycles of each and how many times as many rcc's build
takes. A benchmark rcc cannot compile is reported as such, with rcc's
message, and the run exits non-zero only if a build that rcc did compile
fails or gives a different result.
"""
import argparse
import re
import shlex
import subprocess
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import run_soc  # noqa: E402
import run_isa_tests as isa  # noqa: E402

ROOT = isa.ROOT
SW = ROOT / "sw"


def benchmarks():
    names = ["dhrystone", "coremark"]
    for line in (SW / "rvbench/benchmarks.txt").read_text().splitlines():
        line = line.split("#", 1)[0].strip()
        if line:
            names.append("rvbench:" + line)
    return names


# What rcc's build of CoreMark prints where gcc's names gcc
# (sw/coremark/core_portme.h); every other line is held to expected.txt.
RCC_LINES = {"Compiler version : GCC": "Compiler version : rcc",
             "Compiler flags   : ": "Compiler flags   : none (rcc does not optimise; scripts/cc_bench.py)"}


def rcc_line_matches(real):
    def matches(got, want):
        for head, line in RCC_LINES.items():
            if want.startswith(head):
                return got == line
        return real(got, want)
    return matches


def measure(name, output):
    """Cycles as scripts/bench.py takes them."""
    if name == "coremark":
        m = re.search(r"^Total ticks\s*: (\d+)$", output, re.M)
    else:
        m = re.search(r"^BENCH cycles=(\d+)", output, re.M)
    return int(m.group(1)) if m else None


def rcc_build(rcc, gcc_build, log):
    """A replacement for run_soc.build that has rcc compile the program's
    own C files. The gcc command run_soc.build would run is captured and
    split: its .c files under third_party/ go through rcc (with its -I and
    -D options, and rcc's own headers, cc/include, first) and the GNU
    assembler; everything else is passed on."""
    def build(prefix, name, march="rv32im", ram_bytes=run_soc.RAM_BYTES):
        captured = {}
        real_run = subprocess.run

        def fake_run(cmd, *a, **kw):
            if cmd and str(cmd[0]).endswith("gcc") and "-o" in cmd and not captured:
                captured["cmd"] = list(cmd)
                return subprocess.CompletedProcess(cmd, 0, "", "")
            # Nothing else of run_soc.build is wanted: it stops at the
            # objcopy of an ELF that is not there yet.
            raise RuntimeError("captured")
        run_soc.subprocess.run = fake_run
        try:
            try:
                gcc_build(prefix, name, march, ram_bytes)
            except RuntimeError:
                pass
        finally:
            run_soc.subprocess.run = real_run
        cmd = captured["cmd"]
        elf = Path(cmd[cmd.index("-o") + 1])
        out = elf.parent / "rcc"
        out.mkdir(parents=True, exist_ok=True)
        incs = [c for c in cmd if c.startswith("-I")]
        defs = [c for c in cmd if c.startswith("-D")]
        new = []
        for c in cmd:
            p = Path(c)
            if c.endswith(".c") and p.is_relative_to(ROOT / "third_party"):
                asm, obj = out / (p.stem + ".s"), out / (p.stem + ".o")
                r = subprocess.run([str(rcc), f"-I{ROOT / 'cc/include'}", *incs, *defs, "-o", str(asm), c],
                                   capture_output=True, text=True)
                if r.returncode:
                    raise RuntimeError(f"rcc refused {p.relative_to(ROOT)}: " + (r.stdout + r.stderr).strip()[:400])
                r = subprocess.run([prefix + "gcc", f"-march={march}_zicsr", "-mabi=ilp32", "-c", str(asm),
                                    "-o", str(obj)], capture_output=True, text=True)
                if r.returncode:
                    raise RuntimeError(f"rcc's assembly of {p.name} does not assemble: " + r.stderr[-400:])
                new.append(str(obj))
            else:
                new.append(c)
        r = subprocess.run(new, capture_output=True, text=True)
        if r.returncode:
            raise RuntimeError("link failed: " + r.stderr[-600:])
        log.write(shlex.join(new) + "\n")
        # The rest as run_soc.build does it: binary, hex covering the RAM.
        return run_soc_finish(prefix, elf, ram_bytes)
    return build


def run_soc_finish(prefix, elf, ram_bytes):
    import struct
    binf, hexf = elf.with_suffix(".bin"), elf.with_suffix(".hex")
    subprocess.run([prefix + "objcopy", "-O", "binary", str(elf), str(binf)], check=True)
    data = binf.read_bytes()
    size = len(data)
    data += b"\0" * (ram_bytes - size)
    with hexf.open("w") as f:
        for (w,) in struct.iter_unpack("<I", data):
            f.write(f"{w:08x}\n")
    return hexf, size


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--rcc", default=str(isa.BUILD / "cc/rcc"))
    ap.add_argument("--sim-dir", default=None)
    ap.add_argument("-k", default="", help="only benchmarks whose name contains this")
    a = ap.parse_args()
    sim_dir = Path(a.sim_dir) if a.sim_dir else None
    gcc_build = run_soc.build
    logp = isa.BUILD / "cc/bench.log"
    logp.parent.mkdir(parents=True, exist_ok=True)
    failed = False
    rows = []
    with logp.open("w") as log:
        for name in benchmarks():
            if a.k not in name:
                continue
            res = {}
            for who in ("gcc", "rcc"):
                run_soc.build = gcc_build if who == "gcc" else rcc_build(a.rcc, gcc_build, log)
                # rcc's build goes into a directory of its own (run_soc.OUT is
                # where the hex files go).
                saved_out, saved_match = run_soc.OUT, run_soc.line_matches
                if who == "rcc":
                    run_soc.OUT = isa.BUILD / "cc/bench"
                    run_soc.line_matches = rcc_line_matches(saved_match)
                try:
                    _, output, size, problems = run_soc.run_program(
                        name, "verilator", max_cycles=1_000_000_000, sim_dir=sim_dir)
                except RuntimeError as e:
                    res[who] = (None, None, str(e))
                    continue
                finally:
                    run_soc.build = gcc_build
                    run_soc.OUT, run_soc.line_matches = saved_out, saved_match
                cyc = measure(name, output)
                if problems or cyc is None:
                    res[who] = (None, size, "; ".join(problems or ["no cycle count"]).replace("\n", " ")[:300])
                else:
                    res[who] = (cyc, size, None)
            g, r = res["gcc"], res["rcc"]
            label = name.replace("rvbench:", "")
            if g[2]:
                failed = True
                print(f"  {label:10} gcc's build FAILED: {g[2]}")
                continue
            if r[2]:
                if r[0] is None and r[1] is None:
                    print(f"  {label:10} gcc {g[0]:>11,} cycles; rcc: not built ({r[2]})")
                    rows.append((label, g[0], None, g[1], None))
                else:
                    failed = True
                    print(f"  {label:10} rcc's build FAILED: {r[2]}")
                continue
            print(f"  {label:10} gcc {g[0]:>11,} cycles, {g[1]:>6} bytes; rcc {r[0]:>11,} cycles, "
                  f"{r[1]:>6} bytes; {r[0] / g[0]:5.2f} times the cycles", flush=True)
            rows.append((label, g[0], r[0], g[1], r[1]))
    done = [x for x in rows if x[2]]
    if done:
        import math
        gm = math.exp(sum(math.log(x[2] / x[1]) for x in done) / len(done))
        print(f"cc-bench: {len(done)} of {len(rows)} benchmarks built by rcc, results verified on the "
              f"pipeline's RTL; rcc's code takes {gm:.2f} times gcc -O2's cycles (geometric mean)")
    sys.exit(1 if failed else 0)


if __name__ == "__main__":
    main()
