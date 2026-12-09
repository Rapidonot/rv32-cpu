#!/usr/bin/env python3
"""Build the Tang Nano 9K bitstream with the open-source Gowin flow and
report what the design uses: 'make synth'.

Steps, each with its log in build/fpga/:
  1. scripts/build_boot.py   the bootloader, for the boot ROM's contents
  2. yosys synth_gowin       -> tn9k.json, tn9k_synth.v (the netlist that
                                'make board-gate' simulates), stat.txt
  3. nextpnr-himbaechel      place and route for GW1NR-LV9QN88PC6/I5 with
                                fpga/tangnano9k/tn9k.cst -> tn9k_pnr.json,
                                report.json
  4. gowin_pack              -> tn9k.fs, the bitstream
  5. the report (build/fpga/summary.txt) and four checks:
       - at least 15% of the LUTs are spare (ROADMAP.md, M9)
       - timing is met at the board's 27 MHz
       - the memories became block RAM in exactly the configuration
         docs/FPGA.md describes as safe, and nothing else did
       - the bitstream exists

The tools are the ones scripts/setup.sh installs into build/fpga-venv
(yowasp-yosys, yowasp-nextpnr-himbaechel-gowin, apycula from PyPI); set
YOSYS, NEXTPNR and GOWIN_PACK in the environment to use others.

A stamp records the inputs (RTL, soc/, fpga/, the bootloader, this script
and the tool versions) of the last run that passed; with unchanged inputs
the run is skipped and the last summary shown, unless --force is given.

Options: --seed N (nextpnr's seed, default 1), --param NAME=VALUE (a
parameter of tn9k_top, for experiments; such a run goes to
build/fpga-<params> and never writes the stamp), --design video (the
design with the HDMI output, fpga/tangnano9k/tn9k_video_top.v and
tn9k_video.cst, into build/fpga-video with the same file names and checks,
plus the framebuffer's block RAMs and the video cells).
"""
import argparse
import hashlib
import json
import os
import re
import subprocess
import sys
import time
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
VENV = ROOT / "build/fpga-venv/bin"
YOSYS = os.environ.get("YOSYS", str(VENV / "yowasp-yosys"))
NEXTPNR = os.environ.get("NEXTPNR", str(VENV / "yowasp-nextpnr-himbaechel-gowin"))
GOWIN_PACK = os.environ.get("GOWIN_PACK", str(VENV / "gowin_pack"))

DEVICE = "GW1NR-LV9QN88PC6/I5"
FAMILY = "GW1N-9C"
CLOCK_MHZ = 27.0
MIN_SPARE = 0.15
TOP = "tn9k_top"
# -nowidelut: yosys maps to LUT4s only, without the MUX2_LUT5..8 cells that
# combine them into wider functions. Measured on this design (PROGRESS.md,
# 2026-12-07): 6,162 LUT sites and 33.8 MHz with it, 7,021 and 25.8 MHz
# without.
SYNTH_OPTS = os.environ.get("SYNTH_OPTS", "-nowidelut")
CST = ROOT / "fpga/tangnano9k/tn9k.cst"
RAM_BYTES, BOOT_AW = 8192 * 4, 8        # as in tn9k_top.v and rv32_soc.v

# What the memories must become (docs/FPGA.md, "Block RAM"): [(cell type,
# how many, the parameters that matter)]; the first parameter listed tells
# the groups of one cell type apart.
BSRAM_EXPECTED = [
    # RAM: 4 lanes x 8192 x 8 bits as 16 true dual-port blocks of 8192 x 2.
    # yosys puts the data port on the block's port A, which writes in "no
    # change" mode (WRITE_MODE0 = 0); port B is the instruction port and
    # never writes. No output registers (READ_MODE 0).
    ("DPB", 16, {"BIT_WIDTH_0": 2, "BIT_WIDTH_1": 2, "READ_MODE0": 0, "READ_MODE1": 0,
                 "WRITE_MODE0": 0}),
    # Boot ROM: two single-port blocks of 256 x 16 (in the 18-bit type),
    # never written.
    ("SPX9", 2, {"BIT_WIDTH": 18, "READ_MODE": 0}),
]
BSRAM_TYPES = {"SP", "SPX9", "SDPB", "SDPX9B", "DPB", "DPX9B", "pROM", "pROMX9"}


