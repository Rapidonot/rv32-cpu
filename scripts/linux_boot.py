#!/usr/bin/env python3
"""Boot Linux on the SoC and type at its shell (ROADMAP L1; make linux-boot).

Usage: scripts/linux_boot.py [--on ref|verilator|both|ooo] [--harts 4] [--min-speedup X] [--update] [-v]

Builds everything (scripts/linux_build.py), then boots build/linux/linux.hex
(OpenSBI, the kernel, its initramfs) on the reference model and/or the RTL
of the SoC (Verilator, the core with supervisor mode and four PMP entries as
for the OS, and 32 MiB of RAM, in build/linux/sim_soc), typing the lines of
linux/tests/session.txt the way tb/tb_soc.v types under +uart_idle.

Checked on each:
  - the run ends with RESULT EXIT (the shell's poweroff reaches OpenSBI,
    whose platform sends the SoC's end-of-run byte);
  - the kernel's log has its version line and this machine's model;
  - everything from "Run /init as init process" on, with the kernel's
    timestamps written [<t>], equals linux/tests/session.expected.
--update writes session.expected from the reference model's run instead.
--on ooo runs the out-of-order core (OOO=1) in the same SoC instead, built
in build/linux_ooo, with the session typed at the board's rate
(+uart_pause=2300, as the pipeline's RTL now is too; not part of make
linux-boot).

--harts 4 (ROADMAP X10; make linux-smp): the system built for four harts
(build/linux/linux-smp.hex) on the model with +harts=4 and on the SoC
compiled with SOC_MP=4 (four pipelines; with --on ooo four out-of-order
cores), typing linux/tests/smp.txt against linux/tests/smp.expected. Checked
besides: the kernel's log says it brought up 4 CPUs; and the workload's
line of times ("TIMES <four jobs one after another> <the four at once>",
hundredths of a second from /proc/uptime), which is not compared, gives the
speed-up that is printed and, on the RTL, must be at least --min-speedup.
"""
import argparse
import re
import subprocess
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import linux_build  # noqa: E402
import linux_slip  # noqa: E402
import os_session  # noqa: E402

ROOT = linux_build.ROOT
OUT = linux_build.OUT
TESTS = ROOT / "linux/tests"
OOO_OUT = linux_build.BUILD / "linux_ooo"
IDLE = 2_000_000                # cycles (instructions on the model) of silence after a prompt
# ... and before a line no prompt asks for (^~): only the host's SLIP frame
# (linux_slip.py), which must not come before Linux's link is up, and
# nothing says when it is but the silence after it.
IDLE_UNASKED = 30_000_000
MAX_CYCLES = 400_000_000     # a whole session takes under 100 million on the RTL
VEXTRA = (f"-GSUPERVISOR=1 -GPMP_ENTRIES=4 -GRAM_WORDS={linux_build.RAM_BYTES // 4} "
          f"-GRAM_AW={(linux_build.RAM_BYTES // 4).bit_length() - 1}")


def run(on, hexf, typed, timeout, harts=1):
    args = [f"+hex={hexf}", f"+max_cycles={MAX_CYCLES * harts}", f"+uart_in={typed}",
            f"+uart_idle={IDLE}", "+uart_prompt=$", f"+uart_idle_unasked={IDLE_UNASKED}"]
    if on == "ref":
        cmd = [linux_build.BUILD / "ref/rv32_ref", "+soc=1", "+smode=1", f"+ram={linux_build.RAM_BYTES}"] + args
        if harts > 1:
            cmd.append(f"+harts={harts}")     # the harts in turns, a step each
    elif harts > 1:
        # Typed at the board's rate on either core (see below for the
        # out-of-order core alone). On four pipelines at the testbench's
        # faster rate the first typed line lost bytes: every hart takes the
        # receive interrupt, and the four save their registers over the one
        # data bus, so OpenSBI's read of the byte comes later than the 340
        # cycles to the next one (PROGRESS.md, forty-ninth and fiftieth
        # runs). The UART holds one byte; a board types no faster than this.
        cmd = [(OOO_OUT if on == "ooo" else OUT) / f"mp/soc{harts}/Vtb_soc"] + args + ["+uart_pause=2300"]
    elif on == "ooo":
        # Typed at the board's rate, a character every 2,340 clock cycles,
        # not every 340 as the testbench types otherwise: OpenSBI's receive
        # interrupt takes 293 cycles on this core (157 to its read of the
        # byte), so any SBI call under way when a character arrives loses
        # the next one at the faster rate (docs/OOO.md, "Linux").
        cmd = [OOO_OUT / "sim_soc/Vtb_soc"] + args + ["+uart_pause=2300"]
    else:
        # The pipeline too is typed at the board's rate since Lua came into
        # the image (ROADMAP L2): at the testbench's faster rate the first
        # typed line lost a byte (an SBI call under way when it came, as
        # above; the image's new timing, not a fault of the core).
        cmd = [OUT / "sim_soc/Vtb_soc"] + args + ["+uart_pause=2300"]
    r = subprocess.run([str(c) for c in cmd], capture_output=True, timeout=timeout)
    lines = r.stdout.decode("latin-1").splitlines(keepends=True)
    cut = next((i for i, l in enumerate(lines) if l.startswith("RESULT ")), len(lines))
    return (lines[cut].strip() if cut < len(lines) else "RESULT NONE"), "".join(lines[:cut])


