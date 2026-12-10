#!/usr/bin/env python3
"""sw/chipcheck/expected.txt must be what the reference model prints when it
runs sw/chipcheck on a SoC with the chip's 512 bytes of RAM (make chip).
(and expected_leds.txt its LEDs at the end). With --write, write them
instead of comparing."""
import re
import subprocess
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import run_isa_tests as isa  # noqa: E402
import run_soc  # noqa: E402

hexf, size = run_soc.build(isa.find_prefix(), "chipcheck", "rv32imac")
if size > 512 - 32:
    sys.exit(f"chip_expected: sw/chipcheck is {size} bytes; with its 32-byte buffer it must fit in 512")
r = subprocess.run([str(isa.BUILD / "ref/rv32_ref"), f"+hex={hexf}", "+soc=1", "+ram=512",
                    "+max_cycles=2000000"], capture_output=True)
out = r.stdout
m = re.search(rb"RESULT EXIT leds=(\w+) ", out)
if not m:
    sys.exit("chip_expected: the model did not reach the end of sw/chipcheck:\n"
             + out[-300:].decode("latin-1"))
exp = run_soc.SW / "chipcheck/expected.txt"
leds = run_soc.SW / "chipcheck/expected_leds.txt"
if "--write" in sys.argv:
    exp.write_bytes(out[:m.start()])
    leds.write_text(m.group(1).decode() + "\n")
elif exp.read_bytes() != out[:m.start()] or leds.read_text().strip() != m.group(1).decode():
    sys.exit("chip_expected: sw/chipcheck/expected.txt or expected_leds.txt differs from the "
             "reference model's output")
print(f"chip_expected: sw/chipcheck ({size} bytes) prints on the reference model what expected.txt says")
