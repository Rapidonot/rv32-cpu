#!/usr/bin/env python3
"""Assemble the bootloader (sw/boot/boot.S) into the two files the boot ROM
is initialised from (soc/soc_bootrom.v): build/boot/boot_lo.hex and
boot_hi.hex, the low and the high 16 bits of each word.

Usage: scripts/build_boot.py [--ram-bytes N] [--aw N] [--out DIR]

--ram-bytes is the size of the RAM of the SoC the ROM is for (the loader
refuses longer programs); --aw the address bits of the ROM (2**aw words).
"""
import argparse
import struct
import subprocess
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import run_isa_tests as isa  # noqa: E402

BOOT_BASE = 0x00010000


def build(ram_bytes, aw, out):
    prefix = isa.find_prefix()
    out.mkdir(parents=True, exist_ok=True)
    elf, binf = out / "boot.elf", out / "boot.bin"
    cmd = [prefix + "gcc", "-march=rv32i", "-mabi=ilp32", "-nostdlib", "-static",
           f"-DRAM_BYTES={ram_bytes}", f"-Wl,-Ttext={BOOT_BASE:#x}", "-Wl,--build-id=none",
           "-Wl,-e,_start", str(isa.ROOT / "sw/boot/boot.S"), "-o", str(elf)]
    r = subprocess.run(cmd, capture_output=True, text=True)
    if r.returncode != 0:
        sys.exit("error: bootloader build failed\n" + r.stderr[-2000:])
    subprocess.run([prefix + "objcopy", "-O", "binary", "-j", ".text", str(elf), str(binf)], check=True)
    data = binf.read_bytes()
    size = len(data)
    if size == 0 or size % 4 or size > 4 << aw:
        sys.exit(f"error: bootloader is {size} bytes; the ROM holds {4 << aw}")
    data += b"\0" * ((4 << aw) - size)
    words = [w for (w,) in struct.iter_unpack("<I", data)]
    # Written only when they change: several simulations may be reading them
    # (scripts/run_mutants.py runs board tests side by side).
    for name, text in (("boot_lo.hex", "".join(f"{w & 0xffff:04x}\n" for w in words)),
                       ("boot_hi.hex", "".join(f"{w >> 16:04x}\n" for w in words))):
        if not (out / name).exists() or (out / name).read_text() != text:
            (out / name).write_text(text)
    return size


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--ram-bytes", type=int, default=32768)
    ap.add_argument("--aw", type=int, default=8)
    ap.add_argument("--out", default=str(isa.BUILD / "boot"))
    a = ap.parse_args()
    size = build(a.ram_bytes, a.aw, Path(a.out))
    print(f"bootloader: {size} bytes of {4 << a.aw} in the ROM, for {a.ram_bytes} bytes of RAM -> {a.out}/boot_lo.hex, boot_hi.hex")


if __name__ == "__main__":
    main()
