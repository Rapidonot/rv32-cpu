#!/usr/bin/env python3
"""The web page's drawing box (ROADMAP W3, part 3), a second time: from the
strokes drawn with the mouse to the command that the page types (`digits
-d` and the picture's 256 pixels, packed).

web/index.html (pictureOf) does this in JavaScript; scripts/web_test.py
does it here from the strokes its browser draws and requires the page to
type exactly this. The arithmetic is written operation for operation as
the page's, in IEEE doubles on whole-number points, so the two agree to
the pixel.

As the network's training pictures were made (scripts/npu_train.py: a
digit centred by its bounding box in a picture of 64 x 64, about 29 to 42
pixels high, reduced to 16 x 16 by averaging 4 x 4): the drawing's
bounding box is centred in 64 x 64 and scaled so that its longer side is
SPAN pixels; the strokes are a pen of radius PEN; a pixel is ink if its
centre is within the pen of a stroke; each 4 x 4 block's count of ink
pixels (0 to 16, 16 taken as 15) is one pixel of four bits.
"""
BIG, SIDE, SPAN, PEN = 64, 16, 36, 2.75


def picture(strokes):
    """strokes: lists of (x, y) whole numbers, one list a stroke. The 256
    pixels, row by row, 0 to 15 each."""
    pts = [p for s in strokes for p in s]
    x0, x1 = min(p[0] for p in pts), max(p[0] for p in pts)
    y0, y1 = min(p[1] for p in pts), max(p[1] for p in pts)
    m = max(x1 - x0, y1 - y0, 1)
    scale = SPAN / m
    cx, cy = (x0 + x1) / 2, (y0 + y1) / 2
    segs = []
    for s in strokes:
        q = [(BIG / 2 + (x - cx) * scale, BIG / 2 + (y - cy) * scale) for x, y in s]
        if len(q) == 1:
            q.append(q[0])
        segs += list(zip(q, q[1:]))
    count = [0] * (SIDE * SIDE)
    for j in range(BIG):
        for i in range(BIG):
            px, py = i + 0.5, j + 0.5
            for (ax, ay), (bx, by) in segs:
                dx, dy = bx - ax, by - ay
                ll = dx * dx + dy * dy
                t = 0.0
                if ll > 0:
                    t = ((px - ax) * dx + (py - ay) * dy) / ll
                    t = 0.0 if t < 0 else 1.0 if t > 1 else t
                ex, ey = ax + t * dx - px, ay + t * dy - py
                if ex * ex + ey * ey <= PEN * PEN:
                    count[(j // 4) * SIDE + i // 4] += 1
                    break
    return [min(c, 15) for c in count]


DIGITS64 = "0123456789abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ+-"


def packed(levels):
    """256 pixels of four bits as os/bin/digits.c -d takes them: the bits
    one after another, the highest of each pixel first, six to a character
    (171 characters, the last filled with zero bits)."""
    out = ""
    for i in range((len(levels) * 4 + 5) // 6):
        v = 0
        for n in range(6 * i, 6 * i + 6):
            v = v << 1 | (levels[n >> 2] >> (3 - (n & 3)) & 1 if n >> 2 < len(levels) else 0)
        out += DIGITS64[v]
    return out


def command(strokes):
    """What the page's button types for these strokes."""
    return "digits -d " + packed(picture(strokes))


def show(levels):
    return "\n".join("".join(" " if c == 0 else "%x" % c for c in levels[r * 16:r * 16 + 16]) for r in range(16))


if __name__ == "__main__":
    import json
    import sys
    strokes = json.loads(sys.argv[1])
    print(command(strokes))
    print(show(picture(strokes)))
