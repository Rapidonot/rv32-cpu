/* free - how much memory is free. */
#include <stdio.h>
#include <unistd.h>

int main(void) {
    int pages = freemem();
    printf("%d pages free (%d KiB)\n", pages, pages * 4);
    return 0;
}
