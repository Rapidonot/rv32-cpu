#!/usr/bin/env python3
"""Build the operating system (os/) and run it.

Usage: scripts/run_os.py [--on ref|verilator|iverilog] [--init PROG] [--expect FILE]
                     [--type TEXT] [--max-cycles N] [--ram BYTES] [--build-only] [-v]

Builds three kinds of program and puts them into one memory image:
  - the machine-mode firmware, os/fw, at the start of RAM (16 KiB);
  - the user programs of os/user (each <name>.c, with crt0.S and ulib.c),
    as ELF files;
  - the kernel, os/kernel, after the firmware, with those ELF files built
    into it. --init names the program that runs as the first process
    (default ktest, the kernel's test suite).
The image is build/os/<init>/os.hex.

It then boots the image: on the reference model's model of the SoC
(--on ref, ref/rv32_ref.c with +soc=1), or on the RTL of the SoC in
simulation (tb/tb_soc.v built with SUPERVISOR=1 and RAM of --ram bytes).
What the system prints on its console is compared with --expect (default
os/tests/<init>.expected), where <n> stands for a decimal number and <x> for
a hex number, and the run must end by the system shutting itself down.
--type is what a user types (the format of tb/tb_soc.v's +uart_in), default
the contents of os/tests/<init>.input if that exists.
"""
import argparse
import os
import struct
import subprocess
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import run_isa_tests as isa  # noqa: E402
import run_soc  # noqa: E402

# OS_ROOT in the environment: another copy of os/ (one with a deliberate bug).
# OS_OUT: where to build it and keep its disks (default build/os).
OS = Path(os.environ.get("OS_ROOT", isa.ROOT / "os")).resolve()
OUTDIR = Path(os.environ.get("OS_OUT", isa.BUILD / "os")).resolve()
# OS_HARTS: run on a machine with that many harts (docs/MP.md): the model
# with +harts, the RTL of the SoC compiled with SOC_MP. OS_INTERLEAVE: a
# seed for the model's order of the harts' steps (default: in turns).
HARTS = int(os.environ.get("OS_HARTS", "1"))
# OS_BIG: of those harts, the first so many are fast cores (roadmap X11;
# docs/MP.md, "Fast cores and small cores"): the model with +big, the RTL
# of `make sim-pe-soc`. 0: one kind of core.
BIG = int(os.environ.get("OS_BIG", "0"))
INTERLEAVE = os.environ.get("OS_INTERLEAVE", "")
FW_SIZE = 0x4000
DEFAULT_RAM = 4 << 20
CFLAGS = ["-march=rv32imac_zicsr", "-mabi=ilp32", "-O2", "-Wall", "-Wextra", "-Werror",
          "-ffreestanding", "-fno-builtin", "-nostdlib", "-static", "-mno-relax",
          "-falign-functions=4", "-falign-loops=4", "-falign-jumps=4"]


class BuildError(Exception):
    pass


def sh(cmd):
    r = subprocess.run([str(c) for c in cmd], capture_output=True, text=True)
    if r.returncode != 0:
        raise BuildError("build failed: " + " ".join(str(c) for c in cmd[:3]) + " ...\n" + r.stderr[-3000:])


