/* fbcon - the console on the framebuffer.
 *
 *   fbcon on      draw the console on the screen too, from an empty screen
 *   fbcon off     stop; what is on the screen stays
 *   fbcon         say which it is, and the console's size
 */
#include <stdio.h>
#include <string.h>
#include <unistd.h>

int main(int argc, char **argv) {
    int was = consctl(CONS_FB, 2);
    if (was < 0) { fprintf(stderr, "fbcon: this machine has no video device\n"); return 1; }
    if (argc == 2 && strcmp(argv[1], "on") == 0) { consctl(CONS_FB, 1); return 0; }
    if (argc == 2 && strcmp(argv[1], "off") == 0) { consctl(CONS_FB, 0); return 0; }
    if (argc != 1) { fprintf(stderr, "usage: fbcon [on|off]\n"); return 2; }
    int size = consctl(CONS_SIZE, 0);
    printf("framebuffer console %s, %d lines of %d\n", was ? "on" : "off", size >> 8, size & 255);
    return 0;
}
