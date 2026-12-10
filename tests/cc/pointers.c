/* Pointers, arrays (one and two dimensions), strings, pointer arithmetic
 * and comparison, pointers to pointers, void pointers, and arrays of
 * every element size. */
#include "cctest.h"

static char text[] = "hello, world";
static const char *words[] = {"alpha", "beta", "gamma", 0};
static int grid[3][4] = {{1, 2, 3, 4}, {5, 6, 7, 8}, {9, 10, 11, 12}};
static int *gp = &grid[1][2];
static char *tp = text + 7;

static int sum(const int *p, int n) {
    int s = 0;
    while (n--) s += *p++;
    return s;
}

static void reverse(char *s) {
    char *e = s + strlen(s) - 1;
    while (s < e) {
        char t = *s;
        *s++ = *e;
        *e-- = t;
    }
}

static void swap(int **a, int **b) {
    int *t = *a;
    *a = *b;
    *b = t;
}

int main(void) {
    int a[10];
    for (int i = 0; i < 10; i++) a[i] = i * i;
    printf("sum %d %d\n", sum(a, 10), sum(a + 3, 4));
    int *p = a, *q = &a[7];
    printf("diff %d %d lt %d\n", (int)(q - p), (int)(p - q), p < q);
    printf("idx %d %d %d\n", p[3], 3[p], *(q - 1));
    reverse(text);
    printf("%s|%s\n", text, tp);
    for (const char **w = words; *w; w++) printf("%s(%d) ", *w, (int)strlen(*w));
    printf("\n");
    printf("grid %d %d %d\n", grid[2][3], *gp, sum(grid[1], 4));
    int (*row)[4] = grid;
    row++;
    printf("row %d %d\n", (*row)[0], row[1][1]);
    int *x = &a[2], *y = &a[5];
    swap(&x, &y);
    printf("swap %d %d\n", *x, *y);
    void *v = a;
    int *iv = v;
    printf("void %d\n", iv[4]);
    char cs[5] = {1, 2, 200, 4};
    short ss[4] = {-1, 300, -30000, 7};
    unsigned short us[3] = {65535, 1, 40000};
    signed char sc[3] = {-5, 100, -128};
    int t = 0;
    for (int i = 0; i < 5; i++) t = t * 3 + cs[i];
    for (int i = 0; i < 4; i++) t = t * 5 + ss[i];
    for (int i = 0; i < 3; i++) t = t * 7 + us[i] + sc[i];
    printf("elems %d %d\n", t, (int)sizeof cs + (int)sizeof ss + (int)sizeof us);
    char buf[32];
    strcpy(buf, "abc");
    buf[1] = 'X';
    printf("buf %s %d\n", buf, strcmp(buf, "aXc"));
    char *s = "lit" "er"
              "al";
    printf("lit %c %c %d\n", *s, s[6], (int)sizeof("literal"));
    int **pp = &p;
    **pp = 99;
    printf("pp %d\n", a[0]);
    printf("null %d %d\n", p != 0, (int *)0 == 0);
    char m[3][6] = {"one", "two", "three"};
    printf("%s %s %s\n", m[0], m[1], m[2]);
    return 0;
}
