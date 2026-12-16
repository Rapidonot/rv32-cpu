#!/usr/bin/env python3
"""Prove the checks can fail: inject each bug in tests/mutants.txt and
require the test suites to catch it.

Usage: scripts/run_mutants.py [--check] [--first] [--only SUBSTR] [--match REGEX]
                              [--seeds A:B] [--os] [--lua] [--beside] [-j N]

For every mutant: copy rtl/ and soc/ to build/mutants/<name>/, apply the change, build the Verilator simulator from the copy, and run the ISA suite
(with trace comparison), the directed tests, the random difftest, and all
three again with random bus wait states. A mutant that survives all of
those is also tried on the build with the multi-cycle multiplier (`make
mulslow`), since a bug in that multiplier does not exist in the default
build, on the build without the C extension (`make norvc`) for the same
reason, on the build with supervisor and user modes and paging (`make
smode-verilator`; a mutant whose name starts with s_ is in logic only that
build has and is tried on it alone), on the benchmarks with their cycle budgets (`make bench`: a bug in
a performance feature changes no result, only how long things take), and
then on the C programs that run on the whole SoC (`make
soc-test`) and on the board design with its bootloader (`make board-test`).
A mutant whose name starts with mp_ is in what several cores on one bus need
(rtl_mp/mp_bus.v, and the lock, the snoop and mhartid in the core;
docs/MP.md) and is tried on `make mp-verilator` and then on `make mp-soc`:
a core by itself has none of it. (mp_soc_: in what the SoC with several
cores adds, tried on `make mp-soc` alone.)
A mutant of a file under soc/ is tried on those last two and on the video
device's test (`make video-test`) only: the other checks do not contain the
SoC. A mutant whose name starts with socgpu_ is in how the GPU sits in the
SoC and is tried on `make gpu-soc-test` alone (the GPU by itself has its own
mutants: tests/gpu_mutants.txt, `make gpu-mutants`), and one whose name starts
with socnpu_ is in how the neural engine sits there and is tried on `make
q-npu-soc` alone (npu-soc-test without its last, long command), with --ooo
on the out-of-order core. Prints which caught it. Exits
non-zero if a mutant survives them all,
or if a mutant no longer applies (the RTL changed; update tests/mutants.txt).
rtl/ itself is never modified.

--os asks a different question of the same mutants: does the operating
system notice? The only check is then `make os-verilator`, which boots the
kernel's test suite (os/user/ktest.c) on the SoC built from the mutated
RTL. That is not a substitute for the checks above (a kernel uses a small
part of what the core can do) and a survivor is not a failure of anything;
the count says how much of the supervisor logic the OS tests lean on.
--lua is the same with `make lua-rtl` (Lua's own tests and the Lua sessions
on the SoC built from the mutated RTL, scripts/os_lua_test.py).

Before any mutant, the unchanged RTL goes through exactly the same machinery
and must pass every check (the "baseline"). Without that, something wrong
with the machinery itself, such as a file that cannot be opened, makes every
run fail and every mutant look caught. That has happened: see PROGRESS.md,
2026-12-06, second run. With --beside the baseline runs beside the first
mutants instead (same machinery, same checks, same verdict); the results
printed before its line are to be discarded if it fails or never appears.
Every result is also appended to <build dir>/results.log as soon as it is
known (the printed lines keep the file's order and can lag).
"""
import argparse
import concurrent.futures as cf
import os
import re
import shutil
import subprocess
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
BASELINE = "baseline_unchanged"
# Tried only on what the checks above let through (they cost a build each).
EXTRA = [("mulslow", "mulslow"), ("norvc", "norvc"), ("smode", "smode-verilator"), ("soc", "soc-test"),
         ("bench", "bench"), ("board", "board-test")]
CHECKS = [("isa", "isa"), ("directed", "directed-verilator"), ("random", "random-verilator"),
          ("stall", "stall-verilator")]


