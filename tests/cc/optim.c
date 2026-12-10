/* What rcc's optimiser (cc/opt.c) rewrites: comparisons that become
 * branches, signed and unsigned, against registers and constants;
 * operations with constants that become their immediate forms; locals
 * kept in registers, more of them than there are registers, next to
 * locals whose address is taken or that are read a byte at a time;
 * nested expressions whose operands stop going through the stack, with
 * calls among them; loads forwarded from stores. */
#include "cctest.h"

static unsigned hash;
static void mix(unsigned v) { hash = (hash ^ v) * 16777619u + 1; }

static int id(int v) { return v; }
static unsigned uid(unsigned v) { return v; }

static int vals[] = {0, 1, -1, 2, -2, 7, 2047, 2048, -2048, -2049, 4095, 65536, 0x7fffffff, (int)0x80000000};
#define NV (int)(sizeof vals / sizeof vals[0])

/* every comparison, each as the condition of an if, a loop and a ?: */
static void branches(void) {
    for (int i = 0; i < NV; i++) {
        for (int j = 0; j < NV; j++) {
            int a = vals[i], b = vals[j];
            unsigned ua = a, ub = b;
            int r = 0;
            if (a < b) r |= 1;
            if (a <= b) r |= 2;
            if (a > b) r |= 4;
            if (a >= b) r |= 8;
            if (a == b) r |= 16;
            if (a != b) r |= 32;
            if (ua < ub) r |= 64;
            if (ua <= ub) r |= 128;
            if (ua > ub) r |= 256;
            if (ua >= ub) r |= 512;
            if (!a) r |= 1024;
            if (b) r |= 2048;
            if (a < 5) r |= 4096;
            if (ua < 5u) r |= 8192;
            if (a > -3 && ub >= 3) r |= 16384;
            if (a < 0 || ub > 0x80000000u) r |= 32768;
            int n = 0;
            while (a < b && n < 3) { n++; a++; }
            unsigned m = 0;
            while (ua >= ub && m < 2) { m++; ua = ub - 1; }
            r += (b < 0 ? 100000 : 0) + (ua <= 7 ? 200000 : 0);
            mix(r);
            mix(n);
            mix(m);
        }
    }
    printf("branches %x\n", hash);
}

/* operations with a constant operand */
static void constants(void) {
    hash = 0;
    for (int i = 0; i < NV; i++) {
        int x = vals[i];
        unsigned u = x;
        mix(x + 5); mix(x - 5); mix(x - 2048); mix(x + 2047); mix(x - -2048); mix(x + 4096);
        mix(x * 8); mix(x * 1); mix(x * 1024); mix(x * 3); mix(u * 0x40000000u); mix(x * -4);
        mix(x & 255); mix(x | 0x700); mix(x ^ -1); mix(x & 0x12345); mix(u >> 3); mix(x >> 31);
        mix(x << 5); mix(u >> 0); mix(x >> 1); mix(u / 4); mix(x % 8); mix(x / 3);
        mix(x < 100); mix(u < 100u); mix(x < -1); mix(u < 0xfffff000u); mix(x == 2047); mix(x != 0);
        mix(5 - x); mix(16 * x); mix(3 + x); mix(0x7f0 & x);
    }
    printf("constants %x\n", hash);
}

/* more locals than registers, all live at once, with calls between */
static int many(int n) {
    int a = n, b = n + 1, c = n * 2, d = n - 3, e = id(n) ^ 5, f = 7, g = n << 2, h = -n;
    int i2 = n & 3, j = n | 8, k = 100 - n, l = n * n, m = 9, o = id(a + b);
    for (int t = 0; t < 5; t++) {
        a += b; b ^= c; c -= d; d += e; e = e * 3 + f; f += g; g -= h; h ^= i2;
        i2 += j; j = id(j) + k; k -= l; l += m; m ^= o; o += a;
    }
    return a + b + c + d + e + f + g + h + i2 + j + k + l + m + o;
}

/* locals next to ones whose address is taken or that are read in parts */
static void set(int *p, int v) { *p = v; }

static void addressed(void) {
    hash = 0;
    int x = 0x11223344, y = 5, z = 0;
    for (int i = 0; i < 4; i++) {
        x += 0x01010101;
        y = y * 3 + i;
        unsigned char low = *(unsigned char *)&x;     /* a byte of x */
        unsigned short half = ((unsigned short *)&x)[1];
        mix(low);
        mix(half);
        set(&z, z + y);
        mix(z);
        mix(x);
    }
    int w = 3;
    int *pw = &w;
    for (int i = 0; i < 3; i++) {
        w += i;
        *pw = *pw * 2;
        mix(w);
    }
    printf("addressed %x\n", hash);
}

/* a local read a byte at a time and nowhere else through its address */
static void bytes(void) {
    hash = 0;
    int x = 0x11223344;
    for (int i = 0; i < 5; i++) {
        x = x * 5 + 0x01010101;
        unsigned char low = *(unsigned char *)&x;
        mix(low);
        mix(x);
    }
    printf("bytes %x\n", hash);
}

/* nested expressions: operands kept in registers around calls and not */
static int nest(int a, int b, int c) {
    int r = (a + b) * (c - a) + ((b ^ c) - (a | 1)) * (a + (b + (c + (a + 1))));
    r ^= id(a + id(b * c)) - (id(c) + a * b) * id(id(a) - c);
    r += (a < b) + (b <= c) * 2 + (a == c) * 4 + (unsigned)(a - b) / (uid(c) | 1);
    int s = a;
    int s1 = s++;
    int s2 = ++s;
    int s3 = s--;
    s += s1 + s2 + s3 * 3;
    int t = r;
    t += 3;
    t -= s * t;
    return r ^ s ^ t;
}

/* forwarding from stores: a local written, read, written through a pointer */
static void forward(void) {
    hash = 0;
    int a[4] = {1, 2, 3, 4};
    int v = 0;
    int *p = &a[1];
    for (int i = 0; i < 4; i++) {
        a[i] = a[i] + v;
        *p = a[i] * 2;
        v = a[1] + a[i];
        mix(v);
    }
    long long ll = 0x123456789LL;
    for (int i = 0; i < 3; i++) {
        ll = ll * 3 + i;
        mix((unsigned)ll);
        mix((unsigned)(ll >> 32));
    }
    printf("forward %x\n", hash);
}

static long long wide(long long a, int b) { return a * b - (a >> 3); }

int main(void) {
    branches();
    constants();
    hash = 0;
    for (int n = -5; n < 30; n += 3) mix(many(n));
    printf("many %x\n", hash);
    addressed();
    bytes();
    hash = 0;
    for (int i = 0; i < NV; i++)
        for (int j = 0; j < 4; j++) mix(nest(vals[i], vals[(i + j) % NV], j * 7 - 3));
    printf("nest %x\n", hash);
    forward();
    long long w = wide(0x100000001LL, 3);
    printf("wide %x %x\n", (unsigned)w, (unsigned)(w >> 32));
    exit(0);
}
