# rcc, this project's C compiler (roadmap X2)

`cc/` holds a C compiler written for this project. It reads one C file and
writes RV32IM assembly (ilp32: `int`, `long` and pointers are 32 bits,
plain `char` is unsigned, as gcc has it on RISC-V) for the GNU assembler of
the RISC-V toolchain, which assembles and links it. It is written in C99
without any library beyond stdio, stdlib and string, so it compiles itself.

    make build/cc/rcc                                 # the compiler, for the host
    build/cc/rcc -I cc/include -o prog.s prog.c       # C to assembly

About 3,700 lines in four files, and 330 lines of headers:

| file | what |
|---|---|
| `cc/lex.c` | tokens, and the preprocessor: `#include`, `#define` with and without parameters, `#` and `##`, variadic macros, `#if`/`#ifdef`/`#elif`/`#else`/`#endif` with `defined` and full integer expressions, `#undef`, `#error`, `__FILE__`, `__LINE__`. A macro is not expanded inside its own expansion (each token carries the set of macros it came from) |
| `cc/parse.c` | a recursive-descent parser building a typed syntax tree. Every implicit conversion of C (integer promotion, the usual arithmetic conversions, conversion on assignment, return and argument passing) is made an explicit cast node here, and pointer arithmetic is scaled here, so the code generator never decides a conversion |
| `cc/gen.c` | the code generator: a stack machine whose top is `a0`; nothing is kept in registers between statements. Slow code, simple to check |
| `cc/opt.c` | the optimiser: a peephole pass over each function's assembly with a liveness analysis, then locals in registers (below, "Optimisation") |
| `cc/main.c` | the command line: `-I`, `-D`, `-o`, `-O0` |

`cc/include/` has the headers a freestanding program needs (`stdarg.h`,
`stddef.h`, `stdint.h`, `stdbool.h`, `limits.h`).

## What it accepts

