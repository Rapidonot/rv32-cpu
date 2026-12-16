#!/usr/bin/env python3
"""WORK IN PROGRESS (ROADMAP W3, part 2; fifty-seventh run): a trial, not a
test. It judges nothing: it prints the console and a person reads it.

Boots the OS on the reference model with /bin/rcc, the C library as one
prelinked file (/lib/libc.elf, main at os/bin/as.c's BASE) and its names
(/lib/libc.sym), and at the shell compiles, assembles (os/bin/as.c, in /bin
like every program of os/bin) and runs a small program and some of the
system's own programs. To become the second half of scripts/as_test.py, with
the library built by scripts/run_os.py. Known gap: the list of libgcc's
routines rcc can call is written out here (46 names).
"""
import sys, subprocess, re
from pathlib import Path
sys.path.insert(0, str(Path(__file__).resolve().parent))
import run_isa_tests as isa, run_os, os_session, cc_self_test as c
ROOT = isa.ROOT
RAM = 64 << 20
rcc = str(isa.BUILD / "cc/rcc")
pre = isa.find_prefix(); gcc = pre + "gcc"
out = run_os.OUTDIR / "init-as-try"
hexf, _ = run_os.build("init", ram=RAM, out=out)
libc = run_os.OS / "libc"
work = out / "self"; work.mkdir(parents=True, exist_ok=True)
# /bin/rcc as cc_self_test builds it
objs = []
for s in c.SRCS:
    asm, obj = work / f"{s}.s", work / f"{s}.o"
    c.sh([rcc, f"-I{ROOT / 'cc/include'}", f"-I{libc / 'include'}", f"-I{run_os.OS / 'include'}", "-o", asm, ROOT / "cc" / s])
    c.sh([gcc, *run_os.CFLAGS, "-c", asm, "-o", obj]); objs.append(obj)
libobjs = [out / f"bin/{s.stem}.o" for s in sorted(libc.glob("*.c"))]
elf = work / "rcc.elf"
link = [gcc, *run_os.CFLAGS, f"-T{run_os.OS / 'user/user.ld'}", "-Wl,-z,max-page-size=4096", "-Wl,--build-id=none"]
c.sh([*link, "-Wl,--gc-sections", "-s", out / "bin/crt0.o", *objs, *libobjs, "-lgcc", "-o", elf])
# the library, whole, main at the assembler's BASE
# libgcc's routines that rcc's code can call (cc/gen.c builds the names):
# 64-bit integers, and float and double in software.
names = ["__muldi3", "__divdi3", "__udivdi3", "__moddi3", "__umoddi3", "__ashldi3", "__lshrdi3", "__ashrdi3",
         "__extendsfdf2", "__truncdfsf2"]
for f in ("sf", "df"):
    names += [f"__{o}{f}3" for o in ("add", "sub", "mul", "div")]
    names += [f"__{o}{f}2" for o in ("eq", "ne", "lt", "le", "gt", "ge")]
    names += [f"__fix{u}{f}{i}" for u in ("", "uns") for i in ("si", "di")]
    names += [f"__float{u}{i}{f}" for u in ("", "un") for i in ("si", "di")]
