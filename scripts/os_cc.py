#!/usr/bin/env python3
"""What a disk of the operating system needs so that C can be compiled and
run inside it (ROADMAP W3, part 2): rcc built for the system, the C library
as one file for os/bin/as.c to link with, and the headers.

Used by scripts/as_test.py (make as-test's half inside the system) and by
scripts/web_build.py (the page's disk). `out` is a directory in which
scripts/run_os.py's build() has built the system: its bin/ holds the
library's objects.
"""
import re
import subprocess
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import run_isa_tests as isa  # noqa: E402

ROOT = isa.ROOT
RCC_SRCS = ["lex.c", "parse.c", "gen.c", "opt.c", "main.c"]     # as scripts/cc_self_test.py
# libgcc's routines that rcc's code can call (cc/gen.c builds the names):
# 64-bit integers, and float and double in software.
LIBGCC = ["__muldi3", "__divdi3", "__udivdi3", "__moddi3", "__umoddi3", "__ashldi3", "__lshrdi3", "__ashrdi3",
          "__extendsfdf2", "__truncdfsf2"]
for _f in ("sf", "df"):
    LIBGCC += [f"__{o}{_f}3" for o in ("add", "sub", "mul", "div")]
    LIBGCC += [f"__{o}{_f}2" for o in ("eq", "ne", "lt", "le", "gt", "ge")]
    LIBGCC += [f"__fix{u}{_f}{i}" for u in ("", "uns") for i in ("si", "di")]
    LIBGCC += [f"__float{u}{i}{_f}" for u in ("", "un") for i in ("si", "di")]
# Where the files are on a disk: the commands typed there name these.
LIB, SYM = "/lib/libc.elf", "/lib/libc.sym"
INCLUDE = "/include"
RCC = f"rcc -I{INCLUDE}"
AS = f"as -l {LIB} {SYM}"


def sh(cmd):
    r = subprocess.run([str(c) for c in cmd], capture_output=True, text=True)
    if r.returncode:
        sys.exit("error: " + " ".join(str(c) for c in cmd[:4]) + " ...\n" + (r.stdout + r.stderr)[-2000:])
    return r.stdout


def _link(run_os, out, objs, elf, more=()):
    libobjs = [out / f"bin/{s.stem}.o" for s in sorted((run_os.OS / "libc").glob("*.c"))]
    sh([isa.find_prefix() + "gcc", *run_os.CFLAGS, f"-T{run_os.OS / 'user/user.ld'}", "-Wl,-z,max-page-size=4096",
        "-Wl,--build-id=none", *more, out / "bin/crt0.o", *objs, *libobjs, "-lgcc", "-o", elf])


def as_base(src=None):
    """The address os/bin/as.c puts a program at."""
    m = re.search(r"#define BASE (0x[0-9a-fA-F]+)u", Path(src or ROOT / "os/bin/as.c").read_text())
    if not m:
        sys.exit("error: no BASE in os/bin/as.c")
    return int(m.group(1), 16)


def library(run_os, out, work):
    """The C library as one file for `as -l`, and its names: crt0, libc and
    LIBGCC (each checked to be in it), linked with main defined as as.c's
    BASE, where as.c puts a jump to the program's main."""
    pre = isa.find_prefix()
    work.mkdir(parents=True, exist_ok=True)
    lib, sym = work / "libc.elf", work / "libc.sym"
    _link(run_os, out, [], lib, [f"-Wl,--defsym,main={as_base():#x}", *[f"-Wl,-u,{n}" for n in LIBGCC]])
    names = [l.split() for l in sh([pre + "nm", "-g", "--defined-only", lib]).splitlines()]
    missing = [n for n in LIBGCC if not any(f[2] == n for f in names)]
    if missing:
        sys.exit(f"error: not in the library: {missing}")
    sym.write_text("".join(f"{f[0]} {f[2]}\n" for f in names if f[2] != "main"))
    sh([pre + "strip", lib])
    return lib, sym


def rcc_for_os(run_os, rcc, out, work):
    """rcc compiled by rcc (the host's, at the path `rcc`) for the system,
    assembled and linked by the GNU tools as scripts/cc_self_test.py does."""
    gcc = isa.find_prefix() + "gcc"
    work.mkdir(parents=True, exist_ok=True)
    libc = run_os.OS / "libc"
    objs = []
    for s in RCC_SRCS:
        asm, obj = work / f"{s}.s", work / f"{s}.o"
        sh([rcc, f"-I{ROOT / 'cc/include'}", f"-I{libc / 'include'}", f"-I{run_os.OS / 'include'}", "-o", asm,
            ROOT / "cc" / s])
        sh([gcc, *run_os.CFLAGS, "-c", asm, "-o", obj])
        objs.append(obj)
    elf = work / "rcc.elf"
    _link(run_os, out, objs, elf, ["-Wl,--gc-sections", "-s"])
    return elf


def program(run_os, src, out, elf):
    """One C file built as scripts/run_os.py builds the programs of os/bin
    (for an assembler with an injected fault in /bin/as's place)."""
    libc = run_os.OS / "libc"
    obj = elf.with_suffix(".o")
    sh([isa.find_prefix() + "gcc", *run_os.CFLAGS, f"-I{run_os.OS / 'include'}", f"-I{libc / 'include'}",
        "-ffunction-sections", "-fdata-sections", "-c", src, "-o", obj])
    _link(run_os, out, [obj], elf, ["-Wl,--gc-sections", "-s"])
    return elf


def disk_files(run_os, rcc, out, work, sys_headers=True):
    """path -> contents (None: a directory) of what compiling needs:
    /bin/rcc, the library and its names in /lib, and in /include rcc's own
    headers (stdarg.h and the like) and the C library's; with sys_headers
    the system's too (sys/..., which the programs of os/bin include)."""
    lib, sym = library(run_os, out, work)
    files = {"/bin/rcc": rcc_for_os(run_os, rcc, out, work).read_bytes(), "/lib": None, LIB: lib.read_bytes(),
             SYM: sym.read_bytes(), INCLUDE: None}
    dirs = [ROOT / "cc/include", run_os.OS / "libc/include"] + ([run_os.OS / "include"] if sys_headers else [])
    for d in dirs:
        for p in sorted(d.rglob("*")):
            name = INCLUDE + "/" + str(p.relative_to(d))
            if name in files and files[name] is not None:
                sys.exit(f"error: two headers named {name}")
            files[name] = None if p.is_dir() else p.read_bytes()
    return files
