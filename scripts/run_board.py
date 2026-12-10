#!/usr/bin/env python3
"""Run the board design (fpga/tangnano9k/tn9k_top.v) in simulation, loading
programs through its UART bootloader exactly as scripts/upload.py does on
the real board, and check everything it sends back.

Usage: scripts/run_board.py [--sim verilator|iverilog|gate] [--test quick|full]
                            [--prog NAME] [--march M] [-v]

--sim gate runs the netlist that 'make synth' wrote (build/fpga/tn9k_synth.v)
with yosys' simulation models of the Gowin cells, instead of the RTL.

--test quick  the loader's greeting, then sw/tiny is loaded and run.
--test full   the loader is first shown every way a frame can be wrong
              (noise in front, a bad sum, length zero, length too large, a
              frame that stops in the middle), each of which it must answer
              and survive; then sw/tiny is loaded and run, the reset button
              is pressed, the loader must be back, and --prog (default
              hello) is loaded and must produce its expected.txt and LEDs.
--test session  --prog is loaded and the lines of its uart_in.txt are sent
              to it, each line's bytes back to back at the full bit rate (as
              a terminal sends a pasted or buffered line), and after each
              line a pause long enough for the answer expected.txt gives, at
              the board's bit rate, plus a margin (the board's receiver
              holds one byte, so a program that does not keep up, or input
              sent while it is still printing, loses bytes, and the test
              fails). For sw/monitor, the board demo (ROADMAP S7).
"""
import argparse
import struct
import subprocess
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import run_isa_tests as isa  # noqa: E402
import run_soc  # noqa: E402
import build_boot  # noqa: E402

RAM_BYTES = 8192 * 4        # RAM_WORDS in fpga/tangnano9k/tn9k_top.v
BOOT_AW = 8                 # BOOT_AW in soc/rv32_soc.v
WAIT_LINE = [0x4001]
PRESS_RESET = [0x4000]


def frame(payload, length=None, total=None):
    """The bytes of one frame (sw/boot/boot.S); length and total can lie."""
    length = len(payload) if length is None else length
    total = sum(payload) & 0xffffffff if total is None else total
    return b"RV32" + struct.pack("<I", length) + payload + struct.pack("<I", total)


def program(name, march):
    """(the bytes to load, expected UART output, expected LEDs or None)"""
    hexf, size = run_soc.build(isa.find_prefix(), name, march, RAM_BYTES)
    data = hexf.with_suffix(".bin").read_bytes()
    assert len(data) == size
    leds = run_soc.SW / name / "expected_leds.txt"
    return data, (run_soc.SW / name / "expected.txt").read_text(), leds.read_text().strip() if leds.exists() else None


MARGIN = 3_000_000          # clock cycles of thinking allowed per line (sw/monitor's longest: mandel)


def synth_uart_div():
    """UART_DIV of the board design (fpga/tangnano9k/tn9k_top.v)."""
    import re
    top = (isa.ROOT / "fpga/tangnano9k/tn9k_top.v").read_text()
    return re.search(r"UART_DIV\s*=\s*16'd(\d+)", top)[1]


