#!/usr/bin/env python3
"""The January kit's bring-up ladder (january/START_HERE.md): simulate the
steps, build their bitstreams, and keep january/bitstreams/ and its manifest.

  scripts/january.py test     steps 1 to 3 as RTL on Icarus Verilog, with
                              short counters; step 3 runs three passes
  scripts/january.py prove    the step 3 test must be able to fail: seven
                              faults are put into copies of the memories
                              and each must be reported by the design
  scripts/january.py build    synthesis, place and route and bitstream for
                              steps 1 to 3 (build/january/<step>/), with
                              checks on timing and on the block RAMs of
                              step 3; then the netlists are simulated with
                              the same benches and the counters' real
                              lengths ('gate')
  scripts/january.py gate     only the netlist simulations
  scripts/january.py collect  copy the bitstreams of steps 1 to 3, of the
                              two board designs ('make synth'), of the
                              three fallbacks and of the board demo
                              ('make fallback-synth') into
                              january/bitstreams/ and write MANIFEST.txt:
                              commit, checksums, size and timing of each;
                              build the programs for the board into
                              january/programs/ with their own manifest.
                              Refuses if the working tree has uncommitted
                              changes to anything these are built from
  scripts/january.py verify   the files in january/bitstreams/ and
                              january/programs/ have the checksums their
                              manifests list, the manifests' commits are
                              ancestors of HEAD, and nothing the files are
                              built from has changed since those commits

'make january' runs test, build and collect; 'make january-test' (in 'make
check') runs test and verify.
"""
import hashlib
import json
import re
import shutil
import subprocess
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import build_boot  # noqa: E402
import synth  # noqa: E402

ROOT = Path(__file__).resolve().parent.parent
KIT = ROOT / "january"
OUT = ROOT / "build/january"
BOOT = ROOT / "build/boot"
TB = KIT / "tb/tb_steps.v"
UART = KIT / "src/kit_uart.v"
MEMS = [ROOT / "soc/soc_ram.v", ROOT / "soc/soc_bootrom.v"]

# name: (top module, sources, ports for the constraints file)
STEPS = {
    "step1_blink": ("step1_blink", [KIT / "src/step1_blink.v"], ["clk", "led_n"]),
    "step2_uart": ("step2_uart", [KIT / "src/step2_uart.v", UART],
                   ["clk", "uart_rx", "uart_tx", "led_n"]),
    "step3_bram": ("step3_bram", [KIT / "src/step3_bram.v", UART] + MEMS,
                   ["clk", "uart_tx", "led_n"]),
}
# The board designs that 'make synth' builds, as further steps of the ladder.
BOARD = {
    "step4_soc": ROOT / "build/fpga",
    "step5_video": ROOT / "build/fpga-video",
    # The fallbacks of fpga/tangnano9k/tn9k_fallbacks.v ('make fallback-synth').
    "fallback_banks": ROOT / "build/fpga-banks",
    "fallback_lut": ROOT / "build/fpga-lut",
    "fallback_slow": ROOT / "build/fpga-slow",
    # The board demo (fpga/tangnano9k/tn9k_demo.v, ROADMAP S7): sw/monitor
    # started from the ROM, no program to load ('make fallback-synth').
    "step6_demo": ROOT / "build/fpga-demo",
}
STEP3_OK = re.compile(r"step3 [0-9a-f]{4} RAM=ok   p=- a=0000 g=00000000 w=00000000 "
                      r"FB=ok   p=- a=0000 g=0 w=0 ROM=ok   g=([0-9a-f]{8}) w=\1")


def sh(cmd, **kw):
    return subprocess.run([str(c) for c in cmd], capture_output=True, text=True, cwd=ROOT, **kw)


def rom_sum():
    """The bootloader's ROM contents (written here if need be) and their sum."""
    build_boot.build(synth.RAM_BYTES, synth.BOOT_AW, BOOT)
    lo = [int(x, 16) for x in (BOOT / "boot_lo.hex").read_text().split()]
    hi = [int(x, 16) for x in (BOOT / "boot_hi.hex").read_text().split()]
    return sum((h << 16) | l for l, h in zip(lo, hi)) & 0xffffffff


