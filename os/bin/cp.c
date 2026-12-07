/* cp - copy a file to a new name, or files into a directory. */
#include <stdio.h>
#include <string.h>
#include <unistd.h>

static const char *base(const char *p) {
    const char *s = strrchr(p, '/');
    return s ? s + 1 : p;
}

static int copy(const char *from, const char *to) {
    static char buf[4096];
    struct stat a, b;
    if (stat(from, &a) < 0 || a.type != T_FILE) { fprintf(stderr, "cp: %s: not a file\n", from); return 1; }
    if (stat(to, &b) == 0 && b.inum == a.inum) { fprintf(stderr, "cp: %s and %s are the same file\n", from, to); return 1; }
    int in = open(from, O_RDONLY), out = open(to, O_WRONLY | O_CREAT | O_TRUNC), n, r = 0;
    if (in < 0 || out < 0) {
        fprintf(stderr, "cp: cannot open %s\n", in < 0 ? from : to);
        r = 1;
    } else {
        while ((n = read(in, buf, sizeof buf)) > 0)
            if (write(out, buf, (size_t)n) != n) { fprintf(stderr, "cp: %s: write failed (disk full?)\n", to); r = 1; break; }
    }
    if (in >= 0) close(in);
    if (out >= 0) close(out);
    return r;
}

int main(int argc, char **argv) {
    struct stat st;
    if (argc < 3) { fprintf(stderr, "usage: cp FROM TO, or cp FILE... DIRECTORY\n"); return 2; }
    const char *last = argv[argc - 1];
    if (stat(last, &st) == 0 && st.type == T_DIR) {
        int r = 0;
        for (int i = 1; i < argc - 1; i++) {
            char to[160];
            snprintf(to, sizeof to, "%s/%s", last, base(argv[i]));
            r |= copy(argv[i], to);
        }
        return r;
    }
    if (argc != 3) { fprintf(stderr, "cp: %s is not a directory\n", last); return 2; }
    return copy(argv[1], argv[2]);
}
