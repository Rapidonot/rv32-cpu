# The system in a web page (ROADMAP S6, W2, W3)

`make web` writes `build/web/index.html`: one file, 770 KiB (with the C compiler on its disk and the racer; 541 KiB before the compiler), that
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
writes only the first page. "Linux in the page" below. And
`build/web/linux4.html` (ROADMAP W3, part 5): the model with four
processors booting the Linux built for four, 2.6 MiB. "Linux on four
cores" below.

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
| `tests/web_digit.txt`, `scripts/web_digit.py` | the drawing box's session, and its scaling done a second time for the test (W3, part 3) |
| `linux/tests/web4.txt` | the session typed at Linux on four cores (W3, part 5; `scripts/web_linux_test.py --harts 4`) |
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

## The racer's button (ROADMAP G2c, step 3)

**Race in 3D (GPU v2)** types `racer3d` (`os/bin/racer3d.c`; docs/OS.md,
"The racer") and shows the racer's keys under the picture, from when the
command is typed; the first game's keys are put away then, and the
racer's when that game's button types. For it **the page's machine has
GPU v2**: `web_start` in `web/ref_web.c` gives the model `+gpu2=1` on the
operating system's page (`GPU2` in `web/index.html`; the Linux pages'
machines are as they were). GPU v2 draws all that G1 draws, and the
buttons and pictures that were there are tested as before, now against
the model on the command line with `+gpu2=1` and, for the typed session,
against the RTL of the SoC with `gpu/rtl/gpu2.v` (`build/os2`).

**The race runs by itself (ROADMAP G2d, 2026-12-17)**: it waits on the
grid for the first key and then moves a step for each picture, as fast as
the browser runs the model. The page shows no frames a second: what it
draws is the reference model's GPU, which takes no time, and how fast the
pictures follow is the browser's affair (in headless Chromium beside
other work here, three to nine pictures a second).

**Whole pictures only.** The page used to copy the framebuffer whenever
it drew its screen, also while a picture was being drawn: the racer fills
the sky and the grass first, so in about half of the page's draws the
road was missing (the owner's "green flash"). `web/ref_web.c` now keeps a
copy of the framebuffer and the palette at each form feed (the system's
"this picture is complete"), and the page shows that copy while the form
feed is the last byte the machine sent and is less than two seconds old;
otherwise the framebuffer as it is. So the console drawn on the
framebuffer, `fbtest`, and anything that prints after its form feed look
as they did, and the first game is seen in whole pictures too. **This is
the page's doing, not the machine's:** there is one framebuffer, and on a
board the half-drawn picture can be seen (`docs/GPU.md`).

**Keys held and let go.** While the racer has the terminal (it says so:
`ESC [ ? 7 7 h`, which `web/term.js` reads; `ESC [ ? 7 7 l` when it
leaves), the page sends the byte of a held `w` `a` `s` `d` or arrow key
every 40 ms itself, leaves out the keyboard's own repeats, and sends the
key's capital letter when it is let go (also when the console loses the
focus). So gas and wheel count from key down to key up. For every other
program keys are typed as the keyboard sends them.

**Tested in `make web-test`, the race as a person plays it**
(`scripts/web_race_live.js`, judged by `scripts/web_test.py`, "live"):
headless Chromium clicks the button; for three seconds no key, and no
picture may come after the grid's; `w` down and up, then no key until 40
more pictures have come; the up arrow held for two minutes, in which the
console may get nothing but form feeds (no prompt, no `w` at a shell),
and every time the page draws its screen in those two minutes, the
screen must be, pixel for pixel, the picture at the last form feed (so no
picture is shown while it is drawn; the owner's sign of the fault, the
row y = 112 grass from edge to edge, would not do as the test: with the
gas alone the car ends far out on the grass, where a whole picture has
that row all grass too); `r`, then the grid's picture and no
more; `q`, and the racer's last line must be "0 m in 0 steps"; `exit`. No
picture is compared: which picture a key meets depends on the browser's
speed. Whether the two minutes reach the finish depends on it too (here
they do not); the finish with keys coming after it is tested on the model
(`os/tests/gfx/racer_live_finish`, docs/OS.md).

