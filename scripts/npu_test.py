#!/usr/bin/env python3
"""The neural engine's tests (npu/npu.v, docs/NPU.md).

Usage: scripts/npu_test.py [--sim verilator|iverilog|both] [--random N] [--n N]
                           [--mutants [--match REGEX]] [--keep]
       scripts/npu_test.py --netlist V --cells V --aw A W O [--random N]

--netlist runs the cases on a gate-level netlist of the engine instead of
npu/npu.v (roadmap N2: the netlist of asic/synth_npu.ys, or the routed one
of its layout), with the cells' models of scripts/chip_cells.py, under
Verilator, through tb/npu_chip_shim.v; --aw gives the address bits of its
memories A, W and O, which the reference model and the testbench then
use. With memories that small the shape cases are made to fit them (one
tile of columns, fewer inputs).

Each case is a script of register writes and commands for npu/tb_npu.v and
a main memory. The script runs on the RTL (with the bus granting every
request at once, and again refusing about half of them) and on the
reference model below; the main memory at the end and the status, busy
cycles and CYCLES register after every command must be the same.

The reference model is written from the description at the top of
npu/npu.v, not from the RTL. Two kinds of cases do not trust it alone:
'shape' cases multiply random matrices of every shape (rows, inputs and
outputs from 1 up to several tiles) the way a driver would, tile by tile,
and their results in main memory are also compared with numpy's product;
'net' cases run two layers one after the other, the first's output staying
in the engine. The cycles of each command are checked against the
formula in docs/NPU.md as well.

--mutants applies each deliberate bug in tests/npu_mutants.txt to a copy
of npu/npu.v and requires some case to fail; a bug nobody catches is a
hole in the tests.
"""
import argparse
import random
import re
import shutil
import subprocess
import sys
from pathlib import Path

import numpy as np

ROOT = Path(__file__).resolve().parent.parent
BUILD = ROOT / "build" / "npu"

MEM_WORDS = 16384            # tb_npu.v: 64 KiB at address 0
CTRL, CMD, MADDR, LADDR, LEN, ABASE, WBASE, K, OBASE, FLAGS, NT, BBASE, CYCLES, INFO = range(14)
LOAD_W, LOAD_A, LOAD_O, STORE_A, STORE_O, MATMUL = 1, 2, 3, 4, 5, 6
RELU, RAW, BIAS = 1, 2, 4


def s8(x):
    return ((x + 128) & 0xff) - 128


def s32(x):
    return ((x + 2**31) & 0xffffffff) - 2**31


