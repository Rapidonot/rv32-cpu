/* env - the environment, one NAME=value to a line. */
#include <stdio.h>
#include <unistd.h>

int main(void) {
    for (char **e = environ; e && *e; e++) puts(*e);
    return 0;
}
