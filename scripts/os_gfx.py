#!/usr/bin/env python3
"""The operating system's pictures: sessions whose frames are compared.

Usage: scripts/os_gfx.py [--on ref|verilator] [--only NAME[,NAME...]] [--update] [--png DIR] [-v]
       scripts/os_gfx.py --docs [--check]      the pictures in docs/ (DOCS below), written or compared

Like scripts/os_session.py, for the sessions in os/tests/gfx: the system is
booted with its disk (plus the files of os/tests/gfx/NAME.disk, if that
directory exists), the lines of NAME.txt are typed, and besides the console's
output (NAME.expected) the pictures are checked. A picture is taken each
time the system sends a form feed: the kernel does when control-L is typed
at the console, and programs that draw do when a picture is complete. Here
a form feed is also a prompt: the next line is typed a million clock cycles
after it, which is more than the two frames the testbench may need to
record one whole frame.

  --on ref        the reference model writes its framebuffer and palette
                  (ref/rv32_ref.c, +frames) at the form feed. Each must
                  equal the stored os/tests/gfx/NAME.<n>.fb exactly.
  --on verilator  tb/tb_soc.v records what a monitor sees on the video
                  signals of the RTL in the next whole frame. Its timing
                  must be the mode's, and its pixels, reduced to the
                  framebuffer's (scripts/video.py), must be the colours
                  the stored file gives through its palette.

A stored picture is the palette (sixteen colours of three hex digits) and
120 lines of 160 hex digits. --update writes them from a run on the
reference model: look at them (--png DIR writes pictures to look at)
before believing them. The two pictures of `fbtest paint` are also computed
here from the formula, so those do not rest on a stored file alone.

If os/tests/gfx/NAME.novideo exists, the session is for a machine without
the video device: the reference model is run with +video=0, and the session
is left out on the RTL, whose testbench always has the device.
NAME.refonly leaves a session out on the RTL because it is long (the whole
game: a picture per key, a million clock cycles each).

Before the sessions on the reference model, the game's rules are compiled
for the host (os/tests/lampshost.c) and checked there: each rule on a small
town, and the keys of os/tests/lamps_solution.txt must clear every level
(--host does only this).

If os/tests/gfx/NAME.gpu2 exists, the session is for a machine whose GPU
is GPU v2: the reference model is run with +gpu2=1, and the RTL is the SoC
built with gpu/rtl/gpu2.v (build/os2; `make gfx-test` builds it).

A session with a file NAME.idle (a number) is typed that many clock cycles
after a form feed or a prompt, not a million: for a program that does not
wait for its keys (`racer3d` running by itself, which draws the next
picture meanwhile). The number must be less than the time a picture takes,
so that each line is typed while the picture after the form feed is being
drawn and is read before the one after that: then every line meets the same
picture whatever a picture costs ("^." alone is a line that types nothing:
a picture without a key). Such a session is for the reference model only
(NAME.refonly): the testbench records a picture from the video signal in
the frame after the form feed, when this program is already drawing the next.

A session with a file NAME.cycles (a number) may take that many clock
cycles instead of 400 million (a session of many hundreds of pictures).

A session with a file NAME.same (another session's name) stores no
pictures: its pictures must be that session's, one for one.

A session with a file NAME.keep (picture numbers) has too many pictures to
store: only those named are kept whole, and NAME.sums has a hash of the
colours of every one, which both the model's and the RTL's must match.
"""
import argparse
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import os_session  # noqa: E402
import run_os  # noqa: E402
import video  # noqa: E402

GFX = run_os.OS / "tests/gfx"
IDLE = 1_000_000
W, H = 160, 120


def read_fb(path):
    """A stored or dumped picture as rows of (r, g, b), or None if it is malformed."""
    lines = Path(path).read_text().split("\n")
    head = lines[0].split()
    if len(head) != 17 or head[0] != "palette" or len(lines) != H + 2 or lines[-1] != "":
        return None
    try:
        pal = [tuple(int(d, 16) * 17 for d in c) for c in head[1:]]
        if any(len(c) != 3 for c in head[1:]) or any(len(l) != W for l in lines[1:H + 1]):
            return None
        return [[pal[int(ch, 16)] for ch in l] for l in lines[1:H + 1]]
    except ValueError:
        return None


def picture_sum(pic):
    """A hash of a picture's colours, the same for the model's and the RTL's."""
    import hashlib
    return hashlib.sha256(bytes(v for row in pic for p in row for v in p)).hexdigest()[:32]


