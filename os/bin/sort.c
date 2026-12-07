/* sort - sort lines. -r: backwards; -n: by the number they start with;
 * -u: one of each. */
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

static int opt_r, opt_n, opt_u;

static int cmp(const void *a, const void *b) {
    const char *x = *(char *const *)a, *y = *(char *const *)b;
    int r = 0;
    if (opt_n) {
        long u = atol(x), v = atol(y);
        r = u < v ? -1 : u > v;
    }
    if (!r) r = strcmp(x, y);
    return opt_r ? -r : r;
}

int main(int argc, char **argv) {
    static char line[1024];
    char **lines = 0;
    size_t n = 0, cap = 0;
    int i = 1;
    for (; i < argc && argv[i][0] == '-' && argv[i][1]; i++)
        for (const char *o = argv[i] + 1; *o; o++) {
            if (*o == 'r') opt_r = 1;
            else if (*o == 'n') opt_n = 1;
            else if (*o == 'u') opt_u = 1;
            else { fprintf(stderr, "usage: sort [-rnu] [FILE...]\n"); return 2; }
        }
    for (int first = i; i < argc || i == first; i++) {
        FILE *f = i < argc ? fopen(argv[i], "r") : stdin;
        if (!f) { fprintf(stderr, "sort: %s: cannot open\n", argv[i]); return 1; }
        while (fgets(line, sizeof line, f)) {
            size_t len = strlen(line);
            if (len && line[len - 1] == '\n') line[len - 1] = 0;
            if (n == cap) lines = realloc(lines, sizeof(char *) * (cap = cap ? cap * 2 : 64));
            if (!lines || !(lines[n++] = strdup(line))) { fprintf(stderr, "sort: out of memory\n"); return 1; }
        }
        if (f != stdin) fclose(f);
        if (i >= argc) break;
    }
    qsort(lines, n, sizeof(char *), cmp);
    for (size_t k = 0; k < n; k++)
        if (!opt_u || k == 0 || strcmp(lines[k], lines[k - 1]) != 0) puts(lines[k]);
    return 0;
}
