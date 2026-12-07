/* mv - give a file another name, or move files into a directory. Files
 * only: the filesystem cannot give a directory a second name. */
#include <stdio.h>
#include <string.h>
#include <unistd.h>

static const char *base(const char *p) {
    const char *s = strrchr(p, '/');
    return s ? s + 1 : p;
}

static int move(const char *from, const char *to) {
    struct stat st;
    if (stat(from, &st) < 0) { fprintf(stderr, "mv: %s: no such file\n", from); return 1; }
    if (st.type != T_FILE) { fprintf(stderr, "mv: %s: only files can be moved\n", from); return 1; }
    if (rename(from, to) < 0) { fprintf(stderr, "mv: cannot move %s to %s\n", from, to); return 1; }
    return 0;
}

int main(int argc, char **argv) {
    struct stat st;
    if (argc < 3) { fprintf(stderr, "usage: mv FROM TO, or mv FILE... DIRECTORY\n"); return 2; }
    const char *last = argv[argc - 1];
    if (stat(last, &st) == 0 && st.type == T_DIR) {
        int r = 0;
        for (int i = 1; i < argc - 1; i++) {
            char to[160];
            snprintf(to, sizeof to, "%s/%s", last, base(argv[i]));
            r |= move(argv[i], to);
        }
        return r;
    }
    if (argc != 3) { fprintf(stderr, "mv: %s is not a directory\n", last); return 2; }
    return move(argv[1], argv[2]);
}
