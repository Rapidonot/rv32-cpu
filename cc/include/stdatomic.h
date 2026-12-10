/* stdatomic.h for rcc: enough of C11's atomics for single-hart programs
 * (scripts/cc_bench.py builds the riscv-tests benchmarks, whose util.h
 * includes it for a barrier they never call with more than one hart).
 * Loads and stores are plain ones through the object (declared volatile
 * by the programs that use them); fetch-and-add is a load and a store,
 * for int only. That is atomic only on one hart with nothing else
 * touching the object in between, which is all rcc's programs have; rcc
 * generates no LR/SC or AMO instructions. The memory order is ignored. */
#ifndef _RCC_STDATOMIC_H
#define _RCC_STDATOMIC_H
typedef enum {
    memory_order_relaxed, memory_order_consume, memory_order_acquire,
    memory_order_release, memory_order_acq_rel, memory_order_seq_cst
} memory_order;

static int __rcc_atomic_fetch_add(volatile int *p, int v) {
    int old = *p;
    *p = old + v;
    return old;
}

#define atomic_load_explicit(p, order)          (*(p))
#define atomic_store_explicit(p, v, order)      ((void)(*(p) = (v)))
#define atomic_fetch_add_explicit(p, v, order)  __rcc_atomic_fetch_add((p), (v))
#define atomic_load(p)                          (*(p))
#define atomic_store(p, v)                      ((void)(*(p) = (v)))
#define atomic_fetch_add(p, v)                  __rcc_atomic_fetch_add((p), (v))
#endif
