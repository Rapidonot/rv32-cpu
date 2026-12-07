/* helper.c - the program the kernel tests exec (ktest.c).
 *   helper echo <words>   print the words on one line
 *   helper exit <n>       exit with status n
 *   helper argc ...       exit with the number of arguments
 *   helper spin           loop for ever
 *   helper fds            exit with the number of open file descriptors
 *   helper env            print the environment, a string to a line; exit with their number */
#include "ulib.h"

int main(int argc, char **argv, char **envp) {
    if (argv[argc] != 0) return 99;
    if (argc == 2 && strcmp(argv[1], "env") == 0) {
        int n = 0;
        if (envp != argv + argc + 1) return 95;        /* where the kernel says it puts it */
        for (; envp[n]; n++) printf("%s\n", envp[n]);
        return n;
    }
    if (argc >= 2 && strcmp(argv[1], "echo") == 0) {
        for (int i = 2; i < argc; i++) printf(i + 1 < argc ? "%s " : "%s\n", argv[i]);
        return 0;
    }
    if (argc == 3 && strcmp(argv[1], "exit") == 0) return atoi(argv[2]);
    if (argc >= 2 && strcmp(argv[1], "argc") == 0) return argc;
    if (argc == 2 && strcmp(argv[1], "spin") == 0) for (;;) { }
    if (argc == 2 && strcmp(argv[1], "fds") == 0) {
        int n = 0;
        for (int fd = 0; fd < 32; fd++)
            if (write(fd, "", 0) == 0 || read(fd, "", 0) == 0) n++;
        return n;
    }
    return 98;
}