Deliberate fault, tried by hand and put back (2026-12-17): the page
showing the framebuffer as it is (`whole_shown()` in `web/ref_web.c`
always 0), with the gas held 20 s: "in 196 of the 640 times the page drew
its screen while the gas was held, the screen was not the picture at the
last form feed: a half-drawn picture was shown", "web test: FAILED".
Without the fault: 0 of 1,010 in 30 s. (The first form of the check,
the row y = 112 of one colour, caught the fault too, 71 of 263, and then
failed without it, 2,391 of 3,863 in two minutes, for the reason above.)

**A step for each key, tested as before** (`tests/web_race.txt`): headless
Chromium types `racer3d --step`, presses eight keys (gas,
the wheel by a letter and by an arrow key, `p`, `c`, the brake), clicks
the pictures' button while the racer has the terminal, presses one key
more and `q`, waits for that button to type its commands at the shell,
and types `exit`. The console must equal the model's and each of the 13
pictures the model's at the same form feed. That the racer's keys are
under the picture after the click on its button is now asked by the live
test, and that the first game's are not shown by this one.

Deliberate faults, each tried by hand and put back (2026-12-17):

| fault | the test said |
|---|---|
| the page's machine without GPU v2 (`gpu2=0` in `scripts/web_build.py`) | "got "racer3d: this machine's GPU has no triangles by their corners (it needs GPU v2)", expected ''", "13 pictures, the page has 0", the run did not end |
| the racer's button shows the first game's keys | "the game's keys are shown though its button was not the one clicked", "the racer's keys are not shown beside the picture after the click on its button" |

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

## The drawing box: a digit read by the neural engine (ROADMAP W3, part 3)

Under the buttons is a black box of 192 x 192 in which the visitor draws
a digit with the mouse or a finger. **Read my digit with the neural
engine** types one command at the console, `digits -d` and the picture,
and the program (`os/bin/digits.c`) prints the picture as it got it, what
the engine reads in it, its second guess, and whether the processor's own
arithmetic gives the same ten outputs. **Clear** empties the box; the
first button is disabled while the box is empty.

- **From strokes to the network's input** (`pictureOf` in
  `web/index.html`). The training pictures (`scripts/npu_train.py`) are a
  digit centred by its bounding box in 64 x 64, 29 to 42 pixels high,
  reduced to 16 x 16 by averaging 4 x 4. So the drawing's bounding box is
  centred in 64 x 64 and scaled until its longer side is 36; the strokes
  are a pen of radius 2.75; a pixel is ink if its centre is within the
  pen of a stroke; each 4 x 4 block's count of ink pixels (16 taken as
  15) is one pixel of four bits. Where and how large the digit was drawn
  does not matter. This is plain arithmetic on whole-number points, not
  the browser's canvas, so it is the same in every browser and can be
  done a second time by the test.
- **The command.** 256 pixels of four bits, six bits to a character of
  `0-9 a-z A-Z + -`: 171 characters. One hexadecimal digit a pixel would
  be easier to read but is a line of 266 characters, and the kernel's
  console holds 256 (found by the first trial, which hung; the kernel is
  not changed for this). `digits -d` shows the picture anyway.
- **In the system.** `digits -d PICTURE` gives the picture to the engine
  as the first of eight through the system call `npu`, with the same list
  of commands as the demo's 64 digits (docs/NPU.md), and runs the network
  on the processor too.

**What the page says and does not say.** The network learned from digits
printed in fonts (94.95% of held-out drawings in its training fonts,
91.10% in fonts never seen: docs/NPU.md), not from handwriting, and
nothing was measured for digits drawn with a mouse: the page says that it
can be wrong and shows the second guess. By hand, eleven digits made of
straight strokes and arcs (0 to 9, the 1 twice) were all read right
(2026-12-16), which is an anecdote and not a rate. The engine's speed-up
(46.5 times the processor alone) is quoted as measured on the Verilog in
simulation, not on the page, which counts instructions.

**Tested in `make web-test`** (both gates): the page is loaded a fifth
time (`tests/web_digit.txt`). Headless Chromium draws with the mouse: a
stroke that is no digit, **Clear**, a four in two strokes, small in a
corner of the box, a click on the button; **Clear**, a seven over the
whole box, the button again; `exit`. The button must be disabled before
anything is drawn and after **Clear**. The model on the command line is
typed, in the clicks' places, the command that `scripts/web_digit.py`
computes from the same strokes (the scaling written a second time, in
Python), and the page's console must equal the model's: so the page typed
that command to the character. The session also names the lines the
console must hold: "the engine reads: 4 (second guess: 0)", and the
seven's command, its picture row by row, "the engine reads: 7 (second
guess: 2)", each followed by the agreement of engine and processor.
`digits -d` with the seven, and used wrongly three ways, is also in the
operating system's session `npu` (`make os-check`: on the model and on
the RTL, where the engine is `npu/npu.v`).

