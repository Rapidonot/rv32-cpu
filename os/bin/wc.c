/* wc - count lines, words and bytes. -l -w -c choose which. */
#include <ctype.h>
#include <stdio.h>
#include <string.h>
#include <unistd.h>

static int opt_l, opt_w, opt_c;
static unsigned long tl, tw, tc;

static void show(unsigned long l, unsigned long w, unsigned long c, const char *name) {
    if (opt_l) printf("%7lu", l);
    if (opt_w) printf("%s%7lu", opt_l ? " " : "", w);
    if (opt_c) printf("%s%7lu", opt_l || opt_w ? " " : "", c);
    printf("%s%s\n", name[0] ? " " : "", name);
}

static int count(int fd, const char *name) {
    static char buf[4096];
    unsigned long l = 0, w = 0, c = 0;
    int n, in_word = 0;
    while ((n = read(fd, buf, sizeof buf)) > 0) {
        c += (unsigned long)n;
        for (int i = 0; i < n; i++) {
            if (buf[i] == '\n') l++;
            if (isspace((unsigned char)buf[i])) in_word = 0;
            else if (!in_word) { in_word = 1; w++; }
        }
    }
    show(l, w, c, name);
    tl += l; tw += w; tc += c;
    return n < 0;
}

int main(int argc, char **argv) {
    int i = 1, r = 0;
    for (; i < argc && argv[i][0] == '-' && argv[i][1]; i++)
        for (const char *o = argv[i] + 1; *o; o++) {
            if (*o == 'l') opt_l = 1;
            else if (*o == 'w') opt_w = 1;
            else if (*o == 'c') opt_c = 1;
            else { fprintf(stderr, "usage: wc [-lwc] [FILE...]\n"); return 2; }
        }
    if (!opt_l && !opt_w && !opt_c) opt_l = opt_w = opt_c = 1;
    if (i == argc) return count(0, "");
    int first = i;
    for (; i < argc; i++) {
        int fd = open(argv[i], O_RDONLY);
        if (fd < 0) { fprintf(stderr, "wc: %s: cannot open\n", argv[i]); r = 1; continue; }
        r |= count(fd, argv[i]);
        close(fd);
    }
    if (argc - first > 1) show(tl, tw, tc, "total");
    return r;
}