def pause(cycles):
    """A script word: send nothing for at least this many clock cycles."""
    k = -(-cycles // 1024)
    assert k < 0x8000
    return 0x8000 | k


FALLBACKS = {"banks": 1, "lut": 2, "slow": 3, "demo": 4,      # FALLBACK in tb/tb_board.v
             "chip": 2,     # the chip (asic/chip_top.v, make chip): tn9k_lut's SoC, gate level only
             "chip_layout": 2,  # the same chip's netlist after layout (make chip-layout)
             "chip2": 2,        # the chip with the GPU (asic/chip2_top.v, make chip2): RTL or netlist
             "chip2_layout": 2}  # its netlist after layout
DEMO_RAM_BYTES, DEMO_BOOT_AW = 4096 * 4, 12   # RAM_WORDS, BOOT_AW in tn9k_demo.v
LUT_RAM_BYTES = 512         # RAM_WORDS of tn9k_lut in fpga/tangnano9k/tn9k_fallbacks.v


def simulator(sim, video=False, fallback=None):
    if fallback:
        return [str(isa.BUILD / f"sim_board_{fallback}{'_gate' if sim == 'gate' else ''}" / "Vtb_board")]
    if video:
        # The design with HDMI: tb/tb_vboard.v, as RTL or as its netlist.
        return [str(isa.BUILD / ("sim_vboard_gate" if sim == "gate" else "sim_vboard") / "Vtb_vboard")]
    if sim == "verilator":
        return [str(isa.BUILD / "sim_board/Vtb_board")]
    if sim == "iverilog":
        return ["vvp", "-n", str(isa.BUILD / "sim_board_iverilog/tb.vvp")]
    return [str(isa.BUILD / "sim_board_gate/Vtb_board")]


def session_script(typed, answers, byte_time):
    """Script words that send each typed line back to back after a pause
    long enough for the answer before it."""
    script = []
    for n, line in enumerate(typed):
        script.append(pause(len(answers[n]) * byte_time + MARGIN))
        script += list(line.encode("latin-1") + b"\n")
    return script


def demo_session(a):
    """The board demo: the monitor starts from the ROM by itself. Three
    lines are typed, the reset button is pressed (the ROM copies the
    monitor again and it greets again), then the whole session."""
    import build_romload
    if a.test != "session" or a.prog != "monitor":
        sys.exit("error: the demo design runs sw/monitor: use --test session --prog monitor")
    if a.sim != "gate":
        build_romload.build("monitor", DEMO_RAM_BYTES, DEMO_BOOT_AW, a.march)
    out = (run_soc.SW / "monitor/expected.txt").read_text()
    typed = (run_soc.SW / "monitor/uart_in.txt").read_text().rstrip("\n").split("|")
    answers = out.split("\n> ")
    byte_time = 10 * (int(synth_uart_div()) + 1)
    k = 3
    script = session_script(typed[:k], answers, byte_time)
    script.append(pause(len(answers[k]) * byte_time + MARGIN))
    script += PRESS_RESET
    script += session_script(typed, answers, byte_time)
    script.append(pause(len(answers[-1]) * byte_time + MARGIN))
    expected = "\n> ".join(answers[:k + 1]) + "\n> " + out
    script += [0xffff] * (65536 - len(script))
    out_dir = isa.BUILD / "board"
    out_dir.mkdir(parents=True, exist_ok=True)
    script_file = out_dir / f"script.{a.sim}.demo.hex"
    script_file.write_text("".join(f"{w:04x}\n" for w in script))
    cmd = simulator(a.sim, False, "demo") + [f"+script={script_file}", f"+max_cycles={a.max_cycles}"]
    r = subprocess.run(cmd, capture_output=True, timeout=3000, cwd=isa.ROOT)
    lines = r.stdout.decode("latin-1").splitlines(keepends=True)
    result = next((l.strip() for l in lines if l.startswith("RESULT ")), "RESULT NONE")
    cut = next((i for i, l in enumerate(lines) if l.startswith("RESULT ")), len(lines))
    output = "".join(lines[:cut])
    if a.verbose:
        sys.stdout.write(output)
    problems = []
    if not result.startswith("RESULT EXIT"):
        problems.append(f"the monitor did not reach exit: {result}")
    got, want = output.splitlines(), expected.splitlines()
    n = next((i for i, (g, w) in enumerate(zip(got, want)) if not run_soc.line_matches(g, w)),
             None if len(got) == len(want) else min(len(got), len(want)))
    if n is not None:
        problems.append(f"UART output differs from what is expected at line {n + 1}:\n"
                        f"      got      {got[n] if n < len(got) else '<nothing>'!r}\n"
                        f"      expected {want[n] if n < len(want) else '<nothing>'!r}")
    what = {"verilator": "RTL, Verilator", "iverilog": "RTL, Icarus",
            "gate": "netlist after synthesis, Verilator"}[a.sim]
    label = f"Board demo, monitor started from the ROM ({what})"
    if problems:
        print(f"{label}: FAILED")
        for p in problems:
            print("  " + p)
        sys.exit(1)
    print(f"{label}: {k} lines, the reset button, then the whole session of sw/monitor; "
          f"{len(expected)} bytes of output as expected, {result.split('cycles=')[-1]} cycles")


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--sim", default="verilator", choices=["verilator", "iverilog", "gate"])
    ap.add_argument("--test", default="full", choices=["quick", "full", "load", "session"])
    ap.add_argument("--video", action="store_true",
                    help="the design with HDMI (tn9k_video_top.v); with --test load --prog "
                         "fbtest the frames decoded from its HDMI pins are checked as "
                         "scripts/run_video.py checks those of the SoC")
    ap.add_argument("--prog", default="hello")
    ap.add_argument("--march", default="rv32imac")
    ap.add_argument("--fallback", choices=sorted(FALLBACKS),
                    help="one of the fallback designs (tn9k_fallbacks.v). 'lut' has 512 bytes "
                         "of RAM: use --test quick, which loads only sw/tiny. 'demo' is the board "
                         "demo (tn9k_demo.v), which has no bootloader: only --test session. 'chip' is "
                         "the GF180 netlist of asic/chip_top.v (make chip): --sim gate --test quick; "
                         "'chip_layout' the same chip's netlist after layout (make chip-layout). 'chip2' the chip "
                         "with the GPU (asic/chip2_top.v, make chip2), as RTL (--sim verilator) or "
                         "netlist (--sim gate); 'chip2_layout' its netlist after layout")
    ap.add_argument("--max-cycles", type=int, default=80_000_000)
    ap.add_argument("-v", "--verbose", action="store_true")
    a = ap.parse_args()

    if a.sim != "gate":
        # The RTL reads the ROM's contents when the simulation starts; the
        # netlist has them built in.
        build_boot.build(RAM_BYTES, BOOT_AW, isa.ROOT / "build/boot")
        if a.fallback == "lut":
            build_boot.build(LUT_RAM_BYTES, BOOT_AW, isa.ROOT / "build/boot-lut")
    if a.fallback == "demo":
        demo_session(a)
        return
    tiny, tiny_out, tiny_leds = program("tiny", "rv32i")
    script, expected, leds = [], "boot\n", tiny_leds
    if a.test == "full":
        script += list(b"\x00\xffRV3RV31noise")              # nothing answers this
        script += list(frame(tiny, total=sum(tiny) + 1)) + WAIT_LINE
        script += list(frame(b"", length=0)[:8]) + WAIT_LINE
        script += list(frame(b"", length=RAM_BYTES + 1)[:8]) + WAIT_LINE
        script += list(frame(tiny)[:40]) + WAIT_LINE        # stops in the middle
        expected += "C\nS\nS\nT\n"
        script += list(frame(tiny)) + WAIT_LINE + WAIT_LINE
        script += PRESS_RESET + WAIT_LINE
        expected += "K\n" + tiny_out + "boot\n"
        data, out, leds = program(a.prog, a.march)
        script += list(frame(data))
        expected += "K\n" + out
    elif a.test == "load":
        # Only load the program and let it run.
        data, out, leds = program(a.prog, a.march)
        script += list(frame(data))
        expected += "K\n" + out
    elif a.test == "session":
        data, out, leds = program(a.prog, a.march)
        script += list(frame(data))
        expected += "K\n" + out
        typed = (run_soc.SW / a.prog / "uart_in.txt").read_text().rstrip("\n").split("|")
        answers = out.split("\n> ")     # [banner, echo + answer of line 1, ...]
        if len(answers) != len(typed) + 1:
            sys.exit(f"error: {len(typed)} lines in uart_in.txt, {len(answers) - 1} prompts in expected.txt")
        byte_time = 10 * (int(synth_uart_div()) + 1)
        for n, line in enumerate(typed):
            script.append(pause(len(answers[n]) * byte_time + MARGIN))
            script += list(line.encode("latin-1") + b"\n")
        script.append(pause(len(answers[-1]) * byte_time + MARGIN))
    else:
        script += list(frame(tiny)) + WAIT_LINE + WAIT_LINE + [ord("q")]
        expected += "K\n" + tiny_out

    out_dir = isa.BUILD / "board"
    out_dir.mkdir(parents=True, exist_ok=True)
    script_file = out_dir / f"script.{a.sim}.{a.test}{'.video' if a.video else ''}{'.' + a.fallback if a.fallback else ''}.hex"
    # Padded to the size of the testbench's array with its end marker: Icarus
    # warns, on standard output, about a file shorter than the memory.
    script += [0xffff] * (65536 - len(script))
    script_file.write_text("".join(f"{w:04x}\n" for w in script))
    cmd = simulator(a.sim, a.video, a.fallback) + [f"+script={script_file}", f"+max_cycles={a.max_cycles}"]
    prefix = None
    if a.video:
        import video
        prefix = out_dir / f"hdmi_{a.sim}_{a.prog}_"
        for old in video.frames(prefix):
            old.unlink()
        cmd.append(f"+frames={prefix}")
    r = subprocess.run(cmd, capture_output=True, timeout=3000, cwd=isa.ROOT)
    lines = r.stdout.decode("latin-1").splitlines(keepends=True)
    result = next((l.strip() for l in lines if l.startswith("RESULT ")), "RESULT NONE")
    cut = next((i for i, l in enumerate(lines) if l.startswith("RESULT ")), len(lines))
    output = "".join(lines[:cut])
    if a.verbose:
        sys.stdout.write(output)

    problems = []
    if not result.startswith("RESULT EXIT"):
        problems.append(f"the last program did not finish: {result}")
    got, want = output.splitlines(), expected.splitlines()
    n = next((i for i, (g, w) in enumerate(zip(got, want)) if not run_soc.line_matches(g, w)),
             None if len(got) == len(want) else min(len(got), len(want)))
    if n is not None:
        problems.append(f"UART output differs from what is expected at line {n + 1}:\n"
                        f"      got      {got[n] if n < len(got) else '<nothing>'!r}\n"
                        f"      expected {want[n] if n < len(want) else '<nothing>'!r}")
    if leds is not None and f"leds={leds} " not in result + " ":
        problems.append(f"LEDs at the end: expected {leds}, got '{result}'")

    seen = ""
    if a.video and a.prog == "fbtest":
        problems += video.check_fbtest(prefix, "cea480p")
        seen = "; 2 frames decoded from the HDMI pins have the mode's timing and the expected pictures"
    what = {"verilator": "RTL, Verilator", "iverilog": "RTL, Icarus",
            "gate": "netlist after synthesis, Verilator"}[a.sim]
    if a.fallback in ("chip_layout", "chip2_layout"):
        what = "netlist after layout, Verilator"
    which = " with HDMI," if a.video else f", fallback '{a.fallback}'," if a.fallback else ","
    label = f"Board{which} {a.test} bootloader test ({what})"
    if problems:
        print(f"{label}: FAILED")
        for p in problems:
            print("  " + p)
        sys.exit(1)
    loaded = f"sw/tiny ({len(tiny)} bytes)" + (f" and sw/{a.prog} ({len(data)} bytes, {a.march})" if a.test == "full" else "")
    if a.test in ("load", "session"):
        loaded = f"sw/{a.prog} ({len(data)} bytes, {a.march})"
    print(f"{label}: loaded {loaded} over the UART, {len(expected)} bytes of output as expected, "
          f"{result.split('cycles=')[-1]} cycles{seen}")


if __name__ == "__main__":
    main()
