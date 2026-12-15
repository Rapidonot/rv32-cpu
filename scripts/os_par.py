#!/usr/bin/env python3
"""The parallel workload (os/user/par.c) on 1, 2 and 4 processors: what it
prints must be os/tests/par.expected on each (the results of the work do
not depend on the number of processors), and the time it reports is the
measurement (docs/MP.md, "The speed-up").

Usage: scripts/os_par.py [--on verilator|ref] [--harts 1,2,4] [--min-compute X] [--min-memory Y] [--min-memory-2 Z] [--where PREFIX]

On the RTL (the SoC of the operating system; with several cores
soc/rv32_soc.v compiled with SOC_MP, `make sim-mp-soc` with the OS's
parameters) a tick is 100,000 clock cycles, and the table printed is the
speed-up: the ticks with one core over the ticks with n. The run fails if
the output is wrong anywhere, or if the speed-up of either kind of work on
the largest number of cores is below --min-compute or --min-memory (the
Makefile gives the measured figures less a margin: a change that makes
several cores slower than they were is caught here), or if, with several
processors, one of the forty short-lived children of the program's last
part had not ended when its parent looked (par.c, prompt(): a processor
with nothing to run takes a new process up at once).

--where PREFIX (the RTL, built with MP_WHERE: `make ooo-mp-where`): the
counters of tb/mp_where.vh, what the shared bus carried in every million
cycles, are written to PREFIX<n>.txt for each number of cores above one,
and the million cycles in which the bus carried most are printed.

--on ref: the reference model, for the output only. Its "ticks" count
instructions of all harts together and say nothing about speed.
"""
import argparse
import re
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import run_os  # noqa: E402


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--on", choices=["ref", "verilator"], default="verilator")
    ap.add_argument("--harts", default="1,2,4")
    ap.add_argument("--min-compute", type=float, default=0.0)
    ap.add_argument("--min-memory", type=float, default=0.0)
    ap.add_argument("--min-memory-2", type=float, default=0.0,
                    help="the least speed-up of the memory part on two cores, when the largest number is "
                         "more than two (the out-of-order cores: an injected bug that the bound on four "
                         "catches by 5 per cent is 6 per cent under this one too)")
    ap.add_argument("--max-cycles", type=int, default=400_000_000)
    ap.add_argument("--where")
    ap.add_argument("--prompt-not-judged", action="store_true",
                    help="print how many of the forty children were prompt and do not fail on it (for "
                         "`make ooo-mp-table` only: with a memory that answers after 30 cycles the way from "
                         "the interrupt to the child's exit is longer than the parent's 10,000 rounds; "
                         "docs/OOO.md, 'The table over the memories')")
    a = ap.parse_args()
    try:
        hexf, _ = run_os.build("par")
    except run_os.BuildError as e:
        sys.exit(f"error: {e}")
    expect = (run_os.OS / "tests/par.expected").read_text()
    harts = [int(x) for x in a.harts.split(",")]
    ticks, failed = {}, False
    for n in harts:
        extra = [f"+mp_where={a.where}{n}.txt"] if a.where and n > 1 and a.on == "verilator" else []
        result, output = run_os.run(hexf, a.on, None, a.max_cycles * (n if a.on == "ref" else 1), run_os.DEFAULT_RAM,
                                    harts=n, extra=extra)
        problems = run_os.compare(output, run_os.expected_text(expect, n))
        if not result.startswith("RESULT EXIT"):
            problems.insert(0, f"the system did not shut down: {result}")
        if problems:
            failed = True
            print(f"par on {n} processor{'s' if n > 1 else ''} ({a.on}): FAILED\n  " + "\n  ".join(problems))
            continue
        t = dict(re.findall(r"^(\w+) took (\d+) ticks$", output, re.M))
        ended = int(re.search(r"^prompt: (\d+) of 40", output, re.M).group(1))
        if n > 1 and ended != 40 and not a.prompt_not_judged:
            # (With one processor the figure means nothing: the child can
            # only run when a tick takes the processor from the parent.)
            failed = True
            print(f"par on {n} processors ({a.on}): FAILED\n  only {ended} of 40 new processes were taken up "
                  f"at once by a processor that had nothing to run")
            continue
        ticks[n] = (int(t["compute"]), int(t["memory"]), result.split("cycles=")[-1])
        print(f"par on {n} processor{'s' if n > 1 else ''} ({a.on}): output as expected; compute {t['compute']} ticks, "
              f"memory {t['memory']} ticks; {ended} of 40 children prompt; the whole run {ticks[n][2]} "
              f"{'instructions' if a.on == 'ref' else 'clock cycles'}")
    if a.where and a.on == "verilator":
        for n in harts:
            f = Path(f"{a.where}{n}.txt")
            if n == 1 or not f.exists():
                continue
            # The interval in which the bus accepted most requests.
            busiest = max(f.read_text().splitlines(), default="",
                          key=lambda l: sum(int(x) for x in re.findall(r" [rw] (\d+)", l)))
            print(f"the shared bus with {n} cores, the busiest million cycles (ending at cycle {busiest.split('  ')[0]}; "
                  f"all of them in {f}):")
            for part in busiest.split("  ")[1:]:
                print("  " + part)
    if a.on == "verilator" and 1 in ticks and not failed:
        for n in harts:
            if n == 1:
                continue
            sc, sm = ticks[1][0] / ticks[n][0], ticks[1][1] / ticks[n][1]
            print(f"speed-up with {n} cores over one: compute {sc:.2f}, memory {sm:.2f}")
            if n == max(harts) and (sc < a.min_compute or sm < a.min_memory):
                print(f"  BELOW the least allowed ({a.min_compute}, {a.min_memory})")
                failed = True
            if n == 2 and n != max(harts) and sm < a.min_memory_2:
                print(f"  BELOW the least allowed on two cores (memory {a.min_memory_2})")
                failed = True
    sys.exit(1 if failed else 0)


if __name__ == "__main__":
    main()
