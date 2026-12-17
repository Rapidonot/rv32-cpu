#!/usr/bin/env python3
"""The web page's test (`make web-test`): the page boots the system and works,
and what it shows is what the reference model and the RTL show.

Usage: scripts/web_test.py [--page FILE] [--no-rtl] [--only session|game|race|pictures|compile|digit] [-v]

1. Builds the page (scripts/web_build.py) unless --page names one.
2. Loads it in headless Chromium (scripts/web_test.js) and types
   tests/web_session.txt at it, each line after a prompt or a picture and
   then silence, as the testbench types (tb/tb_soc.v, +uart_idle). The run
   must reach the shell's prompt, carry out every line and end with RESULT
   EXIT, and the page must say that it runs the reference model and not the
   Verilog.
3. Boots the same image and disk (build/web/os.hex, disk.img) on the
   reference model as the command line runs it (build/ref/rv32_ref), the
   same lines typed. The console's text must be the page's, byte for byte,
   and each picture (the framebuffer at a form feed, through the palette)
   must be what the page's canvas held at the same form feed.
   The page's terminal must show the last lines of that text.
4. The same on the RTL of the SoC (Verilator, build/os/sim_soc): the console's
   text must be the page's. (The RTL's pictures against the reference
   model's are `make os-check`'s business: scripts/os_gfx.py.)
5. The buttons (ROADMAP W3): the page is loaded again for each of
   tests/web_game.txt and tests/web_pictures.txt, in which the browser
   clicks a button of the page ("@click", "@press") where the model on the
   command line is typed what the button must type ("@types"); steps 2 and
   3 for each, and the game's keys must be shown beside the picture after
   the game's button and not otherwise. Every button of the page must be
   clicked by one of the sessions. tests/web_compile.txt (part 2) is the
   button that compiles a C program inside the system and runs it; its
   "@expect" lines must be in the console one after another: what the
   compiled program must print. tests/web_digit.txt (part 3) draws
   strokes with the mouse in the page's drawing box ("@draw"), clears it,
   draws a digit and clicks the button that has the neural engine read
   it; the model on the command line is typed the command that
   scripts/web_digit.py computes from the same strokes
   ("@types-drawing").
"""
import argparse
import json
import subprocess
import sys
import tempfile
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import web_build  # noqa: E402
import web_digit  # noqa: E402

ROOT = web_build.ROOT
OUT = web_build.BUILD / "web"
# The page is loaded once for each: name, session, also on the RTL?, whose
# keys are shown under the picture at the end (the element's id: the
# game's, the racer's, or None)? The buttons' sessions (ROADMAP W3) are
# compared with the model only: what they run is on the RTL in make os-check.
# The page's machine has GPU v2 (ROADMAP G2c, step 3): so have the model on
# the command line here (+gpu2=1) and the RTL (build/os2, gpu/rtl/gpu2.v).
RUNS = [("session", "tests/web_session.txt", True, None),
        ("game", "tests/web_game.txt", False, "keys"),
        ("race", "tests/web_race.txt", False, None),
        ("pictures", "tests/web_pictures.txt", False, None),
        ("compile", "tests/web_compile.txt", False, None),
        ("digit", "tests/web_digit.txt", False, None)]
IDLE = 200_000              # as scripts/os_session.py
MAX_CYCLES = 400_000_000


def steps_of(session):
    """The steps of a session for scripts/web_test.js: the bytes typed for
    each line, in the notation of os/tests/sessions (what ref/rv32_ref.c's
    uart_tick does with +uart_idle); "@click ID" is a click on a button of
    the page and a wait until it has typed its commands, "@press ID" the
    click without the wait and "@wait" the wait; the "@types" lines (what a
    button types) are left out."""
    steps = []
    for line in session.splitlines():
        if line.startswith(("##", "@types ", "@expect ")) or line in ("@types-drawing", "@then"):
            continue
        if line.startswith("@draw "):
            steps.append({"draw": stroke_of(line)})
            continue
        if line.startswith("@disabled "):
            steps.append({"disabled": "#" + line.split()[1]})
            continue
        if line.startswith("@click "):
            steps.append({"click": "#" + line.split()[1]})
            continue
        if line.startswith("@press "):
            steps.append({"click": "#" + line.split()[1], "wait": False})
            continue
        if line == "@wait":
            steps.append({"wait": True})
            continue
        if line.startswith("^~"):
            sys.exit("error: ^~ is not supported in the web page's sessions")
        out, i, enter = "", 0, True
        while i < len(line):
            c = line[i]
            if c == "^" and i + 1 < len(line):
                c = line[i + 1]
                i += 2
                if c == ".":
                    enter = False
                    break
                out += "\x7f" if c == "?" else c if c in "^|" else chr(ord(c) & 0x1f)
            else:
                out += c
                i += 1
        steps.append(out + ("\n" if enter else ""))
    return steps


