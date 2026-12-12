#!/usr/bin/env python3
"""Where the out-of-order core's cycles go (make ooo-where).

Usage: scripts/ooo_where.py --sim-dir DIR [program ...]

Runs programs of the simulated SoC on a Verilator build of tb/tb_soc.v made
with -DOOO_WHERE (tb/ooo_where.vh: counters read from the core by
hierarchical reference, nothing of the design changed) and prints, for each,
the counters as shares of the clock cycles of what the program times: the
counters are printed each time a read of mcycle retires, and the two
successive readings furthest apart are taken (the benchmarks read it at
both ends of their timed region; compare the count with the program's own). A program
is a name scripts/run_soc.py knows: dhrystone, coremark, rvbench:qsort, ...
Not in the gate, no budgets: it prints what it counts. The program's output
is not compared with anything here (make ooo-bench does that).
"""
import argparse
import subprocess
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import run_soc  # noqa: E402

TEXT = {
    "short": [("flush", "everything was being dropped (or the core halted)"),
              ("athead", "behind an instruction done at the head"),
              ("taken", "behind a jump or a branch predicted taken"),
              ("nofetch", "the fetch unit had no more"),
              ("trap", "an instruction that traps (taken alone)"),
              ("ctl2", "a second branch or jump (one prediction a cycle)"),
              ("rob", "the reorder buffer was full"),
              ("freelist", "no free register"),
              ("iq", "the issue queue was full"),
              ("other", "none of these")],
    "stuck": [("empty", "nothing more in the buffer"),
              ("trap", "a trap"),
              ("load_wait", "a load not yet answered"),
              ("load_head", "a load that is made at the head"),
              ("store_noaddr", "a store whose address has not been taken"),
              ("store_nodata", "a store whose data has not been taken"),
              ("store_behind", "a store with address and data, not at the head (stores retire as the head, one a cycle)"),
              ("store_head", "a store with address and data at the head, not yet written or put into the store buffer"),
              ("notdone", "not executed yet (not a load or store)"),
              ("other", "something else (a second branch to train, a CSR, ...)")],
}
SUB = [("load_operand", "a load waiting for its address register"),
       ("load_ready", "a load ready, not yet answered (this cycle's, or left waiting)"),
       ("load_aside", "a load set aside: its word is on its way with a refill"),
       ("load_underway", "a load taken, its answer not there (the bus, or the cycle of the answer)"),
       ("sa_operand", "a store waiting for its address register"),
       ("sa_ready", "a store whose address register is ready, its address not yet taken by the port"),
       ("sd_operand", "a store (address taken) waiting for what makes its data"),
       ("sd_ready", "a store (address taken) whose data is ready and not yet taken"),
       ("sd_gone", "a store (address taken) out of the queue"),
       ("alu_operand", "an ALU instruction or branch waiting for an operand"),
       ("alu_ready", "an ALU instruction or branch ready (executing in this cycle, or left waiting)"),
       ("md_operand", "a multiplication or division waiting for an operand"),
       ("md_ready", "a multiplication or division ready (starting in this cycle, or left waiting)"),
       ("underway", "taken and not finished (its cycle of execution, the multiplier, the divider)")]
LEFT = [("load", "a load (the port and the second load took others, or it could not be answered)"),
        ("store_addr", "a store's address (the port took something older, or the head had the ports)"),
        ("store_data", "a store's data (one store's data a cycle)"),
        ("alu", "an ALU instruction or branch (three ALUs; branches and jumps on the first only)"),
        ("md", "a multiplication or division")]
