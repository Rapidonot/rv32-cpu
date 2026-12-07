#!/usr/bin/env python3
"""Roadmap S4's test: Lua, compiled from its unmodified source
(third_party/lua) against this project's C library, passes its own test
suite inside the operating system.

Usage: scripts/os_lua_test.py [--on ref|verilator] [--only NAME[,NAME...]] [--part suite|sessions|all]
                              [--update] [--fail-fast] [-j N] [-v]

Three parts.

suite     The Lua team's test suite (third_party/lua/testes), file by file.
          For each file of SUITE the system is booted afresh with Lua in
          /bin and the whole of testes/ in /t, and

              cd /t
              lua -e '_port=true _soft=true' NAME.lua; echo status $?
              exit

          is typed at the shell. _port and _soft are the suite's own
          switches for "avoid non-portable tests" and "avoid long or memory
          consuming tests" (testes/all.lua; its user mode, _U, sets both).
          The console must show exactly os/tests/lua/suite/NAME.expected,
          which this script refuses to write unless the run ended with
          "status 0" (--update), and the disk must be consistent
          afterwards. On the reference model: every file, on a machine
          with 64 MiB of RAM and an 8 MiB disk (two of them with 256 MiB:
          SPAN below says which, why, and what that does and does not
          mean). On the RTL (--on verilator): the files of
          RTL_SUITE, on the SoC as the other OS tests simulate it (4 MiB,
          2 MiB disk, only that file and two modules in /t), against the same expected
          files.

sessions  os/tests/lua/NAME.txt, sessions at the shell as in
          scripts/os_session.py but with Lua on the disk: Lua's first
          words, and a program written in the editor, saved and run. On
          the reference model and on the RTL.

all       testes/all.lua itself, the suite run the way its authors run it,
          in its user mode (lua -e '_U=true' all.lua), on the reference
          model, on the 256 MiB machine: it must print "final OK !!!" and
          end with status 0. `make check` does not run it (`make
          lua-test-full` does); the files it runs are the same ones the
          suite part runs one by one.

What the suite does not test here, by its own switches: everything that
needs the Lua team's instrumented build of the interpreter (ltests.c, the
"testC" tests; api.lua and code.lua consist of nothing else and print only
that they are skipped), main.lua (the stand-alone interpreter driven
through a Unix shell; skipped by _port), big.lua and the larger loops
(skipped by _soft), and what _port leaves out of files.lua and the others
(popen, locales, 64-bit time). docs/OS.md, "Lua", has the list.
"""
import argparse
import concurrent.futures as cf
import re
import shutil
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import build_lua  # noqa: E402
import os_session  # noqa: E402
import osfs  # noqa: E402
import run_os  # noqa: E402

TESTES = build_lua.LUA / "testes"
HERE = run_os.OS / "tests/lua"
BIG_RAM = 64 << 20
BIG_DISK = 8192
# The files testes/all.lua runs, in its order, and after them the three it
# does not: bwcoercion.lua (a module the others load), heavy.lua (memory
# limits; its authors run it by hand) and big.lua (which _soft makes
# all.lua skip, and which skips itself here for the same reason).
SUITE = ["main", "gc", "db", "calls", "strings", "literals", "tpack", "attrib", "gengc", "locals", "constructs",
         "code", "cstack", "nextvar", "pm", "utf8", "api", "events", "vararg", "closure", "coroutine", "goto",
         "errors", "math", "sort", "bitwise", "verybig", "files", "bwcoercion", "heavy", "big"]