C99: every integer type, signed and unsigned, including `long long`
(64-bit values travel in `a0:a1`; multiply, divide and 64-bit shifts call
libgcc's `__muldi3` and its siblings); `float` and `double`, as gcc does
them for this ABI (ilp32, no floating-point unit): the values travel in
integer registers and every operation and conversion is a call to
libgcc's soft-float routines (`__adddf3`, `__ltsf2`, `__fixunsdfsi`, ...),
constants are folded at compile time in IEEE arithmetic, and `math.h`'s
builtins (`__builtin_huge_val`, `__builtin_nan`, `__builtin_isnan`,
`__builtin_isinf`, `__builtin_isfinite`) are understood; `_Bool`, enums,
pointers, arrays
of any dimension, structs and unions (nested, anonymous members, flexible
array members), typedef, function pointers, variadic functions (defined
and called), `static` locals, initializers with designators and brace
elision, compound literals, `goto`, `switch`, `setjmp` (see below),
string concatenation, GNU
statement expressions, the empty `asm("" : ...)` statement that GNU C
uses as a compiler barrier (it emits nothing, its operands are evaluated;
any other inline assembly is refused; `tests/cc/barrier.c`), `typeof` (also `__typeof__`, `__typeof`; of an
expression, which is not evaluated, or of a type name;
`tests/cc/typeof.c`) and `__attribute__((aligned(n)))` on globals (other
attributes are read and ignored, except `packed`, which is refused because
it would change layouts silently).

Refused with a message naming the file and line:

- `long double`;
- passing or returning a struct by value;
- bit-fields; `packed`; inline assembly.

Arguments follow the ilp32 calling convention whole (`layout()` in
`cc/gen.c`): a 64-bit value takes two registers, or `a7` and the stack;
through `...` it starts at an even register; on the stack it is 8-byte
aligned. This is tested against gcc's code, both ways.

`setjmp` returns a second time after other code has reused the stack
below the frame, where this stack machine may have values pending (as in
`int r = setjmp(env)`, where the address of `r` is pushed before the
call). Around a call of a function named `setjmp`, rcc copies what is
pending into a save area in the frame and back after the call returns.

A floating constant with an `f` suffix is read as a double and rounded to
float, which for a few decimal constants differs in the last bit from
rounding the decimal once (gcc does the latter).

## Optimisation (`cc/opt.c`, roadmap X2b)

gen.c still writes a stack machine's code; `cc/opt.c` rewrites it, one
function at a time, before it is written out. It reads the function's
lines into instructions it understands (anything else is taken to read
and write every register), works out which registers are live after
each instruction (a backward data-flow over the function's jumps and
branches; a call reads a0..a7 and writes every caller-saved register; a
return reads a0, and a1 only for an 8-byte result), and applies rules
until none applies, each inside a straight run of code:

| rule | what |
|---|---|
| pushpop | a push of a0 and its pop, with only code between that neither touches sp nor jumps nor calls, become register moves (into the pop's register when the code between does not use it, else into a temporary it does not use and that is dead after) |
| copy, coalesce | after `mv R, X` later reads of R read X; `op X, ...; mv R, X` with X dead becomes `op R, ...` |
| dead | an instruction whose result is not live is deleted (never a load: it may read a device) |
| addr, offset | `addi X, B, K` folds into the offset of loads and stores through X |
| imm, fold, canon | `li X, K` then an operation reading X becomes its immediate form (`add` → `addi`, `mul` by 2ⁿ → `slli`, ...), or a constant when both operands are; `add X, Y, zero` becomes `mv` |
| forward | a load of a word at K(fp) after a store or load of it there, with no store or call between, becomes a move |
| branch, far, thread, bool | `slt a0, X, Y; bnez a0, L` becomes `blt X, Y, L` (and the like for every comparison); `bCC ...; j L` over one line becomes `b!CC ..., L` when L is surely within a branch's reach (counted as 8 bytes a line); a branch to a branch on the same register and condition goes to that one's target (the `&&` and `||` of gen.c); `snez` of a value already 0 or 1 is a copy |
| jump | a jump to the next label, and code no jump reaches, are deleted |

Then **promote**: gen.c names the locals that may live in a register
(`opt_local`: 1, 2 or 4 bytes, not an aggregate, not on the caller's
stack; none in a function that calls `setjmp`). One qualifies if every
access to it is a whole access of its own size at its own offset from
fp and no `addi R, fp, ...` computes an address inside it (its address
is not taken, or every use of the address was folded into an access).
The most used get a register each, the accesses become moves (a store
into a `char` or `short` cuts and extends the value as memory would),
and the rules run again. A function that calls nothing first uses
temporaries it does not use otherwise; then s1..s11, saved and restored
in a save area gen.c reserves in every frame. A function that calls
nothing and then uses neither sp nor fp loses its frame altogether.

`rcc -O0` turns all this off and writes gen.c's code as before.

On the test programs rcc's code now runs from 1.02 times (`preproc.c`,
mostly in the library's printf) to 5.68 times (`longlong.c`: 64-bit locals stay in
memory, only locals of 1, 2 or 4 bytes get registers) as many instructions as gcc `-O2`'s, `arith.c` 3.91 times;
before the optimiser it was 1.1 to 12.6 times (`arith.c`).
`scripts/cc_test.py` prints both counts. On the benchmarks, below.

## How it is tested (`make cc-test`, in `make check`)

1. **Against gcc, on the reference model** (`scripts/cc_test.py`). Every
   program in `tests/cc/*.c` is compiled by rcc and by gcc `-O2`, each
   linked with the same `sw/common` (gcc's), and both are run on the
   reference model as the SoC. Both must reach `exit()` and print exactly
   the same. The programs print what they compute: `arith.c` hashes the
   result of every operator in `int` and `unsigned` over 256 pairs of edge
   values, and of every conversion; `longlong.c` the same for both 64-bit
   types, with arguments in odd registers and 8-byte struct members;
   `float.c` the same for `float` and `double` over zeros, infinities,
   NaN, subnormals and the extremes, with constants folded, `++`, and
   calls each way; `abi.c` and `float.c` are linked with a file that is
   always gcc's (`tests/cc/helpers/`), so their calls cross between the
   two compilers' code both ways (64-bit and floating arguments in
   registers, split, on the stack, through `...`); `setjmp.c` uses
   `setjmp` in every place rcc has values pending across it;
   `pointers.c`, `structs.c`,
   `control.c`, `funcs.c` (recursion, 12 arguments, narrow argument and
   return types, function pointer tables, variadic functions, static
   locals), `init.c` (initializers of locals on a stack first filled with
   junk), `preproc.c`, `typeof.c` and `barrier.c` (an empty `asm`) the
   rest. `tests/cc/errors/*.c` are 13 programs rcc must refuse, each with
   its message.
2. **The operating system's userland** (`scripts/os_session.py --rcc`,
   `scripts/os_gfx.py --rcc`). All 31 programs of `os/bin` (the shell,
   1,335 lines; the editor; the game; the GPU's test; `libtest`, which
   tests the C library function by function, doubles and `math.h`
   included; every tool) are compiled by rcc and linked with the OS's C
   library (gcc's), and the OS's seven shell sessions and six of its eight
   graphics sessions (857 pictures) must give exactly their stored output
   and pictures, as they do with gcc's programs. Not run
   with rcc's programs: the graphics sessions `boot` and `gpu`, which
   show the free memory, and that depends on the size of the programs'
   code. The session that plays the whole game drawing with the processor
   takes 1,090 million instructions with rcc's code; its limit is raised
   fourfold for these runs.
   `make cc-rtl` runs the seven shell sessions with rcc's programs on the
   RTL as well (the pipeline with supervisor mode, in Verilator): 249,204,593
   clock cycles with the optimiser (321,690,121 before it; gcc's programs
   225,129,840).
3. **rcc compiles itself** (`scripts/cc_self_test.py`). rcc compiles its
   own source against the OS's C library headers; the result is linked as
   `/bin/rcc`, the OS is booted on the reference model with it and the
   test programs on its disk, and at the shell `/bin/rcc` compiles each
   test program. The console must show exactly the assembly the host's rcc
   writes for it (about 17,000 lines). **And the bootstrap's fixed
   point:** `/bin/rcc`, inside the OS, compiles rcc's own source (with the
   OS's headers, from the disk) and must write exactly the assembly that
   `/bin/rcc` was itself assembled from: about 57,000 lines, equal. The
   whole session is 3,418 million instructions of its limit of 4,000
   (2026-12-11, with the optimiser; 1,217 million before it: rcc's
   optimiser triples the time rcc takes, which matters inside the OS on
   the reference model more than on the host) on a 64 MiB machine (rcc never
   frees memory, and compiling its `parse.c` needs about 8 MiB; on the
   16 MiB machine it ran out and died with a segmentation fault, because
   rcc did not check what `malloc` returns; it does now, and says "out of
   memory"). rcc's own
   source uses `long long` for constants, so this also runs 64-bit code
   compiled by rcc.

**Proven able to fail** (`make cc-mutants`, not in the gate, a few
minutes): 103 deliberate bugs in `tests/cc_mutants.txt` (in the code
generator, 32-bit, 64-bit and floating, the calling convention, `setjmp`, the parser's types and conversions, `typeof`
and the empty `asm`, the lexer and the preprocessor, and 34 in the
optimiser: its liveness, each rule, promotion of locals, frames dropped),
each put into a copy of `cc/`, must make `cc_test.py` fail: 103 of 103
are caught (run 2026-12-11, with the optimiser). Ten of the optimiser's
mutants survived at first. Five were caught once `tests/cc/optim.c`
gained a case for them (unsigned branches, a local read through a byte
pointer with no conversion after the load, constants folded through
`sltiu` and `~`, a frame dropped from a function using s registers,
which needs three levels of calls to show). One (a call taken to
clobber fewer registers) only made the analysis more cautious and was
replaced by a real bug (a call taken not to read its arguments). Four
guard against bugs no C program reaches through gen.c (a temporary live
across a push, a narrow store not cut, a narrow local loaded with the
other signedness, locals in temporaries in a function that calls):
each was replaced by a reachable bug next to it or dropped, and
`tests/cc_mutants.txt` notes where. One of the 64-bit ones
(`long long` with `unsigned int` done in `unsigned long long`) survived
until `longlong.c` mixed the two; five of the floating ones survived the
first `float.c` (a `++` and a `--` that cancelled a wrong constant, no
`float` through `...`, no conversion to unsigned above 2^31, no `f`
constant that is not exact, no folded float sum used as a double) and are
caught since it was extended. Two of the first list had seemed caught only
because parallel runs shared a build directory (fixed: `cc_test.py --out`);
two were equivalent to the unchanged compiler (a struct copy and a zero
fill whose byte loop made up for the word loop) and were replaced by bugs
that are not; two survived until tests were added (adjacent string
literals; a struct whose size is not a multiple of 4). The OS sessions,
given four of these bugs, failed with two (the tools seldom compare
negative numbers or copy odd-sized structs); the self-compilation test
failed with all four tried.

## Against gcc on the benchmarks (`make cc-bench`, not in the gate)

`scripts/cc_bench.py` builds each vendored benchmark that `make bench`
runs twice, as `scripts/run_soc.py` builds it: once with gcc `-O2` as
always, and once with the benchmark's own C files (the ones under
`third_party/`) compiled by rcc with the same include directories and
definitions. The library and start-up code (`sw/common`) and each
benchmark's port in `sw/` stay gcc's in both (the ports read the cycle
counter with inline assembly, which rcc does not have). Both builds run
on the pipeline's RTL in Verilator and must pass what `make bench`
requires: the benchmark's own check of its result and its expected
output. rcc's CoreMark prints "rcc" where gcc's prints its version and
flags (`sw/coremark/core_portme.h`); every other line, the CRCs
included, must be as in `expected.txt`. About ten minutes, nearly all of
it rcc's CoreMark.

Run of 2026-12-11 (backup run, Opus, tenth, with the optimiser,
`cc/opt.c`; pipeline core, memory answering in the next cycle, iterative
multiplier; cycles as `make bench` counts them, bytes are the whole
program). The column "before" is the run of 2026-12-10, without it:

| benchmark | gcc -O2 | rcc | rcc / gcc | before | size, gcc / rcc |
|---|---|---|---|---|---|
| CoreMark (100 iterations) | 39,356,743 | 108,666,994 | 2.76 | 9.67 | 11,216 / 16,648 |
| median | 4,729 | 9,349 | 1.98 | 15.16 | 5,232 / 7,216 |
| multiply | 23,818 | 35,619 | 1.50 | 9.95 | 3,204 / 5,160 |
| qsort | 138,644 | 277,457 | 2.00 | 12.37 | 18,660 / 21,020 |
| rsort | 171,162 | 323,774 | 1.89 | 16.57 | 19,224 / 21,384 |
| towers | 3,899 | 15,825 | 4.06 | 10.90 | 3,384 / 5,096 |
| vvadd | 2,422 | 4,234 | 1.75 | 11.80 | 5,520 / 7,496 |
| memcpy | 20,052 | 20,047 | 1.00 | 1.00 | 18,144 / 20,040 |
| spmv | 1,036,919 | 1,176,084 | 1.13 | 1.41 | 45,568 / 47,904 |

**Geometric mean over the nine: rcc's code takes 1.85 times gcc
-O2's cycles** (7.23 before the optimiser). Leave out `memcpy` and
`spmv`, whose time is mostly in code that stays gcc's (the library's
`memcpy`; libgcc's soft-float double arithmetic), and it is 2.16 times
(12.1 before). What is left: `towers` is calls of small list functions,
which gcc inlines and rcc does not; CoreMark keeps more locals than
there are registers in some functions, and its 64-bit and struct work
goes through memory. rsort fell from 4.71 to 1.89 times when unsigned
`% 256` became a mask instead of a division on the pipeline's iterative
divider.
Not built by rcc, with rcc's reason: **Dhrystone**
(pre-ANSI C: function definitions without a return type and with
old-style parameter lists, calls of undeclared functions, and its main
file reads the cycle counter with inline assembly). qsort needed GNU
`typeof` and rsort an empty `asm` statement, which rcc has had since this
comparison was first run. For the rvbench programs
rcc has a `stdatomic.h` (`cc/include`): their shared `util.h` includes
it for a barrier between harts that these programs never use;
fetch-and-add there is a plain load and store, atomic only on one hart.

**That the comparison can fail**: with rcc's injected bug
`postinc_new_value` (`x++` gives the new value) the run fails, caught by
CoreMark's own check ("list crc 0x8a8e - should be 0xe714"; the other
benchmarks use `x++` only as a statement); with `shr_always_arith` (`>>` of an
unsigned value shifts in the sign) every figure came out the same: these
benchmarks never shift an unsigned value with its top bit set, which is
what `make cc-test`'s `arith.c` is for.

