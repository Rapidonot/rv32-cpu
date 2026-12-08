/* kalloc.c - physical memory: pages of 4 KiB, with reference counts.
 *
 * Every page of RAM after the kernel image is either on the free list or
 * has a count of who holds it. A page has more than one holder only when
 * processes share it after fork (copy-on-write, vm.c). */
#include "kernel.h"

#define MAX_RAM   (64u << 20)
#define MAX_PAGES (MAX_RAM / PGSIZE)

struct run { struct run *next; };
static struct run *freelist;
static uint32_t    nfree;
static uint8_t     refcount[MAX_PAGES];

static uint32_t page_index(void *page) { return ((uint32_t)page - RAM_BASE) / PGSIZE; }

void kinit(void) {
    uint32_t ram = (uint32_t)__ram_size;
    if (ram > MAX_RAM) ram = MAX_RAM;
    /* Highest page first, so that allocation proceeds upwards. */
    for (uint32_t pa = RAM_BASE + ram - PGSIZE; pa >= PGROUNDUP((uint32_t)_kernel_end); pa -= PGSIZE) {
        struct run *r = (struct run *)pa;
        r->next = freelist;
        freelist = r;
        nfree++;
    }
}

void *kalloc(void) {
    struct run *r = freelist;
    if (!r) return 0;
    freelist = r->next;
    nfree--;
    refcount[page_index(r)] = 1;
    memset(r, 0, PGSIZE);
    return r;
}

/* Only pages of memory are counted: a page of a device (vm.c, is_dev)
 * that got here is a bug in the kernel, and must not read or write
 * whatever lies outside the table. */
static void must_be_ram(void *page) {
    if ((uint32_t)page - RAM_BASE >= (uint32_t)__ram_size) panic("page count: not a page of memory");
}

void kref(void *page) {
    must_be_ram(page);
    if (refcount[page_index(page)] == 255) panic("kref: too many references");
    refcount[page_index(page)]++;
}

int krefcount(void *page) {
    must_be_ram(page);
    return refcount[page_index(page)];
}

void kfree(void *page) {
    uint32_t pa = (uint32_t)page;
    if (pa % PGSIZE || pa < (uint32_t)_kernel_end || pa - RAM_BASE >= (uint32_t)__ram_size ||
        refcount[page_index(page)] == 0)
        panic("kfree");
    if (--refcount[page_index(page)]) return;
    struct run *r = page;
    r->next = freelist;
    freelist = r;
    nfree++;
}

uint32_t kfreepages(void) { return nfree; }
