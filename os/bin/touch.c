/* touch - make files that are not there (there are no times to update). */
#include <stdio.h>
#include <unistd.h>

int main(int argc, char **argv) {
    int r = 0;
    for (int i = 1; i < argc; i++) {
        int fd = open(argv[i], O_WRONLY | O_CREAT);
        if (fd < 0) { fprintf(stderr, "touch: cannot make %s\n", argv[i]); r = 1; }
        else close(fd);
    }
    return r;
}