def simulate(bench, files, args=(), defines=(), params=()):
    """Compile and run one bench on Icarus; return its output."""
    OUT.mkdir(parents=True, exist_ok=True)
    vvp = OUT / f"{bench}{'_gate' if 'SLOW' in defines else ''}.vvp"
    r = sh(["iverilog", "-g2005", "-s", bench, *[f"-D{d}" for d in defines],
            *[f"-P{bench}.{p}" for p in params], "-o", vvp, TB, *files])
    if r.returncode != 0:
        sys.exit(f"January kit: FAILED: {bench} does not compile\n{r.stderr[-1500:]}")
    return sh(["vvp", "-n", vvp, *args], timeout=3000).stdout


def step3_lines(out):
    return [l for l in out.splitlines() if l.startswith("step3 ")]


def judge(name, out, lines=1):
    """Problems with one bench's output (empty list: it passed)."""
    if name != "step3_bram":
        return [] if "RESULT PASS" in out else [next((l for l in out.splitlines() if "RESULT" in l),
                                                     "no result")]
    got = step3_lines(out)
    bad = [f"line not as expected: {l}" for l in got if not STEP3_OK.fullmatch(l)]
    if len(got) != lines:
        bad.append(f"{len(got)} report lines, expected {lines}")
    if "RESULT END step3: leds=0e framing_error=0" not in out:
        bad.append("LEDs or framing at the end: " + (out.splitlines() or ["nothing"])[-1])
    return bad


def test_rtl(srcdir=None, quiet=False):
    """Steps 1 to 3 as RTL. srcdir: a directory with altered copies of the
    memories (for 'prove'). Returns {step: problems}."""
    total = rom_sum()
    results = {}
    for name, (top, files, _) in STEPS.items():
        if srcdir:
            files = [srcdir / f.name if (srcdir / f.name).exists() else f for f in files]
        bench = "tb_" + top.split("_")[0]
        if name == "step3_bram":
            out = simulate(bench, files, ["+lines=3"], params=[f"ROM_SUM={total}"])
            results[name] = judge(name, out, 3)
            results[name + ":out"] = step3_lines(out)
        else:
            results[name] = judge(name, simulate(bench, files))
    if not quiet:
        for name in STEPS:
            print(f"January kit, {name} (RTL, Icarus): " +
                  ("passes" if not results[name] else "FAILED: " + "; ".join(results[name])))
    return results


# Faults for 'prove': (what, file, old text, new text, what the report must say).
FAULTS = [
    ("a store writes all four byte lanes", "soc_ram.v",
     "wire [3:0] b_we = b_en ? b_wstrb : 4'b0000;",
     "wire [3:0] b_we = (b_en && b_wstrb != 4'b0000) ? 4'b1111 : 4'b0000;", "RAM=FAIL p=D"),
    ("byte lane 1 stores lane 0's data", "soc_ram.v",
     "if (b_we[1]) lane1[b_addr] <= b_wdata[15:8];", "if (b_we[1]) lane1[b_addr] <= b_wdata[7:0];",
     "RAM=FAIL p=B"),
    ("the instruction port has two lanes swapped", "soc_ram.v",
     "a_rdata <= {lane3[a_addr], lane2[a_addr], lane1[a_addr], lane0[a_addr]};",
     "a_rdata <= {lane2[a_addr], lane3[a_addr], lane1[a_addr], lane0[a_addr]};", "RAM=FAIL p=b"),
    ("one word of one lane is never written", "soc_ram.v",
     "if (b_we[2]) lane2[b_addr] <= b_wdata[23:16];",
     "if (b_we[2] && b_addr != 4097) lane2[b_addr] <= b_wdata[23:16];", "RAM=FAIL p=B a=1001"),
    ("a pixel keeps only three bits", "step3_bram.v",
     "if (fb_we) fb[addr[FB_AW-1:0]] <= fb_wdata;",
     "if (fb_we) fb[addr[FB_AW-1:0]] <= {1'b0, fb_wdata[2:0]};", "FB=FAIL p=F"),
    ("the picture port reads the neighbouring pixel", "step3_bram.v",
     "fb_vid <= fb[addr2[FB_AW-1:0]];", "fb_vid <= fb[addr2[FB_AW-1:0] ^ 1'b1];", "FB=FAIL p=f"),
    ("the ROM delivers the two halves of each word swapped", "soc_bootrom.v",
     "rdata <= {hi[addr], lo[addr]};", "rdata <= {lo[addr], hi[addr]};", "ROM=FAIL"),
]


