/* echo - print the arguments. -n: no newline at the end. */
#include <stdio.h>
#include <string.h>

int main(int argc, char **argv) {
    int i = 1, nl = 1;
    if (argc > 1 && strcmp(argv[1], "-n") == 0) { nl = 0; i = 2; }
    for (; i < argc; i++) printf("%s%s", argv[i], i + 1 < argc ? " " : "");
    if (nl) putchar('\n');
    return 0;
}
