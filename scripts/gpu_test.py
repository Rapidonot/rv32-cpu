#!/usr/bin/env python3
"""The GPU (gpu/rtl/gpu.v) against its reference model (gpu/model), pixel
for pixel.

Usage: scripts/gpu_test.py [--sim verilator|iverilog] [--random N] [--only NAME]
                           [--stall 0|1|both] [--mutants [--check] [--match REGEX]]
                           [--png DIR] [--docs [--check]] [--build DIR]

Every case is a memory image (command lists, textures) and a list of steps
(lists to start one after the other). The model's program and the RTL's
testbench (tb/tb_gpu.v) each write the registers, the framebuffer and the
depth buffer after every step; the two files must be equal.

The cases:
  * directed scenes, one per kind of command and per way of going wrong
    (SCENES below);
  * random command lists (--random N of them, default 40): triangles set
    up from random corners with random flags, fills, copies, blits, words
    of noise as triangles, lists that end in a bad command or run off the
    end of memory.

The model is not only compared with the RTL. Three things about it are
checked here against something that is not the model:
  * flat triangles, against a rasteriser in this file that evaluates the
    edge functions at every pixel from the corners (no stepping);
  * a fan of triangles that share edges, that every pixel is drawn exactly
    once (the COUNT register against the union's size);
  * fills and copies, against the same done on a Python list.

--mutants: every deliberate bug in tests/gpu_mutants.txt is applied to a
copy of gpu/rtl/gpu.v and must make at least one case differ.

--v2 (ROADMAP G2a): GPU v2, gpu/rtl/gpu2.v, and the model with its v2
set, so that command 5 is TRI_VERTS, a triangle by its corners, and 6
TRI_PERSP, the same with 1/w at each corner and a perspective-correct
texture. G1's scenes are run on that file too ('errors' with 7 as the
command that is none, where G1 has 5), then scenes of TRI_VERTS and
TRI_PERSP (V2_SCENES below) and random lists in which triangles come as
TRI_VERTS, as TRI_PERSP, as TRI, and as fifteen or eighteen words of
noise; and the 26 words of every set-up (29 for TRI_PERSP) must be the
model's. With
--mutants the bugs are those of tests/gpu2_mutants.txt and, since gpu2.v
holds all of G1 again, those of tests/gpu_mutants.txt applied to gpu2.v
(all but gpu_bad_op_accepted, "5 is taken for a command": there it is one).
"""
import argparse
import random
import re
import shutil
import subprocess
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
sys.path.insert(0, str(ROOT / "scripts"))
GPU_RTL = ROOT / "gpu/rtl"

W, H = 160, 120
BASE = 0x8000_0000
MEM_WORDS = 65536
END, FILL, COPY, BLIT, TRI = range(5)
TRI_VERTS = 5          # GPU v2
TRI_PERSP = 6          # GPU v2, step 2
F_COLOUR, F_DEPTH, F_KEY = 1 << 8, 1 << 9, 1 << 8
T_GOURAUD, T_TEX, T_ZTEST, T_ZWRITE, T_DITHER, T_KEY = (1 << b for b in range(8, 14))
M32 = 0xffff_ffff

# The palette the pictures are written with (the GPU knows only numbers):
# black, six colours, a grey ramp from 7 to 15.
PALETTE = [(0, 0, 0), (170, 0, 0), (0, 170, 0), (170, 85, 0), (0, 0, 170), (170, 0, 170), (0, 170, 170)] + \
          [(40 + 26 * i,) * 3 for i in range(9)]


# ------------------------------------------------------------------ commands
def xy(x, y):
    return (x & 0xffff) | (y & 0xffff) << 16


def fill(x0, y0, x1, y1, colour=None, depth=None):
    flags = (F_COLOUR if colour is not None else 0) | (F_DEPTH if depth is not None else 0)
    return [FILL | flags, xy(x0, y0), xy(x1, y1), (colour or 0) | (depth or 0) << 16]


def clear(colour=0, depth=0xffff):
    return fill(0, 0, W - 1, H - 1, colour, depth)


def copy(sx, sy, dx, dy, w, h, key=None):
    return [COPY | (F_KEY | key << 16 if key is not None else 0), xy(sx, sy), xy(dx, dy), w | h << 16]


def blit(addr, dx, dy, w, h, key=None):
    return [BLIT | (F_KEY | key << 16 if key is not None else 0), addr, xy(dx, dy), w | h << 16]