def prove():
    base = test_rtl(quiet=True)
    if any(base[n] for n in STEPS):
        sys.exit("January kit: FAILED: the unchanged design does not pass, so no fault means anything")
    work = OUT / "prove"
    survived = 0
    for what, fname, old, new, sign in FAULTS:
        shutil.rmtree(work, ignore_errors=True)
        work.mkdir(parents=True)
        src = next(f for f in STEPS["step3_bram"][1] if f.name == fname)
        text = src.read_text()
        if text.count(old) != 1:
            sys.exit(f"January kit: FAILED: fault '{what}' no longer applies to {fname}")
        (work / fname).write_text(text.replace(old, new))
        r = test_rtl(srcdir=work, quiet=True)
        lines = r["step3_bram:out"]
        ok = bool(r["step3_bram"]) and any(sign in l for l in lines)
        survived += not ok
        shown = next((l for l in lines if "FAIL" in l), lines[0] if lines else "no report")
        print(f"  {'REPORTED' if ok else 'MISSED  '} {what}: {shown}")
    print(f"January kit, step 3: {len(FAULTS) - survived} of {len(FAULTS)} injected memory faults "
          f"are reported by the design")
    sys.exit(1 if survived else 0)


def constraints(ports, path):
    """The lines of the board's constraints file that are about these ports."""
    keep = []
    for line in synth.CST.read_text().splitlines():
        m = re.match(r'IO_(?:LOC|PORT)\s+"(\w+)', line)
        if m and m[1] in ports:
            keep.append(line)
    path.write_text("// Written by scripts/january.py from fpga/tangnano9k/tn9k.cst, which has\n"
                    "// the source of every pin.\n" + "\n".join(keep) + "\n")


