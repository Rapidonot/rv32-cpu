# The system in a web page (ROADMAP S6, W2, W3)

`make web` writes `build/web/index.html`: one file, 718 KiB (with the C compiler on its disk; 541 KiB before), that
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
| `tests/web_game.txt`, `tests/web_pictures.txt` | the buttons' sessions for the same test (W3) |
| `tests/web_compile.txt`, `web/fib.c` | the third button's session, and the C program it compiles (W3, part 2) |
| `scripts/os_cc.py` | what compiling inside the system needs on a disk: `/bin/rcc`, the library for `as` to link with, the headers |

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

## The buttons (ROADMAP W3, part 1)

The operating system's page has buttons, so that a visitor sees
something without knowing a command (the Linux page has none). The
first two:

- **Play the game, drawn by the GPU** types `lamps -g` and shows the
  game's keys under the picture; the visitor plays at the console.
- **Show the GPU's and the framebuffer's pictures** types `gputest draw`,
  then `fbtest paint`, and the key each picture waits for, a second and
  a half after the picture is complete.

A click does nothing that the keyboard could not: it types at the
terminal, where the command is seen (`SCRIPTS` in `web/index.html`). The
system boots when the page loads; a command is typed when the console's
last word is the shell's prompt and nothing has come for 0.4 s, so a
click made during the boot waits, and so does one made while a program
has the terminal. A button is on the page only if a session of the test
clicks it: the test fails on a button that none does.

**Tested in `make web-test`** (both gates): the page is loaded once for
the typed session and once for each button's (three times for these two). Besides the typed session above, headless Chromium clicks the
game's button as soon as the page is loaded, plays fifteen keys of the
first level (two lamps) on the keyboard, clicks the pictures' button
while the game has the terminal, plays two more keys and `q`, waits for
that button to type its commands at the shell, and types `exit`
(`tests/web_game.txt`); and clicks the pictures' button on a freshly
loaded page and types only `exit` when the shell is back
(`tests/web_pictures.txt`). For each, the
console must equal the reference model's on the command line with the
same input typed (what the button types is in the session file, on the
lines `@types`), and every picture the model's at the same form feed (21
and 3 pictures); the keys must be shown after the game's button and not
otherwise. The buttons' sessions are not run on the RTL here: `lamps
-g`, `gputest draw` and `fbtest paint` are on the RTL in `make os-check`.

Deliberate faults, each tried by hand and put back (2026-12-16):

| fault | the test said |
|---|---|
| the game's button types `lamps` without `-g` | "line 3: got '$ lamps', expected '$ lamps -g'" |
| a picture's key typed without waiting for the picture | the key reaches the shell: "got ' clear: 37296 pixels'", 1 picture of 3, timed out |
| the keys never shown | "the game's keys are not shown beside the picture after the click on its button" |
| a third button that no session clicks | "the page's buttons are ['b-game', 'b-pictures', 'b-soon'], the sessions click ['b-game', 'b-pictures']" |
| the pictures' button forgets its last key | timed out before `exit`; "got 'xpaint: read back ok ...'" |
| a command typed without waiting for the prompt | first **passed**: with the click during the boot only, the console holds what is typed ahead and the shell echoes it when it reads, so nothing differs. The game's session now also clicks the other button while the game has the terminal; then: "gputest draw" is typed at the game, 31 pictures for 21, timed out |

## The third button: compile a C program (ROADMAP W3, part 2)

**Compile a C program and run it** types five commands, each when the
shell's prompt is back:

    cd /home
    cat fib.c
    rcc -I/include -o fib.s fib.c
    as -l /lib/libc.elf /lib/libc.sym -o fib fib.s
    ./fib

The visitor sees the source, then the project's own C compiler (`rcc`,
compiled by itself, 162 KiB) turn it into assembly inside the system, the
system's assembler (`os/bin/as.c`) make a program of it and link it with
the C library, and the program print its ten lines. No script hides the
two commands. `edit fib.c` and another click compile what the visitor
wrote; `docs/CC.md` says what rcc accepts and what `as` is ("Inside the
system").

For this the page's disk (and only it; `scripts/web_build.py`) carries
`/bin/rcc`, `/lib/libc.elf` (the library as one file, 67 KiB) with
`/lib/libc.sym` (its 232 names), 26 headers in `/include`, and
`/home/fib.c` (`web/fib.c`): 1,226 of the disk's 1,989 data blocks of 1
KiB are used, 75 of 256 inodes. The system still boots with 4 MiB of RAM,
in which rcc compiles a short program; rcc never frees memory, so a
program of several hundred lines will not compile here (the shell's
1,300 lines need the tests' 64 MiB).

**Tested in `make web-test`** (both gates), as the other buttons: the page
is loaded a fourth time, headless Chromium clicks the button and types
`exit` when the shell is back (`tests/web_compile.txt`). The console must
equal the reference model's on the command line typed the same five
commands. That alone would pass if the compiled program printed nonsense
on both, so the session also names fourteen lines that the console must
hold one after another: the `rcc`, `as` and `./fib` commands, `fib(1) =
1` to `fib(10) = 55`, and then the prompt with `exit` (nothing between,
such as "Segmentation fault"). The typed session of the test still runs
on the RTL with this disk; the button's session is not run on the RTL
(22 million instructions on the page, 12 million on the command line,
where nothing waits for a browser).

Deliberate faults, each tried by hand and put back (2026-12-16):

| fault | the test said |
|---|---|
| the button's `as` line without the library | "after '$ rcc -I/include -o fib.s fib.c' it has ['$ as -o fib fib.s', 'as: fib.s:73: undefined: printf', '$ ./fib', 'sh: ./fib: not found', ..." and "line 16: got '$ as -o fib fib.s', expected '$ as -l /lib/libc.elf /lib/libc.sym -o fib fib.s'" |
| the button forgets `./fib` | "line 17: got '$ exit', expected '$ ./fib'" |
| the library's names not on the disk | console equal to the model's; "'as: cannot open /lib/libc.sym', '$ ./fib', 'sh: ./fib: not found'" |
| `fib.c`'s loop one short (page and model agree) | console equal to the model's; "the console does not hold the session's 14 expected lines one after another; ... 'fib(9) = 34', '$ exit'" |
| `/bin/rcc` not on the disk | console equal to the model's; "'sh: rcc: not found', ... 'as: cannot open fib.s'" |

The assembler itself has its own test and 28 injected bugs (`make
as-test`, `make as-mutants`; `docs/CC.md`).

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
