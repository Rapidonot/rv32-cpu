#!/usr/bin/env python3
"""Prove the checks can fail: inject each bug in tests/mutants.txt and
require the test suites to catch it.

Usage: scripts/run_mutants.py [--only SUBSTR] [--seeds A:B] [-j N]

For every mutant: copy rtl/ to build/mutants/<name>/rtl, apply the change, build the Verilator simulator from the copy, and run the ISA suite
(with trace comparison), the directed tests, the random difftest, and all
three again with random bus wait states. Prints which caught it. Exits
non-zero if a mutant survives them all,
or if a mutant no longer applies (the RTL changed; update tests/mutants.txt).
rtl/ itself is never modified.
"""
import argparse
import concurrent.futures as cf
import os
import shutil
import subprocess
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
CHECKS = [("isa", "isa"), ("directed", "directed-verilator"), ("random", "random-verilator"),
          ("stall", "stall-verilator")]


def parse(path):
    mutants, cur = [], None
    for raw in path.read_text().splitlines():
        if raw.startswith("== "):
            name, _, desc = raw[3:].partition(":")
            cur = {"name": name.strip(), "desc": desc.strip(), "file": "rtl/rv32_core.v"}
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
    ap.add_argument("--only", default="")
    ap.add_argument("--seeds", default="0:200")
    ap.add_argument("-j", "--jobs", type=int, default=2, help="mutants tested in parallel")
    a = ap.parse_args()
    mutants = [m for m in parse(ROOT / "tests/mutants.txt") if a.only in m["name"]]
    base = ROOT / "build/mutants"
    def one(m):
        """Returns (status, message) with status CAUGHT, SURVIVED or BROKEN."""
        work = base / m["name"]
        shutil.rmtree(work, ignore_errors=True)
        shutil.copytree(ROOT / "rtl", work / "rtl")
        target = work / m["file"]
        text = target.read_text()
        bad = [old for old, _ in m["edits"] if text.count(old) != 1]
        if bad:
            return "BROKEN", f"not exactly one match in {m['file']} for: {bad[0]}"
        for old, new in m["edits"]:
            text = text.replace(old, new)
        target.write_text(text)
        env = dict(os.environ, BUILD=str(work / "build"))
        caught = []
        try:
            return run_checks(m, work, env, caught)
        finally:
            # Simulator builds and traces are big (about 150 MB per mutant);
            # keep only the logs.
            shutil.rmtree(work / "build", ignore_errors=True)

    def run_checks(m, work, env, caught):
        for label, goal in CHECKS:
            r = subprocess.run(["make", "-C", str(ROOT), goal, f"RTL_DIR={work / 'rtl'}",
                                f"BUILD={work / 'build'}", f"SEEDS={a.seeds}"],
                               env=env, capture_output=True, text=True)
            (work / f"{label}.log").write_text(r.stdout + r.stderr)
            if r.returncode != 0:
                # A mutant that does not even build proves nothing.
                if "passed" not in r.stdout and "seeds match" not in r.stdout:
                    return "BROKEN", f"'{goal}' did not run (see {work}/{label}.log)"
                caught.append(label)
        if caught:
            return "CAUGHT", f"by {', '.join(caught):30} ({m['desc']})"
        return "SURVIVED", f"({m['desc']})"

    survivors, broken = [], []
    with cf.ThreadPoolExecutor(max_workers=a.jobs) as ex:
        for m, (status, msg) in zip(mutants, ex.map(one, mutants)):
            print(f"  {status:8} {m['name']:26} {msg}", flush=True)
            if status == "SURVIVED":
                survivors.append(m["name"])
            elif status == "BROKEN":
                broken.append(m["name"])
    n = len(mutants)
    print(f"Mutants: {n - len(survivors) - len(broken)} of {n} caught, "
          f"{len(survivors)} survived, {len(broken)} broken")
    sys.exit(1 if survivors or broken or not mutants else 0)


if __name__ == "__main__":
    main()
