#!/usr/bin/env python3
"""Test rcc, this project's C compiler (cc/, ROADMAP X2), against gcc.

Usage: scripts/cc_test.py [--rcc PATH] [--ref PATH] [-k NAME] [-v]

Every program tests/cc/*.c is compiled twice: by rcc (to assembly, which
the GNU assembler of the RISC-V toolchain assembles) and by gcc (-O2). Each
is linked with the same sw/common (crt0.S and libc.c, compiled by gcc) and
run on the reference model as the SoC (ref/rv32_ref.c, +soc=1). The two
runs must both reach exit() and print exactly the same; the programs print
enough of what they compute (hashes of every result, in arith.c) that a
wrong instruction shows. A program must also print something besides the
exit line, so an empty program cannot pass. tests/cc/helpers/NAME.c, if
it exists, is compiled by gcc and linked with both builds of NAME.c: in
rcc's build calls then cross between the two compilers' code, which tests
rcc's calling convention against gcc's.

tests/cc/errors/*.c are programs rcc must refuse: each must make rcc exit
non-zero with a message naming the file and line; its first line is a
comment "// error: <text>" giving a piece of the expected message.

Exits non-zero if any program fails.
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
TESTS = ROOT / "tests/cc"
OUT = isa.BUILD / "cc/tests"
RAM = 1 << 20
MAX_INSNS = 200_000_000
ARCH = ["-march=rv32im_zicsr", "-mabi=ilp32"]


def sh(cmd, **kw):
    r = subprocess.run([str(c) for c in cmd], capture_output=True, text=True, **kw)
    return r.returncode, r.stdout + r.stderr


def common_objs(prefix):
    """sw/common's crt0 and libc, compiled once by gcc."""
    OUT.mkdir(parents=True, exist_ok=True)
    objs = []
    for src in ("crt0.S", "libc.c"):
        o = OUT / (src + ".o")
        rc, msg = sh([prefix + "gcc", *ARCH, "-O2", "-ffreestanding", "-fno-builtin", "-nostdlib",
                      f"-I{ROOT / 'sw/common'}", "-c", ROOT / "sw/common" / src, "-o", o])
        if rc:
            sys.exit(f"error: building sw/common/{src}:\n{msg}")
        objs.append(o)
    return objs


def link(prefix, objs, inputs, stem):
    elf, binf, hexf = OUT / f"{stem}.elf", OUT / f"{stem}.bin", OUT / f"{stem}.hex"
    rc, msg = sh([prefix + "gcc", *ARCH, "-nostdlib", "-static", f"-T{ROOT / 'sw/common/link.ld'}",
                  f"-Wl,--defsym=__ram_size={RAM}", *objs, *inputs, "-lgcc", "-o", elf])
    if rc:
        return None, "link failed:\n" + msg[-3000:]
    subprocess.run([prefix + "objcopy", "-O", "binary", str(elf), str(binf)], check=True)
    data = binf.read_bytes()
    data += b"\0" * (-len(data) % 4)
    with hexf.open("w") as f:
        for (w,) in struct.iter_unpack("<I", data):
            f.write(f"{w:08x}\n")
    return hexf, None


def run(ref, hexf):
    r = subprocess.run([str(ref), "+soc=1", f"+ram={RAM}", f"+hex={hexf}", f"+max_cycles={MAX_INSNS}"],
                       capture_output=True, timeout=900)
    text = r.stdout.decode("latin-1")
    lines = text.splitlines(keepends=True)
    cut = next((i for i, l in enumerate(lines) if l.startswith("RESULT ")), len(lines))
    result = lines[cut].strip() if cut < len(lines) else "RESULT NONE"
    m = re.search(r"cycles=(\d+)", result)
    return "".join(lines[:cut]), result, int(m.group(1)) if m else 0


def first_difference(a, b):
    al, bl = a.splitlines(), b.splitlines()
    for i, (x, y) in enumerate(zip(al, bl)):
        if x != y:
            return f"line {i + 1}: rcc {x!r}, gcc {y!r}"
    return f"line {min(len(al), len(bl)) + 1}: rcc has {len(al)} lines, gcc {len(bl)}"


