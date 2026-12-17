#!/usr/bin/env python3
"""Build the web page that runs the operating system on the reference model.

Usage: scripts/web_build.py [--out DIR]     (default build/web; `make web`)

Writes DIR/index.html: one self-contained file (no other file, no network)
that can be opened from disk or put on any static web host. In it:

  - the reference model, ref/rv32_ref.c unchanged, compiled to WebAssembly
    by Emscripten through web/ref_web.c (which says what that adds);
  - the operating system's image, built exactly as `make os-check` builds
    it for its sessions (scripts/run_os.py, os/user/init.c first), and the
    disk those sessions boot (the programs of os/bin in /bin and the files
    of os/tests/disk), both gzip-compressed and base64-encoded;
  - web/term.js (a small terminal for the escape sequences the system
    uses) and web/index.html (the page).

Also writes DIR/os.hex and DIR/disk.img, the very image and disk inside the
page, so that scripts/web_test.py can boot the same pair on the RTL.
"""
import argparse
import base64
import gzip
import os
import shutil
import subprocess
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
BUILD = Path(os.environ.get("BUILD", ROOT / "build")).resolve()

EMCC_FLAGS = [
    "-std=c99", "-O2", "-Wall", "-Wextra", "-Werror",
    "-sASYNCIFY", "-sALLOW_MEMORY_GROWTH", "-sMODULARIZE", "-sEXPORT_NAME=RefModel",
    "-sSINGLE_FILE", "-sINVOKE_RUN=0", "-sENVIRONMENT=web",
    "-sEXPORTED_RUNTIME_METHODS=[\"FS\"]",
    "-sEXPORTED_FUNCTIONS=[\"_web_start\",\"_web_key\",\"_web_fb\",\"_web_palette\",\"_web_executed\",\"_web_mtime\",\"_web_rest\"]",
]
# ROADMAP W3, part 5: Linux on four cores. The instructions (steps of all
# four harts together) from the start to the shell's first prompt, for the
# page's progress bar: what `python3 scripts/web_linux_test.py --harts 4`
# prints for the page, and that test fails if the page's own count is more
# than a tenth away from this. LINUX4_SECONDS is the wall-clock time the same
# test printed, in headless Chromium on the cloud machine that ran it
# (PROGRESS.md, fifty-ninth run): the page quotes it as that and no more.
LINUX4_HARTS = 4
LINUX4_BOOT = 138_800_000
LINUX4_SECONDS = 37
OS_TRY = """Click the terminal and type. Try <code>ls /bin</code>, <code>cat /home/poem.txt</code>,
    <code>edit notes.txt</code> (control-S saves, control-Q leaves), or <code>exit</code> to shut down.
    Nothing typed here leaves the page; the disk lives in memory and is lost on reload."""
LINUX_TRY = """Click the terminal and type, once Linux has booted (a minute or two):
    <code>uname -a</code>, <code>cat /proc/cpuinfo</code>, <code>lua -v</code>, or
    <code>poweroff</code>. BusyBox's shell and programs, linked with musl; nothing typed here
    leaves the page."""
# The buttons of ROADMAP W3 (the page of the operating system only): each
# types commands at the terminal (web/index.html, SCRIPTS). A button is here
# only when its part works and is tested (scripts/web_test.py).
OS_BUTTONS = """<div class="box buttons" id="buttons">
    <h2>One click</h2>
    <button id="b-game" type="button">Play the game, drawn by the GPU</button>
    <button id="b-race" type="button">Race in 3D (GPU v2)</button>
    <button id="b-pictures" type="button">Show the GPU's and the framebuffer's pictures</button>
    <button id="b-compile" type="button">Compile a C program and run it</button>
    <span id="doing"></span>
    <p>A button types commands at the console below, as you could: <code>lamps -g</code> for the game;
    <code>racer3d</code> for the race, three laps of a circuit with hills, drawn as textured triangles by
    this machine's second GPU (its keys appear under the picture; it waits for your first key and then runs by
    itself, a step for each picture, and how fast that is is your browser's affair and no measurement
    of the Verilog; <code>racer3d --step</code> moves one step for each key);
    <code>gputest draw</code> and <code>fbtest paint</code> for the pictures. The third shows
    <code>/home/fib.c</code>, compiles it with <code>rcc</code> (this project's C compiler, itself compiled
    by itself, running inside this system), turns the assembly into a program with <code>as</code> (the
    system's assembler, which also links it with the C library in <code>/lib</code>), and runs
    <code>./fib</code>. Change the program with <code>edit fib.c</code> and click again. The system boots
    when the page loads; a click made before the shell's prompt waits for it.</p>
    <h2 style="margin-top: 14px">Draw a digit</h2>
    <canvas id="pad" width="192" height="192" aria-label="drawing box"></canvas>
    <button id="b-read" type="button">Read my digit with the neural engine</button>
    <button id="b-clear" type="button">Clear</button>
    <p>Draw one digit, 0 to 9, in the black box, as large as you like. The button brings the drawing to
    16 x 16 pixels, centred, as the network's training pictures were, and types <code>digits -d</code>
    with the picture at the console; the program hands it to the system's neural engine (an 8 x 8 grid
    of multipliers beside the processor) and prints the picture, the digit read, and the second guess.
    <strong>It can be wrong.</strong> The network (256 inputs, 32 hidden, 10 outputs) learned from
    digits printed in fonts, not from handwriting: it reads 94.95% of held-out drawings in its training
    fonts and 91.10% in fonts it never saw, and nothing was measured for digits drawn with a mouse. On
    the Verilog, in simulation, the engine ran this network 46.5 times as fast as the processor alone;
    that figure was measured there, not on this page, which counts instructions and not time.</p>
  </div>"""
