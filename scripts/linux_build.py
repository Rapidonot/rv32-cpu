#!/usr/bin/env python3
"""Build Linux for this SoC (ROADMAP L1): OpenSBI, the kernel, a first process.

Usage: scripts/linux_build.py            (make linux; everything in build/linux)

1. Fetches the sources at fixed commits into build/linux/src (shallow git
   clones from GitHub; kernel.org cannot be reached from the cloud machines)
   and checks each commit. Nothing in them is changed: what is this
   project's own lives in linux/.
2. Compiles linux/init/init.c, a freestanding first process with a small
   shell (BusyBox is owed: PROGRESS.md, Blocked), and lists the initramfs.
3. Configures the kernel (tinyconfig plus linux/kernel.config) with the
   initramfs built in, and builds arch/riscv/boot/Image, with LLVM.
4. Compiles linux/rv32soc.dts and builds OpenSBI's fw_payload for the
   platform in linux/opensbi/ with the kernel and the tree inside it.
5. Writes build/linux/linux.hex: fw_payload.bin as words for RAM at
   0x8000_0000, padded to RAM_BYTES (the testbench and the model load it
   with +hex like any program for the SoC).

Tools: LLVM/clang 15 (Ubuntu's elf binutils cannot link the position-
independent OpenSBI), flex, bison, bc, dtc (scripts/setup.sh installs them).
"""
import os
import shutil
import struct
import subprocess
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
BUILD = Path(os.environ.get("BUILD", ROOT / "build")).resolve()
OUT = BUILD / "linux"
SRC = OUT / "src"
LLVM_BIN = "/usr/lib/llvm-15/bin"
LIBGCC = "/usr/lib/gcc/riscv64-unknown-elf/13.2.0/rv32imac/ilp32/libgcc.a"
RAM_BYTES = 32 << 20        # the machine Linux boots on: 32 MiB of RAM (linux/rv32soc.dts says the same)

SOURCES = [
    # name, repository, tag, the commit the tag must be
    ("opensbi", "https://github.com/riscv-software-src/opensbi", "v1.5.1",
     "43cace6c3671e5172d0df0a8963e552bb04b7b20"),
    ("linux", "https://github.com/torvalds/linux", "v6.12",
     "adc218676eef25575469234709c2d87185ca223a"),
]


def sh(cmd, cwd=None, env=None, log=None):
    r = subprocess.run([str(c) for c in cmd], cwd=cwd, env=env, capture_output=True, text=True)
    if r.returncode != 0:
        sys.exit(f"linux: failed: {' '.join(str(c) for c in cmd)[:200]}\n{(r.stdout + r.stderr)[-4000:]}")
    return r.stdout


def fetch():
    SRC.mkdir(parents=True, exist_ok=True)
    for name, url, tag, commit in SOURCES:
        d = SRC / name
        if not (d / ".git").exists():
            print(f"linux: fetching {name} {tag}")
            sh(["git", "clone", "-q", "--depth", "1", "--branch", tag, url, d])
        head = sh(["git", "-C", d, "rev-parse", "HEAD"]).strip()
        if head != commit:
            sys.exit(f"linux: {name} is at {head}, expected {commit} ({tag})")
        if sh(["git", "-C", d, "status", "--porcelain", "--untracked-files=no"]).strip():
            sys.exit(f"linux: {d} has been changed; it must stay as fetched")


def build():
    # The same tree must give the same image: the kernel otherwise puts a
    # build count, the time and the machine's name in its version string,
    # and a different image is a different timing on the RTL.
    env = dict(os.environ, PATH=LLVM_BIN + os.pathsep + os.environ["PATH"], KBUILD_BUILD_VERSION="1",
               KBUILD_BUILD_TIMESTAMP="2026-12-09", KBUILD_BUILD_USER="rv32-cpu", KBUILD_BUILD_HOST="build",
               SOURCE_DATE_EPOCH="1796774400")
    fetch()

    # The first process and the initramfs.
    initdir = OUT / "init"
    initdir.mkdir(parents=True, exist_ok=True)
    sh(["clang", "--target=riscv32-unknown-elf", "-march=rv32imac", "-mabi=ilp32", "-O2", "-Wall",
        "-Wextra", "-Werror", "-ffreestanding", "-fno-builtin", "-nostdlib", "-static", "-fuse-ld=lld",
        "-Wl,-e,_start", "-o", initdir / "init", ROOT / "linux/init/init.c", LIBGCC], env=env)
    (OUT / "initramfs.list").write_text(
        "dir /dev 0755 0 0\n"
        "nod /dev/console 0600 0 0 c 5 1\n"
        "dir /proc 0555 0 0\n"
        "dir /sys 0555 0 0\n"
        "dir /tmp 1777 0 0\n"
        f"file /init {initdir / 'init'} 0755 0 0\n")

    # The kernel.
    kout = OUT / "kernel"
    kout.mkdir(parents=True, exist_ok=True)
    frag = OUT / "kernel.config"
    frag.write_text((ROOT / "linux/kernel.config").read_text() +
                    f'CONFIG_INITRAMFS_SOURCE="{OUT / "initramfs.list"}"\n')
    kmake = ["make", "-s", "ARCH=riscv", "LLVM=1", f"O={kout}"]
    linux = SRC / "linux"
    sh(kmake + ["tinyconfig"], cwd=linux, env=env)
    sh([linux / "scripts/kconfig/merge_config.sh", "-m", "-O", kout, kout / ".config", frag], cwd=linux, env=env)
    sh(kmake + ["olddefconfig"], cwd=linux, env=env)
    config = (kout / ".config").read_text()
    missing = [line for line in (ROOT / "linux/kernel.config").read_text().splitlines()
               if line.startswith("CONFIG_") and line.endswith("=y") and line not in config.splitlines()]
    if missing:
        sys.exit(f"linux: the kernel's configuration did not take {', '.join(missing)}")
    print("linux: building the kernel")
    sh(kmake + [f"-j{os.cpu_count() or 2}", "Image"], cwd=linux, env=env)

    # The device tree and OpenSBI with the kernel inside.
    dtb = OUT / "rv32soc.dtb"
    sh(["dtc", "-I", "dts", "-O", "dtb", "-o", dtb, ROOT / "linux/rv32soc.dts"])
    sout = OUT / "opensbi"
    print("linux: building OpenSBI")
    sh(["make", "-s", f"-j{os.cpu_count() or 2}", "LLVM=1", f"PLATFORM_DIR={ROOT / 'linux/opensbi'}", f"O={sout}",
        f"FW_PAYLOAD_PATH={kout / 'arch/riscv/boot/Image'}", f"FW_FDT_PATH={dtb}"], cwd=SRC / "opensbi", env=env)
    fw = (sout / "platform/opensbi/firmware/fw_payload.bin").read_bytes()
    if len(fw) > RAM_BYTES:
        sys.exit("linux: fw_payload.bin is larger than RAM")
    fw += b"\0" * (RAM_BYTES - len(fw))
    hexf = OUT / "linux.hex"
    with hexf.open("w") as f:
        for (w,) in struct.iter_unpack("<I", fw):
            f.write(f"{w:08x}\n")
    print(f"linux: {hexf} (OpenSBI, Linux and its initramfs, {RAM_BYTES >> 20} MiB of RAM)")
    return hexf


if __name__ == "__main__":
    if not shutil.which("dtc") or not Path(LLVM_BIN, "clang").exists():
        sys.exit("linux: needs dtc and LLVM 15 (scripts/setup.sh)")
    build()
