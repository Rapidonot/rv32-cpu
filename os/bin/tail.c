/* tail - the last lines of a file or of the standard input (10, or -n N). */
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

int main(int argc, char **argv) {
    long n = 10;
    int i = 1, c;
    if (argc > 2 && strcmp(argv[1], "-n") == 0) { n = atol(argv[2]); i = 3; }
    else if (argc > 1 && argv[1][0] == '-' && argv[1][1] >= '0' && argv[1][1] <= '9') { n = atol(argv[1] + 1); i = 2; }
    FILE *f = i < argc ? fopen(argv[i], "r") : stdin;
    if (!f) { fprintf(stderr, "tail: %s: cannot open\n", argv[i]); return 1; }
    /* All of it in memory, then count lines back from the end. */
    size_t len = 0, cap = 4096;
    char *buf = malloc(cap);
    while (buf && (c = fgetc(f)) != EOF) {
        if (len == cap) buf = realloc(buf, cap *= 2);
        if (buf) buf[len++] = (char)c;
    }
    if (!buf) { fprintf(stderr, "tail: out of memory\n"); return 1; }
    size_t start = len;
    if (n <= 0) start = len;
    else {
        if (start && buf[start - 1] == '\n') start--;
        while (start > 0) {
            if (buf[start - 1] == '\n' && --n == 0) break;
            start--;
        }
    }
    fwrite(buf + start, 1, len - start, stdout);
    return 0;
}