# ROADMAP W3, part 4: Linux from the same page is a link to the page of W2,
# which make web writes beside this one. It is put on the operating
# system's page only when that page is built too (build(out, linux=True)),
# and the Linux page has the link back.
OS_LINK = """<div class="box buttons" id="links">
    <h2>Another system on the same machine</h2>
    <p><a id="b-linux" href="linux.html">Boot Linux on this machine</a>: a second page beside this one
    (3.6 MiB), the same model of the same processor booting OpenSBI, Linux 6.12 and BusyBox on one core
    with 32 MiB of RAM, to a shell's prompt. That page says what to type.</p>
    @LINUX4@
  </div>"""
# ROADMAP W3, part 5: the link to Linux on four cores, on the two other
# pages, only when that page is built (it is when LINUX4_BOOT is measured).
LINUX4_LINK = """<p><a id="b-linux4" href="linux4.html">Boot Linux on four cores</a>: a third page, the same
    model with four processors taking turns, an instruction each, booting a Linux built for four. It executes
    @MILLIONS@ million instructions before the shell's prompt, which took @SECONDS@ s in headless Chromium on
    the machine that tested it (8 s for one core); a bar shows how far the boot is.</p>"""
LINUX4_TRY = """<strong>Four cores.</strong> The model runs four processors in turns, one instruction each, and
    Linux (built for four) brings them all up. The boot executes about @MILLIONS@ million instructions before
    the shell's prompt: @SECONDS@ s in headless Chromium on the machine that tested this page; the bar under
    the console shows how far it is in yours. Then click the terminal and type: <code>nproc</code>,
    <code>cat /proc/cpuinfo</code>, <code>par 40</code> (four jobs one after another, then the four at once),
    or <code>poweroff</code>. The times <code>par</code> prints are the model's clock, which counts
    instructions and not seconds: they show that Linux uses the four processors, and are no measurement of
    the Verilog (in simulation, on four of its pipelines, four jobs at once ran 3.48 times as fast as one
    after another; that figure was measured there, not on this page). Nothing typed here leaves the page."""
LINUX4_BACK = """<div class="box buttons" id="links">
    <p><a id="b-os" href="index.html">Back to this project's own operating system</a>, or
    <a id="b-linux" href="linux.html">Linux on one core</a> (a fifth of the wait).</p>
  </div>"""
LINUX_LINK = """<div class="box buttons" id="links">
    <p><a id="b-os" href="index.html">Back to this project's own operating system</a>, on the same
    machine: its page has buttons for the game, the pictures, the C compiler and the neural engine.</p>
    @LINUX4@
  </div>"""
RAM = 4 << 20           # what the OS sessions boot with (scripts/run_os.py, DEFAULT_RAM)
DISK_BLOCKS = 2048      # ... and their disk (scripts/os_session.py)


def build(out, linux=False):
    out.mkdir(parents=True, exist_ok=True)
    os.environ["OS_OUT"] = str(out / "os")
    sys.path.insert(0, str(ROOT / "scripts"))
    import run_os  # noqa: E402  (reads OS_OUT when imported)
    assert run_os.DEFAULT_RAM == RAM
    hexf, size = run_os.build("init")
    diskdir = run_os.OS / "tests/disk"
    extra = {"/" + str(p.relative_to(diskdir)): None if p.is_dir() else p.read_bytes()
             for p in sorted(diskdir.rglob("*"))}
    # ROADMAP W3, part 2: what compiling C inside the system needs (rcc, the
    # library for os/bin/as.c to link with, the headers), and an example.
    import os_cc  # noqa: E402
    rcc = BUILD / "cc/rcc"
    if not rcc.exists():
        sys.exit(f"error: {rcc} (rcc for the host) is not built: make {rcc.relative_to(ROOT)}")
    extra.update(os_cc.disk_files(run_os, rcc, hexf.parent, hexf.parent / "cc"))
    extra["/home/fib.c"] = (ROOT / "web/fib.c").read_bytes()
    disk = run_os.build_disk(hexf, DISK_BLOCKS, extra, tests=False)
    shutil.copyfile(hexf, out / "os.hex")
    shutil.copyfile(disk, out / "disk.img")

    emcc = shutil.which("emcc")
    if not emcc:
        sys.exit("error: emcc (Emscripten) not found; scripts/setup.sh installs it")
    js = out / "ref.js"
    r = subprocess.run([emcc, *EMCC_FLAGS, "-o", str(js), str(ROOT / "web/ref_web.c"),
                        str(ROOT / "gpu/model/gpu_model.c")], capture_output=True, text=True)
    if r.returncode != 0:
        sys.exit("error: emcc failed\n" + r.stderr[-3000:])

    os_hex = (out / "os.hex").read_text()
    page = make_page(js, os_hex, disk.read_bytes(), RAM, "rv32 reference model",
                     "A RISC-V machine and its operating system, in the browser", OS_TRY,
                     OS_BUTTONS + ("\n  " + linux4_words(OS_LINK) if linux else ""), gpu2=1)
    (out / "index.html").write_text(page)
    print(f"web: {out / 'index.html'} ({len(page) // 1024} KiB; OS image {size} bytes, "
          f"disk {DISK_BLOCKS} blocks, built from {commit()})")
    return js


