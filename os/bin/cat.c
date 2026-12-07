/* cat - copy files, or the standard input, to the standard output. */
#include <stdio.h>
#include <string.h>
#include <unistd.h>

static int copy(int fd) {
    static char buf[4096];
    int n;
    while ((n = read(fd, buf, sizeof buf)) > 0)
        for (int done = 0, w; done < n; done += w)
            if ((w = write(1, buf + done, (size_t)(n - done))) <= 0) return 1;
    return n < 0;
}

int main(int argc, char **argv) {
    int r = 0;
    if (argc == 1) return copy(0);
    for (int i = 1; i < argc; i++) {
        int fd = strcmp(argv[i], "-") == 0 ? 0 : open(argv[i], O_RDONLY);
        struct stat st;
        if (fd < 0 || (fd && fstat(fd, &st) == 0 && st.type == T_DIR)) {
            fprintf(stderr, "cat: %s: %s\n", argv[i], fd < 0 ? "cannot open" : "is a directory");
            r = 1;
        } else if (copy(fd)) {
            r = 1;
        }
        if (fd > 0) close(fd);
    }
    return r;
}
