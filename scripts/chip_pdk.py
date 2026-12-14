#!/usr/bin/env python3
"""Fetch the GF180MCU process design kit (open_pdks, variant gf180mcuC) for
`make chip`, and keep only what the flow reads.

The kit comes from the litex-hub channel on conda.anaconda.org, at a fixed
version whose SHA-256 (from the channel's index) is checked before anything
is unpacked. GitHub release downloads, where open_pdks usually comes from,
are refused by the cloud machines' network policy (PROGRESS.md, Blocked);
this package is the same open_pdks build. Nothing in it is executed: the
flow reads its Liberty timing files, cell models and layout abstracts.

Output: build/pdk/gf180mcuC/... with the same layout as the kit. A stamp
file records what was fetched, so a second run does nothing.
"""
import hashlib
import sys
import tarfile
import time
import urllib.request
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
PKG = "open_pdks.gf180mcuc-1.0.471_1_gd8bfd6f-20240223_100318.tar.bz2"
URL = "https://conda.anaconda.org/litex-hub/noarch/" + PKG
SHA256 = "677c4d9b19543e8eacbc33c63f0d2e36191673acdb40fc4e0d09d532f83e1451"
LIB = "gf180mcu_fd_sc_mcu7t5v0"
KEEP = [
    f"share/pdk/gf180mcuC/libs.ref/{LIB}/lib/{LIB}__tt_025C_5v00.lib",
    f"share/pdk/gf180mcuC/libs.ref/{LIB}/lib/{LIB}__ss_125C_4v50.lib",
    f"share/pdk/gf180mcuC/libs.ref/{LIB}/lib/{LIB}__ff_n40C_5v50.lib",
    f"share/pdk/gf180mcuC/libs.ref/{LIB}/verilog/",
    f"share/pdk/gf180mcuC/libs.ref/{LIB}/lef/",
    f"share/pdk/gf180mcuC/libs.ref/{LIB}/techlef/",
    "share/pdk/gf180mcuC/libs.tech/openlane/",
]
# The layout's sign-off checks (make chip-layout) also need the cells' layout
# (GDS) and transistor netlists, and the rule decks of Magic, Netgen and
# KLayout. Kept only with --signoff; they are not needed by `make chip`.
KEEP_SIGNOFF = [
    f"share/pdk/gf180mcuC/libs.ref/{LIB}/gds/",
    f"share/pdk/gf180mcuC/libs.ref/{LIB}/spice/",
    f"share/pdk/gf180mcuC/libs.ref/{LIB}/cdl/",
    "share/pdk/gf180mcuC/libs.tech/magic/",
    "share/pdk/gf180mcuC/libs.tech/netgen/",
    "share/pdk/gf180mcuC/libs.tech/klayout/",
]
# The PDK's pad cells (roadmap X7: an I/O ring), with `--io`: layout
# abstracts, timing at the core supply's corners, models, layout and the
# transistor netlist. The 5 V corners match the standard cells'.
IO = "gf180mcu_fd_io"
KEEP_IO = [
    f"share/pdk/gf180mcuC/libs.ref/{IO}/lef/",
    f"share/pdk/gf180mcuC/libs.ref/{IO}/lib/{IO}__tt_025C_5v00.lib",
    f"share/pdk/gf180mcuC/libs.ref/{IO}/lib/{IO}__ss_125C_4v50.lib",
    f"share/pdk/gf180mcuC/libs.ref/{IO}/lib/{IO}__ff_n40C_5v50.lib",
    f"share/pdk/gf180mcuC/libs.ref/{IO}/verilog/",
    f"share/pdk/gf180mcuC/libs.ref/{IO}/gds/",
    f"share/pdk/gf180mcuC/libs.ref/{IO}/cdl/",
    f"share/pdk/gf180mcuC/libs.ref/{IO}/spice/",
]
OUT = ROOT / "build/pdk"


def main():
    signoff = "--signoff" in sys.argv[1:]
    io = "--io" in sys.argv[1:]
    if io:                          # the pads come with everything else
        keep, stamp, signoff = KEEP + KEEP_SIGNOFF + KEEP_IO, OUT / "stamp-io", True
    else:
        keep = KEEP + KEEP_SIGNOFF if signoff else KEEP
        stamp = OUT / ("stamp-signoff" if signoff else "stamp")
    if stamp.exists() and stamp.read_text().strip() == SHA256:
        return
    OUT.mkdir(parents=True, exist_ok=True)
    pkg = OUT / PKG
    if not pkg.exists() or hashlib.sha256(pkg.read_bytes()).hexdigest() != SHA256:
        print(f"chip_pdk: fetching {URL}")
        tmp = pkg.with_suffix(".part")
        # The server answers 503 now and then (it failed a gate's piece in
        # the forty-fifth run and answered a minute later): four tries.
        for attempt in range(4):
            try:
                with urllib.request.urlopen(URL, timeout=600) as r, open(tmp, "wb") as f:
                    while True:
                        b = r.read(1 << 20)
                        if not b:
                            break
                        f.write(b)
                break
            except OSError as e:
                if attempt == 3:
                    raise
                print(f"chip_pdk: {e}; trying again in {30 << attempt} s")
                time.sleep(30 << attempt)
        tmp.rename(pkg)
    got = hashlib.sha256(pkg.read_bytes()).hexdigest()
    if got != SHA256:
        pkg.unlink()
        sys.exit(f"chip_pdk: SHA-256 of {PKG} is {got}, expected {SHA256}")
    n = 0
    with tarfile.open(pkg, "r:bz2") as t:
        for m in t:
            if not any(m.name == k or (k.endswith("/") and m.name.startswith(k)) for k in keep):
                continue
            if not (m.isfile() or m.isdir()):
                continue
            t.extract(m, OUT / "x", filter="data")
            n += m.isfile()
    for k in keep:
        if not (OUT / "x" / k).exists():
            sys.exit(f"chip_pdk: {k} is not in the package")
    (OUT / "gf180mcuC").unlink(missing_ok=True) if (OUT / "gf180mcuC").is_symlink() else None
    if not (OUT / "gf180mcuC").exists():
        (OUT / "gf180mcuC").symlink_to("x/share/pdk/gf180mcuC")
    pkg.unlink()                    # 150 MB; the stamp says what it was
    stamp.write_text(SHA256 + "\n")
    if signoff:
        (OUT / "stamp").write_text(SHA256 + "\n")
    if io:
        (OUT / "stamp-signoff").write_text(SHA256 + "\n")
    print(f"chip_pdk: {n} files of {PKG} in {OUT / 'gf180mcuC'}")


if __name__ == "__main__":
    main()