print("libgcc names:", len(names))
lib = work / "libc.elf"
c.sh([*link, "-Wl,--defsym,main=0x400000", *[f"-Wl,-u,{n}" for n in names], out / "bin/crt0.o", *libobjs, "-lgcc", "-o", lib])
nm = c.sh([pre + "nm", "-g", "--defined-only", lib])
sym = work / "libc.sym"
missing = [n for n in names if not any(l.split()[2] == n for l in nm.splitlines())]
print("not in the library:", missing)
sym.write_text("".join(f"{l.split()[0]} {l.split()[2]}\n" for l in nm.splitlines() if l.split()[2] != "main"))
c.sh([pre + "strip", lib])
print("libc.elf", lib.stat().st_size, "libc.sym", sym.stat().st_size, "as.elf", (out / "bin/as").stat().st_size if (out / "bin/as").exists() else "?")
src = b'#include <stdio.h>\n\nstatic int fib(int n) { return n < 2 ? n : fib(n - 1) + fib(n - 2); }\n\nint main(void) {\n    for (int i = 1; i <= 10; i++) printf("fib(%d) = %d\\n", i, fib(i));\n    return 0;\n}\n'
extra = {"/bin/rcc": elf.read_bytes(), "/home/fib.c": src, "/lib": None, "/lib/libc.elf": lib.read_bytes(), "/lib/libc.sym": sym.read_bytes()}
for d, srcd in (("/inc", ROOT / "cc/include"), ("/libc", libc / "include"), ("/osinc", run_os.OS / "include")):
    extra[d] = None
    for p in sorted(srcd.rglob("*")):
        extra[d + "/" + str(p.relative_to(srcd))] = None if p.is_dir() else p.read_bytes()
disk = run_os.build_disk(hexf, 2048, extra, tests=False)
for p in ['libtest', 'wc', 'sort', 'grep', 'echo', 'sh', 'as']:
    extra[f"/src/{p}.c"] = (ROOT / "os/bin" / f"{p}.c").read_bytes()
extra["/src"] = None
extra["/home/poem.txt"] = (run_os.OS / "tests/disk/home/poem.txt").read_bytes()
for h in (ROOT / "os/bin").glob("*.h"):
    extra["/src/" + h.name] = h.read_bytes()
disk = run_os.build_disk(hexf, 8192, extra, tests=False)
typed = os_session.typed_text("\n".join(["cd /home", "rcc -I/inc -I/libc -I/osinc -o fib.s fib.c", "as -l /lib/libc.elf /lib/libc.sym -o fib fib.s"] + ['rcc -I/inc -I/libc -I/osinc -I/src -o libtest.s /src/libtest.c', 'as -l /lib/libc.elf /lib/libc.sym -o libtest libtest.s', 'rcc -I/inc -I/libc -I/osinc -I/src -o wc.s /src/wc.c', 'as -l /lib/libc.elf /lib/libc.sym -o wc wc.s', 'rcc -I/inc -I/libc -I/osinc -I/src -o sort.s /src/sort.c', 'as -l /lib/libc.elf /lib/libc.sym -o sort sort.s', 'rcc -I/inc -I/libc -I/osinc -I/src -o grep.s /src/grep.c', 'as -l /lib/libc.elf /lib/libc.sym -o grep grep.s', 'rcc -I/inc -I/libc -I/osinc -I/src -o echo.s /src/echo.c', 'as -l /lib/libc.elf /lib/libc.sym -o echo echo.s', 'rcc -I/inc -I/libc -I/osinc -I/src -o sh.s /src/sh.c', 'as -l /lib/libc.elf /lib/libc.sym -o sh sh.s', 'rcc -I/inc -I/libc -I/osinc -I/src -o as.s /src/as.c', 'as -l /lib/libc.elf /lib/libc.sym -o as as.s', './libtest > a.txt', 'libtest > b.txt', 'cmp a.txt b.txt', 'echo libtest $?', './wc /src/sh.c', 'wc /src/sh.c', './sort /home/poem.txt | ./grep -n e | ./wc', 'sort /home/poem.txt | grep -n e | wc', './echo one two', 'echo echo hello from the new shell | ./sh', './as -l /lib/libc.elf /lib/libc.sym -o fib2 fib.s', 'cmp fib fib2', 'echo as by as $?', './fib2 | tail -1', 'ls -l', 'exit']) + "\n")
result, output = run_os.run(hexf, "ref", typed, 4_000_000_000, RAM, disk, work / "d.img", idle=os_session.IDLE, prompts="$", idle_unasked=os_session.IDLE_UNASKED, timeout=3000)
print(result); print(output[-3500:])
