#!/usr/bin/env python3
"""Run YosysHQ riscv-formal on the core ('make formal').

Usage: scripts/formal.py [--only REGEX] [--rtl DIR] [--work DIR] [-j N] [--force] [-v]

What it does:

 1. Copies formal/ (wrapper.sv, checks.cfg, reach_check.sv) and the RTL into
    cores/rv32cpu/ of a riscv-formal checkout (build/formal/riscv-formal,
    fetched by scripts/setup.sh at a fixed commit) and runs riscv-formal's
    own checks/genchecks.py there. That writes one SymbiYosys job per check.
 2. Runs every job: the design, riscv-formal's checker and its instruction
    model are turned into an and-inverter graph by yosys, with the same
    script SymbiYosys uses for its ABC engine, and `yosys-abc` runs bounded
    model checking on it (bmc3) for the number of cycles the job asks for.
    A riscv-formal check must come out with no assertion reachable.
 3. For every instruction check, a second job with formal/reach_check.sv in
    the checker's place, which must FAIL: it shows that the core can retire
    that instruction in the check cycle, so that the check in 2 was not
    empty. (This replaces riscv-formal's own "cover" job.)

Why not SymbiYosys itself: the only solvers this project could install on
its build machines are z3 (which did not finish one instruction check in
ten minutes) and ABC, and sby's ABC engine (sby 0.71 from PyPI's
yowasp-yosys) stops with a Python error (KeyError 'asserts') on the output
of the ABC that Ubuntu packages. The yosys commands below are copied from
the scripts that sby writes (design.ys, design_prep.ys, design_aiger.ys)
and the ABC command from its engine; docs/FORMAL.md has the details.

Tools: yosys and yosys-abc (one package; Ubuntu 24.04 has 0.33, which is
enough). scripts/setup.sh installs it and fetches riscv-formal.

A stamp in the work directory records the inputs (RTL, formal/, the
riscv-formal commit, this script) of the last run in which everything
passed; with unchanged inputs the run is skipped unless --force is given.

Exit status 0 only if every check passed and every reach job failed.
"""
import argparse
import concurrent.futures as cf
import hashlib
import os
import re
import shutil
import subprocess
import sys
import time
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
COMMIT = "c992aa61fdfe0846c5ed90324c596202a1c69b76"     # YosysHQ/riscv-formal, 2026-07-16
CORE = "rv32cpu"

# From sby (0.71): model/design.ys (after the job's own script),
# model/design_prep.ys and model/design_aiger.ys, in one yosys run.
MODEL = """
hierarchy -smtcheck
rename -witness
scc -select; simplemap; select -clear
memory_nordff
async2sync
chformal -assume -early
opt_clean
formalff -setundef -clk2ff -ff2anyinit -hierarchy
chformal -live -fair -cover -remove
opt_clean
check
setundef -undriven -anyseq
opt -fast
rename -witness
opt_clean
delete */t:$print
hierarchy -simcheck
formalff -assume
flatten
setundef -undriven -anyseq
setattr -unset keep
delete -output
opt -full
techmap
opt -fast
memory_map -formal
formalff -clk2ff -ff2anyinit
simplemap
dffunmap
aigmap
opt_clean
write_aiger -I -B -zinit -no-startoffset design.aig
"""


def parse_sby(path):
    """{section name: [lines]} of a .sby file."""
    sections, cur = {}, None
    for line in path.read_text().splitlines():
        if line.startswith("[") and line.endswith("]"):
            cur = sections.setdefault(line[1:-1], [])
        elif cur is not None:
            cur.append(line)
    return sections


def run_job(name, sby, work, reach, verbose):
    """Returns (name, 'PASS' | 'FAIL' | 'ERROR', detail, seconds)."""
    t0 = time.time()
    job = work / name
    shutil.rmtree(job, ignore_errors=True)
    job.mkdir(parents=True)
    s = parse_sby(sby)
    depth = int(next(l.split()[1] for l in s["options"] if l.startswith("depth ")))
    for f in filter(None, (l.strip() for l in s.get("files", []))):
        shutil.copy(f, job / Path(f).name)
    for sec, lines in s.items():
        if sec.startswith("file "):
            text = "\n".join(lines) + "\n"
            if reach:
                # The same job with this project's reach checker in place of
                # riscv-formal's instruction checker.
                text = text.replace("`define RISCV_FORMAL_CHECKER rvfi_insn_check",
                                    "`define RISCV_FORMAL_CHECKER rv32_reach_check")
                text = text.replace('`include "rvfi_insn_check.sv"', '`include "reach_check.sv"')
            (job / sec[5:]).write_text(text)
    if reach:
        shutil.copy(ROOT / "formal/reach_check.sv", job / "reach_check.sv")
    (job / "run.ys").write_text("\n".join(l for l in s["script"] if l.strip()) + "\n" + MODEL)
    r = subprocess.run(["yosys", "-q", "-l", "yosys.log", "run.ys"], cwd=job,
                       capture_output=True, text=True)
    if r.returncode != 0 or not (job / "design.aig").exists():
        return name, "ERROR", "yosys: " + (r.stderr or r.stdout).strip()[-400:], time.time() - t0
    r = subprocess.run(["yosys-abc", "-c", f"read_aiger design.aig; fold; strash; bmc3 -F {depth}"],
                       cwd=job, capture_output=True, text=True)
    (job / "abc.log").write_text(r.stdout + r.stderr)
    out = r.stdout
    if verbose:
        print(out)
    m = re.search(r"Output (\d+) of miter .* was asserted in frame (\d+)", out)
    if m:
        return name, "FAIL", f"assertion reached in cycle {m.group(2)}", time.time() - t0
    m = re.search(r"No output asserted in (\d+) frames", out)
    if m and int(m.group(1)) == depth:
        return name, "PASS", f"{depth} cycles", time.time() - t0
    return name, "ERROR", "abc: " + out.strip()[-400:], time.time() - t0


