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
 *
 * Deliberately written as a direct transcription of the ISA manual, sharing
 * no code or structure with the RTL. Extend it with every new core feature.
 *
 * Current scope: RV32I, no CSRs. Anything the core cannot execute yet
 * (illegal encodings, SYSTEM opcodes, misaligned jump targets, misaligned
 * loads and stores) ends the run with RESULT TRAP, exactly as the core's
 * `trap` output does. M3 replaces this with real trap handling.
 */
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#define RAM_BASE  0x80000000u
#define RAM_WORDS (1u << 18)
#define RAM_BYTES (RAM_WORDS * 4u)

static uint8_t  ram[RAM_BYTES];
static uint32_t x[32];
static uint32_t pc = RAM_BASE;

static int in_ram(uint32_t addr) { return (uint32_t)(addr - RAM_BASE) < RAM_BYTES; }

static uint32_t ram_word(uint32_t addr) {          /* addr word-aligned, in RAM */
    const uint8_t *p = &ram[addr - RAM_BASE];
    return (uint32_t)p[0] | (uint32_t)p[1] << 8 | (uint32_t)p[2] << 16 | (uint32_t)p[3] << 24;
}

static uint32_t sext(uint32_t v, int bits) {
    uint32_t m = 1u << (bits - 1);
    return (v ^ m) - m;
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
    uint32_t tohost = th ? (uint32_t)strtoul(th, NULL, 16) : 0xffffffffu;
    uint64_t max_insns = mc ? strtoull(mc, NULL, 10) : 2000000ull;
    FILE *tr = NULL;

    if (!hex) { printf("RESULT ERROR missing +hex=<file>\n"); return 0; }
    FILE *f = fopen(hex, "r");
    if (!f) { printf("RESULT ERROR cannot open %s\n", hex); return 0; }
    {
        uint32_t w, i = 0;
        while (i < RAM_WORDS && fscanf(f, "%x", &w) == 1) {
            ram[4*i] = (uint8_t)w; ram[4*i+1] = (uint8_t)(w >> 8);
            ram[4*i+2] = (uint8_t)(w >> 16); ram[4*i+3] = (uint8_t)(w >> 24);
            i++;
        }
        fclose(f);
    }
    if (trname && !(tr = fopen(trname, "w"))) {
        printf("RESULT ERROR cannot open trace %s\n", trname); return 0;
    }

    uint64_t n = 0;                       /* instructions retired so far */
    for (;; n++) {
        if (!in_ram(pc)) { printf("RESULT BUSERR fetch pc=%08x cycles=%llu\n", pc, (unsigned long long)n); break; }
        /* pc is always 4-byte aligned: misaligned targets trap at the jump. */
        uint32_t insn = ram_word(pc);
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

        int      trap = 0, wr_rd = 0;
        uint32_t rdv = 0, npc = pc + 4;
        uint32_t maddr = 0, rmask = 0, wmask = 0, mrdata = 0, mwdata = 0;
        int      buserr = 0;

        switch (opcode) {
        case 0x37: rdv = imm_u; wr_rd = 1; break;                       /* LUI   */
        case 0x17: rdv = pc + imm_u; wr_rd = 1; break;                  /* AUIPC */
        case 0x6f: rdv = pc + 4; wr_rd = 1; npc = pc + imm_j; break;    /* JAL   */
        case 0x67:                                                      /* JALR  */
            if (f3 != 0) { trap = 1; break; }
            rdv = pc + 4; wr_rd = 1; npc = (a + imm_i) & ~1u;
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
            default: t = 0; trap = 1; break;
            }
            if (t) npc = pc + imm_b;
            break;
        }
        case 0x03: {                                                    /* LOAD */
            uint32_t addr = a + imm_i, size;
            if (f3 == 0 || f3 == 4) size = 1;
            else if (f3 == 1 || f3 == 5) size = 2;
            else if (f3 == 2) size = 4;
            else { trap = 1; break; }
            if (addr & (size - 1)) { trap = 1; break; }
            if (!in_ram(addr)) { buserr = 1; maddr = addr; break; }
            uint32_t sh = (addr & 3) * 8, v;
            maddr = addr & ~3u;
            rmask = ((1u << size) - 1) << (addr & 3);
            v = ram_word(maddr) >> sh;
            if (size == 1) v = (f3 == 0) ? sext(v & 0xff, 8) : (v & 0xff);
            if (size == 2) v = (f3 == 1) ? sext(v & 0xffff, 16) : (v & 0xffff);
            rdv = v; wr_rd = 1;
            break;
        }
        case 0x23: {                                                    /* STORE */
            uint32_t addr = a + imm_s, size;
            if (f3 > 2) { trap = 1; break; }
            size = 1u << f3;
            if (addr & (size - 1)) { trap = 1; break; }
            if (!in_ram(addr)) { buserr = 1; maddr = addr; break; }
            maddr = addr & ~3u;
            wmask = ((1u << size) - 1) << (addr & 3);
            for (uint32_t i = 0; i < size; i++) {
                ram[addr - RAM_BASE + i] = (uint8_t)(b >> (8 * i));
                mwdata |= ((b >> (8 * i)) & 0xff) << (8 * ((addr & 3) + i));
            }
            break;
        }
        case 0x13: {                                                    /* OP-IMM */
            uint32_t sh = rs2;
            switch (f3) {
            case 0: rdv = a + imm_i; break;
            case 1: if (f7 != 0) trap = 1; rdv = a << sh; break;
            case 2: rdv = (int32_t)a < (int32_t)imm_i; break;
            case 3: rdv = a < imm_i; break;
            case 4: rdv = a ^ imm_i; break;
            case 5:
                if (f7 == 0x00) rdv = a >> sh;
                else if (f7 == 0x20) rdv = (a >> sh) | (((a >> 31) && sh) ? ~0u << (32 - sh) : 0);
                else trap = 1;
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
            } else if (f7 == 0x20 && f3 == 0) {
                rdv = a - b;
            } else if (f7 == 0x20 && f3 == 5) {
                rdv = (a >> sh) | (((a >> 31) && sh) ? ~0u << (32 - sh) : 0);
            } else {
                trap = 1;
            }
            wr_rd = 1;
            break;
        }
        case 0x0f:                                                      /* MISC-MEM */
            /* FENCE (f3=0) and FENCE.I (f3=1) are no-ops in this model; all
             * other fields are reserved and must be ignored. */
            if (f3 > 1) trap = 1;
            break;
        default:
            trap = 1;
        }

        /* Without the C extension a jump to an address that is not a multiple
         * of four is an instruction-address-misaligned exception, raised on
         * the jump itself. */
        if (!trap && !buserr && (npc & 3)) trap = 1;

        if (trap) {
            printf("RESULT TRAP pc=%08x instr=%08x cycles=%llu\n", pc, insn, (unsigned long long)n);
            break;
        }
        if (buserr) {
            printf("RESULT BUSERR data addr=%08x pc=%08x cycles=%llu\n", maddr, pc, (unsigned long long)n);
            break;
        }

        if (rmask) mrdata = ram_word(maddr) & ((rmask & 1 ? 0xffu : 0) | (rmask & 2 ? 0xff00u : 0) |
                                               (rmask & 4 ? 0xff0000u : 0) | (rmask & 8 ? 0xff000000u : 0));
        if (wr_rd && rd != 0) x[rd] = rdv; else { rd = 0; rdv = 0; }
        if (tr)
            fprintf(tr, "%08x %08x %02x %08x %08x %x %x %08x %08x %08x\n",
                    pc, insn, rd, rdv, maddr, rmask, wmask, mrdata, mwdata, npc);

        if (wmask && maddr == tohost && mwdata != 0) {
            if (mwdata == 1) printf("RESULT PASS cycles=%llu\n", (unsigned long long)n);
            else printf("RESULT FAIL testnum=%u cycles=%llu\n", mwdata >> 1, (unsigned long long)n);
            break;
        }
        if (n >= max_insns) {
            printf("RESULT TIMEOUT pc=%08x cycles=%llu\n", npc, (unsigned long long)n);
            break;
        }
        pc = npc;
    }
    if (tr) fclose(tr);
    return 0;
}
