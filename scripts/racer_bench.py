#!/usr/bin/env python3
"""The racer on the RTL: clock cycles a picture, and whose they are.

Usage: scripts/racer_bench.py [--pictures N] [--only os2,os2c1,...] [--docs] [--check] [-j N]

`racer3d --demo N` (os/bin/racer3d.c: the game driving itself, always the
same way, reading no key) on the RTL of the SoC the operating system uses,
in Verilator, with each of four GPUs:

    build/os2     gpu/rtl/gpu2.v              GPU v2, one rasteriser
    build/os2c1   gpu/rtl/gpu_mc.v, 1 core    the same behind the tile binner
    build/os2c2   gpu/rtl/gpu_mc.v, 2 cores
    build/os2c4   gpu/rtl/gpu_mc.v, 4 cores

(`make racer-bench` builds them.) Each is run twice, for 1 picture and for
1 + N, and the difference is taken, so that the boot, the program's start
and its first picture are not in the figures. The testbench counts the
clock cycles in which the GPU's busy bit is set (tb/tb_soc.v, +gpu_bus=1).
For the N pictures:

    cycles a picture     the difference in clock cycles / N
    the GPU's            the difference in busy cycles / N
    the processor's      the rest: the game's geometry and cuts, the
                         kernel's driver copying and checking the list,
                         the console's form feed; the processor waits
                         while the GPU works, so the two add up
    pictures a second    27,000,000 / cycles a picture: the SoC's clock on
                         the board. That the GPUs would run at 27 MHz in
                         an FPGA is an assumption, not a result: none of
                         this has been on a board.

Required (the script fails otherwise): every run shuts the system down;
the console's last line of the game is the same on all four GPUs and is
the reference model's (so the game went the same way on each); two cores
take fewer cycles a picture than one, and four fewer than two.

The default N is 200: a little more than the first lap from the grid,
with the textures affine for pictures 67 to 99 and the bumper camera for
133 to 166 (what --demo does at a third, a half, two thirds and five
sixths of its pictures).

--docs writes the table to docs/racer-bench.md; with --check it must be
what is there (the run is deterministic).
"""
import argparse
import concurrent.futures as cf
import re
import struct
import subprocess
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import os_gfx  # noqa: E402
import os_session  # noqa: E402
import run_os  # noqa: E402

ROOT = run_os.isa.ROOT
BUILD = run_os.isa.BUILD
GPUS = [("os2", "GPU v2 (`gpu2.v`)"), ("os2c1", "`gpu_mc.v`, 1 core"), ("os2c2", "`gpu_mc.v`, 2 cores"),
        ("os2c4", "`gpu_mc.v`, 4 cores")]
CLOCK = 27_000_000
MAX_CYCLES = 1_000_000_000
DOC = ROOT / "docs/racer-bench.md"


def one(sim, hexf, disk_words, pictures):
    """Clock cycles, GPU-busy cycles and the game's last line for one run."""
    typed = os_session.typed_text(f"racer3d --demo {pictures}\nexit\n")
    cmd = [str(BUILD / sim / "sim_soc/Vtb_soc"), f"+hex={hexf}", f"+max_cycles={MAX_CYCLES}",
           f"+uart_idle={os_gfx.IDLE}", "+uart_prompt=$", f"+uart_idle_unasked={os_session.IDLE_UNASKED}",
           f"+disk={disk_words}", f"+uart_in={typed}", "+gpu_bus=1"]
    text = subprocess.run(cmd, capture_output=True, timeout=7200).stdout.decode("latin-1")
    end = re.search(r"RESULT EXIT .*cycles=(\d+)", text)
    busy = re.search(r"GPU BUSY cycles=(\d+)", text)
    said = re.search(r"racer3d: [^\r\n]*", text)
    if not end or not busy or not said:
        sys.exit(f"racer bench: FAILED, {sim} with {pictures} pictures did not end as it should: " + text[-300:])
    return int(end.group(1)), int(busy.group(1)), said.group(0)


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--pictures", type=int, default=200)
    ap.add_argument("--only", default="")
    ap.add_argument("--docs", action="store_true")
    ap.add_argument("--check", action="store_true")
    ap.add_argument("-j", type=int, default=4)
    a = ap.parse_args()
    gpus = [g for g in GPUS if not a.only or g[0] in a.only.split(",")]
    hexf, base = os_gfx.build()
    disk = os_gfx.disk_for("racer", hexf, base)
    words = Path(str(disk) + ".racer_bench.hex")
    words.write_text("".join(f"{w:08x}\n" for (w,) in struct.iter_unpack("<I", Path(disk).read_bytes())))

    # What the game must say at the end: the reference model's line.
    typed = os_session.typed_text(f"racer3d --demo {1 + a.pictures}\nexit\n")
    result, output = run_os.run(hexf, "ref", typed, MAX_CYCLES, run_os.DEFAULT_RAM, disk, hexf.parent / "racer_bench.img",
                                idle=os_gfx.IDLE, prompts="$", idle_unasked=os_session.IDLE_UNASKED, gpu2=True)
    want = re.search(r"racer3d: [^\r\n]*", output)
    if not result.startswith("RESULT EXIT") or not want:
        sys.exit("racer bench: FAILED, the reference model did not run the demo: " + result)
    want = want.group(0)

    with cf.ThreadPoolExecutor(a.j) as pool:
        jobs = {(sim, n): pool.submit(one, sim, hexf, words, n) for sim, _ in gpus for n in (1, 1 + a.pictures)}
        got = {k: j.result() for k, j in jobs.items()}
    failed, rows, per = [], [], {}
    for sim, label in gpus:
        c0, b0, _ = got[sim, 1]
        c1, b1, said = got[sim, 1 + a.pictures]
        if said != want:
            failed.append(f"{sim}: the game ended with {said!r}, on the reference model with {want!r}")
        cyc, busy = (c1 - c0) / a.pictures, (b1 - b0) / a.pictures
        per[sim] = cyc
        rows.append(f"| {label} | {cyc:,.0f} | {busy:,.0f} ({100 * busy / cyc:.0f}%) | {cyc - busy:,.0f} "
                    f"({100 * (cyc - busy) / cyc:.0f}%) | {CLOCK / cyc:.1f} |")
    for few, many in (("os2c1", "os2c2"), ("os2c2", "os2c4")):
        if few in per and many in per and not per[many] < per[few]:
            failed.append(f"{many} takes {per[many]:,.0f} cycles a picture, {few} {per[few]:,.0f}: more cores, not fewer cycles")
    table = "\n".join([f"`racer3d --demo {1 + a.pictures}` on the RTL (Verilator), the {a.pictures} pictures after the first; "
                       f"the game ended with \"{want}\".", "",
                       "| GPU | clock cycles a picture | of them the GPU's | the processor's | pictures a second at 27 MHz |",
                       "|---|---|---|---|---|"] + rows) + "\n"
    print(table, end="")
    for f in failed:
        print("  " + f)
    if a.docs and not failed:
        head = ("# The racer on the RTL\n\nWritten by `scripts/racer_bench.py --docs` (`make racer-bench`); what the "
                "columns mean, and what is\nassumed, is at the top of that script. Nothing here has been on a board.\n\n")
        if a.check:
            if not DOC.exists() or DOC.read_text() != head + table:
                print(f"{DOC.relative_to(ROOT)} is not what this tree measures: run scripts/racer_bench.py --docs")
                failed.append("docs")
        else:
            DOC.write_text(head + table)
    print("racer bench: " + ("FAILED" if failed else "passed"))
    sys.exit(1 if failed else 0)


if __name__ == "__main__":
    main()