def build(init="ktest", ram=DEFAULT_RAM, OS=OS, out=None, rcc=None, rcc_skip=()):
    """Returns the hex file of the image and its size. OS: the source tree
    (scripts/os_mutants.py builds changed copies of it); out: where to build.
    rcc: the path of rcc, the project's C compiler (cc/): the programs of
    os/bin are then compiled by it instead of gcc, except those named in
    rcc_skip (scripts/cc_os_test.py); the library, kernel and firmware are
    gcc's either way."""
    prefix = isa.find_prefix()
    gcc, objcopy = prefix + "gcc", prefix + "objcopy"
    out = out or OUTDIR / (init if ram == DEFAULT_RAM else f"{init}.ram{ram}")
    out.mkdir(parents=True, exist_ok=True)
    CFLAGS = globals()["CFLAGS"] + [f"-I{OS / 'include'}"]

    sh([gcc, *CFLAGS, f"-T{OS / 'fw/fw.ld'}", *sorted((OS / "fw").glob("*.S")), *sorted((OS / "fw").glob("*.c")),
        "-lgcc", "-o", out / "fw.elf"])
    sh([objcopy, "-O", "binary", out / "fw.elf", out / "fw.bin"])
    fw = (out / "fw.bin").read_bytes()
    if len(fw) > FW_SIZE:
        raise BuildError("the firmware is larger than its 16 KiB")

    # User programs: every .c in os/user except the library. The one named
    # by --init is known to the kernel as "init" (and os/user/init.c, when
    # it is not the one, as "init.c").
    names = []
    for src in sorted((OS / "user").glob("*.c")):
        if src.stem == "ulib":
            continue
        sh([gcc, *CFLAGS, f"-T{OS / 'user/user.ld'}", "-Wl,-z,max-page-size=4096", "-Wl,--build-id=none",
            OS / "user/crt0.S", OS / "user/ulib.c", src, "-lgcc", "-o", out / f"{src.stem}.elf"])
        names.append(src.stem)
    if init not in names:
        raise BuildError(f"no program os/user/{init}.c")

    # The programs of os/bin, linked with the C library (os/libc). They are
    # not built into the kernel: build_disk puts them into /bin.
    libc = OS / "libc"
    if libc.exists():
        (out / "bin").mkdir(exist_ok=True)
        # gpu/driver: gpu_cmd.h, which builds the GPU's command lists (os/bin/gputest.c).
        # sw/npudemo: net.h, the neural engine's network and digits (os/bin/digits.c).
        lflags = [*CFLAGS, f"-I{libc / 'include'}", f"-I{isa.ROOT / 'gpu/driver'}",
                  f"-I{isa.ROOT / 'sw/npudemo'}", "-ffunction-sections",
                  "-fdata-sections"]
        objs = []
        for src in sorted(libc.glob("*.c")):
            sh([gcc, *lflags, "-c", src, "-o", out / f"bin/{src.stem}.o"])
            objs.append(out / f"bin/{src.stem}.o")
        sh([gcc, *lflags, "-c", libc / "crt0.S", "-o", out / "bin/crt0.o"])
        for src in sorted((OS / "bin").glob("*.c")):
            prog = src
            if rcc and src.stem not in rcc_skip:
                asm = out / f"bin/{src.stem}.rcc.s"
                sh([rcc, f"-I{isa.ROOT / 'cc/include'}", f"-I{libc / 'include'}", f"-I{OS / 'include'}",
                    f"-I{isa.ROOT / 'gpu/driver'}", f"-I{isa.ROOT / 'sw/npudemo'}", "-o", asm, src])
                prog = out / f"bin/{src.stem}.rcc.o"
                sh([gcc, *CFLAGS, "-c", asm, "-o", prog])
            sh([gcc, *lflags, f"-T{OS / 'user/user.ld'}", "-Wl,-z,max-page-size=4096", "-Wl,--build-id=none",
                "-Wl,--gc-sections", "-s", out / "bin/crt0.o", prog, *objs, "-lgcc",
                "-o", out / f"bin/{src.stem}.elf"])
    lines = ["# Generated by scripts/run_os.py: the programs built into the kernel.", "        .section .rodata"]
    for n in names:
        lines += ["        .balign 4", f"prog_{n}:", f'        .incbin "{out / (n + ".elf")}"', f"prog_{n}_end:",
                  f'name_{n}: .asciz "{"init" if n == init else "init.c" if n == "init" else n}"']
    lines += ["        .balign 4", "        .globl progs", "progs:"]
    for n in names:
        lines.append(f"        .word name_{n}, prog_{n}, prog_{n}_end")
    lines += ["        .globl nprogs", f"nprogs: .word {len(names)}"]
    (out / "progs.S").write_text("\n".join(lines) + "\n")

    sh([gcc, *CFLAGS, f"-I{OS / 'kernel'}", f"-T{OS / 'kernel/kernel.ld'}", f"-Wl,--defsym=__ram_size={ram}",
        *sorted((OS / "kernel").glob("*.S")), *sorted((OS / "kernel").glob("*.c")), out / "progs.S",
        "-lgcc", "-o", out / "kernel.elf"])
    sh([objcopy, "-O", "binary", out / "kernel.elf", out / "kernel.bin"])
    image = fw + b"\0" * (FW_SIZE - len(fw)) + (out / "kernel.bin").read_bytes()
    image += b"\0" * (-len(image) % 4)
    if len(image) > ram:
        raise BuildError("the image is larger than RAM")
    hexf = out / "os.hex"
    with hexf.open("w") as f:
        for (w,) in struct.iter_unpack("<I", image + b"\0" * (ram - len(image))):
            f.write(f"{w:08x}\n")
    return hexf, len(image)


