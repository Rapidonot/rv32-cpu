/* head - the first lines of files (10, or -n N). */
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

static void head(FILE *f, long n) {
    int c;
    while (n > 0 && (c = fgetc(f)) != EOF) {
        putchar(c);
        if (c == '\n') n--;
    }
}

int main(int argc, char **argv) {
    long n = 10;
    int i = 1, r = 0;
    if (argc > 2 && strcmp(argv[1], "-n") == 0) { n = atol(argv[2]); i = 3; }
    else if (argc > 1 && argv[1][0] == '-' && argv[1][1] >= '0' && argv[1][1] <= '9') { n = atol(argv[1] + 1); i = 2; }
    if (i == argc) { head(stdin, n); return 0; }
    for (int first = i; i < argc; i++) {
        FILE *f = fopen(argv[i], "r");
        if (!f) { fprintf(stderr, "head: %s: cannot open\n", argv[i]); r = 1; continue; }
        if (argc - first > 1) printf("%s==> %s <==\n", i > first ? "\n" : "", argv[i]);
        head(f, n);
        fclose(f);
    }
    return r;
}