## Inside the system: `as` (ROADMAP W3, part 2)

rcc writes assembly and, on the host, the GNU assembler and linker make
the program. Inside the operating system there was neither, so rcc there
could compile but nothing it compiled could run. `os/bin/as.c` (611
lines, in `/bin` of every disk) takes their place **for rcc's output and
nothing else**:

    rcc -I/include -o fib.s fib.c
    as -l /lib/libc.elf /lib/libc.sym -o fib fib.s
    ./fib

- **What it assembles:** the 51 instructions of its table and 16
  more forms (`li`, `la`, `call`, `j`, `jal`, `jalr`, `jr`, `ret`, `nop`,
  `mv`, `not`, `neg`, `seqz`, `snez`, `sltz`, `sgtz`), the directives `.text .section .bss .balign .byte .word
  .zero` (`.globl .type .size .option` are accepted and say nothing it
  needs), labels alone on a line, the numeric labels `1:` with `1f` and
  `1b`, operands that are a number, a name, or a name plus or minus a
  number. RV32IM only: no compressed instructions, no relocation
  operators (`%hi`), one input file. Two passes; a branch to a place more
  than 4 KiB away becomes the opposite branch over a jump, and the first
  pass is repeated until no branch changes.
- **How it links:** it does not read object files. The C library is one
  file made on the host beforehand (`scripts/os_cc.py`: crt0, libc and the
  46 routines of libgcc that rcc's code can call, linked by the GNU linker
  with `main` defined as the fixed address 0x400000; 66,864 bytes), and
  its 232 names are a list of "address name". `as -l` copies that file's
  segments in front of the program's own (code at 0x400000 beginning with
  a jump to the program's `main`, constants on the next page, data after
  them), takes the library's entry point, and looks the names the program
  does not define up in the list. The kernel loads any number of
  segments, so nothing in it changed.
