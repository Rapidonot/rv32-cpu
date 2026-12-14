#!/usr/bin/env python3
"""Without SOC_GPU the SoC's sources must be what they were before the GPU.

Everything about the GPU in soc/rv32_soc.v and soc/soc_video.v is between
`ifdef SOC_GPU and `endif (the headers of those files say why: a build for
the board must not be able to come out differently because of the GPU).
This checks it: each file, run through the preprocessor without the macro,
must have no line left that mentions the GPU's signals, and must define
nothing the GPU added. It cannot compare with "the source before the GPU",
which is history; it checks that the GPU's names are all behind the macro.
The neural engine's names (SOC_NPU) are checked the same way.

Part of 'make lint'.
"""
import re
import subprocess
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
FILES = ["soc/rv32_soc.v", "soc/soc_video.v"]
NAMES = (r"\b(gpu\w*|g_(valid|addr|ready|err|word|in_ram|gnt|en|we|wdata)|gfb_\w+|d_gpu|d_stall|cpu_wdata|"
         # The neural engine's (SOC_NPU, roadmap X14), under the same rule.
         r"npu\w*|n_(valid|addr|we|wdata|ready|err|word|in_ram|gnt|wr)|d_npu)\b")


def main():
    bad = []
    for f in FILES:
        out = ROOT / "build" / "soc_gpu_inert.v"
        out.parent.mkdir(exist_ok=True)
        r = subprocess.run(["iverilog", "-E", "-o", str(out), str(ROOT / f)], capture_output=True, text=True)
        if r.returncode:
            sys.exit(f"soc_gpu_inert: cannot preprocess {f}: {r.stderr}")
        text = re.sub(r"/\*.*?\*/", "", out.read_text(), flags=re.S)
        for n, line in enumerate(text.splitlines(), 1):
            code = line.split("//")[0]
            m = re.search(NAMES, code)
            if m:
                bad.append(f"{f}: '{m[0]}' is outside `ifdef SOC_GPU or SOC_NPU: {code.strip()[:70]}")
        if "SOC_GPU" not in (ROOT / f).read_text():
            bad.append(f"{f}: no `ifdef SOC_GPU at all")
    if bad:
        print("SoC without the GPU: FAILED")
        for b in bad[:10]:
            print("  " + b)
        sys.exit(1)
    print("SoC without the GPU: nothing of the GPU is left in soc/rv32_soc.v and soc/soc_video.v when SOC_GPU "
          "is not defined (nor of the neural engine without SOC_NPU)")


if __name__ == "__main__":
    main()