def stroke_of(line):
    """The points of an "@draw x,y x,y ..." line."""
    return [[int(v) for v in p.split(",")] for p in line.split()[1:]]


def command_line(session):
    """The same session for the model on the command line: the clicks left
    out, what the buttons type put in their place. "@types-drawing" is
    what the drawing box's button must type for the strokes drawn
    ("@draw") since the box was last cleared (a click on b-clear), computed
    by scripts/web_digit.py."""
    lines, strokes = [], []
    for l in session.splitlines():
        if l.startswith("@draw "):
            strokes.append(stroke_of(l))
        elif l.split() == ["@press", "b-clear"] or l.split() == ["@click", "b-clear"]:
            strokes = []
        elif l == "@types-drawing":
            lines.append(web_digit.command(strokes))
        elif l.startswith("@types "):
            lines.append(l[len("@types "):])
        elif not l.startswith(("@click ", "@press ", "@expect ", "@disabled ")) and l not in ("@wait", "@then"):
            lines.append(l)
    return "\n".join(lines) + "\n"


def pictures_of(prefix):
    """The reference model's pictures (+frames) as the page keeps them:
    rrggbb per pixel, each 4-bit colour channel c shown as c * 17."""
    pics = []
    for f in sorted(prefix.parent.glob(prefix.name + "*.fb")):
        lines = f.read_text().split("\n")
        pal = [int(p, 16) for p in lines[0].split()[1:]]
        rgb = ["%02x%02x%02x" % (((p >> 8) & 15) * 17, ((p >> 4) & 15) * 17, (p & 15) * 17) for p in pal]
        pics.append("".join(rgb[int(ch, 16)] for row in lines[1:121] for ch in row))
    return pics


