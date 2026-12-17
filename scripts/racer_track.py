#!/usr/bin/env python3
"""The racer's circuit (os/bin/racer3d.c, TRACK): is it one a road can be
laid on?

Usage: scripts/racer_track.py [--print]

Reads the table TRACK out of os/bin/racer3d.c, lays the same Catmull-Rom
spline through it as track_build() there (16 pieces between two points),
and requires what the game's drawing and its comments rely on:

  - no curve tighter than 30 m: the grass's inner edge is 25 m from the
    road's middle and must not fold over itself;
  - pieces of 3 to 7 m (the texture's dashes, and DRAW pieces reach far
    enough);
  - no slope steeper than 10%;
  - two stretches that are not neighbours never nearer than 60 m: the
    pieces are drawn far to near along the road, with no depth buffer, so
    another stretch must not come into the picture's foreground;
  - the length the comment gives, 1,141 m.

This is arithmetic in floating point on the host, not the game's integers:
it checks the table, not track_build(). `make gfx-test` runs it.
"""
import math
import re
import sys
from pathlib import Path

SRC = Path(__file__).resolve().parent.parent / "os/bin/racer3d.c"
SUB = 16
MIN_RADIUS, PIECE, MAX_SLOPE, MIN_APART, LENGTH = 30.0, (3.0, 7.0), 0.10, 60.0, 1141


def table():
    m = re.search(r"TRACK\[NCTRL\]\[3\] = \{(.*?)\};", SRC.read_text(), re.S)
    if not m:
        sys.exit("racer_track: no table TRACK in " + str(SRC))
    return [tuple(int(v) for v in row.split(",")) for row in re.findall(r"\{([^{}]*)\}", m.group(1))]


def measure(t):
    n = len(t)
    p = []
    for c in range(n):
        ctl = t[c - 1], t[c], t[(c + 1) % n], t[(c + 2) % n]
        for j in range(SUB):
            j2, j3 = j * j, j * j * j
            w = [-j3 + 2 * SUB * j2 - SUB * SUB * j, 3 * j3 - 5 * SUB * j2 + 2 * SUB ** 3,
                 -3 * j3 + 4 * SUB * j2 + SUB * SUB * j, j3 - SUB * j2]
            p.append(tuple(sum(w[k] * q[i] for k, q in enumerate(ctl)) / (2 * SUB ** 3) for i in range(3)))
    n = len(p)
    seg = [math.dist(p[i][:2], p[(i + 1) % n][:2]) for i in range(n)]
    radius = math.inf
    for i in range(n):
        a, b, c = p[i - 1], p[i], p[(i + 1) % n]
        d = (math.atan2(c[0] - b[0], c[1] - b[1]) - math.atan2(b[0] - a[0], b[1] - a[1]) + math.pi) % (2 * math.pi) - math.pi
        if abs(d) > 1e-9:
            radius = min(radius, seg[i] / abs(d))
    slope = max(abs(p[(i + 1) % n][2] - p[i][2]) / seg[i] for i in range(n))
    apart = min(math.dist(p[i][:2], p[j][:2]) for i in range(n) for j in range(i + 1, n) if min(j - i, n - (j - i)) > 24)
    return sum(seg), min(seg), max(seg), radius, slope, apart


def main():
    t = table()
    length, short, long_, radius, slope, apart = measure(t)
    line = (f"racer's track: {len(t)} points, {length:.0f} m, pieces of {short:.1f} to {long_:.1f} m, least radius "
            f"{radius:.1f} m, steepest {slope * 100:.1f}%, stretches at least {apart:.1f} m apart")
    bad = []
    if len(t) != 16:
        bad.append(f"{len(t)} points, not 16")
    if radius < MIN_RADIUS:
        bad.append(f"a curve of {radius:.1f} m radius, under {MIN_RADIUS:.0f}")
    if short < PIECE[0] or long_ > PIECE[1]:
        bad.append(f"pieces of {short:.1f} to {long_:.1f} m, not within {PIECE[0]:.0f} to {PIECE[1]:.0f}")
    if slope > MAX_SLOPE:
        bad.append(f"a slope of {slope * 100:.1f}%")
    if apart < MIN_APART:
        bad.append(f"two stretches {apart:.1f} m apart, under {MIN_APART:.0f}")
    if round(length) != LENGTH:
        bad.append(f"{length:.0f} m long, not the {LENGTH} the game's comment gives")
    if bad:
        print(line + ": FAILED")
        for b in bad:
            print("  " + b)
        sys.exit(1)
    print(line + ": ok")


if __name__ == "__main__":
    main()
