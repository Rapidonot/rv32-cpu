/* rv32_ref.c - reference instruction-set simulator (the golden model).
 *
 * Plain C99, no dependencies. It takes the same arguments as the RTL
 * testbench (tb/tb_top.v), loads the same hex image, prints the same single
 * "RESULT ..." line and, with +trace=<file>, writes the same retire trace, so
 * the two can be compared line by line (scripts/difftest.py).
 *
 *   +hex=<file>        32-bit little-endian words, loaded at RAM_BASE
 *   +tohost=<hexaddr>  a store of 1 there means PASS, another non-zero value
 *                      v means FAIL at test (v >> 1)
 *   +max_cycles=<n>    instruction limit (default 2,000,000)
 *   +trace=<file>      retire trace, one line per retired instruction
 *   +irqlog=<file>     interrupt log written by the testbench (see below)
 *   +rvc=<0|1>         model a core without (0) or with (1, the default) the
 *                      C extension, like the core's RVC parameter
 *   +smode=<0|1>       model a core without (0, the default) or with (1)
 *                      supervisor and user modes and Sv32 paging, like the
 *                      core's SUPERVISOR parameter
 *   +soc=1             model the system on chip instead of the core's
 *                      testbench: see "The SoC" below
 *   +ram=<bytes>       size of RAM (default 1 MiB)
 *   +uart_in=<text>    with +soc=1: what is typed on the UART
 *   +disk=<file>       with +soc=1: the contents of the disk (raw bytes)
 *   +disk_out=<file>   where to write the disk's contents when the run ends,
 *                      however it ends
 *   +disk_cut=<n>      power loss: end the run (RESULT TIMEOUT) right after
 *                      the n-th word written to the disk
 *   +disk_cut_block=<b> count only words written to the disk's 1 KiB block b,
 *                      for +disk_cut and for the disk_writes the run reports
 *   +harts=<n>        several harts (1 to 8) sharing the memory and the
 *                      devices: see "Several harts" below
 *   +big=<k>           with +harts: harts 0 to k-1 are the fast cores of a
 *                      system with two kinds (roadmap X11). All the model
 *                      has of that is the register that says so, a bit
 *                      for each fast hart at KINDS_ADDR, read only; without
 *                      +big nothing is at that address
 *   +order=<file>      with +harts: which hart executes each trace line
 *   +interleave=<seed> with +harts and no +order: a random interleaving
 *   +tso=1             with +harts and +order: every hart has a store
 *                      buffer, and the order file says when each store
 *                      goes into it and leaves it: see "Store buffers"
 *
 * Deliberately written as a direct transcription of the ISA manual, sharing
 * no code or structure with the RTL. Extend it with every new core feature.
 *
 * Current scope: RV32IMAC + Zicsr, exceptions, the three machine interrupts
 * and PMP (PMP_ENTRIES entries, 4-byte granularity). Misaligned loads and
 * stores work. With +smode=1 also supervisor and user modes: the S-mode
 * CSRs, trap delegation, SRET, the three supervisor interrupts (raised by
 * writing mip/sip), mstatus.MPRV/SUM/MXR/TVM/TW/TSR, and Sv32 paging with
 * megapages. The model has no TLB: every access walks the page table, so a
 * program must execute SFENCE.VMA after changing a page-table entry before
 * it relies on the change, as the manual requires. The A and D bits are never
 * set by the model: an access that needs one set is a page fault (the
 * manual allows either). There is no way for a program to stop the model
 * except by writing tohost; a program that traps for ever ends with RESULT
 * TIMEOUT.
 *
 * Interrupts. The model has the testbench's device registers (msip,
 * mtimecmp, mtime, extirq; addresses in tb/tb_top.v) but no notion of time,
 * so it cannot decide by itself when an interrupt arrives. The testbench
 * logs that, counted in trace lines:
 *     R <n> <line>   the interrupt generator raised a request before trace
 *                    line n: 0 sets msip, 1 sets mtimecmp to 0, 2 sets extirq
 *     T <n>          the core took an interrupt as trace line n
 * The model takes an interrupt exactly where the log says, and judges it:
 *   - mstatus.MIE must be set and the interrupt taken must be pending and
 *     enabled in mie. Which one is taken (mcause) is the model's own choice
 *     by the spec's priority (external, software, timer), so a core that
 *     picks another shows up as a trace mismatch.
 *   - an interrupt that is pending and enabled must be taken within
 *     IRQ_MAX_LATENCY trace lines (the core may finish what is already past
 *     its execute stage, no more).
 * The timer request is mtime >= mtimecmp and mtime is not comparable (it
 * counts clock cycles in the testbench). The model knows the request is on
 * when mtimecmp is 0 and off when mtimecmp is all ones, or more than the
 * run's cycle limit while the program has not written mtime; in between it
 * accepts a timer interrupt whenever MTIE allows it and reports MTIP as 0,
 * so tests must not read mip or mtime while the timer is armed that way.
 * A violation ends the run with RESULT ERROR.
 *
 * The SoC. With +soc=1 the model is a whole machine that runs by itself:
 * the devices of soc/rv32_soc.v (docs/SOC.md) instead of the testbench's,
 * that is the timer block, the UART, the GPIO register and the video
 * device's framebuffer, registers and palette (not its picture: with
 * +frames=<prefix> the framebuffer and the palette are written to
 * <prefix>NNNN.fb each time the program sends a form feed, which is when
 * tb/tb_soc.v records a frame from the video signals; scripts/os_gfx.py
 * compares the two). FRAME and STATUS follow the count of instructions as
 * they follow the clock in the RTL: not comparable. +video=0 leaves the
 * device out. The GPU is there too (gpu/model/gpu_model.c behind the
 * registers of gpu/rtl/gpu.v; +gpu=0 leaves it out): it draws a list at
 * once, so a program never sees it busy here. The neural engine likewise
 * (npu/npu.v behind its sixteen registers, docs/NPU.md; +npu=0 leaves it
 * out): a command is carried out the moment it is started. The image is a program for the SoC such as the operating
 * system in os/. Time exists here: mtime counts executed instructions, the
 * timer interrupt is mtime >= mtimecmp, and an interrupt is taken as soon
 * as it is pending and enabled. WFI with nothing pending moves mtime
 * forward to the next thing that can happen. Bytes sent on the UART go to
 * standard output; the byte 0x04 ends the run with
 *     RESULT EXIT leds=<hex> cycles=<instructions>
 * as it does in tb/tb_soc.v, and +uart_in is the same as there: lines
 * separated by '|', the next one typed each time the program sends '>'
 * (a leading '!' and the '~' escape are accepted and ignored; the model's
 * receiver never loses a byte). +uart_idle=<n> and +uart_prompt=<chars>
 * are the other way of typing that tb/tb_soc.v describes, with
 * instructions for clock cycles; +uart_gap=<n> is the number of
 * instructions between two typed characters (300 if not given; a byte on
 * the RTL's UART takes 2,340 clock cycles). The transmitter is never busy. This is a
 * model of what the machine computes, not of how long it takes: programs
 * whose output depends on the exact time are not comparable with the RTL.
 *
 * Several harts. With +harts=<n> there are n harts, each with its own
 * registers, CSRs, privilege mode, PMP and reservation, all starting at
 * RAM_BASE; mhartid tells them apart. They share the memory and the
 * devices. Each has its own software interrupt (msip at MSIP_ADDR + 4*hart),
 * its own timer compare (MTIMECMP_ADDR + 8*hart) and, in the testbench's
 * devices, its own external request (EXTIRQ_ADDR + 4*hart), all of them
 * readable and writable by every hart: writing another hart's msip is the
 * inter-processor interrupt. One instruction (or one interrupt taken) is
 * one step of one hart, and the model is a sequence of such steps: every
 * step sees the memory as all earlier steps left it, so LR/SC and the AMOs
 * are atomic by construction. A store of any kind by one hart to a word
 * ends every other hart's reservation of that word (the physical word; a
 * hart's own stores do not end its own, as before). Which hart makes each
 * step:
 *   - +order=<file>: the first field of each line of the file is the hart
 *     of that trace line (the rest of the line is ignored, so a trace
 *     written with +harts is such a file). This is how a testbench
 *     dictates the interleaving it observed. The run is an ERROR if the
 *     file ends before the run does.
 *   - +interleave=<seed>: pseudo-random, in runs of 1 to 16 steps of one
 *     hart (seed 0 is as good as any other).
 *   - neither: the harts take turns, one step each.
 * With +harts=<n>, n > 1, every trace line begins with the hart's number
 * and a space; the interrupt log's n counts lines of the whole trace, a
 * T line is for the hart that makes that step, and an R line has a fourth
 * field, the hart whose request is raised. An interrupt that is due must be
 * taken within IRQ_MAX_LATENCY of that hart's own lines. With +soc=1 mtime
 * advances once every n steps, and WFI does not skip time.
 * With one hart nothing here applies and nothing differs.
 *
 * Store buffers (+tso=1, with +order). The model above is sequentially
 * consistent: a store is in memory, for every hart, when its step is made.
 * Cores that retire stores into a store buffer and write them to memory
 * later (the out-of-order core, docs/OOO.md) are not: between a store's
 * retirement and its write another hart still reads the old value, while
 * the storing hart reads its own store. That is total store order (TSO),
 * which RVWMO permits. With +tso=1 every hart has a buffer of stores, first
 * in, first out, and a line of the order file is one of
 *     <hart>       a step, as before: what it stores is in memory at once
 *                  (an ERROR if this hart's buffer is not empty: the cores
 *                  write nothing past their buffers)
 *     <hart> s     a step that must be a store to RAM (an ERROR otherwise);
 *                  its bytes go into the hart's buffer, not into memory
 *     <hart> w     not a step and not a trace line: the oldest store in
 *                  the hart's buffer is written to memory (and ends the
 *                  other harts' reservations of its word, then)
 * A read of RAM by a hart takes each byte from the youngest store in its
 * own buffer that has it, else from memory. The interrupt log's n counts
 * steps (the lines without w). Nothing here decides anything: the testbench
 * says when each store was written, and the model says what every load
 * must then have read. With +tso=1 the trace is in the order of the steps,
 * which is not the order in which a testbench saw instructions retire (see
 * tb/tb_mp.v): the lines of each hart are compared, not the whole file.
 */
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include "../gpu/model/gpu_model.h"

#define RAM_BASE  0x80000000u
#define RAM_WORDS (1u << 18)
#define RAM_BYTES (RAM_WORDS * 4u)

static int      rvc = 1;            /* the C extension is there (+rvc=) */
static int      smode = 0;          /* supervisor and user modes are there (+smode=) */
static uint32_t ram_bytes = RAM_BYTES;  /* +ram= */
static uint8_t *ram;
static int      soc = 0;            /* the SoC's devices (+soc=) */
static uint32_t x[32];
#define MAX_HARTS 8
static int      nharts = 1;         /* +harts= */
static int      nbig;               /* +big=: how many of them are fast cores; 0: one kind */
static int      cur;                /* the hart whose state the variables below hold */

/* ---- privilege and CSR state ------------------------------------------- */
enum { PRV_U = 0, PRV_S = 1, PRV_M = 3 };
static uint32_t priv = PRV_M;       /* always M without +smode=1 */
/* mstatus, in the manual's layout. Without S and U modes only MIE and MPIE
 * are writable and MPP reads 3. */
#define ST_SIE  (1u << 1)
#define ST_MIE  (1u << 3)
#define ST_SPIE (1u << 5)
#define ST_MPIE (1u << 7)
#define ST_SPP  (1u << 8)
#define ST_MPP  (3u << 11)
#define ST_MPRV (1u << 17)
#define ST_SUM  (1u << 18)
#define ST_MXR  (1u << 19)
#define ST_TVM  (1u << 20)
#define ST_TW   (1u << 21)
#define ST_TSR  (1u << 22)
#define MSTATUS_MASK (smode ? (ST_SIE | ST_MIE | ST_SPIE | ST_MPIE | ST_SPP | ST_MPP | ST_MPRV | \
                               ST_SUM | ST_MXR | ST_TVM | ST_TW | ST_TSR) : (ST_MIE | ST_MPIE))