def build():
    total = rom_sum()
    figures = {}
    for name, (top, files, ports) in STEPS.items():
        out = OUT / name
        out.mkdir(parents=True, exist_ok=True)
        rel = out.relative_to(ROOT)
        constraints(ports, out / "pins.cst")
        chparam = f"chparam -set ROM_SUM {total} {top}; " if name == "step3_bram" else ""
        srcs = " ".join(str(f.relative_to(ROOT)) for f in files)
        steps = [
            ("yosys", [synth.YOSYS, "-q", "-l", rel / "yosys.log", "-p",
                       f"read_verilog {srcs}; {chparam}synth_gowin -top {top} {synth.SYNTH_OPTS} "
                       f"-json {rel}/{name}.json; write_verilog -noattr {rel}/{name}_synth.v"]),
            ("nextpnr", [synth.NEXTPNR, "--json", rel / f"{name}.json", "--write", rel / f"{name}_pnr.json",
                         "--device", synth.DEVICE, "--vopt", f"family={synth.FAMILY}",
                         "--vopt", f"cst={rel}/pins.cst", "--freq", synth.CLOCK_MHZ,
                         "--timing-allow-fail", "--report", rel / "report.json"]),
            ("gowin_pack", [synth.GOWIN_PACK, "-d", synth.FAMILY, "-o", rel / f"{name}.fs",
                            rel / f"{name}_pnr.json"]),
        ]
        for what, cmd in steps:
            r = sh(cmd)
            (out / f"{what}.out").write_text(r.stdout + r.stderr)
            if r.returncode != 0:
                sys.exit(f"January kit: FAILED: {what} for {name} (log: {rel}/{what}.out)\n" +
                         "\n".join((r.stdout + r.stderr).splitlines()[-10:]))
        log = (out / "nextpnr.out").read_text()
        util = {m[1]: int(m[2]) for m in re.finditer(r"^Info:\s+(\w+):\s+(\d+)/\s*(\d+)\s+\d+%$", log, re.M)}
        fmax = min(c["achieved"] for c in json.loads((out / "report.json").read_text())["fmax"].values())
        cells = json.loads((out / f"{name}.json").read_text())["modules"][top]["cells"]
        problems = []
        if fmax < synth.CLOCK_MHZ:
            problems.append(f"timing: {fmax:.2f} MHz")
        blocks = sorted((c["type"], synth.param_int(c["parameters"].get("BIT_WIDTH_0", c["parameters"].get("BIT_WIDTH"))))
                        for c in cells.values() if c["type"] in synth.BSRAM_TYPES)
        want = sorted([("DPB", 2)] * 16 + [("DPB", 4)] * 5 + [("SPX9", 18)] * 2) if name == "step3_bram" else []
        if blocks != want:
            problems.append(f"block RAMs are {blocks}, expected {want}")
        if problems:
            sys.exit(f"January kit: FAILED: {name}: " + "; ".join(problems))
        figures[name] = {"lut": util.get("LUT4", 0), "ff": util.get("DFF", 0),
                         "bsram": util.get("BSRAM", 0), "fmax": round(fmax, 2)}
        print(f"January kit, {name}: bitstream built; {util.get('LUT4', 0)} LUT sites, "
              f"{util.get('DFF', 0)} flip-flops, {util.get('BSRAM', 0)} block RAMs, fmax {fmax:.2f} MHz")
    (OUT / "figures.json").write_text(json.dumps(figures, indent=1))
    gate()


def gate():
    """The netlists of steps 1 to 3 with the same benches and real counters."""
    gowin = Path(sh([synth.VENV / "python3", "-c",
                     "import yowasp_yosys, os; print(os.path.join(os.path.dirname("
                     "yowasp_yosys.__file__), 'share/gowin/cells_sim.v'))"]).stdout.strip())
    # This project's block RAM models take the place of the empty ones in
    # yosys' file. Icarus does not accept a module defined twice, so those
    # are cut out of a copy of yosys' file.
    models = ROOT / "tb/gowin_bsram_sim.v"
    mine = set(re.findall(r"^module\s+(\w+)", models.read_text(), re.M))
    cells = re.sub(r"^module\s+(\w+)\b.*?^endmodule\n",
                   lambda m: "" if m[1] in mine else m[0], gowin.read_text(), flags=re.M | re.S)
    OUT.mkdir(parents=True, exist_ok=True)
    (OUT / "gowin_cells.v").write_text(cells)
    bad = 0
    for name, (top, _, _) in STEPS.items():
        netlist = OUT / name / f"{name}_synth.v"
        if not netlist.exists():
            sys.exit(f"January kit: FAILED: {netlist.relative_to(ROOT)} is missing (scripts/january.py build)")
        out = simulate("tb_" + top.split("_")[0], [netlist, models, OUT / "gowin_cells.v"],
                       defines=["SLOW"])
        problems = judge(name, out, 1)
        bad += bool(problems)
        print(f"January kit, {name} (netlist after synthesis, Icarus): " +
              ("passes" if not problems else "FAILED: " + "; ".join(problems)))
    if bad:
        sys.exit(1)


def git(*args):
    return sh(["git", *args]).stdout.strip()


# What the bitstreams are built from.
SOURCES = ["rtl", "soc", "fpga", "january/src", "sw/boot", "scripts/synth.py", "scripts/build_boot.py",
           # step6_demo's ROM holds the monitor.
           "sw/monitor", "sw/common", "scripts/build_romload.py"]


