# rcc, this project's C compiler (roadmap X2)

`cc/` holds a C compiler written for this project. It reads one C file and
writes RV32IM assembly (ilp32: `int`, `long` and pointers are 32 bits,
plain `char` is unsigned, as gcc has it on RISC-V) for the GNU assembler of
the RISC-V toolchain, which assembles and links it. It is written in C99
without any library beyond stdio, stdlib and string, so it compiles itself.

    make build/cc/rcc                                 # the compiler, for the host
    build/cc/rcc -I cc/include -o prog.s prog.c       # C to assembly

About 3,500 lines in four files:

| file | what |
|---|---|
| `cc/lex.c` | tokens, and the preprocessor: `#include`, `#define` with and without parameters, `#` and `##`, variadic macros, `#if`/`#ifdef`/`#elif`/`#else`/`#endif` with `defined` and full integer expressions, `#undef`, `#error`, `__FILE__`, `__LINE__`. A macro is not expanded inside its own expansion (each token carries the set of macros it came from) |
| `cc/parse.c` | a recursive-descent parser building a typed syntax tree. Every implicit conversion of C (integer promotion, the usual arithmetic conversions, conversion on assignment, return and argument passing) is made an explicit cast node here, and pointer arithmetic is scaled here, so the code generator never decides a conversion |
| `cc/gen.c` | the code generator: a stack machine whose top is `a0`; nothing is kept in registers between statements. Slow code, simple to check |
| `cc/main.c` | the command line: `-I`, `-D`, `-o` |

`cc/include/` has the headers a freestanding program needs (`stdarg.h`,
`stddef.h`, `stdint.h`, `stdbool.h`, `limits.h`).

## What it accepts

C99 without floating point and without 64-bit integers: all integer
types up to 32 bits, signed and unsigned, `_Bool`, enums, pointers, arrays
of any dimension, structs and unions (nested, anonymous members, flexible
array members), typedef, function pointers, variadic functions (defined
and called), `static` locals, initializers with designators and brace
elision, compound literals, `goto`, `switch`, string concatenation, GNU
statement expressions and `__attribute__((aligned(n)))` on globals (other
attributes are read and ignored, except `packed`, which is refused because
it would change layouts silently).

Refused with a message naming the file and line:

- `float` and `double`, except in prototypes, so that headers declaring
  such functions can be included; any use of one is refused;
- `long long` (and so `int64_t`);
- passing or returning a struct by value;
- bit-fields; `packed`; inline assembly.

What it does not do: optimise. Every expression goes through the stack.
On the test programs rcc's code runs from 1.1 times (`preproc.c`, mostly
in the library's printf) to 12.6 times (`arith.c`) as many instructions
as gcc `-O2`'s; `scripts/cc_test.py` prints both counts.

## How it is tested (`make cc-test`, in `make check`)

1. **Against gcc, on the reference model** (`scripts/cc_test.py`). Every
   program in `tests/cc/*.c` is compiled by rcc and by gcc `-O2`, each
   linked with the same `sw/common` (gcc's), and both are run on the
   reference model as the SoC. Both must reach `exit()` and print exactly
   the same. The programs print what they compute: `arith.c` hashes the
   result of every operator in `int` and `unsigned` over 256 pairs of edge
   values, and of every conversion; `pointers.c`, `structs.c`,
   `control.c`, `funcs.c` (recursion, 12 arguments, narrow argument and
   return types, function pointer tables, variadic functions, static
   locals), `init.c` (initializers of locals on a stack first filled with
   junk) and `preproc.c` the rest. `tests/cc/errors/*.c` are 12 programs
   rcc must refuse, each with its message.
2. **The operating system's userland** (`scripts/os_session.py --rcc`).
   27 of the 30 programs of `os/bin` (the shell, 1,335 lines; the editor;
   every tool) are compiled by rcc and linked with the OS's C library
   (gcc's), and the OS's seven shell sessions must give exactly their
   stored output, as they do with gcc's programs. Left to gcc:
   `libtest` (floating point), `gputest` and `lamps` (64-bit integers,
   through `gpu/driver/gpu_cmd.h`).
3. **rcc compiles itself** (`scripts/cc_self_test.py`). rcc compiles its
   own source against the OS's C library headers; the result is linked as
   `/bin/rcc`, the OS is booted on the reference model with it and the
   test programs on its disk, and at the shell `/bin/rcc` compiles each
   test program. The console must show exactly the assembly the host's rcc
   writes for it (about 10,000 lines; 102 million instructions).

**Proven able to fail** (`make cc-mutants`, not in the gate, under a
minute): 38 deliberate bugs in `tests/cc_mutants.txt` (in the code
generator, the parser's types and conversions, the lexer and the
preprocessor), each put into a copy of `cc/`, must make `cc_test.py`
fail: 38 of 38 are caught. Two of the first list had seemed caught only
because parallel runs shared a build directory (fixed: `cc_test.py --out`);
two were equivalent to the unchanged compiler (a struct copy and a zero
fill whose byte loop made up for the word loop) and were replaced by bugs
that are not; two survived until tests were added (adjacent string
literals; a struct whose size is not a multiple of 4). The OS sessions,
given four of these bugs, failed with two (the tools seldom compare
negative numbers or copy odd-sized structs); the self-compilation test
failed with all four tried.

## Left to do

- `long long` (`gputest`, `lamps`), floating point (`libtest`), structs
  by value.
- Optimisation: keeping values in registers would be the first step.
- A test of rcc's programs on the RTL (everything above runs on the
  reference model, which the RTL is checked against elsewhere).
