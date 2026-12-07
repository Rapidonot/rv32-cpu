/* tee - copy the standard input to the standard output and to files. */
#include <stdio.h>
#include <unistd.h>

int main(int argc, char **argv) {
    static char buf[1024];
    int fds[8], nf = 0, n;
    for (int i = 1; i < argc && nf < 8; i++) {
        int fd = open(argv[i], O_WRONLY | O_CREAT | O_TRUNC);
        if (fd < 0) fprintf(stderr, "tee: cannot open %s\n", argv[i]);
        else fds[nf++] = fd;
    }
    while ((n = read(0, buf, sizeof buf)) > 0) {
        write(1, buf, (size_t)n);
        for (int i = 0; i < nf; i++) write(fds[i], buf, (size_t)n);
    }
    return 0;
}
