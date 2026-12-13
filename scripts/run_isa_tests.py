#!/usr/bin/env python3
"""Build and run the official riscv-tests ISA suites against the core.

Usage: scripts/run_isa_tests.py [--sim verilator|iverilog|ref] [--diff]
                                [--stall SEED] [--only SUBSTR] [-v]

Reads tests/isa_suites.txt and tests/isa_skip.txt. Exits non-zero if any
selected test does not PASS. Writes build/isa_results_<sim>.json.

  --sim ref   run the tests on the reference model (ref/rv32_ref.c) instead
              of the RTL
  --diff      also run every test on the reference model and require the
              RTL's retire trace and RESULT line to match it exactly
  --stall N   N != 0: the testbench inserts pseudo-random wait states on both
              buses (seed N); results and traces must not change
  --try-suite SUITE
              run a suite that is not in tests/isa_suites.txt yet, e.g.
              "--try-suite rv32mi", to see which of its tests pass
"""
import argparse
import concurrent.futures as cf
import hashlib
import json
import os
import shutil
import struct
import subprocess
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import difftest  # noqa: E402

ROOT = Path(__file__).resolve().parent.parent
ISA = ROOT / "third_party/riscv-tests/isa"
ENV = {"p": ROOT / "third_party/riscv-tests/env/p",
       "v": ROOT / "third_party/riscv-tests/env/v"}
LINK = ROOT / "third_party/riscv-tests/env/p/link.ld"
# The `v` environment (a small kernel that runs the test in user mode under
# Sv32 paging, env/v/vm.c) is C: it is compiled with every test. Its two
# standard headers come from tests/env_v, the toolchain having no C library.
ENV_V_INC = ROOT / "tests/env_v"
BUILD = Path(os.environ.get("BUILD", ROOT / "build")).resolve()
# RVC=0 in the environment: the simulator in BUILD was built without the C
# extension (make norvc). The reference model is told to behave the same,
# and tests that need C are left out.
RVC = int(os.environ.get("RVC", "1"))
NEEDS_C = {"rv32uc"}
# SMODE=1 in the environment: the simulator in BUILD has supervisor and user
# modes and paging (make smode). The reference model is told the same, and
# only then do the supervisor tests and the `v` environment run.
SMODE = int(os.environ.get("SMODE", "0"))
NEEDS_S = {"rv32si"}
PREFIXES = ["riscv64-unknown-elf-", "riscv64-elf-", "riscv32-unknown-elf-",
            "riscv32-elf-", "riscv-none-elf-", "riscv64-linux-gnu-"]


def find_prefix():
    env = os.environ.get("RISCV_PREFIX")
    if env:
        return env
    for p in PREFIXES:
        if shutil.which(p + "gcc"):
            return p
    sys.exit("error: no RISC-V gcc found (set RISCV_PREFIX or run scripts/setup.sh)")


def read_list(path):
    rows = []
    for line in path.read_text().splitlines():
        line = line.split("#", 1)[0].strip()
        if line:
            rows.append(line.split(None, 2))
    return rows