#define SSTATUS_MASK (ST_SIE | ST_SPIE | ST_SPP | ST_SUM | ST_MXR)
static uint32_t mstatus;
#define MPP() ((mstatus >> 11) & 3)
static uint32_t mie, mtvec, mscratch, mepc, mcause, mtval;
/* Supervisor: the delegation registers, the three supervisor interrupt
 * requests (plain register bits: SEIP, STIP, SSIP of mip), and the S CSRs. */
#define MIDELEG_MASK 0x00000222u    /* SEI, STI, SSI */
#define MEDELEG_MASK 0x0000b3ffu    /* every exception this core has but ECALL from M */
static uint32_t medeleg, mideleg, mip_s;
static uint32_t stvec, sscratch, sepc, scause, stval, satp, scounteren, mcounteren;
static uint64_t mcycle, minstret;
static int      minstret_written;   /* a write suppresses that instruction's increment */

/* ---- device registers (same addresses as tb/tb_top.v) ------------------ */
#define MSIP_ADDR     0x02000000u
#define MTIMECMP_ADDR 0x02004000u
#define MTIME_ADDR    0x0200bff8u
#define KINDS_ADDR    0x02008000u   /* which harts are fast cores (+big=), read only */
#define EXTIRQ_ADDR   0x03000000u
static uint32_t msip, extirq, mtimecmp[2] = { 0xffffffffu, 0xffffffffu }, mtime[2];

#define IRQ_MAX_LATENCY 3           /* see the header comment */

/* mtime counts clock cycles in the testbench, and the run ends after
 * +max_cycles of them: a compare value above that can never be reached, as
 * long as the program has not written mtime itself. (This matters when the
 * handler's two stores that put mtimecmp back to all ones are separated by
 * a new request from the generator: the value is then neither 0 nor all
 * ones, yet the timer is certainly off.) */
static uint64_t mtime_limit = 2000000ull;   /* +max_cycles */
static int      mtime_written;
static int timer_known_on(void)  {
    if (soc) return ((uint64_t)mtime[1] << 32 | mtime[0]) >= ((uint64_t)mtimecmp[1] << 32 | mtimecmp[0]);
    return mtimecmp[0] == 0 && mtimecmp[1] == 0;
}
static int timer_known_off(void) {
    uint64_t cmp = (uint64_t)mtimecmp[1] << 32 | mtimecmp[0];
    if (soc) return 1;              /* nothing is unknown: timer_known_on() is the request */
    return cmp == ~0ull || (!mtime_written && cmp > mtime_limit + 16);
}

/* ---- physical memory protection ---------------------------------------- */
#define PMP_ENTRIES 4               /* implemented; the other 12 read as zero */
enum { PMP_R = 1, PMP_W = 2, PMP_X = 4, PMP_L = 0x80 };
static uint8_t  pmpcfg[16];
static uint32_t pmpaddr[16];        /* address bits 33:2 */

/* May privilege mode p access the byte at addr with permission perm? The
 * lowest-numbered entry whose region contains the byte decides. In machine
 * mode a locked entry applies its R/W/X bits, an unlocked one (or none at
 * all) allows. In S and U mode every entry applies its bits, and an address
 * that no entry matches may not be accessed. */
static int pmp_ok(uint32_t addr, int perm, uint32_t p) {
    for (int i = 0; i < 16; i++) {
        int      mode = (pmpcfg[i] >> 3) & 3;
        uint64_t lo, hi, pa = pmpaddr[i];
        if (mode == 0) continue;                                /* OFF */
        if (mode == 1) {                                        /* TOR */
            lo = i ? (uint64_t)pmpaddr[i - 1] << 2 : 0;
            hi = pa << 2;
        } else if (mode == 2) {                                 /* NA4 */
            lo = pa << 2;
            hi = lo + 4;
        } else {                                                /* NAPOT */
            int ones = 0;
            while (ones < 32 && ((pa >> ones) & 1)) ones++;
            /* 8 << ones bytes, at the address with those bits cleared */
            lo = ((pa >> ones) << ones) << 2;
            hi = lo + ((uint64_t)8 << ones);
        }
        if (addr >= lo && addr < hi)
            return (p == PRV_M && !(pmpcfg[i] & PMP_L)) || (pmpcfg[i] & perm);
    }
    return p == PRV_M;
}

#define MISA_VALUE ((rvc ? 0x40001105u : 0x40001101u) |    /* RV32IMAC or RV32IMA */ \
                    (smode ? 0x00140000u : 0))             /* S and U */
#define MIE_MASK   (smode ? 0x00000aaau : 0x00000888u)     /* MEIE, MTIE, MSIE [SEIE, STIE, SSIE] */

enum { CAUSE_FETCH_MISALIGNED = 0, CAUSE_FETCH_ACCESS = 1, CAUSE_ILLEGAL = 2,
       CAUSE_BREAKPOINT = 3, CAUSE_LOAD_MISALIGNED = 4, CAUSE_LOAD_ACCESS = 5,
       CAUSE_STORE_MISALIGNED = 6, CAUSE_STORE_ACCESS = 7, CAUSE_ECALL_U = 8,
       CAUSE_ECALL_M = 11, CAUSE_FETCH_PAGE = 12, CAUSE_LOAD_PAGE = 13, CAUSE_STORE_PAGE = 15 };

/* ---- A extension: the reservation made by LR.W -------------------------- */
/* Set by LR, cleared by every SC (successful or not). Nothing else clears
 * it: not a trap, not a store by this hart to the reserved word. The manual
 * allows all of that; this is the choice the core makes. */
static int      resv_valid;
static uint32_t resv_addr;
static uint32_t resv_pa;            /* the physical word, for the other harts' stores */

/* mip: the machine bits follow the devices, the supervisor bits are
 * registers. */
/* ---- the SoC's UART and GPIO (+soc=1) ----------------------------------- */
#define UART_ADDR 0x10000000u       /* TXDATA, RXDATA, DIV, CTRL */
#define GPIO_ADDR 0x10010000u       /* outputs, inputs */
static uint64_t UART_GAP = 300;     /* instructions between typed characters (+uart_gap=) */
static uint32_t    uart_div = 233, uart_ctrl, gpio_out;
static int         uart_rx = -1;    /* the byte waiting in the receiver, or -1 */
static uint32_t    uart_rx_latch;   /* RXDATA as read by the access in progress */
static const char *uart_typed = ""; /* +uart_in: what has not been typed yet */
static int         uart_line_left;  /* 1: the rest of the current line is being typed */
static uint64_t    uart_next;       /* mtime at which the next character arrives */
static int         soc_exit;        /* the program sent 0x04 */
/* +uart_idle=<n>: the other way of typing (see tb/tb_soc.v). A line is
 * typed when the last thing sent was one of the +uart_prompt characters,
 * with only spaces after it, and nothing has been sent for n instructions.
 * In this mode '^' and the character after it are a control character. */
static uint64_t    uart_idle;       /* 0: the old way */
static uint64_t    uart_idle_unasked;   /* +uart_idle_unasked: the silence before a "^~" line */
static const char *uart_prompts = ">";
static int         uart_armed;
static uint64_t    uart_fire;       /* mtime at which the armed line starts */

/* The disk: its contents as memory at DISK_ADDR, and a read-only register
 * with its size in bytes (0: there is none). */
#define DISK_ADDR     0x30000000u
#define DISK_SIZE_REG 0x10020000u
static uint8_t *disk;
static uint32_t disk_bytes;
static uint64_t disk_writes, disk_cut;  /* words written; +disk_cut (0: never) */
static long     disk_cut_block = -1;    /* +disk_cut_block (-1: every block counts) */
static int in_disk(uint32_t addr) { return soc && (uint32_t)(addr - DISK_ADDR) < disk_bytes; }

/* The video device (soc/soc_video.v, docs/SOC.md): one word per pixel of
 * which four bits exist, three read-only registers, sixteen write-only
 * palette entries of twelve bits. */
#define FB_ADDR   0x20000000u
#define VREG_ADDR 0x20020000u
#define FB_W      160u
#define FB_H      120u
#define FRAME_CYCLES 450450u        /* 858 x 525 */
#define VBLANK_AT    411840u        /* 480 lines of 858 */
static int         video = 1;       /* +video= */
static uint8_t     fb_pix[FB_W * FB_H];
static uint32_t    fb_palette[16];
static const char *frames_prefix;   /* +frames= */
static int         frames_written;
static int in_fb(uint32_t addr) { return soc && video && (uint32_t)(addr - FB_ADDR) < FB_W * FB_H * 4; }
static int in_vreg(uint32_t addr) {
    uint32_t off = addr - VREG_ADDR;
    return soc && video && (off < 12 || (off >= 0x40 && off < 0x80));
}
static void frame_dump(void) {
    char name[1024];
    if (!frames_prefix || !video) return;
    snprintf(name, sizeof name, "%s%04d.fb", frames_prefix, frames_written++);
    FILE *f = fopen(name, "w");
    if (!f) { printf("ERROR cannot write %s\n", name); return; }
    fprintf(f, "palette");
    for (int i = 0; i < 16; i++) fprintf(f, " %03x", fb_palette[i]);
    fprintf(f, "\n");
    for (uint32_t y = 0; y < FB_H; y++) {
        for (uint32_t x = 0; x < FB_W; x++) fputc("0123456789abcdef"[fb_pix[y * FB_W + x]], f);
        fputc('\n', f);
    }
    fclose(f);
}

static uint64_t mtime64(void) { return (uint64_t)mtime[1] << 32 | mtime[0]; }

/* The GPU (gpu/rtl/gpu.v in the SoC, docs/GPU.md): gpu/model/gpu_model.c behind its
 * four registers. A list is drawn the moment it is started: here the GPU
 * is never seen busy, and never stopped. It draws into the video device's
 * framebuffer and reads RAM, nothing else. */
#define GPU_ADDR 0x20040000u
static int       gpu = 1;           /* +gpu= */
static gpu_model gpu_m;
static uint32_t  gpu_list;          /* LIST as written */
static int in_gpu(uint32_t addr) { return soc && video && gpu && (uint32_t)(addr - GPU_ADDR) < 16; }
static int gpu_read(void *ctx, uint32_t addr, uint32_t *data);
static void gpu_start(void) {
    gpu_m.read = gpu_read;
    gpu_m.list = gpu_list;
    memcpy(gpu_m.fb, fb_pix, sizeof fb_pix);
    gpu_model_run(&gpu_m);
    memcpy(fb_pix, gpu_m.fb, sizeof fb_pix);
}

/* The neural engine (npu/npu.v in the SoC, docs/NPU.md, "What it computes"
 * and "Registers"), written from that description and from the model in
 * scripts/npu_test.py (class Engine), which is checked against the RTL. A
 * command is carried out the moment it is started: the engine is never
 * seen busy here, and CYCLES counts what the command takes on a bus that
 * grants at once. It reads and writes RAM, nothing else; anything else is
 * its bus error, which ends the command there. The registers are words:
 * the RTL takes all 32 bits on a write of any size, here the bytes written
 * are the bytes changed, so a program writes them as words. */
#define NPU_ADDR 0x20050000u
#define NPU_N    8
#define NPU_AW_A 10
#define NPU_AW_W 11
#define NPU_AW_O 6
enum { NPU_CTRL, NPU_CMD, NPU_MADDR, NPU_LADDR, NPU_LEN, NPU_ABASE, NPU_WBASE, NPU_K, NPU_OBASE,
       NPU_FLAGS, NPU_NT, NPU_BBASE, NPU_CYCLES, NPU_INFO };
