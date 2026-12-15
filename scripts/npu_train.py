#!/usr/bin/env python3
"""Digits for the neural engine's demo: drawn, learnt, quantised (docs/NPU.md).

Usage: scripts/npu_train.py [--out sw/npudemo] [--check]

1. Digits 0 to 9 are drawn with PIL from fonts installed on this machine
   (TRAIN_FONTS), each at a random size, slant, thickness of blur, offset of
   up to two pixels and with noise, as 16 x 16 pictures of 0..127.
   Nothing is downloaded.
2. A network of two layers (256 inputs, 32 hidden with ReLU, 10 outputs)
   is learnt with numpy (plain gradient descent with momentum on the
   cross-entropy).
3. It is quantised to the engine's arithmetic: int8 weights, int32 biases,
   the hidden layer requantised by a shift with rounding and saturation
   (npu/npu.v), int32 outputs. The accuracy of this integer network, which
   is what the engine and the processor compute, is measured on held-out
   digits: new drawings in the training fonts, and drawings in fonts the
   network never saw (HELD_OUT_FONTS).
4. sw/npudemo/net.h gets the weights (in the engine's layout), and
   DEMO_IMAGES held-out digits with their labels; sw/npudemo/expected.txt
   what the demo must print, from the integer network computed here.

The fonts are the machine's, so another machine may learn a different
network: the generated files are committed, and --check only verifies
that the committed net.h and expected.txt agree with each other (by
recomputing the integer network from net.h).
"""
import argparse
import re
import sys
from pathlib import Path

import numpy as np

ROOT = Path(__file__).resolve().parent.parent
FONT_DIR = Path("/usr/share/fonts/truetype")
TRAIN_FONTS = ["dejavu/DejaVuSans.ttf", "dejavu/DejaVuSans-Bold.ttf", "dejavu/DejaVuSerif.ttf",
               "dejavu/DejaVuSansMono.ttf", "freefont/FreeSans.ttf", "freefont/FreeSerif.ttf",
               "freefont/FreeSerifItalic.ttf", "freefont/FreeMono.ttf", "freefont/FreeMonoBold.ttf",
               "crosextra/Carlito-Regular.ttf", "crosextra/Caladea-Regular.ttf",
               "jetbrains-mono/JetBrainsMono-Bold.ttf"]
HELD_OUT_FONTS = ["freefont/FreeSansBoldOblique.ttf", "crosextra/Caladea-BoldItalic.ttf",
                  "dejavu/DejaVuSerif-Bold.ttf"]
SIDE, HIDDEN, CLASSES, N = 16, 32, 10, 8
DEMO_IMAGES = 64


def draw(rng, fonts, count):
    """count pictures (count x 256, 0..127) and their labels."""
    from PIL import Image, ImageDraw, ImageFilter, ImageFont
    big = 4 * SIDE
    xs = np.zeros((count, SIDE * SIDE), dtype=np.int64)
    ys = rng.integers(0, 10, count)
    cache = {}
    for n in range(count):
        path = fonts[rng.integers(len(fonts))]
        size = int(rng.integers(40, 58))
        if (path, size) not in cache:
            cache[(path, size)] = ImageFont.truetype(str(FONT_DIR / path), size)
        font = cache[(path, size)]
        img = Image.new("L", (big, big), 0)
        d = ImageDraw.Draw(img)
        ch = str(ys[n])
        x0, y0, x1, y1 = d.textbbox((0, 0), ch, font=font)
        d.text(((big - (x1 - x0)) / 2 - x0, (big - (y1 - y0)) / 2 - y0), ch, fill=255, font=font)
        img = img.rotate(float(rng.uniform(-12, 12)), resample=Image.BILINEAR)
        img = img.transform(img.size, Image.AFFINE, (1, float(rng.uniform(-0.25, 0.25)), 0, 0, 1, 0),
                            resample=Image.BILINEAR)
        if rng.random() < 0.5:
            img = img.filter(ImageFilter.MaxFilter(3))          # a thicker pen
        small = img.resize((SIDE, SIDE), Image.BOX)
        a = np.asarray(small, dtype=np.float64)
        dx, dy = rng.integers(-2, 3, 2)
        a = np.roll(np.roll(a, dx, axis=1), dy, axis=0)
        a = a * rng.uniform(0.7, 1.0) + rng.normal(0, 18, a.shape)
        xs[n] = np.clip(np.rint(a / 2), 0, 127).reshape(-1)
    return xs, ys


