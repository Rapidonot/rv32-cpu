#!/usr/bin/env python3
"""Build Linux for this SoC (ROADMAP L1): OpenSBI, the kernel, a first process.

Usage: scripts/linux_build.py            (make linux; everything in build/linux)
       scripts/linux_build.py --harts 4  (ROADMAP X10: the system for the SoC
                                          with four cores, build/linux/linux-smp.hex)

1. Fetches the sources at fixed commits into build/linux/src (shallow git
   clones from GitHub; kernel.org cannot be reached from the cloud machines)
   and checks each commit. Nothing in them is changed: what is this
   project's own lives in linux/.
2. Builds the userland: musl 1.2.5 for rv32 Linux into a sysroot
   (build/linux/sysroot, with the kernel's UAPI headers), then BusyBox
   1.36.1, static, configured by linux/busybox.config, and Lua 5.4.7
   (third_party/lua); and lists the initramfs: BusyBox, a link for each
   of its programs, /usr/bin/lua (one hart only), linux/rootfs/.
3. Configures the kernel (tinyconfig plus linux/kernel.config) with the
   initramfs built in, and builds arch/riscv/boot/Image, with LLVM.
4. Compiles linux/rv32soc.dts and builds OpenSBI's fw_payload for the
   platform in linux/opensbi/ with the kernel and the tree inside it.
5. Writes build/linux/linux.hex: fw_payload.bin as words for RAM at
   0x8000_0000, padded to RAM_BYTES (the testbench and the model load it
   with +hex like any program for the SoC).

With --harts 4 the sources and musl are the same ones, and beside the
one-hart system's (which this leaves alone: its image must not change)
there are a BusyBox with nproc (linux/busybox-smp.config added), an
initramfs with linux/rootfs-smp/ added, a kernel with linux/kernel-smp.config
added, linux/rv32soc-smp.dts, and OpenSBI's platform compiled with
SOC_HARTS=4; their directories in build/linux end in -smp.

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
    # musl's GitHub mirror (git.musl-libc.org cannot be reached); the
    # owner approved this one, at this commit, on 2026-12-09.
    ("musl", "https://github.com/kraj/musl", "v1.2.5",
     "0784374d561435f7c787a555aeab8ede699ed298"),
    ("busybox", "https://github.com/mirror/busybox", "1_36_1",
     "1a64f6a20aaf6ea4dbba68bbfa8cc1ab7e5c57c4"),
]
TARGET = ["--target=riscv32-unknown-linux-musl", "-march=rv32imac", "-mabi=ilp32"]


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


def fragment(*files):
    """The CONFIG_ lines of configuration fragments as one dictionary, a
    later file's value replacing an earlier one's."""
    frag = {}
    for f in files:
        for line in (ROOT / f).read_text().splitlines():
            if line.startswith("CONFIG_"):
                k, v = line.split("=", 1)
                frag[k] = v
    return frag


def userland(env, smp=""):
    """musl, BusyBox, and the initramfs's list; returns the list's path.
    smp is "" or "-smp" (the system for several harts)."""
    sysroot = OUT / "sysroot"
    # Ubuntu's libgcc carries debug relocations lld 15 cannot read; a copy
    # without debug information is the compiler's runtime for the userland.
    libgcc = sysroot / "lib/libgcc.a"
    if not (sysroot / "lib/libc.a").exists():
        print("linux: building musl")
        mb = OUT / "musl-build"
        mb.mkdir(parents=True, exist_ok=True)
        cc = " ".join(["clang"] + TARGET + ["-fuse-ld=lld"])
        sh([SRC / "musl/configure", "--target=riscv32-linux-musl", f"--prefix={sysroot}", "--disable-shared"],
           cwd=mb, env=dict(env, CC=cc, AR="llvm-ar", RANLIB="llvm-ranlib", LIBCC=str(LIBGCC)))
        sh(["make", "-s", f"-j{os.cpu_count() or 2}"], cwd=mb, env=env)
        sh(["make", "-s", "install"], cwd=mb, env=env)
    if not libgcc.exists():
        sh(["riscv64-unknown-elf-objcopy", "-g", LIBGCC, libgcc])
    if not (sysroot / "include/linux/version.h").exists():
        # headers_install wants rsync, which is not installed; `headers`
        # leaves the same files in usr/include of its output.
        kh = OUT / "kheaders"
        sh(["make", "-s", "ARCH=riscv", "LLVM=1", f"O={kh}", "headers"], cwd=SRC / "linux", env=env)
        shutil.copytree(kh / "usr/include", sysroot / "include", dirs_exist_ok=True,
                        ignore=shutil.ignore_patterns(".*"))

    # A compiler that links against the sysroot: musl's start files around
    # the program, musl and libgcc after it. BusyBox also uses it, with
    # -nostdlib -r, for partial links, which must get none of that.
    bindir = OUT / "bin"
    bindir.mkdir(parents=True, exist_ok=True)
    cc = bindir / "rv32-linux-cc"
    t = " ".join(TARGET + ["-nostdinc", "-isystem", str(sysroot / "include"), "-fuse-ld=lld"])
    clang = Path(LLVM_BIN, "clang")
    lib = sysroot / "lib"
    cc.write_text("#!/bin/sh\n# Written by scripts/linux_build.py.\n"
                  f'for a in "$@"; do case "$a" in -c|-S|-E|-M|-MM|-r|-nostdlib) exec {clang} {t} "$@";; esac; done\n'
                  f'exec {clang} {t} -static -nostdlib {lib}/crt1.o {lib}/crti.o "$@" '
                  f"-L{lib} -lc {libgcc} {lib}/crtn.o\n")
    cc.chmod(0o755)

    # BusyBox: allnoconfig, then linux/busybox.config's values, then
    # oldconfig for what they bring with them; every value must have taken.
    bb = OUT / f"busybox{smp}"
    bb.mkdir(parents=True, exist_ok=True)
    bmake = ["make", "-s", f"O={bb}", f"CC={cc}", "HOSTCC=cc", "AR=llvm-ar", "STRIP=llvm-strip"]
    bsrc = SRC / "busybox"
    bfiles = ["linux/busybox.config"] + (["linux/busybox-smp.config"] if smp else ["linux/busybox-net.config"])
    frag = fragment(*bfiles)
    wanted = [f"{k}=y" for k, v in frag.items() if v == "y"]
    sh(bmake + ["allnoconfig"], cwd=bsrc, env=env)
    lines = []
    for line in (bb / ".config").read_text().splitlines():
        k = line[2:].split(" ")[0] if line.startswith("# CONFIG_") else line.split("=")[0]
        if k in frag:
            v = frag.pop(k)
            line = f"# {k} is not set" if v == "n" else f"{k}={v}"
        lines.append(line)
    lines += [f"{k}={v}" for k, v in frag.items() if v != "n"]
    (bb / ".config").write_text("\n".join(lines) + "\n")
    r = subprocess.run(bmake + ["oldconfig"], cwd=bsrc, env=env, input="\n" * 2000, capture_output=True, text=True)
    if r.returncode != 0:
        sys.exit(f"linux: BusyBox's oldconfig failed\n{(r.stdout + r.stderr)[-2000:]}")
    have = set((bb / ".config").read_text().splitlines())
    missing = [ln for ln in wanted if ln not in have]
    if missing:
        sys.exit(f"linux: BusyBox's configuration did not take {', '.join(missing)}")
    print("linux: building BusyBox")
    sh(bmake + [f"-j{os.cpu_count() or 2}", "busybox", "busybox.links"], cwd=bsrc, env=env)

    # Lua 5.4.7 (ROADMAP L2), from the same unmodified source the OS's port
    # uses (third_party/lua), as one static program: onelua.c with the
    # POSIX features musl has (no dlopen: the userland is static). In the
    # one-hart system only: the four-hart system's image stays as X10 left it.
    lua = OUT / "lua"
    if not smp:
        lua.mkdir(parents=True, exist_ok=True)
        print("linux: building Lua")
        sh([cc, "-O2", "-std=gnu99", "-DLUA_USE_POSIX", "-o", lua / "lua", ROOT / "third_party/lua/onelua.c"],
           env=env)
        sh(["llvm-strip", lua / "lua"], env=env)

    # The initramfs: BusyBox, its links, linux/rootfs/ (init's table, the
    # boot script, the shell's profile). /init is BusyBox's init.
    entries = ["dir /dev 0755 0 0", "nod /dev/console 0600 0 0 c 5 1", "dir /proc 0555 0 0",
               "dir /sys 0555 0 0", "dir /tmp 1777 0 0", "dir /root 0700 0 0"]
    # The shell gives a background job /dev/null to read from (on several
    # harts, and slip-answer's slattach on one), and nothing mounts
    # devtmpfs over an initramfs's /dev.
    entries.append("nod /dev/null 0666 0 0 c 1 3")
    dirs = {"/bin", "/sbin", "/usr", "/usr/bin", "/usr/sbin"}
    roots = [ROOT / "linux/rootfs"] + ([ROOT / "linux/rootfs-smp"] if smp else [ROOT / "linux/rootfs-net"])
    for rootfs in roots:
        for p in sorted(rootfs.rglob("*")):
            rel = "/" + p.relative_to(rootfs).as_posix()
            if p.is_dir():
                dirs.add(rel)
    entries += [f"dir {d} 0755 0 0" for d in sorted(dirs)]
    if not smp:
        entries.append(f"file /usr/bin/lua {lua / 'lua'} 0755 0 0")
    entries.append(f"file /bin/busybox {bb / 'busybox'} 0755 0 0")
    for rootfs in roots:
        for p in sorted(rootfs.rglob("*")):
            if p.is_file():
                mode = "0755" if os.access(p, os.X_OK) else "0644"
                entries.append(f"file /{p.relative_to(rootfs).as_posix()} {p} {mode} 0 0")
    for link in (bb / "busybox.links").read_text().split():
        if link != "/bin/busybox":
            entries.append(f"slink {link} /bin/busybox 0777 0 0")
    entries.append("slink /init /bin/busybox 0777 0 0")
    lst = OUT / f"initramfs{smp}.list"
    lst.write_text("\n".join(entries) + "\n")
    return lst


def build(harts=1):
    """Builds the system for one hart (build/linux/linux.hex) or, with
    harts above one, for that many (build/linux/linux-smp.hex)."""
    smp = "-smp" if harts > 1 else ""
    # The same tree must give the same image: the kernel otherwise puts a
    # build count, the time and the machine's name in its version string,
    # and a different image is a different timing on the RTL.
    env = dict(os.environ, PATH=LLVM_BIN + os.pathsep + os.environ["PATH"], KBUILD_BUILD_VERSION="1",
               KBUILD_BUILD_TIMESTAMP="2026-12-09", KBUILD_BUILD_USER="rv32-cpu", KBUILD_BUILD_HOST="build",
               SOURCE_DATE_EPOCH="1796774400")
    fetch()

    initramfs = userland(env, smp)

    # The kernel.
    kout = OUT / f"kernel{smp}"
    kout.mkdir(parents=True, exist_ok=True)
    frag = OUT / f"kernel{smp}.config"
    if smp:
        kfrag = fragment("linux/kernel.config", "linux/kernel-smp.config")
        kfrag["CONFIG_NR_CPUS"] = str(harts)
        ktext = "".join(f"{k}={v}\n" for k, v in kfrag.items())
    else:
        # Networking over the console's line (ROADMAP L2, SLIP) is in the
        # one-hart system only, with its BusyBox programs and linux/rootfs-net/.
        ktext = (ROOT / "linux/kernel.config").read_text() + (ROOT / "linux/kernel-net.config").read_text()
    wanted = [line for line in ktext.splitlines() if line.startswith("CONFIG_") and line.endswith("=y")]
    frag.write_text(ktext + f'CONFIG_INITRAMFS_SOURCE="{initramfs}"\n')
    kmake = ["make", "-s", "ARCH=riscv", "LLVM=1", f"O={kout}"]
    linux = SRC / "linux"
    sh(kmake + ["tinyconfig"], cwd=linux, env=env)
    sh([linux / "scripts/kconfig/merge_config.sh", "-m", "-O", kout, kout / ".config", frag], cwd=linux, env=env)
    sh(kmake + ["olddefconfig"], cwd=linux, env=env)
    config = (kout / ".config").read_text()
    missing = [line for line in wanted if line not in config.splitlines()]
    if smp and f"CONFIG_NR_CPUS={harts}" not in config.splitlines():
        missing.append(f"CONFIG_NR_CPUS={harts}")
    if missing:
        sys.exit(f"linux: the kernel's configuration did not take {', '.join(missing)}")
    print("linux: building the kernel")
    sh(kmake + [f"-j{os.cpu_count() or 2}", "Image"], cwd=linux, env=env)

    # The device tree and OpenSBI with the kernel inside.
    dtb = OUT / f"rv32soc{smp}.dtb"
    dts = ROOT / f"linux/rv32soc{smp}.dts"
    if smp and dts.read_text().count('device_type = "cpu"') != harts:
        sys.exit(f"linux: {dts.name} does not have {harts} processors")
    sh(["dtc", "-I", "dts", "-O", "dtb", "-o", dtb, dts])
    sout = OUT / f"opensbi{smp}"
    print("linux: building OpenSBI")
    sh(["make", "-s", f"-j{os.cpu_count() or 2}", "LLVM=1", f"PLATFORM_DIR={ROOT / 'linux/opensbi'}", f"O={sout}",
        f"SOC_HARTS={harts}", f"FW_PAYLOAD_PATH={kout / 'arch/riscv/boot/Image'}", f"FW_FDT_PATH={dtb}"], cwd=SRC / "opensbi", env=env)
    fw = (sout / "platform/opensbi/firmware/fw_payload.bin").read_bytes()
    if len(fw) > RAM_BYTES:
        sys.exit("linux: fw_payload.bin is larger than RAM")
    fw += b"\0" * (RAM_BYTES - len(fw))
    hexf = OUT / f"linux{smp}.hex"
    with hexf.open("w") as f:
        for (w,) in struct.iter_unpack("<I", fw):
            f.write(f"{w:08x}\n")
    print(f"linux: {hexf} (OpenSBI, Linux and its initramfs, {RAM_BYTES >> 20} MiB of RAM"
          + (f", {harts} harts)" if smp else ")"))
    return hexf


if __name__ == "__main__":
    if not shutil.which("dtc") or not Path(LLVM_BIN, "clang").exists():
        sys.exit("linux: needs dtc and LLVM 15 (scripts/setup.sh)")
    build(int(sys.argv[2]) if len(sys.argv) == 3 and sys.argv[1] == "--harts" else 1)
