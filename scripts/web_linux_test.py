#!/usr/bin/env python3
"""Linux in the browser (ROADMAP W2; make web-linux-test).

Usage: scripts/web_linux_test.py [--harts 4] [--page FILE] [-v]

1. Builds both pages of make web (scripts/web_build.py --linux: the
   operating system's, and linux.html with the L1 image and 32 MiB of RAM)
   unless --page names a Linux page.
2. Loads the operating system's page in headless Chromium
   (scripts/web_test.js, as make web-test does), clicks its link "Boot
   Linux on this machine" (ROADMAP W3, part 4), must arrive at linux.html
   (with --page: loads that page itself), and types linux/tests/web.txt
   at it, each line after the shell's
   prompt and then silence. The run must reach the prompt, carry out
   every line and power off (RESULT EXIT), and the page must say that it
   runs the reference model and not the Verilog.
3. Boots the same image on the reference model as the command line runs
   it (build/ref/rv32_ref, as make linux-boot does), the same lines typed.
   From "Run /init" on, with the kernel's timestamps hidden and carriage
   returns before newlines taken out (scripts/linux_boot.py's after_init),
   the page's console must equal the command line's.

4. The link back: linux.html is loaded, its link clicked; the browser
   must arrive at the operating system's page, which must boot to its
   prompt and shut down at `exit`.

Prints the wall-clock time from loading the page to the first prompt: the
boot time in this browser (headless Chromium, on whatever machine runs it).

--harts 4 (ROADMAP W3, part 5): the same for linux4.html, the model with
four harts booting the system of ROADMAP X10. It is reached by the link
"Boot Linux on four cores" of the operating system's page, is typed
linux/tests/web4.txt, and is compared with the command line's model with
+harts=4. Besides: the session's `nproc` must have answered 4; the page
must have shown the boot's progress (its bar, from under a tenth to over
nine tenths, in at least twenty different values); the instructions the
page counted to the first prompt must be within a tenth of
web_build.LINUX4_BOOT, and that must be the figure inside the page (its
bar's) and in its words; and the wait
from arriving to the first prompt must be under three minutes (the
roadmap's limit for having the page at all; printed, with the count).
"""
import argparse
import json
import subprocess
import sys
import tempfile
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import linux_boot  # noqa: E402
import linux_build  # noqa: E402
import os_session  # noqa: E402
import web_build  # noqa: E402
import web_test  # noqa: E402

