#!/usr/bin/env python3
"""Read the frames that tb/video_capture.v writes and check them.

A capture file lists what a monitor would see during one frame: every edge
of hsync, vsync and data enable with its clock cycle, and the pixels of each
line (the format is in tb/video_capture.v). This module turns one into

  - the timing, checked against a mode: every line the same length, the
    sync pulses where the mode puts them, the right number of lines and
    pixels;
  - the picture, as rows of (r, g, b).

As a program it checks the frames of sw/fbtest, whose two pictures it
computes for itself from the same formula as the program:

    scripts/video.py fbtest <prefix> [--mode cea480p|small]

Used by scripts/run_video.py ('make video-test') and scripts/demo.py.
"""
import sys
from pathlib import Path

# name: (h active, front porch, sync, back porch, v active, front, sync, back,
#        framebuffer width, height, scale). cea480p is 720x480p59.94 of
# CEA-861 (27 MHz pixel clock), the default of soc/soc_video.v; "small" is
# a made-up mode that keeps simulations on Icarus Verilog short.
MODES = {
    "cea480p": (720, 16, 62, 60, 480, 9, 6, 30, 160, 120, 4),
    "small":   (48, 3, 5, 4, 20, 2, 2, 3, 20, 8, 2),
}


class Frame:
    def __init__(self, path):
        self.path = Path(path)
        self.events = []        # (kind, cycle)
        self.rows = []          # list of lists of (r, g, b)
        for line in self.path.read_text().splitlines():
            f = line.split()
            if f[0] == "p":
                row = []
                for run in f[1:]:
                    n, rgb = run.split(":")
                    v = int(rgb, 16)
                    row += [(v >> 16, (v >> 8) & 255, v & 255)] * int(n)
                self.rows.append(row)
            else:
                self.events.append((f[0], int(f[1])))

    def check_timing(self, mode):
        """Return a list of problems (empty: the frame has the mode's timing)."""
        ha, hfp, hs, hbp, va, vfp, vs, vbp = MODES[mode][:8]
        htot, vtot = ha + hfp + hs + hbp, va + vfp + vs + vbp
        ev = self.events
        bad = []
        if not ev or ev[-1][0] != "end":
            return [f"{self.path.name}: the capture has no end"]
        end = ev[-1][1]
        if end != htot * vtot:
            bad.append(f"frame is {end} cycles, expected {htot} x {vtot} = {htot * vtot}")
        h0 = [c for k, c in ev if k == "h0" and c < end]
        h1 = [c for k, c in ev if k == "h1"]
        d1 = [c for k, c in ev if k == "d1"]
        d0 = [c for k, c in ev if k == "d0"]
        v1 = [c for k, c in ev if k == "v1"]
        # hsync: a pulse of hs cycles every htot cycles, the first at the
        # frame's start (vsync falls together with hsync).
        if h0 != [i * htot for i in range(vtot)]:
            bad.append(f"hsync does not fall every {htot} cycles from the frame's start "
                       f"({len(h0)} pulses, first at {h0[:3]})")
        if h1 != [c + hs for c in h0]:
            bad.append(f"hsync pulses are not all {hs} cycles long")
        # vsync: low for vs lines from the start.
        if v1 != [vs * htot]:
            bad.append(f"vsync rises at {v1}, expected [{vs * htot}] ({vs} lines)")
        # Data enable: va lines of ha pixels; the first starts vbp lines
        # after vsync ends, hbp cycles after the end of the hsync pulse.
        want_d1 = [(vs + vbp + i) * htot + hs + hbp for i in range(va)]
        if d1 != want_d1:
            bad.append(f"data enable rises {len(d1)} times, first at {d1[:2]}; expected {va} "
                       f"times, first at {want_d1[:2]}")
        if d0 != [c + ha for c in d1]:
            bad.append(f"active lines are not all {ha} pixels long")
        if any(len(r) != ha for r in self.rows) or len(self.rows) != va:
            bad.append(f"picture is not {ha} x {va} pixels")
        return [f"{self.path.name}: {b}" for b in bad]

    def framebuffer(self, mode):
        """The picture reduced to framebuffer pixels: (rows, problems). Every
        framebuffer pixel must be a uniform square of scale x scale screen
        pixels, and everything around the picture black."""
        ha, va = MODES[mode][0], MODES[mode][4]
        fw, fh, scale = MODES[mode][8:]
        x0, y0 = (ha - fw * scale) // 2, (va - fh * scale) // 2
        bad, out = [], []
        if len(self.rows) != va or any(len(r) != ha for r in self.rows):
            return [], [f"{self.path.name}: picture is not {ha} x {va}"]
        for y in range(va):
            row = self.rows[y]
            inside_y = y0 <= y < y0 + fh * scale
            for x in range(ha):
                inside = inside_y and x0 <= x < x0 + fw * scale
                if not inside and row[x] != (0, 0, 0) and len(bad) < 5:
                    bad.append(f"{self.path.name}: border pixel ({x},{y}) is {row[x]}, not black")
        for fy in range(fh):
            line = []
            for fx in range(fw):
                first = self.rows[y0 + fy * scale][x0 + fx * scale]
                for dy in range(scale):
                    seg = self.rows[y0 + fy * scale + dy][x0 + fx * scale:x0 + (fx + 1) * scale]
                    if any(p != first for p in seg) and len(bad) < 5:
                        bad.append(f"{self.path.name}: framebuffer pixel ({fx},{fy}) is not one "
                                   f"colour on the screen")
                line.append(first)
            out.append(line)
        return out, bad


