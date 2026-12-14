/* npu.c - the neural engine's driver (docs/NPU.md, docs/OS.md "The
 * neural engine").
 *
 * The engine copies between its own memories and physical memory and
 * checks nothing, so a program never gives it an address. It gives the
 * kernel a list of commands (the system call npu); for a copy the kernel
 * has the engine use a page of the kernel's own and copies between that
 * page and the program's memory itself, as it would for a read or a
 * write, a page at a time. A program can therefore reach its own memory
 * through the engine and nothing else.
 *
 * The engine's three memories are not a process's: they are one device,
 * like the screen. What one program loads another can read back or
 * compute with, and two programs that use it at once disturb each other's
 * contents between their system calls. Within one call nothing else runs:
 * a list is carried out whole, and a program that wants its weights and
 * inputs safe from others loads, computes and stores in one list.
 *
 * The kernel waits for the engine with the lock held, so a list is
 * bounded: NPU_MAX_CMDS commands, a copy of at most NPU_MAX_WORDS words
 * of main memory, a product of at most NPU_MAX_TILES tiles of at most
 * NPU_MAX_K inputs, and all of it together at most NPU_MAX_COST clock
 * cycles of the engine's by docs/NPU.md's formulas (a product: tiles *
 * (inputs + 27); a copy: 5 a word, the store's figure). The longest
 * product alone, 64 * (2048 + 27), fits; two of them do not.
 */
#include "kernel.h"

#define NPU_KVA     (DEV_BASE + 2 * MEGA + 0x50000)     /* physical 0x2005_0000 */
#define NPU_REG     ((volatile uint32_t *)NPU_KVA)
enum { R_CTRL, R_CMD, R_MADDR, R_LADDR, R_LEN, R_ABASE, R_WBASE, R_K, R_OBASE, R_FLAGS, R_NT, R_BBASE,
       R_CYCLES, R_INFO };
#define CTRL_BUSY   1u
#define CTRL_ERROR  4u

#define PAGE_WORDS  (PGSIZE / 4)

static int present = -1;

static int npu_present(void) {
    if (present < 0) {
        uint32_t v;
        present = kprobe(&NPU_REG[R_INFO], &v) && (v & 0xff) != 0;
    }
    return present;
}

/* Start the command in the registers and wait for it. 0, or -1 if the
 * engine reports an error. */
static int run(uint32_t cmd) {
    NPU_REG[R_CMD] = cmd;
    NPU_REG[R_CTRL] = 1;
    while (NPU_REG[R_CTRL] & CTRL_BUSY) { }
    return NPU_REG[R_CTRL] & CTRL_ERROR ? -1 : 0;
}

/* A copy between the caller's memory and one of the engine's, through the
 * kernel's page. */
static int dma(struct proc *p, uint32_t *page, const struct npu_cmd *c, uint32_t *cost) {
    int store = c->cmd == NPU_STORE_A || c->cmd == NPU_STORE_O;
    /* Elements of the engine's memory to a word of main memory. */
    uint32_t per = c->cmd == NPU_LOAD_O || c->cmd == NPU_STORE_O ? 1 : 4;
    if (c->len > NPU_MAX_WORDS || (c->addr & 3)) return -1;
    if ((*cost += 5 * c->len) > NPU_MAX_COST) return -1;
    for (uint32_t done = 0; done < c->len; ) {
        uint32_t n = c->len - done < PAGE_WORDS ? c->len - done : PAGE_WORDS;
        if (!store && copyin(p, page, c->addr + 4 * done, 4 * n) < 0) return -1;
        NPU_REG[R_MADDR] = (uint32_t)page;
        NPU_REG[R_LADDR] = c->laddr + per * done;
        NPU_REG[R_LEN] = n;
        if (run(c->cmd) < 0) return -1;
        if (store && copyout(p, c->addr + 4 * done, page, 4 * n) < 0) return -1;
        done += n;
    }
    return 0;
}

/* The system call: carry out the n commands at ucmds, in order. Returns
 * n; -1 without the engine or at the first command that is refused or
 * fails, the ones before it done. */
int npu_run(struct proc *p, uint32_t ucmds, uint32_t n) {
    if (!npu_present() || n > NPU_MAX_CMDS) return -1;
    uint32_t *page = kalloc();
    if (!page) return -1;
    int r = (int)n;
    uint32_t cost = 0;              /* the engine's cycles so far (no sum here can wrap) */
    for (uint32_t i = 0; i < n; i++) {
        struct npu_cmd c;
        if (copyin(p, &c, ucmds + i * sizeof c, sizeof c) < 0) { r = -1; break; }
        if (c.cmd >= NPU_LOAD_W && c.cmd <= NPU_STORE_O) {
            if (dma(p, page, &c, &cost) < 0) { r = -1; break; }
        } else if (c.cmd == NPU_MATMUL && c.nt <= NPU_MAX_TILES && c.k <= NPU_MAX_K) {
            if ((cost += c.nt * (c.k + 27)) > NPU_MAX_COST) { r = -1; break; }
            NPU_REG[R_ABASE] = c.abase;
            NPU_REG[R_WBASE] = c.wbase;
            NPU_REG[R_K]     = c.k;
            NPU_REG[R_OBASE] = c.obase;
            NPU_REG[R_FLAGS] = c.flags;
            NPU_REG[R_NT]    = c.nt;
            NPU_REG[R_BBASE] = c.bbase;
            if (run(NPU_MATMUL) < 0) { r = -1; break; }
        } else {
            r = -1;
            break;
        }
    }
    /* Nothing of the caller's stays in the page; the engine's memories
     * keep what was loaded (see above). */
    kfree(page);
    return r;
}
