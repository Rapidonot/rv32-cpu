#!/usr/bin/env python3
"""Sessions at the operating system's shell: boot it, type, compare.

Usage: scripts/os_session.py [--on ref|verilator|iverilog] [--only NAME[,NAME...]]
                             [--update] [--fail-fast] [-v]

The system is built with os/user/init.c as its first process and a disk
that holds the programs of os/bin in /bin and the files of os/tests/disk.
For every os/tests/sessions/NAME.txt it is booted afresh, on the reference
model or on the RTL of the SoC, and the lines of the file are typed at it
the way tb/tb_soc.v describes under +uart_idle: each line when the system
has printed a prompt (a '$', or the bell the editor rings for a key that
means nothing to it: ^T at the end of a line typed at the editor makes
the next line wait until the editor has dealt with this one) and then been
silent for IDLE clock cycles (IDLE_UNASKED for a
line that no prompt asks for: silence is then the only sign that the
program is ready, and starting three programs from the disk takes the RTL
half a million cycles). In a session file

    ^X     is the control character (^C, ^D, ^[ for escape, ^? for delete);
           ^^ is a '^'
    ^.     at the end of a line: no Enter after it
    ^~     at the start of a line: type it after the silence even though no
           prompt was printed (for typing at cat, or control-C at sleep)
    ##     at the start of a line: a comment, not typed

Three things are checked:
  - everything the console showed equals NAME.expected, in which the
    escape character is written <ESC> (and <n> stands for any number);
  - if NAME.screens exists: what the editor's screen showed each time
    before it was left, worked out from its escape sequences, equals it;
  - the system shut down (the session ends with exit) and the disk it left
    is consistent without repairs (scripts/osfs.py).

--update writes NAME.expected and NAME.screens from this run instead of
comparing: for a new session, to be read before it is believed.
"""
import argparse
import re
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import osfs  # noqa: E402
import run_os  # noqa: E402

IDLE = 200_000          # clock cycles of silence after a prompt before a line is typed
IDLE_UNASKED = 3_000_000    # ... and before a line that no prompt asked for (^~)
DISK_BLOCKS = 2048      # what the testbench's disk holds
MAX_CYCLES = 400_000_000
ESC = "\x1b"


def typed_text(session):
    """The +uart_in text for the lines of a session file."""
    lines = [l for l in session.splitlines() if not l.startswith("##")]
    return "|".join(l.replace("|", "^|") for l in lines)


def visible(output):
    out = output.replace(ESC, "<ESC>").replace("\r", "<CR>")
    return re.sub(r"[\x00-\x08\x0b-\x1f\x7f]", lambda m: f"<0x{ord(m.group()):02x}>", out)


def shorten(problem, got, want):
    """run_os.compare quotes whole lines, and the editor's are thousands of
    characters long: say where such a line first differs instead."""
    m = re.match(r"line (\d+): ", problem)
    if not m or len(problem) < 400:
        return problem
    n = int(m.group(1)) - 1
    g, w = got.splitlines()[n], want.splitlines()[n]
    at = next((i for i, (a, b) in enumerate(zip(g, w)) if a != b), min(len(g), len(w)))
    lo = max(0, at - 60)
    return f"line {n + 1}, character {at + 1}: got ...{g[lo:at + 60]!r}, expected ...{w[lo:at + 60]!r}"


def screens(output):
    """What the editor's screen showed, each time just before it was cleared
    for good: a list of screens, each a list of lines. Understands what
    os/bin/edit.c sends: clear, cursor position, erase to end of line,
    reverse video on and off."""
    result, grid, row, col = [], None, 0, 0
    i = 0
    while i < len(output):
        m = re.compile(r"\x1b\[([0-9;]*)([A-Za-z])").match(output, i)
        if m:
            args, cmd = m.group(1), m.group(2)
            if cmd == "J":
                # The editor clears twice: when it starts and when it leaves.
                if grid is not None and output.startswith(ESC + "[H", m.end()):
                    result.append(["".join(r).rstrip() for r in grid])
                    grid = None
                else:
                    grid = [[" "] * 160 for _ in range(60)]
            elif cmd == "H" and grid is not None:
                nums = [int(x) for x in args.split(";")] if args else [1, 1]
                row, col = nums[0] - 1, nums[1] - 1
            elif cmd == "K" and grid is not None:
                grid[row][col:] = [" "] * (160 - col)
            i = m.end()
            continue
        c = output[i]
        i += 1
        if grid is None:
            continue
        if c == "\n":
            row, col = row + 1, 0
        elif c >= " " and row < 60 and col < 160:
            grid[row][col] = c
            col += 1
    return result


def screens_text(scr):
    out = []
    for n, s in enumerate(scr):
        while s and not s[-1]:
            s = s[:-1]
        out.append(f"==== screen {n + 1} ====")
        out += s
    return "\n".join(out) + "\n"