def build_disk(hexf, blocks=2048, extra=None, tests=True):
    """A disk image with every user program in /bin, next to the OS image.
    extra: more files, path to contents. tests: the kernel's test programs
    too (os/user), not only the userland (os/bin)."""
    import osfs
    out = hexf.parent
    files = {}
    if tests:
        files = {f"/bin/{e.stem}": e.read_bytes() for e in sorted(out.glob("*.elf")) if e.stem not in ("fw", "kernel")}
    files.update({f"/bin/{e.stem}": e.read_bytes() for e in sorted((out / "bin").glob("*.elf"))})
    files["/tmp"] = None
    files.update(extra or {})
    disk = out / "disk.img"
    disk.write_bytes(osfs.mkfs(files, blocks))
    return disk


def run(hexf, on, typed, max_cycles, ram, disk=None, disk_out=None, disk_cut=0, cut_block=None, idle=0,
        prompts="$", idle_unasked=0, timeout=3000, frames=None, video=True, harts=None, interleave=None,
        extra=(), big=None, gpu2=False):
    """idle: type the lines of typed the other way (tb/tb_soc.v, +uart_idle):
    when the last thing printed was one of prompts and nothing for idle
    cycles. gpu2: the machine's GPU is GPU v2 (the model's +gpu2=1; on
    Verilator the SoC of `make gfx-test`, build/os2, with gpu/rtl/gpu2.v)."""
    harts = HARTS if harts is None else harts
    interleave = INTERLEAVE if interleave is None else interleave
    big = BIG if big is None else big
    args = [f"+hex={hexf}", f"+max_cycles={max_cycles}"]
    args += list(extra)     # more switches for the simulator (scripts/os_par.py --where)
    if idle:
        args += [f"+uart_idle={idle}", f"+uart_prompt={prompts}", f"+uart_idle_unasked={idle_unasked or idle}"]
    if frames:
        # Each form feed the system sends: the reference model writes the
        # framebuffer to <frames>NNNN.fb, the testbench what a monitor sees
        # in the next whole frame to <frames>NNNN.txt (scripts/os_gfx.py).
        args.append(f"+frames={frames}")
        if on == "ref":
            # Typed no faster than the RTL's UART delivers: the kernel
            # draws each character it echoes, and the firmware's buffer
            # of 64 bytes is all there is for a typist who is faster.
            args.append("+uart_gap=2340")
    if disk_cut:
        args.append(f"+disk_cut={disk_cut}")
    if cut_block is not None:
        args.append(f"+disk_cut_block={cut_block}")
    raw_out = None
    if on != "ref":
        # The testbenches read and write the disk as hex words.
        if disk:
            words = Path(str(disk) + f".{on}.hex")
            data = Path(disk).read_bytes()
            words.write_text("".join(f"{w:08x}\n" for (w,) in struct.iter_unpack("<I", data)))
            disk = words
        if disk_out:
            raw_out, disk_out = Path(disk_out), Path(str(disk_out) + ".hex")
            disk_out.unlink(missing_ok=True)
    if disk:
        args.append(f"+disk={disk}")
    if disk_out:
        args.append(f"+disk_out={disk_out}")
    if typed:
        args.append(f"+uart_in={typed}")
    if on == "ref":
        if not video:
            args.append("+video=0")     # a machine without the video device (the testbench always has it)
        if gpu2:
            args.append("+gpu2=1")
        cmd = [str(isa.BUILD / "ref/rv32_ref"), "+soc=1", "+smode=1", f"+ram={ram}"] + args
        if harts > 1:
            cmd.append(f"+harts={harts}")
            if big:
                cmd.append(f"+big={big}")
            if interleave:
                cmd.append(f"+interleave={interleave}")
    elif on == "verilator":
        # (Several cores: `make BUILD=build/os VEXTRA="$(OS_VEXTRA)" sim-mp-soc`.)
        # (Two kinds of core: `make BUILD=build/os VEXTRA="$(OS_VEXTRA)" sim-pe-soc PE_SOCS=4b2`.)
        sim = "os2/sim_soc" if gpu2 else "os/sim_soc" if harts == 1 else f"os/pe/soc{harts}b{big}" if big else f"os/mp/soc{harts}"
        cmd = [str(isa.BUILD / sim / "Vtb_soc")] + args
    else:
        cmd = ["vvp", "-n", str(isa.BUILD / "os/sim_soc_iverilog/tb.vvp")] + args
    r = subprocess.run(cmd, capture_output=True, timeout=timeout)
    if raw_out is not None:
        raw_out.unlink(missing_ok=True)
        if disk_out.exists():
            words = [int(w, 16) for line in disk_out.read_text().splitlines()
                     for w in line.split("//")[0].split() if not w.startswith("@")]
            raw_out.write_bytes(struct.pack(f"<{len(words)}I", *words))
    lines = r.stdout.decode("latin-1").splitlines(keepends=True)
    cut = next((i for i, l in enumerate(lines) if l.startswith("RESULT ")), len(lines))
    result = lines[cut].strip() if cut < len(lines) else "RESULT NONE"
    return result, "".join(lines[:cut])


