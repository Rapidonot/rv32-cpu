#!/usr/bin/env python3
"""Prove the operating system's tests can fail: inject each bug in
tests/os_mutants.txt and require the kernel test suite to catch it.

Usage: scripts/os_mutants.py [--only SUBSTR[,SUBSTR...]] [--check] [-j N]

For every mutant: copy os/ to build/os_mutants/<name>/os, apply the change,
build the image (scripts/run_os.py) and boot it on the reference model with
os/tests/ktest.input typed. A mutant whose name starts with fs_ is judged by the filesystem's tests
instead (scripts/os_fs_test.py: reboot, stress, power loss), run on the
copy, one whose name starts with u_ by the sessions at the shell
(scripts/os_session.py), one whose name starts with g_ by the pictures
(scripts/os_gfx.py), one whose name starts with pe_ (fast cores and small
ones) by the mixed workload on the model (scripts/os_pe.py), one whose
name starts with pev_ by the command pe typed at the shell on the model
(scripts/os_pe.py --view; with --pe-by-view the pe_ ones too), one whose
name starts with mp_ (several harts,
docs/MP.md) by the kernel test suite on the model with two and with four
harts, in turns and in a random order, and then by the parallel workload
on two (os/user/par.c: a process that is woken must be taken up at once),
and one whose name starts with l_ by files of
Lua's own test suite run inside the system (scripts/os_lua_test.py). The mutant is caught if the console output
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
import os
import shutil
import subprocess
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import run_isa_tests as isa  # noqa: E402
import run_mutants  # noqa: E402
import run_os as os_build  # noqa: E402

ROOT = isa.ROOT
BASELINE = "baseline_unchanged"
MAX_INSNS = 150_000_000      # the unchanged suite takes about 25 million
FS_CUTS = 12                 # power cuts tried on each filesystem mutant
# What judges an l_ mutant: the quicker files of Lua's suite, and its sessions.
# What `make q-pe` asks of the mixed workload on the model (the Makefile's PE_REF).
PE_ARGS = ["--machines", "4b2,6b2", "--interleave", "0,1,2,3,4,5,6,7,8,9,10,11", "--min-share", "0.85", "--min-waiters", "0.85"]
# What `make q-pe` asks of the command pe on the model (the Makefile's PEV_REF):
# the judge of the pev_ bugs, and with --pe-by-view of the pe_ ones too.
PEV_ARGS = ["--view", "--interleave", "0,1,2,3", "--min-share", "0.85", "--min-waiters", "0.6"]
PE_BY_VIEW = False
MP_MACHINES = [(2, ""), (4, ""), (2, "1"), (4, "1")]    # harts, the model's +interleave
LUA_FILES = "strings,math,literals,pm,sort,files,tpack,attrib,events,first,program"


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
    if m["name"].startswith("fs_"):
        # The filesystem's own tests, on the changed copy, in its own
        # build directory; fewer power cuts than the gate makes.
        r = subprocess.run([sys.executable, str(ROOT / "scripts/os_fs_test.py"), "--cuts", str(FS_CUTS),
                            "--fail-fast"], capture_output=True, text=True,
                           env=dict(os.environ, OS_ROOT=str(work / "os"), OS_OUT=str(work / "build")))
        lines = r.stdout.strip().splitlines()
        shutil.rmtree(work, ignore_errors=True)
        if r.returncode not in (0, 1):
            return m["name"], "error", (lines[-1] if lines else r.stderr[-300:])
        detail = next((l.strip() for l in lines if l.startswith("  ")), "")
        return m["name"], ("caught" if r.returncode else "survived"), detail
    if m["name"].startswith("l_"):
        # The C library as Lua uses it: judged by files of Lua's own test
        # suite and the Lua sessions (scripts/os_lua_test.py), on the copy.
        r = subprocess.run([sys.executable, str(ROOT / "scripts/os_lua_test.py"), "--only", LUA_FILES],
                           capture_output=True, text=True,
                           env=dict(os.environ, OS_ROOT=str(work / "os"), OS_OUT=str(work / "build")))
        lines = r.stdout.strip().splitlines()
        shutil.rmtree(work, ignore_errors=True)
        if r.returncode not in (0, 1) or "build failed" in r.stderr:
            return m["name"], "error", (r.stderr.strip()[-400:] or (lines[-1] if lines else ""))
        failed = [l.split()[2] for l in lines if l.endswith("FAILED")]
        return m["name"], ("caught" if r.returncode else "survived"), ("by " + ", ".join(failed) if failed else "")
    if m["name"].startswith("pev_") or (PE_BY_VIEW and m["name"].startswith("pe_")):
        # The command pe and what the kernel tells it (os/bin/pe.c;
        # docs/MP.md): judged by the command typed at the shell on the
        # model (scripts/os_pe.py --view), on the copy, four orders.
        r = subprocess.run([sys.executable, str(ROOT / "scripts/os_pe.py"), "--on", "ref"] + PEV_ARGS,
                           capture_output=True, text=True,
                           env=dict(os.environ, OS_ROOT=str(work / "os"), OS_OUT=str(work / "build")))
        lines = r.stdout.strip().splitlines()
        shutil.rmtree(work, ignore_errors=True)
        if r.returncode not in (0, 1) or "build failed" in r.stderr or r.stderr.startswith("error:"):
            return m["name"], "error", (r.stderr.strip()[-400:] or (lines[-1] if lines else ""))
        detail = next((l.strip()[:160] for l in lines if l.startswith("  ") and "FAILED" in lines[max(0, lines.index(l) - 1)]), "")
        return m["name"], ("caught" if r.returncode else "survived"), detail
    if m["name"].startswith("pe_"):
        # The scheduler for a machine with fast cores and small ones
        # (docs/MP.md): judged by the mixed workload on the model
        # (scripts/os_pe.py), on the copy, under four orders of the harts.
        r = subprocess.run([sys.executable, str(ROOT / "scripts/os_pe.py"), "--on", "ref"] + PE_ARGS,
                           capture_output=True, text=True,
                           env=dict(os.environ, OS_ROOT=str(work / "os"), OS_OUT=str(work / "build")))
        lines = r.stdout.strip().splitlines()
        shutil.rmtree(work, ignore_errors=True)
        if r.returncode not in (0, 1) or "build failed" in r.stderr or r.stderr.startswith("error:"):
            return m["name"], "error", (r.stderr.strip()[-400:] or (lines[-1] if lines else ""))
        detail = next((l.strip()[:160] for l in lines if l.startswith("  ")), "")
        return m["name"], ("caught" if r.returncode else "survived"), detail
    if m["name"].startswith("g_"):
        # The framebuffer's terminal and the video device for programs:
        # judged by the pictures (scripts/os_gfx.py), on the copy.
        r = subprocess.run([sys.executable, str(ROOT / "scripts/os_gfx.py")], capture_output=True, text=True,
                           env=dict(os.environ, OS_ROOT=str(work / "os"), OS_OUT=str(work / "build")))
        lines = r.stdout.strip().splitlines()
        shutil.rmtree(work, ignore_errors=True)
        if r.returncode not in (0, 1) or "build failed" in r.stderr:
            return m["name"], "error", (r.stderr.strip()[-400:] or (lines[-1] if lines else ""))
        detail = next((l.strip()[:160] for l in lines if l.startswith("  ")), "")
        return m["name"], ("caught" if r.returncode else "survived"), detail
    if m["name"].startswith("u_"):
        # The userland and what the kernel does for it: judged by the
        # sessions at the shell (scripts/os_session.py), on the copy.
        r = subprocess.run([sys.executable, str(ROOT / "scripts/os_session.py"), "--fail-fast"],
                           capture_output=True, text=True,
                           env=dict(os.environ, OS_ROOT=str(work / "os"), OS_OUT=str(work / "build")))
        lines = r.stdout.strip().splitlines()
        shutil.rmtree(work, ignore_errors=True)
        if r.returncode not in (0, 1) or "build failed" in r.stderr:
            return m["name"], "error", (r.stderr.strip()[-400:] or (lines[-1] if lines else ""))
        detail = next((l.strip()[:160] for l in lines if l.startswith("  ")), "")
        return m["name"], ("caught" if r.returncode else "survived"), detail
    try:
        hexf, _ = os_build.build("ktest", os_build.DEFAULT_RAM, OS=work / "os", out=work / "build")
    except os_build.BuildError as e:
        return m["name"], "error", "does not build: " + str(e)[-400:]
    typed = (ROOT / "os/tests/ktest.input").read_text().strip()
    problems = []
    # mp_: what the kernel and the firmware do for several harts
    # (docs/MP.md). The same suite on machines of two and of four, the
    # harts in turns and in a random order; the first that differs is
    # enough.
    for harts, seed in MP_MACHINES if m["name"].startswith("mp_") else [(1, "")]:
        result, output = os_build.run(hexf, "ref", typed, MAX_INSNS * harts, os_build.DEFAULT_RAM,
                                      harts=harts, interleave=seed)
        problems = os_build.compare(output, os_build.expected_text((ROOT / "os/tests/ktest.expected").read_text(), harts))
        if not result.startswith("RESULT EXIT"):
            problems.insert(0, result)
        if problems:
            problems[0] = (f"{harts} harts{', order ' + seed if seed else ''}: " if harts > 1 else "") + problems[0]
            break
    if m["name"].startswith("mp_") and not problems:
        # And the parallel workload (os/user/par.c) on two harts: its
        # results, and that a hart with nothing to run takes up a process
        # that is woken at once (a bug there costs only time, which the
        # kernel tests do not measure).
        try:
            hexf, _ = os_build.build("par", os_build.DEFAULT_RAM, OS=work / "os", out=work / "build")
        except os_build.BuildError as e:
            return m["name"], "error", "does not build: " + str(e)[-400:]
        result, output = os_build.run(hexf, "ref", None, MAX_INSNS * 2, os_build.DEFAULT_RAM, harts=2)
        problems = os_build.compare(output, os_build.expected_text((ROOT / "os/tests/par.expected").read_text(), 2))
        if not result.startswith("RESULT EXIT"):
            problems.insert(0, result)
        if not problems and "prompt: 40 of 40 " not in output:
            problems = ["par, 2 harts: " + next(l for l in output.splitlines() if l.startswith("prompt:"))]
    shutil.rmtree(work, ignore_errors=True)
    return m["name"], ("caught" if problems else "survived"), (problems[0] if problems else "")


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--only", default="")
    ap.add_argument("--check", action="store_true", help="only check that every mutant still applies")
    ap.add_argument("-j", "--jobs", type=int, default=4)
    ap.add_argument("--pe-by-view", action="store_true",
                    help="judge the pe_ bugs by the command pe (scripts/os_pe.py --view) instead of the workload as the first process")
    a = ap.parse_args()
    globals()["PE_BY_VIEW"] = a.pe_by_view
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
    mutants = [m for m in mutants if any(o in m["name"] for o in a.only.split(","))]

    name, verdict, detail = try_mutant({"name": BASELINE, "file": "os/kernel/vm.c"})
    if verdict != "survived":
        sys.exit(f"error: the unchanged system does not pass in the mutant machinery: {detail}")
    if any(m["name"].startswith("fs_") for m in mutants):
        name, verdict, detail = try_mutant({"name": "fs_" + BASELINE, "file": "os/kernel/fs.c"})
        if verdict != "survived":
            sys.exit(f"error: the unchanged system does not pass the filesystem tests in the mutant machinery: {detail}")
    if any(m["name"].startswith("l_") for m in mutants):
        name, verdict, detail = try_mutant({"name": "l_" + BASELINE, "file": "os/bin/sh.c"})
        if verdict != "survived":
            sys.exit(f"error: the unchanged system does not pass Lua's tests in the mutant machinery: {detail}")
    if any(m["name"].startswith("pe_") for m in mutants):
        name, verdict, detail = try_mutant({"name": "pe_" + BASELINE, "file": "os/kernel/proc.c"})
        if verdict != "survived":
            sys.exit(f"error: the unchanged system does not pass the mixed workload in the mutant machinery: {detail}")
    if any(m["name"].startswith("pev_") for m in mutants):
        name, verdict, detail = try_mutant({"name": "pev_" + BASELINE, "file": "os/kernel/proc.c"})
        if verdict != "survived":
            sys.exit(f"error: the unchanged system does not pass the command pe in the mutant machinery: {detail}")
    if any(m["name"].startswith("mp_") for m in mutants):
        name, verdict, detail = try_mutant({"name": "mp_" + BASELINE, "file": "os/kernel/proc.c"})
        if verdict != "survived":
            sys.exit(f"error: the unchanged system does not pass on several harts in the mutant machinery: {detail}")
    if any(m["name"].startswith("u_") for m in mutants):
        name, verdict, detail = try_mutant({"name": "u_" + BASELINE, "file": "os/bin/sh.c"})
        if verdict != "survived":
            sys.exit(f"error: the unchanged system does not pass the sessions in the mutant machinery: {detail}")
    bad = 0
    with cf.ThreadPoolExecutor(a.jobs) as ex:
        for name, verdict, detail in ex.map(try_mutant, mutants):
            print(f"  {verdict:8} {name}" + (f": {detail[:150]}" if detail else ""), flush=True)
            bad += verdict != "caught"
    print(f"OS mutants: {len(mutants) - bad} of {len(mutants)} caught by the kernel tests, the filesystem tests, the sessions and Lua's test suite (on the reference model)")
    sys.exit(1 if bad else 0)


if __name__ == "__main__":
    main()
