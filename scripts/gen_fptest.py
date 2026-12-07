#!/usr/bin/env python3
"""Write os/bin/fptest_data.h: what the C library's conversions between
doubles and text must produce (os/libc/float.c, tested by os/bin/libtest.c).

Usage: scripts/gen_fptest.py [--check] [--full FILE]

Without --full: the short table that is checked in and compiled into
libtest, a few hundred cases, because every one of them costs simulated
time. With --full FILE: about 4,500 cases, for the same float.c compiled
for the host (os/tests/fphost.c, `make fp-host`), where they cost nothing.

The expected results come from Python, whose float formatting and parsing
are correctly rounded (David Gay's algorithms), and for the hard cases from
its decimal module, which computes exactly: the decimal expansion of the
point half-way between two neighbouring doubles must round to the even one,
and the same digits with one more non-zero digit 800 places on must not.
The file is generated with a fixed seed and checked in; --check fails if it
is not what this script would write.
"""
import random
import struct
import sys
from decimal import Decimal, getcontext
from pathlib import Path

OUT = Path(__file__).resolve().parent.parent / "os/bin/fptest_data.h"
getcontext().prec = 2000


def bits(x):
    return struct.unpack("<Q", struct.pack("<d", x))[0]


def dbl(b):
    return struct.unpack("<d", struct.pack("<Q", b))[0]


def hexfloat(x):
    """What C's %a prints (glibc's way: no trailing zeros)."""
    if x == 0:
        return "0x0p+0"
    h = abs(x).hex()                    # 0x1.8000000000000p+0
    mant, exp = h.split("p")
    mant = mant.rstrip("0").rstrip(".")
    return f"{mant}p{int(exp):+d}"


def cq(s):
    return '"' + s.replace("\\", "\\\\").replace('"', '\\"') + '"'