def paint_expected(second):
    """What `fbtest paint` draws (os/bin/fbtest.c), from its formula."""
    pal = [((i * 17), (15 - i) * 17, (i ^ 5) * 17) for i in range(16)]
    pix = [[15 if x in (0, W - 1) or y in (0, H - 1) else (x + 3 * y + ((x * y) >> 5)) & 15 for x in range(W)]
           for y in range(H)]
    if second:
        for i in range(H):
            pix[i][i] = 9
    return [[pal[v] for v in row] for row in pix]


def first_diff(got, want):
    diff = [(x, y) for y in range(H) for x in range(W) if got[y][x] != want[y][x]]
    x, y = diff[0]
    return f"{len(diff)} pixels differ, first at ({x},{y}): got {got[y][x]}, expected {want[y][x]}"


def run_gfx(name, hexf, disk, on, update=False, verbose=False, png=None, gfx=None, out=None):
    """A list of problems, the cycle count and the number of pictures."""
    gfx = gfx or GFX
    out = out or hexf.parent
    prefix = out / f"gfx.{name}.{on}."
    for old in out.glob(prefix.name + "*"):
        old.unlink()
    typed = os_session.typed_text((gfx / f"{name}.txt").read_text())
    dout = out / f"gfx.{name}.{on}.img"
    idlef = gfx / f"{name}.idle"
    idle = int(idlef.read_text().split()[0]) if idlef.exists() else IDLE
    limitf = gfx / f"{name}.cycles"
    limit = int(limitf.read_text().split()[0]) if limitf.exists() else os_session.MAX_CYCLES
    result, output = run_os.run(hexf, on, typed, limit * CYCLES_FACTOR, run_os.DEFAULT_RAM, disk, dout, idle=idle * CYCLES_FACTOR,
                                prompts="$\f", idle_unasked=os_session.IDLE_UNASKED, frames=prefix,
                                video=not (gfx / f"{name}.novideo").exists(),
                                gpu2=(gfx / f"{name}.gpu2").exists())
    if verbose:
        sys.stdout.write(os_session.visible(output))
    problems = []
    if not result.startswith("RESULT EXIT"):
        problems.append(f"the system did not shut down: {result}")
    shown = os_session.visible(output)
    exp = gfx / f"{name}.expected"
    import re
    if update:
        exp.write_text(re.sub(r"\d+ pages free", "<n> pages free", shown, count=1))
    else:
        problems += [os_session.shorten(p, shown, exp.read_text()) for p in run_os.compare(shown, exp.read_text())]

    if on == "ref":
        files = sorted(out.glob(prefix.name + "[0-9][0-9][0-9][0-9].fb"))
        pictures = [read_fb(f) for f in files]
    else:
        files = video.frames(prefix)
        pictures = []
        for f in files:
            fr = video.Frame(f)
            problems += fr.check_timing("cea480p")
            rows, bad = fr.framebuffer("cea480p")
            problems += bad
            pictures.append(rows or None)
    # What is stored: NAME.<n>.fb, whole pictures; and, for sessions with
    # too many pictures to keep (a game: one per key), NAME.sums with a
    # hash of every picture's colours, and only the pictures NAME.keep
    # names kept whole.
    # NAME.same names another session whose pictures this one's must be,
    # one for one (the game drawn by the GPU and by the processor):
    # nothing is stored for NAME itself but its console output.
    same = gfx / f"{name}.same"
    if same.exists():
        name = same.read_text().strip()
    keep, sumf = gfx / f"{name}.keep", gfx / f"{name}.sums"
    if update and not same.exists():
        for s in gfx.glob(f"{name}.[0-9]*.fb"):
            s.unlink()
        wanted = {int(x) for x in keep.read_text().split()} if keep.exists() else set(range(len(files)))
        for n, f in enumerate(files):
            if n in wanted:
                (gfx / f"{name}.{n}.fb").write_text(f.read_text())
        if keep.exists():
            sumf.write_text("".join(f"{n} {picture_sum(p)}\n" for n, p in enumerate(pictures)))
    stored = {int(p.name.split(".")[-2]): p for p in gfx.glob(f"{name}.[0-9]*.fb")}
    sums = dict(l.split() for l in sumf.read_text().splitlines()) if sumf.exists() else None
    count = len(sums) if sums is not None else len(stored)
    if len(pictures) != count:
        problems.append(f"{len(pictures)} pictures, {count} stored")
    if (gfx / f"{name}.novideo").exists():
        if pictures:
            problems.append("pictures from a machine without the video device")
    elif len(output.split("\f")) - 1 != len(pictures):
        problems.append(f"{len(output.split(chr(12))) - 1} form feeds on the console, {len(pictures)} pictures")
    for n, pic in enumerate(pictures[:count]):
        if pic is None:
            problems.append(f"picture {n} cannot be read")
            continue
        if sums is not None and picture_sum(pic) != sums.get(str(n)):
            problems.append(f"picture {n} is not the one whose hash is in {sumf.name}")
        if png:
            Path(png).mkdir(parents=True, exist_ok=True)
            video.write_png(Path(png) / f"{name}.{n}.{on}.png", pic, 4)
        if n not in stored:
            continue
        s, want = stored[n], read_fb(stored[n])
        if want is None:
            problems.append(f"picture {n}: the stored file cannot be read")
            continue
        if on == "ref" and files[n].read_text() != s.read_text() and pic == want:
            problems.append(f"picture {n}: the same colours as {s.name}, but not the same pixel values or palette")
        if pic != want:
            problems.append(f"picture {n} is not {s.name}: " + first_diff(pic, want))
    # The pictures of fbtest paint, by the formula: named in NAME.paint as
    # two numbers, the pictures that must be the first and the second.
    pf = gfx / f"{name}.paint"
    if pf.exists():
        for second, n in enumerate(int(x) for x in pf.read_text().split()):
            if n >= len(pictures) or pictures[n] is None:
                problems.append(f"picture {n} (fbtest paint) is missing")
            elif pictures[n] != paint_expected(second):
                problems.append(f"picture {n} is not what fbtest paint draws: " +
                                first_diff(pictures[n], paint_expected(second)))
    cycles = result.split("cycles=")[-1] if "cycles=" in result else "?"
    return problems, cycles, len(pictures)