def digest(paths):
    h = hashlib.sha256(COMMIT.encode())
    for p in sorted(paths):
        h.update(p.name.encode())
        h.update(p.read_bytes())
    return h.hexdigest()


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--only", default="", metavar="REGEX", help="only jobs whose name matches")
    ap.add_argument("--rtl", default=str(ROOT / "rtl"), help="RTL directory (scripts/run_mutants.py uses this)")
    ap.add_argument("--work", default=None, help="work directory (default: $BUILD/formal)")
    ap.add_argument("-j", "--jobs", type=int, default=os.cpu_count() or 4)
    ap.add_argument("--force", action="store_true", help="run even if nothing changed since the last pass")
    ap.add_argument("-v", "--verbose", action="store_true")
    a = ap.parse_args()

    build = Path(os.environ.get("BUILD", "build"))
    build = build if build.is_absolute() else ROOT / build
    work = Path(a.work) if a.work else build / "formal"
    rf = ROOT / "build/formal/riscv-formal"
    for tool in ("yosys", "yosys-abc"):
        if not shutil.which(tool):
            sys.exit(f"error: {tool} not found; run scripts/setup.sh")
    head = subprocess.run(["git", "-C", str(rf), "rev-parse", "HEAD"], capture_output=True, text=True)
    if head.stdout.strip() != COMMIT:
        sys.exit(f"error: {rf} is not riscv-formal at {COMMIT}; run scripts/setup.sh")

    rtl = sorted(Path(a.rtl).glob("*.v"))
    inputs = rtl + sorted((ROOT / "formal").glob("*")) + [Path(__file__)]
    stamp, want = work / "passed.stamp", digest(inputs)
    if not a.only and not a.force and stamp.exists() and stamp.read_text() == want:
        print("Formal: the RTL, formal/ and riscv-formal are unchanged since the last run, "
              "in which every check passed (--force runs them again)")
        return

    # 1. the core's directory in the riscv-formal tree, and its jobs
    core = rf / "cores" / CORE
    shutil.rmtree(core, ignore_errors=True)
    (core / "rtl").mkdir(parents=True)
    for f in ("wrapper.sv", "checks.cfg"):
        shutil.copy(ROOT / "formal" / f, core / f)
    for f in rtl:
        shutil.copy(f, core / "rtl" / f.name)
    r = subprocess.run([sys.executable, "../../checks/genchecks.py"], cwd=core, capture_output=True, text=True)
    if r.returncode != 0:
        sys.exit("error: genchecks.py failed\n" + r.stdout[-1000:] + r.stderr[-1000:])
    jobs = []
    for sby in sorted((core / "checks").glob("*.sby")):
        name = sby.stem.replace("_ch0", "")
        if name == "cover":
            continue                    # replaced by the reach jobs
        jobs.append((name, sby, False))
        if name.startswith("insn_"):
            jobs.append(("reach_" + name[5:], sby, True))
    if a.only:
        jobs = [j for j in jobs if re.search(a.only, j[0])]
    if not jobs:
        sys.exit("error: no job matches")

    # 2. and 3.
    stamp.unlink(missing_ok=True)
    t0 = time.time()
    with cf.ThreadPoolExecutor(max_workers=a.jobs) as ex:
        results = list(ex.map(lambda j: run_job(j[0], j[1], work / "jobs", j[2], a.verbose), jobs))
    bad = 0
    for (name, status, detail, secs), (_, _, reach) in zip(results, jobs):
        ok = status == ("FAIL" if reach else "PASS")
        bad += not ok
        if not ok or a.verbose:
            what = ("the instruction cannot retire in the check cycle: the check is empty" if reach and status == "PASS"
                    else detail)
            print(f"  {'ok  ' if ok else 'BAD '} {name}: {status} ({what}, {secs:.0f} s)")
    checks = [r for r, j in zip(results, jobs) if not j[2]]
    reach = [r for r, j in zip(results, jobs) if j[2]]
    insn = sum(1 for r in checks if r[0].startswith("insn_"))
    print(f"Formal (riscv-formal {COMMIT[:8]}, ABC bmc3): {sum(r[1] == 'PASS' for r in checks)} of {len(checks)} "
          f"checks passed ({insn} instruction checks, {len(checks) - insn} consistency checks); "
          f"{sum(r[1] == 'FAIL' for r in reach)} of {len(reach)} instructions shown to be reachable; "
          f"{time.time() - t0:.0f} s")
    if bad:
        sys.exit(1)
    if not a.only:
        stamp.write_text(want)


if __name__ == "__main__":
    main()
