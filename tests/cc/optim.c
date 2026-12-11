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

/* CoreMark's way of taking bits: ~ of a shifted constant */
#define u_bits(x, from, n) (((x) >> (from)) & (~(0xffffffffu << (n))))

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
        mix(u % 256u); mix(u % 2048u); mix(u % 4096u); mix(u % 1u); mix(u / 1024u); mix(u / 1u);
        mix(u / 0x80000000u); mix(x % 256); mix(x / 256);
    }
    /* locals whose values are known where they are used: folded */
    unsigned big = 0xfffffff0u;
    int neg = -5;
    mix(big < 7u); mix(neg < 3); mix((unsigned)neg < 3u); mix(big >> 4); mix(neg >> 1);
    mix(~neg); mix(-neg); mix(!neg); mix(!!big); mix(u_bits(big, 4, 7));
    mix(neg & 0xff); mix(big | 3); mix(neg ^ 0x7ff); mix(neg + 2047); mix(big << 3);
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

/* narrow locals: each store wraps the value as memory would */
static void narrow(void) {
    hash = 0;
    signed char sc = 100;
    unsigned char uc = 200;
    short ss = 30000;
    unsigned short us = 65000;
    _Bool b = 0;
    for (int i = 0; i < 7; i++) {
        sc += 45;
        uc += 77;
        ss += 9000;
        us = us * 3 + 7;
        b = sc;
        mix(sc);
        mix(uc);
        mix(ss);
        mix(us);
        mix(b);
        mix((sc < 0) + (ss < 0) * 2 + (uc > 128) * 4 + (us > 40000) * 8);
    }
    for (unsigned char k = 250; k != 4; k++) mix(k);
    for (signed char k = 120; k > 0; k += 3) mix(k);
    printf("narrow %x\n", hash);
}

/* a local read a byte at a time and nowhere else through its address */
static void bytes(void) {
    hash = 0;
    int x = 0x11223344;
    for (int i = 0; i < 5; i++) {
        x = x * 5 + 0x01010101;
        mix(*(unsigned char *)&x);     /* no conversion after the load */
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

/* functions that call nothing: locals in temporaries, frames dropped, or
 * kept when there are too many locals or one lives in memory */
static int leaf0(void) { return 42; }
static int leaf2(int a, int b) { return a * b - (a ^ b); }
static unsigned leafloop(const unsigned char *p, int n) {
    unsigned h = 5381;
    for (int i = 0; i < n; i++) h = h * 33 + p[i];
    return h;
}
static int leafmany(int a) {
    int b = a + 1, c = b * 2, d = c - 3, e = d ^ a, f = e + b, g = f * c, h = g - d, i = h + e;
    int j = i ^ f, k = j + g, l = k - h, m = l * i, n = m + j, o = n ^ k, p = o + l, q = p - m;
    for (int t = 0; t < 3; t++) { a += q; q ^= b; b += c; c ^= d; d += e; e -= f; f += g; g ^= h; }
    return a + b + c + d + e + f + g + h + i + j + k + l + m + n + o + p + q;
}
static int leafarray(int x) {
    int v[6];
    for (int i = 0; i < 6; i++) v[i] = x * i + 1;
    int s = 0;
    for (int i = 5; i >= 0; i--) s = s * 3 + v[i];
    return s;
}
/* more locals than free temporaries, each used simply: some in s registers */
static int leafsimple(int a) {
    int b = a + 1, c = b + 2, d = c + 3, e = d + 4, f = e + 5, g = f + 6, h = g + 7;
    int i = h + 8, j = i + 9, k = j + 10, l = k + 11, m = l + 12, n = m + 13, o = n + 14;
    for (int t = 0; t < 2; t++) {
        a += b; b += c; c += d; d += e; e += f; f += g; g += h;
        h += i; i += j; j += k; k += l; l += m; m += n; n += o;
    }
    int r = a;
    r ^= b; r += c; r ^= d; r += e; r ^= f; r += g; r ^= h;
    r += i; r ^= j; r += k; r ^= l; r += m; r ^= n; r += o;
    return r;
}

/* a caller of leafmany that keeps its own locals in s registers, called
 * from a loop whose counter is in one too */
static int middle(int x) {
    int k = x * 3, r = 0;
    for (int i = 0; i < 3; i++) r += (leafmany(k + i) ^ k) + leafsimple(r);
    return r + k;
}
static long long leafwide(long long a, long long b) { return a * 3 + (b >> 2); }

static long long wide(long long a, int b) { return a * b - (a >> 3); }

int main(void) {
    branches();
    constants();
    hash = 0;
    for (int n = -5; n < 30; n += 3) mix(many(n));
    printf("many %x\n", hash);
    addressed();
    bytes();
    narrow();
    hash = 0;
    for (int i = 0; i < NV; i++)
        for (int j = 0; j < 4; j++) mix(nest(vals[i], vals[(i + j) % NV], j * 7 - 3));
    printf("nest %x\n", hash);
    forward();
    long long w = wide(0x100000001LL, 3);
    printf("wide %x %x\n", (unsigned)w, (unsigned)(w >> 32));
    hash = 0;
    unsigned char bytes[9] = {1, 200, 3, 77, 5, 255, 0, 8, 9};
    for (int i = -3; i < 9; i++) {
        mix(leaf0());
        mix(leaf2(i, 7 - i));
        mix(leafloop(bytes, i < 0 ? 0 : i));
        mix(leafmany(i));
        mix(middle(i));
        mix(leafarray(i));
        long long lw = leafwide(0x100000003LL * i, -1000000000000LL + i);
        mix((unsigned)lw);
        mix((unsigned)(lw >> 32));
    }
    printf("leaves %x\n", hash);
    exit(0);
}
