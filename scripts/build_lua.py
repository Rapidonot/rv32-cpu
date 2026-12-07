#!/usr/bin/env python3
"""Build Lua (third_party/lua, unmodified) against this project's C library
and, if asked, run a session at the shell with it on the disk.

Usage: scripts/build_lua.py [--session FILE] [-v]

Compiles every l*.c of third_party/lua except ltests.c (the Lua team's own
test instrumentation) with the system's compiler flags and os/libc's
headers, links them with os/libc as scripts/run_os.py links the programs of
os/bin, and writes build/os/lua/lua.elf. With --session, boots the system
on the reference model with lua in /bin and types the session file at it
(the format of scripts/os_session.py), showing what the console showed.

This is roadmap S4's first step, not yet its test: nothing compares the
output with anything, and Lua's own test suite (third_party/lua/testes) has
not been run.
"""
import argparse
import shutil
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import os_session  # noqa: E402
import run_isa_tests as isa  # noqa: E402
import run_os  # noqa: E402

LUA = isa.ROOT / "third_party/lua"


def build():
    gcc = isa.find_prefix() + "gcc"
    out = run_os.OUTDIR / "lua"
    out.mkdir(parents=True, exist_ok=True)
    libc = run_os.OS / "libc"
    # Lua is somebody else's code: its warnings are not ours to make errors of.
    flags = [f for f in run_os.CFLAGS if f not in ("-Werror", "-Wextra")]
    flags += [f"-I{run_os.OS / 'include'}", f"-I{libc / 'include'}", "-ffunction-sections", "-fdata-sections"]
    objs = []
    for src in sorted(LUA.glob("l*.c")):
        if src.stem == "ltests":
            continue
        run_os.sh([gcc, *flags, "-c", src, "-o", out / f"{src.stem}.o"])
        objs.append(out / f"{src.stem}.o")
    for src in sorted(libc.glob("*.c")) + [libc / "crt0.S"]:
        run_os.sh([gcc, *flags, "-c", src, "-o", out / f"libc_{src.stem}.o"])
        (objs.insert(0, out / f"libc_{src.stem}.o") if src.suffix == ".S" else objs.append(out / f"libc_{src.stem}.o"))
    elf = out / "lua.elf"
    run_os.sh([gcc, *flags, f"-T{run_os.OS / 'user/user.ld'}", "-Wl,-z,max-page-size=4096", "-Wl,--build-id=none",
               "-Wl,--gc-sections", "-s", *objs, "-lgcc", "-o", elf])
    return elf


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--session")
    ap.add_argument("-v", action="store_true")
    a = ap.parse_args()
    try:
        elf = build()
        print(f"{elf}: {elf.stat().st_size} bytes")
        if not a.session:
            return
        hexf, _ = run_os.build("init")
    except run_os.BuildError as e:
        sys.exit(f"error: {e}")
    shutil.copy(elf, hexf.parent / "bin/lua.elf")
    disk = run_os.build_disk(hexf, os_session.DISK_BLOCKS, tests=False)
    typed = os_session.typed_text(Path(a.session).read_text())
    result, output = run_os.run(hexf, "ref", typed, 3_000_000_000, run_os.DEFAULT_RAM, disk,
                                idle=os_session.IDLE, prompts="$", idle_unasked=os_session.IDLE_UNASKED)
    sys.stdout.write(os_session.visible(output))
    print(result)


if __name__ == "__main__":
    main()