def collect():
    dirty = git("status", "--porcelain", "--", *SOURCES)
    if dirty:
        sys.exit("January kit: FAILED: uncommitted changes in what the bitstreams are built from; "
                 "commit them first, so that the manifest can name the commit:\n" + dirty)
    dest = KIT / "bitstreams"
    dest.mkdir(parents=True, exist_ok=True)
    figures = json.loads((OUT / "figures.json").read_text())
    rows = []
    for name in STEPS:
        shutil.copyfile(OUT / name / f"{name}.fs", dest / f"{name}.fs")
        f = figures[name]
        rows.append((name, f"{f['lut']} LUT sites, {f['ff']} flip-flops, {f['bsram']} block RAMs, "
                           f"fmax {f['fmax']:.2f} MHz"))
    for name, where in BOARD.items():
        if not (where / "passed.stamp").exists():
            sys.exit(f"January kit: FAILED: {where.relative_to(ROOT)} has no bitstream that passed "
                     f"('make synth', 'make fallback-synth')")
        shutil.copyfile(where / "tn9k.fs", dest / f"{name}.fs")
        s = (where / "summary.txt").read_text()
        lut = re.search(r"LUT sites.*?(\d+) of", s)[1]
        ff = re.search(r"flip-flops\s+(\d+) of", s)[1]
        ram = re.search(r"block RAMs\s+(\d+) of", s)[1]
        fmax = re.search(r"fmax ([\d.]+) MHz", s)[1]
        rows.append((name, f"{lut} LUT sites, {ff} flip-flops, {ram} block RAMs, fmax {fmax} MHz"))
    tools = (BOARD["step4_soc"] / "summary.txt").read_text()
    tools = re.search(r"tools: (.*)", tools)[1].replace("Preparing to run yowasp-nextpnr-himbaechel-gowin. "
                                                         "This might take a while...", "nextpnr-himbaechel (yowasp)")
    text = ("# Bitstreams for the Sipeed Tang Nano 9K (GW1NR-LV9QN88PC6/I5). Written by\n"
            "# scripts/january.py collect; 'make january' rebuilds everything here.\n"
            f"# Built from commit {git('rev-parse', 'HEAD')}\n"
            f"# Tools: {tools}\n"
            "#\n# sha256  file  what nextpnr reported\n")
    for name, what in rows:
        digest = hashlib.sha256((dest / f"{name}.fs").read_bytes()).hexdigest()
        text += f"{digest}  {name}.fs  {what}\n"
    (dest / "MANIFEST.txt").write_text(text)
    sys.stdout.write(text)
    collect_programs()


# Programs for the board's 32 KiB, so that nothing has to be compiled in
# January: name -> (program under sw/, -march, extra compiler flags, what).
PROGRAMS = {
    "tiny": ("tiny", "rv32i", "", "86 bytes of assembly: prints one line and lights LEDs"),
    "hello": ("hello", "rv32imac", "", "sw/hello: UART, multiply and divide, LEDs, buttons, interrupts, faults"),
    "echo": ("echo", "rv32imac", "", "sw/echo: answers lines typed on the UART"),
    "memtest": ("memtest", "rv32imac", "", "sw/memtest: writes and reads back all of RAM above itself"),
    "fbtest": ("fbtest", "rv32imac", "", "sw/fbtest: the video test pattern, two pictures (step 5)"),
    "demo": ("demo", "rv32imac", "-DDEMO_FOREVER", "sw/demo, repeating until reset (step 5)"),
    "monitor": ("monitor", "rv32imac", "", "sw/monitor: a command line with small programs, the board demo (S7)"),
}
PROGRAM_SOURCES = ["sw/common"] + sorted({"sw/" + v[0] for v in PROGRAMS.values()}) + ["scripts/run_soc.py"]