# --rcc: rcc's code is not optimised and the game takes longer to draw
# everything; the limit is raised for those runs only.
CYCLES_FACTOR = 1

# --rcc: sessions not run, because what they show depends on the size of
# the programs' code (the free memory that `free` prints, and draws).
RCC_NOT_COMPARABLE = ("boot", "gpu", "gpu2")


def build(rcc=None, rcc_skip=()):
    if rcc:
        hexf, _ = run_os.build("init", out=run_os.OUTDIR / "init-rcc", rcc=rcc, rcc_skip=rcc_skip)
    else:
        hexf, _ = run_os.build("init")
    base = {}
    diskdir = run_os.OS / "tests/disk"
    for p in sorted(diskdir.rglob("*")):
        base["/" + str(p.relative_to(diskdir))] = None if p.is_dir() else p.read_bytes()
    return hexf, base


def disk_for(name, hexf, base, gfx=None):
    extra = dict(base)
    d = (gfx or GFX) / f"{name}.disk"
    if d.exists():
        for p in sorted(d.rglob("*")):
            extra["/" + str(p.relative_to(d))] = None if p.is_dir() else p.read_bytes()
    return run_os.build_disk(hexf, os_session.DISK_BLOCKS, extra, tests=False)


def host_game():
    """The game's rules on the host (os/tests/lampshost.c): each rule on a
    small town, and the stored keys must clear every level. A list of
    problems."""
    import subprocess
    out = run_os.OUTDIR
    out.mkdir(parents=True, exist_ok=True)
    exe = out / "lampshost"
    r = subprocess.run(["cc", "-std=c99", "-O2", "-Wall", "-Wextra", "-Werror", "-o", str(exe),
                        str(run_os.OS / "tests/lampshost.c")], capture_output=True, text=True)
    if r.returncode:
        return ["os/tests/lampshost.c does not compile: " + r.stderr[-300:]]
    problems = []
    solution = (run_os.OS / "tests/lamps_solution.txt").read_text().split()
    for args in (["--rules"], ["--check"] + solution):
        r = subprocess.run([str(exe)] + args, capture_output=True, text=True)
        if r.returncode:
            problems += [l for l in r.stdout.splitlines() if l][:4] or [f"lampshost {args[0]} failed"]
        else:
            print(r.stdout.strip() + " (host)")
    return problems


# The pictures in docs/ and the README: file, session, picture number.
DOCS = [("os-console.png", "console", 0), ("os-editor.png", "boot", 1), ("os-lamps.png", "lamps_all", 150)]
# Animations: file, session, pictures, hundredths of a second a picture.
# The game's first level, from the first step to the last lamp. The racer
# driving itself (ROADMAP G2c, step 5): the grid and the rivals, the first
# lap with its hills and curves, and into the second, where the textures go
# from perspective-correct to affine at picture 200 and back at 300 (the
# words on the top line say which). A step of its physics is an eighth of
# a second, so 12 is nearly its own pace; that is the game's clock, not a
# measurement of the Verilog.
DOCS_GIFS = [("os-lamps.gif", "lamps_all", range(1, 79), 18),
             ("gpu2-racer.gif", "racer_lap", range(0, 330), 12)]


