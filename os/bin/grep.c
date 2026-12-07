/* grep - print the lines that match a pattern.
 *
 *   grep [-n] [-v] [-i] [-c] PATTERN [FILE...]
 *
 * The pattern: c any character but these; . any one character; [abc]
 * [a-z] [^...] a set; ^ the start of the line; $ its end; x* any number of
 * the preceding; \x the character x. The matcher is the one from Kernighan
 * and Pike's "The Practice of Programming", with sets added.
 */
#include <ctype.h>
#include <stdio.h>
#include <string.h>

static int opt_n, opt_v, opt_i, opt_c;

static int same(int a, int b) {
    return opt_i ? tolower(a) == tolower(b) : a == b;
}

/* The length of the pattern element at re: 1, 2 for \x, or a whole set. */
static int elem_len(const char *re) {
    if (re[0] == '\\' && re[1]) return 2;
    if (re[0] == '[') {
        int i = 1;
        if (re[i] == '^') i++;
        if (re[i] == ']') i++;
        while (re[i] && re[i] != ']') i++;
        if (re[i]) return i + 1;
    }
    return 1;
}

static int elem_match(const char *re, int len, int c) {
    if (c == 0) return 0;
    if (len == 2 && re[0] == '\\') return same(re[1], c);
    if (len > 1) {
        int i = 1, neg = 0, hit = 0;
        if (re[i] == '^') { neg = 1; i++; }
        for (int first = i; i < len - 1; i++) {
            if (i + 2 < len - 1 && re[i + 1] == '-' && i >= first) {
                if ((c >= re[i] && c <= re[i + 2]) ||
                    (opt_i && ((tolower(c) >= re[i] && tolower(c) <= re[i + 2]) ||
                               (toupper(c) >= re[i] && toupper(c) <= re[i + 2]))))
                    hit = 1;
                i += 2;
            } else if (same(re[i], c)) {
                hit = 1;
            }
        }
        return hit != neg;
    }
    return re[0] == '.' || same(re[0], c);
}

static int match_here(const char *re, const char *text) {
    if (re[0] == 0) return 1;
    if (re[0] == '$' && re[1] == 0) return *text == 0;
    int len = elem_len(re);
    if (re[len] == '*') {
        do {
            if (match_here(re + len + 1, text)) return 1;
        } while (elem_match(re, len, *text++));
        return 0;
    }
    return elem_match(re, len, *text) && match_here(re + len, text + 1);
}

static int match(const char *re, const char *text) {
    if (re[0] == '^') return match_here(re + 1, text);
    do {
        if (match_here(re, text)) return 1;
    } while (*text++);
    return 0;
}

static int grep(const char *re, FILE *f, const char *name) {
    static char line[1024];
    long lineno = 0, hits = 0;
    while (fgets(line, sizeof line, f)) {
        size_t n = strlen(line);
        int nl = n && line[n - 1] == '\n';
        if (nl) line[n - 1] = 0;
        lineno++;
        if (match(re, line) == opt_v) continue;
        hits++;
        if (opt_c) continue;
        if (name) printf("%s:", name);
        if (opt_n) printf("%ld:", lineno);
        printf("%s\n", line);
    }
    if (opt_c) {
        if (name) printf("%s:", name);
        printf("%ld\n", hits);
    }
    return hits > 0;
}

int main(int argc, char **argv) {
    int i = 1, found = 0, bad = 0;
    for (; i < argc && argv[i][0] == '-' && argv[i][1]; i++)
        for (const char *o = argv[i] + 1; *o; o++) {
            if (*o == 'n') opt_n = 1;
            else if (*o == 'v') opt_v = 1;
            else if (*o == 'i') opt_i = 1;
            else if (*o == 'c') opt_c = 1;
            else { i = argc; break; }
        }
    if (i >= argc) { fprintf(stderr, "usage: grep [-nvic] PATTERN [FILE...]\n"); return 2; }
    const char *re = argv[i++];
    if (i == argc) return !grep(re, stdin, 0);
    for (int first = i; i < argc; i++) {
        FILE *f = fopen(argv[i], "r");
        if (!f) { fprintf(stderr, "grep: %s: cannot open\n", argv[i]); bad = 1; continue; }
        found |= grep(re, f, argc - first > 1 ? argv[i] : 0);
        fclose(f);
    }
    return bad ? 2 : !found;
}