def one(name, page, session, hexf, disk, rtl, keys, verbose):
    """One load of the page with one session; the problems found."""
    import run_os  # noqa: E402  (after web_build has set OS_OUT)
    import os_session  # noqa: E402
    steps = steps_of(session)
    clicks = [s["click"][1:] for s in steps if isinstance(s, dict) and "click" in s]
    failed = []

    with tempfile.TemporaryDirectory() as tmp:
        tmp = Path(tmp)
        (tmp / "steps.json").write_text(json.dumps(steps))
        r = subprocess.run(["node", str(ROOT / "scripts/web_test.js"), str(page), str(tmp / "steps.json"),
                            str(tmp / "page.json")],
                           capture_output=True, text=True, timeout=600)
        try:
            got = json.loads((tmp / "page.json").read_text())
        except (OSError, ValueError):
            sys.exit("web test: FAILED, the browser test printed nothing usable\n" + r.stdout[-2000:] + r.stderr[-2000:])
        shown = got.get("shown") or ""
        if verbose:
            sys.stdout.write(os_session.visible(shown) + "\n")
        if not got["ok"]:
            failed.append(f"in the browser: {got['error']} {got['errors']}; last shown: {shown[-300:]!r}")
        if not (got.get("result") or "").startswith("RESULT EXIT"):
            failed.append(f"the page's run did not end with RESULT EXIT: {got.get('result')}")
        banner = " ".join((got.get("banner") or "").split())
        if "runs the reference model, not the Verilog" not in banner:
            failed.append("the page does not say that it runs the reference model and not the Verilog")
        if "$ " not in shown:
            failed.append("the page never showed the shell's prompt")
        for box, what in (("keys", "the game's"), ("keys3d", "the racer's")):
            if bool(got.get(box)) != (keys == box):
                failed.append(f"{what} keys are " + ("not shown beside the picture after the click on its button"
                                                     if keys == box else "shown though its button was not the one clicked"))
        # What the session says the console must hold ("@expect"): those
        # lines, one after another; "@then" between two groups: the second
        # somewhere after the first.
        have = shown.replace("\f", "").replace("\r", "").split("\n")
        groups, at = [[]], 0
        for l in session.splitlines():
            if l.startswith("@expect "):
                groups[-1].append(l[len("@expect "):])
            elif l == "@then":
                groups.append([])
        for expect in [g for g in groups if g]:
            found = next((i for i in range(at, len(have)) if have[i:i + len(expect)] == expect), None)
            if found is None:
                first = have.index(expect[0], at) if expect[0] in have[at:] else None
                failed.append(f"the console does not hold the session's {len(expect)} expected lines one after another; "
                              + (f"after {expect[0]!r} it has {have[first + 1:first + len(expect)]}" if first is not None
                                 else f"it has no line {expect[0]!r}" + (f" after line {at}" if at else "")))
                break
            at = found + len(expect)
        # The terminal: with no escape sequences in the session, its rows at
        # the end are the last lines of the text (the form feeds draw nothing).
        # A line longer than the terminal's 80 columns goes on in the next row.
        lines = [l[i:i + 80] for l in shown.replace("\f", "").split("\n") for i in range(0, max(len(l), 1), 80)]
        want_screen = (lines[-24:] + [""] * 24)[:24]
        if [l.rstrip() for l in want_screen] != got.get("screen"):
            failed.append(f"the page's terminal shows {got.get('screen')}, expected {want_screen}")
        print(f"web page, {name}: {len(clicks)} clicks, {sum(isinstance(s, str) for s in steps)} lines typed, "
              f"{len(got.get('pictures') or [])} pictures, {shown.count(chr(10))} lines shown; {got.get('status')}")

        typed = os_session.typed_text(command_line(session))
        prefix = tmp / "ref."
        result, output = run_os.run(hexf, "ref", typed, MAX_CYCLES, web_build.RAM, disk, tmp / "ref.img",
                                    idle=IDLE, prompts="$\f", idle_unasked=IDLE, frames=prefix, gpu2=True)
        problems = run_os.compare(shown, output) if shown != output else []
        if not result.startswith("RESULT EXIT"):
            problems.append(f"it did not shut down: {result}")
        pics, page_pics = pictures_of(prefix), got.get("pictures") or []
        if len(pics) != len(page_pics):
            problems.append(f"{len(pics)} pictures, the page has {len(page_pics)}")
        for i, (want, have) in enumerate(zip(pics, page_pics)):
            if want != have:
                bad = sum(want[j:j + 6] != have[j:j + 6] for j in range(0, len(want), 6))
                problems.append(f"picture {i}: {bad} of {160 * 120} pixels differ from the page's")
        if not pics and "@expect " not in session:
            problems.append("the session took no pictures and expects no lines")
        for p in problems:
            failed.append(f"against the reference model on the command line: {p}")
        print(f"  reference model: {result}; console {'equal' if shown == output else 'DIFFERENT'}, "
              f"{len(pics)} pictures compared with the page's canvas")

        if rtl:
            result, output = run_os.run(hexf, "verilator", typed, MAX_CYCLES, web_build.RAM, disk,
                                        tmp / "rtl.img", idle=IDLE, prompts="$\f", idle_unasked=IDLE, gpu2=True)
            problems = run_os.compare(shown, output) if shown != output else []
            if not result.startswith("RESULT EXIT"):
                problems.append(f"it did not shut down: {result}")
            for p in problems:
                failed.append(f"against the RTL (Verilator): {p}")
            print(f"  RTL (Verilator): {result}; console {'equal' if shown == output else 'DIFFERENT'} to the page's")
    return [f"{name}: {f}" for f in failed], got.get("buttons") or []


LIVE_HOLD_MS = 120_000      # the gas held for two minutes (ROADMAP G2d, "Done when")
LIVE_END = "racer3d: 0 m in 0 steps, 0 laps of 3 done, place 4 of 4"