- **What is not there:** several source files in one program (no object
  files), anything the GNU assembler accepts that rcc does not write,
  and rcc's own limits (above). `/bin/rcc` and the library are not on the
  standard disk of the tests' sessions: `scripts/os_cc.py` puts them on
  the disks that need them (the web page's, and this test's).

**Tested** (`scripts/as_test.py`; both gates):

1. **On the host, against the GNU assembler and linker** (`make
   as-test`, 3 seconds). rcc's assembly for every C file of `cc/`,
   `tests/cc` and `os/bin` (52 files, the compiler and this assembler
   among them) and `tests/as/directed.s` go through `as.c` (compiled for
   the host) and through the GNU assembler and linker placing the
   sections the same way: the code, the constants and the data must be
   the same bytes and the zeroed data must end at the same address. **53
   of 53, 497,215 bytes compared.** `directed.s` is written by hand for
   what rcc's assembly of this repository does not show (below), and the
   test refuses it if it does not use every instruction, directive and
   section name `as.c` knows.
2. **Inside the system, on the reference model** (`make as-os-test`,
   five minutes, in `make check-long`'s `cc-test`; 64 MiB of RAM because
   rcc never frees): `/bin/rcc` and `/bin/as` build a ten-line program,
   and `libtest`, `wc`, `sort`, `grep`, `echo`, the shell and the
   assembler from `os/bin`'s sources. The small program must print its
   ten lines and end with status 0; each of the others must print what
   the program of that name in `/bin` (gcc's and the GNU linker's) prints
   on the same input; and the assembler built this way must write the
   same file as `/bin/as` does. `make check` runs a short form in the 4
   MiB of the web page's system (the small program, `wc` and `echo`; half
   a minute, 82,187,054 instructions).