static int      npu = 1;            /* +npu= */
static uint32_t npu_reg[16];
static uint32_t npu_status;         /* CTRL as read: done (2), error (4) */
static int8_t   npu_a[1 << NPU_AW_A][NPU_N], npu_w[1 << NPU_AW_W][NPU_N];
static int32_t  npu_o[1 << NPU_AW_O][NPU_N];
static int in_npu(uint32_t addr) { return soc && npu && (uint32_t)(addr - NPU_ADDR) < 64; }
static void npu_ram_written(uint32_t pa);
static int in_ram(uint32_t addr);
static void npu_start(void) {
    const uint32_t *r = npu_reg;
    uint32_t cmd = r[NPU_CMD] & 7;
    npu_status = 2;
    if (cmd >= 1 && cmd <= 5) {                     /* LOAD_W, LOAD_A, LOAD_O, STORE_A, STORE_O */
        uint32_t ma = r[NPU_MADDR] & ~3u, la = r[NPU_LADDR];
        for (uint32_t i = 0; i < r[NPU_LEN]; i++) {
            uint32_t addr = ma + 4 * i, word;
            if (!in_ram(addr)) { npu_status = 6; return; }
            memcpy(&word, ram + (addr - RAM_BASE), 4);
            uint32_t e = cmd == 3 || cmd == 5 ? la + i : la + 4 * i;
            uint32_t wi = e / NPU_N, lane = e % NPU_N;
            if (cmd == 1 || cmd == 2 || cmd == 4) {
                int8_t *m = cmd == 1 ? npu_w[wi % (1u << NPU_AW_W)] : npu_a[wi % (1u << NPU_AW_A)];
                lane &= ~3u;
                if (cmd == 4) {
                    word = 0;
                    for (int b = 0; b < 4; b++) word |= (uint32_t)(uint8_t)m[lane + b] << (8 * b);
                } else
                    for (int b = 0; b < 4; b++) m[lane + b] = (int8_t)(word >> (8 * b));
            } else if (cmd == 3)
                npu_o[wi % (1u << NPU_AW_O)][lane] = (int32_t)word;
            else
                word = (uint32_t)npu_o[wi % (1u << NPU_AW_O)][lane];
            if (cmd >= 4) {
                memcpy(ram + (addr - RAM_BASE), &word, 4);
                npu_ram_written(addr);
            }
            npu_reg[NPU_CYCLES] += cmd >= 4 ? 5 : 2;
        }
        return;
    }
    if (cmd == 6) {                                 /* MATMUL */
        uint32_t k = r[NPU_K], flags = r[NPU_FLAGS] & 0x1f07, shift = (flags >> 8) & 31;
        for (uint32_t t = 0; t < r[NPU_NT]; t++) {
            uint32_t acc[NPU_N][NPU_N];             /* sums wrap at 32 bits */
            const int32_t *bias = npu_o[(r[NPU_BBASE] + t) % (1u << NPU_AW_O)];
            for (int i = 0; i < NPU_N; i++)
                for (int j = 0; j < NPU_N; j++) acc[i][j] = flags & 4 ? (uint32_t)bias[j] : 0;
            for (uint32_t kk = 0; kk < k; kk++) {
                const int8_t *av = npu_a[(r[NPU_ABASE] + kk) % (1u << NPU_AW_A)];
                const int8_t *wv = npu_w[(r[NPU_WBASE] + t * k + kk) % (1u << NPU_AW_W)];
                for (int i = 0; i < NPU_N; i++)
                    for (int j = 0; j < NPU_N; j++) acc[i][j] += (uint32_t)((int32_t)av[i] * (int32_t)wv[j]);
            }
            for (int j = 0; j < NPU_N; j++) {
                uint32_t dst = r[NPU_OBASE] + t * NPU_N + (uint32_t)j;
                for (int i = 0; i < NPU_N; i++) {
                    int64_t v = (int32_t)acc[i][j];
                    if (flags & 2) { npu_o[dst % (1u << NPU_AW_O)][i] = (int32_t)v; continue; }    /* RAW */
                    if ((flags & 1) && v < 0) v = 0;                                               /* RELU */
                    if (shift) v = (v + ((int64_t)1 << (shift - 1))) >> shift;      /* rounding half up */
                    npu_a[dst % (1u << NPU_AW_A)][i] = (int8_t)(v > 127 ? 127 : v < -128 ? -128 : v);
                }
            }
            npu_reg[NPU_CYCLES] += k + 3 * NPU_N + 3;
        }
        return;
    }
    npu_status = 6;                                 /* an unknown command */
}

/* +uart_idle: a line is waiting for silence. One that starts with "^~"
 * does not need a prompt before it. */
static int uart_can_fire(void) {
    return uart_idle && !uart_line_left && *uart_typed &&
           (uart_armed || (uart_typed[0] == '^' && uart_typed[1] == '~'));
}

static uint64_t uart_fire_at(void) {
    return uart_typed[0] == '^' && uart_typed[1] == '~' ? uart_fire - uart_idle + uart_idle_unasked : uart_fire;
}

/* Characters arrive one at a time, when the receiver is empty. */
static void uart_tick(void) {
    if (uart_can_fire() && mtime64() >= uart_fire_at()) {
        if (uart_typed[0] == '^' && uart_typed[1] == '~') uart_typed += 2;
        uart_armed = 0;
        uart_line_left = 1;
        uart_next = mtime64();
    }
    while (uart_line_left && uart_rx < 0 && mtime64() >= uart_next) {
        char c = *uart_typed;
        if (c == 0 || c == '|') {
            if (c) uart_typed++;
            uart_line_left = 0;
            c = '\n';
        } else if (uart_idle && c == '^' && uart_typed[1]) {
            c = uart_typed[1];
            uart_typed += 2;
            if (c == '.') {                         /* "^." ends a line that has no newline */
                if (*uart_typed == '|') uart_typed++;
                uart_line_left = 0;
                break;
            }
            if (c == '?') c = 0x7f;                 /* "^?" is the delete key */
            else if (c != '^' && c != '|') c &= 0x1f;
        } else {
            uart_typed++;
            if (!uart_idle && (c == '~' || c == '!')) continue;     /* testbench escapes, see the header */
        }
        uart_rx = (unsigned char)c;
        uart_next = mtime64() + UART_GAP;
    }
}

static void uart_send(uint32_t c) {
    if (c == 0x04) { soc_exit = 1; return; }
    putchar((int)c);
    if (c == 0x0c) frame_dump();
    if (uart_idle) {
        if (c == 7 || (c && strchr(uart_prompts, (int)c))) uart_armed = 1;     /* the bell is always a prompt */
        else if (c != ' ') uart_armed = 0;
        uart_fire = mtime64() + uart_idle;
        return;
    }
    if (c == '>' && !uart_line_left && *uart_typed) {
        uart_line_left = 1;
        uart_next = mtime64() + UART_GAP;
    }
}

static uint32_t mip_value(void) {
    if (soc)
        return ((uint32_t)((uart_ctrl & 1) && uart_rx >= 0) << 11) | ((uint32_t)timer_known_on() << 7) |
               ((msip & 1) << 3) | mip_s;
    return ((extirq & 1) << 11) | ((uint32_t)timer_known_on() << 7) | ((msip & 1) << 3) | mip_s;
}

/* Read a CSR. Returns 0 if it does not exist or the current privilege mode
 * may not access it. */
static int csr_read(uint32_t addr, uint32_t *v) {
    if (priv < ((addr >> 8) & 3)) return 0;
    if (smode) {
        /* cycle and instret below M need the counter-enable bits. */
        if (addr == 0xc00 || addr == 0xc02 || addr == 0xc80 || addr == 0xc82) {
            uint32_t bit = 1u << (addr & 3);
            if (priv < PRV_M && !(mcounteren & bit)) return 0;
            if (priv < PRV_S && !(scounteren & bit)) return 0;
        }
        switch (addr) {
        case 0x100: *v = mstatus & SSTATUS_MASK; return 1;
        case 0x104: *v = mie & mideleg; return 1;
        case 0x105: *v = stvec; return 1;
        case 0x106: *v = scounteren; return 1;
        case 0x140: *v = sscratch; return 1;
        case 0x141: *v = sepc; return 1;
        case 0x142: *v = scause; return 1;
        case 0x143: *v = stval; return 1;
        case 0x144: *v = mip_value() & mideleg; return 1;
        case 0x180:
            if (priv == PRV_S && (mstatus & ST_TVM)) return 0;
            *v = satp; return 1;
        case 0x302: *v = medeleg; return 1;
        case 0x303: *v = mideleg; return 1;
        case 0x306: *v = mcounteren; return 1;
        }
    }
    switch (addr) {
    case 0x300: *v = smode ? mstatus : (mstatus | ST_MPP); return 1;
    case 0x301: *v = MISA_VALUE; return 1;
    case 0x304: *v = mie; return 1;
    case 0x305: *v = mtvec; return 1;
    case 0x310: *v = 0; return 1;                       /* mstatush */
    case 0x340: *v = mscratch; return 1;
    case 0x341: *v = mepc; return 1;
    case 0x342: *v = mcause; return 1;
    case 0x343: *v = mtval; return 1;
    case 0x344: *v = mip_value(); return 1;
    case 0x7a0: case 0x7a1: case 0x7a2: *v = 0; return 1; /* tselect, tdata1/2: no triggers */
    case 0x3a0: case 0x3a1: case 0x3a2: case 0x3a3: {      /* pmpcfg0-3, four entries each */
        const uint8_t *c = &pmpcfg[4 * (addr - 0x3a0)];
        *v = (uint32_t)c[0] | (uint32_t)c[1] << 8 | (uint32_t)c[2] << 16 | (uint32_t)c[3] << 24;
        return 1;
    }
    case 0xb00: case 0xc00: *v = (uint32_t)mcycle; return 1;
    case 0xb80: case 0xc80: *v = (uint32_t)(mcycle >> 32); return 1;
    case 0xb02: case 0xc02: *v = (uint32_t)minstret; return 1;
    case 0xb82: case 0xc82: *v = (uint32_t)(minstret >> 32); return 1;
    case 0xf14: *v = (uint32_t)cur; return 1;           /* mhartid */
    case 0xf11: case 0xf12: case 0xf13: case 0xf15: *v = 0; return 1;
    default:
        if (addr >= 0x3b0 && addr <= 0x3bf) { *v = pmpaddr[addr - 0x3b0]; return 1; }
        return 0;
    }
}

/* Write a CSR that exists and is not read-only, applying WARL rules. */
static void csr_write(uint32_t addr, uint32_t v) {
    if (smode) {
        switch (addr) {
        case 0x100: mstatus = (mstatus & ~SSTATUS_MASK) | (v & SSTATUS_MASK); return;
        case 0x104: mie = (mie & ~mideleg) | (v & mideleg); return;
        case 0x105: stvec = v & ~2u; return;
        case 0x106: scounteren = v & 7; return;
        case 0x140: sscratch = v; return;
        case 0x141: sepc = v & (rvc ? ~1u : ~3u); return;
        case 0x142: scause = v & 0x8000001fu; return;
        case 0x143: stval = v; return;
        case 0x144: mip_s = (mip_s & ~(mideleg & 2)) | (v & mideleg & 2); return;   /* SSIP only */
        case 0x180: satp = v & 0x803fffffu; return;         /* MODE and PPN; no ASIDs */
        case 0x302: medeleg = v & MEDELEG_MASK; return;
        case 0x303: mideleg = v & MIDELEG_MASK; return;
        case 0x306: mcounteren = v & 7; return;
        case 0x344: mip_s = v & MIDELEG_MASK; return;       /* SEIP, STIP, SSIP */
        }
    }
    switch (addr) {
    case 0x300: {
        /* MPP holds U, S or M; a write of the reserved value 2 leaves it. */
        uint32_t keep = (((v >> 11) & 3) == 2) ? ST_MPP : 0;
        uint32_t mask = MSTATUS_MASK & ~keep;
        mstatus = (mstatus & ~mask) | (v & mask);
        break;
    }
    case 0x304: mie = v & MIE_MASK; break;
    case 0x305: mtvec = v & ~2u; break;                 /* modes 0 (direct) and 1 (vectored) */
    case 0x340: mscratch = v; break;
    case 0x341: mepc = v & (rvc ? ~1u : ~3u); break;    /* IALIGN = 16 with C, else 32 */
    case 0x342: mcause = v & 0x8000001fu; break;
    case 0x343: mtval = v; break;
    case 0xb00: mcycle = (mcycle & 0xffffffff00000000ull) | v; break;
    case 0xb80: mcycle = (mcycle & 0xffffffffull) | ((uint64_t)v << 32); break;
    case 0xb02: minstret = (minstret & 0xffffffff00000000ull) | v; minstret_written = 1; break;
    case 0xb82: minstret = (minstret & 0xffffffffull) | ((uint64_t)v << 32); minstret_written = 1; break;
    case 0x3a0: case 0x3a1: case 0x3a2: case 0x3a3:
        for (int j = 0; j < 4; j++) {
            int     i = 4 * (int)(addr - 0x3a0) + j;
            uint8_t c = (uint8_t)(v >> (8 * j)) & (PMP_L | 0x18 | PMP_X | PMP_W | PMP_R);
            if (!(c & PMP_R)) c &= (uint8_t)~PMP_W;     /* W without R is reserved: W is dropped */
            if (i < PMP_ENTRIES && !(pmpcfg[i] & PMP_L)) pmpcfg[i] = c;
        }
        break;
    default:
        if (addr >= 0x3b0 && addr <= 0x3bf) {
            /* Locked entries cannot be written, nor can the address below
             * a locked TOR entry (it is that entry's lower bound). */
            int i = (int)(addr - 0x3b0);
            int next_tor_locked = i < 15 && (pmpcfg[i + 1] & PMP_L) && ((pmpcfg[i + 1] >> 3) & 3) == 1;
            if (i < PMP_ENTRIES && !(pmpcfg[i] & PMP_L) && !next_tor_locked) pmpaddr[i] = v;
        }
        break;                                          /* misa, mstatush, mip, triggers: writes ignored */
    }
}