# Two files get a machine with 256 MiB instead of 64. Both make Lua's own
# stack overflow on purpose (it grows to 1,000,000 slots, 16 MB, with some
# 300,000 call records beside it) several times over, in the main thread
# and in coroutines. The kernel cannot manage more than 64 MiB of pages
# whatever the machine has (MAX_RAM, os/kernel), and these tests do not
# touch more than that: what they need is a heap that may *span* more than
# 64 MiB, and the kernel lets a heap span as much as the machine's RAM
# (sbrk). The C library never gives memory back to the kernel, so the span
# only grows. With 64 MiB Lua reports "not enough memory" where the tests
# want "stack overflow". So these two pass on a kernel with 64 MiB of
# pages that promises 256 MiB of heap, and that is all the extra RAM does.
SPAN = ["locals", "cstack"]
SPAN_RAM = 256 << 20
# On the RTL: files short enough for Verilator whose output does not depend
# on the size of the machine or on its clock.
RTL_SUITE = ["goto", "bitwise", "events", "strings", "vararg", "tpack"]
SESSIONS_MAX = 400_000_000
SUITE_MAX = 60_000_000_000
RTL_SUITE_MAX = 150_000_000     # clock cycles; the longest file of RTL_SUITE takes 28 million
WHAT = {"ref": "reference model", "verilator": "RTL, Verilator"}


def suite_text(name, flags="_port=true _soft=true"):
    return f"cd /t\nlua -e '{flags}' {name}.lua; echo status $?\nexit\n"


def make_disk(hexf, elf, blocks, name, files):
    """A disk with the userland, Lua, and files (path to bytes; None: a directory)."""
    out = hexf.parent
    all_files = {f"/bin/{e.stem}": e.read_bytes() for e in sorted((out / "bin").glob("*.elf"))}
    all_files["/bin/lua"] = elf.read_bytes()
    all_files["/tmp"] = None
    all_files.update(files)
    disk = out / f"lua_{name}.img"
    disk.write_bytes(osfs.mkfs(all_files, blocks))
    return disk


