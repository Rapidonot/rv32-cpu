#!/usr/bin/env python3
"""The system's own assembler against the GNU assembler (make as-test).

Usage: scripts/as_test.py [--rcc PATH] [--as-src FILE] [-v]

os/bin/as.c (ROADMAP W3, part 2) assembles what rcc writes into a program
for the operating system, so that a C program can be compiled and run
inside it. This test is its first half, on the host:

1. rcc (cc/, built for the host) compiles every file of cc/, tests/cc/ and
   os/bin/ to assembly: the compiler itself, its test programs and the
   system's programs (this assembler among them).
2. os/bin/as.c, compiled for the host, assembles each (with -u: names the
   file does not define are at address 0).
3. The GNU assembler assembles the same file (rv32im, no relaxation) and the
   GNU linker places it as as.c does (code at as.c's BASE, constants on the
   next page, data on the page after, zeroed data behind it, undefined
   names at 0). The code, the constants and the data must be the same
   bytes, and the zeroed data must end at the same address.

With --os, the second half, inside the operating system on the reference
model (64 MiB of RAM; make as-os-test):

4. The disk gets /bin/rcc (rcc compiled by rcc, as scripts/cc_self_test.py
   builds it), the headers, the sources of some of the system's programs,
   and the C library as one file made beforehand, /lib/libc.elf: crt0, libc
   and the routines of libgcc that rcc's code can call (LIBGCC, each
   checked to be in it), linked with main defined as as.c's BASE; its
   names and addresses are /lib/libc.sym.
5. At the shell, /bin/rcc compiles and /bin/as (os/bin/as.c, built like
   every program of os/bin) assembles and links: a small program (FIB),
   and PROGRAMS from os/bin, the assembler among them. Then each is run
   beside the program of the same name in /bin (built by gcc and the GNU
   linker) on the same input, and the two outputs compared by cmp; the
   assembler built this way must write the same file as /bin/as.

Exits non-zero on any difference.
"""
import argparse
import re
import struct
import subprocess
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import run_isa_tests as isa  # noqa: E402

# libgcc's routines that rcc's code can call (cc/gen.c builds the names):
# 64-bit integers, and float and double in software.
LIBGCC = ["__muldi3", "__divdi3", "__udivdi3", "__moddi3", "__umoddi3", "__ashldi3", "__lshrdi3", "__ashrdi3",
          "__extendsfdf2", "__truncdfsf2"]
for _f in ("sf", "df"):
    LIBGCC += [f"__{o}{_f}3" for o in ("add", "sub", "mul", "div")]
    LIBGCC += [f"__{o}{_f}2" for o in ("eq", "ne", "lt", "le", "gt", "ge")]
    LIBGCC += [f"__fix{u}{_f}{i}" for u in ("", "uns") for i in ("si", "di")]
    LIBGCC += [f"__float{u}{i}{_f}" for u in ("", "un") for i in ("si", "di")]
FIB = b"""#include <stdio.h>

static int fib(int n) { return n < 2 ? n : fib(n - 1) + fib(n - 2); }

int main(void) {
    for (int i = 1; i <= 10; i++) printf("fib(%d) = %d\\n", i, fib(i));
    return 0;
}
"""
PROGRAMS = ["libtest", "wc", "sort", "grep", "echo", "sh", "as"]
# name, the command with the program built inside the system, the same with /bin's
CHECKS = [("libtest", "./libtest", "libtest"),
          ("wc", "./wc /src/sh.c", "wc /src/sh.c"),
          ("sort-grep", "./sort /src/wc.c | ./grep -n e", "sort /src/wc.c | grep -n e"),
          ("echo", "./echo one two  three", "/bin/echo one two  three"),
          ("sh", "echo 'echo from the shell; ls /lib | wc' | ./sh", "echo 'echo from the shell; ls /lib | wc' | sh"),
          ("as", "./as -l /lib/libc.elf /lib/libc.sym -o a.txt fib.s", "as -l /lib/libc.elf /lib/libc.sym -o b.txt fib.s")]