def test_program(prefix, rcc, ref, objs, src, verbose):
    stem = src.stem
    # tests/cc/helpers/<name>.c, if there is one, is always gcc's: linked
    # with both builds, so that in rcc's, calls cross between the two
    # compilers (the calling convention is tested against gcc's).
    helper = TESTS / "helpers" / src.name
    if helper.exists():
        hobj = OUT / f"{stem}.helper.o"
        rc, msg = sh([prefix + "gcc", *ARCH, "-O2", "-ffreestanding", "-fno-builtin", "-w", f"-I{TESTS}",
                      "-c", helper, "-o", hobj])
        if rc:
            return f"gcc cannot compile {helper.name}:\n{msg[-2000:]}", None
        objs = objs + [hobj]
    asm = OUT / f"{stem}.rcc.s"
    rc, msg = sh([rcc, f"-I{TESTS}", "-o", asm, src])
    if rc:
        return f"rcc refused it:\n{msg.strip()}", None
    obj = OUT / f"{stem}.rcc.o"
    rc, msg = sh([prefix + "gcc", *ARCH, "-c", asm, "-o", obj])
    if rc:
        return f"rcc's assembly does not assemble:\n{msg[-2000:]}", None
    hex_rcc, err = link(prefix, objs, [obj], f"{stem}.rcc")
    if err:
        return err, None
    gobj = OUT / f"{stem}.gcc.o"
    rc, msg = sh([prefix + "gcc", *ARCH, "-O2", "-ffreestanding", "-fno-builtin", "-w", f"-I{TESTS}",
                  "-c", src, "-o", gobj])
    if rc:
        return f"gcc cannot compile it:\n{msg[-2000:]}", None
    hex_gcc, err = link(prefix, objs, [gobj], f"{stem}.gcc")
    if err:
        return err, None
    out_r, res_r, n_r = run(ref, hex_rcc)
    out_g, res_g, n_g = run(ref, hex_gcc)
    (OUT / f"{stem}.rcc.out").write_text(out_r, encoding="latin-1")
    (OUT / f"{stem}.gcc.out").write_text(out_g, encoding="latin-1")
    if not res_g.startswith("RESULT EXIT"):
        return f"the gcc build did not reach exit(): {res_g}", None
    if not res_r.startswith("RESULT EXIT"):
        return f"the rcc build did not reach exit(): {res_r}\n  its output ends: {out_r[-300:]!r}", None
    if out_r != out_g:
        return "output differs from gcc's at " + first_difference(out_r, out_g), None
    body = [l for l in out_r.splitlines() if l.strip() and not l.startswith("[exit")]
    if not body:
        return "the program printed nothing", None
    if verbose:
        print(out_r)
    return None, (len(out_r.splitlines()), n_r, n_g)


def test_error(rcc, src):
    first = src.read_text().splitlines()[0]
    m = re.match(r"//\s*error:\s*(.*)", first)
    if not m:
        return "first line must be '// error: <text>'"
    rc, msg = sh([rcc, "-o", OUT / "err.s", src])
    if rc == 0:
        return "rcc accepted it"
    if m.group(1).strip() not in msg:
        return f"message does not contain {m.group(1).strip()!r}: {msg.strip()}"
    if not re.search(re.escape(src.name) + r":\d+:", msg):
        return f"message does not name the file and line: {msg.strip()}"
    return None


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--rcc", default=str(isa.BUILD / "cc/rcc"))
    ap.add_argument("--ref", default=str(isa.BUILD / "ref/rv32_ref"))
    ap.add_argument("--out", help="where to build (default build/cc/tests)")
    ap.add_argument("-k", help="only programs whose name contains this")
    ap.add_argument("-v", action="store_true")
    a = ap.parse_args()
    global OUT
    if a.out:
        OUT = Path(a.out)
    prefix = isa.find_prefix()
    objs = common_objs(prefix)
    progs = sorted(TESTS.glob("*.c"))
    errs = sorted((TESTS / "errors").glob("*.c"))
    if a.k:
        progs = [p for p in progs if a.k in p.name]
        errs = [p for p in errs if a.k in p.name]
    failed = 0
    lines = insns_r = insns_g = 0
    for src in progs:
        err, stats = test_program(prefix, a.rcc, a.ref, objs, src, a.v)
        if err:
            failed += 1
            print(f"FAIL {src.relative_to(ROOT)}: {err}")
        else:
            lines += stats[0]
            insns_r += stats[1]
            insns_g += stats[2]
            print(f"ok   {src.relative_to(ROOT)}: {stats[0]} lines as gcc's; "
                  f"{stats[1]} instructions (gcc -O2: {stats[2]})")
    for src in errs:
        err = test_error(a.rcc, src)
        if err:
            failed += 1
            print(f"FAIL {src.relative_to(ROOT)}: {err}")
    n = len(progs) + len(errs)
    print(f"rcc: {n - failed} of {n} pass ({len(progs)} programs, {lines} lines of output equal to gcc's, "
          f"{insns_r} instructions run against gcc's {insns_g}; {len(errs)} programs refused as they should be)")
    return 1 if failed or n == 0 else 0


if __name__ == "__main__":
    sys.exit(main())
