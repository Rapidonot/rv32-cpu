/* hexdump - a file's bytes, sixteen to a line, in hex and as characters. */
#include <ctype.h>
#include <stdio.h>

int main(int argc, char **argv) {
    FILE *f = argc > 1 ? fopen(argv[1], "r") : stdin;
    unsigned char b[16];
    unsigned long at = 0;
    size_t n;
    if (!f) { fprintf(stderr, "hexdump: %s: cannot open\n", argv[1]); return 1; }
    while ((n = fread(b, 1, 16, f)) > 0) {
        printf("%08lx ", at);
        for (size_t i = 0; i < 16; i++) {
            if (i < n) printf(" %02x", b[i]);
            else printf("   ");
        }
        printf("  |");
        for (size_t i = 0; i < n; i++) putchar(isprint(b[i]) ? b[i] : '.');
        printf("|\n");
        at += n;
    }
    return 0;
}