PORT = [("any", "something was ready for the memory port"),
        ("head_has", "... and the head had the ports"),
        ("ld2_ready", "a second load was ready"),
        ("ld2_done", "... and was answered"),
        ("ld2_hard", "... not: two words, another page, not plain memory"),
        ("ld2_store_wait", "... not: behind a store it must wait for"),
        ("ld2_store_part", "... not: an older store has part of it"),
        ("ld2_miss", "... not: not in the cache (it would need the bus)"),
        ("ld3", "three or more loads were ready"),
        ("sa", "a store's address was ready"),
        ("sa2", "two or more stores' addresses were ready"),
        ("sa_and_ld", "a store's address and a load were ready"),
        ("left_waiting", "something ready for the port was left waiting"),
        ("sdata", "a store's data was taken")]


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--sim-dir", required=True)
    ap.add_argument("programs", nargs="*", default=["dhrystone", "coremark"])
    a = ap.parse_args()
    for name in a.programs or ["dhrystone", "coremark"]:
        hexf, _ = run_soc.build(run_soc.isa.find_prefix(), name, "rv32im")
        r = subprocess.run([str(Path(a.sim_dir) / "Vtb_soc"), f"+hex={hexf}", "+max_cycles=200000000"],
                           capture_output=True, timeout=3000)
        out = r.stdout.decode("latin-1").splitlines()
        result = next((l for l in out if l.startswith("RESULT ")), "RESULT NONE")
        # One set of counters each time mcycle was read, and one at the end.
        snaps = []
        for l in out:
            f = l.split()
            if f[:1] == ["WHERE"]:
                if f[1] == "cycles":
                    snaps.append({})
                snaps[-1].setdefault(f[1], []).extend(f[2:])
        if not result.startswith("RESULT EXIT") or not snaps:
            sys.exit(f"{name}: {result}" + ("" if snaps else "; no counters"))

        def num(x):
            return x if not x.isdigit() else int(x)
        # The timed region: between the two successive readings of mcycle
        # furthest apart (the whole run if the program never reads it).
        zero = {k: ["0" if x.isdigit() else x for x in v] for k, v in snaps[0].items()}
        pairs = list(zip([zero] + snaps[:-1], snaps)) if len(snaps) < 3 else list(zip(snaps[:-2], snaps[1:-1]))
        lo, hi = max(pairs, key=lambda p: int(p[1]["cycles"][0]) - int(p[0]["cycles"][0]))
        w = {k: [x if not x.isdigit() else str(int(x) - int(y)) for x, y in zip(hi[k], lo[k])] for k in hi}
        cl = ["cycles"] + w["cycles"]
        c = dict(zip(cl[0::2], map(int, cl[1::2])))
        n = c["cycles"]
        bench = next((l for l in out if l.startswith("BENCH ") or l.startswith("Total ticks")), "")

        def pc(x):
            return f"{100 * int(x) / n:5.1f}%"
        print(f"== {name}: {n} cycles between two readings of mcycle, of {snaps[-1]['cycles'][0]} in all"
              f" (the program: {bench.strip() or 'no figure'})")
        print(f"   in the reorder buffer on average {c['rob_sum'] / n:.1f} entries, "
              f"in the issue queue {c['iq_sum'] / n:.1f}; dropping in {pc(c['flush'])} of the cycles")
        ren = list(map(int, w["renamed"]))
        print("   renamed in a cycle   0..4: " + " ".join(pc(x) for x in ren) +
              f"   ({sum(i * x for i, x in enumerate(ren)) / n:.2f} a cycle)")
        print("   offered by the fetch 0..4: " + " ".join(pc(x) for x in w["offered"]))
        ret = list(map(int, w["retired"]))
        print("   retired in a cycle   0..4: " + " ".join(pc(x) for x in ret) +
              f"   ({sum(i * x for i, x in enumerate(ret)) / n:.2f} a cycle)")
        for key, title in (("short", "the group renamed was short of four because"),
                           ("stuck", "the oldest entry that did not retire was")):
            d = dict(zip(w[key][0::2], w[key][1::2]))
            print(f"   {title}:")
            for k, text in TEXT[key]:
                if int(d[k]):
                    print(f"     {pc(d[k])}  {text}")
        d = dict(zip(w["sub"][0::2], w["sub"][1::2]))
        print("   of those, by where the entry was:")
        for k, text in SUB:
            if int(d[k]):
                print(f"     {pc(d[k])}  {text}")
        d = dict(zip(w["left"][0::2], w["left"][1::2]))
        print("   ... and was ready but not the one its unit took in the cycle (left waiting):")
        for k, text in LEFT:
            if int(d[k]):
                print(f"     {pc(d[k])}  {text}")
        if not any(int(d[k]) for k, _ in LEFT):
            print("     never")
        d = dict(zip(w["port"][0::2], w["port"][1::2]))
        print("   the memory port:")
        for k, text in PORT:
            print(f"     {pc(d[k])}  {text}")


if __name__ == "__main__":
    main()
