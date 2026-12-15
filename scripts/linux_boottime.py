#!/usr/bin/env python3
"""Where Linux's boot time goes (ROADMAP L2; make linux-boottime).

Usage: scripts/linux_boottime.py [--top N] [--rtl] [--check]

Boots build/linux/linux.hex (scripts/linux_build.py) on the reference model
with its retire trace written into a pipe, never to disk, and reads the
trace as it comes: one line per instruction, the first field its address.
Every byte the system writes to the UART's transmit register is a store in
the trace, so the console is rebuilt with the instruction count at which
each byte left. From that:

  - the phases of the boot, each ended by a line of the console: OpenSBI
    up to its handing over to the kernel ("Linux version" is the kernel's
    first line), the kernel up to "Run /init as init process", BusyBox's
    init and boot script up to the shell's first prompt;
  - in each phase, the instructions spent in OpenSBI, the kernel and user
    mode, told apart by address: OpenSBI's own image (its ELF's symbols),
    the kernel's (System.map, at its link address 0xc0000000 or, before
    paging is on, at its load address 0x80400000), everything else is user
    mode;
  - the kernel functions (and OpenSBI's) that the boot spends most
    instructions in, up to the first prompt.

The model executes one instruction per step, so these are instructions,
not clock cycles. --rtl also boots the same image on the pipeline's RTL
(Verilator, build/linux/sim_soc, as make linux-boot builds it) and reads
the kernel's timestamps there: the SoC's timer counts clock cycles at the
27 MHz the device tree states, so "[ t]" is t * 27e6 cycles from reset.
(On the model the timer counts instructions, so the same stamps there are
instructions.)

--check makes the run a test: it fails unless the phases are found in
order, their instructions add up to the run's total and each phase spends
some instructions in the part of the system it is named after.
"""
import argparse
import bisect
import os
import re
import subprocess
import sys
import tempfile
import threading
from collections import Counter
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import linux_boot  # noqa: E402
import linux_build  # noqa: E402
import linux_slip  # noqa: E402
import os_session  # noqa: E402

ROOT = linux_build.ROOT
OUT = linux_build.OUT
UART_TX = "10000000"
KERNEL_VIRT = 0xC0000000
KERNEL_LOAD = 0x80400000
TIMEBASE = 27_000_000
# The marks that end each phase, in order: the text, then the phase's name.
MARKS = [("Linux version", "OpenSBI, to the kernel's first line"),
         ("Run /init as init process", "the kernel, to /init"),
         ("$ ", "BusyBox's init and boot script, to the first prompt")]


def symbols(path, nm, offset=0):
    """(addresses, names) of the text symbols of an ELF or a System.map,
    sorted, with addresses moved by offset."""
    if path.suffix == ".map":
        text = path.read_text()
    else:
        text = subprocess.run([nm, "-n", str(path)], capture_output=True, text=True, check=True).stdout
    out = []
    for line in text.splitlines():
        f = line.split()
        if len(f) == 3 and f[1] in "tTwW":
            out.append(((int(f[0], 16) + offset) & 0xFFFFFFFF, f[2]))
    out.sort()
    return [a for a, _ in out], [n for _, n in out]


def find_nm():
    for n in ("llvm-nm", "llvm-nm-15", "llvm-nm-18", "nm"):
        if subprocess.run(["which", n], capture_output=True).returncode == 0:
            return n
    sys.exit("linux_boottime: no nm")