class Engine:
    """The reference model: what npu/npu.v says it does."""

    def __init__(self, n=8, aw_a=10, aw_w=11, aw_o=6):
        self.n, self.aw = n, (aw_a, aw_w, aw_o)
        self.a = [[0] * n for _ in range(1 << aw_a)]
        self.w = [[0] * n for _ in range(1 << aw_w)]
        self.o = [[0] * n for _ in range(1 << aw_o)]
        self.regs = [0] * 14
        self.cycles = 0

    def run(self, mem):
        """Runs the command in the registers on mem (a list of words).
        Returns (status, busy cycles). Busy cycles are those of a bus that
        grants at once; None where they depend on the bus."""
        r, n = self.regs, self.n
        cmd = r[CMD] & 7
        if cmd in (LOAD_W, LOAD_A, LOAD_O, STORE_A, STORE_O):
            length, ma, la = r[LEN], r[MADDR] & ~3, r[LADDR]
            if length == 0:
                return 0b010, 0
            for i in range(length):
                word = (ma >> 2) + i
                if word >= MEM_WORDS:
                    # The bus error ends the command; cycles up to it.
                    return 0b110, None
                if cmd in (LOAD_W, LOAD_A):
                    m = self.w if cmd == LOAD_W else self.a
                    e = la + 4 * i
                    wi, lane = (e // n) % len(m), (e % n) & ~3
                    for b in range(4):
                        m[wi][lane + b] = s8(mem[word] >> (8 * b))
                elif cmd == LOAD_O:
                    e = la + i
                    self.o[(e // n) % len(self.o)][e % n] = s32(mem[word])
                elif cmd == STORE_A:
                    e = la + 4 * i
                    wi, lane = (e // n) % len(self.a), (e % n) & ~3
                    mem[word] = sum((self.a[wi][lane + b] & 0xff) << (8 * b) for b in range(4))
                else:
                    e = la + i
                    mem[word] = self.o[(e // n) % len(self.o)][e % n] & 0xffffffff
            # A load: one request a cycle, answered in the next, which is
            # also the cycle of the next request. A store: read the
            # engine's word (3 cycles), then the bus (2).
            return 0b010, (2 * length if cmd <= LOAD_O else 5 * length)
        if cmd == MATMUL:
            nt, k = r[NT], r[K]
            if nt == 0:
                return 0b010, 0
            flags = r[FLAGS] & 0x1f07
            shift = (flags >> 8) & 31
            la, lw, lo = len(self.a), len(self.w), len(self.o)
            for t in range(nt):
                bias = self.o[(r[BBASE] + t) % lo] if flags & BIAS else [0] * n
                acc = [[bias[j] for j in range(n)] for _ in range(n)]
                for kk in range(k):
                    av = self.a[(r[ABASE] + kk) % la]
                    wv = self.w[(r[WBASE] + t * k + kk) % lw]
                    for i in range(n):
                        for j in range(n):
                            acc[i][j] += av[i] * wv[j]
                for j in range(n):
                    dst = (r[OBASE] + t * n + j)
                    col = [s32(acc[i][j]) for i in range(n)]
                    if flags & RAW:
                        self.o[dst % lo] = col
                    else:
                        q = []
                        for v in col:
                            if flags & RELU and v < 0:
                                v = 0
                            if shift:
                                v = (v + (1 << (shift - 1))) >> shift
                            q.append(max(-128, min(127, v)))
                        self.a[dst % la] = q
            # Per tile: 2 for the bias word, 1 to clear, K + 2N - 1 in the
            # grid, 1 more, N to write the columns.
            return 0b010, nt * (k + 3 * n + 3)
        return 0b110, 0


class Case:
    def __init__(self, name, n, aw=(10, 11, 6)):
        self.name, self.n, self.aw = name, n, aw
        self.mem = [0] * MEM_WORDS
        self.steps = []           # (op, a, b)
        self.ops = 0
        self.checks = []          # (word, numpy array of words, what)

    def write(self, reg, val):
        self.steps.append((1, reg, val & 0xffffffff))

    def command(self, garbage=0, **regs):
        for reg, val in regs.items():
            self.write(globals()[reg.upper()], val)
        self.write(CYCLES, 0)
        self.steps.append((2, garbage, 0))
        self.ops += 1

    def read(self, reg):
        self.steps.append((3, reg, 0))

    def save(self, d):
        d.mkdir(parents=True, exist_ok=True)
        (d / "mem.hex").write_text("".join(f"{w:08x}\n" for w in self.mem))
        (d / "cmds.hex").write_text("".join(f"{a:08x}\n{b:08x}\n{c:08x}\n" for a, b, c in self.steps + [(0, 0, 0)]))

    def expect(self, eng):
        """What the testbench should print, and the memory at the end."""
        mem = list(self.mem)
        out = []
        op = 0
        for kind, a, b in self.steps:
            if kind == 1:
                if a == CYCLES:
                    eng.cycles = 0
                else:
                    eng.regs[a] = b
            elif kind == 2:
                st, cyc = eng.run(mem)
                out.append((op, st, cyc))
                op += 1
            else:
                info = eng.n | eng.aw[0] << 8 | eng.aw[1] << 16 | eng.aw[2] << 24
                out.append(("REG", a, info if a == INFO else None))
        return out, mem


def put_words(case, at, words):
    case.mem[at // 4: at // 4 + len(words)] = [w & 0xffffffff for w in words]


def pack_bytes(vals):
    vals = list(vals) + [0] * (-len(vals) % 4)
    return [sum((vals[i + b] & 0xff) << (8 * b) for b in range(4)) for i in range(0, len(vals), 4)]


def random_case(seed, n, aw=(10, 11, 6)):
    """Commands with random operands: bases anywhere (wrapping), every flag."""
    rng = random.Random(seed)
    c = Case(f"random{seed}", n, aw)
    c.mem = [rng.getrandbits(32) for _ in range(MEM_WORDS)]
    if rng.random() < 0.5:
        # Small values too, so that saturation is not everything.
        for i in range(MEM_WORDS):
            if rng.random() < 0.5:
                c.mem[i] = int.from_bytes(bytes(rng.randrange(-4, 5) & 0xff for _ in range(4)), "little")
    for _ in range(rng.randrange(6, 14)):
        g = rng.getrandbits(16) if rng.random() < 0.3 else 0
        kind = rng.choice([LOAD_W, LOAD_A, LOAD_O, STORE_A, STORE_O, MATMUL, MATMUL, MATMUL])
        if kind == MATMUL:
            c.command(g, cmd=MATMUL, abase=rng.getrandbits(rng.choice([4, 11, 32])), wbase=rng.getrandbits(rng.choice([4, 11, 32])),
                      k=rng.choice([0, 1, 2, rng.randrange(1, 40)]), obase=rng.getrandbits(rng.choice([4, 11, 32])),
                      flags=rng.getrandbits(13), nt=rng.choice([0, 1, 1, 2, 3]), bbase=rng.getrandbits(rng.choice([3, 7, 32])))
        else:
            length = rng.choice([0, 1, 2, rng.randrange(1, 64)])
            ma = rng.randrange(0, MEM_WORDS - length) * 4
            if rng.random() < 0.08:
                ma = (MEM_WORDS - rng.randrange(0, length + 1)) * 4      # runs into the bus error
            ma |= rng.randrange(4)
            la = rng.getrandbits(rng.choice([6, 12, 16]))
            if kind not in (LOAD_O, STORE_O):
                la &= ~3
            c.command(g, cmd=kind, maddr=ma, laddr=la, len=length)
    if rng.random() < 0.2:
        c.command(0, cmd=rng.choice([0, 7]))                   # unknown commands
    c.read(INFO)
    return c


def shape_case(seed, n, two_layers=False, aw=(10, 11, 6)):
    """Y = X W + b for random shapes, tiled as a driver does; checked with numpy.
    With small memories (aw, --netlist): one tile of columns, and no more
    inputs than A and W hold (A: 3 + kin words; W: 8 + kin); the outputs at
    O's word 8 then wrap onto the biases, which the tile has read first and
    which are loaded again for the next tile of rows."""
    rng = random.Random(seed)
    m = rng.randrange(1, 3 * n + 1)
    kin = rng.randrange(1, 70)
    cols = rng.randrange(1, 3 * n + 1)
    small = aw != (10, 11, 6)
    if small:
        kin = 1 + kin % min((1 << aw[0]) - 3, (1 << aw[1]) - 8)
        cols = 1 + cols % n
    c = Case(f"{'net' if two_layers else 'shape'}{seed}_{m}x{kin}x{cols}", n, aw)
    nr = np.random.default_rng(seed)
    X = nr.integers(-128, 128, (m, kin))
    W = nr.integers(-128, 128, (kin, cols))
    b = nr.integers(-2**20, 2**20, cols)
    nt = -(-cols // n)
    # Main memory: weights at 0x1000, biases at 0x4000, inputs at 0x6000,
    # outputs at 0x9000 (one block of nt*n*n words per tile of rows).
    wimg = []
    for t in range(nt):
        for k in range(kin):
            wimg += [W[k, t * n + j] if t * n + j < cols else 0 for j in range(n)]
    put_words(c, 0x1000, pack_bytes(wimg))
    put_words(c, 0x4000, [int(b[t * n + j]) if t * n + j < cols else 0 for t in range(nt) for j in range(n)])
    mt = -(-m // n)
    for r in range(mt):
        img = []
        for k in range(kin):
            img += [X[r * n + i, k] if r * n + i < m else 0 for i in range(n)]
        put_words(c, 0x6000 + r * kin * n, pack_bytes(img))
    c.command(cmd=LOAD_W, maddr=0x1000, laddr=8 * n, len=nt * kin * n // 4)      # W from word 8
    c.command(cmd=LOAD_O, maddr=0x4000, laddr=2 * n, len=nt * n)                 # biases in O words 2..
    abase, obase = 3, 3 + kin
    if two_layers:
        cols2 = rng.randrange(1, 2 * n + 1)
        nt2 = -(-cols2 // n)
        W2 = nr.integers(-128, 128, (nt * n, cols2))
        w2img = []
        for t in range(nt2):
            for k in range(nt * n):
                w2img += [W2[k, t * n + j] if t * n + j < cols2 else 0 for j in range(n)]
        put_words(c, 0x3000, pack_bytes(w2img))
        w2base = 8 + nt * kin
        c.command(cmd=LOAD_W, maddr=0x3000, laddr=w2base * n, len=nt2 * nt * n * n // 4)
        shift = rng.randrange(6, 16)
    for r in range(mt):
        if small and r:
            # O holds one tile's outputs only, written over the biases.
            c.command(cmd=LOAD_O, maddr=0x4000, laddr=2 * n, len=nt * n)
        c.command(cmd=LOAD_A, maddr=0x6000 + r * kin * n, laddr=abase * n, len=kin * n // 4)
        flags = BIAS | RAW
        if two_layers:
            flags = BIAS | RELU | shift << 8
        c.command(cmd=MATMUL, abase=abase, wbase=8, k=kin, obase=obase if two_layers else 8,
                  flags=flags, nt=nt, bbase=2, garbage=rng.getrandbits(8) if rng.random() < 0.3 else 0)
        if two_layers:
            c.command(cmd=MATMUL, abase=obase, wbase=w2base, k=nt * n, obase=8, flags=RAW, nt=nt2, bbase=0)
            c.command(cmd=STORE_O, maddr=0x9000 + r * nt2 * n * n * 4, laddr=8 * n, len=nt2 * n * n)
        else:
            c.command(cmd=STORE_O, maddr=0x9000 + r * nt * n * n * 4, laddr=8 * n, len=nt * n * n)
    # What numpy says the outputs are, in the layout they were stored in.
    Y = X @ W + b
    if two_layers:
        H = np.maximum(Y, 0)
        H = np.clip((H + (1 << (shift - 1))) >> shift, -128, 127)
        Hp = np.zeros((m, nt * n), dtype=np.int64)
        Hp[:, :cols] = H
        Y, cols, nt = Hp @ W2, cols2, nt2
    for r in range(mt):
        words = np.zeros(nt * n * n, dtype=np.int64)
        for col in range(nt * n):
            for i in range(n):
                v = Y[r * n + i, col] if r * n + i < m and col < cols else None
                if v is not None:
                    words[col * n + i] = int(v) & 0xffffffff
                else:
                    words[col * n + i] = -1
        c.checks.append((0x9000 // 4 + r * nt * n * n, words, f"row tile {r}"))
    return c


def directed_cases(n, aw=(10, 11, 6)):
    cs = []
    # Every product of the extremes, one tile.
    c = Case("extremes", n, aw)
    vals = [-128, 127, -1, 1, 0, -128, 127, 64]
    put_words(c, 0x100, pack_bytes([vals[(i + k) % 8] for k in range(4) for i in range(n)]))
    put_words(c, 0x200, pack_bytes([vals[(3 * j + k) % 8] for k in range(4) for j in range(n)]))
    c.command(cmd=LOAD_A, maddr=0x100, laddr=0, len=n)
    c.command(cmd=LOAD_W, maddr=0x200, laddr=0, len=n)
    for g, f in enumerate([RAW, 0, RELU, RELU | 3 << 8, 5 << 8, 31 << 8, 1 << 8]):
        # Garbage in the registers while each command runs.
        c.command(0x100 + g, cmd=MATMUL, abase=0, wbase=0, k=4, obase=10, flags=f, nt=1, bbase=0)
        c.command(0x200 + g, cmd=STORE_A, maddr=0x400 + 64 * g, laddr=10 * n, len=n * n // 4)
        c.command(0x300 + g, cmd=STORE_O, maddr=0x800 + 256 * g, laddr=10 * n, len=n * n)
    c.command(0, cmd=0)
    c.command(0, cmd=7)
    c.read(INFO)
    c.read(CYCLES)
    cs.append(c)
    # Sums that wrap at 32 bits: a bias near the limit.
    c = Case("wrap", n, aw)
    put_words(c, 0x100, pack_bytes([127] * (n * 4)))
    put_words(c, 0x200, [0x7fffff00 + j for j in range(n)])
    c.command(cmd=LOAD_A, maddr=0x100, laddr=0, len=n)
    c.command(cmd=LOAD_W, maddr=0x100, laddr=0, len=n)
    c.command(cmd=LOAD_O, maddr=0x200, laddr=0, len=n)
    c.command(cmd=MATMUL, abase=0, wbase=0, k=4, obase=1, flags=RAW | BIAS, nt=1, bbase=0)
    c.command(cmd=STORE_O, maddr=0x800, laddr=n, len=n * n)
    cs.append(c)
    # The output written over the input (allowed: tiles in order).
    c = Case("inplace", n, aw)
    put_words(c, 0x100, pack_bytes([(i * 7 + 3) % 11 - 5 for i in range(n * 3 * n)]))
    c.command(cmd=LOAD_A, maddr=0x100, laddr=0, len=3 * n * n // 4)
    c.command(cmd=LOAD_W, maddr=0x100, laddr=0, len=3 * n * n // 4)
    c.command(cmd=MATMUL, abase=0, wbase=0, k=n, obase=0, flags=2 << 8, nt=3, bbase=0)
    c.command(cmd=STORE_A, maddr=0x800, laddr=0, len=3 * n * n // 4)
    cs.append(c)
    return cs


def sh(cmd, **kw):
    return subprocess.run(cmd, cwd=ROOT, text=True, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, **kw)


def build_sim(sim, rtl, build, n, netlist=None):
    build.mkdir(parents=True, exist_ok=True)
    if netlist:
        # A gate-level netlist (--netlist): the cells' models, the shim that
        # gives it npu's name and parameters, Verilator only.
        d = build / "obj"
        aw = netlist[2]
        r = sh(["verilator", "--cc", "--exe", "-O2", "-Wno-fatal", "-Wno-lint", "-Wno-style", "--x-initial", "0",
                f"-GN={n}", f"-GAW_A={aw[0]}", f"-GAW_W={aw[1]}", f"-GAW_O={aw[2]}", "--top-module", "tb_npu",
                "-Mdir", str(d), "-o", "Vtb_npu", "npu/tb_npu.v", "tb/npu_chip_shim.v", str(netlist[0]),
                str(netlist[1]), str(ROOT / "npu/sim_npu.cpp")])
        if r.returncode == 0:
            r = sh(["make", "-s", "-C", str(d), "-f", "Vtb_npu.mk", "-j", "4"])
        return ([str(d / "Vtb_npu")], None) if r.returncode == 0 else (None, r.stdout)
    if sim == "iverilog":
        r = sh(["iverilog", "-g2005", f"-Ptb_npu_iverilog.N={n}", "-s", "tb_npu_iverilog", "-o", str(build / "tb.vvp"),
                "npu/tb_npu_iverilog.v", "npu/tb_npu.v", str(rtl)])
        return (["vvp", "-n", str(build / "tb.vvp")], None) if r.returncode == 0 else (None, r.stdout)
    d = build / "obj"
    r = sh(["verilator", "--cc", "--exe", "-O2", "-Wall", "-Wno-fatal", f"-GN={n}", "--top-module", "tb_npu",
            "-Mdir", str(d), "-o", "Vtb_npu", "npu/tb_npu.v", str(rtl), str(ROOT / "npu/sim_npu.cpp")])
    if r.returncode == 0:
        r = sh(["make", "-s", "-C", str(d), "-f", "Vtb_npu.mk", "-j", "4"])
    return ([str(d / "Vtb_npu")], None) if r.returncode == 0 else (None, r.stdout)


def run_case(c, sim_cmd, build, stalls, quiet=False):
    """None if the case passes, else what went wrong."""
    d = build / "cases" / c.name
    c.save(d)
    want, mem = c.expect(Engine(c.n, *c.aw))
    for w, words, what in c.checks:
        got = np.array(mem[w:w + len(words)], dtype=np.int64)
        bad = np.nonzero((words != -1) & (got != words))[0]
        if len(bad):
            return f"the reference model's {what} differs from numpy's at word {bad[0]}"
    for stall in stalls:
        out = d / f"out.{stall}.hex"
        out.unlink(missing_ok=True)
        try:
            r = sh(sim_cmd + [f"+mem={d / 'mem.hex'}", f"+cmds={d / 'cmds.hex'}", f"+out={out}", f"+stall={stall}"], timeout=600)
        except subprocess.TimeoutExpired:
            return f"stall {stall}: the simulation did not end"
        m = re.search(r"RESULT npu ops=(\d+)", r.stdout)
        if not m or int(m[1]) != c.ops or not out.exists():
            return f"stall {stall}: no result: {r.stdout[-300:]}"
        got = [l for l in r.stdout.splitlines() if l.startswith(("OP ", "REG "))]
        if len(got) != len(want):
            return f"stall {stall}: {len(got)} reports, {len(want)} expected"
        for line, exp in zip(got, want):
            f = line.split()
            if f[0] == "REG":
                if exp[2] is not None and int(f[2], 16) != exp[2]:
                    return f"stall {stall}: register {f[1]} is {f[2]}, expected {exp[2]:08x}"
                continue
            st = int(f[2].split("=")[1], 16)
            busy, creg, mid = int(f[3].split("=")[1]), int(f[4].split("=")[1]), int(f[5].split("=")[1], 16)
            if mid != (0b001 if busy else exp[1]):
                return f"stall {stall}: command {exp[0]}: CTRL read {mid:03b} in its first cycle"
            if st != exp[1]:
                return f"stall {stall}: command {exp[0]}: status {st:03b}, expected {exp[1]:03b}"
            if busy != creg:
                return f"stall {stall}: command {exp[0]}: CYCLES {creg}, busy {busy} cycles"
            if stall == 0 and exp[2] is not None and busy != exp[2]:
                return f"stall {stall}: command {exp[0]}: {busy} cycles, {exp[2]} expected"
        text = [x for x in out.read_text().splitlines() if x.strip() and not x.startswith("//")]
        unknown = [i for i, x in enumerate(text) if not re.fullmatch(r"[0-9a-fA-F]{8}", x)]
        if unknown:
            return f"stall {stall}: memory word {unknown[0]} is {text[unknown[0]]}"
        words = [int(x, 16) for x in text]
        if words != mem:
            i = next(i for i in range(MEM_WORDS) if words[i] != mem[i])
            return f"stall {stall}: memory word {i} (0x{4 * i:x}) is {words[i]:08x}, expected {mem[i]:08x}"
    return None


def cases_for(n, nrandom, aw=(10, 11, 6)):
    cs = directed_cases(n, aw)
    cs += [shape_case(s, n, aw=aw) for s in range(12)]
    if aw == (10, 11, 6):
        # Two layers need a second block of weights and outputs of several
        # tiles: not with the netlist's small memories.
        cs += [shape_case(100 + s, n, two_layers=True) for s in range(6)]
    cs += [random_case(s, n, aw) for s in range(nrandom)]
    return cs


def run_all(sim, rtl, build, n, cases, stalls=(0, 7), quiet=False, netlist=None):
    cmd, err = build_sim(sim, rtl, build, n, netlist)
    if cmd is None:
        return None, err
    fails = []
    for c in cases:
        e = run_case(c, cmd, build, stalls, quiet)
        if e:
            fails.append(f"{c.name}: {e}")
            if quiet:
                break
    return fails, None


def parse_mutants(path):
    """[(name, what, old, new)]; several - (or +) lines are one fragment."""
    muts = []
    for line in Path(path).read_text().splitlines():
        if line.startswith("== "):
            name, _, what = line[3:].partition(":")
            muts.append([name.strip(), what.strip(), [], []])
        elif line and line[0] in "-+" and muts:
            muts[-1][2 if line[0] == "-" else 3].append(line[1:])
    return [(n, w, "\n".join(o) or None, "\n".join(x) or None) for n, w, o, x in muts]


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--sim", default="both", choices=["verilator", "iverilog", "both"])
    ap.add_argument("--random", type=int, default=20)
    ap.add_argument("--n", type=int, default=8, help="the grid's size")
    ap.add_argument("--mutants", action="store_true")
    ap.add_argument("--match", default="")
    ap.add_argument("--netlist", type=Path, help="a gate-level netlist of the engine (roadmap N2)")
    ap.add_argument("--cells", type=Path, help="with --netlist: the cells' models")
    ap.add_argument("--aw", type=int, nargs=3, metavar=("A", "W", "O"), default=[10, 11, 6],
                    help="the memories' address bits (the netlist's)")
    ap.add_argument("--build", type=Path, help="with --netlist: where to build (default build/npu/netlist)")
    a = ap.parse_args()
    sims = ["verilator", "iverilog"] if a.sim == "both" else [a.sim]
    aw = tuple(a.aw)
    cases = cases_for(a.n, a.random, aw)

    if a.netlist:
        if not a.cells:
            sys.exit("npu_test: --netlist needs --cells")
        fails, err = run_all("verilator", a.netlist, a.build or BUILD / "netlist", a.n, cases,
                             netlist=(a.netlist, a.cells, aw))
        if fails is None:
            print(f"NPU netlist: does not build:\n{err[-3000:]}")
            return 1
        for f in fails:
            print(f"NPU netlist ({a.netlist.name}) FAIL {f}")
        print(f"NPU netlist ({a.netlist.name}, N={a.n}, memories {1 << aw[0]} x {a.n} B, {1 << aw[1]} x {a.n} B, "
              f"{1 << aw[2]} x {4 * a.n} B): {len(cases) - len(fails)} of {len(cases)} cases pass, "
              f"each with the bus granting at once and refusing about half")
        return 1 if fails else 0

    if not a.mutants:
        bad = 0
        for sim in sims:
            fails, err = run_all(sim, ROOT / "npu/npu.v", BUILD / f"{sim}{a.n}", a.n, cases)
            if fails is None:
                print(f"NPU ({sim}): the RTL does not build:\n{err}")
                return 1
            for f in fails:
                print(f"NPU ({sim}, N={a.n}) FAIL {f}")
            bad += len(fails)
            print(f"NPU ({sim}, N={a.n}): {len(cases) - len(fails)} of {len(cases)} cases pass")
        return 1 if bad else 0

    src = (ROOT / "npu/npu.v").read_text()
    muts = [m for m in parse_mutants(ROOT / "tests/npu_mutants.txt") if re.search(a.match, m[0])]
    # Mutants: the quick cases first (directed, shapes, a few random).
    mcases = cases_for(a.n, 6)
    survived = []
    for name, what, old, new in muts:
        if old is None or new is None or src.count(old) != 1:
            print(f"NPU mutant {name}: its line does not occur exactly once in npu/npu.v")
            survived.append(name)
            continue
        d = BUILD / "mutants" / name
        d.mkdir(parents=True, exist_ok=True)
        (d / "npu.v").write_text(src.replace(old, new))
        fails, err = run_all("iverilog" if a.sim == "both" else a.sim, d / "npu.v", d, a.n, mcases, stalls=(0, 7), quiet=True)
        if fails is None:
            print(f"NPU mutant {name}: caught (does not build)")
        elif fails:
            print(f"NPU mutant {name}: caught ({fails[0][:120]})")
        else:
            print(f"NPU mutant {name}: SURVIVED ({what})")
            survived.append(name)
        shutil.rmtree(d / "cases", ignore_errors=True)
    print(f"NPU mutants: {len(muts) - len(survived)} of {len(muts)} caught")
    return 1 if survived else 0


if __name__ == "__main__":
    sys.exit(main())