def parse(path, default_file="rtl/rv32_core.v"):
    mutants, cur = [], None
    for raw in path.read_text().splitlines():
        if raw.startswith("== "):
            name, _, desc = raw[3:].partition(":")
            cur = {"name": name.strip(), "desc": desc.strip(), "file": default_file}
            mutants.append(cur)
        elif raw.startswith("@") and cur:
            cur["file"] = raw[1:].strip()
        elif raw.startswith("-") and cur:
            cur.setdefault("edits", []).append([raw[1:], None])
        elif raw.startswith("+") and cur:
            cur["edits"][-1][1] = raw[1:]
    return mutants


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--only", default="", help="only mutants whose name contains this")
    ap.add_argument("--match", default="", metavar="REGEX",
                    help="only mutants whose name matches this, e.g. '^(a|c|cx|norvc)_'")
    ap.add_argument("--first", action="store_true",
                    help="stop testing a mutant at the first check that catches it (several "
                         "times faster; the report then names only that check)")
    ap.add_argument("--check", action="store_true",
                    help="only check that every mutant still applies to the RTL; run nothing")
    ap.add_argument("--seeds", default="0:200")
    ap.add_argument("--os", action="store_true",
                    help="the only check is the operating system's test suite on the mutated RTL; "
                         "survivors are reported, not an error")
    ap.add_argument("--lua", action="store_true",
                    help="like --os, but the only check is `make lua-rtl`: Lua's tests on the mutated RTL")
    ap.add_argument("--ooo", action="store_true",
                    help="the mutants of the out-of-order core (tests/ooo_mutants.txt, in rtl_ooo/), "
                         "judged by that core's checks (`make ooo`'s parts)")
    ap.add_argument("-j", "--jobs", type=int, default=2, help="mutants tested in parallel")
    ap.add_argument("--beside", action="store_true",
                    help="run the baseline beside the first mutants instead of before them (it "
                         "is half an hour for the out-of-order core). Results are printed as "
                         "before, but mean nothing until the line about the baseline is printed: "
                         "if the baseline fails, or the run is cut off before that line, discard them")
    ap.add_argument("--sooner", default="", metavar="REGEX",
                    help="test the mutants whose name matches this before the others (the same "
                         "mutants are tested; only the order changes)")
    a = ap.parse_args()
    listed = (parse(ROOT / "tests/ooo_mutants.txt", "rtl_ooo/rv32_core.v") if a.ooo
              else parse(ROOT / "tests/mutants.txt"))
    if a.ooo:
        # How the neural engine sits in the SoC is the same text for either
        # core (soc/rv32_soc.v), and what it must do for this core's caches
        # only this core shows: those mutants of the pipeline's list too.
        listed += [m for m in parse(ROOT / "tests/mutants.txt") if m["name"].startswith("socnpu_")]
    mutants = [m for m in listed if a.only in m["name"] and re.search(a.match, m["name"])]
    if a.sooner:
        mutants.sort(key=lambda m: not re.search(a.sooner, m["name"]))  # stable: file order within each half
    # Every mutant must still apply: each of its fragments exactly once in
    # its file. RTL changes break that silently otherwise (it has happened:
    # PROGRESS.md, 2026-12-06, third run). --check does only this; it is
    # quick and part of `make check`.
    stale = [(m["name"], m["file"], old) for m in mutants for old, _ in m.get("edits", [])
             if (ROOT / m["file"]).read_text().count(old) != 1]
    for name, file, old in stale:
        print(f"  BROKEN   {name}: not exactly one match in {file} for: {old}")
    if a.check:
        print(f"Mutants: {len(mutants) - len({n for n, _, _ in stale})} of {len(mutants)} apply to the RTL as it is")
        sys.exit(1 if stale or not mutants else 0)
    if stale:
        sys.exit("error: update tests/mutants.txt first (the meaning of each mutant must stay the same)")
    base = ROOT / ("build/mutants_lua" if a.lua else "build/mutants_os" if a.os else
                   "build/mutants_ooo" if a.ooo else "build/mutants")
    def one(m):
        """Returns (status, message) with status CAUGHT, SURVIVED or BROKEN."""
        work = base / m["name"]
        shutil.rmtree(work, ignore_errors=True)
        shutil.copytree(ROOT / "rtl", work / "rtl")
        shutil.copytree(ROOT / "soc", work / "soc")
        shutil.copytree(ROOT / "gpu/rtl", work / "gpu/rtl")
        shutil.copytree(ROOT / "rtl_mp", work / "rtl_mp")
        if a.ooo:
            shutil.copytree(ROOT / "rtl_ooo", work / "rtl_ooo")
        target = work / m["file"]
        text = target.read_text()
        bad = [old for old, _ in m.get("edits", []) if text.count(old) != 1]
        if bad:
            return "BROKEN", f"not exactly one match in {m['file']} for: {bad[0]}"
        for old, new in m.get("edits", []):
            text = text.replace(old, new)
        target.write_text(text)
        env = dict(os.environ, BUILD=str(work / "build"))
        if a.first:
            # (scripts/run_mp.py: stop at the first program that fails.)
            env["MP_FIRST"] = "1"
        caught = []
        try:
            return run_checks(m, work, env, caught)
        finally:
            # Simulator builds and traces are big (about 150 MB per mutant);
            # keep only the logs.
            shutil.rmtree(work / "build", ignore_errors=True)

    def run_checks(m, work, env, caught):
        checks = CHECKS + EXTRA
        if m["file"].startswith("soc/"):
            checks = [("soc", "soc-test"), ("video", "video-test"), ("board", "board-test")]
        if m["name"].startswith("socgpu_"):
            # How the GPU sits in the SoC: only this check has a GPU that draws.
            checks = [("gpusoc", "gpu-soc-test")]
        if m["name"].startswith("s_"):
            # Logic that exists only with SUPERVISOR = 1: no other build has it.
            checks = [("smode", "smode-verilator")]
        if m["name"].startswith("mp_") and not a.ooo:
            # (The out-of-order core's mp_ entries are its multiplier's.)
            # Several cores on one bus (docs/MP.md): a core that is alone
            # has none of this, so only the testbench of several can tell.
            checks = [("mp", "mp-verilator"), ("mpsoc", "mp-soc")]
            if m["name"].startswith("mp_soc_"):
                # What the SoC with several cores adds (the timer block
                # per hart, the cores' numbers): only sw/mpsoc runs on it.
                checks = [("mpsoc", "mp-soc")]
        if a.ooo:
            # The out-of-order core: its build takes the place of the
            # pipeline's in the same goals (OOO=1 below). Not the board:
            # the board designs are the pipeline's. The benchmarks are
            # held to that core's own budgets, and come before the C
            # programs on the SoC: a bug that only costs time is caught
            # there in a minute, and the SoC's programs take ten on Icarus.
            checks = CHECKS + [("mulslow", "mulslow"), ("norvc", "norvc"), ("smode", "smode-verilator"),
                               ("rob64", "ooo-rob64"), ("late", "ooo-late"), ("mulp", "ooo-mulp"), ("memlat", "ooo-memlat"), ("bench", "ooo-bench"), ("soc", "soc-test")]
            if m["name"].startswith("l2_"):
                # The second-level cache: only builds with OOO_L2=1 have it
                # (the cache by itself and the core with it; then the
                # benchmarks' budgets with it).
                checks = [("l2", "ooo-l2"), ("bench", "ooo-bench")]
            if m["name"].startswith("l2s_"):
                # A second level the cores share: only builds with
                # OOO_L2S have it (the cache and the model of its two
                # latencies by themselves, then several cores with it).
                checks = [("l2s", "ooo-l2s")]
            if m["name"].startswith("xmp_"):
                # Several of this core on one bus (docs/OOO.md, "Several
                # of this core"): a core that is alone has none of it.
                # (Then with a memory that answers late: an answer that
                # another core's write overtakes exists only there. Last
                # the parallel workload's speed-up on four: a bug that
                # only makes several cores slower is caught by its bound.)
                checks = [("mp", "mp-verilator"), ("mplat", "ooo-mp-lat"), ("par", "ooo-mp-par")]
            if m["name"].startswith("s_"):
                # ... and with a memory that takes its time: only then are
                # several fetches under way together (Makefile).
                checks = [("smode", "smode-verilator"), ("smode-memlat", "ooo-smode-memlat")]
        if m["name"].startswith("pe_soc_"):
            # Fast cores and small cores in one SoC (roadmap X11): only
            # this check builds a machine with both.
            checks = [("pesoc", "pe-soc")]
        if m["name"].startswith("socnpu_"):
            # How the neural engine sits in the SoC (roadmap X14): only
            # this check has an engine at work, on either core.
            checks = [("npusoc", "q-npu-soc")]
        if a.os:
            checks = [("os", "os-verilator")]
        if a.lua:
            checks = [("lua", "lua-rtl")]
        for label, goal in checks:
            later = (label, goal) in EXTRA or (a.ooo and (label, goal) not in CHECKS)
            if later and caught and not m["name"].endswith(BASELINE):
                break
            r = subprocess.run(["make", "-C", str(ROOT), goal, f"RTL_DIR={work / 'rtl'}",
                                f"SOC_DIR={work / 'soc'}", f"GPU_DIR={work / 'gpu/rtl'}", f"MP_DIR={work / 'rtl_mp'}",
                                f"BUILD={work / 'build'}", f"SEEDS={a.seeds}", "OS_MAX_CYCLES=120000000"] +
                               (["OOO=1", f"OOO_DIR={work / 'rtl_ooo'}"] if a.ooo else []),
                               env=env, capture_output=True, text=True)
            # Traces are most of what a check leaves behind (hundreds of MB
            # per mutant) and nobody reads them once it has been judged.
            for pattern in ("*.trace", "*.irqlog"):
                for f in (work / "build").rglob(pattern):
                    f.unlink(missing_ok=True)
            (work / f"{label}.log").write_text(r.stdout + r.stderr)
            # Failures of the machinery are not catches.
            # (TimeoutExpired: a check script gave up waiting for a simulator.
            # On a loaded machine that happens to a core with nothing wrong
            # with it, and it was once counted as a catch: PROGRESS.md,
            # 2026-12-08, sixteenth run.)
            for sign in ("cannot open", "BUILD_ERROR", "NO_RESULT", "HOST_TIMEOUT", "missing +hex",
                         "log missing", "trace file missing", "No space left", "TimeoutExpired"):
                if sign in r.stdout + r.stderr:
                    return "BROKEN", f"'{goal}' hit an infrastructure error: {sign} (see {work}/{label}.log)"
            if r.returncode != 0:
                # A mutant that does not even build proves nothing.
                # ("L2 FAIL": the second-level cache's own test, `make
                # ooo-l2`, ran and found a fault; without it every l2_
                # mutant that test catches was called BROKEN. "mpsoc (":
                # `make mp-soc`'s own count of runs and failures; without it
                # the five mp_soc_ mutants were BROKEN, fifty-sixth run.
                # "speed-up with ": scripts/os_par.py's figures, `make
                # ooo-mp-par`; without it xmp_cache_place_emptied, which
                # only that target's bounds catch, was BROKEN.)
                if not any(sign in r.stdout for sign in ("passed", "seeds match", "MEMLAT", "SoC program", "Dhrystone", "Board, ", "Video test", "OS ktest", "Lua s", "GPU in the SoC", "Tests of several harts", "L2 FAIL", "pe-soc (", "mpsoc (", "speed-up with ")):
                    return "BROKEN", f"'{goal}' did not run (see {work}/{label}.log)"
                caught.append(label)
                if a.first:
                    break
        if caught:
            return "CAUGHT", f"by {', '.join(caught):30} ({m['desc']})"
        return "SURVIVED", f"({m['desc']})"

    # (When only socgpu_ mutants are asked for, the baseline goes through
    # their one check and no other.)
    gpu_only = bool(mutants) and all(m["name"].startswith("socgpu_") for m in mutants)
    # (And the same for mp_ mutants and theirs.)
    mp_only = not a.ooo and bool(mutants) and all(m["name"].startswith("mp_") for m in mutants)
    # (And for the out-of-order core's xmp_ mutants: several of that core.)
    xmp_only = a.ooo and bool(mutants) and all(m["name"].startswith("xmp_") for m in mutants)
    npu_only = bool(mutants) and all(m["name"].startswith("socnpu_") for m in mutants)
    # (And for the SoC of two kinds of core.)
    pe_only = bool(mutants) and all(m["name"].startswith("pe_soc_") for m in mutants)
    base_m = {"name": "pe_soc_" + BASELINE if pe_only else "socnpu_" + BASELINE if npu_only else
                      "socgpu_" + BASELINE if gpu_only else "mp_" + BASELINE if mp_only else
                      "xmp_" + BASELINE if xmp_only else BASELINE,
              "desc": "the RTL as it is",
              "file": "rtl_ooo/rv32_core.v" if a.ooo else "rtl/rv32_core.v"}

    def judge_baseline(status, msg):
        if status != "SURVIVED":
            sys.stdout.flush()
            # os._exit: the mutants still running in other threads would
            # otherwise be waited for, and their results mean nothing now.
            print(f"error: the unchanged RTL does not pass in the mutant machinery: {status} {msg}\n"
                  f"       (logs in {base / BASELINE}); no mutant result would mean anything"
                  + ("\n       DISCARD every result printed above" if a.beside else ""),
                  file=sys.stderr, flush=True)
            os._exit(1)
        print(f"  baseline: the unchanged RTL passes every check here", flush=True)

    if not a.beside:
        judge_baseline(*one(base_m))
    else:
        print("  (--beside: the lines below mean nothing until the baseline's line is printed)", flush=True)

    # Every result is also appended to results.log the moment it is known:
    # the lines printed here come in the file's order, so one slow mutant
    # holds back the lines of the quick ones behind it, and a run that is
    # cut off would lose them.
    base.mkdir(parents=True, exist_ok=True)
    results = open(base / "results.log", "a")
    results.write(f"# run: {' '.join(sys.argv[1:])}\n")
    results.flush()

    def logged(m):
        status, msg = one(m)
        results.write(f"  {status:8} {m['name']:26} {msg}\n")
        results.flush()
        return status, msg

    survivors, broken = [], []
    with cf.ThreadPoolExecutor(max_workers=a.jobs) as ex:
        base_f = ex.submit(logged, base_m) if a.beside else None  # first in the queue
        for m, (status, msg) in zip(mutants, ex.map(logged, mutants)):
            if base_f and base_f.done():
                judge_baseline(*base_f.result())
                base_f = None
            print(f"  {status:8} {m['name']:26} {msg}", flush=True)
            if status == "SURVIVED":
                survivors.append(m["name"])
            elif status == "BROKEN":
                broken.append(m["name"])
        if base_f:
            judge_baseline(*base_f.result())
    n = len(mutants)
    print(f"Mutants: {n - len(survivors) - len(broken)} of {n} caught, "
          f"{len(survivors)} survived, {len(broken)} broken")
    if a.os or a.lua:
        print("  (with --os and --lua a survivor is information, not a failure)")
        sys.exit(1 if broken or not mutants else 0)
    sys.exit(1 if survivors or broken or not mutants else 0)


if __name__ == "__main__":
    main()
