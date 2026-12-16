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

Exits non-zero on any difference. (Whether the programs then run, linked
with the C library inside the system, is the second half: not written yet.)
"""
import argparse
import re
import struct
import subprocess
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import run_isa_tests as isa  # noqa: E402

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
    ap.add_argument("-v", action="store_true")
    a = ap.parse_args()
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