def commit():
    c = subprocess.run(["git", "-C", str(ROOT), "rev-parse", "--short", "HEAD"],
                       capture_output=True, text=True).stdout.strip() or "unknown"
    dirty = subprocess.run(["git", "-C", str(ROOT), "status", "--porcelain", "--", "ref", "os", "gpu/model", "web",
                            "linux"], capture_output=True, text=True).stdout.strip()
    return c + (" with changes not committed" if dirty else "")


def make_page(js, hex_text, disk, ram, title, heading, try_text, buttons="", harts=1, boot=0, gpu2=0):
    """web/index.html with its parts filled in: the model, an image for it
    to boot (hex words) and a disk, the RAM it boots with, the words."""
    # RAM is zero when the model starts (calloc), so the zero words at the
    # end of the image need not be carried: the model reads what is there.
    words = hex_text.split()
    while words and words[-1] == "00000000":
        words.pop()
    hex_text = "\n".join(words) + "\n"

    def blob(data):
        return base64.b64encode(gzip.compress(data, 9, mtime=0)).decode()

    page = (ROOT / "web/index.html").read_text()
    parts = {
        "@TITLE@": title,
        "@HEADING@": heading,
        "@TRY@": try_text,
        "@BUTTONS@": buttons,
        "/*@TERM_JS@*/": (ROOT / "web/term.js").read_text(),
        "/*@REF_JS@*/": js.read_text(),
        "@OS_HEX_GZ@": blob(hex_text.encode()),
        "@DISK_GZ@": blob(disk),
        "@RAM@": str(ram),
        "@HARTS@": str(harts),
        "@GPU2@": str(gpu2),
        "@BOOT@": str(boot),
        "@COMMIT@": commit(),
    }
    for key, val in parts.items():
        if page.count(key) != 1:
            sys.exit(f"error: web/index.html must contain {key} exactly once")
        page = page.replace(key, val)
    return page


def linux4_words(text):
    """The words about Linux on four cores filled in: the link (where
    @LINUX4@ stands) and the measured figures; no link while there is no
    measured boot to show a bar for."""
    text = text.replace("@LINUX4@", LINUX4_LINK if LINUX4_BOOT else "")
    return text.replace("@MILLIONS@", str(round(LINUX4_BOOT / 1e6))).replace("@SECONDS@", str(LINUX4_SECONDS))


def build_linux4(out, js):
    """ROADMAP W3, part 5: DIR/linux4.html, the model with four harts
    booting the system of ROADMAP X10 (scripts/linux_build.py --harts 4)."""
    sys.path.insert(0, str(ROOT / "scripts"))
    import linux_build  # noqa: E402
    hexf = linux_build.build(LINUX4_HARTS)
    page = make_page(js, hexf.read_text(), bytes(1024), linux_build.RAM_BYTES,
                     "Linux on four cores of the rv32 reference model",
                     "Linux on four RISC-V cores, in the browser", linux4_words(LINUX4_TRY), LINUX4_BACK,
                     harts=LINUX4_HARTS, boot=LINUX4_BOOT)
    (out / "linux4.html").write_text(page)
    print(f"web: {out / 'linux4.html'} ({len(page) // 1024} KiB; built from {commit()})")


def build_linux(out, js):
    """ROADMAP W2, first step: DIR/linux.html, the same page and model
    booting the L1 system (OpenSBI, Linux, BusyBox; scripts/linux_build.py)
    with the 32 MiB of RAM it is built for. Its disk is empty: Linux here
    has no driver for it."""
    sys.path.insert(0, str(ROOT / "scripts"))
    import linux_build  # noqa: E402
    hexf = linux_build.build()
    page = make_page(js, hexf.read_text(), bytes(1024), linux_build.RAM_BYTES, "Linux on the rv32 reference model",
                     "Linux on a RISC-V machine, in the browser", LINUX_TRY, linux4_words(LINUX_LINK))
    (out / "linux.html").write_text(page)
    print(f"web: {out / 'linux.html'} ({len(page) // 1024} KiB; built from {commit()})")


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--out", default=str(BUILD / "web"))
    ap.add_argument("--linux", action="store_true", help="also DIR/linux.html (W2)")
    a = ap.parse_args()
    out = Path(a.out).resolve()
    js = build(out, a.linux)
    if a.linux:
        build_linux(out, js)
        build_linux4(out, js)


if __name__ == "__main__":
    main()
