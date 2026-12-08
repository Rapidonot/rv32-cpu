/* vm.c - page tables (Sv32) and user memory.
 *
 * The kernel lives at its physical addresses, 0x8000_0000 up, mapped with
 * megapages that user mode cannot touch, and those entries are in every
 * process's page table too: a trap needs no switch of address space. The
 * lower half of the address space belongs to the process (kernel.h has the
 * layout).
 *
 * Two things about this core (docs/ARCHITECTURE.md, "Privilege modes and
 * paging") shape the code:
 * - It never sets the accessed and dirty bits; an access that needs one is
 *   a page fault. So every entry is created with both set.
 * - Its TLB is not told about changes to a page table: after changing an
 *   entry that may have been used, SFENCE.VMA.
 *
 * User pages come into being in three ways: exec loads the program;
 * touching the heap below the break or the stack region gives a page of
 * zeros (uvm_fault); and fork shares every page, read-only, until one side
 * writes to it and gets its own copy (uvm_fork, uvm_fault).
 */
#include "kernel.h"

static pagetable_t kernel_pt;

static void flush_tlb(void) { __asm__ volatile("sfence.vma"); }

void kvm_init(void) {
    kernel_pt = kalloc();
    if (!kernel_pt) panic("kvm_init");
    uint32_t ram = (uint32_t)__ram_size;
    for (uint32_t off = 0; off < ram; off += MEGA)
        kernel_pt[(RAM_BASE + off) >> 22] = PA2PTE(RAM_BASE + off) | PTE_V | PTE_R | PTE_W | PTE_X | PTE_G | PTE_A | PTE_D;
    /* Devices: the timer block, to read the time; the megapage with the
     * UART, GPIO and the disk's size register; the disk itself (64 MiB of
     * address space; what is not there is a bus error). */
    kernel_pt[DEV_BASE >> 22] = PA2PTE(0x02000000u) | PTE_V | PTE_R | PTE_W | PTE_G | PTE_A | PTE_D;
    kernel_pt[(DEV_BASE >> 22) + 1] = PA2PTE(0x10000000u) | PTE_V | PTE_R | PTE_W | PTE_G | PTE_A | PTE_D;
    kernel_pt[(DEV_BASE >> 22) + 2] = PA2PTE(0x20000000u) | PTE_V | PTE_R | PTE_W | PTE_G | PTE_A | PTE_D;   /* video */
    for (uint32_t i = 0; i < 16; i++)
        kernel_pt[(DEV_BASE >> 22) + 4 + i] = PA2PTE(0x30000000u + i * MEGA) | PTE_V | PTE_R | PTE_W | PTE_G | PTE_A | PTE_D;
    kvm_switch();
}

void uvm_switch(pagetable_t pt) {
    csr_write(satp, 0x80000000u | ((uint32_t)pt >> 12));
    flush_tlb();
}

void kvm_switch(void) { uvm_switch(kernel_pt); }

/* An empty user address space: the kernel's half only. */
pagetable_t uvm_create(void) {
    pagetable_t pt = kalloc();
    if (pt) memcpy(pt + 512, kernel_pt + 512, 512 * sizeof(pte_t));
    return pt;
}

/* The entry for user address va, or 0 if its second-level table is not
 * there (and alloc is 0, or there is no memory). */
static pte_t *walk(pagetable_t pt, uint32_t va, int alloc) {
    pte_t *e = &pt[va >> 22];
    if (!(*e & PTE_V)) {
        void *t;
        if (!alloc || !(t = kalloc())) return 0;
        *e = PA2PTE((uint32_t)t) | PTE_V;
    }
    return &((pte_t *)PTE2PA(*e))[(va >> 12) & 0x3ff];
}

/* Map one page; perm is some of PTE_R, PTE_W, PTE_X, PTE_COW. */
int uvm_map(pagetable_t pt, uint32_t va, uint32_t pa, uint32_t perm) {
    pte_t *e = walk(pt, va, 1);
    if (!e || (*e & PTE_V)) return -1;
    *e = PA2PTE(pa) | perm | PTE_V | PTE_U | PTE_A | PTE_D;
    return 0;
}

/* A page of a device (fbmap) instead of a page of memory. Such an entry
 * points below RAM, and that is how the rest of this file knows it: it is
 * not counted, not shared copy-on-write and never freed. Mapping it where
 * it already is changes nothing. */
static int is_dev(pte_t e) { return PTE2PA(e) < RAM_BASE; }

int uvm_map_dev(pagetable_t pt, uint32_t va, uint32_t pa) {
    pte_t *e = walk(pt, va, 1);
    if (!e) return -1;
    if (*e & PTE_V) return PTE2PA(*e) == pa ? 0 : -1;
    *e = PA2PTE(pa) | PTE_R | PTE_W | PTE_V | PTE_U | PTE_A | PTE_D;
    return 0;
}

/* Remove and release the pages in [from, to), both page-aligned. */
void uvm_unmap(pagetable_t pt, uint32_t from, uint32_t to) {
    for (uint32_t va = from; va < to; va += PGSIZE) {
        if (!(pt[va >> 22] & PTE_V)) {              /* nothing in these 4 MiB */
            va = (va | (MEGA - 1)) - PGSIZE + 1;
            if (va + PGSIZE == 0) break;
            continue;
        }
        pte_t *e = walk(pt, va, 0);
        if (*e & PTE_V) {
            if (!is_dev(*e)) kfree((void *)PTE2PA(*e));
            *e = 0;
        }
    }
    flush_tlb();
}