def live(page, hold_ms=LIVE_HOLD_MS):
    """The race as a person plays it (ROADMAP G2d; scripts/web_race_live.js
    says what is done): the problems found. No picture is compared here: a
    race that runs by itself meets its keys at pictures that depend on the
    browser's speed. What is asked is what must hold at any speed."""
    failed = []
    with tempfile.TemporaryDirectory() as tmp:
        outp = Path(tmp) / "live.json"
        r = subprocess.run(["node", str(ROOT / "scripts/web_race_live.js"), str(page), str(outp), str(hold_ms)],
                           capture_output=True, text=True, timeout=900)
        try:
            got = json.loads(outp.read_text())
        except (OSError, ValueError):
            sys.exit("web test: FAILED, the browser's race printed nothing usable\n" + r.stdout[-2000:] + r.stderr[-2000:])
    if not got["ok"]:
        failed.append(f"in the browser: {got['error']} {got['errors']}; last shown: {(got.get('shown') or '')[-200:]!r}")
    grid, tap, hold, again = ((got.get(k) or {}) for k in ("grid", "tap", "hold", "again"))
    if not got.get("keys3d"):
        failed.append("the racer's keys are not shown beside the picture after the click on its button")
    if grid and grid["after"] != grid["before"]:
        failed.append(f"on the grid, before any key, {grid['after'] - grid['before']} pictures came: the race did not wait")
    if tap and tap["after"] - tap["before"] < 40:
        failed.append(f"after one tap of the gas and no key since, only {tap['after'] - tap['before']} pictures came in "
                      f"{tap['ms']} ms: the race does not run by itself")
    if hold:
        # What the console got since the command: the request for the keys'
        # letting go and form feeds, nothing else (no prompt, no w at a shell).
        since = hold["since"].replace("\r", "")
        if not since.startswith("racer3d\n\x1b[?77h") or since[len("racer3d\n\x1b[?77h"):].strip("\f"):
            failed.append(f"with the gas held for {got['hold_ms']} ms the console shows more than pictures: {since[:40]!r} ... {since.strip(chr(12))[-120:]!r}")
        if not hold["up"]:
            failed.append("with the gas held the program no longer has the terminal")
        if hold["draws"] < 100:
            failed.append(f"the page drew its screen only {hold['draws']} times while the gas was held")
        if hold["unlike"]:
            failed.append(f"in {hold['unlike']} of the {hold['draws']} times the page drew its screen while the gas was held, "
                          "the screen was not the picture at the last form feed: a half-drawn picture was shown")
    elif got["ok"]:
        failed.append("no report of the two minutes of gas")
    if again and (again["came"] < 1 or again["after"] != again["before"]):
        failed.append(f"after r: {again['came']} pictures, then {again['after'] - again['before']} more with no key "
                      "(wanted: the grid's picture, and then the race waits)")
    after = (got.get("after") or "").replace("\r", "").replace("\f", "")
    if got["ok"] and after != "racer3d\n\x1b[?77h\x1b[?77l" + LIVE_END + "\n$ ":
        failed.append(f"after r and q the console holds {after[-150:]!r}, wanted the racer's last line {LIVE_END!r} and the prompt")
    if got.get("up_after"):
        failed.append("after q the page still takes the program to want the keys' letting go")
    if got["ok"] and not (got.get("result") or "").startswith("RESULT EXIT"):
        failed.append(f"the page's run did not end with RESULT EXIT: {got.get('result')}")
    if hold and tap:
        print(f"web page, live race: on the grid {grid.get('after')} picture(s) and no more in 3 s; one tap, then "
              f"{tap['after'] - tap['before']} pictures in {tap['ms']} ms with no key; gas held {got['hold_ms'] // 1000} s: "
              f"{hold['pictures']} pictures, the screen drawn {hold['draws']} times, {hold['unlike']} of them not a whole picture; "
              f"r, q, exit; {got.get('status')}")
    return [f"live: {f}" for f in failed]


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--page", help="test this page instead of building one")
    ap.add_argument("--no-rtl", action="store_true", help="leave out the RTL")
    ap.add_argument("--only", help="one of: " + ", ".join(n for n, *_ in RUNS) + ", live")
    ap.add_argument("--hold-ms", type=int, default=LIVE_HOLD_MS, help="how long the live race's gas is held")
    ap.add_argument("-v", action="store_true")
    a = ap.parse_args()
    if a.page:
        page = Path(a.page).resolve()
    else:
        web_build.build(OUT)
        page = OUT / "index.html"
    hexf, disk = OUT / "os.hex", OUT / "disk.img"
    failed, clicked, buttons = [], set(), []
    for name, path, rtl, keys in RUNS:
        if a.only and a.only != name:
            continue
        session = (ROOT / path).read_text()
        f, buttons = one(name, page, session, hexf, disk, rtl and not a.no_rtl, keys, a.v)
        failed += f
        clicked |= {s["click"][1:] for s in steps_of(session) if isinstance(s, dict) and "click" in s}
    # The race's button (ROADMAP G2d): the race as a person plays it.
    if not a.only or a.only == "live":
        failed += live(page, a.hold_ms)
        clicked.add("b-race")
    # No button without its test (ROADMAP W3: a button is on the page only
    # when its part works).
    if not a.only and set(buttons) != clicked:
        failed.append(f"the page's buttons are {sorted(buttons)}, the sessions click {sorted(clicked)}")

    for f in failed:
        print("  " + f)
    print("web test: " + ("FAILED" if failed else "passed"))
    sys.exit(1 if failed else 0)


if __name__ == "__main__":
    main()