# --design video: the design with the HDMI output (tn9k_video_top.v), into
# build/fpga-video. Its memories are the plain design's and the framebuffer.
VIDEO_TOP = "tn9k_video_top"
VIDEO_CST = ROOT / "fpga/tangnano9k/tn9k_video.cst"
VIDEO_SERIAL_MHZ = 135.0        # the serialisers' clock, five times the pixel clock
VIDEO_BSRAM_EXPECTED = BSRAM_EXPECTED + [
    # Framebuffer: 19200 x 4 bits as 5 true dual-port blocks of 4096 x 4,
    # selected by their write enables and a multiplexer on their outputs.
    # Port A is the processor's ("no change" on a write), port B the
    # picture's, which never writes.
    ("DPB", 5, {"BIT_WIDTH_0": 4, "BIT_WIDTH_1": 4, "READ_MODE0": 0, "READ_MODE1": 0,
                "WRITE_MODE0": 0}),
]


# --design banks, lut, slow: the fallback designs of
# fpga/tangnano9k/tn9k_fallbacks.v, into build/fpga-<name>. name: (top
# module, block RAMs expected, clocks nextpnr should find).
FALLBACKS = {
    # RAM as 16 blocks of 2048 x 8 (yosys uses the 9-bit-wide type for
    # them), the boot ROM as in the design.
    "banks": ("tn9k_banks", [("DPX9B", 16, {"BIT_WIDTH_0": 9, "BIT_WIDTH_1": 9, "READ_MODE0": 0,
                                           "READ_MODE1": 0, "WRITE_MODE0": 0}),
                             BSRAM_EXPECTED[1]], 1),
    "lut": ("tn9k_lut", [], 1),
    # One clock for nextpnr: the half-rate clock from the flip-flop (the
    # oscillator drives nothing but that flip-flop). It is held to the same
    # 27 MHz as the design although it runs at 13.5.
    "slow": ("tn9k_slow", BSRAM_EXPECTED, 1),
    # The board demo (tn9k_demo.v, ROADMAP S7): 16 KiB of RAM as 8 true
    # dual-port blocks of 4096 x 4 (as the design's, but half as many and
    # twice as wide), and a ROM of 16 KiB holding the monitor's copying
    # program (scripts/build_romload.py) as 8 single-port blocks of 4096 x 4,
    # never written. Measured 2026-12-09: 16 of 26 blocks.
    "demo": ("tn9k_demo", [("DPB", 8, {"BIT_WIDTH_0": 4, "BIT_WIDTH_1": 4, "READ_MODE0": 0,
                                       "READ_MODE1": 0, "WRITE_MODE0": 0}),
                           ("SP", 8, {"BIT_WIDTH": 4, "READ_MODE": 0})], 1),
}
LUT_RAM_BYTES = 512         # RAM_WORDS of tn9k_lut


def sources():
    common = sorted((ROOT / "rtl").glob("*.v")) + sorted((ROOT / "soc").glob("*.v"))
    if TOP == "tn9k_demo":
        return common + [ROOT / "fpga/tangnano9k/tn9k_demo.v"]
    if TOP in [f[0] for f in FALLBACKS.values()]:
        return common + [ROOT / "fpga/tangnano9k/tn9k_top.v", ROOT / "fpga/tangnano9k/tn9k_fallbacks.v"]
    if TOP == VIDEO_TOP:
        return common + [ROOT / "fpga/tangnano9k/tn9k_video_top.v",
                         ROOT / "fpga/tangnano9k/tmds_encoder.v"]
    return common + [ROOT / "fpga/tangnano9k/tn9k_top.v"]


def version(tool):
    try:
        r = subprocess.run([tool, "--version"], capture_output=True, text=True, timeout=120)
        return (r.stdout + r.stderr).strip().splitlines()[0]
    except (OSError, IndexError, subprocess.TimeoutExpired):
        return "missing"


def digest(versions):
    h = hashlib.sha256("\n".join(versions).encode())
    extra = []
    if TOP == "tn9k_demo":
        # The demo's ROM holds sw/monitor (scripts/build_romload.py), so a
        # change to the monitor or its library must rebuild the bitstream.
        extra = sorted(f for d in ("sw/monitor", "sw/common") for f in (ROOT / d).rglob("*") if f.is_file())
        extra += [ROOT / "scripts/build_romload.py"]
    for f in sources() + [CST, ROOT / "sw/boot/boot.S", ROOT / "scripts/build_boot.py", Path(__file__)] + extra:
        h.update(f.name.encode() + b"\0" + f.read_bytes())
    return h.hexdigest()


def run(what, cmd, log):
    t = time.time()
    r = subprocess.run(cmd, cwd=ROOT, capture_output=True, text=True)
    log.write_text(r.stdout + r.stderr)
    if r.returncode != 0:
        tail = "\n".join((r.stdout + r.stderr).splitlines()[-15:])
        sys.exit(f"Synthesis: {what} failed (log: {log})\n{tail}")
    return time.time() - t