def run_session(name, hexf, disk, on, update=False, verbose=False, tests=None, ram=run_os.DEFAULT_RAM,
                max_cycles=MAX_CYCLES, text=None, any_size=False, timeout=3000):
    """A list of problems; empty if the session went as expected. tests: the
    directory of NAME.txt and NAME.expected (scripts/os_lua_test.py has its
    own); text: the session itself, if it is not in NAME.txt; any_size: the
    expected file is to do for machines with other amounts of RAM and disk."""
    tests = tests or run_os.OS / "tests/sessions"
    typed = typed_text(text if text is not None else (tests / f"{name}.txt").read_text())
    dout = hexf.parent / f"session.{name}.{on}.img"
    result, output = run_os.run(hexf, on, typed, max_cycles, ram, disk, dout, idle=IDLE,
                                prompts="$", idle_unasked=IDLE_UNASKED, timeout=timeout)
    if verbose:
        sys.stdout.write(visible(output))
    problems = []
    if not result.startswith("RESULT EXIT"):
        problems.append(f"the system did not shut down: {result}")
    shown, scr = visible(output), screens_text(screens(output))
    exp, expscr = tests / f"{name}.expected", tests / f"{name}.screens"
    if update:
        # The number of free pages depends on the size of the kernel image.
        shown = re.sub(r"\d+ pages free", "<n> pages free", shown, count=1)
        if any_size:
            shown = re.sub(r"\d+ KiB of RAM", "<n> KiB of RAM", shown, count=1)
            shown = re.sub(r"disk: \d+ blocks", "disk: <n> blocks", shown, count=1)
        exp.write_text(shown)
        if screens(output):
            expscr.write_text(scr)
    else:
        want = run_os.expected_text(exp.read_text())
        problems += [shorten(p, shown, want) for p in run_os.compare(shown, want)]
        if expscr.exists() and scr != expscr.read_text():
            got, want = scr.splitlines(), expscr.read_text().splitlines()
            at = next((i for i, (g, w) in enumerate(zip(got, want)) if g != w), min(len(got), len(want)))
            problems.append(f"the editor's screens differ at line {at + 1} of {expscr.name}: got "
                            f"{got[at] if at < len(got) else None!r}, expected {want[at] if at < len(want) else None!r}")
    if dout.exists():
        fs_problems, repairs, _ = osfs.fsck(dout.read_bytes())
        problems += [f"the disk afterwards: {p}" for p in (fs_problems + repairs)[:3]]
    elif result.startswith("RESULT EXIT"):
        problems.append("the simulator wrote no disk")
    cycles = result.split("cycles=")[-1] if "cycles=" in result else "?"
    return problems, cycles, len(typed), output


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--on", choices=["ref", "verilator", "iverilog"], default="ref")
    ap.add_argument("--only", default="")
    ap.add_argument("--update", action="store_true")
    ap.add_argument("--fail-fast", action="store_true")
    ap.add_argument("-v", action="store_true")
    ap.add_argument("--rcc", help="compile os/bin with this rcc (scripts/cc_os_test.py)")
    ap.add_argument("--rcc-skip", default="", help="programs left to gcc with --rcc, comma-separated")
    a = ap.parse_args()

    try:
        if a.rcc:
            hexf, _ = run_os.build("init", out=run_os.OUTDIR / "init-rcc", rcc=a.rcc,
                                   rcc_skip=[x for x in a.rcc_skip.split(",") if x])
        else:
            hexf, _ = run_os.build("init")
    except run_os.BuildError as e:
        sys.exit(f"error: {e}")
    diskdir = run_os.OS / "tests/disk"
    extra = {}
    for p in sorted(diskdir.rglob("*")):
        extra["/" + str(p.relative_to(diskdir))] = None if p.is_dir() else p.read_bytes()
    disk = run_os.build_disk(hexf, DISK_BLOCKS, extra, tests=False)

    names = sorted(p.stem for p in (run_os.OS / "tests/sessions").glob("*.txt"))
    if a.only:
        names = [n for n in names if n in a.only.split(",")]
    if not names:
        sys.exit("error: no sessions")
    what = {"ref": "reference model", "verilator": "RTL, Verilator", "iverilog": "RTL, Icarus"}[a.on]
    failed = 0
    for name in names:
        problems, cycles, nchars, _ = run_session(name, hexf, disk, a.on, a.update, a.v)
        if problems:
            failed += 1
            print(f"OS session {name} ({what}): FAILED")
            for p in problems:
                print("  " + p)
            if a.fail_fast:
                break
        else:
            print(f"OS session {name} ({what}): {'written' if a.update else 'as expected'}, {nchars} characters "
                  f"typed, {cycles} {'instructions' if a.on == 'ref' else 'clock cycles'}")
    sys.exit(1 if failed else 0)


if __name__ == "__main__":
    main()