def setup(verts):
    """Triangle setup, as a driver will do it: from three corners
    (x, y in sixteenths of a pixel, then z, shade, u, v as 16.16 numbers) to
    the box, the three edge functions and the four planes, each as its value
    at the box's first pixel centre and its steps right and down. None if
    nothing is to be drawn."""
    (xa, ya), (xb, yb), (xc, yc) = [v[:2] for v in verts]
    area = (xb - xa) * (yc - ya) - (yb - ya) * (xc - xa)
    if area == 0:
        return None
    if area < 0:
        verts = [verts[0], verts[2], verts[1]]
        area = -area
    px = [v[0] for v in verts]
    py = [v[1] for v in verts]
    # Pixels whose centres (16 X + 8, 16 Y + 8) can be inside.
    x0 = max(0, (min(px) - 8 + 15) >> 4)
    y0 = max(0, (min(py) - 8 + 15) >> 4)
    x1 = min(W - 1, (max(px) - 8) >> 4)
    y1 = min(H - 1, (max(py) - 8) >> 4)
    if x0 > x1 or y0 > y1:
        return None
    cx, cy = 16 * x0 + 8, 16 * y0 + 8
    words = [xy(x0, y0), xy(x1, y1)]
    for i in range(3):
        ax, ay = verts[i][:2]
        bx, by = verts[(i + 1) % 3][:2]
        a, b = -(by - ay), bx - ax
        e = b * (cy - ay) + a * (cx - ax)
        # Top-left rule: a pixel exactly on an edge belongs to the triangle
        # only if the edge is a left one or a horizontal top one.
        if not (a > 0 or (a == 0 and b > 0)):
            e -= 1
        words += [e & M32, (16 * a) & M32, (16 * b) & M32]
    for k in range(2, 6):
        v0, v1, v2 = (v[k] for v in verts)
        nx = (v1 - v0) * (py[2] - py[0]) - (v2 - v0) * (py[1] - py[0])
        ny = (v2 - v0) * (px[1] - px[0]) - (v1 - v0) * (px[2] - px[0])
        start = v0 + (nx * (cx - px[0]) + ny * (cy - py[0])) // area
        if k in (2, 3):
            start += 0x8000     # half a unit, so that stepping errors do not cross a whole one
        words += [start & M32, (16 * nx // area) & M32, (16 * ny // area) & M32]
    return words


def tri(verts, flags=0, colour=0, key=0, tex=0, lw=0, lh=0):
    """verts: (x, y, z, shade, u, v) in pixels (floats allowed), depth
    0..65535, shade in colour numbers, texels."""
    fixed = [(round(x * 16), round(y * 16), int(z) << 16, round(s * 16) << 16, round(u * 65536), round(v * 65536))
             for x, y, z, s, u, v in verts]
    s = setup(fixed)
    if s is None:
        return []
    return [TRI | flags | colour << 16 | key << 20] + s + [tex, lw | lh << 4]


def fixed_corner(c):
    x, y, z, s, u, v = c
    return [xy(round(x * 16), round(y * 16)), (int(z) & 0xffff) | (round(s * 16) & 0xff) << 16,
            round(u * 65536) & M32, round(v * 65536) & M32]


def tri_verts(verts, flags=0, colour=0, key=0, tex=0, lw=0, lh=0):
    """GPU v2's command for the triangle that tri() sets up: the corners as
    they are, 15 words, whether or not there is anything to draw."""
    return [TRI_VERTS | flags | colour << 16 | key << 20] + sum((fixed_corner(c) for c in verts), []) + [tex, lw | lh << 4]


def tri_persp(verts, ws, flags=0, colour=0, key=0, tex=0, lw=0, lh=0, raw_q=None):
    """GPU v2's TRI_PERSP, 18 words: tri_verts' corners, each with its w (1
    or more): a fifth word q = 65536 / w, and u and v multiplied by q (as
    the driver's gpu_tri_persp does). raw_q: the three q words as given
    instead (bits above the 17 are for the GPU to ignore)."""
    words = [TRI_PERSP | flags | colour << 16 | key << 20]
    for i, (c, w) in enumerate(zip(verts, ws)):
        q = min(0x1ffff, round(65536 / w))
        f = fixed_corner(c)

        def by_q(t):
            return ((t - (1 << 32) if t >> 31 else t) * q >> 16) & M32
        words += [f[0], f[1], by_q(f[2]), by_q(f[3]), q if raw_q is None else raw_q[i]]
    return words + [tex, lw | lh << 4]


# ------------------------------------------------------------------ a case
class Case:
    def __init__(self, name, noise=None):
        self.name = name
        self.mem = [0] * MEM_WORDS
        if noise is not None:
            self.mem = [noise.getrandbits(32) for _ in range(MEM_WORDS)]
        self.next = 0x100           # word index of the next free word
        self.steps = []             # (address, stop)
        self.pictures = []          # names of the steps worth a picture
        self.pokes = []             # (step, address, word): written before that step's list (GPU v2's cases only)
        self.texreq = {}            # step: the requests for texture words the RTL must make with the texture cache

    def put(self, words, at=None):
        at = self.next if at is None else at
        assert at + len(words) <= MEM_WORDS, "the case does not fit in memory"
        self.mem[at:at + len(words)] = [w & M32 for w in words]
        if at == self.next:
            self.next += len(words)
        return BASE + 4 * at

    def put_bytes(self, data, at=None, offset=0):
        """Bytes, starting 'offset' bytes into a word. Returns the byte address."""
        data = bytes(offset) + bytes(data)
        data += bytes(-len(data) % 4)
        words = [int.from_bytes(data[i:i + 4], "little") for i in range(0, len(data), 4)]
        return self.put(words, at) + offset

    def step(self, words, stop=0, end=True, picture=None):
        addr = self.put(list(words) + ([END] if end else []))
        self.steps.append((addr, stop))
        if picture:
            self.pictures.append((len(self.steps) - 1, picture))
        return addr

    def poke(self, word_index, value, step=None):
        """A word written between two lists: before the next step, or the given one."""
        self.pokes.append((len(self.steps) if step is None else step, BASE + 4 * word_index, value & M32))

    def write(self, d):
        d.mkdir(parents=True, exist_ok=True)
        (d / "pokes.txt").write_text("".join(f"{n} {a:08x} {w:08x}\n" for n, a, w in sorted(self.pokes)))
        (d / "mem.hex").write_text("".join(f"{w:08x}\n" for w in self.mem))
        (d / "steps.txt").write_text("".join(f"{a:08x} {s}\n" for a, s in self.steps))


def parse_report(path):
    """[(header, fb rows, z rows)] of a report file."""
    lines = Path(path).read_text().splitlines()
    out, i = [], 0
    while i < len(lines):
        head = lines[i]
        if "ctrl=" in head and "not stopped" not in head:
            fb = [[int(c, 16) for c in row] for row in lines[i + 1:i + 1 + H]]
            zb = [[int(row[4 * x:4 * x + 4], 16) for x in range(W)] for row in lines[i + 1 + H:i + 1 + 2 * H]]
            out.append((head, fb, zb))
            i += 1 + 2 * H
        else:
            out.append((head, None, None))
            i += 1
    return out


# --------------------------------------------------- independent expectations
def ref_coverage(verts):
    """Pixels of a triangle (corners in pixels) by evaluating exact edge
    functions at each pixel centre: no setup, no stepping."""
    p = [(round(x * 16), round(y * 16)) for x, y in verts]
    area = (p[1][0] - p[0][0]) * (p[2][1] - p[0][1]) - (p[1][1] - p[0][1]) * (p[2][0] - p[0][0])
    if area == 0:
        return set()
    if area < 0:
        p = [p[0], p[2], p[1]]
    got = set()
    for y in range(H):
        for x in range(W):
            cx, cy = 16 * x + 8, 16 * y + 8
            ok = True
            for i in range(3):
                (ax, ay), (bx, by) = p[i], p[(i + 1) % 3]
                e = (bx - ax) * (cy - ay) - (by - ay) * (cx - ax)
                dx, dy = bx - ax, by - ay
                left = dy < 0
                top = dy == 0 and dx > 0
                if e < 0 or (e == 0 and not (left or top)):
                    ok = False
            if ok:
                got.add((x, y))
    return got


# -------------------------------------------------------------------- scenes
def checker_texture(case, lw, lh, a, b, cell=2, offset=0):
    data = [a if ((x >> cell) ^ (y >> cell)) & 1 else b for y in range(1 << lh) for x in range(1 << lw)]
    return case.put_bytes(data, offset=offset)


def scene_fills(checks):
    c = Case("fills")
    c.step(clear(1, 0x1234), picture="clear")
    rects = [(10, 10, 50, 30, 2, None), (40, 20, 200, 60, 3, 0x0100), (0, 100, 159, 400, 4, None),
             (159, 0, 159, 0, 5, 0x00ff), (0, 119, 0, 119, 6, None), (70, 70, 69, 90, 7, None),
             (70, 70, 90, 69, 7, None), (160, 10, 170, 20, 8, 7), (10, 120, 20, 130, 8, 7),
             (0xffff, 0xffff, 0xffff, 0xffff, 9, 9), (100, 80, 120, 90, None, 0x4321), (20, 40, 30, 50, None, None)]
    words = []
    for r in rects:
        words += fill(*r)
    c.step(words, picture="rects")
    fb = [[1] * W for _ in range(H)]
    zb = [[0x1234] * W for _ in range(H)]
    n = 0
    for x0, y0, x1, y1, col, dep in rects:
        for y in range(y0, min(y1, H - 1) + 1):
            for x in range(x0, min(x1, W - 1) + 1):
                if col is not None:
                    fb[y][x] = col
                    n += 1
                if dep is not None:
                    zb[y][x] = dep
    checks.append(("fills", 1, lambda rep: rep[1] == fb and rep[2] == zb and f"count={n}" in rep[0],
                   "fills are not what a Python loop draws"))
    return c


def scene_tris(checks):
    c = Case("tris")
    # A fan around a point that is not on a pixel centre: ten triangles that
    # share edges with their neighbours.
    import math
    centre = (80.3, 60.7)
    rim = [(80.3 + 70 * math.cos(2 * math.pi * i / 10 + 0.2), 60.7 + 52 * math.sin(2 * math.pi * i / 10 + 0.2))
           for i in range(10)]
    # Round as tri() will, so that neighbours share exactly the same corners.
    rim = [(round(x * 16) / 16, round(y * 16) / 16) for x, y in rim]
    centre = (round(centre[0] * 16) / 16, round(centre[1] * 16) / 16)
    words = clear(0)
    expect = [[0] * W for _ in range(H)]
    union = 0
    for i in range(10):
        vs = [centre, rim[i], rim[(i + 1) % 10]]
        if i % 2:
            vs = [vs[1], vs[0], vs[2]]      # both windings
        words += tri([(x, y, 0, 0, 0, 0) for x, y in vs], colour=1 + i % 6)
        cov = ref_coverage(vs)
        union += len(cov)
        for x, y in cov:
            expect[y][x] = 1 + i % 6
    c.step(words, picture="fan")
    checks.append(("tris", 0, lambda rep, expect=expect: rep[1] == expect,
                   "flat triangles differ from the edge functions evaluated pixel by pixel"))
    checks.append(("tris", 0, lambda rep, union=union: f"count={W * H + union}" in rep[0],
                   "a fan's pixels are not each drawn once"))
    # Corners exactly on pixel centres and edges through them; slivers; a
    # triangle without area; triangles partly and wholly off the screen.
    words = clear(0)
    expect = [[0] * W for _ in range(H)]
    shapes = [[(10.5, 10.5), (30.5, 10.5), (10.5, 30.5)], [(30.5, 10.5), (30.5, 30.5), (10.5, 30.5)],
              [(40, 5), (41, 110), (40.5, 5)], [(50, 50), (150, 50.4), (50, 50.9)],
              [(60, 60), (70, 70), (80, 80)], [(-30, -20), (40, 50), (-10, 90)],
              [(140, 100), (200, 110), (150, 160)], [(170, 10), (190, 10), (180, 30)],
              [(100.5, 20.5), (100.5, 20.5), (120, 40)], [(90, 90), (91, 90), (90, 91)],
              [(-500, -500), (500, 0), (0, 500)]]
    for i, s in enumerate(shapes):
        words += tri([(x, y, 0, 0, 0, 0) for x, y in s], colour=1 + i % 15)
        for x, y in ref_coverage(s):
            expect[y][x] = 1 + i % 15
    c.step(words, picture="edges")
    checks.append(("tris", 1, lambda rep: rep[1] == expect,
                   "awkward flat triangles differ from the edge functions evaluated pixel by pixel"))
    return c


def scene_depth(checks):
    c = Case("depth")
    a = [(10, 10, 1000, 0, 0, 0), (150, 30, 60000, 0, 0, 0), (40, 110, 30000, 0, 0, 0)]
    b = [(150, 10, 2000, 0, 0, 0), (10, 60, 50000, 0, 0, 0), (120, 115, 20000, 0, 0, 0)]
    zt = T_ZTEST | T_ZWRITE
    c.step(clear() + tri(a, zt, 2) + tri(b, zt, 4), picture="a_then_b")
    c.step(clear() + tri(b, zt, 4) + tri(a, zt, 2), picture="b_then_a")
    # Test without write, write without test, neither.
    c.step(clear() + tri(a, zt, 2) + tri(b, T_ZTEST, 4) + tri(a, T_ZTEST, 5) + tri(b, T_ZWRITE, 6) +
           tri(a, zt, 7) + tri(b, 0, 8) + fill(0, 0, 79, 119, None, 0) + tri(a, zt, 9), picture="mixed")
    # Equal depth does not pass: the same triangle twice.
    c.step(clear() + tri(a, zt, 2) + tri(a, zt, 3), picture="equal")

    def same(reps):
        return reps[0][1] == reps[1][1] and reps[0][2] == reps[1][2]
    checks.append(("depth", None, same, "with the depth test the order of two triangles changes the picture"))
    checks.append(("depth", 3, lambda rep: all(p in (0, 2) for row in rep[1] for p in row),
                   "a triangle of equal depth was drawn over the first"))
    return c


def scene_shade(checks):
    c = Case("shade")
    v = [(5, 5, 0, 7, 0, 0), (155, 20, 0, 15.9, 0, 0), (60, 115, 0, 11, 0, 0)]
    c.step(clear() + tri(v, T_GOURAUD), picture="gouraud")
    c.step(clear() + tri(v, T_GOURAUD | T_DITHER), picture="dithered")
    # Saturation at 15, with and without dither, and a constant shade.
    w = [(0, 0, 0, 15.9, 0, 0), (159, 0, 0, 15.9, 0, 0), (0, 119, 0, 13, 0, 0)]
    k = [(159, 0, 0, 9.5, 0, 0), (159, 119, 0, 9.5, 0, 0), (0, 119, 0, 9.5, 0, 0)]
    c.step(clear() + tri(w, T_GOURAUD | T_DITHER) + tri(k, T_GOURAUD | T_DITHER), picture="bright")

    def ramp(rep):
        # Without dither the shade of this triangle never falls from left to right.
        return all(a <= b or a == 0 or b == 0 for row in rep[1] for a, b in zip(row, row[1:]))
    checks.append(("shade", 0, ramp, "an undithered shade does not rise from left to right"))

    def half(rep):
        # A constant shade of 9.5: half the pixels 9 and half 10, in the dither's pattern.
        cells = [rep[1][y][x] for y in range(60, 116) for x in range(100, 156)]
        return set(cells) == {9, 10} and cells.count(9) == cells.count(10)
    checks.append(("shade", 2, half, "a constant shade of 9.5 is not half 9 and half 10"))
    return c


def scene_texture(checks):
    c = Case("texture")
    tex = checker_texture(c, 4, 4, 9, 2, cell=1)
    tex2 = checker_texture(c, 3, 2, 0, 5, cell=0, offset=3)      # not word aligned, key colour 0
    q = [(20, 10, 0, 0, 0, 0), (140, 10, 0, 0, 48, 0), (140, 110, 0, 9, 48, 40), (20, 110, 0, 9, 0, 40)]
    words = clear(1)
    words += tri([q[0], q[1], q[2]], T_TEX, tex=tex, lw=4, lh=4)
    words += tri([q[0], q[2], q[3]], T_TEX, tex=tex, lw=4, lh=4)
    c.step(words, picture="checker")
    words = clear(1)
    words += tri([q[0], q[1], q[2]], T_TEX | T_GOURAUD | T_DITHER, tex=tex, lw=4, lh=4)
    words += tri([q[0], q[2], q[3]], T_TEX | T_GOURAUD, tex=tex, lw=4, lh=4)
    c.step(words, picture="lit")
    r = [(30, 20, 5, 0, -3, -2), (130, 40, 5, 0, 20, 1), (60, 100, 5, 0, 2, 17)]
    c.step(clear(1) + tri(r, T_TEX | T_KEY | T_ZTEST | T_ZWRITE, colour=5, key=0, tex=tex2, lw=3, lh=2), picture="keyed")
    # The key leaves both the colour and the depth alone.
    checks.append(("texture", 1, lambda rep: sum(row.count(15) for row in rep[1]) > 500 and
                   not any(p == 0 for row in rep[1] for p in row),
                   "texel plus shade does not stop at 15"))
    checks.append(("texture", 2, lambda rep: all((p == 1) == (z == 0xffff) for fr, zr in zip(rep[1], rep[2])
                                                 for p, z in zip(fr, zr)) and any(p == 5 for row in rep[1] for p in row),
                   "a keyed texel wrote colour or depth, or nothing was drawn"))
    # Sizes of one texel and of the largest texture, whose far end is not in memory.
    c.step(clear(1) + tri(q[:3], T_TEX, tex=tex, lw=0, lh=0) + tri([q[0], q[2], q[3]], T_TEX, tex=tex, lw=15, lh=15),
           picture="sizes")
    return c


def scene_copy(checks):
    c = Case("copy")
    base = clear(0)
    for i in range(12):
        base += fill(5 + 13 * i, 8 + 9 * i, 20 + 13 * i, 14 + 9 * i, 1 + i)
    base += tri([(100, 5, 0, 0, 0, 0), (155, 40, 0, 0, 0, 0), (90, 50, 0, 0, 0, 0)], colour=14)
    c.step(base, picture="base")
    moves = [(0, 6, 0, 0, 160, 114), (0, 0, 0, 6, 160, 114), (4, 0, 0, 0, 156, 120), (0, 0, 4, 0, 156, 120),
             (10, 10, 13, 12, 60, 50), (13, 12, 10, 10, 60, 50), (100, 100, 150, 110, 40, 40),
             (150, 110, 100, 100, 40, 40), (0, 0, 80, 60, 0, 10), (0, 0, 80, 60, 10, 0), (200, 0, 0, 0, 10, 10),
             (0, 0, 0, 200, 10, 10), (20, 20, 20, 20, 30, 30), (0xfff0, 0, 0, 0, 40, 4), (0, 0, 40, 0xfffe, 4, 40),
             (0, 0, 60, 30, 1023, 1023)]
    fb = None

    def py_copy(fb, sx, sy, dx, dy, w, h, key=None):
        back = dy > sy or (dy == sy and dx > sx)
        rows = range(h - 1, -1, -1) if back else range(h)
        cols = range(w - 1, -1, -1) if back else range(w)
        n = 0
        for r in rows:
            for q in cols:
                if sx + q < W and sy + r < H and dx + q < W and dy + r < H:
                    p = fb[sy + r][sx + q]
                    if key is None or p != key:
                        fb[dy + r][dx + q] = p
                        n += 1
        return n

    state = {}
    for i, m in enumerate(moves):
        key = 0 if i % 5 == 4 else None
        c.step(copy(*m, key=key), picture=f"move{i}" if i in (0, 4, 15) else None)

    def check(reps):
        fb = [row[:] for row in reps[0][1]]
        for i, m in enumerate(moves):
            n = py_copy(fb, *m, key=0 if i % 5 == 4 else None)
            if reps[i + 1][1] != fb or f"count={n}" not in reps[i + 1][0]:
                state["bad"] = i
                return False
        return True
    checks.append(("copy", None, check, "copies are not what a Python loop over a list does"))
    return c


def scene_blit(checks):
    c = Case("blit")
    rnd = random.Random(7)
    sprite = [0 if (x - 8) ** 2 + (y - 6) ** 2 > 40 else 1 + (x + y) % 15 for y in range(12) for x in range(17)]
    addr = c.put_bytes([p | rnd.randrange(16) << 4 for p in sprite], offset=1)      # high halves are ignored
    words = clear(3)
    spots = [(10, 10), (0, 0), (150, 5), (155, 112), (0xfff8, 50), (60, 0xfffa), (160, 40), (40, 120), (70, 60)]
    for i, (x, y) in enumerate(spots):
        words += blit(addr, x, y, 17, 12, key=0 if i % 2 == 0 else None)
    words += blit(addr, 100, 80, 0, 12) + blit(addr, 100, 80, 17, 0) + blit(addr + 5, 120, 90, 1, 1)
    # The testbench's memory is also at address 0: there the address's two
    # halves are small numbers, as a copy's source corner would be.
    spots.append((30, 90))
    words += blit(addr - BASE, 30, 90, 17, 12)
    # A picture wider than the screen, and wider than 511: its second row
    # starts 600 bytes after its first.
    words += blit(addr, 150, 20, 600, 2)
    c.step(words, picture="sprites")
    fb = [[3] * W for _ in range(H)]
    for i, (x, y) in enumerate(spots):
        for r in range(12):
            for q in range(17):
                if x + q < W and y + r < H and not (i % 2 == 0 and i < 9 and sprite[r * 17 + q] == 0):
                    fb[y + r][x + q] = sprite[r * 17 + q]
    fb[90][120] = sprite[5]

    def wide(rep):
        def byte(a):
            return c.mem[(a - BASE) // 4] >> 8 * (a % 4) & 15
        for r in range(2):
            for q in range(10):
                fb[20 + r][150 + q] = byte(addr + 600 * r + q)
        return rep[1] == fb
    checks.append(("blit", 0, wide, "blits are not what a Python loop draws"))
    return c


def scene_errors(checks, none=TRI + 1):
    """none: a number that is no command (7 for GPU v2, where 5 and 6 are)."""
    c = Case("errors")
    last = BASE + 4 * MEM_WORDS
    good = clear(2) + fill(10, 10, 20, 20, 5)
    c.step(good)
    bad_op = c.step(fill(0, 0, 9, 9, 6) + [none], end=False)            # not a command, after one that is
    c.step(good)
    c.step(fill(0, 0, 9, 9, 7) + [0xff00 | none, END], end=False)
    c.put(fill(30, 30, 40, 40, 8) + [FILL | F_COLOUR, 0], at=MEM_WORDS - 6)   # a command cut off by the end of memory
    c.steps.append((last - 24, 0))
    c.put([END], at=MEM_WORDS - 1)                                      # the last word of memory is usable
    c.steps.append((last - 4, 0))
    c.steps.append((last, 0))                                           # nothing there at all
    c.steps.append((0x1000_0000, 0))
    c.steps.append((BASE + 0x10003, 0))                                 # the low bits of LIST are ignored
    c.put(fill(50, 50, 60, 60, 9) + [END], at=0x4000)
    # Texels and blitted bytes that are not in memory: the picture up to there stays.
    c.step(clear(1) + blit(last - 24, 20, 20, 8, 8) + fill(0, 0, 5, 5, 3))   # the last 24 bytes, and 40 beyond
    q = [(20, 10, 0, 0, 0, 0), (140, 10, 0, 0, 16, 0), (20, 110, 0, 0, 0, 16)]
    c.step(clear(1) + tri(q, T_TEX | T_ZWRITE, tex=last - 100, lw=4, lh=4) + fill(0, 0, 5, 5, 3), picture="texture_ends")
    c.step(clear(1) + tri(q, T_TEX, tex=0x7fff_fff0, lw=4, lh=4) + fill(0, 0, 5, 5, 3))
    c.step(good)
    # What is not read is not an error: texels behind something nearer, and
    # the bytes of a picture that is wholly off the screen.
    c.step(clear(1, 0) + tri(q, T_TEX | T_ZTEST, tex=0x7fff_fff0, lw=4, lh=4) + blit(0x7fff_fff0, 160, 0, 30, 30) +
           blit(0x7fff_fff0, 0, 120, 30, 30) + fill(0, 0, 5, 5, 3))

    def errs(reps):
        want = [0, 2, 0, 2, 2, 0, 2, 2, 0, 2, 2, 2, 0, 0]
        return [int(re.search(r"ctrl=(\w+)", r[0])[1], 16) for r in reps] == want and \
            f"pc={bad_op + 4 * 5:08x}" in reps[1][0] and f"pc={last:08x}" in reps[4][0] and \
            f"pc={last:08x}" in reps[6][0] and reps[8][1][55][55] == 9 and reps[13][1][3][3] == 3
    checks.append(("errors", None, errs, "the error bit or PC after bad lists is not as documented"))
    return c


def scene_stop(checks):
    c = Case("stop")
    q = [(0, 0, 0, 7, 0, 0), (159, 0, 0, 15, 0, 0), (0, 119, 0, 11, 0, 0)]
    # Two copies: with several rasterisers (gpu/rtl/gpu_mc.v) the triangles
    # are done sooner, and one copy had ended before the last stop.
    slow = clear(4) + tri(q, T_GOURAUD | T_ZTEST | T_ZWRITE) * 3 + copy(0, 0, 1, 1, 159, 119) * 2
    c.step(slow, stop=7)                # during the first command's fetch
    c.step(clear(1) + fill(3, 3, 9, 9, 2))
    c.step(slow, stop=3000)             # during the fill
    c.step(clear(1) + fill(3, 3, 9, 9, 2))
    c.step(slow, stop=60000)            # in the triangles
    c.step(clear(1) + fill(3, 3, 9, 9, 2))
    c.step(slow, stop=150000)           # in the copy
    c.step(clear(1) + fill(3, 3, 9, 9, 2) + copy(0, 0, 2, 1, 100, 100), picture="after_stops")
    c.step(slow, picture="unstopped")
    checks.append(("stop", None, lambda reps: [r[0].split()[-1] for r in reps[0:7:2]] == ["stopped"] * 4,
                   "a stopped list is not reported as stopped"))
    return c


def scene_cube(checks):
    """A picture for the documents: a lit cube over a textured floor, the
    depth buffer sorting them."""
    import math
    c = Case("cube")
    tex = checker_texture(c, 4, 4, 12, 8, cell=2)

    def project(p):
        x, y, z = p
        d = 300 / (z + 420)
        return 80 + x * d, 62 - y * d, int(20000 + z * 60)
    words = clear(0)
    fl = [(-260, -70, -200), (260, -70, -200), (260, -70, 300), (-260, -70, 300)]
    fuv = [(0, 0), (64, 0), (64, 64), (0, 64)]
    pf = [project(p) + (0,) + uv for p, uv in zip(fl, fuv)]
    zt = T_ZTEST | T_ZWRITE
    words += tri([pf[0], pf[1], pf[2]], T_TEX | zt, tex=tex, lw=4, lh=4)
    words += tri([pf[0], pf[2], pf[3]], T_TEX | zt, tex=tex, lw=4, lh=4)
    ry, rx = 0.6, 0.45
    corners = []
    for i in range(8):
        x, y, z = ((i & 1) * 2 - 1) * 60, ((i >> 1 & 1) * 2 - 1) * 60, ((i >> 2 & 1) * 2 - 1) * 60
        x, z = x * math.cos(ry) + z * math.sin(ry), -x * math.sin(ry) + z * math.cos(ry)
        y, z = y * math.cos(rx) - z * math.sin(rx), y * math.sin(rx) + z * math.cos(rx)
        corners.append((x, y + 10, z + 40))
    light = (-0.5, 0.7, -0.5)
    for face in [(0, 1, 3, 2), (4, 6, 7, 5), (0, 4, 5, 1), (2, 3, 7, 6), (0, 2, 6, 4), (1, 5, 7, 3)]:
        vs = []
        for i in face:
            x, y, z = corners[i]
            n = math.sqrt(x * x + (y - 10) ** 2 + (z - 40) ** 2)
            lum = max(0.0, (x * light[0] + (y - 10) * light[1] + (z - 40) * light[2]) / n / 0.99)
            vs.append(project(corners[i]) + (7.2 + 8.5 * min(1.0, 0.25 + 0.75 * lum), 0, 0))
        words += tri([vs[0], vs[1], vs[2]], T_GOURAUD | T_DITHER | zt)
        words += tri([vs[0], vs[2], vs[3]], T_GOURAUD | T_DITHER | zt)
    c.step(words, picture="cube")
    return c


def same_pictures(pairs):
    return lambda reps: all(reps[a][0].split()[4] == reps[b][0].split()[4] and reps[a][1] == reps[b][1] and
                            reps[a][2] == reps[b][2] and "ctrl=0 " in reps[a][0] and "ctrl=0 " in reps[b][0]
                            for a, b in pairs)


def scene_verts(checks):
    """TRI_VERTS against TRI: the same triangles drawn both ways must leave
    the same picture, depth buffer and COUNT (the model's two set-ups, and
    through the comparison the RTL's)."""
    import math
    c = Case("verts")
    tex = checker_texture(c, 4, 4, 12, 8, cell=2)
    zt = T_ZTEST | T_ZWRITE
    lists = []
    # A fan of thin triangles around a point: every slope, both windings.
    fan = []
    for i in range(24):
        a0, a1 = 2 * math.pi * i / 24, 2 * math.pi * (i + 1) / 24
        vs = [(80, 60, 100, 8, 0, 0), (80 + 75 * math.cos(a0), 60 + 55 * math.sin(a0), 60000, 1, 30, 0),
              (80 + 75 * math.cos(a1), 60 + 55 * math.sin(a1), 60000, 15, 0, 30)]
        fan.append((vs if i % 2 else vs[::-1], T_GOURAUD | (T_DITHER if i % 3 else 0), i % 16, 0, 0, 0, 0))
    lists.append(fan)
    # Corners on pixels' centres and on the screen's edges; triangles that
    # leave the screen on every side; one without area; one wholly outside.
    edge = [([(0.5, 0.5, 0, 0, 0, 0), (40.5, 0.5, 0, 0, 0, 0), (0.5, 30.5, 0, 0, 0, 0)], 0, 3),
            ([(40.5, 0.5, 0, 0, 0, 0), (40.5, 30.5, 0, 0, 0, 0), (0.5, 30.5, 0, 0, 0, 0)], 0, 5),
            ([(-30, -20, 0, 0, 0, 0), (200, 40, 0, 0, 0, 0), (60, 170, 0, 0, 0, 0)], 0, 9),
            ([(10, 10, 0, 0, 0, 0), (50, 50, 0, 0, 0, 0), (30, 30, 0, 0, 0, 0)], 0, 12),
            ([(170, 10, 0, 0, 0, 0), (190, 50, 0, 0, 0, 0), (180, 90, 0, 0, 0, 0)], 0, 12),
            ([(159.5, 119.5, 0, 0, 0, 0), (120, 119.5, 0, 0, 0, 0), (159.5, 90, 0, 0, 0, 0)], 0, 14)]
    lists.append([(vs, f, col, 0, 0, 0, 0) for vs, f, col in edge])
    # Textures, shading and depth together; texel coordinates that are negative.
    q = [(12, 8, 30000, 2, -20, -12), (150, 20, 9000, 14, 44, -3), (60, 112, 52000, 7, 5, 50), (140, 100, 100, 11, 60, 60)]
    lists.append([([q[0], q[1], q[2]], T_TEX | zt, 0, 0, tex, 4, 4),
                  ([q[1], q[3], q[2]], T_TEX | T_GOURAUD | T_DITHER | zt, 0, 0, tex, 4, 4),
                  ([q[0], q[3], q[1]], T_TEX | T_KEY | T_ZTEST, 0, 8, tex, 4, 4)])
    pairs = []
    for n, tris in enumerate(lists):
        a = c.step(clear(1) + sum((tri(*t) for t in tris), []))
        b = c.step(clear(1) + sum((tri_verts(*t) for t in tris), []), picture=f"verts{n}")
        pairs.append((len(c.steps) - 2, len(c.steps) - 1))
    checks.append(("verts", None, same_pictures(pairs), "TRI_VERTS does not draw what TRI draws from the same corners"))
    checks.append(("verts", None, lambda reps: sum(map(sum, reps[1][1])) != W * H and reps[5][1][60][80] != 1,
                   "the scene of TRI_VERTS draws nothing"))
    return c


def scene_verts_errors(checks):
    """TRI_VERTS where lists go wrong, and stopped while it is being set up."""
    c = Case("verts_errors")
    last = BASE + 4 * MEM_WORDS
    q = [(20, 10, 0, 0, 0, 0), (140, 10, 0, 0, 16, 0), (20, 110, 0, 0, 0, 16)]
    good = clear(2) + tri_verts(q, 0, 5)
    c.step(good)
    bad_op = c.step(tri_verts(q, 0, 6) + [0x07], end=False)                # 7 is no command
    c.step(good)
    words = fill(30, 30, 40, 40, 8) + tri_verts(q, 0, 9)[:7]       # the command cut off by the end of memory
    c.put(words, at=MEM_WORDS - len(words))                         # (the random lists cut it elsewhere)
    c.steps.append((last - 4 * len(words), 0))
    c.step(good)
    c.step(clear(1) + tri_verts(q, T_TEX, tex=0x7fff_fff0, lw=4, lh=4) + fill(0, 0, 5, 5, 3))   # texels that are not there
    slow = clear(4) + tri_verts(q, T_GOURAUD) * 3
    c.step(slow, stop=19230)                    # in the fetch of the first TRI_VERTS
    c.step(good)
    c.step(slow, stop=19700)                    # in its set-up
    c.step(good)
    c.step(slow, stop=20640)                    # just after it, in the triangle's first pixels
    c.step(good, picture="after_stops")

    def errs(reps):
        want = [0, 2, 0, 2, 0, 2]
        return [int(re.search(r"ctrl=(\w+)", r[0])[1], 16) for r in reps[:6]] == want and \
            f"pc={bad_op + 4 * 16:08x}" in reps[1][0] and f"pc={last:08x}" in reps[3][0] and \
            reps[1][1][50][40] == 6 and reps[3][1][35][35] == 8 and reps[3][1][20][60] == 5 and \
            [r[0].split()[-1] for r in reps[6:11:2]] == ["stopped"] * 3 and reps[11][1][50][40] == 5
    checks.append(("verts_errors", None, errs, "the error bit, PC or picture after bad lists with TRI_VERTS is not as documented"))
    return c


def scene_persp(checks):
    """TRI_PERSP. With a w of 1 at every corner it must draw what TRI_VERTS
    draws; bits above q's 17 must not count; a floor seen at a slant, drawn
    both ways, for the documents (and the two must differ); q of zero at
    corners, where the divisor is under 1 and is taken as 1."""
    c = Case("persp")
    tex = checker_texture(c, 4, 4, 12, 8, cell=2)
    zt = T_ZTEST | T_ZWRITE
    q = [(12, 8, 30000, 2, -20, -12), (150, 20, 9000, 14, 44, -3), (60, 112, 52000, 7, 5, 50), (140, 100, 100, 11, 60, 60)]
    tris = [([q[0], q[1], q[2]], T_TEX | zt, 0, 0, tex, 4, 4),
            ([q[1], q[3], q[2]], T_TEX | T_GOURAUD | T_DITHER | zt, 0, 0, tex, 4, 4),
            ([q[0], q[3], q[1]], T_TEX | T_KEY | T_ZTEST, 0, 8, tex, 4, 4),
            ([q[2], q[3], q[0]], T_GOURAUD, 0, 0, 0, 0, 0)]             # no texture: q is not used
    one = [1, 1, 1]
    c.step(clear(1) + sum((tri_verts(*t) for t in tris), []))
    c.step(clear(1) + sum((tri_persp(t[0], one, *t[1:]) for t in tris), []), picture="w1")
    c.step(clear(1) + sum((tri_persp(t[0], one, *t[1:], raw_q=[0x10000 | 0xfffe0000, 0x10000 | 0x5a5a0000, 0x10000 | 0x80000000])
                           for t in tris), []))
    # A floor seen at a slant, a true projection of a square of 64 texels:
    # the far edge (w = 3) a third as wide as the near one (w = 1). Left as
    # TRI_VERTS, right as TRI_PERSP.
    def floor(x):
        return [(x + 25, 30, 0, 0, 0, 0), (x + 50, 30, 0, 0, 64, 0), (x + 75, 110, 0, 0, 64, 64), (x + 0, 110, 0, 0, 0, 64)]
    ws = [3, 3, 1, 1]
    words = clear(1)
    for x, how in ((2, "verts"), (82, "persp")):
        f = floor(x)
        for i, j, k in ((0, 1, 2), (0, 2, 3)):
            vs = [f[i], f[j], f[k]]
            words += tri_verts(vs, T_TEX, 0, 0, tex, 4, 4) if how == "verts" else \
                tri_persp(vs, [ws[i], ws[j], ws[k]], T_TEX, 0, 0, tex, 4, 4)
    c.step(words, picture="floor")
    # q = 0 at two corners and at all three (the divisor under 1 over much
    # of the triangle, and by the steps' rounding under 0); u/w and v/w
    # negative with it; a q of all 17 bits.
    t = [(10, 10, 0, 0, 30, 5), (150, 30, 0, 0, -40, 9), (70, 115, 0, 0, 12, -33)]
    words = clear(2)
    for n, raw in enumerate(([0x10000, 0, 0], [0, 0, 0x1ffff], [0, 0, 0], [0x1ffff, 1, 2], [3, 0x1ffff, 0x1ffff])):
        vs = [(x * 0.45 + 75 * (n % 2), y * 0.3 + 38 * (n // 2), z, s, u, v) for x, y, z, s, u, v in t]
        if n % 2:
            vs = vs[::-1]
            raw = raw[::-1]
        words += tri_persp(vs, one, T_TEX, 0, 0, tex, 4, 4, raw_q=raw)
    c.step(words, picture="zero_q")
    # q under zero at pixels that are drawn. q is 0 at two corners, and the
    # edge between them is a left edge with pixels' centres exactly on it
    # (every ninth row): there the exact q is 0 and the stepped one, its
    # steps rounded down, is a little less. u/w and v/w are the same at all
    # three corners, numbers whose low bits name a texel of the other colour
    # than texel (0, 0): with the divisor taken as 1 the pixel shows that texel.
    words = clear(2)
    for edge, far in (([(10.5, 10.5), (20.5, 100.5)], (75.5, 40.5)), ([(150.5, 100.5), (140.5, 10.5)], (85.5, 70.5))):
        vs = [(x, y, 0, 0, 0, 0) for x, y in edge + [far]]
        t = tri_persp(vs, one, T_TEX, 0, 0, tex, 4, 4, raw_q=[0, 0, 0x10000])
        for i in range(3):
            t[3 + 5 * i], t[4 + 5 * i] = 0x54ccc, 0x30001
        words += t
    c.step(words, picture="negative_q")
    # Behind what is there: a textured TRI_PERSP wholly behind the cleared
    # depth draws nothing, and one that passes through it draws its near part.
    behind = [(20, 20, 0x9000, 0, 0, 0), (140, 30, 0x9000, 0, 40, 0), (60, 110, 0x9000, 0, 0, 40)]
    through = [(20, 20, 0x2000, 0, 0, 0), (140, 30, 0xf000, 0, 40, 0), (60, 110, 0x2000, 0, 0, 40)]
    c.step(clear(1, 0x8000) + tri_persp(behind, [1, 2, 3], T_TEX | T_ZTEST | T_ZWRITE, 0, 0, tex, 4, 4))
    c.step(clear(1, 0x8000) + tri_persp(through, [1, 2, 3], T_TEX | T_ZTEST | T_ZWRITE, 0, 0, tex, 4, 4), picture="through")
    checks.append(("persp", None, same_pictures([(0, 1), (0, 2)]),
                   "TRI_PERSP with a w of 1 does not draw what TRI_VERTS draws, or bits above q's 17 count"))

    def floors(reps):
        """The right floor's pixels are the exact texels: 1/w and v/w are
        linear down the screen and u is linear along a row. Pixels within
        0.3 of a texel of a cell's border, or near the floor's edge, are not
        judged. And the left floor (affine) must differ from the right."""
        fb = reps[3][1]
        judged = wrong = differ = 0
        for y in range(30, 110):
            t = (y + 0.5 - 30) / 80             # 0 at the far edge, 1 at the near
            qf = (1 - t) / 3 + t                # 1/w
            v = 64 * t / qf                     # v/w is 0 far and 64 near
            xl, xr = 82 + 25 * (1 - t), 82 + 50 + 25 * t
            for x in range(82, 158):
                differ += fb[y][x] != fb[y][x - 80]
                along = (x + 0.5 - xl) / (xr - xl)
                u = 64 * along
                if not 0.05 < along < 0.95 or min(u % 4, 4 - u % 4, v % 4, 4 - v % 4) < 0.3:
                    continue
                judged += 1
                wrong += fb[y][x] != (12 if ((int(u) >> 2) ^ (int(v) >> 2)) & 1 else 8)
        return judged > 1500 and wrong == 0 and differ > 500
    def negative(reps):
        # The pixels on the first triangle's zero edge: texel (12, 1), colour 12, not texel (0, 0)'s 8.
        return [reps[5][1][10 + 9 * k][10 + k] for k in range(1, 10)] == [12] * 9
    checks.append(("persp", None, negative, "where q is under zero at a drawn pixel the divisor is not taken as 1"))
    def hidden(reps):
        near = sum(p != 1 for row in reps[7][1] for p in row)
        return all(p == 1 for row in reps[6][1] for p in row) and "count=19200" in reps[6][0] and 1000 < near < 4500
    checks.append(("persp", None, hidden, "a TRI_PERSP behind the depth buffer's values draws, or one through them draws all or nothing"))
    checks.append(("persp", None, floors,
                   "the floor by TRI_PERSP is not the exact perspective-correct texels, or equals TRI_VERTS' floor"))
    return c


def scene_texcache(checks):
    """GPU v2's texture cache (step 3). The pictures are the model's, which
    has no cache; what is asked of the RTL besides is the number of
    requests for texture words on the bus (Case.texreq).
    A texture written between two lists must not be seen stale; words whose
    addresses differ in one bit only must not be taken for each other,
    whichever bit; and a texture that is not in memory is an error though
    a word with an address one bit away is in the cache."""
    c = Case("texcache")
    tex = checker_texture(c, 2, 2, 9, 2, cell=0)        # four words
    c.put([0x0e0d0b0a] * 12)                            # and a picture for a BLIT, two words on: the same places in the cache
    quad = [(10, 10, 0, 0, 0, 0), (80, 10, 0, 0, 48, 0), (80, 110, 0, 0, 48, 40), (10, 110, 0, 0, 0, 40)]
    far = [(90, 15, 0, 0, 0, 0), (155, 60, 0, 0, 30, 3), (100, 112, 0, 0, 4, 33)]
    words = clear(1) + tri_verts(quad[:3], T_TEX, tex=tex, lw=2, lh=2) + \
        tri_verts([quad[0], quad[2], quad[3]], T_TEX, tex=tex, lw=2, lh=2) + \
        tri_persp(far, [1, 2.5, 4], T_TEX, tex=tex, lw=2, lh=2)
    addr = c.step(words, picture="before")
    # The same list again, the texture written in between: other colours, in stripes.
    for i in range(4):
        c.poke((tex - BASE) // 4 + i, 0x0c0c0505 if i & 1 else 0x05050c0c)
    c.steps.append((addr, 0))
    c.pictures.append((1, "after"))
    # And written back before the last step, which wants the first colours.
    for i in range(4):
        c.poke((tex - BASE) // 4 + i, c.mem[(tex - BASE) // 4 + i], step=16)
    c.texreq[0] = c.texreq[1] = 4       # each of its four words once in each list

    def colours(rep, want):
        seen = {p for row in rep[1] for p in row}
        return seen == want
    checks.append(("texcache", 0, lambda rep: colours(rep, {1, 9, 2}), "the first texture's two colours are not what is drawn"))
    checks.append(("texcache", 1, lambda rep: colours(rep, {1, 12, 5}),
                   "after the texture was written, its new colours are not what is drawn"))

    # One texel each, at addresses that differ from a0 in one bit above the
    # cache's index (bits 5 and up, with its eight words). Up to bit 17 it
    # is another word of the memory, with another colour; bit 31 is the
    # same word (the memory is at 0 as well). a0 and the other in turn:
    # every one is a word the cache does not hold.
    a0w = 0x9000
    a0 = BASE + 4 * a0w
    c.put([3], at=a0w)
    words, spots = clear(1), []
    for n, k in enumerate(list(range(5, 18)) + [31]):
        other = a0 ^ 1 << k
        colour = 4 + n % 12
        if k != 31:
            c.put([colour], at=(other - BASE) // 4)
        for j, (t, col) in enumerate(((a0, 3), (other, colour if k != 31 else 3))):
            x, y = 4 + 11 * n, 10 + 12 * j
            words += tri_verts([(x, y, 0, 0, 0, 0), (x + 7, y, 0, 0, 0, 0), (x, y + 7, 0, 0, 0, 0)], T_TEX, tex=t)
            spots.append((x + 1, y + 1, col))
    c.step(words, picture="bits")
    c.texreq[2] = 28
    checks.append(("texcache", 2, lambda rep: all(rep[1][y][x] == col for x, y, col in spots),
                   "a texel of one word, at an address one bit from another's, is not that word's"))
    # Bits 18 to 30: nothing is there, and the list must end in an error
    # with a0's word in the cache.
    for k in range(18, 31):
        c.step(tri_verts([(4, 4, 0, 0, 0, 0), (11, 4, 0, 0, 0, 0), (4, 11, 0, 0, 0, 0)], T_TEX, tex=a0) +
               tri_verts([(4, 4, 0, 0, 0, 0), (11, 4, 0, 0, 0, 0), (4, 11, 0, 0, 0, 0)], T_TEX, tex=a0 ^ 1 << k))
        c.texreq[len(c.steps) - 1] = 2
    checks.append(("texcache", None, lambda reps: all("ctrl=2 " in r[0] for r in reps[3:16]),
                   "a texture that is not in memory is no error"))
    # A BLIT between two textured triangles, its bytes from words that
    # would have the texture's places: the cache is for textures, and the
    # second triangle asks for nothing.
    c.step(clear(1) + tri_verts(quad[:3], T_TEX, tex=tex, lw=2, lh=2) + blit(tex + 32, 100, 100, 16, 1) +
           tri_verts([quad[0], quad[2], quad[3]], T_TEX, tex=tex, lw=2, lh=2), picture="blit")
    c.texreq[len(c.steps) - 1] = 4
    checks.append(("texcache", 16, lambda rep: rep[1][100][100:116] == [10, 11, 13, 14] * 4 and
                   {p for row in rep[1][:100] for p in row} == {1, 9, 2},
                   "the BLIT's bytes or the texture around it are not what is drawn"))
    return c


def scene_alone(checks):
    """For several rasterisers (gpu/rtl/gpu_mc.v), and a scene like any
    other for one: a textured triangle whose texture's last word is not in
    memory, which core 0 draws alone, on every core's tiles and with every
    core's bank of the depth buffer. First with texels that are all there
    and the depth test against what triangles drawn side by side left;
    then with texels that are not, where the list must end as the model's
    does, part of the triangle drawn."""
    c = Case("alone")
    at = MEM_WORDS - 16                 # 64 bytes of a texture of 256: four rows of sixteen
    tex = c.put_bytes([9 if (x ^ y) & 1 else 2 for y in range(4) for x in range(16)], at=at)
    zt = T_ZTEST | T_ZWRITE
    back = [(0, 0, 1000, 3, 0, 0), (159.9, 0, 60000, 3, 0, 0), (0, 119.9, 30000, 3, 0, 0), (159.9, 119.9, 20000, 3, 0, 0)]
    front = [(2, 2, 40000, 0, 0.5, 0.5), (158, 4, 10000, 0, 15.5, 0.5), (80, 118, 30000, 0, 8, 3.5)]
    ground = clear(1) + tri_verts(back[:3], zt, colour=4) + tri_verts([back[1], back[3], back[2]], zt, colour=4)
    c.step(ground + tri_verts(front, T_TEX | zt, tex=tex, lw=4, lh=4), picture="behind")
    c.step(ground + tri(front, T_TEX | zt, tex=tex, lw=4, lh=4))
    deep = [(2, 2, 40000, 0, 0.5, 0.5), (158, 4, 10000, 0, 15.5, 0.5), (80, 118, 30000, 0, 8, 12.5)]
    c.step(ground + tri_verts(deep, T_TEX | zt, tex=tex, lw=4, lh=4) + fill(0, 0, 159, 119, 7), picture="cut")

    def some_of_each(rep):
        seen = [p for row in rep[1] for p in row]
        # The triangle has about 9,000 pixels; some must be hidden and some seen.
        return "ctrl=0 " in rep[0] and min(seen.count(4), seen.count(9), seen.count(2)) > 300 and \
            seen.count(9) + seen.count(2) < 8000
    checks.append(("alone", 0, some_of_each, "the textured triangle is not partly before and partly behind the others"))
    checks.append(("alone", 1, some_of_each, "the same as a TRI is not partly before and partly behind the others"))
    checks.append(("alone", 2, lambda rep: "ctrl=2 " in rep[0] and 9 in [p for row in rep[1] for p in row] and
                   7 not in [p for row in rep[1] for p in row],
                   "a texel that is not in memory did not end the list part of the way through the triangle"))
    return c


def scene_queues(checks):
    """For several rasterisers (gpu/rtl/gpu_mc.v), and a scene like any
    other for one: what the dispatcher's slots and the cores' queues must
    stand. A list with more words of triangles than a queue holds, drawn
    slowly, with commands for core 0 alone in between; lists stopped while
    the slots are full and their set-up units at work, and a list ended by
    an error while the front is reading ahead, each followed at once by a
    list whose first commands are not triangles by their corners (so a
    set-up unit left running by the list before would write into them)."""
    c = Case("queues")
    last = BASE + 4 * MEM_WORDS
    zt = T_ZTEST | T_ZWRITE
    rnd = random.Random(77)

    def big(i):
        return [(rnd.uniform(-20, 60), rnd.uniform(-20, 40), 3000 * i + 500, i % 15 + 1, 0, 0),
                (rnd.uniform(100, 180), rnd.uniform(-10, 60), 60000 - 2500 * i, i % 15 + 1, 0, 0),
                (rnd.uniform(20, 140), rnd.uniform(80, 140), 20000 + 900 * i, i % 15 + 1, 0, 0)]
    # 24 triangles set up already (26 words each: five fill a queue), most of the screen each.
    many = []
    for i in range(24):
        many += tri(big(i), zt if i % 3 else T_GOURAUD, colour=i % 15 + 1)
        if i in (9, 17):
            many += fill(30 + i, 20, 90 + i, 70, i - 4) + copy(10, 10, 14, 12, 120, 90)
    c.step(clear(0) + many, picture="many")
    # The same by their corners: the slots stay full while the queues are.
    c.step(clear(0) + [w for i in range(24) for w in tri_verts(big(i), zt if i % 2 else 0, colour=i % 15 + 1)] +
           fill(3, 3, 30, 9, 2))
    small = [(40, 30, 100, 3, 0, 0), (120, 40, 100, 9, 0, 0), (70, 100, 100, 14, 0, 0)]
    tex = checker_texture(c, 3, 3, 12, 8, cell=2)
    after = clear(1) + fill(8, 8, 150, 20, 5) + fill(8, 30, 150, 50, 6) + fill(8, 60, 150, 80, 7) + \
        tri(small, T_GOURAUD) + copy(0, 0, 3, 2, 150, 110) + tri_verts(small, zt, colour=11) + fill(100, 90, 150, 110, 13)
    slow = [w for i in range(10) for w in tri_verts(big(i), zt, colour=i + 1)]
    stops = (45, 100, 200, 700, 1300, 1420, 1460, 1500, 1560, 2500, 2905)
    for stop in stops:                  # the slots filling, full, the first set-ups ending, the queues being filled
        c.step(slow, stop=stop)
        c.step(after)
    # The same with triangles that have nothing to draw (no area, or off
    # the screen): a unit left running then says "nothing to draw", and
    # the next list's command in its slot must not be dropped for it.
    off = [(200, 30, 100, 3, 0, 0), (260, 40, 100, 9, 0, 0), (230, 100, 100, 14, 0, 0)]
    gone = [w for i in range(16) for w in tri_verts(off if i % 2 else [small[0], small[1], small[0]], zt, colour=i + 1)]
    stops2 = (45, 60, 75, 90, 100, 115, 130, 160, 200, 250, 300)
    for stop in stops2:
        c.step(gone, stop=stop)
        c.step(after)
    stops = stops + stops2
    first = len(c.steps)
    # An error in a triangle core 0 draws alone (no texel there) while the
    # front reads on and the set-up units have begun; then a word that is
    # no command and the end of memory behind triangles being set up.
    tiny = [(50, 50, 0, 0, 0, 0), (60, 50, 0, 0, 8, 0), (50, 60, 0, 0, 0, 8)]
    c.step(tri(tiny, T_TEX, tex=0x7fff_fff0, lw=3, lh=3) + slow)
    c.step(after)
    c.step(tri_verts(tiny, T_TEX, tex=tex, lw=3, lh=3) + tri_verts(tiny, T_TEX, tex=last - 8, lw=3, lh=3) + slow)
    c.step(after)
    bad_op = c.step(slow[:45] + [0x77], end=False)
    c.step(after)
    words = tri_verts(big(1), 0, 9) * 3 + tri_verts(big(2), 0, 10)[:9]
    c.put(words, at=MEM_WORDS - len(words))
    c.steps.append((last - 4 * len(words), 0))
    c.step(after)
    # The same error with the front in the middle of a long command (a
    # TRI's 26 words), whatever the number of slots: its request must be
    # answered before the GPU says it has ended (tb/tb_gpu.v: no request
    # from a GPU that is not busy).
    c.step(tri(tiny, T_TEX, tex=0x7fff_fff0, lw=3, lh=3) + tri(big(3), zt, colour=5) * 4)
    c.step(after)
    # (A BLIT's error comes a few cycles after its four words: sooner than
    # two slots are filled.)
    c.step(blit(0x7fff_fff0, 20, 20, 8, 8) + tri(big(3), zt, colour=5) * 4)
    c.step(after)

    def ends(reps):
        n = 2 + 2 * len(stops)
        return "ctrl=0 " in reps[0][0] and "ctrl=0 " in reps[1][0] and \
            [r[0].split()[-1] for r in reps[2:n:2]] == ["stopped"] * len(stops) and \
            all(r[1] == reps[3][1] and "ctrl=0 " in r[0] for r in reps[3:n:2] + reps[first + 1::2]) and \
            all("ctrl=2 " in r[0] for r in reps[first::2]) and \
            f"pc={bad_op + 4 * 46:08x}" in reps[first + 4][0] and f"pc={last:08x}" in reps[first + 6][0] and \
            reps[3][1][12][20] == 5 and reps[3][1][40][20] == 6 and reps[3][1][100][140] == 13
    checks.append(("queues", None, ends, "a list after a stopped or failed one is not drawn as it is alone, or an error is not reported"))
    return c


def scene_persp_errors(checks):
    """TRI_PERSP where lists go wrong, and stopped in its set-up and in a pixel's division."""
    c = Case("persp_errors")
    last = BASE + 4 * MEM_WORDS
    tex = checker_texture(c, 4, 4, 12, 8, cell=2)
    q = [(20, 10, 0, 0, 0, 0), (140, 10, 0, 0, 16, 0), (20, 110, 0, 0, 0, 16)]
    ws = [1, 3, 2]
    good = clear(2) + tri_persp(q, ws, T_TEX, tex=tex, lw=4, lh=4)
    c.step(good)
    bad_op = c.step(tri_persp(q, ws, 0, 6) + [0x07], end=False)             # 7 is no command
    c.step(good)
    words = fill(30, 30, 40, 40, 8) + tri_persp(q, ws, 0, 9)[:16]           # cut off by the end of memory, a word of
    c.put(words, at=MEM_WORDS - len(words))                                 # the texture's short
    c.steps.append((last - 4 * len(words), 0))
    c.step(good)
    c.step(clear(1) + tri_persp(q, ws, T_TEX, tex=0x7fff_fff0, lw=4, lh=4) + fill(0, 0, 5, 5, 3))  # texels that are not there
    # After a TRI_PERSP, a TRI_VERTS and a TRI with textures are affine again.
    affine = clear(2) + tri_persp(q, ws, T_TEX, tex=tex, lw=4, lh=4) + clear(2) + tri_verts(q, T_TEX, tex=tex, lw=4, lh=4)
    c.step(affine)
    c.step(clear(2) + tri_verts(q, T_TEX, tex=tex, lw=4, lh=4))
    c.step(clear(2) + tri_persp(q, ws, T_TEX, tex=tex, lw=4, lh=4) + clear(2) + tri(q, T_TEX, tex=tex, lw=4, lh=4))
    slow = clear(4) + tri_persp(q, ws, T_TEX, tex=tex, lw=4, lh=4) * 3
    c.step(slow, stop=19236)                    # in the fetch of the first TRI_PERSP
    c.step(good)
    c.step(slow, stop=20200)                    # in its set-up
    c.step(good)
    for stop in (23001, 23017, 23040, 30011):   # in its pixels: most cycles there are a division's
        c.step(slow, stop=stop)
        c.step(good)
    c.pictures.append((len(c.steps) - 1, "after_stops"))

    def errs(reps):
        want = [0, 2, 0, 2, 0, 2]
        n = len(reps)
        return [int(re.search(r"ctrl=(\w+)", r[0])[1], 16) for r in reps[:6]] == want and \
            f"pc={bad_op + 4 * 19:08x}" in reps[1][0] and f"pc={last:08x}" in reps[3][0] and \
            reps[3][1][35][35] == 8 and \
            reps[6][1] == reps[7][1] == reps[8][1] and reps[6][1] != reps[0][1] and \
            [r[0].split()[-1] for r in reps[9:n:2]] == ["stopped"] * 6 and \
            all(reps[i][1] == reps[0][1] and "ctrl=0 " in reps[i][0] for i in range(10, n, 2))
    checks.append(("persp_errors", None, errs,
                   "the error bit, PC or picture after bad or stopped lists with TRI_PERSP is not as documented"))
    return c


V2_SCENES = [scene_verts, scene_verts_errors, scene_persp, scene_persp_errors, scene_texcache, scene_alone, scene_queues]

SCENES = [scene_fills, scene_tris, scene_depth, scene_shade, scene_texture, scene_copy, scene_blit, scene_errors,
          scene_stop, scene_cube]


# -------------------------------------------------------------------- random
def random_case(seed, v2=False):
    """v2: for GPU v2. Half the triangles come as TRI_VERTS, and some
    TRI_VERTS are words of noise: corners anywhere in their 16 bits and
    texel coordinates anywhere in 32, or near the screen so that pixels are
    drawn from them."""
    rnd = random.Random(seed + (1000 if v2 else 0))
    prnd = random.Random(seed + 5000)       # GPU v2: textures written between the lists (its own, so the lists stay as they were)
    c = Case(f"v2random{seed}" if v2 else f"random{seed}", noise=rnd)
    for b in range(4):      # bytes that pictures and textures come from
        c.mem[0x8000 + b * 0x100:0x8000 + (b + 1) * 0x100] = [rnd.getrandbits(32) & 0x0f0f0f0f for _ in range(0x100)]
    for step in range(rnd.randrange(2, 5)):
        words = clear(rnd.randrange(16), rnd.choice([0xffff, 0x8000, rnd.randrange(65536)])) if rnd.random() < 0.7 else []
        for _ in range(rnd.randrange(3, 14)):
            kind = rnd.random()
            tex = rnd.choice([BASE + 4 * 0x8000 + rnd.randrange(0x300), BASE + rnd.randrange(4 * MEM_WORDS), rnd.randrange(4 * MEM_WORDS),
                              BASE + 4 * MEM_WORDS - rnd.randrange(600)])
            if v2 and kind < 0.12:
                def word(i):
                    if i in (0, 4, 8) and rnd.random() < 0.7:       # a corner near the screen
                        return xy(rnd.randrange(-800, 3400), rnd.randrange(-800, 2700))
                    if rnd.random() < 0.3:
                        return rnd.choice([0, 1, M32, 0x8000_0000, 0x7fff_ffff, 0x8000_8000, 0x7fff_7fff])
                    return rnd.getrandbits(32) if rnd.random() < 0.6 else rnd.randrange(-2 ** 22, 2 ** 22) & M32
                if rnd.random() < 0.5:
                    words += [TRI_VERTS | rnd.getrandbits(24) << 8] + [word(i) for i in range(12)] + [tex, rnd.getrandbits(32)]
                else:
                    # TRI_PERSP: the same with a fifth word for each corner, any 32 bits or a q near 1/w.
                    ws = [word(i) for i in range(12)]
                    for i in (12, 8, 4):
                        ws.insert(i, rnd.getrandbits(32) if rnd.random() < 0.3 else
                                  rnd.choice([0, 1, 0x10000, 0x1ffff, rnd.randrange(0x2000, 0x20000)]))
                    words += [TRI_PERSP | rnd.getrandbits(24) << 8] + ws + [tex, rnd.getrandbits(32)]
            elif kind < 0.5:
                def corner():
                    return (rnd.uniform(-40, 200) if rnd.random() < 0.8 else rnd.randrange(-2, 162),
                            rnd.uniform(-40, 160) if rnd.random() < 0.8 else rnd.randrange(-2, 122),
                            rnd.randrange(65536), rnd.uniform(0, 15.9), rnd.uniform(-70, 70), rnd.uniform(-70, 70))
                flags = sum(f for f in (T_GOURAUD, T_TEX, T_ZTEST, T_ZWRITE, T_DITHER, T_KEY) if rnd.random() < 0.45)
                vs = [corner() for _ in range(3)]
                if v2 and rnd.random() < 0.1:
                    vs[2] = vs[rnd.randrange(2)]            # no area
                how = rnd.random() if v2 else 1
                rest = (flags, rnd.randrange(16), rnd.randrange(16), tex, rnd.randrange(8), rnd.randrange(8))
                if how < 0.35:
                    words += tri_verts(vs, *rest)
                elif how < 0.7:
                    words += tri_persp(vs, [rnd.choice([1, 1, rnd.uniform(1, 8), rnd.uniform(1, 40)]) for _ in range(3)], *rest)
                else:
                    words += tri(vs, *rest)
            elif kind < 0.58:
                # Noise as a triangle: any words at all, in a small box.
                x0, y0 = rnd.randrange(170), rnd.randrange(130)
                noise = [rnd.getrandbits(32) for _ in range(21)]
                for i in range(21):
                    if rnd.random() < 0.5:
                        noise[i] = rnd.randrange(-70000, 70000) & M32
                words += [TRI | rnd.getrandbits(24) << 8, xy(x0, y0), xy(x0 + rnd.randrange(25), y0 + rnd.randrange(25))] + \
                    noise + [tex, rnd.getrandbits(32)]
            elif kind < 0.7:
                x0, y0 = rnd.randrange(-5, 170) & 0xffff, rnd.randrange(-5, 130) & 0xffff
                words += [FILL | rnd.getrandbits(24) << 8, xy(x0, y0),
                          xy(x0 + rnd.randrange(-3, 80), y0 + rnd.randrange(-3, 60)), rnd.getrandbits(32)]
            elif kind < 0.86:
                big = rnd.random() < 0.05
                words += [COPY | rnd.getrandbits(24) << 8, xy(rnd.randrange(-8, 170), rnd.randrange(-8, 130)),
                          xy(rnd.randrange(-8, 170), rnd.randrange(-8, 130)),
                          rnd.getrandbits(32) if big else rnd.randrange(0, 180) | rnd.randrange(0, 130) << 16]
            else:
                words += [BLIT | rnd.getrandbits(24) << 8, tex, xy(rnd.randrange(-8, 170), rnd.randrange(-8, 130)),
                          rnd.randrange(0, 60) | rnd.randrange(0, 40) << 16 | rnd.getrandbits(6) << 26]
        if v2 and c.steps and prnd.random() < 0.6:
            for _ in range(prnd.randrange(1, 60)):
                c.poke(0x8000 + prnd.randrange(0x400), prnd.getrandbits(32) & 0x0f0f0f0f)
        how = rnd.random()
        if how < 0.8:
            c.step(words)
        elif how < 0.9:
            c.step(words + [rnd.randrange(7 if v2 else 5, 256) | rnd.getrandbits(24) << 8], end=False)
        else:
            # The list runs into the end of memory.
            at = MEM_WORDS - len(words) - rnd.randrange(0, 3)
            words = words[:MEM_WORDS - at]
            c.put(words, at=at)
            c.steps.append((BASE + 4 * at, 0))
    return c


def setups_case(seed, n=400):
    """For GPU v2: lists of many TRI_VERTS with few pixels each, for the
    set-up's arithmetic (its words are compared with the model's): corners
    close together anywhere on and around the screen, on pixels' centres,
    without area, anywhere in their 16 bits; depths, shades and texel
    coordinates anywhere in their bits. No textures, so no list ends early
    on a texel that is not there."""
    rnd = random.Random(5000 + seed)
    c = Case(f"v2setups{seed}", noise=rnd)
    for part in range(4):
        words = clear(rnd.randrange(16), rnd.choice([0xffff, 0x8000]))
        for _ in range(n // 4):
            kind = rnd.random()
            bx, by = rnd.randrange(-200, 2760), rnd.randrange(-200, 2120)
            span = rnd.choice([3, 20, 20, 60, 150])

            def corner():
                if kind < 0.06:
                    x, y = rnd.randrange(-32768, 32768), rnd.randrange(-32768, 32768)
                else:
                    x, y = bx + rnd.randrange(-span, span + 1), by + rnd.randrange(-span, span + 1)
                if 0.06 <= kind < 0.3:
                    x, y = (x & ~15) + 8, (y & ~15) + 8
                q = [rnd.getrandbits(32) if rnd.random() < 0.5 else rnd.randrange(-2 ** 20, 2 ** 20) & M32 for _ in range(3)]
                if rnd.random() < 0.1:
                    q = [rnd.choice([0, M32, 0x8000_0000, 0x7fff_ffff]) for _ in range(3)]
                return [xy(x, y), q[0] & 0xff_ffff, q[1], q[2]]
            vs = [corner() for _ in range(3)]
            if 0.4 <= kind < 0.43:
                # As large as corners allow, the screen inside: an area of nearly 2**32.
                j = [rnd.randrange(40) for _ in range(5)]
                big = [xy(-32768 + j[0], 32767 - j[1]), xy(32767 - j[2], 32767 - j[3]), xy(rnd.randrange(-3000, 5000), -32768 + j[4])]
                rnd.shuffle(big)
                vs = [[b] + v[1:] for b, v in zip(big, vs)]
            if 0.3 <= kind < 0.36:
                vs[2] = vs[rnd.randrange(2)][:1] + vs[2][1:]        # no area
            if 0.36 <= kind < 0.4:
                vs[1][0] = (vs[1][0] & 0xffff) | (vs[0][0] & 0xffff_0000)   # a horizontal edge
            flags = sum(f for f in (T_GOURAUD, T_ZTEST, T_ZWRITE, T_DITHER) if rnd.random() < 0.5)
            if rnd.random() < 0.35:
                # As TRI_PERSP: a q for each corner, any 32 bits (17 count) or small.
                vs = [v + [rnd.getrandbits(32) if rnd.random() < 0.5 else rnd.choice([0, 1, 0x10000, 0x1ffff, rnd.randrange(0x20000)])]
                      for v in vs]
                words += [TRI_PERSP | flags | rnd.randrange(16) << 16] + sum(vs, []) + [0, 0]
            else:
                words += [TRI_VERTS | flags | rnd.randrange(16) << 16] + sum(vs, []) + [0, 0]
        c.step(words)
    return c


# ------------------------------------------------------------------ running
def sh(cmd, **kw):
    return subprocess.run(cmd, cwd=ROOT, text=True, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, **kw)


def build_model(build):
    exe = build / "gpu_model"
    r = sh(["cc", "-O2", "-Wall", "-Wextra", "-Werror", "-o", str(exe), "gpu/model/gpu_model.c", "gpu/model/gpu_main.c"])
    if r.returncode:
        sys.exit("the GPU model does not compile:\n" + r.stdout)
    return exe


def build_sim(sim, rtl, build, v2=False, defines=()):
    """The command that runs the testbench. None, with the reason, if the RTL does not build."""
    build.mkdir(parents=True, exist_ok=True)
    srcs = [str(Path(rtl) / ("gpu2.v" if v2 else "gpu.v"))]
    cores = next((int(x.split("=")[1]) for x in defines if x.startswith("GPU_CORES=")), 0)
    if cores:
        # Several rasterisers: gpu_mc.v has the module gpu, gpu2.v the core.
        srcs.append(str(Path(rtl) / "gpu_mc.v"))
        defines = list(defines) + ["GPU_MC"] + (["GPU_C2"] if cores >= 2 else []) + (["GPU_C4"] if cores >= 4 else [])
    if sim == "iverilog":
        r = sh(["iverilog", "-g2005", "-s", "tb_gpu_iverilog"] + (["-DGPU_V2"] if v2 else []) + [f"-D{x}" for x in defines] +
               ["-o", str(build / "tb.vvp"), "tb/tb_gpu_iverilog.v", "tb/tb_gpu.v"] + srcs)
        return (["vvp", "-n", str(build / "tb.vvp")], None) if r.returncode == 0 else (None, r.stdout)
    d = build / "obj"
    r = sh(["verilator", "--cc", "--exe", "-O2", "-Wall", "-Wno-fatal", "--top-module", "tb_gpu"] +
           (["-DGPU_V2"] if v2 else []) + [f"-D{x}" for x in defines] + ["-Mdir", str(d),
            "-o", "Vtb_gpu", "tb/tb_gpu.v"] + srcs + [str(ROOT / "tb/sim_gpu.cpp")])
    if r.returncode == 0:
        r = sh(["make", "-s", "-C", str(d), "-f", "Vtb_gpu.mk", "-j", "4"])
    return ([str(d / "Vtb_gpu")], None) if r.returncode == 0 else (None, r.stdout)


def first_difference(a, b):
    la, lb = Path(a).read_text().splitlines(), Path(b).read_text().splitlines()
    step = "?"
    line_in_step = 0
    for i, (x, y) in enumerate(zip(la, lb)):
        if x.startswith("S "):
            step, line_in_step = x.split()[1], 0
        else:
            line_in_step += 1
        if x != y:
            if line_in_step == 0:
                return f"step {step}: model '{x}', RTL '{y}'"
            what, row = ("pixel", line_in_step - 1) if line_in_step <= H else ("depth", line_in_step - 1 - H)
            n = 1 if what == "pixel" else 4
            col = next(k for k in range(W) if x[n * k:n * k + n] != y[n * k:n * k + n])
            return (f"step {step}: {what} at ({col}, {row}) is {y[n * col:n * col + n]} on the RTL, "
                    f"{x[n * col:n * col + n]} on the model")
    return f"the reports have {len(la)} and {len(lb)} lines"


def run_cases(cases, sim_cmd, model, build, stalls, label, quiet=False, v2=False):
    """Number of failures; prints one line per failure."""
    bad = 0
    cycles = 0
    for c in cases:
        d = build / "cases" / c.name
        c.write(d)
        assert v2 or not c.pokes, "pokes are for GPU v2's cases"
        r = sh([str(model), str(d / "mem.hex"), str(d / "steps.txt"), str(d / "model.txt")] +
               (["v2", str(d / "model.words"), str(d / "pokes.txt")] if v2 else []))
        if r.returncode:
            print(f"GPU {c.name}: the model failed: {r.stdout}")
            bad += 1
            continue
        for stall in stalls:
            out = d / f"{label}.{stall}.txt"
            out.unlink(missing_ok=True)
            try:
                r = sh(sim_cmd + [f"+mem={d / 'mem.hex'}", f"+steps={d / 'steps.txt'}", f"+out={out}", f"+stall={stall}"] +
                       ([f"+pokes={d / 'pokes.txt'}"] + ([f"+words={out}.words"] if run_cases.words else []) if v2 else []),
                       timeout=1800)
            except subprocess.TimeoutExpired:
                print(f"GPU {c.name} ({label}, stall {stall}): the simulation did not end")
                bad += 1
                continue
            m = re.search(r"RESULT gpu steps=(\d+) cycles=(\d+) texels=(\d+) texreq=(\d+) texwait=(\d+)", r.stdout)
            req = {int(a): int(b) for a, b in re.findall(r"STEP (\d+) cycles=\d+ count=\d+ texels=\d+ texreq=(\d+)", r.stdout)}
            wrong = [(n, want, req.get(n)) for n, want in sorted(c.texreq.items()) if req.get(n) != want] \
                if run_cases.texcache else []
            if not m or int(m[1]) != len(c.steps) or not out.exists():
                if not quiet:
                    print(f"GPU {c.name} ({label}, stall {stall}): no result: {r.stdout[-300:]}")
                bad += 1
            elif out.read_bytes() != (d / "model.txt").read_bytes():
                if not quiet:
                    print(f"GPU {c.name} ({label}, stall {stall}): {first_difference(d / 'model.txt', out)}")
                bad += 1
            elif v2 and run_cases.words and Path(f"{out}.words").read_bytes() != (d / "model.words").read_bytes():
                # The pictures are equal and the set-up's words are not.
                if not quiet:
                    a, b = (d / "model.words").read_text().splitlines(), Path(f"{out}.words").read_text().splitlines()
                    n = next((i for i, (x, y) in enumerate(zip(a, b)) if x != y), min(len(a), len(b)))
                    k = next((k for k, (x, y) in enumerate(zip(a[n].split()[1:], b[n].split()[1:])) if x != y), "?") \
                        if n < min(len(a), len(b)) else "?"
                    print(f"GPU {c.name} ({label}, stall {stall}): the words of the set-up differ at TRI_VERTS {n} of "
                          f"{len(a)} (the RTL made {len(b)}), word {k}")
                bad += 1
            elif wrong:
                # The pictures are equal and the texture cache is not doing its work.
                if not quiet:
                    n, want, got = wrong[0]
                    print(f"GPU {c.name} ({label}, stall {stall}): step {n} asked the bus for {got} texture words; "
                          f"with the texture cache it is {want}")
                bad += 1
            else:
                cycles += int(m[2])
                for i, k in enumerate(("texels", "texreq", "texwait")):
                    run_cases.tex[k] += int(m[3 + i])
                run_cases.setups = getattr(run_cases, "setups", 0) + \
                    (len((d / "model.words").read_text().splitlines()) if v2 and run_cases.words else 0)
            if bad and quiet:
                return bad, cycles
    return bad, cycles


run_cases.words = True          # False: several cores, whose set-ups' words the testbench does not write
run_cases.texcache = True       # False: the RTL is built without the cache, and Case.texreq is not asked
run_cases.tex = {"texels": 0, "texreq": 0, "texwait": 0}


def check_model(cases, checks, build):
    """The checks of the model against things that are not the model."""
    bad = 0
    reports = {c.name: parse_report(build / "cases" / c.name / "model.txt") for c in cases}
    for name, step, fn, msg in checks:
        if name not in reports:
            continue
        ok = fn(reports[name]) if step is None else fn(reports[name][step])
        if not ok:
            print(f"GPU model, {name}: {msg}")
            bad += 1
    return bad


def write_pictures(cases, build, outdir):
    from video import write_png
    Path(outdir).mkdir(parents=True, exist_ok=True)
    n = 0
    for c in cases:
        rep = parse_report(build / "cases" / c.name / "model.txt")
        for step, name in c.pictures:
            if rep[step][1]:
                write_png(Path(outdir) / f"gpu-{c.name}-{name}.png", [[PALETTE[p] for p in row] for row in rep[step][1]], 3)
                n += 1
    return n


def check_driver(build, n=3000):
    """gpu/driver/gpu_cmd.h, compiled for this computer, must build the same
    words as this file's Python from the same numbers. Returns a list of
    problems. (Both were written by the same hand from the same formulas:
    this checks the C's arithmetic, its rounding and its overflow, not the
    formulas, which the scenes check through the model.)"""
    exe = build / "gpu_host_test"
    r = sh(["cc", "-O2", "-Wall", "-Wextra", "-Werror", "-o", str(exe), "gpu/driver/gpu_host_test.c"])
    if r.returncode:
        return ["gpu/driver does not compile:\n" + r.stdout]
    rnd = random.Random(2026)
    lines, want = [], []
    for i in range(n):
        kind = rnd.random()
        if kind < 0.8:
            def corner():
                if rnd.random() < 0.3:      # on or near pixel centres and the screen's edges
                    x, y = 16 * rnd.randrange(-3, 164) + rnd.choice([0, 8, 8, 15]), 16 * rnd.randrange(-3, 124) + rnd.choice([0, 8, 8, 1])
                else:
                    x, y = rnd.randrange(-8000, 10560), rnd.randrange(-8000, 9920)
                return [x, y, rnd.randrange(65536), rnd.randrange(256), rnd.randrange(-2 ** 27, 2 ** 27),
                        rnd.randrange(-2 ** 27, 2 ** 27)]
            vs = [corner() for _ in range(3)]
            if rnd.random() < 0.05:
                vs[2] = vs[1][:2] + vs[2][2:]       # no area
            flags = rnd.getrandbits(6) << 8
            colour, key, tex, lw, lh = rnd.randrange(16), rnd.randrange(16), rnd.getrandbits(32), rnd.randrange(16), rnd.randrange(16)
            lines.append("T " + " ".join(map(str, [flags, colour, key, tex, lw, lh] + sum(vs, []))))
            s = setup([(x, y, z << 16, sh_ << 16, u, v) for x, y, z, sh_, u, v in vs])
            want.append([] if s is None else [TRI | flags | colour << 16 | key << 20] + s + [tex, lw | lh << 4])
        elif kind < 0.87:
            a = [rnd.randrange(65536) for _ in range(4)] + [rnd.randrange(16), rnd.randrange(65536)]
            flags = rnd.randrange(4) << 8
            lines.append("F " + " ".join(map(str, [flags] + a)))
            want.append([FILL | flags, xy(a[0], a[1]), xy(a[2], a[3]), a[4] | a[5] << 16])
        else:
            a = [rnd.randrange(65536) for _ in range(4)] + [rnd.randrange(1024), rnd.randrange(1024)]
            key = rnd.choice([None, rnd.randrange(16)])
            if kind < 0.94:
                lines.append("C " + " ".join(map(str, a + [-1 if key is None else key])))
                want.append(copy(*a, key=key))
            else:
                addr = rnd.getrandbits(32)
                lines.append("B " + " ".join(map(str, [addr] + a[2:] + [-1 if key is None else key])))
                want.append(blit(addr, *a[2:], key=key))
    r = subprocess.run([str(exe)], input="\n".join(lines) + "\n", text=True, capture_output=True)
    got = [[int(w, 16) for w in line.split()] for line in r.stdout.splitlines()]
    if r.returncode or len(got) != n:
        return [f"gpu_host_test ended with status {r.returncode} after {len(got)} of {n} commands"]
    bad = [i for i in range(n) if got[i] != [w & M32 for w in want[i]]]
    if bad:
        i = bad[0]
        k = next((k for k, (a, b) in enumerate(zip(got[i], want[i])) if a != b & M32), "length")
        return [f"gpu_cmd.h and Python build different words for {len(bad)} of {n} commands; the first: '{lines[i]}', word {k}"]
    check_driver.summary = (f"{n} commands built by gpu_cmd.h on this computer equal Python's "
                            f"({sum(1 for w in want if len(w) == 26)} triangles, {sum(1 for l, w in zip(lines, want) if l[0] == 'T' and not w)} more that draw nothing)")
    return []


def parse_mutants(path, file="gpu/rtl/gpu.v"):
    muts, cur = [], None
    for line in Path(path).read_text().splitlines():
        if line.startswith("== "):
            name, _, what = line[3:].partition(":")
            cur = {"name": name.strip(), "what": what.strip(), "file": file, "pairs": []}
            muts.append(cur)
        elif cur and line.startswith("@"):
            cur["file"] = line[1:].strip()
        elif cur and line.startswith("-"):
            cur["pairs"].append([line[1:], None])
        elif cur and line.startswith("+"):
            if cur["pairs"][-1][1] is not None:
                sys.exit(f"{path}: {cur['name']}: two + lines for one - line")
            cur["pairs"][-1][1] = line[1:]
    return muts


def apply_mutant(m, dest):
    """Copies the GPU's RTL to dest with the mutant applied. Returns an error text or None."""
    shutil.rmtree(dest, ignore_errors=True)
    dest.mkdir(parents=True)
    shutil.copy(ROOT / "gpu/rtl/gpu.v", dest)
    shutil.copy(ROOT / "gpu/rtl/gpu2.v", dest)
    if (ROOT / "gpu/rtl/gpu_mc.v").exists():
        shutil.copy(ROOT / "gpu/rtl/gpu_mc.v", dest)
    f = dest / Path(m["file"]).name
    text = f.read_text()
    for old, new in m["pairs"]:
        if new is None or new == old:
            return f"'{old}' has no replacement, or one that changes nothing"
        if text.count(old) != 1:
            return f"'{old}' occurs {text.count(old)} times in {m['file']}, not once"
        text = text.replace(old, new)
    f.write_text(text)
    return None


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--sim", default="verilator", choices=["verilator", "iverilog"])
    ap.add_argument("--random", type=int, default=40)
    ap.add_argument("--only")
    ap.add_argument("--stall", default="both")
    ap.add_argument("--mutants", action="store_true")
    ap.add_argument("--check", action="store_true", help="with --mutants: only see that each applies")
    ap.add_argument("--match", default="")
    ap.add_argument("--png")
    ap.add_argument("--docs", action="store_true",
                    help="write docs/gpu-cube.png from the model's picture; with --check, require it to be current")
    ap.add_argument("--v2", action="store_true", help="GPU v2: gpu/rtl/gpu2.v, the model with v2, TRI_VERTS")
    ap.add_argument("--build", default=None)
    ap.add_argument("--no-texcache", action="store_true",
                    help="with --v2: gpu2.v built without its texture cache (GPU2_NO_TEX_CACHE); the pictures must be "
                         "the same, the counts of requests are not asked")
    ap.add_argument("--cores", type=int, choices=[1, 2, 4],
                    help="with --v2: gpu/rtl/gpu_mc.v with that many rasterisers (ROADMAP G2b); pictures only")
    ap.add_argument("--tc-log", type=int, help="with --v2: a texture cache of 2**n words (GPU2_TC_LOG), for measuring")
    args = ap.parse_args()
    v2 = args.v2
    if args.docs and v2:
        sys.exit("--docs is G1's picture; not with --v2")
    defines = []
    if args.cores:
        if not v2 or args.no_texcache or args.tc_log is not None:
            sys.exit("--cores is for --v2, with or without --mutants")
        run_cases.texcache = run_cases.words = False
        defines = [f"GPU_CORES={args.cores}"]
    elif args.no_texcache or args.tc_log is not None:
        if not v2 or args.mutants:
            sys.exit("--no-texcache and --tc-log are for --v2, and not with --mutants")
        run_cases.texcache = False
        defines = ["GPU2_NO_TEX_CACHE"] if args.no_texcache else [f"GPU2_TC_LOG={args.tc_log}"]
    build = Path(args.build or ROOT / ("build/gpu2" + (f"-mc{args.cores}" if args.cores else "-notc" if defines else "")
                                       if v2 else "build/gpu"))
    build.mkdir(parents=True, exist_ok=True)
    stalls = {"0": [0], "1": [1], "both": [0, 3]}[args.stall]

    checks = []
    if v2:
        # What is new first: a bug in the set-up is then caught soonest.
        cases = [s(checks) for s in V2_SCENES] + [setups_case(seed) for seed in range(2)] + \
            [random_case(seed, v2=True) for seed in range(args.random)] + \
            [scene_errors(checks, none=TRI_PERSP + 1) if s is scene_errors else s(checks) for s in SCENES]
    else:
        cases = [s(checks) for s in SCENES] + [random_case(seed) for seed in range(args.random)]
    if args.only:
        cases = [c for c in cases if re.fullmatch(args.only, c.name)]
    model = build_model(build)

    if args.mutants:
        muts = parse_mutants(ROOT / "tests/gpu_mutants.txt")
        if args.cores:
            # Several rasterisers: the bugs of the dispatcher, the queues,
            # the turns and the banks, in gpu_mc.v (and in gpu2.v's GPU_MC
            # parts, named with @).
            muts = parse_mutants(ROOT / "tests/gpu_mc_mutants.txt", "gpu/rtl/gpu_mc.v")
        elif v2:
            # G1's bugs on gpu2.v, but for the one that is no bug there:
            # "5 is taken for a command", which in GPU v2 it is (it
            # survived the sixtieth run's judging, as it must).
            # And two name a line the texture cache changed: they are in
            # tests/gpu2_mutants.txt on the line as it is there.
            muts = parse_mutants(ROOT / "tests/gpu2_mutants.txt", "gpu/rtl/gpu2.v") + \
                [m for m in parse_mutants(ROOT / "tests/gpu_mutants.txt", "gpu/rtl/gpu2.v")
                 if m["name"] not in ("gpu_bad_op_accepted", "gpu_blit_word_aligned", "gpu_byte_lane")]
        muts = [m for m in muts if re.search(args.match, m["name"])]
        bad = 0
        if args.check:
            for m in muts:
                err = apply_mutant(m, build / "mutant_rtl")
                if err:
                    print(f"GPU mutant {m['name']}: {err}")
                    bad += 1
            print(f"GPU mutants: {len(muts) - bad} of {len(muts)} apply")
            sys.exit(1 if bad else 0)
        # The unchanged RTL through the same machinery first: it must pass.
        base_cmd, err = build_sim("verilator", GPU_RTL, build / "mutant_base", v2, defines)
        if not base_cmd or run_cases(cases, base_cmd, model, build, stalls, "mutbase", v2=v2)[0]:
            sys.exit("GPU mutants: the unchanged RTL does not pass; nothing can be said about mutants")
        survivors = []
        for m in muts:
            err = apply_mutant(m, build / "mutant_rtl")
            if err:
                print(f"GPU mutant {m['name']}: does not apply: {err}")
                bad += 1
                continue
            cmd, err = build_sim("verilator", build / "mutant_rtl", build / "mutant_sim", v2, defines)
            if not cmd:
                print(f"GPU mutant {m['name']}: does not build:\n{err[-400:]}")
                bad += 1
                continue
            caught = None
            for c in cases:
                if run_cases([c], cmd, model, build, stalls, "mutant", quiet=True, v2=v2)[0]:
                    caught = c.name
                    break
            print(f"GPU mutant {m['name']}: " + (f"caught by {caught}" if caught else "SURVIVED") + f"  ({m['what']})",
                  flush=True)
            if not caught:
                survivors.append(m["name"])
        print(f"GPU mutants: {len(muts) - len(survivors) - bad} of {len(muts)} caught" +
              (f"; survived: {', '.join(survivors)}" if survivors else ""))
        sys.exit(1 if survivors or bad else 0)

    sim_cmd, err = build_sim(args.sim, GPU_RTL, build / args.sim, v2, defines)
    if not sim_cmd:
        sys.exit("the GPU testbench does not build:\n" + err)
    bad, cycles = run_cases(cases, sim_cmd, model, build, stalls, args.sim, v2=v2)
    bad += check_model(cases, checks, build)
    if args.sim == "verilator" and not args.only and not v2:
        problems = check_driver(build)
        for p in problems:
            print("GPU driver: " + p)
        bad += len(problems)
        if not problems:
            print("GPU driver: " + check_driver.summary)
    if args.png:
        n = write_pictures(cases, build, args.png)
        print(f"GPU: {n} pictures written to {args.png}")
    if args.docs:
        write_pictures([c for c in cases if c.name == "cube"], build, build / "docs")
        new = (build / "docs/gpu-cube-cube.png").read_bytes()
        doc = ROOT / "docs/gpu-cube.png"
        if args.check:
            if not doc.exists() or doc.read_bytes() != new:
                print("GPU: docs/gpu-cube.png is not the picture the model draws (scripts/gpu_test.py --docs writes it)")
                bad += 1
            else:
                print("GPU: docs/gpu-cube.png is what the model draws")
        else:
            doc.write_bytes(new)
    nrand = sum("random" in c.name or "setups" in c.name for c in cases)
    steps = sum(len(c.steps) for c in cases)
    how = {"0": "without", "1": "with", "both": "with and without"}[args.stall]
    if v2:
        args.sim += ", gpu2.v" + (f" as {args.cores} of gpu_mc.v's cores" if args.cores else
                                  " without its texture cache" if args.no_texcache else
                                  f" with a texture cache of {1 << args.tc_log} words" if defines else "")
    if bad:
        print(f"GPU ({args.sim}): FAILED, {bad} problems")
        sys.exit(1)
    print(f"GPU ({args.sim} vs model, {how} memory wait states): {len(cases) - nrand} scenes and {nrand} random cases, "
          f"{steps} command lists, every framebuffer and depth buffer equal; {cycles} clock cycles; "
          f"{len(checks)} checks of the model against Python" +
          (f"; the words of {run_cases.setups} set-ups of TRI_VERTS and TRI_PERSP equal the model's" if v2 else ""))
    t = run_cases.tex
    if v2 and not args.cores:
        print(f"GPU ({args.sim}): {t['texels']} texels from {t['texreq']} requests for a texture's word on the memory bus, "
              f"which waited {t['texwait']} cycles" +
              ("" if defines else f"; the requests of {sum(len(c.texreq) for c in cases)} lists are the number the cache must give"))



if __name__ == "__main__":
    main()
