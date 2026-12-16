#!/usr/bin/env python3
"""Run sw/pesoc and sw/mpsoc on the SoC with fast cores and small ones.

Usage: scripts/run_pe_soc.py [--on ref,verilator] [--machines 4b2,2b1]
                             [--seeds A:B] [--min-ratio X] [--max-cycles N] [-v]

Roadmap X11; docs/MP.md, "Fast cores and small cores". A machine <n>b<k>
has n cores of which harts 0 to k-1 are out-of-order cores and the rest
pipelines: on the RTL build/pe/soc<n>b<k> (`make sim-pe-soc`), on the
reference model +harts=n +big=k (the harts in turns, and in a random
order for each seed of --seeds).

sw/pesoc: the output without its TIME lines must be what the machine's
shape says (the register that names the fast cores, the same result of
the same work on every hart, no update of the shared words lost). On the
RTL the TIME lines are judged: every hart the register calls fast must
have done the work in fewer clock cycles than every hart it calls small,
by at least --min-ratio (slowest fast against quickest small), so that
the register is true of the hardware. The model has no speed.

sw/mpsoc, unchanged, on the same machines: its expected output is that of
a machine of one kind with as many cores (interrupts between harts, a
timer for each), whatever the kinds.

Exits non-zero if anything fails.
"""
import argparse
import re
import subprocess
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import run_isa_tests as isa  # noqa: E402
import run_soc  # noqa: E402


def work():
    """sw/pesoc's work(), computed here: the result every hart must print."""
    m = 0xffffffff
    x, total, t = 2463534242, 0, list(range(256))
    for _ in range(20000):
        x ^= x << 13 & m
        x ^= x >> 17
        x ^= x << 5 & m
        i = x % 256
        t[i] = (t[i] * 31 + (x >> 7)) & m
        total = (total + t[i]) & m
    return f"{total:08x}"


WORK = work()


def split(stdout):
    lines = stdout.decode("latin-1").splitlines(keepends=True)
    cut = next((i for i, l in enumerate(lines) if l.startswith("RESULT ")), len(lines))
    result = lines[cut].strip() if cut < len(lines) else "RESULT NONE"
    return result, lines[:cut]


def pesoc_expected(n, k):
    text = f"pesoc: {n} harts, fast cores {(1 << k) - 1:x}\n"
    for h in range(n):
        text += f"hart {h}: {'fast' if h < k else 'small'}, work {WORK}\n"
    lr = 300 * n * (n + 1) // 2
    return text + f"counter {1000 * n}, by lr/sc {lr}, pair {200 * n} {200 * n}, torn 0, wrong 0\n[exit 0]\n"


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--on", default="ref,verilator")
    ap.add_argument("--machines", default="4b2")
    ap.add_argument("--seeds", default="0:10", help="the model's interleavings: first:end, the end not included")
    ap.add_argument("--min-ratio", type=float, default=1.0,
                    help="the quickest small core's time over the slowest fast core's must be above this")
    ap.add_argument("--max-cycles", type=int, default=20_000_000)
    ap.add_argument("-v", "--verbose", action="store_true")
    a = ap.parse_args()
    lo, hi = (int(x) for x in a.seeds.split(":"))
    prefix = isa.find_prefix()
    failed, runs = [], 0
    for name in a.machines.split(","):
        n, k = (int(x) for x in name.split("b"))
        for prog in ("pesoc", "mpsoc"):
            hexf, _ = run_soc.build(prefix, f"{prog}:{n}", march="rv32ima")
            expected = (pesoc_expected(n, k) if prog == "pesoc"
                        else (run_soc.SW / prog / f"expected.{n}.txt").read_text())
            args = [f"+hex={hexf}"]
            cmds = []
            if "ref" in a.on.split(","):
                ref = [str(isa.BUILD / "ref/rv32_ref"), "+soc=1", f"+ram={run_soc.RAM_BYTES}", f"+harts={n}",
                       f"+big={k}", f"+max_cycles={a.max_cycles * 4}"] + args
                cmds += [(f"{prog} on {name}, the model {' '.join(x) or 'in turns'}", ref + x, False)
                         for x in [[]] + [[f"+interleave={s}"] for s in range(lo, hi)]]
            if "verilator" in a.on.split(","):
                cmds.append((f"{prog} on {name}, verilator",
                             [str(isa.BUILD / f"pe/soc{name}" / "Vtb_soc"), f"+max_cycles={a.max_cycles}"] + args,
                             True))
            for label, cmd, rtl in cmds:
                r = subprocess.run(cmd, capture_output=True, timeout=6000)
                runs += 1
                result, lines = split(r.stdout)
                output = "".join(l for l in lines if not l.startswith("TIME "))
                if a.verbose:
                    sys.stdout.write("".join(lines))
                if not result.startswith("RESULT EXIT"):
                    failed.append(f"{label}: did not reach exit(): {result}\n{''.join(lines)[-400:]}")
                    continue
                if output != expected:
                    failed.append(f"{label}: output differs from expected:\n--- got\n{output}--- expected\n{expected}")
                    continue
                if not (rtl and prog == "pesoc"):
                    continue
                took = {int(h): int(t) for h, t in re.findall(r"^TIME hart (\d+): (\d+)$", "".join(lines), re.M)}
                if sorted(took) != list(range(n)):
                    failed.append(f"{label}: not a TIME line for every hart")
                    continue
                fast = [took[h] for h in range(k)]
                small = [took[h] for h in range(k, n)]
                note = (f"{label}: the work in clock cycles: fast cores {' '.join(map(str, fast))}, "
                        f"small {' '.join(map(str, small))}")
                if fast and small:
                    ratio = min(small) / max(fast) if max(fast) else 0.0
                    note += f"; a small core takes {ratio:.2f} times as long as a fast one"
                    if ratio <= a.min_ratio:
                        failed.append(note + f"\n  FAILED: not above {a.min_ratio}: the harts the register "
                                             "calls fast are not the faster ones")
                        continue
                print(note + f" (the whole run {result.split('cycles=')[-1]} cycles)")
    for f in failed:
        print(f)
    print(f"pe-soc ({a.on}; machines {a.machines}): {runs} runs, {len(failed)} failed")
    sys.exit(1 if failed else 0)


if __name__ == "__main__":
    main()
