# The system in a web page (ROADMAP S6, W2)

`make web` writes `build/web/index.html`: one file, about 480 KiB, that
boots this project's operating system in a browser, with a terminal on the
UART and the framebuffer drawn on a canvas. It needs no other file and no
network, so it can be opened from disk or put on any static host. It is not
published anywhere; that is the owner's choice.

**It runs the reference model, not the Verilog.** The page says so at the
top. What runs is `ref/rv32_ref.c`, the C model that every test of the RTL
is compared against, compiled to WebAssembly with Emscripten, with the
SoC's devices (timer, UART, video device and palette, GPU, disk). The model
is not copied or changed: `web/ref_web.c` includes it as it is and adds only
the host's side (bytes out to the page, keys in through the UART's receiver,
a turn for the browser every 200,000 instructions; the file says how).

`make web` also writes `build/web/linux.html` (ROADMAP W2): the same page
and model booting Linux (OpenSBI, Linux 6.12, BusyBox; the one-hart image
of `make linux`, 32 MiB of RAM), 3.6 MiB. That needs Linux built, which
fetches its sources the first time; `python3 scripts/web_build.py` alone
writes only the first page. "Linux in the page" below.

## Files

| file | what |
|---|---|
| `web/ref_web.c` | the wrapper around `ref/rv32_ref.c` for Emscripten |
| `web/term.js` | a small terminal: the escape sequences the system sends (cursor moves, clearing, reverse video) |
| `web/index.html` | the page's template; `scripts/web_build.py` fills in the model, the terminal, the OS image and the disk |
| `scripts/web_build.py` | `make web`: builds the OS image and disk exactly as `make os-check`'s sessions do, runs `emcc`, writes the page (and `os.hex`, `disk.img` beside it) |
| `scripts/web_test.js`, `scripts/web_test.py`, `tests/web_session.txt` | `make web-test`, in `make check` |

## How it is tested (`make web-test`)

Headless Chromium (Playwright) opens the built page and types
`tests/web_session.txt` at it, on the terminal as key presses, each line
after a prompt or a picture and then silence, as the RTL's testbench types.
The session lists files, prints one, runs a pipe, draws two pictures with
the processor (`fbtest paint`) and one with the GPU (`gputest draw`),
writes a file and reads it back, and shuts the system down. Then:

- the run must end with `RESULT EXIT` and the page must carry its
  statement that it runs the reference model, not the Verilog;
- the same image and disk booted on the reference model from the command
  line, the same lines typed: the console's bytes must be the page's, and
  each picture the model writes at a form feed must equal, pixel for pixel
  through the palette, what the page's canvas held at that form feed;
- the same image and disk booted on the RTL of the SoC (Verilator): the
  console's bytes must be the page's (the RTL's pictures against the
  model's are `make os-check`'s business, `scripts/os_gfx.py`);
- the page's terminal must show the last 24 lines of the text.

Deliberate bugs, each tried by hand and each made the test fail (2026-12-09):
a key lost after every space (`ref_web.c`), red drawn from the blue bits
(the canvas), a terminal that does not scroll (`term.js`), the statement
removed from the page, the '/' key ignored (the keyboard handler).

## Linux in the page (`make web-linux-test`, in `make check-long`)

`scripts/web_linux_test.py` loads `build/web/linux.html` in headless
Chromium and types `linux/tests/web.txt` at BusyBox's shell (four lines,
the last `poweroff`); the console from "Run /init" on must equal the
model's on the command line with the same lines typed (the kernel's
stamps hidden: the page's typing comes at other instruction counts).
From loading the page to the first prompt: 7.6 and 8.1 s in headless
Chromium 158 on an idle cloud machine (2026-12-16). Shown to fail on a
lost key and on a page with the wrong amount of RAM; docs/LINUX.md, "In
the browser", has both and the figures.

## What it does not cover

- The terminal's handling of escape sequences is not compared by the test
  (the session prints none); the editor was tried by hand and looks right.
- Time: the model counts instructions, not clock cycles, and the page runs
  as fast as the browser lets it (about 5 million instructions a second in
  headless Chromium here). When the system waits in WFI the model jumps to
  the next timer interrupt, so `sleep` ends quickly.
- The disk lives in the page's memory; it is the same disk on every load.
- Only Chromium has run it. It uses `DecompressionStream`, which current
  Firefox and Safari also have.