def train(x, y, rng, epochs=40):
    xf = x / 127.0
    w1 = rng.normal(0, 1 / np.sqrt(SIDE * SIDE), (SIDE * SIDE, HIDDEN))
    b1 = np.zeros(HIDDEN)
    w2 = rng.normal(0, 1 / np.sqrt(HIDDEN), (HIDDEN, CLASSES))
    b2 = np.zeros(CLASSES)
    params = [w1, b1, w2, b2]
    vel = [np.zeros_like(p) for p in params]
    lr, batch = 0.05, 64
    for ep in range(epochs):
        order = rng.permutation(len(x))
        for s in range(0, len(x), batch):
            idx = order[s:s + batch]
            xb, yb = xf[idx], y[idx]
            h = np.maximum(xb @ w1 + b1, 0)
            z = h @ w2 + b2
            p = np.exp(z - z.max(axis=1, keepdims=True))
            p /= p.sum(axis=1, keepdims=True)
            p[np.arange(len(idx)), yb] -= 1
            p /= len(idx)
            gw2, gb2 = h.T @ p, p.sum(0)
            gh = (p @ w2.T) * (h > 0)
            gw1, gb1 = xb.T @ gh, gh.sum(0)
            for i, g in enumerate([gw1, gb1, gw2, gb2]):
                vel[i] = 0.9 * vel[i] - lr * (g + 1e-4 * params[i])
                params[i] += vel[i]
        if ep == epochs * 3 // 4:
            lr /= 5
    return params


def requant(v, shift):
    """npu/npu.v: ReLU, a shift right rounding half up, saturation to int8."""
    v = np.maximum(v, 0)
    if shift:
        v = (v + (1 << (shift - 1))) >> shift
    return np.clip(v, -128, 127)


def quantise(params, xcal):
    w1, b1, w2, b2 = params
    s1 = 127 / np.abs(w1).max()
    q1 = np.rint(w1 * s1).astype(np.int64)
    qb1 = np.rint(b1 * 127 * s1).astype(np.int64)         # inputs are x * 127
    acc = np.maximum(xcal @ q1 + qb1, 0)
    shift = max(0, int(np.ceil(np.log2(np.percentile(acc, 99.9) / 127))))
    sh = 127 * s1 / 2 ** shift                              # hidden = h_float * sh
    s2 = 127 / np.abs(w2).max()
    q2 = np.rint(w2 * s2).astype(np.int64)
    qb2 = np.rint(b2 * sh * s2).astype(np.int64)
    return q1, qb1, shift, q2, qb2


def int_net(x, q1, qb1, shift, q2, qb2):
    """The integer network: what the engine and the processor compute."""
    h = requant(x @ q1 + qb1, shift)
    return h @ q2 + qb2


def c_array(name, ctype, vals, per_line=16):
    vals = [int(v) for v in vals]
    lines = [", ".join(str(v) for v in vals[i:i + per_line]) for i in range(0, len(vals), per_line)]
    return (f"static const {ctype} {name}[{len(vals)}] __attribute__((aligned(4))) = {{\n    " +
            ",\n    ".join(lines) + "\n};\n")


