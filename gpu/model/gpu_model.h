/* gpu_model.h - the reference model of the GPU (gpu/rtl/gpu.v).
 *
 * This is the definition of what the GPU draws: the RTL is compared with
 * it pixel for pixel (scripts/gpu_test.py), and docs/GPU.md describes it in
 * words. It knows nothing about clock cycles.
 */
#ifndef GPU_MODEL_H
#define GPU_MODEL_H

#include <stdint.h>

#define GPU_W 160
#define GPU_H 120

/* Commands: bits 7:0 of a command's first word. */
#define GPU_END   0     /* 1 word */
#define GPU_FILL  1     /* 4 words */
#define GPU_COPY  2     /* 4 words */
#define GPU_BLIT  3     /* 4 words */
#define GPU_TRI   4     /* 26 words */
/* GPU v2 (ROADMAP G2a), only where gpu_model.v2 is set: without it the
 * command is an error, as every number above 4 was in G1. */
#define GPU_TRI_VERTS 5 /* 15 words: a triangle by its three corners; the GPU sets it up */
#define GPU_TRI_PERSP 6 /* 18 words: the same with 1/w at each corner; its texture is perspective-correct
                         * (G2a step 2; gpu_model.v2 = 2, as gpu/rtl/gpu2.v) */

/* Flags in a command's first word. */
#define GPU_F_COLOUR   (1u << 8)    /* FILL: write the colour */
#define GPU_F_DEPTH    (1u << 9)    /* FILL: write the depth */
#define GPU_F_KEY      (1u << 8)    /* COPY, BLIT: leave out pixels of the key colour */
#define GPU_T_GOURAUD  (1u << 8)    /* TRI: colour from the interpolated shade */
#define GPU_T_TEX      (1u << 9)    /* TRI: colour from a texture */
#define GPU_T_ZTEST    (1u << 10)   /* TRI: draw only where nearer than the depth buffer */
#define GPU_T_ZWRITE   (1u << 11)   /* TRI: write the depth of what is drawn */
#define GPU_T_DITHER   (1u << 12)   /* TRI: dither the shade's fraction */
#define GPU_T_KEY      (1u << 13)   /* TRI: leave out texels of the key colour */

/* CTRL register bits. */
#define GPU_BUSY     1u
#define GPU_ERROR    2u
#define GPU_STOPPED  4u

typedef struct gpu_model {
    uint8_t  fb[GPU_W * GPU_H];     /* the framebuffer: 4 bits a pixel */
    uint16_t zb[GPU_W * GPU_H];     /* the depth buffer */
    uint32_t list;                  /* LIST register */
    uint32_t pc;                    /* PC register: the next word of the list */
    uint32_t count;                 /* COUNT register: pixels written to the framebuffer */
    uint32_t ctrl;                  /* CTRL as read */
    /* Reads the word at addr (a multiple of 4); returns nonzero for a bus error. */
    int (*read)(void *ctx, uint32_t addr, uint32_t *data);
    void *ctx;
    int v2;                         /* nonzero: the commands of GPU v2 are there (off in G1's machine);
                                     * 1: TRI_VERTS only (G2a step 1); 2: TRI_PERSP too, as gpu/rtl/gpu2.v */
    /* For tests, or null: called for every TRI_VERTS with the 26 words of
     * the TRI it is drawn as (n = 26; TRI_PERSP: 29, the last three q's
     * plane), or with null where there is nothing to draw. */
    void (*on_setup)(void *ctx, const uint32_t *tri, int n);
} gpu_model;

/* What writing 1 to CTRL does, run to the end: the list at LIST is executed. */
void gpu_model_run(gpu_model *g);

#endif