def build(prefix, suite, env, march, src):
    name = src.stem
    out = BUILD / "isa" / (suite if env == "p" else f"{suite}-{env}")
    out.mkdir(parents=True, exist_ok=True)
    elf, binf, hexf = out / f"{name}.elf", out / f"{name}.bin", out / f"{name}.hex"
    cmd = [prefix + "gcc", f"-march={march}", "-mabi=ilp32", "-static",
           "-mcmodel=medany", "-fvisibility=hidden", "-nostdlib", "-nostartfiles",
           f"-I{ENV[env]}", f"-I{ROOT / 'third_party/riscv-tests/env'}",
           f"-I{ISA / 'macros/scalar'}"]
    if env == "v":
        # As riscv-tests' own Makefile builds them; ENTROPY (which pages the
        # kernel hands out, in which order) is a hash of the test's name.
        entropy = hashlib.md5(f"{suite}-v-{name}".encode()).hexdigest()[:7]
        cmd += [f"-DENTROPY=0x{entropy}", "-std=gnu99", "-O2", "-ffreestanding",
                f"-I{ENV_V_INC}", f"-T{ENV['v'] / 'link.ld'}",
                str(ENV["v"] / "entry.S"), str(ENV["v"] / "vm.c"), str(ENV["v"] / "string.c")]
    else:
        cmd += [f"-T{LINK}"]
    cmd += [str(src), "-o", str(elf)]
    r = subprocess.run(cmd, capture_output=True, text=True)
    if r.returncode != 0 and "_z" in march:
        # Older toolchains do not know the Zicsr/Zifencei names; retry without.
        cmd[1] = "-march=" + march.split("_z")[0]
        r = subprocess.run(cmd, capture_output=True, text=True)
    if r.returncode != 0:
        return None, None, "BUILD_ERROR " + r.stderr.strip().splitlines()[-1]
    subprocess.run([prefix + "objcopy", "-O", "binary", str(elf), str(binf)], check=True)
    data = binf.read_bytes()
    data += b"\0" * (-len(data) % 4)
    with hexf.open("w") as f:
        for (w,) in struct.iter_unpack("<I", data):
            f.write(f"{w:08x}\n")
    nm = subprocess.run([prefix + "nm", str(elf)], capture_output=True, text=True, check=True)
    tohost = next((l.split()[0] for l in nm.stdout.splitlines() if l.endswith(" tohost")), None)
    if tohost is None:
        return None, None, "BUILD_ERROR no tohost symbol"
    if env == "v":
        # The kernel writes tohost through its own mapping of RAM, the top
        # megapage (pa2kva in env/v/vm.c), and the retire trace shows
        # virtual addresses.
        tohost = f"{(int(tohost, 16) - 0x80000000 - 0x400000) & 0xffffffff:08x}"
    return hexf, tohost[-8:], None


def run(sim, hexf, tohost, max_cycles, trace=None, stall=0, irq=0, irqlog=None):
    args = [f"+hex={hexf}", f"+tohost={tohost}", f"+max_cycles={max_cycles}"]
    if trace:
        args.append(f"+trace={trace}")
    if irqlog:
        # Written by the testbench, read by the reference model: when
        # interrupts were raised and taken (see ref/rv32_ref.c).
        args.append(f"+irqlog={irqlog}")
    if irq and sim != "ref":
        args.append(f"+irq={irq}")          # random interrupt requests, see tb/tb_top.v
    if stall and sim != "ref":
        args.append(f"+stall={stall}")      # random bus wait states, see tb/tb_top.v
    if sim == "ref" and not RVC:
        args.append("+rvc=0")
    if sim == "ref" and SMODE:
        args.append("+smode=1")
    if sim == "verilator":
        cmd = [str(BUILD / "sim/Vtb_top")] + args
    elif sim == "ref":
        cmd = [str(BUILD / "ref/rv32_ref")] + args
    else:
        cmd = ["vvp", "-n", str(BUILD / "sim_iverilog/tb.vvp")] + args
    try:
        # What bounds a test is +max_cycles. This limit is only against a
        # simulator that hangs, and must be far above what the longest test
        # takes on a busy machine: at 300 seconds rv32ui-v/st_ld under
        # Icarus on the out-of-order core (36,280 cycles, two minutes on a
        # free machine) ran into it in the thirty-seventh and thirty-eighth
        # runs with nothing wrong, and failed the gate.
        r = subprocess.run(cmd, capture_output=True, text=True, timeout=1200)
    except subprocess.TimeoutExpired:
        return "HOST_TIMEOUT"
    for line in r.stdout.splitlines():
        if line.startswith("RESULT "):
            return line[len("RESULT "):].strip()
    return "NO_RESULT " + (r.stdout + r.stderr).strip()[-200:]