def main():
    full = "--full" in sys.argv
    out = Path(sys.argv[sys.argv.index("--full") + 1]) if full else OUT
    rnd = random.Random(20261207)
    special = [0.0, 1.0, 0.1, 0.5, 2.5, 3.5, 1e21, 1e22, 1e23, 123456789.0, 0.000123456, 9.9996, 99999.5, 0.3,
               1 / 3, 2 / 3, 1e-5, 1e-4, 123456.0, 1234567.0, 5e-324, 2.2250738585072014e-308,
               2.225073858507201e-308, 1.7976931348623157e308, 4.35, 0.285, 1.005, 2.675, 1e15, 1e16, 1e17,
               9007199254740992.0, 9007199254740993.0, 0.1 + 0.2, 100.0, 1e100, 1e-100, 6.02214076e23, 255.0]
    values = special + [-v for v in special[:12]]
    for _ in range(140 if full else 16):
        values.append(dbl(rnd.getrandbits(64) & ~(0x7ff << 52) | rnd.randrange(1, 2046) << 52))    # any exponent
    for _ in range(60 if full else 8):
        values.append(rnd.uniform(-1000, 1000))
    for _ in range(20 if full else 4):
        values.append(dbl(rnd.getrandbits(52) | rnd.getrandbits(1) << 63))                         # subnormals
    for _ in range(30 if full else 4):
        values.append(float(rnd.randrange(-10**6, 10**6)) / rnd.choice([1, 2, 4, 8, 10, 100, 1000]))
    formats = ["%g", "%e", "%f", "%.17g", "%.0e", "%.0f", "%.3f", "%.1f", "%.10e", "%.14g", "%.1g", "%.3g",
               "%12.4f", "%-12.3e|", "%+.2f", "%012.3f", "% g", "%#g", "%#.0f", "%G", "%E", "%.40f", "%.30e",
               "%.99f", "%5.2f"]
    fmt_cases = []
    for i, v in enumerate(values):
        for f in (formats if full and i < len(special) else rnd.sample(formats, 4 if full else 3)):
            fmt_cases.append((bits(v), f, f % v))
        fmt_cases.append((bits(v), "%a", ("-" if v < 0 or bits(v) >> 63 else "") + hexfloat(v)))
    for v, f, want in [(float("inf"), "%f", "inf"), (float("-inf"), "%e", "-inf"), (float("inf"), "%8G|", "     INF|"),
                       (float("inf"), "%08.2f|", "     inf|"), (-0.0, "%g", "-0"), (-0.0, "%f", "-0.000000"),
                       (1.0, "%.3a", "0x1.000p+0"), (1.999, "%.1a", "0x2.0p+0"), (0.5, "%A", "0X1P-1"),
                       (1.0, "%#a", "0x1.p+0"), (255.0, "%012a", "0x0001.fep+7")]:
        fmt_cases.append((bits(v), f, want))
    nanbits = 0x7ff8000000000000

    parse_cases = []
    for v in values:
        texts = sorted({repr(v), "%.17e" % v, "%.20g" % v, "%.6g" % v, "%.3e" % v, "%f" % v})
        for text in (texts if full else rnd.sample(texts, 2)):
            parse_cases.append((text, bits(float(text)), len(text)))
        if v == v and abs(v) != float("inf"):
            parse_cases.append((v.hex(), bits(v), len(v.hex())))
    # Half-way points: exactly between two neighbours, and a hair to either side.
    for _ in range(60 if full else 8):
        b = rnd.getrandbits(52) | rnd.randrange(0, 2046) << 52
        lo, hi = Decimal(dbl(b)), Decimal(dbl(b + 1))
        mid = (lo + hi) / 2
        text = format(mid, "f") if rnd.random() < 0.5 else format(mid, "e").replace("e", "E")
        even = b if b % 2 == 0 else b + 1
        parse_cases.append((text, even, len(text)))
        tiny = Decimal(10) ** (mid.adjusted() - 900)
        up, down = format(mid + tiny, "e"), format(mid - tiny, "e")
        parse_cases.append((up, b + 1, len(up)))
        parse_cases.append((down, b, len(down)))
    for text, v, used in [("0", 0.0, 1), ("-0", -0.0, 2), ("  +1.5e1x", 15.0, 8), ("1e", 1.0, 1), ("1e+", 1.0, 1),
                          (".5", 0.5, 2), ("5.", 5.0, 2), ("1e400", float("inf"), 5), ("-1e400", float("-inf"), 6),
                          ("1e-400", 0.0, 6), ("-1e-400", -0.0, 7), ("inf", float("inf"), 3),
                          ("-Infinity!", float("-inf"), 9), ("INFINIT", float("inf"), 3), ("0x1p-1074", 5e-324, 9),
                          ("0x1p-1075", 0.0, 9), ("0x1.8p-1075", 5e-324, 11), ("0x.8p1", 1.0, 6),
                          ("0x1.fffffffffffff8p1023", float("inf"), 23), ("0x1.fffffffffffff7p1023", 1.7976931348623157e308, 23),
                          ("0x10", 16.0, 4), ("0x1.8", 1.5, 5), ("0x1p", 1.0, 3), ("0xg", 0.0, 1),
                          ("1" + "0" * 400 + "e-400", 1.0, 406), ("0." + "0" * 400 + "1e401", 1.0, 407),
                          ("4.9406564584124654e-324", 5e-324, 23), ("2.4703282292062327e-324", 0.0, 23),
                          ("2.4703282292062328e-324", 5e-324, 23), ("1.7976931348623158e308", 1.7976931348623157e308, 22),
                          ("1.7976931348623159e308", float("inf"), 22), ("hello", 0.0, 0), ("", 0.0, 0), ("-", 0.0, 0),
                          (".", 0.0, 0), ("+.e1", 0.0, 0), ("1_000", 1.0, 1), ("12abc", 12.0, 2)]:
        parse_cases.append((text, bits(v), used))

    lines = ["/* Generated by scripts/gen_fptest.py: do not edit. Each double is given as",
             " * its 64 bits. */",
             "static const struct { unsigned long long bits; const char *fmt, *want; } fp_format[] = {"]
    lines += [f"    {{ 0x{b:016x}ull, {cq(f)}, {cq(w)} }}," for b, f, w in fmt_cases]
    lines += [f"    {{ 0x{nanbits:016x}ull, \"%f\", \"nan\" }}, {{ 0x{nanbits:016x}ull, \"%5G|\", \"  NAN|\" }},", "};",
              "static const struct { const char *text; unsigned long long bits; int used; } fp_parse[] = {"]
    lines += [f"    {{ {cq(t)}, 0x{b:016x}ull, {u} }}," for t, b, u in parse_cases]
    lines += ["};", ""]
    text = "\n".join(lines)
    if "--check" in sys.argv:
        if out.read_text() != text:
            sys.exit(f"error: {out} is not what scripts/gen_fptest.py writes")
        print(f"{out.name}: up to date, {len(fmt_cases) + 2} formats, {len(parse_cases)} texts")
        return
    out.parent.mkdir(parents=True, exist_ok=True)
    out.write_text(text)
    print(f"wrote {out}: {len(fmt_cases) + 2} formats, {len(parse_cases)} texts")


if __name__ == "__main__":
    main()
