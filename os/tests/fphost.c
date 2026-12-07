/* fphost.c - os/libc/float.c compiled for the host and run against the
 * full table of scripts/gen_fptest.py (`make fp-host`). The conversions
 * work on bits and whole numbers only, so what the host computes is what
 * the RISC-V build computes; here 4,500 cases take no time, and libtest
 * runs a few hundred of the same kind inside the system.
 *
 * Formats with a width or with flags other than # belong to printf in
 * libc.c, which does not run on the host: those cases are counted as
 * skipped here and are tested by libtest.
 */
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include "fptest_data.h"

double rv_strtod(const char *text, char **end);
int __fmt_double(char *out, double value, int conv, int prec, int alt, int *neg);

int main(void) {
    int bad = 0, skipped = 0, nf = (int)(sizeof fp_format / sizeof fp_format[0]),
        np = (int)(sizeof fp_parse / sizeof fp_parse[0]);
    static char out[1700];
    for (int i = 0; i < nf; i++) {
        const char *f = fp_format[i].fmt + 1;
        int alt = 0, prec = -1, neg;
        if (*f == '#') { alt = 1; f++; }
        if (*f == '.') { prec = atoi(f + 1); f++; while (*f >= '0' && *f <= '9') f++; }
        if (!strchr("eEfFgGaA", *f) || f[1]) { skipped++; continue; }
        double v;
        memcpy(&v, &fp_format[i].bits, 8);
        int n = __fmt_double(out + 1, v, *f, prec, alt, &neg);
        char *text = out + 1;
        if (neg) { out[0] = '-'; text = out; n++; }
        if (strcmp(text, fp_format[i].want) != 0 || n != (int)strlen(fp_format[i].want)) {
            if (bad++ < 20) printf("format %s of %016llx: got \"%s\", expected \"%s\"\n", fp_format[i].fmt,
                                   fp_format[i].bits, text, fp_format[i].want);
        }
    }
    for (int i = 0; i < np; i++) {
        char *end;
        double v = rv_strtod(fp_parse[i].text, &end);
        unsigned long long b;
        memcpy(&b, &v, 8);
        if (b != fp_parse[i].bits || end - fp_parse[i].text != fp_parse[i].used) {
            if (bad++ < 20) printf("strtod(\"%.60s\"): got %016llx after %d characters, expected %016llx after %d\n",
                                   fp_parse[i].text, b, (int)(end - fp_parse[i].text), fp_parse[i].bits,
                                   fp_parse[i].used);
        }
    }
    printf("float.c on the host: %d formats (%d more need printf's flags and are left to libtest), %d texts, %d wrong\n",
           nf - skipped, skipped, np, bad);
    return bad != 0;
}