ROOT = web_build.ROOT
OUT = web_build.BUILD / "web"
SESSION = ROOT / "linux/tests/web.txt"
SESSION4 = ROOT / "linux/tests/web4.txt"
LIMIT_S = 180           # ROADMAP W3, part 5: over this wait, no page for four cores


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--page", help="test this page instead of building one")
    ap.add_argument("-v", action="store_true")
    ap.add_argument("--harts", type=int, default=1, choices=(1, web_build.LINUX4_HARTS))
    a = ap.parse_args()
    smp = a.harts > 1
    name = "linux4.html" if smp else "linux.html"
    link = "#b-linux4" if smp else "#b-linux"
    what = "Linux on four cores" if smp else "Linux"
    if a.page:
        page = Path(a.page).resolve()
    else:
        js = web_build.build(OUT, linux=True)
        web_build.build_linux(OUT, js)
        web_build.build_linux4(OUT, js)
        page = OUT / name
    hexf = linux_build.build(a.harts)
    session = (SESSION4 if smp else SESSION).read_text()
    steps = web_test.steps_of(session)
    failed = []
    followed = not a.page
    if followed:
        # ROADMAP W3, part 4: Linux is reached from the operating system's
        # page by its link, which the browser clicks; and from Linux's page
        # the link back must arrive at a page that boots the operating
        # system and obeys `exit`.
        steps = [{"follow": link, "to": name}] + steps
        with tempfile.TemporaryDirectory() as tmp:
            tmp = Path(tmp)
            (tmp / "steps.json").write_text(json.dumps([{"follow": "#b-os", "to": "index.html"}, "exit\n"]))
            subprocess.run(["node", str(ROOT / "scripts/web_test.js"), str(page), str(tmp / "steps.json"),
                            str(tmp / "page.json")], capture_output=True, text=True, timeout=600)
            try:
                back = json.loads((tmp / "page.json").read_text())
            except (OSError, ValueError):
                back = {"ok": False, "error": "the browser test printed nothing usable"}
        text = back.get("shown") or ""
        if not back.get("ok") or not (back.get("result") or "").startswith("RESULT EXIT") or \
                "rv32 kernel" not in text or "$ exit" not in text:
            failed.append(f"the link back from Linux's page: {back.get('error')}; result {back.get('result')}; "
                          f"last shown: {text[-200:]!r}")
        print(f"web page ({what}): its link back arrives at the operating system's page, which boots and obeys exit: "
              + ("no" if failed else "yes"))
        page = OUT / "index.html"
    with tempfile.TemporaryDirectory() as tmp:
        tmp = Path(tmp)
        (tmp / "steps.json").write_text(json.dumps(steps))
        r = subprocess.run(["node", str(ROOT / "scripts/web_test.js"), str(page), str(tmp / "steps.json"),
                            str(tmp / "page.json")], capture_output=True, text=True, timeout=3600,
                           env=dict(__import__("os").environ, WEB_TIMEOUT_MS="1800000"))
        try:
            got = json.loads((tmp / "page.json").read_text())
        except (OSError, ValueError):
            sys.exit("web Linux test: FAILED, the browser test printed nothing usable\n" + r.stdout[-2000:] +
                     r.stderr[-2000:])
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
    times = got.get("times") or []
    if smp:
        # ROADMAP W3, part 5: what is asked of the page for four cores.
        boot, bar = got.get("boot") or {}, got.get("bar") or {}
        n, secs = boot.get("n") or 0, (boot.get("ms") or 0) / 1000
        print(f"web page ({what}): {n:,.0f} instructions and {secs:.1f} s from the page's start to the first "
              f"prompt (LINUX4_BOOT is {web_build.LINUX4_BOOT:,}; the limit is {LIMIT_S} s); the bar went from "
              f"{bar.get('first')} to {bar.get('last')} of 1000 in {bar.get('changes')} values")
        if not n:
            failed.append("the page did not see the first prompt")
        elif abs(n - web_build.LINUX4_BOOT) * 10 > web_build.LINUX4_BOOT:
            failed.append(f"the page counted {n:,.0f} instructions to the first prompt: more than a tenth from "
                          f"web_build.LINUX4_BOOT ({web_build.LINUX4_BOOT:,}), which its bar and words use")
        # The figure inside the page, which its bar divides by, and the
        # one in its words (a page built with another figure passed the
        # line above: PROGRESS.md, fifty-ninth run).
        if bar.get("boot") != web_build.LINUX4_BOOT:
            failed.append(f"the page's bar counts against {bar.get('boot')}, not web_build.LINUX4_BOOT")
        if f"{round(web_build.LINUX4_BOOT / 1e6)} million instructions" not in banner:
            failed.append("the page's words do not give web_build.LINUX4_BOOT in millions")
        if secs > LIMIT_S:
            failed.append(f"the wait to the first prompt was {secs:.1f} s: over {LIMIT_S} s (ROADMAP W3, part 5)")
        if bar.get("first") is None or bar["first"] > 100 or bar["last"] < 900 or bar["changes"] < 20:
            failed.append(f"the page did not show the boot's progress from start to end: its bar went {bar}")
        if not bar.get("hidden"):
            failed.append("the bar is still on the page after the first prompt")
        if "$ nproc\n4\n" not in (linux_boot.after_init(shown, True) or ""):
            failed.append("nproc did not answer 4 on the page")
        if f"{a.harts} cores" not in (got.get("footer") or ""):
            failed.append(f"the page's foot does not say {a.harts} cores")
    if followed:        # times[0] is the arrival by the link, times[1] the first line typed
        boot = f"{(times[1] - times[0]) / 1000:.1f} s" if len(times) > 1 else "?"
        print(f"web page ({what}), reached by the link on the operating system's page ({times[0] / 1000:.1f} s "
              f"after that page was loaded): {len(steps) - 1} lines typed; the first prompt {boot} after arriving; "
              f"{got.get('status')}")
    else:
        boot = f"{times[0] / 1000:.1f} s" if times else "?"
        print(f"web page ({what}): {len(steps)} lines typed; the first prompt {boot} after loading the page; "
              f"{got.get('status')}")

    typed = os_session.typed_text(session)
    result, output = linux_boot.run("ref", hexf, typed, timeout=3600, harts=a.harts)
    page_text, ref_text = linux_boot.after_init(shown, smp), linux_boot.after_init(output, smp)
    if not result.startswith("RESULT EXIT"):
        failed.append(f"on the command line it did not power off: {result}")
    if page_text is None or page_text != ref_text:
        pl, rl = (page_text or "").splitlines(), (ref_text or "").splitlines()
        i = next((i for i, (x, y) in enumerate(zip(pl, rl)) if x != y), min(len(pl), len(rl)))
        failed.append(f"the consoles differ at line {i + 1} from /init: page "
                      f"{pl[i] if i < len(pl) else None!r}, command line {rl[i] if i < len(rl) else None!r}")
    print(f"reference model on the command line: {result}; console from /init "
          f"{'equal' if page_text == ref_text else 'DIFFERENT'} to the page's")
    for f in failed:
        print("  " + f)
    print(f"web Linux test{' (four cores)' if smp else ''}: " + ("FAILED" if failed else "passed"))
    sys.exit(1 if failed else 0)


if __name__ == "__main__":
    main()