def after_init(output, smp=False):
    """What the system printed from the start of the first process on, with
    the kernel's timestamps (which are not comparable) hidden, and the
    carriage returns put before each newline (by the console's line
    discipline, and again by OpenSBI's putc) taken out. Other carriage
    returns stay, so session.expected is read and written without newline
    translation."""
    at = output.find("Run /init as init process")
    if at < 0:
        return None
    shown = re.sub(r"\r+\n", "\n", output[at:])
    shown = linux_slip.summarize(shown)     # frames sent over SLIP (L2), as lines saying what they carried
    shown = re.sub(r"^TIMES \d+ \d+$", "TIMES <one after another> <at once>", shown, flags=re.M)
    if smp:
        # With several harts the number of the first process depends on
        # how many kernel threads were made before it, which is timing:
        # 47 and 56 on the model, 45 and 54 on four pipelines.
        shown = re.sub(r"^(\r?)starting pid \d+, ", r"\1starting pid <n>, ", shown, flags=re.M)
    return re.sub(r"^\[ *\d+\.\d+\] ", "[<t>] ", shown, flags=re.M)


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--on", choices=["ref", "verilator", "both", "ooo"], default="both")
    ap.add_argument("--harts", type=int, default=1)
    ap.add_argument("--min-speedup", type=float, default=0.0)
    ap.add_argument("--update", action="store_true")
    ap.add_argument("-v", action="store_true")
    a = ap.parse_args()
    hexf = linux_build.build(a.harts)
    smp = a.harts > 1
    subprocess.run(["make", "--no-print-directory", "-s", "ref"], cwd=ROOT, check=True)
    ons = ["ref", "verilator"] if a.on == "both" else [a.on]
    sim = ["sim-mp-soc", f"MPSOC_N={a.harts}"] if smp else ["sim-soc"]
    if "verilator" in ons:
        subprocess.run(["make", "--no-print-directory", "-s", f"BUILD={OUT}", f"VEXTRA={VEXTRA}"] + sim,
                       cwd=ROOT, check=True)
    if "ooo" in ons:
        subprocess.run(["make", "--no-print-directory", "-s", "OOO=1", f"BUILD={OOO_OUT}", f"VEXTRA={VEXTRA}"]
                       + sim, cwd=ROOT, check=True)
    name = "smp" if smp else "session"
    typed = linux_slip.fill(os_session.typed_text((TESTS / f"{name}.txt").read_text()))
    expected = TESTS / f"{name}.expected"
    failed = False
    for on in ons:
        what = {"ref": "reference model", "verilator": "RTL, Verilator",
                "ooo": "out-of-order core's RTL, Verilator"}[on]
        if smp:
            what += f", {a.harts} harts"
        result, output = run(on, hexf, typed, 3 * 3600, a.harts)
        if a.v:
            sys.stdout.write(output)
        problems = []
        if not result.startswith("RESULT EXIT"):
            problems.append(f"the system did not power off: {result}")
        for want in ("Linux version 6.12.0", "Machine model: rv32-cpu SoC"):
            if want not in output:
                problems.append(f"the kernel's log has no '{want}'")
        speedup = ""
        if smp:
            if f"smp: Brought up 1 node, {a.harts} CPUs" not in output:
                problems.append(f"the kernel's log does not say it brought up {a.harts} CPUs")
            t = re.search(r"^TIMES (\d+) (\d+)\r*$", output, flags=re.M)
            if not t or int(t[2]) == 0:
                problems.append("no line of times from the workload")
            else:
                ratio = int(t[1]) / int(t[2])
                speedup = (f"; four jobs one after another {int(t[1]) / 100:.2f} s, at once {int(t[2]) / 100:.2f} s"
                           f" of the system's time: speed-up {ratio:.2f}")
                if on == "ref":
                    speedup += " (the model's time counts instructions of all harts: not a measurement)"
                elif ratio < a.min_speedup:
                    problems.append(f"the workload's speed-up is {ratio:.2f}, below {a.min_speedup}")
        shown = after_init(output, smp)
        if shown is None:
            problems.append("the kernel never ran /init; last output: " + repr(output[-300:]))
        elif a.update and on == "ref":
            expected.write_text(shown, newline="")
        else:
            want = open(expected, newline="").read()
            if shown != want:
                got_l, want_l = shown.splitlines(), want.splitlines()
                i = next((i for i, (g, w) in enumerate(zip(got_l, want_l)) if g != w), min(len(got_l), len(want_l)))
                problems.append(f"differs from {expected.name} at line {i + 1}: got "
                                f"{got_l[i] if i < len(got_l) else None!r}, expected {want_l[i] if i < len(want_l) else None!r}")
        cycles = result.split("cycles=")[-1] if "cycles=" in result else "?"
        unit = "instructions" if on == "ref" else "clock cycles"
        lost = re.search(r"input lost: (\d+) by the UART", output)
        if lost and lost[1] != "0":
            problems.append(f"{lost[1]} typed bytes lost by the UART (overrun)")
        if problems:
            failed = True
            print(f"Linux ({what}): FAILED after {cycles} {unit}")
            for p in problems:
                print("  " + p)
        else:
            print(f"Linux ({what}): booted to the shell, {len(typed.split('|'))} lines typed, powered off; "
                  f"{cycles} {unit}" + speedup
                  + (f" ({expected.name} written)" if a.update and on == "ref" else ""))
    sys.exit(1 if failed else 0)


if __name__ == "__main__":
    main()
