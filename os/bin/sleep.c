/* sleep - wait N ticks (a tick is 100,000 clock cycles: there is no clock
 * that knows seconds). */
#include <stdio.h>
#include <stdlib.h>
#include <unistd.h>

int main(int argc, char **argv) {
    if (argc != 2) { fprintf(stderr, "usage: sleep TICKS\n"); return 2; }
    return sleep(atoi(argv[1])) < 0;
}
