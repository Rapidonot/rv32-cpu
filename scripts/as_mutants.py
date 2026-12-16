#!/usr/bin/env python3
"""Prove the assembler's tests can fail: put each bug of tests/as_mutants.txt
into a copy of os/bin/as.c and require scripts/as_test.py to fail with it.

Usage: scripts/as_mutants.py [--check] [--only SUBSTR]

--check only verifies that every mutant still applies to os/bin/as.c (its
"-" fragment occurs exactly once); the gates run that.

A bug is tried on the host's half (as_test.py --as-src: the bytes against
the GNU assembler's on rcc's assembly of 52 files). A bug marked "@os" is
one that half cannot see, because it assembles without the library: it must
pass there (said if not) and is judged by the half inside the operating
system in its short form (as_test.py --os --short --as-src: the copy is
/bin/as there). Before the mutants the unchanged as.c goes through both
(the baseline): otherwise a broken runner would make every mutant look
caught. One after another: both halves build in directories of their own.
os/bin/as.c itself is never modified. Exits non-zero if a mutant survives,
no longer applies, or the test broke without a FAIL line.
"""
import argparse
import subprocess
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
sys.path.insert(0, str(ROOT / "scripts"))
import run_isa_tests as isa  # noqa: E402

LIST = ROOT / "tests/as_mutants.txt"
SRC = ROOT / "os/bin/as.c"
WORK = isa.BUILD / "as_mutants"


def read_mutants():
    muts, cur = [], None
    for line in LIST.read_text().splitlines():
        if line.startswith("== "):
            name, _, what = line[3:].partition(":")
            cur = {"name": name.strip(), "what": what.strip(), "os": False, "minus": [], "plus": []}
            muts.append(cur)
        elif cur is None or line.startswith("#") or not line.strip():
            continue
        elif line.strip() == "@os":
            cur["os"] = True
        elif line.startswith("-"):
            cur["minus"].append(line[1:])
        elif line.startswith("+"):
            cur["plus"].append(line[1:])
        else:
            sys.exit(f"error: {LIST.name}: {line!r}")
    for m in muts:
        if not m["minus"] or not m["plus"]:
            sys.exit(f"error: {m['name']}: needs '-' and '+' lines")
    if len({m["name"] for m in muts}) != len(muts):
        sys.exit("error: two mutants of one name")
    return muts


def apply(m, text):
    old, new = "\n".join(m["minus"]), "\n".join(m["plus"])
    n = text.count(old)
    if n != 1:
        return None, f"{m['name']}: its fragment occurs {n} times in os/bin/as.c"
    return text.replace(old, new), None


def test(src, in_os):
    """(verdict, detail) of one half of as_test.py with this source."""
    cmd = [sys.executable, str(ROOT / "scripts/as_test.py"), "--as-src", str(src)]
    if in_os:
        cmd += ["--os", "--short"]
    try:
        r = subprocess.run(cmd, capture_output=True, text=True, timeout=900)
    except subprocess.TimeoutExpired:
        return "caught", "timeout (as_test.py ran over 15 minutes)"
    fails = [l for l in r.stdout.splitlines() if l.startswith("FAIL")]
    if r.returncode == 0:
        return "survived", ""
    if not fails:
        return "error", (r.stdout + r.stderr)[-600:]
    return "caught", f"{len(fails)} FAIL lines, the first: {fails[0][5:200]}"


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--check", action="store_true")
    ap.add_argument("--only")
    a = ap.parse_args()
    muts = read_mutants()
    if a.only:
        muts = [m for m in muts if a.only in m["name"]]
    text, bad = SRC.read_text(), 0
    for m in muts:
        _, err = apply(m, text)
        if err:
            print("DOES NOT APPLY", err)
            bad += 1
    if a.check:
        print(f"as mutants: {len(muts) - bad} of {len(muts)} apply")
        return 1 if bad else 0
    if bad:
        return 1
    WORK.mkdir(parents=True, exist_ok=True)
    copy = WORK / "as.c"
    copy.write_text(text)
    for in_os in (False, True):
        verdict, detail = test(copy, in_os)
        if verdict != "survived":
            print(f"baseline: the unchanged assembler does not pass {'inside the system' if in_os else 'on the host'}: "
                  f"{verdict} {detail}")
            return 1
    print("baseline: the unchanged assembler passes both halves")
    caught = problems = 0
    for m in muts:
        copy.write_text(apply(m, text)[0])
        verdict, detail = test(copy, False)
        where = "host"
        if m["os"]:
            if verdict != "survived":
                print(f"note     {m['name']}: marked @os, but the host's half says: {verdict} {detail}")
            if verdict != "error":
                verdict, detail = test(copy, True)
                where = "in the system"
        if verdict == "caught":
            caught += 1
            print(f"caught   {m['name']} ({where}): {detail}")
        else:
            problems += 1
            print(f"{verdict.upper():8} {m['name']} ({where}): {m['what']} {detail}")
    print(f"as mutants: {caught} of {len(muts)} caught" + (f", {problems} NOT" if problems else ""))
    return 1 if problems else 0


if __name__ == "__main__":
    sys.exit(main())