def run_diff(sim, hexf, tohost, max_cycles, stall=0, irq=0):
    """Run on the RTL and on the reference model; return (result, diff) where
    diff is None when RESULT line and retire trace both match. The reference
    model takes interrupts where the RTL run's interrupt log says the RTL
    did, and checks that each was legal."""
    base = str(hexf)[:-len(".hex")]
    tag = f"{sim}-stall" if stall else sim
    dut_tr, ref_tr = f"{base}.{tag}.trace", f"{base}.{tag}-ref.trace"
    irqlog = f"{base}.{tag}.irqlog"
    for stale in (dut_tr, ref_tr, irqlog):
        if os.path.exists(stale):
            os.remove(stale)
    res = run(sim, hexf, tohost, max_cycles, dut_tr, stall, irq, irqlog)
    if not os.path.exists(irqlog):
        return res, "interrupt log missing"
    ref = run("ref", hexf, tohost, max_cycles, ref_tr, irqlog=irqlog)
    if difftest.result_key(res) != difftest.result_key(ref):
        return res, f"RESULT differs: {sim}='{res}' ref='{ref}'"
    if not (os.path.exists(dut_tr) and os.path.exists(ref_tr)):
        return res, "trace file missing"
    return res, difftest.compare(dut_tr, ref_tr)


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--sim", default="verilator", choices=["verilator", "iverilog", "ref"])
    ap.add_argument("--diff", action="store_true")
    ap.add_argument("--stall", type=int, default=0, metavar="SEED",
                    help="non-zero: random bus wait states with this seed")
    ap.add_argument("--only", default="")
    ap.add_argument("--try-suite", default="", metavar="SUITE",
                    help="run this suite (p environment) instead of those in "
                         "tests/isa_suites.txt, to see how far a suite that "
                         "is not in the gate yet gets")
    ap.add_argument("--try-env", default="p", choices=["p", "v"])
    ap.add_argument("--try-march", default="rv32i_zicsr_zifencei")
    ap.add_argument("--max-cycles", type=int, default=2_000_000)
    ap.add_argument("-v", "--verbose", action="store_true")
    a = ap.parse_args()

    prefix = find_prefix()
    skips = {row[0]: " ".join(row[1:]) for row in read_list(ROOT / "tests/isa_skip.txt")}
    jobs = []
    suites = read_list(ROOT / "tests/isa_suites.txt")
    if a.try_suite:
        suites = [(a.try_suite, a.try_env, a.try_march)]
    for suite, env, march in suites:
        if suite in NEEDS_C and not RVC:
            print(f"  (suite {suite} needs the C extension: not run on this build)")
            continue
        if (suite in NEEDS_S or env == "v") and not SMODE:
            continue    # supervisor mode and paging: 'make smode' runs them
        for src in sorted((ISA / suite).glob("*.S")):
            tid = f"{suite}/{src.stem}" if env == "p" else f"{suite}-{env}/{src.stem}"
            if a.only in tid:
                jobs.append((tid, suite, env, march, src))

    def one(job):
        tid, suite, env, march, src = job
        if tid in skips:
            return tid, "SKIP " + skips[tid]
        hexf, tohost, err = build(prefix, suite, env, march, src)
        if err:
            return tid, err
        if a.diff and a.sim != "ref":
            res, diff = run_diff(a.sim, hexf, tohost, a.max_cycles, a.stall)
            if diff:
                return tid, "TRACE_MISMATCH " + diff
            return tid, res
        return tid, run(a.sim, hexf, tohost, a.max_cycles, stall=a.stall)

    with cf.ThreadPoolExecutor(max_workers=os.cpu_count() or 4) as ex:
        results = dict(ex.map(one, jobs))

    counts = {"PASS": 0, "SKIP": 0, "FAIL": 0}
    for tid in sorted(results):
        res = results[tid]
        kind = "PASS" if res.startswith("PASS") else "SKIP" if res.startswith("SKIP") else "FAIL"
        counts[kind] += 1
        if a.verbose or kind != "PASS":
            print(f"  {kind:4} {tid:28} {res[5:] if kind == 'SKIP' else res}")
    BUILD.mkdir(exist_ok=True)
    (BUILD / f"isa_results_{a.try_suite + '_' if a.try_suite else ''}{a.sim}{'_stall' if a.stall else ''}.json").write_text(json.dumps(
        {"sim": a.sim, "counts": counts, "results": results}, indent=1, sort_keys=True))
    label = a.sim + (" vs ref, traces compared" if a.diff and a.sim != "ref" else "")
    label += ", random bus stalls" if a.stall else ""
    label += "" if RVC else ", core without C"
    label += ", core with S and U modes" if SMODE else ""
    print(f"ISA tests ({label}): {counts['PASS']} passed, {counts['FAIL']} failed, "
          f"{counts['SKIP']} skipped, {len(results)} total")
    if not results:
        sys.exit("error: no tests selected")
    sys.exit(1 if counts["FAIL"] else 0)


if __name__ == "__main__":
    main()
