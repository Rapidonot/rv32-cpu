#!/usr/bin/env python3
"""Run the tests of several harts in tests/mp/ on the reference model, or on
several cores in simulation against it.

Usage: scripts/run_mp.py [--sim ref|verilator|iverilog] [--harts 1,2,4]
                         [--seeds 0:20] [--random A:B] [--only SUBSTR] [-v]

Each tests/mp/*.S is assembled with -DNHARTS=<n> for every n asked for and
run on the model with +harts=<n>: once with the harts taking turns, and once
for every seed with a random interleaving (+interleave=<seed>). Every run
must end with RESULT PASS. With one hart the tests are the same programs
with nobody to share with, and must pass too.

For the first seed the run is made again with +order=<the trace it wrote>:
the model, told the interleaving it has just used, must write the same
trace and RESULT. That is the way a testbench will dictate the order in
which the cores' instructions took effect; this checks that the model
follows it.

With --sim verilator or iverilog the programs run on tb/tb_mp.v (that many
pipelines on one data bus, docs/MP.md): once with every core allowed on the
bus in every cycle and once for every seed with +mix=<seed + 1>, which keeps
a pseudo-random set of cores off the bus in each cycle. Every run must end
with RESULT PASS, and the model, told the order of the run's trace lines
(+order) and where interrupts were taken (+irqlog), must end the same way
with exactly the same trace: every register written, every value loaded,
every SC that failed.

--random A:B adds the random programs of scripts/gen_mp_random.py with seeds
A to B-1, one for each number of harts: on the model with the harts in turns
and one random interleaving, on the cores unmixed and with one mix. They
have no expected outcome but RESULT PASS at the end; what counts is the
trace, which holds every value a hart loaded from the words they share and
every SC's result.

--ooo: the simulators in BUILD hold out-of-order cores (make OOO=1
BUILD=build/ooo sim-mp; docs/OOO.md, "Several of this core"). Their stores
retire into store buffers, so the order of the trace's lines is not the
order in which things took effect: the testbench writes that order itself
(+order_out), with every store's way into and out of its core's buffer, and
the model follows it with a store buffer for every hart (+tso=1). The
model's trace is then in the order of the steps; what is compared is every
hart's own lines, all of them, in their order.

A run's traces are deleted once they have been compared and found equal
(those of a run that failed are kept). MP_FIRST=1 in the environment: stop
at the first program that fails (scripts/run_mutants.py --first sets it: a
core with an injected bug can take every program to its cycle limit, and
the traces of that filled the disk once).
"""
import argparse
import os
import subprocess
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import run_isa_tests as isa  # noqa: E402
import gen_mp_random  # noqa: E402

SRC = isa.ROOT / "tests/mp"
REF = isa.BUILD / "ref/rv32_ref"
MAX = 2000000


def build(prefix, src, n):
    out = isa.BUILD / "mp" / str(n)
    out.mkdir(parents=True, exist_ok=True)
    elf, binf, hexf = (out / (src.stem + ext) for ext in (".elf", ".bin", ".hex"))
    r = subprocess.run([prefix + "gcc", "-march=rv32ima_zicsr_zifencei", "-mabi=ilp32", "-static",
                        "-nostdlib", "-nostartfiles", f"-DNHARTS={n}", f"-I{SRC}", f"-T{isa.LINK}",
                        str(src), "-o", str(elf)], capture_output=True, text=True)
    if r.returncode != 0:
        return None, None, "BUILD_ERROR " + r.stderr.strip()[-300:]
    subprocess.run([prefix + "objcopy", "-O", "binary", str(elf), str(binf)], check=True)
    data = binf.read_bytes()
    data += b"\0" * (-len(data) % 4)
    hexf.write_text("".join(f"{int.from_bytes(data[i:i + 4], 'little'):08x}\n" for i in range(0, len(data), 4)))
    nm = subprocess.run([prefix + "nm", str(elf)], capture_output=True, text=True, check=True)
    tohost = next(l.split()[0] for l in nm.stdout.splitlines() if l.endswith(" tohost"))
    return hexf, tohost[-8:], None


def model(hexf, tohost, n, extra):
    r = subprocess.run([str(REF), f"+hex={hexf}", f"+tohost={tohost}", f"+max_cycles={MAX}",
                        f"+harts={n}"] + extra, capture_output=True, text=True, timeout=300)
    lines = [l for l in r.stdout.splitlines() if l.startswith("RESULT")]
    return lines[-1] if lines else f"NO RESULT (exit {r.returncode})"


OOO = False