def compare(output, expected):
    """A list of problems; empty if the output is what was expected."""
    got, want = output.splitlines(), expected.splitlines()
    for i, (g, w) in enumerate(zip(got, want)):
        if not run_soc.line_matches(g, w):
            return [f"line {i + 1}: got {g!r}, expected {w!r}"]
    if len(got) != len(want):
        n = min(len(got), len(want))
        return [f"{len(got)} lines of output, expected {len(want)}; first difference: " +
                (f"extra {got[n]!r}" if len(got) > n else f"missing {want[n]!r}")]
    return []


def expected_text(text, harts=None, big=None):
    """The expected console output on the machine of OS_HARTS and OS_BIG:
    with several harts the kernel says so in its second line, and with two
    kinds of core in its third; nothing else may differ."""
    harts = HARTS if harts is None else harts
    big = BIG if big is None else big
    if harts == 1:
        return text
    first, _, rest = text.partition("\n")
    kinds = f"rv32 kernel: {big} fast cores, {harts - big} small\n" if 0 < big < harts else ""
    return f"{first}\nrv32 kernel: {harts} processors\n{kinds}{rest}"


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--on", choices=["ref", "verilator", "iverilog"], default="ref")
    ap.add_argument("--init", default="ktest")
    ap.add_argument("--expect")
    ap.add_argument("--type", dest="typed")
    ap.add_argument("--max-cycles", type=int, default=400_000_000)
    ap.add_argument("--ram", type=lambda s: int(s, 0), default=DEFAULT_RAM)
    ap.add_argument("--build-only", action="store_true")
    ap.add_argument("--disk", help="disk image to attach; 'new' makes one with the user programs in /bin")
    ap.add_argument("--disk-out", help="where the simulator writes the disk when the run ends")
    ap.add_argument("-v", action="store_true", help="show the console output")
    a = ap.parse_args()

    try:
        hexf, size = build(a.init, a.ram)
    except BuildError as e:
        sys.exit(f"error: {e}")
    if a.build_only:
        print(f"{hexf}: {size} bytes")
        return
    typed = a.typed
    inp = OS / "tests" / f"{a.init}.input"
    if typed is None and inp.exists():
        typed = inp.read_text().strip()
    disk = build_disk(hexf) if a.disk == "new" else a.disk
    result, output = run(hexf, a.on, typed, a.max_cycles, a.ram, disk, a.disk_out)
    if a.v:
        sys.stdout.write(output)
    problems = []
    if not result.startswith("RESULT EXIT"):
        problems.append(f"the system did not shut down: {result}")
    expect = Path(a.expect) if a.expect else OS / "tests" / f"{a.init}.expected"
    problems += compare(output, expected_text(expect.read_text()))
    what = {"ref": "reference model", "verilator": "RTL, Verilator", "iverilog": "RTL, Icarus"}[a.on]
    cycles = result.split("cycles=")[-1] if "cycles=" in result else "?"
    if problems:
        print(f"OS {a.init} ({what}): FAILED")
        for p in problems:
            print("  " + p)
        if not a.v:
            print("  last output:\n    " + "\n    ".join(output.splitlines()[-15:]))
        sys.exit(1)
    oks = sum(1 for l in output.splitlines() if l.startswith("ok "))
    print(f"OS {a.init} ({what}): output as expected, {oks} tests ok, image {size} bytes, "
          f"{cycles} {'instructions' if a.on == 'ref' else 'clock cycles'}")


if __name__ == "__main__":
    main()