def frames(prefix):
    """The capture files <prefix>NNNN.txt, in order."""
    p = Path(prefix)
    return sorted(p.parent.glob(p.name + "[0-9][0-9][0-9][0-9].txt"))


# ------------------------------------------------------------------ fbtest

def fbtest_expected(mode, second):
    """The pictures sw/fbtest/fbtest.c draws, in framebuffer pixels."""
    W, H = MODES[mode][8:10]

    def pattern(x, y):
        if x == 0 or y == 0 or x == W - 1 or y == H - 1:
            return 15
        return (x + 3 * y + ((x * y) >> 5)) & 15

    def colour(i):
        r, g, b = i, 15 - i, i ^ 5
        return (r * 17, g * 17, b * 17)

    pix = [pattern(i % W, i // W) for i in range(W * H)]
    palette = [colour(i) for i in range(16)]
    if second:
        palette = [colour(15 - i) for i in range(16)]
        for i in range(H):
            pix[i * W + i] = 9
    return [[palette[pix[y * W + x]] for x in range(W)] for y in range(H)]


def check_fbtest(prefix, mode):
    files = frames(prefix)
    bad = []
    if len(files) != 2:
        return [f"expected 2 captured frames at {prefix}, found {len(files)}"]
    for n, path in enumerate(files):
        fr = Frame(path)
        bad += fr.check_timing(mode)
        got, problems = fr.framebuffer(mode)
        bad += problems
        want = fbtest_expected(mode, n == 1)
        if got and got != want:
            diff = [(x, y) for y in range(len(want)) for x in range(len(want[0]))
                    if got[y][x] != want[y][x]]
            x, y = diff[0]
            bad.append(f"{path.name}: {len(diff)} pixels differ from the expected picture, first "
                       f"at ({x},{y}): got {got[y][x]}, expected {want[y][x]}")
    return bad


def main():
    if len(sys.argv) < 3 or sys.argv[1] != "fbtest":
        sys.exit(__doc__)
    mode = sys.argv[sys.argv.index("--mode") + 1] if "--mode" in sys.argv else "cea480p"
    bad = check_fbtest(sys.argv[2], mode)
    for b in bad:
        print("  " + b)
    sys.exit(1 if bad else 0)


if __name__ == "__main__":
    main()


# ------------------------------------------------- pictures for people
# PNG and animated GIF with the standard library only.

def write_png(path, rows, scale=1):
    import struct
    import zlib
    h, w = len(rows) * scale, len(rows[0]) * scale
    raw = bytearray()
    for row in rows:
        line = b"\0" + b"".join(bytes(p) * scale for p in row)
        raw += line * scale

    def chunk(kind, data):
        return (struct.pack(">I", len(data)) + kind + data +
                struct.pack(">I", zlib.crc32(kind + data) & 0xffffffff))
    Path(path).write_bytes(b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", struct.pack(">IIBBBBB", w, h, 8, 2, 0, 0, 0)) +
                           chunk(b"IDAT", zlib.compress(bytes(raw), 9)) + chunk(b"IEND", b""))


def _lzw(indices, bits):
    """GIF's LZW: indices (each below 2**bits) to the packed code stream."""
    clear, end = 1 << bits, (1 << bits) + 1
    out, acc, nacc = bytearray(), 0, 0

    def emit(code, size):
        nonlocal acc, nacc
        acc |= code << nacc
        nacc += size
        while nacc >= 8:
            out.append(acc & 255)
            acc >>= 8
            nacc -= 8

    table, nxt, size = {}, end + 1, bits + 1
    emit(clear, size)
    cur = indices[0]
    for k in indices[1:]:
        if (cur, k) in table:
            cur = table[(cur, k)]
            continue
        emit(cur, size)
        if nxt < 4096:
            table[(cur, k)] = nxt
            if nxt == 1 << size and size < 12:
                size += 1
            nxt += 1
        else:
            emit(clear, size)
            table, nxt, size = {}, end + 1, bits + 1
        cur = k
    emit(cur, size)
    emit(end, size)
    if nacc:
        out.append(acc & 255)
    return bytes(out)


def write_gif(path, pictures, delay_cs=12, scale=2):
    """An endlessly repeating animation. Each picture (rows of (r, g, b)) may
    use at most 16 colours, which is what the framebuffer can show."""
    import struct
    h, w = len(pictures[0]) * scale, len(pictures[0][0]) * scale
    out = bytearray(b"GIF89a" + struct.pack("<HHBBB", w, h, 0x30, 0, 0))
    out += b"\x21\xff\x0bNETSCAPE2.0\x03\x01\x00\x00\x00"
    for pic in pictures:
        colours = sorted({p for row in pic for p in row})
        if len(colours) > 16:
            raise ValueError("more than 16 colours in a picture")
        index = {c: i for i, c in enumerate(colours)}
        table = b"".join(bytes(c) for c in colours) + b"\0\0\0" * (16 - len(colours))
        indices = []
        for row in pic:
            line = [index[p] for p in row for _ in range(scale)]
            indices += line * scale
        data = _lzw(indices, 4)
        out += b"\x21\xf9\x04\x00" + struct.pack("<H", delay_cs) + b"\x00\x00"
        out += b"\x2c" + struct.pack("<HHHHB", 0, 0, w, h, 0x83) + table + b"\x04"
        for i in range(0, len(data), 255):
            out += bytes([len(data[i:i + 255])]) + data[i:i + 255]
        out += b"\x00"
    out += b"\x3b"
    Path(path).write_bytes(bytes(out))