def simulate(sim, hexf, tohost, n, mix, t_rtl, irq):
    args = [f"+hex={hexf}", f"+tohost={tohost}", f"+max_cycles={MAX}", f"+trace={t_rtl}", f"+irqlog={irq}",
            f"+mix={mix}"]
    if OOO:
        args.append(f"+order_out={t_rtl}.order")
    if sim == "verilator":
        cmd = [str(isa.BUILD / f"mp/sim{n}/Vtb_mp")] + args
    else:
        cmd = ["vvp", "-n", str(isa.BUILD / f"mp/sim{n}_iverilog/tb.vvp")] + args
    r = subprocess.run(cmd, capture_output=True, text=True, timeout=600)
    lines = [l for l in r.stdout.splitlines() if l.startswith("RESULT")]
    return lines[-1] if lines else f"NO RESULT (exit {r.returncode})"


def rtl(sim, hexf, tohost, n, mix, same_as=None):
    """One run on n cores, then the model in the same order. Returns None or what is wrong."""
    base = hexf.with_suffix(f".{sim}")
    why = rtl_run(sim, hexf, tohost, n, mix, same_as, base)
    if why is None:
        for f in base.parent.glob(base.name + ".*"):
            f.unlink()
    elif os.environ.get("MP_FIRST") == "1":
        print(f"  FAIL {hexf.stem} ({n} harts): mix {mix}: {why}")
        print("Tests of several harts: stopped at the first failure (MP_FIRST=1)")
        sys.exit(1)
    return why


