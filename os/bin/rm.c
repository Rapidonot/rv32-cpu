/* rm - remove files and empty directories. -r: directories with all that
 * is in them; -f: say nothing about what is not there. */
#include <dirent.h>
#include <stdio.h>
#include <string.h>
#include <unistd.h>

static int opt_r, opt_f;

static int rm(const char *path) {
    struct stat st;
    if (stat(path, &st) < 0) {
        if (!opt_f) fprintf(stderr, "rm: %s: no such file or directory\n", path);
        return !opt_f;
    }
    if (st.type == T_DIR && opt_r) {
        /* Removing entries while reading the directory is safe here: an
         * entry is only marked free, nothing moves. */
        DIR *d = opendir(path);
        int r = 0;
        for (struct direntry *e; d && (e = readdir(d)) != 0; ) {
            char full[160];
            if (!strcmp(e->d_name, ".") || !strcmp(e->d_name, "..")) continue;
            snprintf(full, sizeof full, "%s/%s", path, e->d_name);
            r |= rm(full);
        }
        if (d) closedir(d);
        if (r) return r;
    }
    if (unlink(path) < 0) {
        fprintf(stderr, "rm: cannot remove %s%s\n", path, st.type == T_DIR ? " (a directory that is not empty, or in use)" : "");
        return 1;
    }
    return 0;
}

int main(int argc, char **argv) {
    int i = 1, r = 0;
    for (; i < argc && argv[i][0] == '-' && argv[i][1]; i++)
        for (const char *o = argv[i] + 1; *o; o++) {
            if (*o == 'r') opt_r = 1;
            else if (*o == 'f') opt_f = 1;
            else { fprintf(stderr, "usage: rm [-rf] FILE...\n"); return 2; }
        }
    if (i == argc && !opt_f) { fprintf(stderr, "usage: rm [-rf] FILE...\n"); return 2; }
    for (; i < argc; i++) r |= rm(argv[i]);
    return r;
}