def engine_layout(q, cols_pad):
    """W word t*K + k, lane j = q[k, t*N + j] (zero past the last column)."""
    k_in, cols = q.shape
    out = []
    for t in range(cols_pad // N):
        for k in range(k_in):
            out += [q[k, t * N + j] if t * N + j < cols else 0 for j in range(N)]
    return out


def expected_text(logits, labels):
    pred = logits.argmax(axis=1)
    lines = ["npudemo: 64 digits, a network of 256-32-10 in int8"]
    lines += [f"cpu and engine agree on all {len(labels)} outputs"]
    row = "".join(str(int(p)) for p in pred)
    lines += [f"read:   {row}", "labels: " + "".join(str(int(v)) for v in labels)]
    lines += [f"right: {int((pred == labels).sum())} of {len(labels)}"]
    checksum = 0
    for v in logits.reshape(-1):
        checksum = (checksum * 31 + (int(v) & 0xffffffff)) & 0xffffffff
    lines += [f"checksum of the outputs: {checksum:08x}"]
    return "\n".join(lines) + "\n"


def parse_header(path):
    text = Path(path).read_text()
    arrs = {}
    for m in re.finditer(r"static const \w+ (\w+)\[(\d+)\][^=]*= \{([^}]*)\};", text):
        arrs[m[1]] = np.array([int(v) for v in m[3].replace("\n", " ").split(",") if v.strip()], dtype=np.int64)
    shift = int(re.search(r"#define NET_SHIFT (\d+)", text)[1])
    return arrs, shift


def from_layout(img, k_in, cols):
    tiles = -(-cols // N)
    q = np.zeros((k_in, cols), dtype=np.int64)
    a = img.reshape(tiles, k_in, N)
    for t in range(tiles):
        for j in range(N):
            if t * N + j < cols:
                q[:, t * N + j] = a[t, :, j]
    return q


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--out", default=str(ROOT / "sw/npudemo"))
    ap.add_argument("--check", action="store_true")
    ap.add_argument("--picture", help="draw the demo's digits and what the network reads into this PNG")
    a = ap.parse_args()
    out = Path(a.out)

    if a.picture:
        from PIL import Image, ImageDraw
        arrs, shift = parse_header(out / "net.h")
        q1 = from_layout(arrs["net_w1"], SIDE * SIDE, HIDDEN)
        q2 = from_layout(arrs["net_w2"], HIDDEN, CLASSES)
        x = arrs["net_images"].reshape(DEMO_IMAGES, SIDE * SIDE)
        pred = int_net(x, q1, arrs["net_b1"][:HIDDEN], shift, q2, arrs["net_b2"][:CLASSES]).argmax(1)
        sc, cell = 4, SIDE * 4 + 20
        img = Image.new("RGB", (16 * cell, 4 * cell), (255, 255, 255))
        d = ImageDraw.Draw(img)
        for n in range(DEMO_IMAGES):
            px = Image.fromarray((255 - 2 * x[n].reshape(SIDE, SIDE)).astype(np.uint8), "L").resize(
                (SIDE * sc, SIDE * sc), Image.NEAREST)
            cx, cy = (n % 16) * cell + 10, (n // 16) * cell + 2
            img.paste(px, (cx, cy))
            ok = pred[n] == arrs["net_labels"][n]
            d.text((cx + 26, cy + SIDE * sc + 2), str(int(pred[n])), fill=(0, 110, 0) if ok else (200, 0, 0))
        img.save(a.picture)
        print(f"wrote {a.picture}: the digits and what the network reads (red: wrong)")
        return 0

    if a.check:
        arrs, shift = parse_header(out / "net.h")
        q1 = from_layout(arrs["net_w1"], SIDE * SIDE, HIDDEN)
        q2 = from_layout(arrs["net_w2"], HIDDEN, CLASSES)
        x = arrs["net_images"].reshape(DEMO_IMAGES, SIDE * SIDE)
        logits = int_net(x, q1, arrs["net_b1"][:HIDDEN], shift, q2, arrs["net_b2"][:CLASSES])
        want = expected_text(logits, arrs["net_labels"])
        if (out / "expected.txt").read_text() != want:
            print("npu_train --check: expected.txt is not what net.h computes")
            return 1
        print("npu_train --check: net.h and expected.txt agree")
        return 0

    rng = np.random.default_rng(2026)
    xtr, ytr = draw(rng, TRAIN_FONTS, 60000)
    xte, yte = draw(rng, TRAIN_FONTS, 4000)
    xho, yho = draw(rng, HELD_OUT_FONTS, 2000)
    params = train(xtr, ytr, rng)
    w1, b1, w2, b2 = params

    def acc_float(x, y):
        z = np.maximum(x / 127 @ w1 + b1, 0) @ w2 + b2
        return (z.argmax(1) == y).mean()
    q1, qb1, shift, q2, qb2 = quantise(params, xtr[:4000])

    def acc_int(x, y):
        return (int_net(x, q1, qb1, shift, q2, qb2).argmax(1) == y).mean()
    print(f"float network: training {acc_float(xtr, ytr):.4f}, held-out drawings {acc_float(xte, yte):.4f}, "
          f"held-out fonts {acc_float(xho, yho):.4f}")
    print(f"int8 network:  training {acc_int(xtr, ytr):.4f}, held-out drawings {acc_int(xte, yte):.4f}, "
          f"held-out fonts {acc_int(xho, yho):.4f}  (shift {shift})")

    # The demo's digits: the first of the held-out drawings in the training
    # fonts (never trained on).
    xd, yd = xte[:DEMO_IMAGES], yte[:DEMO_IMAGES]
    logits = int_net(xd, q1, qb1, shift, q2, qb2)
    out.mkdir(parents=True, exist_ok=True)
    h = ["/* net.h - written by scripts/npu_train.py; do not edit. The network of the",
         " * neural engine's demo (docs/NPU.md) and its held-out digits.",
         f" * int8 accuracy: held-out drawings {acc_int(xte, yte):.4f} ({len(yte)}),",
         f" * held-out fonts {acc_int(xho, yho):.4f} ({len(yho)}). */",
         "#include <stdint.h>",
         f"#define NET_IN {SIDE * SIDE}", f"#define NET_HIDDEN {HIDDEN}", f"#define NET_OUT {CLASSES}",
         f"#define NET_SHIFT {shift}", f"#define NET_IMAGES {DEMO_IMAGES}", ""]
    hid_pad = -(-HIDDEN // N) * N
    out_pad = -(-CLASSES // N) * N
    h.append("/* Weights in the engine's layout: word t*K + k holds row k of columns t*8 .. t*8+7. */")
    h.append(c_array("net_w1", "int8_t", engine_layout(q1, hid_pad)))
    h.append(c_array("net_w2", "int8_t", engine_layout(q2, out_pad)))
    h.append(c_array("net_b1", "int32_t", list(qb1) + [0] * (hid_pad - HIDDEN), 8))
    h.append(c_array("net_b2", "int32_t", list(qb2) + [0] * (out_pad - CLASSES), 8))
    h.append("/* Digits, one after the other, 256 pixels each (row by row), 0..127. */")
    h.append(c_array("net_images", "int8_t", xd.reshape(-1), 32))
    h.append(c_array("net_labels", "uint8_t", yd))
    (out / "net.h").write_text("\n".join(h))
    (out / "expected.txt").write_text(expected_text(logits, yd))
    print(f"wrote {out / 'net.h'} and {out / 'expected.txt'}: {int((logits.argmax(1) == yd).sum())} of "
          f"{DEMO_IMAGES} demo digits right")
    return 0


if __name__ == "__main__":
    sys.exit(main())
