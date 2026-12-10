#!/usr/bin/env python3
"""Prove rcc's test can fail: put each bug of tests/cc_mutants.txt into a
copy of cc/, build it, and require scripts/cc_test.py to fail with it.

Usage: scripts/cc_mutants.py [--check] [--only SUBSTR] [-j N]

--check only verifies that every mutant still applies to cc/ (each "-"
fragment occurs exactly once in its file); `make cc-test` runs that.

Before the mutants, the unchanged cc/ goes through the same machinery and
must pass (the baseline): otherwise a broken runner would make every
mutant look caught. cc/ itself is never modified. Exits non-zero if a
mutant survives or no longer applies.
"""
import argparse
import concurrent.futures as cf
import shutil
import subprocess
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
sys.path.insert(0, str(ROOT / "scripts"))
import run_isa_tests as isa  # noqa: E402

LIST = ROOT / "tests/cc_mutants.txt"
WORK = isa.BUILD / "cc_mutants"
SRCS = ["lex.c", "parse.c", "gen.c", "opt.c", "main.c"]


def read_mutants():
    muts, cur = [], None
    for line in LIST.read_text().splitlines():
        if line.startswith("== "):
            name, _, what = line[3:].partition(":")
            cur = {"name": name.strip(), "what": what.strip(), "file": "cc/gen.c", "minus": [], "plus": []}
            muts.append(cur)
        elif cur is None or line.startswith("#") or not line.strip():
            continue
        elif line.startswith("@"):
            cur["file"] = line[1:].strip()
        elif line.startswith("-"):
            cur["minus"].append(line[1:])
        elif line.startswith("+"):
            cur["plus"].append(line[1:])
    for m in muts:
        if not m["minus"] or not m["plus"]:
            sys.exit(f"error: {m['name']}: needs '-' and '+' lines")
    return muts


def apply(m, text):
    """The mutated text, or an error message."""
    # The "-" lines are one fragment of consecutive lines, which must
    # occur once as a whole; the "+" lines replace it.
    old = "\n".join(m["minus"])
    new = "\n".join(m["plus"])
    n = text.count(old)
    if n != 1:
        return None, f"{m['name']}: its fragment occurs {n} times in {m['file']}"
    return text.replace(old, new), None


def build(name, m=None):
    d = WORK / name
    if d.exists():
        shutil.rmtree(d)
    shutil.copytree(ROOT / "cc", d / "cc")
    if m:
        f = d / m["file"]
        text, err = apply(m, f.read_text())
        if err:
            return None, err
        f.write_text(text)
    exe = d / "rcc"
    r = subprocess.run(["cc", "-std=c99", "-O2", "-w", "-o", str(exe)] + [str(d / "cc" / s) for s in SRCS],
                       capture_output=True, text=True)
    if r.returncode:
        return None, "build failed: " + r.stderr[-500:]
    return exe, None


REF = []


def judge(name, m):
    exe, err = build(name, m)
    if err:
        return name, "build", err
    try:
        r = subprocess.run([sys.executable, str(ROOT / "scripts/cc_test.py"), "--rcc", str(exe), "--out", str(exe.parent / "tests"), *REF],
                           capture_output=True, text=True, timeout=900)
    except subprocess.TimeoutExpired:
        # A hang is a failure of the test, but say so rather than count it silently.
        return name, "caught", "timeout (cc_test.py ran over 15 minutes)"
    fails = [l for l in r.stdout.splitlines() if l.startswith("FAIL")]
    if r.returncode == 0:
        return name, "survived", ""
    if not fails:
        return name, "error", (r.stdout + r.stderr)[-800:]
    return name, "caught", fails[0][:200]


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--check", action="store_true")
    ap.add_argument("--only")
    ap.add_argument("-j", type=int, default=4)
    ap.add_argument("--ref", help="the reference model to use (default: cc_test.py's)")
    a = ap.parse_args()
    muts = read_mutants()
    if a.ref:
        REF[:] = ["--ref", a.ref]
    if a.only:
        muts = [m for m in muts if a.only in m["name"]]
    bad = 0
    for m in muts:
        _, err = apply(m, (ROOT / m["file"]).read_text())
        if err:
            print("DOES NOT APPLY", err)
            bad += 1
    if a.check:
        print(f"cc mutants: {len(muts) - bad} of {len(muts)} apply")
        return 1 if bad else 0
    if bad:
        return 1
    WORK.mkdir(parents=True, exist_ok=True)
    name, verdict, detail = judge("baseline_unchanged", None)
    if verdict != "survived":
        print(f"baseline: the unchanged compiler does not pass: {verdict} {detail}")
        return 1
    print("baseline: the unchanged compiler passes")
    caught = 0
    problems = 0
    with cf.ThreadPoolExecutor(a.j) as ex:
        for name, verdict, detail in ex.map(lambda m: judge(m["name"], m), muts):
            if verdict == "caught":
                caught += 1
                print(f"caught   {name}: {detail}")
            else:
                problems += 1
                print(f"{verdict.upper():8} {name} {detail}")
    print(f"cc mutants: {caught} of {len(muts)} caught")
    return 1 if problems else 0


if __name__ == "__main__":
    sys.exit(main())
