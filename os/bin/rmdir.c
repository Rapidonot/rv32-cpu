/* rmdir - remove empty directories. */
#include <stdio.h>
#include <unistd.h>

int main(int argc, char **argv) {
    int r = 0;
    if (argc < 2) { fprintf(stderr, "usage: rmdir DIRECTORY...\n"); return 2; }
    for (int i = 1; i < argc; i++) {
        struct stat st;
        if (stat(argv[i], &st) < 0 || st.type != T_DIR) { fprintf(stderr, "rmdir: %s: not a directory\n", argv[i]); r = 1; }
        else if (rmdir(argv[i]) < 0) { fprintf(stderr, "rmdir: %s: not empty, or in use\n", argv[i]); r = 1; }
    }
    return r;
}
