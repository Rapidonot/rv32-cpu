/* cmp - are two files the same? Says where they first differ. */
#include <stdio.h>

int main(int argc, char **argv) {
    if (argc != 3) { fprintf(stderr, "usage: cmp FILE1 FILE2\n"); return 2; }
    FILE *a = fopen(argv[1], "r"), *b = fopen(argv[2], "r");
    if (!a || !b) { fprintf(stderr, "cmp: cannot open %s\n", a ? argv[2] : argv[1]); return 2; }
    long at = 1, line = 1;
    for (;; at++) {
        int x = fgetc(a), y = fgetc(b);
        if (x == EOF && y == EOF) return 0;
        if (x != y) {
            if (x == EOF || y == EOF) printf("cmp: %s is shorter\n", x == EOF ? argv[1] : argv[2]);
            else printf("%s %s differ: byte %ld, line %ld\n", argv[1], argv[2], at, line);
            return 1;
        }
        if (x == '\n') line++;
    }
}