def docs(hexf, base, check):
    """Write docs/os-*.png and the animation from the reference model's
    pictures of this run (or, with check, require them to be what is
    there). Returns the exit status."""
    out, bad, made = run_os.isa.ROOT / "docs", 0, {}
    pics = {}
    for name in sorted({d[1] for d in DOCS} | {g[1] for g in DOCS_GIFS}):
        problems, _, _ = run_gfx(name, hexf, disk_for(name, hexf, base), "ref")
        if problems:
            print(f"OS pictures {name} (reference model): FAILED\n  " + problems[0])
            return 1
        files = sorted(hexf.parent.glob(f"gfx.{name}.ref.[0-9][0-9][0-9][0-9].fb"))
        pics[name] = [read_fb(f) for f in files]
    # Drawn into the build directory first, then copied or compared.
    work = hexf.parent / "docs"
    work.mkdir(exist_ok=True)
    for fname, name, n in DOCS:
        video.write_png(work / fname, pics[name][n], 4)
        made[fname] = (work / fname).read_bytes()
    for fname, name, frames, delay in DOCS_GIFS:
        video.write_gif(work / fname, [pics[name][n] for n in frames], delay_cs=delay, scale=2)
        made[fname] = (work / fname).read_bytes()
    for fname, data in made.items():
        if not check:
            (out / fname).write_bytes(data)
        elif not (out / fname).exists() or (out / fname).read_bytes() != data:
            print(f"docs/{fname} is not what this tree draws: run scripts/os_gfx.py --docs")
            bad = 1
    if not bad:
        print(f"docs: {', '.join(made)} {'are what the reference model draws' if check else 'written'}")
    return bad


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--on", choices=["ref", "verilator"], default="ref")
    ap.add_argument("--only", default="")
    ap.add_argument("--update", action="store_true")
    ap.add_argument("--png")
    ap.add_argument("--docs", action="store_true", help="write the pictures of docs/ (DOCS) from a run on the model")
    ap.add_argument("--check", action="store_true", help="with --docs: compare instead of writing")
    ap.add_argument("--host", action="store_true", help="only the game's rules on the host")
    ap.add_argument("-v", action="store_true")
    ap.add_argument("--rcc", help="compile os/bin with this rcc (docs/CC.md)")
    ap.add_argument("--rcc-skip", default="", help="programs left to gcc with --rcc, comma-separated")
    a = ap.parse_args()
    if a.update and a.on != "ref":
        sys.exit("error: --update takes its pictures from the reference model")
    host_failed = 0
    if a.host or (a.on == "ref" and not a.docs):
        problems = host_game()
        if problems:
            host_failed = 1
            print("The game's rules on the host: FAILED")
            for p in problems:
                print("  " + p)
        if a.host:
            sys.exit(host_failed)
    try:
        hexf, base = build(a.rcc, [x for x in a.rcc_skip.split(",") if x])
    except run_os.BuildError as e:
        sys.exit(f"error: {e}")
    if a.docs:
        sys.exit(docs(hexf, base, a.check))
    names = sorted(p.stem for p in GFX.glob("*.txt"))
    if a.rcc:
        global CYCLES_FACTOR
        CYCLES_FACTOR = 4
        names = [n for n in names if n not in RCC_NOT_COMPARABLE]
    if a.only:
        names = [n for n in names if n in a.only.split(",")]
    if not names:
        sys.exit("error: no sessions")
    what = {"ref": "reference model", "verilator": "RTL, Verilator"}[a.on]
    failed = host_failed
    took = {}
    for name in names:
        if a.on != "ref" and ((GFX / f"{name}.novideo").exists() or (GFX / f"{name}.refonly").exists()):
            continue        # the testbench's SoC always has the device; or the session is too long for it
        problems, cycles, n = run_gfx(name, hexf, disk_for(name, hexf, base), a.on, a.update, a.v, a.png)
        if problems:
            failed += 1
            print(f"OS pictures {name} ({what}): FAILED")
            for p in problems[:8]:
                print("  " + p)
        else:
            # On the RTL, a session whose pictures are another's: how the
            # two compare in time. Both type the same keys with the same
            # pauses, so the difference is the drawing. (On the reference
            # model the GPU takes no time: nothing to compare.)
            took[name] = cycles
            other = (GFX / f"{name}.same").read_text().strip() if (GFX / f"{name}.same").exists() else None
            versus = ""
            if a.on != "ref" and other in took and n:
                d = int(took[other]) - int(cycles)
                versus = (f"; the same pictures as {other}, in {abs(d)} clock cycles {'fewer' if d >= 0 else 'more'} "
                          f"({abs(d) // n} a picture)")
            print(f"OS pictures {name} ({what}): {'written' if a.update else 'as expected'}, {n} pictures, "
                  f"{cycles} {'instructions' if a.on == 'ref' else 'clock cycles'}{versus}")
    sys.exit(1 if failed else 0)


if __name__ == "__main__":
    main()