static int in_ram(uint32_t addr) { return (uint32_t)(addr - RAM_BASE) < ram_bytes; }

/* The word of a device register, or NULL. addr is word-aligned. */
static uint32_t *other_hart_word(uint32_t addr);
static uint32_t *dev_word(uint32_t addr) {
    if (nharts > 1) {
        uint32_t *w = other_hart_word(addr);
        if (w) return w;
    }
    if (nbig && addr == KINDS_ADDR) {
        /* Read only: whatever a store left here is gone at the next look. */
        static uint32_t kinds;
        kinds = (1u << nbig) - 1;
        return &kinds;
    }
    switch (addr) {
    case MSIP_ADDR:         return &msip;
    case EXTIRQ_ADDR:       return soc ? NULL : &extirq;
    case UART_ADDR + 8:     return soc ? &uart_div : NULL;
    case UART_ADDR + 12:    return soc ? &uart_ctrl : NULL;
    case GPIO_ADDR:         return soc ? &gpio_out : NULL;
    case MTIMECMP_ADDR:     return &mtimecmp[0];
    case MTIMECMP_ADDR + 4: return &mtimecmp[1];
    case MTIME_ADDR:        return &mtime[0];
    case MTIME_ADDR + 4:    return &mtime[1];
    default:                return NULL;
    }
}

/* Is there something at this byte address: RAM or a device register? */
static int soc_special(uint32_t addr) {     /* registers that are not plain words */
    addr &= ~3u;
    return soc && (addr == UART_ADDR || addr == UART_ADDR + 4 || addr == GPIO_ADDR + 4 || addr == DISK_SIZE_REG);
}
static int mapped(uint32_t addr) {
    return in_ram(addr) || dev_word(addr & ~3u) != NULL || soc_special(addr) || in_disk(addr) ||
           in_fb(addr) || in_vreg(addr) || in_gpu(addr) || in_npu(addr);
}
static int gpu_read(void *ctx, uint32_t addr, uint32_t *data) {
    (void)ctx;
    if (!in_ram(addr)) return 1;
    memcpy(data, ram + (addr - RAM_BASE), 4);      /* the host is little-endian, as everywhere here */
    return 0;
}

/* ---- address translation (Sv32) ------------------------------------------ */
enum { ACC_FETCH = 0, ACC_LOAD = 1, ACC_STORE = 2 };

static uint32_t read_byte(uint32_t addr);

/* The privilege mode a data access is made in: with mstatus.MPRV set in
 * machine mode, the one in MPP. */
static uint32_t data_priv(void) { return (priv == PRV_M && (mstatus & ST_MPRV)) ? MPP() : priv; }

/* Translate and check one access to the byte at virtual address va, made in
 * privilege mode p. Returns -1 and the physical address, or the cause of the
 * exception: a page fault from the walk, or an access fault if the page
 * table or the byte itself is not there or PMP forbids it. */
static int xlate(uint32_t va, int acc, uint32_t p, uint32_t *pa_out) {
    static const int af[3] = { CAUSE_FETCH_ACCESS, CAUSE_LOAD_ACCESS, CAUSE_STORE_ACCESS };
    static const int pf[3] = { CAUSE_FETCH_PAGE, CAUSE_LOAD_PAGE, CAUSE_STORE_PAGE };
    static const int need[3] = { PMP_X, PMP_R, PMP_W };
    uint64_t pa = va;
    if (smode && p != PRV_M && (satp >> 31)) {
        uint64_t a = (uint64_t)(satp & 0x3fffff) << 12;
        for (int level = 1; ; level--) {
            uint64_t pte_addr = a + 4 * ((va >> (12 + 10 * level)) & 0x3ff);
            uint32_t pte = 0;
            /* The walk reads the table as supervisor mode would. */
            if (pte_addr >> 32 || !mapped((uint32_t)pte_addr) || !pmp_ok((uint32_t)pte_addr, PMP_R, PRV_S))
                return af[acc];
            for (int i = 0; i < 4; i++) pte |= read_byte((uint32_t)pte_addr + i) << (8 * i);
            int v = pte & 1, r = (pte >> 1) & 1, w = (pte >> 2) & 1, xb = (pte >> 3) & 1;
            int u = (pte >> 4) & 1, ab = (pte >> 6) & 1, d = (pte >> 7) & 1;
            if (!v || (!r && w)) return pf[acc];
            if (!r && !xb) {                                    /* pointer to the next level */
                if (level == 0 || u || ab || d) return pf[acc];
                a = (uint64_t)(pte >> 10) << 12;
                continue;
            }
            if (acc == ACC_FETCH && !xb) return pf[acc];
            if (acc == ACC_LOAD && !(r || (xb && (mstatus & ST_MXR)))) return pf[acc];
            if (acc == ACC_STORE && !w) return pf[acc];
            if (u ? (p == PRV_S && (acc == ACC_FETCH || !(mstatus & ST_SUM))) : p == PRV_U) return pf[acc];
            if (level == 1 && ((pte >> 10) & 0x3ff)) return pf[acc];    /* misaligned megapage */
            if (!ab || (acc == ACC_STORE && !d)) return pf[acc];
            pa = level ? ((uint64_t)(pte >> 20) << 22) | (va & 0x3fffff)
                       : ((uint64_t)(pte >> 10) << 12) | (va & 0xfff);
            break;
        }
    }
    /* Physical addresses have 34 bits; nothing is above 4 GiB. Only RAM can
     * be executed. */
    if (pa >> 32) return af[acc];
    if (acc == ACC_FETCH ? !in_ram((uint32_t)pa) : !mapped((uint32_t)pa)) return af[acc];
    if (!pmp_ok((uint32_t)pa, need[acc], p)) return af[acc];
    *pa_out = (uint32_t)pa;
    return -1;
}

/* A load or store of `size` bytes at addr: translate its first byte and, if
 * it crosses a word boundary, the first byte of the second word (the core
 * makes two bus requests, each translated and checked on its own). Returns
 * -1 and the physical address of each byte in pa[], or the cause, with the
 * failing address in *bad and whether the first part was fine in *second. */
static int xlate_span(uint32_t addr, uint32_t size, int acc, uint32_t pa[4], uint32_t *bad, int *second) {
    uint32_t p = data_priv(), next = (addr & ~3u) + 4, pa1 = 0, pa2 = 0;
    int cross = (addr & 3) + size > 4;
    int c = xlate(addr, acc, p, &pa1);
    *second = 0;
    if (c >= 0) { *bad = addr; return c; }
    for (uint32_t i = 0; i < size && addr + i != next; i++) pa[i] = pa1 + i;
    if (cross) {
        c = xlate(next, acc, p, &pa2);
        if (c >= 0) { *bad = next; *second = 1; return c; }
        for (uint32_t i = next - addr; i < size; i++) pa[i] = pa2 + (addr + i - next);
    }
    return -1;
}

/* Take a trap from the instruction at pc: returns where execution goes on. */
static uint32_t pc = RAM_BASE;
static uint32_t take_trap(uint32_t cause, int irq, uint32_t tval) {
    uint32_t code = cause | (irq ? 0x80000000u : 0);
    if (smode && priv != PRV_M && (((irq ? mideleg : medeleg) >> cause) & 1)) {
        sepc = pc; scause = code; stval = tval;
        mstatus = (mstatus & ~(ST_SPIE | ST_SIE | ST_SPP)) |
                  ((mstatus & ST_SIE) ? ST_SPIE : 0) | (priv == PRV_S ? ST_SPP : 0);
        priv = PRV_S;
        return (stvec & ~3u) + ((irq && (stvec & 1)) ? 4 * cause : 0);
    }
    mepc = pc; mcause = code; mtval = tval;
    mstatus = (mstatus & ~(ST_MPIE | ST_MIE | ST_MPP)) |
              ((mstatus & ST_MIE) ? ST_MPIE : 0) | (smode ? priv << 11 : 0);
    priv = PRV_M;
    return (mtvec & ~3u) + ((irq && (mtvec & 1)) ? 4 * cause : 0);  /* exceptions always go to BASE */
}

/* The interrupts that would be taken now, as a mask in mip's layout:
 * pending, enabled in mie, and enabled for the current privilege mode.
 * Those not delegated go to machine mode and are enabled below it, and in
 * it when mstatus.MIE is set; delegated ones go to supervisor mode and are
 * enabled in user mode, and in supervisor mode when mstatus.SIE is set.
 * `pend` is mip, or what mip might be (see the timer in the header). */
static uint32_t irq_takeable(uint32_t pend) {
    uint32_t en = pend & mie;
    uint32_t m = en & ~mideleg, s = en & mideleg;
    if (priv == PRV_M && !(mstatus & ST_MIE)) m = 0;
    if (priv == PRV_M || (priv == PRV_S && !(mstatus & ST_SIE))) s = 0;
    return m | s;
}

/* ---- several harts --------------------------------------------------------- */
/* The variables above are the state of hart `cur`; the others' are kept
 * here and exchanged when another hart makes a step. */
static int irq_missed;                  /* this hart's lines on which a due interrupt was not taken */
#define HART_STATE(F) \
    F(x) F(priv) F(mstatus) F(mie) F(mtvec) F(mscratch) F(mepc) F(mcause) F(mtval) \
    F(medeleg) F(mideleg) F(mip_s) F(stvec) F(sscratch) F(sepc) F(scause) F(stval) F(satp) \
    F(scounteren) F(mcounteren) F(mcycle) F(minstret) F(msip) F(extirq) F(mtimecmp) \
    F(pmpcfg) F(pmpaddr) F(resv_valid) F(resv_addr) F(resv_pa) F(pc) F(irq_missed)
static struct hart {
    uint32_t x[32], priv, mstatus, mie, mtvec, mscratch, mepc, mcause, mtval;
    uint32_t medeleg, mideleg, mip_s, stvec, sscratch, sepc, scause, stval, satp;
    uint32_t scounteren, mcounteren;
    uint64_t mcycle, minstret;
    uint32_t msip, extirq, mtimecmp[2];
    uint8_t  pmpcfg[16];
    uint32_t pmpaddr[16];
    int      resv_valid;
    uint32_t resv_addr, resv_pa, pc;
    int      irq_missed;
} harts[MAX_HARTS];
static void hart_save(int k) {
#define F(f) memcpy(&harts[k].f, &f, sizeof f);
    HART_STATE(F)
#undef F
}
static void hart_switch(int k) {
    if (k == cur) return;
    hart_save(cur);
#define F(f) memcpy(&f, &harts[k].f, sizeof f);
    HART_STATE(F)
#undef F
    cur = k;
}
/* The per-hart device registers of a hart other than `cur` (its own are
 * the variables, at the same addresses as with one hart plus its number
 * times the register's size), or NULL. */