def rtl_run(sim, hexf, tohost, n, mix, same_as, base):
    t_rtl, t_ref, irq = (Path(str(base) + e) for e in (".trace", ".ref.trace", ".irq"))
    res = simulate(sim, hexf, tohost, n, mix, t_rtl, irq)
    if same_as:
        t2, irq2 = Path(str(base) + ".other.trace"), Path(str(base) + ".other.irq")
        res2 = simulate(same_as, hexf, tohost, n, mix, t2, irq2)
        if (res2 != res or t2.read_bytes() != t_rtl.read_bytes() or irq2.read_bytes() != irq.read_bytes() or
                (OOO and Path(str(t2) + ".order").read_bytes() != Path(str(t_rtl) + ".order").read_bytes())):
            return f"{same_as} does not do the same: '{res2}' against '{res}', or another trace"
    if not res.startswith("RESULT PASS"):
        return f"'{res}'"
    order = [f"+order={t_rtl}.order", "+tso=1"] if OOO and n > 1 else [f"+order={t_rtl}"]
    ref = model(hexf, tohost, n, order + [f"+irqlog={irq}", f"+trace={t_ref}"])
    if not ref.startswith("RESULT PASS"):
        return f"the model in the same order: '{ref}'"
    a, b = t_rtl.read_text().splitlines(), t_ref.read_text().splitlines()
    if n == 1:      # the model with one hart writes its lines as it always has, without the hart
        a = [l[2:] for l in a]
    elif OOO:
        # Every hart's own lines, in their order (the two files are in
        # different orders: the header says why).
        if len(a) != len(b):
            return f"the trace has {len(a)} lines and the model's {len(b)}"
        for h in range(n):
            ha, hb = ([l for l in x if l.startswith(f"{h} ")] for x in (a, b))
            if ha != hb:
                k = next((i for i, (x, y) in enumerate(zip(ha, hb)) if x != y), min(len(ha), len(hb)))
                return (f"hart {h}'s trace differs from the model's at its line {k + 1}: "
                        f"'{ha[k] if k < len(ha) else '(ends)'}' against '{hb[k] if k < len(hb) else '(ends)'}'")
        b = a
    if a != b:
        k = next((i for i, (x, y) in enumerate(zip(a, b)) if x != y), min(len(a), len(b)))
        return (f"trace differs from the model's at line {k + 1}: "
                f"'{a[k] if k < len(a) else '(ends)'}' against '{b[k] if k < len(b) else '(ends)'}'")
    if n > 1 and len({l.split()[0] for l in a}) != n:
        return "not every hart is in the trace"
    return None


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--sim", default="ref", choices=["ref", "verilator", "iverilog"])
    ap.add_argument("--same-as", choices=["verilator", "iverilog"],
                    help="every run is also made on this simulator, which must give the same RESULT line "
                         "(the same number of cycles) and the same trace")
    ap.add_argument("--harts", default="1,2,4")
    ap.add_argument("--seeds", default="0:20", help="first:end, the end not included")
    ap.add_argument("--random", default="", metavar="A:B", help="also random programs with these seeds")
    ap.add_argument("--only", default="")
    ap.add_argument("--random-only", action="store_true",
                    help="the random programs of --random and none of tests/mp/*.S")
    ap.add_argument("--ooo", action="store_true", help="the simulators hold out-of-order cores (see above)")
    ap.add_argument("-v", "--verbose", action="store_true")
    a = ap.parse_args()
    global OOO
    OOO = a.ooo
    lo, hi = (int(v) for v in a.seeds.split(":"))
    rlo, rhi = (int(v) for v in a.random.split(":")) if a.random else (0, 0)
    prefix = isa.find_prefix()
    srcs = [] if a.random_only else [s for s in sorted(SRC.glob("*.S")) if a.only in s.stem]
    if not srcs and rlo == rhi:
        sys.exit("error: no tests selected")
    runs = bad = nrand = 0
    for n in (int(v) for v in a.harts.split(",")):
        # The random programs: one per seed and number of harts, each run
        # two ways.
        for seed in range(rlo, rhi):
            src = isa.BUILD / "mp" / str(n) / f"random{seed}.S"
            src.parent.mkdir(parents=True, exist_ok=True)
            src.write_text(gen_mp_random.gen(seed, n, 400))
            hexf, tohost, err = build(prefix, src, n)
            nrand += 1
            failed = [err] if err else []
            if not err and a.sim == "ref":
                for extra in ([], [f"+interleave={seed}"]):
                    runs += 1
                    res = model(hexf, tohost, n, extra)
                    if not res.startswith("RESULT PASS"):
                        failed.append(f"{' '.join(extra) or 'in turns'}: '{res}'")
            elif not err:
                for mix in (0, seed + 1):
                    runs += 1
                    why = rtl(a.sim, hexf, tohost, n, mix, a.same_as)
                    if why:
                        failed.append(f"mix {mix}: {why}")
            if failed:
                bad += 1
                print(f"  FAIL random program {seed} ({n} harts): {failed[0]}")
        for src in srcs:
            hexf, tohost, err = build(prefix, src, n)
            if err:
                print(f"  FAIL {src.stem} ({n} harts): {err}")
                bad += 1
                continue
            failed = []
            if a.sim != "ref":
                for mix in [0] + [s + 1 for s in range(lo, hi)]:
                    runs += 1
                    why = rtl(a.sim, hexf, tohost, n, mix, a.same_as)
                    if why:
                        failed.append(f"mix {mix}: {why}")
                if failed:
                    bad += 1
                    print(f"  FAIL {src.stem} ({n} harts): {failed[0]}" + (f" (and {len(failed) - 1} more)" if len(failed) > 1 else ""))
                elif a.verbose:
                    print(f"  OK   {src.stem} ({n} harts)")
                continue
            ways = [("in turns", [])] + [(f"seed {s}", [f"+interleave={s}"]) for s in range(lo, hi)]
            for name, extra in ways:
                runs += 1
                res = model(hexf, tohost, n, extra)
                if not res.startswith("RESULT PASS"):
                    failed.append(f"{name}: '{res}'")
            # The model follows an order it is given: its own, from a trace.
            if n > 1 and lo < hi:
                runs += 1
                t1, t2 = hexf.with_suffix(".trace"), hexf.with_suffix(".trace2")
                r1 = model(hexf, tohost, n, [f"+interleave={lo}", f"+trace={t1}"])
                r2 = model(hexf, tohost, n, [f"+order={t1}", f"+trace={t2}"])
                if r1 != r2 or t1.read_bytes() != t2.read_bytes():
                    failed.append(f"told the order of seed {lo}, the model did not repeat the run: '{r1}' then '{r2}'")
                elif len({l.split()[0] for l in t1.read_text().splitlines()}) != n:
                    failed.append(f"seed {lo}: not every hart is in the trace")
            if failed:
                bad += 1
                print(f"  FAIL {src.stem} ({n} harts): {failed[0]}" + (f" (and {len(failed) - 1} more)" if len(failed) > 1 else ""))
            elif a.verbose:
                print(f"  OK   {src.stem} ({n} harts)")
    rnd = f" and {nrand} random ones" if nrand else ""
    if a.sim == "ref":
        print(f"Tests of several harts (reference model; harts {a.harts}; in turns and seeds {lo} to {hi - 1}): "
              f"{len(srcs)} programs{rnd}, {runs} runs, {bad} programs failed")
    else:
        same = f", and {a.same_as} cycle for cycle" if a.same_as else ""
        print(f"Tests of several harts ({'out-of-order cores, ' if OOO else ''}{a.sim} vs ref{same}, traces compared; cores {a.harts}; unmixed and mixes {lo + 1} to {hi}): "
              f"{len(srcs)} programs{rnd}, {runs} runs, {bad} programs failed")
    sys.exit(1 if bad else 0)


if __name__ == "__main__":
    main()
