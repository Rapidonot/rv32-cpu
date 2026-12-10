/* main.c - rcc's command line.
 *
 *   rcc [-O0] [-I dir]... [-D name[=value]]... [-o out.s] file.c
 *
 * Writes RV32IM assembly (ilp32) for the GNU assembler; "-o -" or no -o
 * writes to standard output. -O0 turns the optimiser (opt.c) off.
 */
#include "rcc.h"

int main(int argc, char **argv) {
    char *input = 0, *output = 0;
    for (int i = 1; i < argc; i++) {
        char *a = argv[i];
        if (!strcmp(a, "-o") && i + 1 < argc) {
            output = argv[++i];
        } else if (!strncmp(a, "-I", 2)) {
            add_include_dir(a[2] ? a + 2 : argv[++i]);
        } else if (!strncmp(a, "-D", 2)) {
            char *d = a[2] ? a + 2 : argv[++i];
            char *eq = strchr(d, '=');
            if (eq) define_macro(strndup_(d, eq - d), eq + 1);
            else define_macro(d, "1");
        } else if (!strcmp(a, "-O0")) {
            opt_level = 0;
        } else if (!strcmp(a, "-O") || !strcmp(a, "-O1")) {
            opt_level = 1;
        } else if (a[0] == '-' && a[1]) {
            error("unknown option %s", a);
        } else {
            if (input) error("only one input file");
            input = a;
        }
    }
    if (!input) error("usage: rcc [-I dir] [-D name[=value]] [-o out.s] file.c");
    tokenize_file(input);
    Obj *prog = parse();
    FILE *out = stdout;
    if (output && strcmp(output, "-")) {
        out = fopen(output, "w");
        if (!out) error("cannot write %s", output);
    }
    codegen(prog, out);
    if (out != stdout) fclose(out);
    return 0;
}