static uint32_t *hart_word(uint32_t addr, int *hart) {
    uint32_t h;
    if ((h = (addr - MSIP_ADDR) / 4) < (uint32_t)nharts) { *hart = (int)h; return &harts[h].msip; }
    if ((h = (addr - MTIMECMP_ADDR) / 8) < (uint32_t)nharts) {
        *hart = (int)h; return &harts[h].mtimecmp[((addr - MTIMECMP_ADDR) / 4) & 1];
    }
    if (!soc && (h = (addr - EXTIRQ_ADDR) / 4) < (uint32_t)nharts) { *hart = (int)h; return &harts[h].extirq; }
    return NULL;
}
static uint32_t *other_hart_word(uint32_t addr) {
    int h = 0;
    uint32_t *w = hart_word(addr, &h);
    if (!w) return NULL;
    if (h != cur) return w;
    /* This hart's own: the variables. */
    if (w == &harts[h].msip) return &msip;
    if (w == &harts[h].extirq) return &extirq;
    return &mtimecmp[w - harts[h].mtimecmp];
}
static void other_harts_one_bit(void) {
    for (int h = 0; h < nharts; h++) { harts[h].msip &= 1; harts[h].extirq &= 1; }
}
/* ---- store buffers (+tso=1) ------------------------------------------------ */
#define TSO_BYTES 256                   /* bytes of stores a hart may have in its buffer */
static int tso;                         /* +tso=1 */
static int tso_push, tso_pushed;        /* this step's store goes into the buffer; it has */
static const char *tso_error;
static struct tso_byte { uint32_t addr; uint8_t v; uint64_t step; } tso_buf[MAX_HARTS][TSO_BYTES];
static int tso_n[MAX_HARTS];            /* bytes in each hart's buffer, oldest first */
static uint64_t tso_step;               /* a number for each step, to tell one store's bytes from the next's */

/* A store by this hart to RAM ends the other harts' reservations of the word. */
static void end_reservations(uint32_t pa) {
    for (int h = 0; h < nharts; h++)
        if (h != cur && harts[h].resv_valid && ((harts[h].resv_pa ^ pa) & ~3u) == 0)
            harts[h].resv_valid = 0;
}

/* The neural engine wrote a word of RAM: every hart's reservation of it
 * ends (in the RTL its write is shown to the cores as another core's). */
static void npu_ram_written(uint32_t pa) {
    if (resv_valid && ((resv_pa ^ pa) & ~3u) == 0) resv_valid = 0;
    end_reservations(pa);
}

static uint32_t read_byte(uint32_t addr) {          /* addr is physical and mapped */
    if (in_ram(addr)) {
        /* The youngest store to this byte in the hart's own buffer, if any. */
        for (int i = tso_n[cur] - 1; i >= 0; i--)
            if (tso_buf[cur][i].addr == addr) return tso_buf[cur][i].v;
        return ram[addr - RAM_BASE];
    }
    if (in_disk(addr)) return disk[addr - DISK_ADDR];
    if (in_fb(addr)) return (addr & 3) ? 0 : fb_pix[(addr - FB_ADDR) >> 2];
    if (in_vreg(addr)) {
        uint32_t w = 0;
        switch ((addr - VREG_ADDR) >> 2) {
        case 0: w = (uint32_t)((mtime64() + FRAME_CYCLES - VBLANK_AT) / FRAME_CYCLES); break;
        case 1: w = mtime64() % FRAME_CYCLES >= VBLANK_AT; break;
        case 2: w = FB_H << 16 | FB_W; break;
        }
        return (w >> (8 * (addr & 3))) & 0xff;              /* the palette reads as 0 */
    }
    if (in_gpu(addr)) {
        uint32_t w = 0;
        switch ((addr - GPU_ADDR) >> 2) {
        case 0: w = gpu_m.ctrl; break;
        case 1: w = gpu_list & ~3u; break;
        case 2: w = gpu_m.pc; break;
        case 3: w = gpu_m.count; break;
        }
        return (w >> (8 * (addr & 3))) & 0xff;
    }
    if (in_npu(addr)) {
        uint32_t i = (addr - NPU_ADDR) >> 2;
        uint32_t w = i == NPU_CTRL ? npu_status :
                     i == NPU_INFO ? (uint32_t)NPU_AW_O << 24 | NPU_AW_W << 16 | NPU_AW_A << 8 | NPU_N :
                     i > NPU_INFO  ? 0 : npu_reg[i];
        return (w >> (8 * (addr & 3))) & 0xff;
    }
    if (soc_special(addr)) {
        uint32_t w = 0;
        if ((addr & ~3u) == DISK_SIZE_REG) w = disk_bytes;
        if ((addr & ~3u) == GPIO_ADDR + 4) w = 2;           /* the buttons, as tb/tb_soc.v holds them */
        if ((addr & ~3u) == UART_ADDR + 4) {
            /* RXDATA: reading its low byte takes the received byte; the
             * other bytes of the same access see the value it had. */
            if ((addr & 3) == 0) {
                uart_rx_latch = uart_rx < 0 ? 0x80000000u : (uint32_t)uart_rx;
                uart_rx = -1;
            }
            w = uart_rx_latch;
        }
        return (w >> (8 * (addr & 3))) & 0xff;              /* TXDATA: never busy */
    }
    return (*dev_word(addr & ~3u) >> (8 * (addr & 3))) & 0xff;
}

static void write_byte(uint32_t addr, uint32_t v) { /* addr is mapped */
    if (tso && tso_push && !in_ram(addr)) tso_error = "a store said to go into the store buffer is not to RAM";
    if (in_ram(addr)) {
        if (tso && tso_push) {
            if (tso_n[cur] == TSO_BYTES) { tso_error = "more stores in a store buffer than the model has room for"; return; }
            tso_buf[cur][tso_n[cur]].addr = addr;
            tso_buf[cur][tso_n[cur]].v = (uint8_t)v;
            tso_buf[cur][tso_n[cur]].step = tso_step;
            tso_n[cur]++;
            tso_pushed = 1;
            return;
        }
        if (tso && tso_n[cur] != 0) tso_error = "a store written to memory past the hart's store buffer";
        ram[addr - RAM_BASE] = (uint8_t)v;
        if (nharts > 1) end_reservations(addr);
        return;
    }
    if (in_disk(addr)) {
        disk[addr - DISK_ADDR] = (uint8_t)v;
        if ((addr & 3) == 0 && (disk_cut_block < 0 || (long)((addr - DISK_ADDR) >> 10) == disk_cut_block))
            disk_writes++;
        return;
    }
    if (in_fb(addr)) {
        if ((addr & 3) == 0) fb_pix[(addr - FB_ADDR) >> 2] = v & 15;
        return;
    }
    if (in_vreg(addr)) {
        uint32_t off = addr - VREG_ADDR;
        if (off >= 0x40) {
            uint32_t *w = &fb_palette[(off - 0x40) >> 2];
            int sh = 8 * (addr & 3);
            *w = (*w & ~(0xffu << sh)) | ((v & 0xff) << sh);
            *w &= 0xfff;
        }
        return;
    }
    if (in_gpu(addr)) {
        uint32_t off = addr - GPU_ADDR;
        int sh = 8 * (addr & 3);
        if (off == 0 && (v & 3) == 1) gpu_start();          /* CTRL is its low byte */
        if (off >= 4 && off < 8) gpu_list = (gpu_list & ~(0xffu << sh)) | ((v & 0xff) << sh);
        return;
    }
    if (in_npu(addr)) {
        uint32_t i = (addr - NPU_ADDR) >> 2;
        int sh = 8 * (addr & 3);
        if (i == NPU_CTRL) { if (sh == 0 && (v & 1)) npu_start(); }
        else if (i == NPU_CYCLES) npu_reg[i] = 0;               /* any write clears it */
        else if (i < NPU_CYCLES) {
            npu_reg[i] = (npu_reg[i] & ~(0xffu << sh)) | ((v & 0xff) << sh);
            if (i == NPU_CMD) npu_reg[i] &= 7;
            if (i == NPU_FLAGS) npu_reg[i] &= 0x1f07;
        }
        return;
    }
    if (soc_special(addr)) {
        if (addr == UART_ADDR) uart_send(v & 0xff);
        return;                                     /* RXDATA and the inputs: read only */
    }
    uint32_t *w = dev_word(addr & ~3u);
    int sh = 8 * (addr & 3);
    if (w == &mtime[0] || w == &mtime[1]) mtime_written = 1;
    *w = (*w & ~(0xffu << sh)) | ((v & 0xff) << sh);
    msip &= 1; extirq &= 1;                         /* one-bit registers */
    if (nharts > 1) other_harts_one_bit();
    uart_div &= 0xffff; uart_ctrl &= 1; gpio_out &= 0x3f;
}

static uint32_t sext(uint32_t v, int bits) {
    uint32_t m = 1u << (bits - 1);
    return (v ^ m) - m;
}

/* ---- C extension -------------------------------------------------------- */
/* The 32-bit instruction a 16-bit one stands for, or 0 if it is not an
 * instruction (0 is itself illegal as a 32-bit word). RV32C without F and D.
 * Written from the instruction listings of the manual's "C" chapter. */
#define BIT(v, n)       (((v) >> (n)) & 1u)
#define BITS(v, hi, lo) (((v) >> (lo)) & ((1u << ((hi) - (lo) + 1)) - 1))
static uint32_t enc_i(uint32_t imm, uint32_t rs1, uint32_t f3, uint32_t rd, uint32_t op) {
    return (imm & 0xfff) << 20 | rs1 << 15 | f3 << 12 | rd << 7 | op;
}
static uint32_t enc_s(uint32_t imm, uint32_t rs2, uint32_t rs1, uint32_t f3) {
    return BITS(imm, 11, 5) << 25 | rs2 << 20 | rs1 << 15 | f3 << 12 | BITS(imm, 4, 0) << 7 | 0x23;
}
static uint32_t enc_r(uint32_t f7, uint32_t rs2, uint32_t rs1, uint32_t f3, uint32_t rd) {
    return f7 << 25 | rs2 << 20 | rs1 << 15 | f3 << 12 | rd << 7 | 0x33;
}
static uint32_t enc_j(uint32_t imm, uint32_t rd) {
    return BIT(imm, 20) << 31 | BITS(imm, 10, 1) << 21 | BIT(imm, 11) << 20 | BITS(imm, 19, 12) << 12 | rd << 7 | 0x6f;
}
static uint32_t enc_b(uint32_t imm, uint32_t rs1, uint32_t f3) {
    return BIT(imm, 12) << 31 | BITS(imm, 10, 5) << 25 | rs1 << 15 | f3 << 12 | BITS(imm, 4, 1) << 8 | BIT(imm, 11) << 7 | 0x63;
}
static uint32_t sext(uint32_t v, int bits);

