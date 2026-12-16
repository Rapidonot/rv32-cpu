#!/usr/bin/env python3
"""gpu/rtl/gpu2.v (GPU v2) must still be gpu/rtl/gpu.v with things added.

gpu.v is built into the second chip and may not change, so GPU v2 is a
second file that holds all of G1 again (gpu2.v's header says why). This
keeps the two in step: every line of gpu.v must be in gpu2.v, in the same
order, but for the lines named in REPLACED, which GPU v2 has to change and
which must then be absent. A fix to G1 that is not made in gpu2.v, or the
other way round, fails here.

Part of 'make lint'.
"""
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
REPLACED = [
    "                     S_TRI_WR  = 4'd10;",            # three more states follow
    "    assign m_valid = state == S_FETCH || blit_go || state == S_TRI_TEX;",      # TRI_VERTS' words are fetched too
    "    assign m_addr  = state == S_FETCH ? pc : {byte_addr[31:2], 2'b00};",
    "    wire [31:0] byte_addr = state == S_BLIT ? blit_addr : tex_addr;",      # TRI_PERSP's texel is at another address
    "    wire [3:0]  m_nib  = m_rdata[{byte_addr[1:0], 3'b000} +: 4];   // a pixel is a byte's low half",     # the texture cache's word
    "    wire        m_ok   = m_valid && m_ready && !m_err;",           # a hit in the texture cache is a word read
]


def main():
    g1 = (ROOT / "gpu/rtl/gpu.v").read_text().splitlines()
    g2 = (ROOT / "gpu/rtl/gpu2.v").read_text().splitlines()
    bad, at, used = [], 0, set()
    for n, line in enumerate(g1, 1):
        if line in REPLACED:
            used.add(line)
            if line in g2:
                bad.append(f"gpu.v line {n} is named as replaced and is in gpu2.v: {line.strip()[:60]}")
            continue
        try:
            at = g2.index(line, at) + 1
        except ValueError:
            bad.append(f"gpu.v line {n} is not in gpu2.v after the lines before it: {line.strip()[:60]}")
    for line in REPLACED:
        if line not in used:
            bad.append(f"a line named as replaced is not in gpu.v: {line.strip()[:60]}")
    if bad:
        print("gpu2_same: FAILED")
        for b in bad[:10]:
            print("  " + b)
        sys.exit(1)
    print(f"gpu2_same: all {len(g1) - len(REPLACED)} other lines of gpu/rtl/gpu.v are in gpu/rtl/gpu2.v, in order "
          f"({len(g2) - len(g1) + len(REPLACED)} lines are GPU v2's)")


if __name__ == "__main__":
    main()
