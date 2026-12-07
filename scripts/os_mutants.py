#!/usr/bin/env python3
"""Prove the operating system's tests can fail: inject each bug in
tests/os_mutants.txt and require the kernel test suite to catch it.

Usage: scripts/os_mutants.py [--only SUBSTR] [--check] [-j N]

For every mutant: copy os/ to build/os_mutants/<name>/os, apply the change,
build the image (scripts/run_os.py) and boot it on the reference model with
os/tests/ktest.input typed. The mutant is caught if the console output
differs from os/tests/ktest.expected or the system does not shut down
within the instruction limit; one that does not compile is an error in the
list. Exits non-zero if a
mutant survives or no longer applies. os/ itself is never modified.

Before any mutant the unchanged copy goes through the same machinery and
must pass (the "baseline"): otherwise something wrong with the machinery
would make every mutant look caught.
"""
import argparse
import concurrent.futures as cf
import shutil
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import run_isa_tests as isa  # noqa: E402
import run_mutants  # noqa: E402
import run_os as os_build  # noqa: E402

ROOT = isa.ROOT
BASELINE = "baseline_unchanged"
MAX_INSNS = 150_000_000      # the unchanged suite takes about 25 million


def try_mutant(m):
    """Returns (name, verdict, detail): verdict is 'caught', 'survived' or 'error'."""
    work = isa.BUILD / "os_mutants" / m["name"]
    shutil.rmtree(work, ignore_errors=True)
    shutil.copytree(ROOT / "os", work / "os")
    for old, new in m.get("edits", []):
        path = work / m["file"]
        text = path.read_text()
        if text.count(old) != 1:
            return m["name"], "error", f"{old!r} occurs {text.count(old)} times in {m['file']}"
        path.write_text(text.replace(old, new))
    try:
        hexf, _ = os_build.build("ktest", os_build.DEFAULT_RAM, OS=work / "os", out=work / "build")
    except os_build.BuildError as e:
        return m["name"], "error", "does not build: " + str(e)[-400:]
    typed = (ROOT / "os/tests/ktest.input").read_text().strip()
    result, output = os_build.run(hexf, "ref", typed, MAX_INSNS, os_build.DEFAULT_RAM)
    problems = os_build.compare(output, (ROOT / "os/tests/ktest.expected").read_text())
    if not result.startswith("RESULT EXIT"):
        problems.insert(0, result)
    shutil.rmtree(work, ignore_errors=True)
    return m["name"], ("caught" if problems else "survived"), (problems[0] if problems else "")


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--only", default="")
    ap.add_argument("--check", action="store_true", help="only check that every mutant still applies")
    ap.add_argument("-j", "--jobs", type=int, default=4)
    a = ap.parse_args()
    mutants = run_mutants.parse(ROOT / "tests/os_mutants.txt")
    for m in mutants:
        if m["file"] == "rtl/rv32_core.v":
            sys.exit(f"error: mutant {m['name']} names no file")
        text = (ROOT / m["file"]).read_text()
        for old, new in m.get("edits", []):
            if text.count(old) != 1 or new is None:
                sys.exit(f"error: mutant {m['name']} does not apply: {old!r} occurs {text.count(old)} times in {m['file']}")
    if a.check:
        print(f"OS mutants: all {len(mutants)} apply")
        return
    mutants = [m for m in mutants if a.only in m["name"]]

    name, verdict, detail = try_mutant({"name": BASELINE, "file": "os/kernel/vm.c"})
    if verdict != "survived":
        sys.exit(f"error: the unchanged system does not pass in the mutant machinery: {detail}")
    bad = 0
    with cf.ThreadPoolExecutor(a.jobs) as ex:
        for name, verdict, detail in ex.map(try_mutant, mutants):
            print(f"  {verdict:8} {name}" + (f": {detail[:150]}" if detail else ""), flush=True)
            bad += verdict != "caught"
    print(f"OS mutants: {len(mutants) - bad} of {len(mutants)} caught by the kernel tests (on the reference model)")
    sys.exit(1 if bad else 0)


if __name__ == "__main__":
    main()
