#!/usr/bin/env python3
"""Install OpenROAD for the layout half of `make chip` (roadmap X3) into
build/eda, and nowhere else.

Approved by the owner on 2026-12-10 (PROGRESS.md): micromamba from
conda-forge, its SHA-256 checked; OpenROAD 2.0 from the litex-hub channel on
conda.anaconda.org, at a fixed build; its libraries from the `main` channel
on the same host. GitHub release downloads are refused by the cloud
machines' network policy, so this is where a prebuilt OpenROAD comes from.

Every package micromamba installs is listed with its SHA-256 in
build/eda/packages.txt (docs/CHIP.md reproduces the list). A stamp makes a
second run do nothing.
"""
import hashlib
import json
import os
import subprocess
import sys
import tarfile
import urllib.request
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
OUT = ROOT / "build/eda"
MM_PKG = "micromamba-2.10.0-0.tar.bz2"
MM_URL = "https://conda.anaconda.org/conda-forge/linux-64/" + MM_PKG
MM_SHA = "9a97976244929bbae28fb1fae504e74a3e7e6d1932870e3a03321f01b7fbd07b"
OPENROAD = "openroad=2.0_12381_g01bba3695=20240223_100318_py310"
OPENROAD_SHA = "5f591c092468e4787b2e8683c51a149058ad83e446eae78c2b19e78f539c6322"
CHANNELS = ["https://conda.anaconda.org/litex-hub",
            "https://conda.anaconda.org/main"]


def fetch(url, dest):
    tmp = dest.with_suffix(".part")
    with urllib.request.urlopen(url, timeout=600) as r, open(tmp, "wb") as f:
        while True:
            b = r.read(1 << 20)
            if not b:
                break
            f.write(b)
    tmp.rename(dest)


def main():
    stamp = OUT / "stamp"
    if stamp.exists() and stamp.read_text().strip() == OPENROAD:
        return
    OUT.mkdir(parents=True, exist_ok=True)
    mm = OUT / "mm/bin/micromamba"
    if not mm.exists():
        pkg = OUT / MM_PKG
        print(f"chip_tools: fetching {MM_URL}")
        fetch(MM_URL, pkg)
        got = hashlib.sha256(pkg.read_bytes()).hexdigest()
        if got != MM_SHA:
            pkg.unlink()
            sys.exit(f"chip_tools: SHA-256 of {MM_PKG} is {got}, expected {MM_SHA}")
        with tarfile.open(pkg, "r:bz2") as t:
            t.extract("bin/micromamba", OUT / "mm", filter="data")
        pkg.unlink()
    env = dict(os.environ, MAMBA_ROOT_PREFIX=str(OUT / "mm/root"))
    cmd = [str(mm), "create", "-y", "-p", str(OUT / "env"),
           "--override-channels"]
    for c in CHANNELS:
        cmd += ["-c", c]
    cmd += [OPENROAD]
    print("chip_tools: " + " ".join(cmd[1:]))
    subprocess.run(cmd, check=True, env=env)
    rows = []
    for meta in sorted((OUT / "env/conda-meta").glob("*.json")):
        m = json.loads(meta.read_text())
        rows.append(f"{m['name']} {m['version']} {m['build']} {m.get('channel','')} "
                    f"sha256:{m.get('sha256','?')}")
        if m["name"] == "openroad" and m.get("sha256") != OPENROAD_SHA:
            sys.exit(f"chip_tools: openroad's SHA-256 is {m.get('sha256')}, "
                     f"expected {OPENROAD_SHA}")
    (OUT / "packages.txt").write_text("\n".join(rows) + "\n")
    stamp.write_text(OPENROAD + "\n")
    print(f"chip_tools: {len(rows)} packages in {OUT / 'env'} (packages.txt)")


if __name__ == "__main__":
    main()