OS_RAM = 64 << 20
OS_MAX = 8_000_000_000


def library(pre, out, work):
    """The C library as one file for os/bin/as.c -l, and its names."""
    import run_os  # noqa: E402
    libc = run_os.OS / "libc"
    libobjs = [out / f"bin/{s.stem}.o" for s in sorted(libc.glob("*.c"))]
    base = int(re.search(r"#define BASE (0x[0-9a-fA-F]+)u", (ROOT / "os/bin/as.c").read_text()).group(1), 16)
    lib, sym = work / "libc.elf", work / "libc.sym"
    sh([pre + "gcc", *run_os.CFLAGS, f"-T{run_os.OS / 'user/user.ld'}", "-Wl,-z,max-page-size=4096",
        "-Wl,--build-id=none", f"-Wl,--defsym,main={base:#x}", *[f"-Wl,-u,{n}" for n in LIBGCC],
        out / "bin/crt0.o", *libobjs, "-lgcc", "-o", lib])
    names = [l.split() for l in sh([pre + "nm", "-g", "--defined-only", lib]).splitlines()]
    missing = [n for n in LIBGCC if not any(f[2] == n for f in names)]
    if missing:
        sys.exit(f"error: not in the library: {missing}")
    sym.write_text("".join(f"{f[0]} {f[2]}\n" for f in names if f[2] != "main"))
    sh([pre + "strip", lib])
    return lib, sym


