/* Structs and unions: layout and padding, nesting, arrays of them,
 * pointers to them, assignment and copying, initializers with and without
 * designators, linked lists, typedef, enum. */
#include "cctest.h"

struct point { int x, y; };
struct mixed { char c; int i; short s; char d; };
struct nest { struct point a, b; char name[6]; };
union word { unsigned u; unsigned char b[4]; unsigned short h[2]; };
typedef struct node { int val; struct node *next; } node_t;
enum color { RED, GREEN = 5, BLUE, LAST = BLUE + 10 };

static struct point pts[3] = {{1, 2}, {3, 4}, {5, 6}};
static struct nest gn = {{7, 8}, {9, 10}, "gn"};
static struct mixed gm = {.i = 42, .c = 'q'};
static int arr[8] = {[2] = 20, [5] = 50, 60};

static int area(struct point *a, struct point *b) {
    return (b->x - a->x) * (b->y - a->y);
}

int main(void) {
    printf("sizes %d %d %d %d\n", (int)sizeof(struct point), (int)sizeof(struct mixed),
           (int)sizeof(struct nest), (int)sizeof(union word));
    struct point p = {3, 4}, q;
    q = p;
    q.x += 10;
    printf("p %d %d q %d %d\n", p.x, p.y, q.x, q.y);
    printf("area %d %d\n", area(&p, &q), area(&pts[0], &pts[2]));
    struct nest n = gn;
    n.b.y = 100;
    printf("nest %d %d %d %s %d\n", n.a.x, n.b.y, gn.b.y, n.name, (int)sizeof n.name);
    printf("mixed %c %d %d %d\n", gm.c, gm.i, gm.s, gm.d);
    union word w;
    w.u = 0x11223344;
    printf("union %x %x %x\n", w.b[0], w.b[3], w.h[1]);
    node_t nodes[5];
    node_t *head = 0;
    for (int i = 0; i < 5; i++) {
        nodes[i].val = i * 11;
        nodes[i].next = head;
        head = &nodes[i];
    }
    for (node_t *it = head; it; it = it->next) printf("%d ", it->val);
    printf("\n");
    enum color c = BLUE;
    printf("enum %d %d %d %d\n", RED, GREEN, c, LAST);
    for (int i = 0; i < 8; i++) printf("%d ", arr[i]);
    printf("\n");
    struct point local[2] = {{.y = 1}, {2}};
    printf("local %d %d %d %d\n", local[0].x, local[0].y, local[1].x, local[1].y);
    struct { int a; char b[3]; } anon = {1, "xy"};
    printf("anon %d %s\n", anon.a, anon.b);
    struct point *pp = &pts[1];
    pp->y *= 3;
    (*pp).x = -1;
    printf("pts %d %d\n", pts[1].x, pts[1].y);
    struct mixed big[4];
    memset(big, 0, sizeof big);
    big[2].s = -7;
    printf("big %d %d\n", big[2].s, (int)((char *)&big[3] - (char *)&big[0]));
    struct rgb { unsigned char r, g, b; } c1 = {10, 20, 30}, c2;
    c2 = c1;
    struct rgb pal[3];
    pal[1] = c2;
    printf("rgb %d %d %d %d\n", pal[1].r, pal[1].g, pal[1].b, (int)sizeof pal);
    struct point cl = (struct point){5, 9};
    printf("literal %d %d\n", cl.x, cl.y);
    return 0;
}