Deliberate faults, each tried and put back (2026-12-16); "session" is
that `npu` session on the model:

| fault | the test said |
|---|---|
| **Clear** does not forget the strokes | "it has no line 'the engine reads: 4 (second guess: 0)'" (and the console differs from the model's) |
| the drawing not centred | the same |
| the drawing not enlarged | the same |
| the page packs a pixel's bits in the other order | the seven's command and picture are others |
| a thinner pen (radius 2) | the seven's command and picture are others |
| a new stroke joined to the one before | "line 3: got '$ digits -d ...', expected '$ digits -d ...'" |
| the button enabled on an empty box | first **passed** (nothing clicked it then); the session now requires it disabled: "the button #b-read can be clicked at step 0, where it must not" |
| `digits`: ink at half strength | the picture's rows differ; session: "line 13: got '  \|    ........    \|'" |
| `digits`: the second guess is the first | no line "reads: 4 (second guess: 0)"; session: "got 'the engine reads: 7 (second guess: 7)'" |
| `digits`: a character's bits in the other order | the picture's rows differ; session the same |
| `digits`: the picture given to the engine as the second of eight | no line "reads: 4 ..."; session: "got 'the engine reads: 7 (second guess: 1)'" |

## The link to Linux and back (ROADMAP W3, part 4)

`make web` writes both pages side by side, and each now has a link to the
other: "Boot Linux on this machine" on the operating system's page
(`linux.html`), "Back to this project's own operating system" on Linux's
(`index.html`). They are plain links between two files, so the pair works
from disk or from any static host as long as both files are there. The
operating system's page gets its link only when the Linux page is built
with it (`scripts/web_build.py --linux`, which is what `make web` runs);
the page that `make web-test` builds alone has none.

**Tested in `make web-linux-test`** (`make check-long`): headless Chromium
loads the operating system's page, clicks the link, must arrive at
`linux.html`, and the Linux session of that test runs on the page arrived
at (console from `/init` equal to the command line's, as before). Then
`linux.html` is loaded by itself, its link back clicked: the browser must
arrive at `index.html`, which must boot to the shell's prompt and shut
down at `exit`. By hand, 2026-12-16: passed; Linux's first prompt 10.0 s
after arriving by the link (a machine with other work on it).

Deliberate faults, each tried and put back (2026-12-16):

| fault | the test said |
|---|---|
| the link's address wrong (`linux.htm`) | "the link #b-linux did not lead to linux.html" |
| the link back leads to Linux's own page | "the link back from Linux's page: the link #b-os did not lead to index.html (at linux.html)" |
| the operating system's page built without the link | "the link #b-linux did not lead to linux.html (at index.html)" |

## Linux on four cores (ROADMAP W3, part 5)

`build/web/linux4.html` is the same page with the model started as the
command line starts it with `+harts=4`: four processors that take turns,
one instruction each, sharing the memory and the devices, booting the
system of ROADMAP X10 (`scripts/linux_build.py --harts 4`: OpenSBI
starting every hart, a kernel with `CONFIG_SMP`, BusyBox with `nproc`,
the workload `par`). The operating system's page and the one-core Linux
page each have a link to it, "Boot Linux on four cores", and it has
links back to both.

**The wait, measured.** The boot executes 138,800,000 instructions (steps
of all four harts together, counted by the page in slices of 200,000;
the same on every load, since nothing is typed before the prompt) before
the shell's first prompt. In headless Chromium 158 on the cloud machine
with nothing else running that took **37.0 s** (2026-12-16; `python3
scripts/web_linux_test.py --harts 4` prints both figures; 35.8 and 33.8 s
with the page loaded by itself, twice); beside the quick gate at the
lowest priority, 70 and 88 s. The roadmap's limit for
having the page at all is three minutes, and the test fails over it. One
core boots in 7.6 to 8.1 s: four take five times as long, not four,
because the model changes hart at every step.

**The boot's progress.** Under the console a bar shows the instructions
executed against that figure (`LINUX4_BOOT` in `scripts/web_build.py`),
with the time left at the browser's rate so far, until the shell's
prompt appears; the kernel's log scrolls in the console meanwhile. The
page's words give the wait as what it was in headless Chromium on the
machine that tested it, not as a promise.

**What the page says and does not.** `nproc` answers 4, and `par 40`
runs four jobs one after another and then at once and prints two times.
Those are the model's clock, which counts instructions: they show that
Linux uses the four processors and are no measurement of the Verilog.
The page says so, and quotes 3.48 (four pipelines in simulation, `make
linux-smp`) as the RTL's figure with that label.

**When Linux is idle.** With several harts the model does not skip the
time a waiting hart waits (WFI is a no-op there), so the four idle loops
go on executing. `web/ref_web.c` takes the system to be idle when a slice
had no step in user mode, nothing is typed and nothing was printed for
two seconds, once the page has seen the shell's first prompt
(`web_rest`), and then rests 100 ms after each slice: 1.2 to 1.4 million
steps a second after the prompt against 3.7 to 4.0 while booting, and a
typed `nproc` was answered in 1.7 s (by hand, 2026-12-16). That changes
how fast the machine's time passes and nothing that it computes. A typed
byte's time is four times as many steps as with one hart, for the same
reason that the model's clock counts one for every four steps.

**A fault of this rest, found by measuring again and not by the test.**
As first merged (`19816e2`) the rest did not wait for the prompt, and the
boot, which is all in the kernel and has silent stretches, rested too:
64 to 69 s to the prompt in five runs where it had been 37.7 s before
the rest was written, while the page's words said 38 s. I took the
longer times for the other work on the machine until a run with nothing
beside it gave 64.4 s. The test passed throughout: it holds the wait
only to the roadmap's 180 s, because a tighter limit would fail beside
the gate's other pieces. Put right the same day (the rest only after
the prompt; 37.0 s again).

**Tested in `make web-linux-test`** (`make check-long`), its second
command: headless Chromium loads the operating system's page, clicks
"Boot Linux on four cores", must arrive at `linux4.html`, and types
`linux/tests/web4.txt` (`nproc`, the processors in `/proc/cpuinfo` and
in `/sys`, `par 40`, `poweroff -f`). Required: the run powers off; the
console from "Run /init" on equals the model's on the command line with
`+harts=4` and the same lines (the kernel's stamps, the first processes'
numbers and `par`'s times hidden, as `make linux-smp` hides them);
`nproc` answered 4; the bar was shown from under a tenth to over nine
tenths in at least twenty values and is gone at the prompt; the page's
count to the prompt is within a tenth of `LINUX4_BOOT`; the wait is
under 180 s; the page's foot says 4 cores; and the link back arrives at
the operating system's page, which boots and obeys `exit`.

The session ends with `poweroff -f`: with the plain `poweroff`, whether
the shell prints a prompt before or after init's "Sent SIGKILL" depends
on timing among the four harts, and the page is typed at other moments
than the command line (the consoles differed there in one run of two).

Deliberate faults, each built into a page of its own and put back
(2026-12-16). **The third passed the first time:** the test compared the
page's count with the figure in `scripts/web_build.py`, not with the one
inside the page; it now reads the page's own figure (and its words).

| fault | the test said |
|---|---|
| `web_start` does not hand `+harts=4` to the model (four-hart Linux on one hart) | "timed out before step 0" after the 30 minutes allowed (OpenSBI's `sbi_trap_error: hart0` on the console; the kernel never came to `/init`); "nproc did not answer 4 on the page" |
| the bar is never moved (`bootProgress` not called) | "the page did not see the first prompt"; "the page did not show the boot's progress from start to end: its bar went {'hidden': True, 'first': None, 'last': None, 'changes': 0}" |
| the page built with a stale figure for its bar (half) | first: passed. Now: "the page's bar counts against 69400000, not web_build.LINUX4_BOOT"; "the page's words do not give web_build.LINUX4_BOOT in millions" |
| the link's address wrong (`linux4.htm`) | "the link #b-linux4 did not lead to linux4.html" |

A change that is no fault passed, as it should: a typed byte's time left
at one hart's 2,340 steps (no key was lost at a quarter of the time).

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
- Linux on four cores in the page: the four harts take turns strictly, one
  step each, which is one interleaving of many; what the RTL's four cores
  do at once is `make linux-smp`'s business. The idle rest was tried by
  hand, not by the test, and the wait in the page's words (37 s) is held
  by the test only to under 180 s.
- The disk lives in the page's memory; it is the same disk on every load.
- Only Chromium has run it. It uses `DecompressionStream`, which current
  Firefox and Safari also have.