static uint32_t expand_c(uint32_t c) {
    uint32_t quadrant = c & 3, f3 = BITS(c, 15, 13);
    uint32_t r = BITS(c, 11, 7), r2 = BITS(c, 6, 2);            /* full register fields */
    uint32_t ra = 8 + BITS(c, 9, 7), rb = 8 + BITS(c, 4, 2);    /* the three-bit ones: x8-x15 */
    uint32_t imm6 = sext(BIT(c, 12) << 5 | BITS(c, 6, 2), 6);
    uint32_t off_j = sext(BIT(c, 12) << 11 | BIT(c, 11) << 4 | BITS(c, 10, 9) << 8 | BIT(c, 8) << 10 |
                          BIT(c, 7) << 6 | BIT(c, 6) << 7 | BITS(c, 5, 3) << 1 | BIT(c, 2) << 5, 12);
    uint32_t off_b = sext(BIT(c, 12) << 8 | BITS(c, 11, 10) << 3 | BITS(c, 6, 5) << 6 |
                          BITS(c, 4, 3) << 1 | BIT(c, 2) << 5, 9);
    uint32_t uimm;

    if (quadrant == 0) {
        uint32_t off_w = BITS(c, 12, 10) << 3 | BIT(c, 6) << 2 | BIT(c, 5) << 6;
        switch (f3) {
        case 0:                                                 /* C.ADDI4SPN */
            uimm = BITS(c, 12, 11) << 4 | BITS(c, 10, 7) << 6 | BIT(c, 6) << 2 | BIT(c, 5) << 3;
            return uimm ? enc_i(uimm, 2, 0, rb, 0x13) : 0;
        case 2: return enc_i(off_w, ra, 2, rb, 0x03);           /* C.LW */
        case 6: return enc_s(off_w, rb, ra, 2);                 /* C.SW */
        default: return 0;                                      /* reserved, C.FLD, C.FLW, C.FSD, C.FSW */
        }
    }
    if (quadrant == 1) {
        switch (f3) {
        case 0: return enc_i(imm6, r, 0, r, 0x13);              /* C.NOP, C.ADDI */
        case 1: return enc_j(off_j, 1);                         /* C.JAL (RV32 only) */
        case 2: return enc_i(imm6, 0, 0, r, 0x13);              /* C.LI */
        case 3:
            if (r == 2) {                                       /* C.ADDI16SP */
                uint32_t v = sext(BIT(c, 12) << 9 | BIT(c, 6) << 4 | BIT(c, 5) << 6 |
                                  BITS(c, 4, 3) << 7 | BIT(c, 2) << 5, 10);
                return v ? enc_i(v, 2, 0, 2, 0x13) : 0;
            }
            return imm6 ? ((imm6 & 0xfffff) << 12 | r << 7 | 0x37) : 0;    /* C.LUI */
        case 4:
            switch (BITS(c, 11, 10)) {
            case 0: return BIT(c, 12) ? 0 : enc_i(r2, ra, 5, ra, 0x13);             /* C.SRLI */
            case 1: return BIT(c, 12) ? 0 : enc_i(0x400 | r2, ra, 5, ra, 0x13);     /* C.SRAI */
            case 2: return enc_i(imm6, ra, 7, ra, 0x13);                            /* C.ANDI */
            default:
                if (BIT(c, 12)) return 0;                       /* C.SUBW, C.ADDW: RV64; rest reserved */
                switch (BITS(c, 6, 5)) {
                case 0: return enc_r(0x20, rb, ra, 0, ra);      /* C.SUB */
                case 1: return enc_r(0x00, rb, ra, 4, ra);      /* C.XOR */
                case 2: return enc_r(0x00, rb, ra, 6, ra);      /* C.OR  */
                default: return enc_r(0x00, rb, ra, 7, ra);     /* C.AND */
                }
            }
        case 5: return enc_j(off_j, 0);                         /* C.J */
        case 6: return enc_b(off_b, ra, 0);                     /* C.BEQZ */
        default: return enc_b(off_b, ra, 1);                    /* C.BNEZ */
        }
    }
    switch (f3) {                                               /* quadrant 2 */
    case 0: return BIT(c, 12) ? 0 : enc_i(r2, r, 1, r, 0x13);   /* C.SLLI */
    case 2:                                                     /* C.LWSP */
        uimm = BIT(c, 12) << 5 | BITS(c, 6, 4) << 2 | BITS(c, 3, 2) << 6;
        return r ? enc_i(uimm, 2, 2, r, 0x03) : 0;
    case 4:
        if (!BIT(c, 12)) {
            if (r2 == 0) return r ? enc_i(0, r, 0, 0, 0x67) : 0;    /* C.JR */
            return enc_r(0, r2, 0, 0, r);                       /* C.MV */
        }
        if (r2 == 0) return r ? enc_i(0, r, 0, 1, 0x67)         /* C.JALR */
                              : 0x00100073;                     /* C.EBREAK */
        return enc_r(0, r2, r, 0, r);                           /* C.ADD */
    case 6:                                                     /* C.SWSP */
        uimm = BITS(c, 12, 9) << 2 | BITS(c, 8, 7) << 6;
        return enc_s(uimm, r2, 2, 2);
    default: return 0;                                          /* C.FLDSP, C.FLWSP, C.FSDSP, C.FSWSP */
    }
}

static const char *arg_val(int argc, char **argv, const char *key) {
    size_t n = strlen(key);
    for (int i = 1; i < argc; i++)
        if (strncmp(argv[i], key, n) == 0) return argv[i] + n;
    return NULL;
}

