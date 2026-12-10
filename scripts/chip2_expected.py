#!/usr/bin/env python3
"""The second chip's test program (sw/chip2gpu, make chip2; docs/CHIP.md).

Checks that sw/chip2gpu/list.inc is what sw/chip2gpu/gen/list.c prints (the
GPU's command list, with the driver's triangle setup), that the program
and its data fit the chip's 1 KiB of RAM, and that expected.txt and
expected_leds.txt are what the reference model prints and shows when it
runs the program with the GPU, the video device and 1 KiB of RAM. With
--write, writes them instead of comparing."""
import re
import subprocess
import sys
import tempfile
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import run_isa_tests as isa  # noqa: E402
import run_soc  # noqa: E402

RAM = 1024
d = run_soc.SW / "chip2gpu"

with tempfile.TemporaryDirectory() as tmp:
    gen = Path(tmp) / "list"
    subprocess.run(["cc", "-std=c99", "-O2", "-Wall", "-Werror", f"-I{isa.ROOT / 'gpu/driver'}",
                    str(d / "gen/list.c"), "-o", str(gen)], check=True)
    words = subprocess.run([str(gen)], check=True, capture_output=True, text=True).stdout
if "--write" in sys.argv:
    (d / "list.inc").write_text(words)
elif (d / "list.inc").read_text() != words:
    sys.exit("chip2_expected: sw/chip2gpu/list.inc is not what gen/list.c prints")

hexf, size = run_soc.build(isa.find_prefix(), "chip2gpu", "rv32imac")
nm = subprocess.run([isa.find_prefix() + "nm", str(hexf.with_suffix(".elf"))], check=True,
                    capture_output=True, text=True).stdout
end = int(re.search(r"^([0-9a-f]+) . _end$", nm, re.M)[1], 16) - 0x80000000
if end > RAM:
    sys.exit(f"chip2_expected: sw/chip2gpu and its data need {end} bytes; the chip has {RAM}")
r = subprocess.run([str(isa.BUILD / "ref/rv32_ref"), f"+hex={hexf}", "+soc=1", f"+ram={RAM}",
                    "+video=1", "+gpu=1", "+max_cycles=2000000"], capture_output=True)
out = r.stdout
m = re.search(rb"RESULT EXIT leds=(\w+) ", out)
if not m:
    sys.exit("chip2_expected: the model did not reach the end of sw/chip2gpu:\n"
             + out[-300:].decode("latin-1"))
exp, leds = d / "expected.txt", d / "expected_leds.txt"
if "--write" in sys.argv:
    exp.write_bytes(out[:m.start()])
    leds.write_text(m.group(1).decode() + "\n")
elif exp.read_bytes() != out[:m.start()] or leds.read_text().strip() != m.group(1).decode():
    sys.exit("chip2_expected: sw/chip2gpu/expected.txt or expected_leds.txt differs from the "
             "reference model's output")
print(f"chip2_expected: sw/chip2gpu ({size} bytes, {end} with its data) prints on the reference "
      "model what expected.txt says (16 rows of 32 pixels drawn by the GPU)")