def param_int(v):
    """A parameter value from yosys' JSON: a string of bits, or a number."""
    if isinstance(v, int):
        return v
    return int(v, 2) if re.fullmatch(r"[01]+", v) else v


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--force", action="store_true")
    ap.add_argument("--seed", type=int, default=1)
    ap.add_argument("--param", action="append", default=[], metavar="NAME=VALUE")
    ap.add_argument("--design", default="plain", choices=["plain", "video"] + sorted(FALLBACKS))
    a = ap.parse_args()

    global TOP, CST, BSRAM_EXPECTED
    video = a.design == "video"
    n_clocks = 1
    fallback = a.design in FALLBACKS
    if video:
        TOP, CST, BSRAM_EXPECTED = VIDEO_TOP, VIDEO_CST, VIDEO_BSRAM_EXPECTED
    if fallback:
        TOP, BSRAM_EXPECTED, n_clocks = FALLBACKS[a.design]

    experiment = bool(a.param) or a.seed != 1
    tag = "-".join(p.replace("=", "") for p in a.param) + (f"-seed{a.seed}" if a.seed != 1 else "")
    out = ROOT / ("build/fpga" + ("-video" if video else "") + ("-" + a.design if fallback else "") +
                  ("-" + tag.strip("-") if experiment else ""))
    out.mkdir(parents=True, exist_ok=True)
    rel = out.relative_to(ROOT)

    versions = [version(YOSYS), version(NEXTPNR), "gowin_pack: Apycula " + subprocess.run(
        [str(Path(GOWIN_PACK).parent / "python3"), "-c",
         "import importlib.metadata as m; print(m.version('apycula'))"],
        capture_output=True, text=True).stdout.strip()]
    if "missing" in versions[:2]:
        sys.exit("Synthesis: yosys or nextpnr for Gowin is not installed (scripts/setup.sh installs them)")
    stamp, want, summary = out / "passed.stamp", digest(versions), out / "summary.txt"
    if not experiment and not a.force and stamp.exists() and stamp.read_text() == want and summary.exists():
        print("Synthesis: the design, the bootloader and the tools are unchanged since the last run, "
              "which passed (--force runs it again):")
        sys.stdout.write(summary.read_text())
        return

    stamp.unlink(missing_ok=True)
    sys.path.insert(0, str(ROOT / "scripts"))
    import build_boot
    boot_bytes = build_boot.build(RAM_BYTES, BOOT_AW, ROOT / "build/boot")
    if a.design == "lut":
        build_boot.build(LUT_RAM_BYTES, BOOT_AW, ROOT / "build/boot-lut")
    if a.design == "demo":
        import build_romload
        build_romload.build("monitor", 16384, 12)

    chparam = "".join(f"chparam -set {p.split('=')[0]} {p.split('=')[1]} {TOP}; " for p in a.param)
    srcs = " ".join(str(s.relative_to(ROOT)) for s in sources())
    t_syn = run("yosys", [YOSYS, "-q", "-l", str(rel / "yosys.log"), "-p",
                          f"read_verilog {srcs}; {chparam}synth_gowin -top {TOP} {SYNTH_OPTS} -json {rel}/tn9k.json; "
                          f"write_verilog -noattr {rel}/tn9k_synth.v; tee -o {rel}/stat.txt stat"],
                out / "yosys.out")
    t_pnr = run("nextpnr", [NEXTPNR, "--json", str(rel / "tn9k.json"), "--write", str(rel / "tn9k_pnr.json"),
                            "--device", DEVICE, "--vopt", f"family={FAMILY}",
                            "--vopt", f"cst={CST.relative_to(ROOT)}", "--freq", str(CLOCK_MHZ),
                            "--seed", str(a.seed), "--timing-allow-fail",
                            "--report", str(rel / "report.json")],
                out / "nextpnr.log")
    run("gowin_pack", [GOWIN_PACK, "-d", FAMILY, "-o", str(rel / "tn9k.fs"), str(rel / "tn9k_pnr.json")],
        out / "gowin_pack.log")

    # ---- the figures
    log = (out / "nextpnr.log").read_text()
    # nextpnr's own table, printed after packing: sites used of each kind.
    # (The LUT4 line counts every LUT site that is taken, whether by a LUT,
    # by an adder cell or by distributed RAM.)
    util = {m[1]: (int(m[2]), int(m[3])) for m in
            re.finditer(r"^Info:\s+(\w+):\s+(\d+)/\s*(\d+)\s+\d+%$", log, re.M)}
    report = json.loads((out / "report.json").read_text())
    clocks = report["fmax"]
    fmax = min(c["achieved"] for c in clocks.values())
    cells = json.loads((out / "tn9k.json").read_text())["modules"][TOP]["cells"]
    kinds = {}
    for c in cells.values():
        kinds[c["type"]] = kinds.get(c["type"], 0) + 1

    lut, lut_all = util["LUT4"]
    problems = []
    # (A fallback only has to fit: it is not what the roadmap's 15% is about.)
    if lut > (1 - MIN_SPARE) * lut_all and not fallback:
        problems.append(f"LUTs: {lut} of {lut_all} used, less than {MIN_SPARE:.0%} spare")
    # One clock for all the logic. (In the video design nextpnr reports only
    # the pixel clock: the 135 MHz clock goes to the four serialisers and to
    # nothing in the fabric, so there is no path for it to time.)
    if len(clocks) != n_clocks:
        problems.append(f"expected {n_clocks} clock(s), nextpnr found {sorted(clocks)}")
    if fmax < CLOCK_MHZ:
        problems.append(f"timing: {fmax:.2f} MHz, the board's clock is {CLOCK_MHZ:g} MHz")
    bsram = {t: n for t, n in kinds.items() if t in BSRAM_TYPES}
    if not a.param:
        claimed = set()
        for typ, n, params in BSRAM_EXPECTED:
            key, val = next(iter(params.items()))
            names = [name for name, c in cells.items() if c["type"] == typ and
                     param_int(c["parameters"].get(key)) == val]
            got = [cells[name] for name in names]
            claimed |= set(names)
            if len(got) != n:
                problems.append(f"block RAM: expected {n} {typ} with {key} = {val}, found {len(got)}")
            for c in got:
                for k, v in params.items():
                    if param_int(c["parameters"].get(k)) != v:
                        problems.append(f"block RAM: a {typ} has {k} = {param_int(c['parameters'].get(k))}, expected {v}")
                        break
        # Every block RAM is enabled all the time (its clock-enable pins are
        # tied high): nothing relies on a disabled block holding its output.
        vcc = {b for c in cells.values() if c["type"] == "VCC" for b in c["connections"]["V"]}
        for c in cells.values():
            if c["type"] in BSRAM_TYPES:
                for pin, bits in c["connections"].items():
                    if pin.startswith("CE") and not set(bits) <= vcc | {"1"}:
                        problems.append(f"block RAM: a {c['type']} has {pin} not tied high")
        extra = sorted(name for name, c in cells.items() if c["type"] in BSRAM_TYPES and name not in claimed)
        if extra:
            problems.append(f"block RAM: unexpected cells {extra[:4]}")
    if not (out / "tn9k.fs").exists() or (out / "tn9k.fs").stat().st_size < 100000:
        problems.append("no bitstream")

    def line(name, key):
        u, n = util.get(key, (0, 0))
        return f"  {name:<34}{u:>6} of {n:<6} {100 * u / n if n else 0:5.1f}%\n"
    if video:
        # The video cells must be there, once each (four serialisers).
        for typ, n in (("rPLL", 1), ("CLKDIV", 1), ("OSER10", 4), ("ELVDS_OBUF", 4)):
            if kinds.get(typ, 0) != n:
                problems.append(f"video: expected {n} {typ}, found {kinds.get(typ, 0)}")
    text = (f"Tang Nano 9K ({DEVICE}), {TOP}" + (f", {' '.join(a.param)}" if a.param else "") +
            (f", seed {a.seed}" if a.seed != 1 else "") + "\n" +
            line("LUT sites (LUTs, adders, LUT RAM)", "LUT4") +
            f"    of which: LUTs {sum(n for t, n in kinds.items() if re.fullmatch('LUT[1-4]', t))}, "
            f"adder cells {util.get('ALU', (0, 0))[0]}, LUT RAM cells {kinds.get('RAM16SDP4', 0)}\n" +
            line("flip-flops", "DFF") +
            line("block RAMs", "BSRAM") +
            f"    of which: {', '.join(f'{n} {t}' for t, n in sorted(bsram.items()))}\n" +
            f"  fmax {fmax:.2f} MHz (needed: {CLOCK_MHZ:g} MHz, margin {100 * (fmax / CLOCK_MHZ - 1):+.1f}%)\n"
            f"  bootloader {boot_bytes} bytes of {4 << BOOT_AW}; bitstream {rel}/tn9k.fs\n"
            f"  tools: {'; '.join(versions)}\n"
            f"  times: synthesis {t_syn:.0f} s, place and route {t_pnr:.0f} s\n")
    summary.write_text(text)
    sys.stdout.write(text)
    if problems:
        print("Synthesis: FAILED")
        for p in problems:
            print("  " + p)
        sys.exit(1)
    if not experiment:
        stamp.write_text(want)
    print("Synthesis: fits and meets timing")


if __name__ == "__main__":
    main()
