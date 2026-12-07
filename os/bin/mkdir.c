/* mkdir - make directories. -p: the ones above too, and no complaint if
 * it is there already. */
#include <stdio.h>
#include <string.h>
#include <unistd.h>

int main(int argc, char **argv) {
    int i = 1, p = 0, r = 0;
    if (argc > 1 && strcmp(argv[1], "-p") == 0) { p = 1; i = 2; }
    if (i == argc) { fprintf(stderr, "usage: mkdir [-p] DIRECTORY...\n"); return 2; }
    for (; i < argc; i++) {
        struct stat st;
        if (p) {
            char path[160];
            snprintf(path, sizeof path, "%s", argv[i]);
            for (char *s = path + 1; *s; s++)
                if (*s == '/') { *s = 0; mkdir(path); *s = '/'; }
            mkdir(path);
            if (stat(path, &st) == 0 && st.type == T_DIR) continue;
        } else if (mkdir(argv[i]) == 0) {
            continue;
        }
        fprintf(stderr, "mkdir: cannot make %s\n", argv[i]);
        r = 1;
    }
    return r;
}
