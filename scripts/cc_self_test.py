#!/usr/bin/env python3
"""rcc compiles itself, and the result runs inside the operating system.

Usage: scripts/cc_self_test.py [--rcc PATH] [-v]

1. rcc (built for the host) compiles its own source, cc/*.c, against the
   operating system's C library headers (os/libc/include), and the result
   is linked with that library as a program of the OS: /bin/rcc.
2. The OS is booted on the reference model with /bin/rcc and the test
   programs of tests/cc/ on its disk, and a session at its shell runs
   /bin/rcc on each of them, printing the assembly to the console.
3. What the console shows must be exactly what the host's rcc writes for
   the same programs: the compiler compiled by itself behaves as the
   compiler compiled by gcc. (The assembly itself is checked by
   scripts/cc_test.py, which runs it.)
4. The bootstrap's fixed point: /bin/rcc also compiles rcc's own source
   (cc/*.c, with the OS's headers, from the disk) inside the OS, and must
   write exactly the assembly that /bin/rcc itself was assembled from.

Exits non-zero on any difference.
"""
import argparse
import subprocess
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import run_isa_tests as isa  # noqa: E402
import run_os  # noqa: E402
import os_session  # noqa: E402

ROOT = isa.ROOT
SRCS = ["lex.c", "parse.c", "gen.c", "opt.c", "main.c"]
RAM = 64 << 20          # rcc never frees: compiling its parse.c takes about 8 MiB
MAX = 4_000_000_000


def sh(cmd):
    r = subprocess.run([str(c) for c in cmd], capture_output=True, text=True)
    if r.returncode:
        sys.exit("error: " + " ".join(str(c) for c in cmd[:3]) + " ...\n" + (r.stdout + r.stderr)[-3000:])
    return r.stdout


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--rcc", default=str(isa.BUILD / "cc/rcc"))
    ap.add_argument("-v", action="store_true")
    a = ap.parse_args()
    prefix = isa.find_prefix()
    gcc = prefix + "gcc"
    skip = []
    out = run_os.OUTDIR / "init-rcc-self"
    hexf, _ = run_os.build("init", ram=RAM, out=out, rcc=a.rcc, rcc_skip=skip)
    libc = run_os.OS / "libc"
    work = out / "self"
    work.mkdir(parents=True, exist_ok=True)

    # 1. rcc by rcc, for the OS
    objs = []
    for s in SRCS:
        asm, obj = work / f"{s}.s", work / f"{s}.o"
        sh([a.rcc, f"-I{ROOT / 'cc/include'}", f"-I{libc / 'include'}", f"-I{run_os.OS / 'include'}",
            "-o", asm, ROOT / "cc" / s])
        sh([gcc, *run_os.CFLAGS, "-c", asm, "-o", obj])
        objs.append(obj)
    libobjs = [out / f"bin/{s.stem}.o" for s in sorted(libc.glob("*.c"))]
    elf = work / "rcc.elf"
    sh([gcc, *run_os.CFLAGS, f"-T{run_os.OS / 'user/user.ld'}", "-Wl,-z,max-page-size=4096",
        "-Wl,--build-id=none", "-Wl,--gc-sections", "-s", out / "bin/crt0.o", *objs, *libobjs, "-lgcc",
        "-o", elf])

    # 2. the disk and the session
    progs = sorted((ROOT / "tests/cc").glob("*.c"))
    extra = {"/bin/rcc": elf.read_bytes(), "/src": None,
             "/src/cctest.h": (ROOT / "tests/cc/cctest.h").read_bytes()}
    for p in progs:
        extra[f"/src/{p.name}"] = p.read_bytes()
    # rcc's source and the headers it is compiled with, for step 4
    extra["/cc"] = None
    for p in sorted((ROOT / "cc").glob("*.[ch]")):
        extra[f"/cc/{p.name}"] = p.read_bytes()
    for d, src in (("/inc", ROOT / "cc/include"), ("/libc", libc / "include"), ("/osinc", run_os.OS / "include")):
        for p in sorted(src.rglob("*")):
            extra[d + "/" + str(p.relative_to(src))] = None if p.is_dir() else p.read_bytes()
    disk = run_os.build_disk(hexf, 8192, extra, tests=False)
    cmds = [f"rcc -I/src /src/{p.name}" for p in progs]
    boot = [f"rcc -I/inc -I/libc -I/osinc /cc/{s}" for s in SRCS]
    typed = os_session.typed_text("\n".join(cmds + boot + ["exit"]) + "\n")
    result, output = run_os.run(hexf, "ref", typed, MAX, RAM, disk, work / "disk.out.img",
                                idle=os_session.IDLE, prompts="$", idle_unasked=os_session.IDLE_UNASKED,
                                timeout=3000)
    shown = os_session.visible(output).replace("\r\n", "\n")
    if a.v:
        print(shown[:3000])

    # 3. compare with the host's rcc, command by command
    problems = []
    if not result.startswith("RESULT EXIT"):
        problems.append(f"the system did not shut down: {result}")
    parts = shown.split("$ ")
    for p, cmd in zip(progs, cmds):
        want = sh([a.rcc, f"-I{ROOT / 'tests/cc'}", p])
        got = next((x[len(cmd) + 1:] for x in parts if x.startswith(cmd + "\n")), None)
        if got is None:
            problems.append(f"{p.name}: the command was not seen on the console")
        elif got != want:
            gl, wl = got.splitlines(), want.splitlines()
            i = next((i for i, (x, y) in enumerate(zip(gl, wl)) if x != y), min(len(gl), len(wl)))
            problems.append(f"{p.name}: differs at line {i + 1} of {len(wl)}: on the OS "
                            f"{gl[i] if i < len(gl) else '<end>'!r}, on the host {wl[i] if i < len(wl) else '<end>'!r}")
        else:
            print(f"ok   {p.name}: {len(wl := want.splitlines())} lines of assembly, the same as the host's rcc")
    for s, cmd in zip(SRCS, boot):
        want = (work / f"{s}.s").read_text()
        got = next((x[len(cmd) + 1:] for x in parts if x.startswith(cmd + "\n")), None)
        if got is None:
            problems.append(f"cc/{s}: the command was not seen on the console")
        elif got != want:
            gl, wl = got.splitlines(), want.splitlines()
            i = next((i for i, (x, y) in enumerate(zip(gl, wl)) if x != y), min(len(gl), len(wl)))
            problems.append(f"cc/{s} compiled on the OS differs at line {i + 1} of {len(wl)}: "
                            f"{gl[i] if i < len(gl) else '<end>'!r} against {wl[i] if i < len(wl) else '<end>'!r}")
        else:
            print(f"ok   cc/{s}: {len(want.splitlines())} lines, the same as /bin/rcc was built from (fixed point)")
    insns = result.split("cycles=")[-1] if "cycles=" in result else "?"
    if problems:
        for x in problems:
            print("FAIL " + x)
        return 1
    print(f"rcc compiled by rcc, on the OS (reference model): {len(progs)} of {len(progs)} programs compiled to "
          f"the same assembly as the host's rcc, and rcc's own {len(SRCS)} files to the assembly it was built from; "
          f"{insns} instructions")
    return 0


if __name__ == "__main__":
    sys.exit(main())
