#!/usr/bin/env python3
"""The operating system's mixed workload on machines with fast cores and small ones.

Usage: scripts/os_pe.py [--on ref|verilator] [--machines 4,4b2,4b4] [--interleave 0,1,2]
                        [--min-share X] [--min-waiters X] [--max-mixed Y]
       scripts/os_pe.py --view [--on ref|verilator] [--machines 4b2] [--interleave 0,1,2]
                        [--min-share X] [--min-waiters X]   (the command `pe`: at the end)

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

--view: the command `pe` of os/bin (os/bin/pe.c) typed at the shell
instead, in a system booted from the disk: `pe -l`, and on the model
`pe` as well (its pictures drawn in place). It runs the same workload
twice, with the scheduler blind to the kinds and then aware of them, and
draws what is on each core while it runs. Checked: every picture has a
line for each core, with the kind the machine has there; there are at
least --min-pictures of them in each run; the results are the same in
both runs; in the aware run the shares as above, from the kernel's counts,
and of the times a picture showed a busy process, the share on a fast
core at least --min-share too; in the blind run the busy processes' share
on fast cores at least --min-gap below the aware run's (or the switch
does nothing); the last line's ratio is that of the two
times printed. The times themselves are printed and not judged (on the
model they mean nothing).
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


def parse_view(text, n, big, a, judged):
    """The runs of one `pe` in what the console showed (pictures one below
    the other: in-place ones already unrolled). Returns (problems, runs),
    runs a list of dicts."""
    problems, runs, cur = [], [], None
    lines = text.splitlines()
    i = 0
    while i < len(lines):
        l = lines[i]
        m = re.fullmatch(r"(scheduler (?:blind to|aware of) the kinds|one kind of core):", l)
        if m:
            cur = {"what": m.group(1), "pictures": 0, "on": [0, 0], "turns": {}, "ticks": None, "results": None}
            runs.append(cur)
        elif cur is not None and l.startswith("core 0 "):
            block = lines[i:i + n]
            for h, b in enumerate(block):
                kind = "-" if not 0 < big < n else "P" if h < big else "E"
                m = re.fullmatch(rf"core {h} {re.escape(kind)}: (idle|pe|pid \d+|busy [12]|waiter [1-4])", b)
                if not m:
                    problems.append(f"{cur['what']}, picture {cur['pictures'] + 1}: line {h + 1} is {b!r}")
                    return problems, runs
                if m.group(1).startswith("busy"):
                    cur["on"][0 if h < big else 1] += 1
            names = [b.split(": ")[1] for b in block]
            twice = [x for x in set(names) if x not in ("idle",) and names.count(x) > 1]
            if twice or len(block) < n:
                problems.append(f"{cur['what']}, picture {cur['pictures'] + 1}: {twice[0] if twice else 'cut short'} "
                                f"{'on two cores at once' if twice else ''}")
            cur["pictures"] += 1
            i += n
            continue
        elif cur is not None:
            m = re.fullmatch(r"(busy \d|waiter \d): (\d+) turns ended by a tick(?: on P, (\d+) on E)?", l)
            if m:
                cur["turns"][m.group(1)] = (int(m.group(2)), int(m.group(3))) if m.group(3) else (0, int(m.group(2)))
            m = re.fullmatch(r"results: ([0-9a-f ]+)", l)
            if m:
                cur["results"] = m.group(1)
            m = re.fullmatch(r"in the pictures a busy process was on a P core (\d+) times, on an E core (\d+) times", l)
            if m and [int(m.group(1)), int(m.group(2))] != cur["on"]:
                problems.append(f"{cur['what']}: the program counted {m.group(1)} and {m.group(2)} busy processes "
                                f"in its pictures, the pictures show {cur['on'][0]} and {cur['on'][1]}")
            m = re.fullmatch(rf"{re.escape(cur['what'])}: (\d+) ticks", l)
            if m:
                cur["ticks"] = int(m.group(1))
                cur = None
        i += 1
    two = 0 < big < n
    want = ["scheduler blind to the kinds", "scheduler aware of the kinds"] if two else ["one kind of core"]
    if [r["what"] for r in runs] != want:
        problems.append(f"the runs are {[r['what'] for r in runs]}, expected {want}")
        return problems, runs
    for r in runs:
        if r["ticks"] is None or r["results"] is None or len(r["turns"]) != 6:
            problems.append(f"{r['what']}: the run's end is not all there")
            return problems, runs
        if r["pictures"] < a.min_pictures:
            problems.append(f"{r['what']}: {r['pictures']} pictures, fewer than {a.min_pictures}")
    if len({r["results"] for r in runs}) != 1:
        problems.append("the results differ between the runs")
    if two:
        aware = runs[1]
        bf = sum(aware["turns"][k][0] for k in aware["turns"] if k.startswith("busy"))
        bs = sum(aware["turns"][k][1] for k in aware["turns"] if k.startswith("busy"))
        wf = sum(aware["turns"][k][0] for k in aware["turns"] if k.startswith("waiter"))
        ws = sum(aware["turns"][k][1] for k in aware["turns"] if k.startswith("waiter"))
        share = bf / (bf + bs) if bf + bs else 0.0
        wshare = ws / (wf + ws) if wf + ws else 0.0
        seen = aware["on"][0] / sum(aware["on"]) if sum(aware["on"]) else 0.0
        blind = runs[0]
        bbf = sum(blind["turns"][k][0] for k in blind["turns"] if k.startswith("busy"))
        bbs = sum(blind["turns"][k][1] for k in blind["turns"] if k.startswith("busy"))
        bshare = bbf / (bbf + bbs) if bbf + bbs else 0.0
        # A scheduler that is blind does not keep them there: if it did
        # as well as the aware one, the switch does nothing.
        if judged and big >= 2 and n - big >= 2 and bshare > share - a.min_gap:
            problems.append(f"blind: the busy processes' share of turns on fast cores ({bshare:.2f}) is not "
                            f"{a.min_gap} below the aware scheduler's ({share:.2f})")
        if judged and big >= 2:
            if share < a.min_share:
                problems.append(f"aware: the busy processes' share of turns on fast cores ({share:.2f}) is below {a.min_share}")
            if seen < a.min_share:
                problems.append(f"aware: of the busy processes in the pictures, the share on fast cores ({seen:.2f}) "
                                f"is below {a.min_share}")
            if n - big >= 2 and wshare < a.min_waiters:
                problems.append(f"aware: the waiters' share on small cores ({wshare:.2f}) is below {a.min_waiters}")
        m = re.search(r"^blind (\d+) ticks, aware (\d+) ticks: (\d+)\.(\d\d) times as long blind$", text, re.M)
        if not m:
            problems.append("no last line with both times")
        else:
            b, w = int(m.group(1)), int(m.group(2))
            if (b, w) != (runs[0]["ticks"], runs[1]["ticks"]) or (not w) or \
                    int(m.group(3)) * 100 + int(m.group(4)) != (b * 100 + w // 2) // w:
                problems.append(f"the last line ({m.group(0)!r}) is not the two runs' times and their ratio")
    return problems, runs


def view(a):
    """The command `pe` typed at the shell (the module's text, --view)."""
    import os_session
    try:
        hexf, _ = run_os.build("init")
    except run_os.BuildError as e:
        sys.exit(f"error: {e}")
    disk = run_os.build_disk(hexf, os_session.DISK_BLOCKS, {}, tests=False)
    seeds = [int(x) for x in a.interleave.split(",")] if a.on == "ref" else [0]
    machines = a.machines.split(",") if a.machines != "4,4b2,4b4" else ["4b2"]
    failed = False
    for name in machines:
        n, big = machine(name)
        for seed in seeds:
            what = f"the command pe on {name} ({a.on}{f', order {seed}' if seed else ''})"
            # On the model the second pe draws in place.
            cmds = ["pe -l", "pe", "exit"] if a.on == "ref" else ["pe -l", "exit"]
            result, output = run_os.run(hexf, a.on, os_session.typed_text("\n".join(cmds)),
                                        a.max_cycles * (n if a.on == "ref" else 1), run_os.DEFAULT_RAM, disk,
                                        idle=os_session.IDLE, prompts="$", idle_unasked=os_session.IDLE_UNASKED,
                                        harts=n, big=big, interleave=seed)
            if a.capture:
                Path(a.capture).write_text(output)
            problems = []
            if not result.startswith("RESULT EXIT"):
                problems.append(f"the system did not shut down: {result}")
            # One part for each time pe was typed; a picture drawn in place
            # begins by going up over the last one and ends each line by
            # clearing the rest of it.
            parts = re.split(r"^\$ pe(?: -l)?\r?$", output.replace("\r\n", "\n"), flags=re.M)[1:]
            if len(parts) != len(cmds) - 1:
                problems.append(f"pe was typed {len(cmds) - 1} times and its output found {len(parts)} times")
            lines = []
            for k, part in enumerate(parts):
                in_place = k == 1
                ups = len(re.findall(rf"\x1b\[{n}A", part))
                if in_place:
                    part = re.sub(rf"\x1b\[{n}A", "", part).replace("\x1b[K", "")
                if "\x1b" in part:
                    problems.append(f"pe{'' if in_place else ' -l'}: an escape sequence that should not be there")
                p, runs = parse_view(part, n, big, a, judged=True)
                problems += [f"pe{'' if in_place else ' -l'}: {x}" for x in p]
                if in_place and not p and ups != sum(r["pictures"] - 1 for r in runs):
                    problems.append(f"pe: {ups} times up over a picture, expected one for each picture after a run's first")
                if not p:
                    for r in runs:
                        t = "; ".join(f"{k} {v[0]}/{v[1]}" for k, v in sorted(r["turns"].items())) if 0 < big < n else ""
                        lines.append(f"  pe{'' if in_place else ' -l'}, {r['what']}: {r['ticks']} ticks, {r['pictures']} pictures"
                                     + (f", busy processes seen on P {r['on'][0]} times, on E {r['on'][1]}; "
                                        f"turns on P/E: {t}" if t else ""))
                    if len(runs) == 2 and a.on != "ref":
                        lines.append(f"  blind {runs[0]['ticks']} ticks, aware {runs[1]['ticks']}: "
                                     f"{runs[0]['ticks'] / runs[1]['ticks']:.2f} times as long blind")
            if problems:
                failed = True
                print(f"{what}: FAILED\n  " + "\n  ".join(problems[:6]))
                continue
            print(f"{what}: as expected" + ("; the model has no speed: its ticks are not times" if a.on == "ref" else "")
                  + f"; the whole run {result.split('cycles=')[-1]} {'instructions' if a.on == 'ref' else 'clock cycles'}")
            print("\n".join(lines))
    return 1 if failed else 0


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--on", choices=["ref", "verilator"], default="verilator")
    ap.add_argument("--machines", default="4,4b2,4b4")
    ap.add_argument("--interleave", default="0", help="the model's orders of the harts' steps: 0 is in turns")
    ap.add_argument("--min-share", type=float, default=0.0)
    ap.add_argument("--min-waiters", type=float, default=0.0)
    ap.add_argument("--max-mixed", type=float, default=0.0)
    ap.add_argument("--max-cycles", type=int, default=400_000_000)
    ap.add_argument("--view", action="store_true")
    ap.add_argument("--min-pictures", type=int, default=5)
    ap.add_argument("--min-gap", type=float, default=0.15)
    ap.add_argument("--capture", help="with --view: write what the console showed in the last run to this file")
    a = ap.parse_args()
    if a.view:
        sys.exit(view(a))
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
