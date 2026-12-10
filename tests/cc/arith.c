/* Integer arithmetic: every operator, in int and unsigned, the
 * conversions between the integer types, and constants at the edges. */
#include "cctest.h"

static int vals[] = {0, 1, -1, 2, -2, 7, -7, 100, -100, 0x7fffffff, (int)0x80000000, 12345, -54321, 255, 256, 65535};
#define NV (int)(sizeof vals / sizeof vals[0])

static unsigned hash = 2166136261u;
static void mix(unsigned v) {
    hash = (hash ^ v) * 16777619u;
}

int main(void) {
    for (int i = 0; i < NV; i++) {
        for (int j = 0; j < NV; j++) {
            int a = vals[i], b = vals[j];
            unsigned ua = a, ub = b;
            mix(a + b); mix(a - b); mix(a * b);
            if (b != 0 && !(a == (int)0x80000000 && b == -1)) { mix(a / b); mix(a % b); }
            if (ub != 0) { mix(ua / ub); mix(ua % ub); }
            mix(a & b); mix(a | b); mix(a ^ b);
            mix(a << (b & 31)); mix(a >> (b & 31)); mix(ua >> (b & 31));
            mix(a < b); mix(a <= b); mix(a > b); mix(a >= b); mix(a == b); mix(a != b);
            mix(ua < ub); mix(ua <= ub); mix(ua > ub); mix(ua >= ub);
            mix(a && b); mix(a || b); mix(!a); mix(~a); mix(-a);
            mix((char)a); mix((signed char)a); mix((unsigned char)a);
            mix((short)a); mix((unsigned short)a); mix((_Bool)a);
            mix(a < ub);    /* int converted to unsigned */
            mix((signed char)a < (unsigned char)b);   /* both promoted to int */
        }
        printf("%d: %x\n", vals[i], hash);
    }
    int x = 10;
    x += 5; x -= 3; x *= 7; x /= 4; x %= 13; x <<= 3; x >>= 1; x &= 0x3c; x |= 0x101; x ^= 0x55;
    printf("x %d\n", x);
    unsigned char c = 250;
    c += 10;
    signed char sc = 120;
    sc += 10;
    short s = 32767;
    s++;
    unsigned short us = 0;
    us--;
    printf("c %d sc %d s %d us %d\n", c, sc, s, us);
    _Bool bl = 5;
    bl++;
    printf("bool %d %d\n", bl, (_Bool)0x100);
    int y = 5;
    int z = y++ + ++y;
    printf("y %d z %d\n", y, z);
    printf("ternary %d %d\n", y > 3 ? 10 : 20, y < 3 ? 10 : 20);
    printf("comma %d\n", (y = 3, y + 4));
    printf("sizes %d %d %d %d %d\n", (int)sizeof(char), (int)sizeof(short), (int)sizeof(int),
           (int)sizeof(long), (int)sizeof(int *));
    printf("chars %d %d %d\n", 'a', '\n', '\377');
    printf("hex %x oct %d\n", 0xdeadbeef, 0777);
    return 0;
}