**That it can fail** (`make as-mutants`, `tests/as_mutants.txt`, four
minutes, not in a gate; the gates check that each still applies): 28
deliberate bugs in `as.c`, each required to fail the host's half, or, for
the five in the linking with the library, which that half cannot see, the
short half inside the system. **28 of 28 caught (2026-12-16).** The
first run of the list found seven that the test as it then was let
through, and the test was extended for each:

| survived | why | now caught by |
|---|---|---|
| `bgt`, `ble`, `bgtu`, `bleu` with operands not swapped; `blez`, `bgtz` wrong | rcc never writes these six (nor `bltz`, `bgez`, `sltz`, `sgtz`, `jal`, `jr`, `nop`, `mulh`, `mulhsu`) | `directed.s`: every instruction `as.c` knows |
| the long branch not inverted; a branch 4 to 8 KiB away left short | no function in the 52 files has a branch out of reach | `directed.s`: branches out of reach both ways, and one instruction either side of the edge backwards |
| `1b` taken as the first `1:` of the file | rcc's files never need the nearest of several | `directed.s`: one number defined several times |
| the program entered at its own start, not at the library's crt0 | it printed its ten lines and only then died; the status was not looked at | `./fib; echo ENDED $?` must show 0 with nothing between |

Writing `directed.s` also showed where `as.c` and the GNU assembler
rightly differ, which the file now avoids and says: a forward branch at
the very edge of its reach, which the GNU assembler leaves in the long
form (it starts from a guess and does not always come back), and the
filling of a section's end to its alignment.

## Left to do

- Structs passed and returned by value; `long double`.
- Optimisation, further: values kept in registers across statements
  other than locals (common subexpressions), inlining, a real register
  allocator in place of the stack machine; the self-compile test now
  takes about 3.4 of its 4 billion instructions, so the optimiser's own
  speed matters too.

