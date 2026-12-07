/* ls - list directories. -l: type, links, size; -a: names with a dot too. */
#include <dirent.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

static int opt_l, opt_a;

static void show(const char *name, const struct stat *st) {
    if (opt_l) printf("%c %2u %8u %s\n", st->type == T_DIR ? 'd' : st->type == T_DEV ? 'c' : '-',
                      (unsigned)st->nlink, (unsigned)st->size, name);
    else printf("%s\n", name);
}

static int by_name(const void *a, const void *b) {
    return strcmp(*(char *const *)a, *(char *const *)b);
}

static int list(const char *path, int header) {
    struct stat st;
    if (stat(path, &st) < 0) { fprintf(stderr, "ls: %s: no such file or directory\n", path); return 1; }
    if (st.type != T_DIR) { show(path, &st); return 0; }
    DIR *d = opendir(path);
    if (!d) { fprintf(stderr, "ls: %s: cannot open\n", path); return 1; }
    char **names = 0;
    int n = 0;
    for (struct direntry *e; (e = readdir(d)) != 0; ) {
        if (e->d_name[0] == '.' && !opt_a) continue;
        names = realloc(names, sizeof(char *) * (size_t)(n + 1));
        names[n++] = strdup(e->d_name);
    }
    closedir(d);
    qsort(names, (size_t)n, sizeof(char *), by_name);
    if (header) printf("%s:\n", path);
    for (int i = 0; i < n; i++) {
        char full[160];
        snprintf(full, sizeof full, "%s/%s", path, names[i]);
        if (opt_l && stat(full, &st) < 0) continue;
        show(names[i], &st);
        free(names[i]);
    }
    free(names);
    return 0;
}

int main(int argc, char **argv) {
    int i = 1, r = 0;
    for (; i < argc && argv[i][0] == '-' && argv[i][1]; i++)
        for (const char *o = argv[i] + 1; *o; o++) {
            if (*o == 'l') opt_l = 1;
            else if (*o == 'a') opt_a = 1;
            else { fprintf(stderr, "usage: ls [-la] [FILE...]\n"); return 2; }
        }
    if (i == argc) return list(".", 0);
    for (int first = i; i < argc; i++) {
        if (argc - first > 1 && i > first) putchar('\n');
        r |= list(argv[i], argc - first > 1);
    }
    return r;
}