def run_suite_file(name, on, hexf, elf, update, verbose, span=None):
    if on == "ref":
        files = {"/t": None, **{f"/t/{f.name}": f.read_bytes() for f in sorted(TESTES.glob("*.lua"))}}
        hexf, ram = (span, SPAN_RAM) if name in SPAN else (hexf, BIG_RAM)
        disk = make_disk(hexf, elf, BIG_DISK, name, files)
    else:
        # Only that file, and the two modules the suite's files load.
        files = {"/t": None, **{f"/t/{n}.lua": (TESTES / f"{n}.lua").read_bytes()
                                for n in (name, "bwcoercion", "tracegc")}}
        disk, ram = make_disk(hexf, elf, os_session.DISK_BLOCKS, name + "_rtl", files), run_os.DEFAULT_RAM
    exp = HERE / "suite" / f"{name}.expected"
    if update:
        exp.unlink(missing_ok=True)
    elif not exp.exists():
        return name, [f"there is no {exp.relative_to(run_os.OS.parent)}"], "?"
    # any_size: the banner's numbers are <n> in the expected file, so that
    # one file does for both machines.
    problems, cycles, _, output = os_session.run_session(
        name, hexf, disk, on, update, verbose, tests=HERE / "suite", ram=ram,
        max_cycles=SUITE_MAX if on == "ref" else RTL_SUITE_MAX,
        text=suite_text(name), any_size=True, timeout=3 * 3600)
    lines = os_session.visible(output).splitlines()
    # testes/tracegc.lua prints a dot when a collection runs as Lua closes:
    # it can land in front of what the shell's echo prints.
    if not any(re.fullmatch(r"\.*status 0", l) for l in lines):
        problems.insert(0, "Lua did not end with status 0: " + " / ".join(l for l in lines[-8:] if l.strip())[-300:])
        if update:
            exp.unlink(missing_ok=True)         # never an expected file for a failure
    disk.unlink(missing_ok=True)
    (hexf.parent / f"session.{name}.{on}.img").unlink(missing_ok=True)
    return name, problems, cycles


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--on", choices=["ref", "verilator"], default="ref")
    ap.add_argument("--only", default="")
    ap.add_argument("--part", choices=["suite", "sessions", "all"], default="")
    ap.add_argument("--update", action="store_true")
    ap.add_argument("--fail-fast", action="store_true")
    ap.add_argument("-j", type=int, default=4)
    ap.add_argument("-v", action="store_true")
    a = ap.parse_args()
    parts = [a.part] if a.part else ["suite", "sessions"]
    only = a.only.split(",") if a.only else None
    unit = "instructions" if a.on == "ref" else "clock cycles"
    failed = 0

    def report(kind, name, problems, cycles):
        nonlocal failed
        if problems:
            failed += 1
            print(f"Lua {kind} {name} ({WHAT[a.on]}): FAILED")
            for p in problems[:4]:
                print("  " + p[:600])
        else:
            print(f"Lua {kind} {name} ({WHAT[a.on]}): {'written' if a.update else 'as expected'}, {cycles} {unit}",
                  flush=True)

    try:
        elf = build_lua.build()
        small, _ = run_os.build("init")
        big = run_os.build("init", ram=BIG_RAM)[0] if a.on == "ref" and "suite" in parts else None
    except run_os.BuildError as e:
        sys.exit(f"error: {e}")

    if "suite" in parts:
        names = [n for n in (SUITE if a.on == "ref" else RTL_SUITE) if not only or n in only]
        hexf = big if a.on == "ref" else small
        span = run_os.build("init", ram=SPAN_RAM)[0] if a.on == "ref" and set(names) & set(SPAN) else None
        with cf.ThreadPoolExecutor(a.j) as ex:
            for name, problems, cycles in ex.map(lambda n: run_suite_file(n, a.on, hexf, elf, a.update, a.v, span),
                                                 names):
                report("suite", name + ".lua", problems, cycles)
        if not only and not a.update:
            print(f"Lua's test suite ({WHAT[a.on]}): {len(names) - failed} of {len(names)} files as expected")

    if "sessions" in parts and not (failed and a.fail_fast):
        # The disk of scripts/os_session.py (os/tests/disk), and Lua.
        diskdir = run_os.OS / "tests/disk"
        extra = {"/" + str(p.relative_to(diskdir)): None if p.is_dir() else p.read_bytes()
                 for p in sorted(diskdir.rglob("*"))}
        disk = make_disk(small, elf, os_session.DISK_BLOCKS, "sessions", extra)
        for name in sorted(p.stem for p in HERE.glob("*.txt")):
            if only and name not in only:
                continue
            problems, cycles, _, _ = os_session.run_session(name, small, disk, a.on, a.update, a.v, tests=HERE,
                                                            max_cycles=SESSIONS_MAX)
            report("session", name, problems, cycles)

    if "all" in parts:
        if a.on != "ref":
            sys.exit("error: --part all is for the reference model")
        files = {"/t": None, **{f"/t/{f.name}": f.read_bytes() for f in sorted(TESTES.glob("*.lua"))}}
        big = run_os.build("init", ram=SPAN_RAM)[0]
        disk = make_disk(big, elf, BIG_DISK, "all", files)
        typed = os_session.typed_text(suite_text("all", "_U=true"))
        dout = big.parent / "lua_all_after.img"
        result, output = run_os.run(big, "ref", typed, SUITE_MAX * 2, SPAN_RAM, disk, dout, idle=os_session.IDLE,
                                    prompts="$", idle_unasked=os_session.IDLE_UNASKED, timeout=4 * 3600)
        shown = os_session.visible(output)
        (big.parent / "lua_all.out").write_text(shown)
        lines = shown.splitlines()
        problems = []
        if not result.startswith("RESULT EXIT"):
            problems.append(f"the system did not shut down: {result}")
        if "final OK !!!" not in lines or not any(re.fullmatch(r"\.*status 0", l) for l in lines):
            problems.append("no 'final OK !!!' and 'status 0': " + " / ".join(l for l in lines[-10:] if l.strip())[-500:])
        ran = re.findall(r"^\*\*\*\*\* FILE '(\w+)\.lua'\*\*\*\*\*$", shown, re.M)
        if dout.exists():
            fs_problems, repairs, _ = osfs.fsck(dout.read_bytes())
            problems += [f"the disk afterwards: {p}" for p in (fs_problems + repairs)[:3]]
        cycles = result.split("cycles=")[-1] if "cycles=" in result else "?"
        report("suite, all.lua as its authors run it:", f"{len(ran)} files announced", problems, cycles)
        if a.v or problems:
            sys.stdout.write(shown[-3000:])
    sys.exit(1 if failed else 0)


if __name__ == "__main__":
    main()