def trace_run(hexf, typed, doi=None):
    """Run the model with its trace in a pipe; return the per-address
    instruction counts of each phase, the console's text with the
    instruction count at each byte, and the run's RESULT line."""
    tmp = tempfile.mkdtemp(prefix="boottime")
    fifo = os.path.join(tmp, "trace")
    os.mkfifo(fifo)
    cmd = [str(linux_build.BUILD / "ref/rv32_ref"), "+soc=1", "+smode=1", f"+ram={linux_build.RAM_BYTES}",
           f"+hex={hexf}", f"+max_cycles={linux_boot.MAX_CYCLES}", f"+uart_in={typed}",
           f"+uart_idle={linux_boot.IDLE}", "+uart_prompt=$", f"+uart_idle_unasked={linux_boot.IDLE_UNASKED}",
           f"+trace={fifo}"]
    proc = subprocess.Popen(cmd, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL)
    stdout = []
    reader = threading.Thread(target=lambda: stdout.append(proc.stdout.read()))
    reader.start()
    phases = [Counter() for _ in MARKS] + [Counter()]   # the last: after the first prompt
    console = []          # (instruction index, byte)
    stretches = [Counter()]   # per line of the console, up to the first prompt
    # The kernel's initcalls: do_one_initcall(fn) calls fn; a jump from
    # inside do_one_initcall to an address outside it starts the next one
    # (its other calls are to small helpers), and every instruction from
    # there to the next such jump is charged to it.
    initcalls = Counter()
    ic = None
    lo, hi = doi if doi else ("", "")
    text = ""
    phase = 0
    n = 0
    with open(fifo, "r", buffering=1 << 20) as tr:
        counts = phases[0]
        for line in tr:
            n += 1
            counts[line[:8]] += 1
            if phase < len(MARKS):
                stretches[-1][line[:8]] += 1
                if lo <= line[:8] < hi:
                    npc = line[61:69]
                    if not lo <= npc < hi and line[18:20] == "01":    # a call (it writes ra)
                        ic = npc
                elif ic is not None and phase == 1:
                    initcalls[(ic, line[:8])] += 1
            # A store (write mask, column 41) to the UART's transmit register.
            if line[30:38] == UART_TX and line[41] != "0" and line[9:17] != "00000000":
                ch = chr(int(line[58:60], 16))
                console.append((n, ch))
                text += ch
                if ch == "\n" and phase < len(MARKS):
                    stretches.append(Counter())
                while phase < len(MARKS) and text.endswith(MARKS[phase][0]):
                    phase += 1
                    counts = phases[phase]
    proc.wait()
    reader.join()
    os.unlink(fifo)
    os.rmdir(tmp)
    out = stdout[0].decode("latin-1")
    result = next((l for l in out.splitlines() if l.startswith("RESULT ")), "RESULT NONE")
    return phases, stretches, initcalls, text, result, n


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--top", type=int, default=15)
    ap.add_argument("--stretches", type=int, default=8)
    ap.add_argument("--rtl", action="store_true")
    ap.add_argument("--check", action="store_true")
    a = ap.parse_args()
    hexf = linux_build.build()
    subprocess.run(["make", "--no-print-directory", "-s", "ref"], cwd=ROOT, check=True)
    nm = find_nm()
    sbi_elf = OUT / "opensbi/platform/opensbi/firmware/fw_payload.elf"
    k_map = OUT / "kernel/System.map"
    s_addr, s_name = symbols(sbi_elf, nm)
    s_addr_end = max(a for a, n in zip(s_addr, s_name) if not n.startswith("_fw_end")) + 0x10000
    k_addr, k_name = symbols(k_map, nm)
    # Before paging is on the kernel runs at its load address.
    k_low = [a - KERNEL_VIRT + KERNEL_LOAD for a in k_addr]
    k_end = k_addr[-1] + 0x1000

    def where(pc):
        """('opensbi'|'kernel'|'user', symbol)"""
        if KERNEL_VIRT <= pc < k_end:
            i = bisect.bisect_right(k_addr, pc) - 1
            return "kernel", k_name[i] if i >= 0 else "?"
        if KERNEL_LOAD <= pc < k_low[-1] + 0x1000:
            i = bisect.bisect_right(k_low, pc) - 1
            return "kernel", (k_name[i] if i >= 0 else "?") + " (before paging)"
        if s_addr[0] <= pc < min(s_addr_end, KERNEL_LOAD):
            i = bisect.bisect_right(s_addr, pc) - 1
            return "opensbi", s_name[i]
        return "user", "user mode"

    typed = linux_slip.fill(os_session.typed_text((linux_boot.TESTS / "session.txt").read_text()))
    i = k_name.index("do_one_initcall")
    doi = (f"{k_addr[i]:08x}", f"{k_addr[i + 1]:08x}")
    phases, stretches, initcalls, text, result, total = trace_run(hexf, typed, doi)
    problems = []
    names = [m[1] for m in MARKS] + ["the typed session, to power-off"]
    print(f"Linux's boot on the reference model ({result}; {total:,} trace lines)\n")
    print("| phase | instructions | OpenSBI | kernel | user |")
    print("|---|---:|---:|---:|---:|")
    by_func = Counter()
    summed = 0
    for i, (name, counts) in enumerate(zip(names, phases)):
        parts = Counter()
        for pc, c in counts.items():
            part, sym = where(int(pc, 16))
            parts[part] += c
            if i < len(MARKS):
                by_func[(part, sym)] += c
        tot = sum(counts.values())
        summed += tot
        print(f"| {name} | {tot:,} | {parts['opensbi']:,} | {parts['kernel']:,} | {parts['user']:,} |")
        want = ["opensbi", "kernel", "user", "user"][i]
        if parts[want] == 0:
            problems.append(f"phase '{name}' spends nothing in {want}")
    to_prompt = sum(sum(c.values()) for c in phases[:len(MARKS)])
    print(f"| **to the first prompt** | **{to_prompt:,}** | | | |\n")
    print(f"The {a.top} functions the boot (to the first prompt) spends most instructions in:\n")
    print("| part | function | instructions | share |")
    print("|---|---|---:|---:|")
    for (part, sym), c in by_func.most_common(a.top):
        print(f"| {part} | `{sym}` | {c:,} | {100 * c / to_prompt:.1f}% |")
    # The stretches between lines of the console: each is named by the line
    # that ends it, with the functions it spends most in.
    lines = text.replace("\r", "").split("\n")
    costly = sorted(range(len(stretches)), key=lambda i: -sum(stretches[i].values()))[:a.stretches]
    print(f"\nThe {a.stretches} costliest stretches of the boot, each named by the console line that ends it:\n")
    print("| instructions | share | the line that ends it | most of it in |")
    print("|---:|---:|---|---|")
    for i in sorted(costly):
        c = stretches[i]
        tot = sum(c.values())
        f = Counter()
        for pc, k in c.items():
            f[where(int(pc, 16))[1]] += k
        top = ", ".join(f"`{s}` {100 * k / tot:.0f}%" for s, k in f.most_common(3))
        end = lines[i] if i < len(lines) else "(the first prompt)"
        end = end.replace("|", "\\|")[:70]
        print(f"| {tot:,} | {100 * tot / to_prompt:.1f}% | {end} | {top} |")
    per_ic = {}
    for (ic, pc), c in initcalls.items():
        per_ic.setdefault(ic, Counter())[where(int(pc, 16))[1]] += c
    ic_tot = Counter({ic: sum(f.values()) for ic, f in per_ic.items()})
    print(f"\nThe {a.top} costliest of the kernel's initcalls (everything each runs, called by "
          f"`do_one_initcall`; {sum(ic_tot.values()):,} instructions in all):\n")
    print("| initcall | instructions | share of the boot | most of it in |")
    print("|---|---:|---:|---|")
    for ic, c in ic_tot.most_common(a.top):
        top = ", ".join(f"`{s}` {100 * k / c:.0f}%" for s, k in per_ic[ic].most_common(3))
        print(f"| `{where(int(ic, 16))[1]}` | {c:,} | {100 * c / to_prompt:.1f}% | {top} |")
    stamps = re.findall(r"^\[ *(\d+\.\d+)\] (.*?)\r?$", text, flags=re.M)
    init = next((float(t) for t, l in stamps if l.startswith("Run /init")), None)
    if init is not None:
        print(f"\nThe kernel's own stamp at 'Run /init' on the model: {init} s, "
              f"{init * TIMEBASE:,.0f} instructions at the device tree's 27 MHz")
    seen = [m for m, _ in MARKS if m in text]
    if len(seen) != len(MARKS):
        problems.append(f"marks not found on the console: {[m for m, _ in MARKS if m not in seen]}")
    if summed != total:
        problems.append(f"the phases add up to {summed:,}, the trace has {total:,} lines")
    if not result.startswith("RESULT EXIT"):
        problems.append(f"the run did not power off: {result}")

    if a.rtl:
        subprocess.run(["make", "--no-print-directory", "-s", f"BUILD={OUT}", f"VEXTRA={linux_boot.VEXTRA}",
                        "sim-soc"], cwd=ROOT, check=True)
        res, output = linux_boot.run("verilator", hexf, typed, timeout=3 * 3600)
        st = re.findall(r"^\[ *(\d+\.\d+)\] (.*?)\r?$", output, flags=re.M)
        t_init = next((float(t) for t, l in st if l.startswith("Run /init")), None)
        cycles = res.split("cycles=")[-1] if "cycles=" in res else "?"
        print(f"\nOn the RTL (Verilator): {res}")
        if t_init is not None:
            print(f"the kernel's stamp at 'Run /init': {t_init} s = {t_init * TIMEBASE:,.0f} clock cycles "
                  f"(the timer counts clock cycles at 27 MHz); the whole session {cycles} cycles")
        else:
            problems.append("the RTL's log has no 'Run /init'")
    if a.check:
        for p in problems:
            print("FAILED: " + p)
        sys.exit(1 if problems else 0)


if __name__ == "__main__":
    main()