def in_os(rcc, verbose):
    import run_os  # noqa: E402
    import os_session  # noqa: E402
    import cc_self_test  # noqa: E402
    pre = isa.find_prefix()
    gcc = pre + "gcc"
    out = run_os.OUTDIR / "init-as"
    hexf, _ = run_os.build("init", ram=OS_RAM, out=out)
    libc = run_os.OS / "libc"
    work = out / "self"
    work.mkdir(parents=True, exist_ok=True)
    objs = []
    for s in cc_self_test.SRCS:
        asm, obj = work / f"{s}.s", work / f"{s}.o"
        sh([rcc, f"-I{ROOT / 'cc/include'}", f"-I{libc / 'include'}", f"-I{run_os.OS / 'include'}", "-o", asm,
            ROOT / "cc" / s])
        sh([gcc, *run_os.CFLAGS, "-c", asm, "-o", obj])
        objs.append(obj)
    libobjs = [out / f"bin/{s.stem}.o" for s in sorted(libc.glob("*.c"))]
    elf = work / "rcc.elf"
    sh([gcc, *run_os.CFLAGS, f"-T{run_os.OS / 'user/user.ld'}", "-Wl,-z,max-page-size=4096", "-Wl,--build-id=none",
        "-Wl,--gc-sections", "-s", out / "bin/crt0.o", *objs, *libobjs, "-lgcc", "-o", elf])
    lib, sym = library(pre, out, work)

    extra = {"/bin/rcc": elf.read_bytes(), "/lib": None, "/lib/libc.elf": lib.read_bytes(),
             "/lib/libc.sym": sym.read_bytes(), "/src": None, "/work": None, "/work/fib.c": FIB}
    for p in PROGRAMS:
        extra[f"/src/{p}.c"] = (ROOT / "os/bin" / f"{p}.c").read_bytes()
    for h in sorted((ROOT / "os/bin").glob("*.h")):
        extra["/src/" + h.name] = h.read_bytes()
    for d, srcd in (("/inc", ROOT / "cc/include"), ("/libc", libc / "include"), ("/osinc", run_os.OS / "include")):
        extra[d] = None
        for p in sorted(srcd.rglob("*")):
            extra[d + "/" + str(p.relative_to(srcd))] = None if p.is_dir() else p.read_bytes()
    disk = run_os.build_disk(hexf, 8192, extra, tests=False)
    link = "as -l /lib/libc.elf /lib/libc.sym"
    cmds = ["cd /work", f"rcc -I/inc -I/libc -I/osinc -o fib.s fib.c; {link} -o fib fib.s; echo BUILT fib $?"]
    cmds += [f"rcc -I/inc -I/libc -I/osinc -I/src -o {p}.s /src/{p}.c; {link} -o {p} {p}.s; echo BUILT {p} $?"
             for p in PROGRAMS]
    cmds += ["./fib"]
    for name, mine, theirs in CHECKS:
        if name == "as":
            cmds += [mine, theirs]
        else:
            cmds += [f"{mine} > a.txt", f"{theirs} > b.txt"]
        cmds += ["wc -c a.txt", f"cmp a.txt b.txt; echo CHECK {name} $?"]
    cmds += ["exit"]
    typed = os_session.typed_text("\n".join(cmds) + "\n")
    result, output = run_os.run(hexf, "ref", typed, OS_MAX, OS_RAM, disk, work / "disk.out.img",
                                idle=os_session.IDLE, prompts="$", idle_unasked=os_session.IDLE_UNASKED,
                                timeout=3000)
    shown = os_session.visible(output).replace("\r\n", "\n")
    if verbose:
        print(shown)
    lines = shown.splitlines()
    problems = []
    if not result.startswith("RESULT EXIT"):
        problems.append(f"the system did not shut down: {result}")
    for p in ["fib"] + PROGRAMS:
        if f"BUILT {p} 0" not in lines:
            problems.append(f"{p} was not compiled and assembled inside the system: "
                            + "; ".join(l for l in lines if l.startswith(("as:", "rcc:")) or "error" in l)[:300])
    want = [f"fib({i}) = {v}" for i, v in zip(range(1, 11), (1, 1, 2, 3, 5, 8, 13, 21, 34, 55))]
    at = lines.index("$ ./fib") if "$ ./fib" in lines else -1
    if at < 0 or lines[at + 1:at + 11] != want:
        problems.append(f"./fib printed {lines[at + 1:at + 11] if at >= 0 else None}")
    for name, _, _ in CHECKS:
        if f"CHECK {name} 0" not in lines:
            problems.append(f"{name}: built inside the system, it does not print what /bin's prints "
                            f"({[l for l in lines if l.startswith('CHECK ' + name)]})")
    sizes = [int(l.split()[0]) for l in lines if l.endswith(" a.txt") and l.split()[0].isdigit()]
    if len(sizes) != len(CHECKS) or not all(sizes):
        problems.append(f"the outputs compared are {sizes} bytes long: {len(CHECKS)} that are not empty expected")
    for x in problems:
        print("FAIL " + x)
    insns = result.split("cycles=")[-1] if "cycles=" in result else "?"
    print(f"as, inside the system (reference model): {len(PROGRAMS) + 1} programs compiled by /bin/rcc and "
          f"assembled and linked by /bin/as; {len(CHECKS) - len([x for x in problems if x.split(':')[0] in dict((c[0], 1) for c in CHECKS)])} "
          f"of {len(CHECKS)} print what the programs in /bin print (outputs of {sizes} bytes); {insns} instructions")
    return 1 if problems else 0


ROOT = isa.ROOT
OUT = isa.BUILD / "as"
LD = """OUTPUT_ARCH("riscv")
SECTIONS {
  . = %#x;
  .text : { *(.text .text.*) }
  . = ALIGN(4096);
  .rodata : { *(.rodata .rodata.*) }
  . = ALIGN(4096);
  .data : { *(.data .data.*) }
  .bss : { *(.bss .bss.*) }
  /DISCARD/ : { *(.comment) *(.riscv.attributes) *(.note*) }
}
"""


def sh(cmd):
    r = subprocess.run([str(c) for c in cmd], capture_output=True, text=True)
    if r.returncode:
        sys.exit("error: " + " ".join(str(c) for c in cmd[:4]) + " ...\n" + (r.stdout + r.stderr)[-2000:])
    return r.stdout