int main(int argc, char **argv) {
    const char *hex    = arg_val(argc, argv, "+hex=");
    const char *th     = arg_val(argc, argv, "+tohost=");
    const char *mc     = arg_val(argc, argv, "+max_cycles=");
    const char *trname = arg_val(argc, argv, "+trace=");
    const char *irqname = arg_val(argc, argv, "+irqlog=");
    const char *rvcarg  = arg_val(argc, argv, "+rvc=");
    const char *smarg   = arg_val(argc, argv, "+smode=");
    if (rvcarg) rvc = atoi(rvcarg) != 0;
    if (smarg) smode = atoi(smarg) != 0;
    const char *socarg = arg_val(argc, argv, "+soc=");
    const char *ramarg = arg_val(argc, argv, "+ram=");
    const char *typed  = arg_val(argc, argv, "+uart_in=");
    if (socarg) soc = atoi(socarg) != 0;
    if (ramarg) ram_bytes = (uint32_t)strtoul(ramarg, NULL, 0) & ~3u;
    if (typed) uart_typed = typed;
    const char *videoarg = arg_val(argc, argv, "+video=");
    if (videoarg) video = atoi(videoarg) != 0;
    const char *gpuarg = arg_val(argc, argv, "+gpu=");
    if (gpuarg) gpu = atoi(gpuarg) != 0;
    /* +gpu2=1: GPU v2's commands are there (TRI_VERTS, TRI_PERSP), as in an RTL built with gpu/rtl/gpu2.v. */
    const char *gpu2arg = arg_val(argc, argv, "+gpu2=");
    if (gpu2arg) gpu_m.v2 = atoi(gpu2arg) ? 2 : 0;
    const char *npuarg = arg_val(argc, argv, "+npu=");
    if (npuarg) npu = atoi(npuarg) != 0;
    frames_prefix = arg_val(argc, argv, "+frames=");
    const char *gaparg = arg_val(argc, argv, "+uart_gap=");
    if (gaparg) UART_GAP = strtoull(gaparg, NULL, 10);
    const char *idlearg = arg_val(argc, argv, "+uart_idle=");
    const char *promptarg = arg_val(argc, argv, "+uart_prompt=");
    if (idlearg) uart_idle = uart_idle_unasked = strtoull(idlearg, NULL, 10);
    const char *idle2arg = arg_val(argc, argv, "+uart_idle_unasked=");
    if (idle2arg) uart_idle_unasked = strtoull(idle2arg, NULL, 10);
    if (promptarg) uart_prompts = promptarg;
    const char *diskname = arg_val(argc, argv, "+disk=");
    const char *diskout  = arg_val(argc, argv, "+disk_out=");
    const char *cutarg = arg_val(argc, argv, "+disk_cut=");
    if (cutarg) disk_cut = strtoull(cutarg, NULL, 10);
    const char *cutblock = arg_val(argc, argv, "+disk_cut_block=");
    if (cutblock) disk_cut_block = strtol(cutblock, NULL, 10);
    if (diskname) {
        FILE *df = fopen(diskname, "rb");
        long len = 0;
        if (!df || fseek(df, 0, SEEK_END) != 0 || (len = ftell(df)) <= 0 || len > (64l << 20) ||
            fseek(df, 0, SEEK_SET) != 0 || !(disk = malloc((size_t)len)) ||
            fread(disk, 1, (size_t)len, df) != (size_t)len) {
            printf("RESULT ERROR cannot read disk %s\n", diskname); return 0;
        }
        fclose(df);
        disk_bytes = (uint32_t)len & ~1023u;
    }
    if (ram_bytes == 0 || ram_bytes > (1u << 30) || !(ram = calloc(ram_bytes, 1))) {
        printf("RESULT ERROR bad +ram\n"); return 0;
    }
    const char *hartsarg = arg_val(argc, argv, "+harts=");
    const char *ordername = arg_val(argc, argv, "+order=");
    const char *ilarg = arg_val(argc, argv, "+interleave=");
    FILE *order = NULL;
    uint64_t il_state = 0x9e3779b97f4a7c15ull ^ (ilarg ? strtoull(ilarg, NULL, 0) * 0xbf58476d1ce4e5b9ull : 0);
    int il_left = 0, il_hart = 0;
    if (hartsarg) nharts = atoi(hartsarg);
    if (nharts < 1 || nharts > MAX_HARTS) { printf("RESULT ERROR bad +harts\n"); return 0; }
    const char *bigarg = arg_val(argc, argv, "+big=");
    if (bigarg) nbig = atoi(bigarg);
    if (nbig < 0 || nbig > nharts) { printf("RESULT ERROR bad +big\n"); return 0; }
    if (nharts > 1 && ordername && !(order = fopen(ordername, "r"))) {
        printf("RESULT ERROR cannot open order %s\n", ordername); return 0;
    }
    const char *tsoarg = arg_val(argc, argv, "+tso=");
    tso = tsoarg && atoi(tsoarg) != 0;
    if (tso && !order) { printf("RESULT ERROR +tso=1 needs +harts (2 or more) and +order\n"); return 0; }
    for (int k = 0; k < nharts; k++) hart_save(k);  /* every hart starts as the one does */
    uint32_t tohost = th ? (uint32_t)strtoul(th, NULL, 16) : 0xffffffffu;
    uint64_t max_insns = mc ? strtoull(mc, NULL, 10) : 2000000ull;
    mtime_limit = max_insns;
    FILE *tr = NULL;

    if (!hex) { printf("RESULT ERROR missing +hex=<file>\n"); return 0; }
    FILE *f = fopen(hex, "r");
    if (!f) { printf("RESULT ERROR cannot open %s\n", hex); return 0; }
    {
        uint32_t w, i = 0;
        while (i < ram_bytes / 4 && fscanf(f, "%x", &w) == 1) {
            ram[4*i] = (uint8_t)w; ram[4*i+1] = (uint8_t)(w >> 8);
            ram[4*i+2] = (uint8_t)(w >> 16); ram[4*i+3] = (uint8_t)(w >> 24);
            i++;
        }
        fclose(f);
    }
    if (trname && !(tr = fopen(trname, "w"))) {
        printf("RESULT ERROR cannot open trace %s\n", trname); return 0;
    }

    /* The interrupt log, in file order (which is time order). */
    struct irq_event { char kind; uint64_t n; int line, hart; } *ev = NULL;
    size_t ev_n = 0, ev_i = 0;
    if (irqname) {
        FILE *lf = fopen(irqname, "r");
        char kind; unsigned long long cnt; size_t cap = 0;
        if (!lf) { printf("RESULT ERROR cannot open interrupt log %s\n", irqname); return 0; }
        while (fscanf(lf, " %c %llu", &kind, &cnt) == 2) {
            int line = 0, hart = 0;
            if (kind == 'R' && fscanf(lf, "%d", &line) != 1) break;
            if (kind == 'R' && nharts > 1 && (fscanf(lf, "%d", &hart) != 1 || hart < 0 || hart >= nharts)) break;
            if (ev_n == cap) {
                cap = cap ? 2 * cap : 256;
                ev = realloc(ev, cap * sizeof *ev);
                if (!ev) { printf("RESULT ERROR out of memory\n"); return 0; }
            }
            ev[ev_n].kind = kind; ev[ev_n].n = cnt; ev[ev_n].line = line; ev[ev_n].hart = hart; ev_n++;
        }
        fclose(lf);
    }
    const char *irq_error = NULL;

    uint64_t n = 0;                       /* trace lines so far (retired + trapped) */
    for (;; n++) {
        /* Which hart makes this step. */
        if (nharts > 1) {
            int k;
            if (order) {
                int ch, bad = 0;
                if (tso && tso_push && !tso_pushed && !tso_error)
                    tso_error = "a step said to put a store into the store buffer stored nothing";
                if (tso_error) {
                    printf("RESULT ERROR %s (before trace line %llu)\n", tso_error, (unsigned long long)n + 1);
                    break;
                }
                tso_push = tso_pushed = 0;
                tso_step++;
                for (;;) {
                    char what = 0;
                    if (fscanf(order, "%d", &k) != 1 || k < 0 || k >= nharts) { bad = 1; break; }
                    while ((ch = fgetc(order)) != EOF && ch != '\n')
                        if (tso && (ch == 's' || ch == 'w')) what = (char)ch;
                    if (what == 's') tso_push = 1;
                    if (what != 'w') break;
                    /* The oldest store of hart k's buffer is written. */
                    if (tso_n[k] == 0) { bad = 2; break; }
                    hart_switch(k);
                    int cnt = 0;
                    while (cnt < tso_n[k] && tso_buf[k][cnt].step == tso_buf[k][0].step) {
                        ram[tso_buf[k][cnt].addr - RAM_BASE] = tso_buf[k][cnt].v;
                        end_reservations(tso_buf[k][cnt].addr);
                        cnt++;
                    }
                    memmove(&tso_buf[k][0], &tso_buf[k][cnt], (size_t)(tso_n[k] - cnt) * sizeof tso_buf[k][0]);
                    tso_n[k] -= cnt;
                }
                if (bad) {
                    printf(bad == 1 ? "RESULT ERROR the order ends or is not a hart at trace line %llu\n"
                                    : "RESULT ERROR the order writes a store from an empty store buffer before trace line %llu\n",
                           (unsigned long long)n + 1);
                    break;
                }
            } else if (ilarg) {
                if (il_left == 0) {
                    il_state ^= il_state << 13; il_state ^= il_state >> 7; il_state ^= il_state << 17;
                    il_hart = (int)((il_state >> 20) % (uint64_t)nharts);
                    il_left = 1 + (int)((il_state >> 40) & 15);
                }
                il_left--;
                k = il_hart;
            } else {
                k = (int)(n % (uint64_t)nharts);
            }
            hart_switch(k);
        }
        /* Fetch. pc is even; without C it is a multiple of four (misaligned
         * targets trap at the jump). The instruction is one 16-bit parcel,
         * or two if the low bits of the first are 11; the second may lie in
         * the next word, and fetching it can fail separately. `raw` is the
         * instruction as fetched, `insn` what is executed (the expansion of
         * a compressed instruction). */
        uint32_t fpa = 0, fpa2 = 0;
        int      fetch_cause = xlate(pc, ACC_FETCH, priv, &fpa);    /* -1: fetched */
        uint32_t fetch_bad = pc;        /* the address that could not be fetched */
        uint32_t raw = 0, insn = 0, len = 4;
        int      c_illegal = 0;
        if (fetch_cause < 0) {
            raw = read_byte(fpa) | read_byte(fpa + 1) << 8;
            if (rvc && (raw & 3) != 3) {
                len = 2;
                insn = expand_c(raw);
                c_illegal = insn == 0;
            } else if ((fetch_cause = xlate(pc + 2, ACC_FETCH, priv, &fpa2)) < 0) {
                raw |= read_byte(fpa2) << 16 | read_byte(fpa2 + 1) << 24;
                insn = raw;
            } else {
                fetch_bad = pc + 2; raw = 0;
            }
        }
        uint32_t opcode = insn & 0x7f, rd = (insn >> 7) & 31, f3 = (insn >> 12) & 7;
        uint32_t rs1 = (insn >> 15) & 31, rs2 = (insn >> 20) & 31, f7 = insn >> 25;
        uint32_t a = x[rs1], b = x[rs2];
        uint32_t imm_i = sext(insn >> 20, 12);
        uint32_t imm_s = sext((f7 << 5) | rd, 12);
        uint32_t imm_b = sext(((insn >> 31) << 12) | (((insn >> 7) & 1) << 11) |
                              (((insn >> 25) & 0x3f) << 5) | (((insn >> 8) & 0xf) << 1), 13);
        uint32_t imm_u = insn & 0xfffff000u;
        uint32_t imm_j = sext(((insn >> 31) << 20) | (((insn >> 12) & 0xff) << 12) |
                              (((insn >> 20) & 1) << 11) | (((insn >> 21) & 0x3ff) << 1), 21);

        /* trap: -1 = none, otherwise the exception cause; tval goes to mtval */
        int      trap = -1, wr_rd = 0;
        uint32_t tval = 0;
        uint32_t rdv = 0, npc = pc + len;
        uint32_t maddr = 0, rmask = 0, wmask = 0, mrdata = 0, mwdata = 0;
        int      csr_wen = 0;
        uint32_t csr_addr = 0, csr_wdata = 0;

        mcycle++;                       /* not comparable with the RTL: it counts instructions here */
        if ((!soc || n % (uint64_t)nharts == 0) && ++mtime[0] == 0) mtime[1]++;  /* nor is this */
        minstret_written = 0;
        if (soc) {
            uart_tick();
            if (soc_exit) {
                if (disk) printf("RESULT EXIT leds=%02x disk_writes=%llu cycles=%llu\n", gpio_out,
                                 (unsigned long long)disk_writes, (unsigned long long)n);
                else printf("RESULT EXIT leds=%02x cycles=%llu\n", gpio_out, (unsigned long long)n);
                break;
            }
            if (disk_cut && disk_writes >= disk_cut) {
                printf("\nRESULT TIMEOUT power cut after %llu disk writes, cycles=%llu\n",
                       (unsigned long long)disk_writes, (unsigned long long)n);
                break;
            }
        }

        /* ---- interrupts: apply the log up to this trace line ---- */
        {
            int take = 0;
            while (ev_i < ev_n && ev[ev_i].n <= n) {
                if (ev[ev_i].kind == 'R') {
                    if (ev[ev_i].hart != cur) {
                        struct hart *h = &harts[ev[ev_i].hart];
                        if (ev[ev_i].line == 0) h->msip = 1;
                        else if (ev[ev_i].line == 1) h->mtimecmp[0] = h->mtimecmp[1] = 0;
                        else h->extirq = 1;
                    }
                    else if (ev[ev_i].line == 0) msip = 1;
                    else if (ev[ev_i].line == 1) mtimecmp[0] = mtimecmp[1] = 0;
                    else extirq = 1;
                    ev_i++;
                } else if (ev[ev_i].n < n || take) {
                    irq_error = "interrupt log does not follow the trace";
                    break;
                } else {
                    take = 1;
                    ev_i++;
                }
            }
            /* What is certainly due, and what may be taken: the same, plus
             * the timer while the model cannot tell whether it has expired. */
            uint32_t due = irq_takeable(mip_value());
            uint32_t may = irq_takeable(mip_value() | (timer_known_off() ? 0 : 0x080));
            /* Without a log there is no core to follow: an interrupt is
             * taken as soon as it is due. (Only the supervisor interrupts
             * can become due then; the others need the testbench.) */
            if (!irqname && due) take = 1;
            if (!irq_error && take) {
                /* The manual's order: MEI, MSI, MTI, SEI, SSI, STI. */
                static const uint32_t order[6] = { 11, 3, 7, 9, 1, 5 };
                uint32_t cause = 0;
                for (int k = 0; k < 6 && !cause; k++)
                    if ((may >> order[k]) & 1) cause = order[k];
                if (!cause)
                    irq_error = irq_takeable(~0u) ? "interrupt taken but none is pending and enabled"
                                                  : "interrupt taken while interrupts are disabled";
                if (!irq_error) {
                    npc = take_trap(cause, 1, 0);
                    if (tr && nharts > 1) fprintf(tr, "%d ", cur);
                    if (tr)
                        fprintf(tr, "%08x 00000000 00 00000000 00000000 0 0 00000000 00000000 %08x 1 %08x 00000000 0 000 00000000\n",
                                pc, npc, 0x80000000u | cause);
                    if (n >= max_insns) { printf("RESULT TIMEOUT cycles=%llu\n", (unsigned long long)n); break; }
                    pc = npc;
                    irq_missed = 0;
                    continue;
                }
            } else if (!irq_error && due) {
                if (++irq_missed >= IRQ_MAX_LATENCY)
                    irq_error = "an interrupt that is pending and enabled was not taken";
            } else {
                irq_missed = 0;
            }
            if (irq_error) {
                printf("RESULT ERROR %s, at trace line %llu pc=%08x\n", irq_error,
                       (unsigned long long)n + 1, pc);
                break;
            }
        }

#define TRAP(c, v) do { trap = (c); tval = (v); } while (0)
#define ILLEGAL()  TRAP(CAUSE_ILLEGAL, raw)

        if (fetch_cause >= 0) { TRAP(fetch_cause, fetch_bad); goto done; }
        if (c_illegal) { ILLEGAL(); goto done; }

        switch (opcode) {
        case 0x37: rdv = imm_u; wr_rd = 1; break;                       /* LUI   */
        case 0x17: rdv = pc + imm_u; wr_rd = 1; break;                  /* AUIPC */
        case 0x6f: rdv = pc + len; wr_rd = 1; npc = pc + imm_j; break;  /* JAL   */
        case 0x67:                                                      /* JALR  */
            if (f3 != 0) { ILLEGAL(); break; }
            rdv = pc + len; wr_rd = 1; npc = (a + imm_i) & ~1u;
            break;
        case 0x63: {                                                    /* BRANCH */
            int t;
            switch (f3) {
            case 0: t = a == b; break;
            case 1: t = a != b; break;
            case 4: t = (int32_t)a <  (int32_t)b; break;
            case 5: t = (int32_t)a >= (int32_t)b; break;
            case 6: t = a <  b; break;
            case 7: t = a >= b; break;
            default: t = 0; ILLEGAL(); break;
            }
            if (t) npc = pc + imm_b;
            break;
        }
        /* Loads and stores may be misaligned. An access that crosses a
         * word boundary is two bus accesses, low word first; each can fail
         * on its own (mtval = first failing byte address, which is the
         * access address or the start of the second word). A store whose
         * second half fails has already written its first half. */
        case 0x03: {                                                    /* LOAD */
            uint32_t addr = a + imm_i, size, v = 0;
            if (f3 == 0 || f3 == 4) size = 1;
            else if (f3 == 1 || f3 == 5) size = 2;
            else if (f3 == 2) size = 4;
            else { ILLEGAL(); break; }
            uint32_t pa[4], bad; int sec, c;
            if ((c = xlate_span(addr, size, ACC_LOAD, pa, &bad, &sec)) >= 0) { TRAP(c, bad); break; }
            for (uint32_t i = 0; i < size; i++)
                v |= read_byte(pa[i]) << (8 * i);
            maddr = addr; rmask = (1u << size) - 1; mrdata = v;
            if (size == 1 && f3 == 0) v = sext(v, 8);
            if (size == 2 && f3 == 1) v = sext(v, 16);
            rdv = v; wr_rd = 1;
            break;
        }
        case 0x23: {                                                    /* STORE */
            uint32_t addr = a + imm_s, size;
            uint32_t second = (addr & ~3u) + 4;
            if (f3 > 2) { ILLEGAL(); break; }
            size = 1u << f3;
            uint32_t pa[4], bad; int sec, c;
            c = xlate_span(addr, size, ACC_STORE, pa, &bad, &sec);
            /* A store whose second half fails has written its first half. */
            if (c < 0 || sec)
                for (uint32_t i = 0; i < size && (c < 0 || addr + i != second); i++)
                    write_byte(pa[i], b >> (8 * i));
            if (c >= 0) { TRAP(c, bad); break; }
            maddr = addr; wmask = (1u << size) - 1;
            mwdata = (size == 4) ? b : (b & ((1u << (8 * size)) - 1));
            break;
        }
        case 0x13: {                                                    /* OP-IMM */
            uint32_t sh = rs2;
            switch (f3) {
            case 0: rdv = a + imm_i; break;
            case 1: if (f7 != 0) ILLEGAL(); rdv = a << sh; break;
            case 2: rdv = (int32_t)a < (int32_t)imm_i; break;
            case 3: rdv = a < imm_i; break;
            case 4: rdv = a ^ imm_i; break;
            case 5:
                if (f7 == 0x00) rdv = a >> sh;
                else if (f7 == 0x20) rdv = (a >> sh) | (((a >> 31) && sh) ? ~0u << (32 - sh) : 0);
                else ILLEGAL();
                break;
            case 6: rdv = a | imm_i; break;
            case 7: rdv = a & imm_i; break;
            }
            wr_rd = 1;
            break;
        }
        case 0x33: {                                                    /* OP */
            uint32_t sh = b & 31;
            if (f7 == 0x00) {
                switch (f3) {
                case 0: rdv = a + b; break;
                case 1: rdv = a << sh; break;
                case 2: rdv = (int32_t)a < (int32_t)b; break;
                case 3: rdv = a < b; break;
                case 4: rdv = a ^ b; break;
                case 5: rdv = a >> sh; break;
                case 6: rdv = a | b; break;
                case 7: rdv = a & b; break;
                }
            } else if (f7 == 0x01) {                                    /* M extension */
                int32_t sa = (int32_t)a, sb = (int32_t)b;
                int overflow = a == 0x80000000u && b == 0xffffffffu;   /* -2^31 / -1 */
                switch (f3) {
                case 0: rdv = a * b; break;                                                     /* MUL    */
                case 1: rdv = (uint32_t)((uint64_t)((int64_t)sa * (int64_t)sb) >> 32); break;   /* MULH   */
                case 2: rdv = (uint32_t)((uint64_t)((int64_t)sa * (int64_t)(uint64_t)b) >> 32); break; /* MULHSU */
                case 3: rdv = (uint32_t)(((uint64_t)a * (uint64_t)b) >> 32); break;             /* MULHU  */
                case 4: rdv = b == 0 ? 0xffffffffu : overflow ? a : (uint32_t)(sa / sb); break; /* DIV    */
                case 5: rdv = b == 0 ? 0xffffffffu : a / b; break;                              /* DIVU   */
                case 6: rdv = b == 0 ? a : overflow ? 0 : (uint32_t)(sa % sb); break;           /* REM    */
                case 7: rdv = b == 0 ? a : a % b; break;                                        /* REMU   */
                }
            } else if (f7 == 0x20 && f3 == 0) {
                rdv = a - b;
            } else if (f7 == 0x20 && f3 == 5) {
                rdv = (a >> sh) | (((a >> 31) && sh) ? ~0u << (32 - sh) : 0);
            } else {
                ILLEGAL();
            }
            wr_rd = 1;
            break;
        }
        case 0x2f: {                                                    /* AMO: LR, SC, AMO*.W */
            uint32_t f5 = insn >> 27, addr = a, old = 0, v;
            int is_lr = f5 == 0x02, is_sc = f5 == 0x03;
            /* aq and rl (insn[26:25]) are ordering hints: ignored. */
            if (f3 != 2) { ILLEGAL(); break; }
            if (is_lr ? rs2 != 0 : !(is_sc || f5 == 0x01 || (f5 & 3) == 0)) { ILLEGAL(); break; }
            /* The address must be aligned; that is checked before anything else. */
            if (addr & 3) { TRAP(is_lr ? CAUSE_LOAD_MISALIGNED : CAUSE_STORE_MISALIGNED, addr); break; }
            uint32_t pa[4], bad; int sec, c;
            if (is_lr) {
                if ((c = xlate_span(addr, 4, ACC_LOAD, pa, &bad, &sec)) >= 0) { TRAP(c, bad); break; }
                for (int i = 0; i < 4; i++) old |= read_byte(pa[i]) << (8 * i);
                resv_valid = 1; resv_addr = addr; resv_pa = pa[0];
                maddr = addr; rmask = 0xf; mrdata = old;
                rdv = old; wr_rd = 1;
                break;
            }
            if (is_sc) {
                /* Without a reservation for this word SC does nothing but
                 * write 1 to rd; it does not even fault. */
                int ok = resv_valid && resv_addr == addr;
                if (ok && (c = xlate_span(addr, 4, ACC_STORE, pa, &bad, &sec)) >= 0) { TRAP(c, bad); break; }
                resv_valid = 0;
                if (ok) {
                    for (int i = 0; i < 4; i++) write_byte(pa[i], b >> (8 * i));
                    maddr = addr; wmask = 0xf; mwdata = b;
                }
                rdv = !ok; wr_rd = 1;
                break;
            }
            /* AMO: both halves need the word to be writable (PMP never
             * grants W without R), and a failure is a store fault. */
            if ((c = xlate_span(addr, 4, ACC_STORE, pa, &bad, &sec)) >= 0) { TRAP(c, bad); break; }
            for (int i = 0; i < 4; i++) old |= read_byte(pa[i]) << (8 * i);
            switch (f5) {
            case 0x01: v = b; break;                                    /* AMOSWAP */
            case 0x00: v = old + b; break;                              /* AMOADD  */
            case 0x04: v = old ^ b; break;                              /* AMOXOR  */
            case 0x0c: v = old & b; break;                              /* AMOAND  */
            case 0x08: v = old | b; break;                              /* AMOOR   */
            case 0x10: v = (int32_t)old < (int32_t)b ? old : b; break;  /* AMOMIN  */
            case 0x14: v = (int32_t)old > (int32_t)b ? old : b; break;  /* AMOMAX  */
            case 0x18: v = old < b ? old : b; break;                    /* AMOMINU */
            default:   v = old > b ? old : b; break;                    /* AMOMAXU */
            }
            for (int i = 0; i < 4; i++) write_byte(pa[i], v >> (8 * i));
            maddr = addr; rmask = 0xf; wmask = 0xf; mrdata = old; mwdata = v;
            rdv = old; wr_rd = 1;
            break;
        }
        case 0x0f:                                                      /* MISC-MEM */
            /* FENCE (f3=0) and FENCE.I (f3=1) are no-ops in this model; all
             * other fields are reserved and must be ignored. */
            if (f3 > 1) ILLEGAL();
            /* With store buffers (+tso=1) a FENCE is a claim the model
             * can hold the cores to: every store of this hart before it
             * has been written. */
            if (f3 == 0 && tso && tso_n[cur] != 0)
                tso_error = "FENCE with stores still in the hart's store buffer";
            break;
        case 0x73:                                                      /* SYSTEM */
            if (f3 == 0) {
                if      (insn == 0x00000073) TRAP(CAUSE_ECALL_U + (int)priv, 0); /* ECALL: 8, 9 or 11 */
                else if (insn == 0x00100073) TRAP(CAUSE_BREAKPOINT, 0); /* EBREAK */
                else if (insn == 0x30200073) {                          /* MRET   */
                    if (priv != PRV_M) { ILLEGAL(); break; }
                    npc = mepc;
                    priv = smode ? MPP() : PRV_M;
                    mstatus = (mstatus & ~(ST_MIE | ST_MPP)) | ((mstatus & ST_MPIE) ? ST_MIE : 0) | ST_MPIE;
                    if (priv != PRV_M) mstatus &= ~ST_MPRV;
                }
                else if (insn == 0x10200073) {                          /* SRET   */
                    if (!smode || priv == PRV_U || (priv == PRV_S && (mstatus & ST_TSR))) { ILLEGAL(); break; }
                    npc = sepc;
                    priv = (mstatus & ST_SPP) ? PRV_S : PRV_U;
                    mstatus = (mstatus & ~(ST_SIE | ST_SPP)) | ((mstatus & ST_SPIE) ? ST_SIE : 0) | ST_SPIE;
                    mstatus &= ~ST_MPRV;
                }
                else if (insn == 0x10500073) {                          /* WFI: a no-op */
                    /* ... that user mode may not execute, nor supervisor
                     * mode when mstatus.TW is set. */
                    if (priv == PRV_U || (priv == PRV_S && (mstatus & ST_TW))) ILLEGAL();
                    else if (soc && nharts == 1 && !(mip_value() & mie)) {
                        /* Nothing to wake it: skip the time until the timer
                         * or the next typed character, whichever is first. */
                        uint64_t t = (uint64_t)mtimecmp[1] << 32 | mtimecmp[0];
                        if (uart_line_left && uart_rx < 0 && uart_next < t) t = uart_next;
                        if (uart_can_fire() && uart_fire_at() < t) t = uart_fire_at();
                        if (t != ~0ull && t > mtime64()) { mtime[0] = (uint32_t)t; mtime[1] = (uint32_t)(t >> 32); }
                    }
                }
                else if (smode && f7 == 0x09 && rd == 0) {              /* SFENCE.VMA: a no-op here */
                    if (priv == PRV_U || (priv == PRV_S && (mstatus & ST_TVM))) ILLEGAL();
                }
                else ILLEGAL();
            } else if (f3 == 4) {
                ILLEGAL();
            } else {                                                    /* CSRRW/S/C[I] */
                uint32_t addr = insn >> 20, old = 0;
                uint32_t src = (f3 & 4) ? rs1 : a;                      /* zimm or register */
                /* CSRRW always writes; CSRRS/C write unless rs1 is x0 (zimm is 0). */
                int writes = ((f3 & 3) == 1) || rs1 != 0;
                if (!csr_read(addr, &old) || (writes && (addr >> 10) == 3)) { ILLEGAL(); break; }
                rdv = old; wr_rd = 1;
                if (writes) {
                    csr_wdata = ((f3 & 3) == 1) ? src : ((f3 & 3) == 2) ? (old | src) : (old & ~src);
                    csr_wen = 1; csr_addr = addr;
                    csr_write(addr, csr_wdata);
                }
            }
            break;
        default:
            ILLEGAL();
        }

        /* Without the C extension a jump to an address that is not a multiple
         * of four is an instruction-address-misaligned exception, raised on
         * the jump itself. (MRET cannot do this: mepc[1:0] is always zero.) */
        if (!rvc && trap < 0 && (npc & 3)) TRAP(CAUSE_FETCH_MISALIGNED, npc);

    done:
        if (trap >= 0) {
            /* Take the exception: nothing the instruction did is kept. */
            npc = take_trap((uint32_t)trap, 0, tval);
            if (tr && nharts > 1) fprintf(tr, "%d ", cur);
            if (tr)
                fprintf(tr, "%08x %08x 00 00000000 00000000 0 0 00000000 00000000 %08x 1 %08x %08x 0 000 00000000\n",
                        pc, raw, npc, (uint32_t)trap, tval);
            if (n >= max_insns) { printf("RESULT TIMEOUT cycles=%llu\n", (unsigned long long)n); break; }
            pc = npc;
            continue;
        }
        if (!minstret_written) minstret++;

        if (wr_rd && rd != 0) x[rd] = rdv; else { rd = 0; rdv = 0; }
        if (tr && nharts > 1) fprintf(tr, "%d ", cur);
        if (tr)
            fprintf(tr, "%08x %08x %02x %08x %08x %x %x %08x %08x %08x 0 00000000 00000000 %x %03x %08x\n",
                    pc, raw, rd, rdv, maddr, rmask, wmask, mrdata, mwdata, npc,
                    csr_wen, csr_addr, csr_wdata);

        if (tso_error) {
            printf("RESULT ERROR %s (at trace line %llu)\n", tso_error, (unsigned long long)n + 1);
            break;
        }
        if (wmask && maddr == tohost && mwdata != 0) {
            if (mwdata == 1) printf("RESULT PASS cycles=%llu\n", (unsigned long long)n);
            else printf("RESULT FAIL testnum=%u cycles=%llu\n", mwdata >> 1, (unsigned long long)n);
            break;
        }
        if (n >= max_insns) {
            printf("RESULT TIMEOUT cycles=%llu\n", (unsigned long long)n);
            break;
        }
        pc = npc;
    }
    if (tr) fclose(tr);
    if (order) fclose(order);
    free(ev);
    if (diskout && disk) {
        FILE *df = fopen(diskout, "wb");
        if (!df || fwrite(disk, 1, disk_bytes, df) != disk_bytes) printf("ERROR cannot write disk %s\n", diskout);
        if (df) fclose(df);
    }
    return 0;
}
