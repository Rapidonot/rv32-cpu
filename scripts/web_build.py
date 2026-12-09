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
    "-sEXPORTED_FUNCTIONS=[\"_web_start\",\"_web_key\",\"_web_fb\",\"_web_palette\",\"_web_executed\",\"_web_mtime\"]",
]
RAM = 4 << 20           # what the OS sessions boot with (scripts/run_os.py, DEFAULT_RAM)
DISK_BLOCKS = 2048      # ... and their disk (scripts/os_session.py)


def build(out):
    out.mkdir(parents=True, exist_ok=True)
    os.environ["OS_OUT"] = str(out / "os")
    sys.path.insert(0, str(ROOT / "scripts"))
    import run_os  # noqa: E402  (reads OS_OUT when imported)
    assert run_os.DEFAULT_RAM == RAM
    hexf, size = run_os.build("init")
    diskdir = run_os.OS / "tests/disk"
    extra = {"/" + str(p.relative_to(diskdir)): None if p.is_dir() else p.read_bytes()
             for p in sorted(diskdir.rglob("*"))}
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

    # RAM is zero when the model starts (calloc), so the zero words at the
    # end of the image need not be carried: the model reads what is there.
    words = (out / "os.hex").read_text().split()
    while words and words[-1] == "00000000":
        words.pop()
    hex_text = "\n".join(words) + "\n"

    def blob(data):
        return base64.b64encode(gzip.compress(data, 9, mtime=0)).decode()

    page = (ROOT / "web/index.html").read_text()
    commit = subprocess.run(["git", "-C", str(ROOT), "rev-parse", "--short", "HEAD"],
                            capture_output=True, text=True).stdout.strip() or "unknown"
    dirty = subprocess.run(["git", "-C", str(ROOT), "status", "--porcelain", "--", "ref", "os", "gpu/model", "web"],
                           capture_output=True, text=True).stdout.strip()
    parts = {
        "/*@TERM_JS@*/": (ROOT / "web/term.js").read_text(),
        "/*@REF_JS@*/": js.read_text(),
        "@OS_HEX_GZ@": blob(hex_text.encode()),
        "@DISK_GZ@": blob(disk.read_bytes()),
        "@RAM@": str(RAM),
        "@COMMIT@": commit + (" with changes not committed" if dirty else ""),
    }
    for key, val in parts.items():
        if page.count(key) != 1:
            sys.exit(f"error: web/index.html must contain {key} exactly once")
        page = page.replace(key, val)
    (out / "index.html").write_text(page)
    print(f"web: {out / 'index.html'} ({len(page) // 1024} KiB; OS image {size} bytes, "
          f"disk {DISK_BLOCKS} blocks, built from {parts['@COMMIT@']})")


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--out", default=str(BUILD / "web"))
    build(Path(ap.parse_args().out).resolve())


if __name__ == "__main__":
    main()