def segments(elf):
    """flags -> (address, bytes in the file, size in memory) of an ELF file's segments."""
    b = elf.read_bytes()
    phoff, = struct.unpack_from("<I", b, 28)
    phnum, = struct.unpack_from("<H", b, 44)
    out = {}
    for i in range(phnum):
        _, off, va, _, fs, ms, fl, _ = struct.unpack_from("<8I", b, phoff + 32 * i)
        out[fl] = (va, b[off:off + fs], ms)
    return out


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--rcc", default=str(isa.BUILD / "cc/rcc"))
    ap.add_argument("--as-src", default=str(ROOT / "os/bin/as.c"), help="the assembler's source (for injected faults)")
    ap.add_argument("--os", action="store_true", help="the second half: inside the operating system")
    ap.add_argument("-v", action="store_true")
    a = ap.parse_args()
    if a.os:
        sys.exit(in_os(a.rcc, a.v))
    pre = isa.find_prefix()
    OUT.mkdir(parents=True, exist_ok=True)
    src = Path(a.as_src).read_text()
    m = re.search(r"#define BASE (0x[0-9a-fA-F]+)u", src)
    if not m:
        sys.exit("error: no BASE in " + a.as_src)
    ld = OUT / "as_test.ld"
    ld.write_text(LD % int(m.group(1), 16))
    exe = OUT / "as_host"
    sh(["cc", "-std=c99", "-O2", "-Wall", "-Wextra", "-Werror", "-o", exe, a.as_src])

    files = sorted((ROOT / "cc").glob("*.c")) + sorted((ROOT / "tests/cc").glob("*.c")) + \
        sorted((ROOT / "os/bin").glob("*.c"))
    incs = [f"-I{ROOT / d}" for d in ("cc/include", "os/libc/include", "os/include", "tests/cc", "os/bin",
                                    "gpu/driver", "sw/npudemo")]
    bad, total = 0, 0
    for f in files:
        name = f"{f.parent.name}_{f.stem}"
        asm, mine, obj, gnu = (OUT / f"{name}{e}" for e in (".s", ".elf", ".o", ".gnu"))
        sh([a.rcc, *incs, "-o", asm, f])
        why = []
        r = subprocess.run([str(exe), "-u", "-o", str(mine), str(asm)], capture_output=True, text=True)
        if r.returncode:
            why.append("as: " + r.stderr.strip()[-200:])
        else:
            sh([pre + "gcc", "-march=rv32im", "-mabi=ilp32", "-mno-relax", "-c", asm, "-o", obj])
            sh([pre + "ld", "-melf32lriscv", "-T", ld, "--unresolved-symbols=ignore-all", "--no-relax", obj, "-o", gnu])
            got = segments(mine)
            for sec, flags in ((".text", 5), (".rodata", 4), (".data", 6)):
                raw = OUT / f"{name}.bin"
                sh([pre + "objcopy", "-O", "binary", "-j", sec, gnu, raw])
                want, have = raw.read_bytes(), got.get(flags, (0, b"", 0))[1]
                total += len(want)
                if want != have:
                    i = next((i for i, (x, y) in enumerate(zip(want, have)) if x != y), min(len(want), len(have)))
                    why.append(f"{sec}: {len(have)} bytes for the GNU assembler's {len(want)}, the first "
                               f"difference at {i:#x}")
            for line in sh([pre + "readelf", "-S", "-W", gnu]).splitlines():
                fld = line.replace("[ ", "[").split()
                if len(fld) > 5 and fld[1] == ".bss":
                    end = int(fld[3], 16) + int(fld[5], 16)
                    va, _, ms = got.get(6, (0, b"", 0))
                    if va + ms != end:
                        why.append(f".bss ends at {va + ms:#x}, the GNU linker's at {end:#x}")
        if why or a.v:
            print(("FAIL " if why else "ok   ") + str(f.relative_to(ROOT)) + (": " + "; ".join(why) if why else ""))
        bad += bool(why)
    print(f"as: {len(files) - bad} of {len(files)} files of rcc's assembly give the GNU assembler's bytes "
          f"({total} bytes compared)")
    sys.exit(1 if bad else 0)


if __name__ == "__main__":
    main()