/* Release a whole user address space. It must not be the active one. */
/* How many pages of memory the user half maps. */
int uvm_pages(pagetable_t pt) {
    int n = 0;
    for (uint32_t i = 0; i < 512; i++) {
        if (!(pt[i] & PTE_V)) continue;
        pte_t *t = (pte_t *)PTE2PA(pt[i]);
        for (uint32_t j = 0; j < 1024; j++)
            if ((t[j] & PTE_V) && !is_dev(t[j])) n++;
    }
    return n;
}

void uvm_free(pagetable_t pt) {
    for (uint32_t i = 0; i < 512; i++) {
        if (!(pt[i] & PTE_V)) continue;
        pte_t *t = (pte_t *)PTE2PA(pt[i]);
        for (uint32_t j = 0; j < 1024; j++)
            if ((t[j] & PTE_V) && !is_dev(t[j])) kfree((void *)PTE2PA(t[j]));
        kfree(t);
    }
    kfree(pt);
}

/* fork: give the child every page of the parent, shared. A writable page
 * becomes read-only and copy-on-write in both. */
int uvm_fork(pagetable_t parent, pagetable_t child) {
    for (uint32_t i = 0; i < 512; i++) {
        if (!(parent[i] & PTE_V)) continue;
        pte_t *t = (pte_t *)PTE2PA(parent[i]);
        for (uint32_t j = 0; j < 1024; j++) {
            if (!(t[j] & PTE_V)) continue;
            if ((t[j] & PTE_W) && !is_dev(t[j])) t[j] = (t[j] & ~PTE_W) | PTE_COW;
            pte_t *e = walk(child, i << 22 | j << 12, 1);
            if (!e) { flush_tlb(); return -1; }
            *e = t[j];
            if (!is_dev(t[j])) kref((void *)PTE2PA(t[j]));
        }
    }
    flush_tlb();
    return 0;
}

/* Process p cannot access user address va (write: for writing) as its
 * page table stands. Make it possible if it should be: 0, or -1 if the
 * access is not allowed, or -2 if it is allowed but there is no memory. */
int uvm_fault(struct proc *p, uint32_t va, int write) {
    if (va >= RAM_BASE) return -1;
    va = PGROUNDDOWN(va);
    pte_t *e = walk(p->pagetable, va, 0);
    if (e && (*e & PTE_V)) {
        if (!write || !(*e & PTE_COW)) return -1;       /* it is there: a real violation */
        void *old = (void *)PTE2PA(*e);
        if (krefcount(old) > 1) {
            void *page = kalloc();
            if (!page) return -2;
            memcpy(page, old, PGSIZE);
            kfree(old);
            *e = PA2PTE((uint32_t)page) | (PTE_FLAGS(*e) & ~PTE_COW) | PTE_W;
        } else {
            *e = (*e & ~PTE_COW) | PTE_W;               /* the last holder keeps the page */
        }
        flush_tlb();
        return 0;
    }
    /* Not there. The heap and the stack are filled in when touched. */
    int heap  = va >= p->brk_start && va < p->brk;
    int stack = va >= USTACK_TOP - USTACK_MAX && va < USTACK_TOP;
    if (!heap && !stack) return -1;
    void *page = kalloc();
    if (!page) return -2;
    if (uvm_map(p->pagetable, va, (uint32_t)page, PTE_R | PTE_W) < 0) {
        kfree(page);
        return -2;
    }
    flush_tlb();
    return 0;
}

/* The kernel's address for user address va of process p, good up to the
 * end of that page, or 0 if the process may not make this access. This is
 * how the kernel reads and writes user memory: it checks what the hardware
 * would check for the process, and never dereferences a user pointer. */
void *uva2ka(struct proc *p, uint32_t va, int write) {
    if (va >= RAM_BASE) return 0;
    for (int attempt = 0; attempt < 2; attempt++) {
        pte_t *e = walk(p->pagetable, va, 0);
        if (e && (*e & PTE_V) && (*e & PTE_U) && (*e & (write ? PTE_W : PTE_R)))
            return (void *)(PTE2PA(*e) | (va & (PGSIZE - 1)));
        if (attempt || uvm_fault(p, va, write) < 0) break;
    }
    return 0;
}

int copyout(struct proc *p, uint32_t uva, const void *src, uint32_t n) {
    const uint8_t *s = src;
    while (n) {
        uint32_t chunk = PGSIZE - (uva & (PGSIZE - 1));
        if (chunk > n) chunk = n;
        void *ka = uva2ka(p, uva, 1);
        if (!ka) return -1;
        memmove(ka, s, chunk);
        s += chunk; uva += chunk; n -= chunk;
    }
    return 0;
}

int copyin(struct proc *p, void *dst, uint32_t uva, uint32_t n) {
    uint8_t *d = dst;
    while (n) {
        uint32_t chunk = PGSIZE - (uva & (PGSIZE - 1));
        if (chunk > n) chunk = n;
        void *ka = uva2ka(p, uva, 0);
        if (!ka) return -1;
        memmove(d, ka, chunk);
        d += chunk; uva += chunk; n -= chunk;
    }
    return 0;
}

/* Copy a string of at most max bytes, counting its end: its length, or -1
 * if it is longer or not all readable. */
int copyinstr(struct proc *p, char *dst, uint32_t uva, uint32_t max) {
    for (uint32_t i = 0; i < max; i++) {
        const char *ka = uva2ka(p, uva + i, 0);
        if (!ka) return -1;
        dst[i] = *ka;
        if (!*ka) return (int)i;
    }
    return -1;
}
