#!/usr/bin/env python3
"""The web page's test (`make web-test`): the page boots the system and works,
and what it shows is what the reference model and the RTL show.

Usage: scripts/web_test.py [--page FILE] [--no-rtl] [-v]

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
"""
import argparse
import json
import subprocess
import sys
import tempfile
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import web_build  # noqa: E402

ROOT = web_build.ROOT
OUT = web_build.BUILD / "web"
SESSION = ROOT / "tests/web_session.txt"
IDLE = 200_000              # as scripts/os_session.py
MAX_CYCLES = 400_000_000


def steps_of(session):
    """The bytes typed for each line, in the notation of os/tests/sessions
    (what ref/rv32_ref.c's uart_tick does with +uart_idle)."""
    steps = []
    for line in session.splitlines():
        if line.startswith("##"):
            continue
        if line.startswith("^~"):
            sys.exit("error: ^~ is not supported in tests/web_session.txt")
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


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--page", help="test this page instead of building one")
    ap.add_argument("--no-rtl", action="store_true", help="leave out step 4")
    ap.add_argument("-v", action="store_true")
    a = ap.parse_args()
    if a.page:
        page = Path(a.page).resolve()
    else:
        web_build.build(OUT)
        page = OUT / "index.html"
    import run_os  # noqa: E402  (after web_build has set OS_OUT)
    import os_session  # noqa: E402
    hexf, disk = OUT / "os.hex", OUT / "disk.img"
    session = SESSION.read_text()
    steps = steps_of(session)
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
        if a.v:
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
        # The terminal: with no escape sequences in the session, its rows at
        # the end are the last lines of the text (the form feeds draw nothing).
        lines = shown.replace("\f", "").split("\n")
        want_screen = (lines[-24:] + [""] * 24)[:24]
        if [l.rstrip() for l in want_screen] != got.get("screen"):
            failed.append(f"the page's terminal shows {got.get('screen')}, expected {want_screen}")
        print(f"web page: {len(steps)} lines typed, {len(got.get('pictures') or [])} pictures, "
              f"{shown.count(chr(10))} lines shown; {got.get('status')}")

        typed = os_session.typed_text(session)
        prefix = tmp / "ref."
        result, output = run_os.run(hexf, "ref", typed, MAX_CYCLES, web_build.RAM, disk, tmp / "ref.img",
                                    idle=IDLE, prompts="$\f", idle_unasked=IDLE, frames=prefix)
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
        if not pics:
            problems.append("the session took no pictures")
        for p in problems:
            failed.append(f"against the reference model on the command line: {p}")
        print(f"reference model: {result}; console {'equal' if shown == output else 'DIFFERENT'}, "
              f"{len(pics)} pictures compared with the page's canvas")

        if not a.no_rtl:
            result, output = run_os.run(hexf, "verilator", typed, MAX_CYCLES, web_build.RAM, disk,
                                        tmp / "rtl.img", idle=IDLE, prompts="$\f", idle_unasked=IDLE)
            problems = run_os.compare(shown, output) if shown != output else []
            if not result.startswith("RESULT EXIT"):
                problems.append(f"it did not shut down: {result}")
            for p in problems:
                failed.append(f"against the RTL (Verilator): {p}")
            print(f"RTL (Verilator): {result}; console {'equal' if shown == output else 'DIFFERENT'} to the page's")

    for f in failed:
        print("  " + f)
    print("web test: " + ("FAILED" if failed else "passed"))
    sys.exit(1 if failed else 0)


if __name__ == "__main__":
    main()
