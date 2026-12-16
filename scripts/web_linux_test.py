#!/usr/bin/env python3
"""Linux in the browser (ROADMAP W2; make web-linux-test).

Usage: scripts/web_linux_test.py [--page FILE] [-v]

1. Builds build/web/linux.html (scripts/web_build.py --linux: the page of
   make web with the L1 image and 32 MiB of RAM) unless --page names one.
2. Loads it in headless Chromium (scripts/web_test.js, as make web-test
   does) and types linux/tests/web.txt at it, each line after the shell's
   prompt and then silence. The run must reach the prompt, carry out
   every line and power off (RESULT EXIT), and the page must say that it
   runs the reference model and not the Verilog.
3. Boots the same image on the reference model as the command line runs
   it (build/ref/rv32_ref, as make linux-boot does), the same lines typed.
   From "Run /init" on, with the kernel's timestamps hidden and carriage
   returns before newlines taken out (scripts/linux_boot.py's after_init),
   the page's console must equal the command line's.

Prints the wall-clock time from loading the page to the first prompt: the
boot time in this browser (headless Chromium, on whatever machine runs it).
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


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--page", help="test this page instead of building one")
    ap.add_argument("-v", action="store_true")
    a = ap.parse_args()
    if a.page:
        page = Path(a.page).resolve()
    else:
        web_build.build_linux(OUT, web_build.build(OUT))
        page = OUT / "linux.html"
    hexf = linux_build.build()
    session = SESSION.read_text()
    steps = web_test.steps_of(session)
    failed = []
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
    boot = f"{times[0] / 1000:.1f} s" if times else "?"
    print(f"web page (Linux): {len(steps)} lines typed; the first prompt {boot} after loading the page; "
          f"{got.get('status')}")

    typed = os_session.typed_text(session)
    result, output = linux_boot.run("ref", hexf, typed, timeout=3600)
    page_text, ref_text = linux_boot.after_init(shown), linux_boot.after_init(output)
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
    print("web Linux test: " + ("FAILED" if failed else "passed"))
    sys.exit(1 if failed else 0)


if __name__ == "__main__":
    main()
