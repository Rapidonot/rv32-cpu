/* core_portme.h - CoreMark port for this SoC. Derived from the barebones
 * port template in the CoreMark distribution (Copyright 2009 EEMBC, Apache
 * License 2.0; see third_party/coremark/LICENSE.md). The benchmark's own
 * files in third_party/coremark are unmodified. */
#ifndef CORE_PORTME_H
#define CORE_PORTME_H

#include <stddef.h>

#define HAS_FLOAT   0       /* no floating point: times are printed as integers */
#define HAS_TIME_H  0
#define USE_CLOCK   0
#define HAS_STDIO   0
#define HAS_PRINTF  0       /* ee_printf is in core_portme.c, on sw/common's printf */

#ifdef __GNUC__
#define COMPILER_VERSION "GCC" __VERSION__
#define COMPILER_FLAGS   "-O2 -march=rv32im_zicsr -mabi=ilp32 (sw/coremark/build.txt)"
#else
/* rcc, this project's compiler (scripts/cc_bench.py), which has neither. */
#define COMPILER_VERSION "rcc"
#define COMPILER_FLAGS   "none (rcc does not optimise; scripts/cc_bench.py)"
#endif
#define MEM_LOCATION     "STATIC"

typedef signed short   ee_s16;
typedef unsigned short ee_u16;
typedef signed int     ee_s32;
typedef double         ee_f32;
typedef unsigned char  ee_u8;
typedef unsigned int   ee_u32;
typedef ee_u32         ee_ptr_int;
typedef size_t         ee_size_t;

#define align_mem(x) (void *)(4 + (((ee_ptr_int)(x)-1) & ~3))

/* Time is the cycle counter (mcycle). "Seconds" are therefore seconds at a
 * clock of 1 MHz: one million cycles each. */
#define CORETIMETYPE ee_u32
typedef ee_u32 CORE_TICKS;

#define SEED_METHOD SEED_VOLATILE
#define MEM_METHOD  MEM_STATIC

#define MULTITHREAD 1
#define USE_PTHREAD 0
#define USE_FORK    0
#define USE_SOCKET  0

#define MAIN_HAS_NOARGC   1
#define MAIN_HAS_NORETURN 0

extern ee_u32 default_num_contexts;

typedef struct CORE_PORTABLE_S {
    ee_u8 portable_id;
} core_portable;

void portable_init(core_portable *p, int *argc, char *argv[]);
void portable_fini(core_portable *p);

#if !defined(PROFILE_RUN) && !defined(PERFORMANCE_RUN) && !defined(VALIDATION_RUN)
#if (TOTAL_DATA_SIZE == 1200)
#define PROFILE_RUN 1
#elif (TOTAL_DATA_SIZE == 2000)
#define PERFORMANCE_RUN 1
#else
#define VALIDATION_RUN 1
#endif
#endif

int ee_printf(const char *fmt, ...);

#endif
