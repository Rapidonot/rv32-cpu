#!/usr/bin/env python3
"""The operating system's mixed workload on machines with fast cores and small ones.

Usage: scripts/os_pe.py [--on ref|verilator] [--machines 4,4b2,4b4] [--interleave 0,1,2]
                        [--min-share X] [--min-waiters X] [--max-mixed Y]

Roadmap X11; docs/MP.md, "Fast cores and small cores". os/user/pe.c as the
first process: two processes that compute and four that mostly wait, at
the same time. A machine is written <n> (n cores of one kind: on the RTL
the pipelines of `make sim-mp-soc`) or <n>b<k> (of n cores the first k are
out-of-order cores and the rest pipelines: `make sim-pe-soc`; <n>b<n> is a
machine of out-of-order cores alone, which the kernel takes for one kind).

Checked on every machine: the console output, whose results must be the
same everywhere. On a machine with two kinds: of the timer ticks that
ended a turn of the busy processes, the share that fell on fast cores,
which must be at least --min-share where there is a fast core for each of
the two (the kernel is to keep them there); and of the waiters' such
ticks the share on small cores, at least --min-waiters where there are two
fast cores and two small or more (with the busy processes on the fast
cores, the small ones are what is left; and a kernel that took every core
for a fast one would otherwise pass).
On the RTL the time in ticks is printed for each machine, and with
--max-mixed the mixed machine's (4b2) may be at most that many times the
time of the machine of fast cores alone (4b4).

The model has no time: its harts take steps in turns (or, with
--interleave, in a random order for each seed), so only the output and
the share are judged there.
"""
import argparse
import re
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import run_os  # noqa: E402


def machine(text):
    n, _, k = text.partition("b")
    return int(n), int(k or 0)


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--on", choices=["ref", "verilator"], default="verilator")
    ap.add_argument("--machines", default="4,4b2,4b4")
    ap.add_argument("--interleave", default="0", help="the model's orders of the harts' steps: 0 is in turns")
    ap.add_argument("--min-share", type=float, default=0.0)
    ap.add_argument("--min-waiters", type=float, default=0.0)
    ap.add_argument("--max-mixed", type=float, default=0.0)
    ap.add_argument("--max-cycles", type=int, default=400_000_000)
    a = ap.parse_args()
    try:
        hexf, _ = run_os.build("pe")
    except run_os.BuildError as e:
        sys.exit(f"error: {e}")
    expect = (run_os.OS / "tests/pe.expected").read_text()
    seeds = [int(x) for x in a.interleave.split(",")] if a.on == "ref" else [0]
    failed, ticks, results = False, {}, set()
    for name in a.machines.split(","):
        n, big = machine(name)
        two = 0 < big < n
        for seed in seeds:
            what = f"pe on {name} ({a.on}{f', order {seed}' if seed else ''})"
            result, output = run_os.run(hexf, a.on, None, a.max_cycles * (n if a.on == "ref" else 1),
                                        run_os.DEFAULT_RAM, harts=n, big=big, interleave=seed)
            problems = run_os.compare(output, run_os.expected_text(expect, n, big))
            if not result.startswith("RESULT EXIT"):
                problems.insert(0, f"the system did not shut down: {result}")
            if problems:
                failed = True
                print(f"{what}: FAILED\n  " + "\n  ".join(problems))
                continue
            results.add("\n".join(re.findall(r"^(?:busy|waiters): .*$", output, re.M)))
            bf, bs = map(int, re.search(r"^busy turns ended by a tick: (\d+) on fast cores, (\d+) on small$",
                                        output, re.M).groups())
            wf, ws = map(int, re.search(r"^waiters' turns ended by a tick: (\d+) on fast cores, (\d+) on small$",
                                        output, re.M).groups())
            took = int(re.search(r"^pe took (\d+) ticks$", output, re.M).group(1))
            ticks[name] = took
            line = f"{what}: output as expected; {took} ticks"
            if two:
                share = bf / (bf + bs) if bf + bs else 0.0
                line += (f"; the busy processes' turns: {bf} on fast cores, {bs} on small ({share:.2f}); "
                         f"the waiters': {wf} and {ws}")
                # (With fewer fast cores than busy processes they take turns there.)
                if big >= 2 and share < a.min_share:
                    line += f"\n  FAILED: the busy processes' share on fast cores is below {a.min_share}"
                    failed = True
                wshare = ws / (wf + ws) if wf + ws else 0.0
                if big >= 2 and n - big >= 2 and wshare < a.min_waiters:
                    line += f"\n  FAILED: the waiters' share on small cores ({wshare:.2f}) is below {a.min_waiters}"
                    failed = True
            else:
                # One kind of core: the kernel counts every tick as a small core's.
                if bf or wf:
                    line += f"\n  FAILED: a machine of one kind, and {bf + wf} ticks counted as a fast core's"
                    failed = True
            line += f"; the whole run {result.split('cycles=')[-1]} {'instructions' if a.on == 'ref' else 'clock cycles'}"
            print(line)
    if len(results) > 1:
        print("FAILED: the results differ between machines")
        failed = True
    if a.on == "verilator" and not failed and "4b2" in ticks and "4b4" in ticks:
        r = ticks["4b2"] / ticks["4b4"]
        print(f"two fast cores and two small take {r:.2f} times as long as four fast"
              + (f", and {ticks['4b2'] / ticks['4']:.2f} times as long as four small" if "4" in ticks else ""))
        if a.max_mixed and r > a.max_mixed:
            print(f"  ABOVE the most allowed ({a.max_mixed})")
            failed = True
    sys.exit(1 if failed else 0)


if __name__ == "__main__":
    main()