def collect_programs():
    import os
    import run_isa_tests as isa
    import run_soc
    dirty = git("status", "--porcelain", "--", *PROGRAM_SOURCES)
    if dirty:
        sys.exit("January kit: FAILED: uncommitted changes in the programs' sources:\n" + dirty)
    dest = KIT / "programs"
    dest.mkdir(parents=True, exist_ok=True)
    prefix = isa.find_prefix()
    gcc = sh([prefix + "gcc", "--version"]).stdout.splitlines()[0]
    text = ("# Programs for the Tang Nano 9K designs of steps 4 and 5: raw binaries linked at\n"
            "# 0x80000000 for 32 KiB of RAM, to be sent with scripts/upload.py PORT --bin FILE.\n"
            "# Written by scripts/january.py collect.\n"
            f"# Built from commit {git('rev-parse', 'HEAD')}\n"
            f"# Compiler: {gcc}\n"
            "#\n# sha256  file  bytes  what\n")
    for name, (prog, march, flags, what) in PROGRAMS.items():
        os.environ["SW_CFLAGS"] = flags
        hexf, size = run_soc.build(prefix, prog, march, synth.RAM_BYTES)
        data = hexf.with_suffix(".bin").read_bytes()
        (dest / f"{name}.bin").write_bytes(data)
        text += f"{hashlib.sha256(data).hexdigest()}  {name}.bin  {size}  {what}\n"
    os.environ["SW_CFLAGS"] = ""
    (dest / "MANIFEST.txt").write_text(text)
    sys.stdout.write(text)


def verify_manifest(manifest, expect, sources):
    """Problems with one directory of prebuilt files."""
    if not manifest.exists():
        return [f"{manifest.relative_to(ROOT)} is missing"], "?"
    text = manifest.read_text()
    bad, n = [], 0
    for line in text.splitlines():
        if line.startswith("#") or not line.strip():
            continue
        digest, name = line.split()[:2]
        n += 1
        f = manifest.parent / name
        if not f.exists() or hashlib.sha256(f.read_bytes()).hexdigest() != digest:
            bad.append(f"{name} is missing or does not have the manifest's checksum")
    commit = re.search(r"Built from commit ([0-9a-f]{40})", text)
    if not commit or sh(["git", "merge-base", "--is-ancestor", commit[1], "HEAD"]).returncode != 0:
        bad.append(f"the commit in {manifest.relative_to(ROOT)} is not an ancestor of HEAD")
    else:
        # Has anything these files are built from changed since?
        changed = git("diff", "--name-only", commit[1], "HEAD", "--", *sources)
        if changed:
            bad.append("built from an older state of: " + ", ".join(changed.split()) +
                       " ('make january' rebuilds)")
    if n != expect:
        bad.append(f"{n} files listed in {manifest.relative_to(ROOT)}, expected {expect}")
    return bad, (commit[1][:7] if commit else "?")


def verify():
    bad1, c1 = verify_manifest(KIT / "bitstreams/MANIFEST.txt", len(STEPS) + len(BOARD), SOURCES)
    bad2, c2 = verify_manifest(KIT / "programs/MANIFEST.txt", len(PROGRAMS), PROGRAM_SOURCES)
    if bad1 or bad2:
        print("January kit, prebuilt files: FAILED")
        for b in bad1 + bad2:
            print("  " + b)
        sys.exit(1)
    print(f"January kit, prebuilt files: {len(STEPS) + len(BOARD)} bitstreams (built from commit {c1}) and "
          f"{len(PROGRAMS)} programs (from {c2}) match their manifests, and nothing they are built "
          f"from has changed since")


def main():
    cmd = sys.argv[1] if len(sys.argv) > 1 else ""
    if cmd == "test":
        r = test_rtl()
        sys.exit(1 if any(r[n] for n in STEPS) else 0)
    elif cmd in ("prove", "build", "gate", "collect", "verify"):
        globals()[cmd]()
    else:
        sys.exit(__doc__)


if __name__ == "__main__":
    main()
