/*
 * fix_dxt.c - vision71.dll's software DXT compressors, native and multi-core.
 *   0x100B6220  RGBA8 -> DXT5   eax = height, [esp+4] src, [esp+8] width, [esp+12] dst (cdecl)
 *   0x100B5EF0  RGB24 -> DXT1   eax = height, ecx = dst, edx = src, [esp+4] width
 * Both end in a plain `ret`; eax/ecx/edx are scratch, the rest the original
 * restores. Output is visually equal, not byte-equal. EM4_LIFTED_DXT=1 runs
 * the lifted originals instead.
 */
#define RECOMP_GENERATED_CODE
#include "recomp_types.h"
#include "dxt_encode.h"
#include <stdlib.h>
#include <dispatch/dispatch.h>

void sub_100B6220_lifted(void);
void sub_100B5EF0_lifted(void);

#define FIX_LOCALS uint32_t _cf = 0, _flag_a = 0, _flag_b = 0, _flag_k = FK_NONE; (void)_cf

#define PAR_MIN_ROWS 64
#define CHUNK_ROWS   8

typedef struct { const uint8_t *src; uint8_t *dst; int w, rows, dxt5; } job_t;

static void job_run(void *ctx, size_t i) {
    const job_t *j = ctx;
    int r0 = (int)i * CHUNK_ROWS, r1 = r0 + CHUNK_ROWS;
    if (r1 > j->rows) r1 = j->rows;
    if (j->dxt5) dxt5_encode_rows(j->src, j->w, j->dst, r0, r1);
    else         dxt1_encode_rows(j->src, j->w, j->dst, r0, r1);
}

static void encode(const uint8_t *src, uint8_t *dst, int w, int h, int dxt5) {
    job_t j = { src, dst, w, (h + 3) / 4, dxt5 };
    if (j.rows >= PAR_MIN_ROWS)
        dispatch_apply_f((size_t)(j.rows + CHUNK_ROWS - 1) / CHUNK_ROWS,
                         dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), &j, job_run);
    else if (dxt5) dxt5_encode_rows(src, w, dst, 0, j.rows);
    else           dxt1_encode_rows(src, w, dst, 0, j.rows);
}

static int use_lifted(void) {
    static int v = -1;
    if (v < 0) { const char *e = getenv("EM4_LIFTED_DXT"); v = e && *e && *e != '0'; }
    return v;
}
static uint8_t *host(uint32_t va) { return (uint8_t *)ADDR(va); }

void sub_100B6220(void) {
    if (use_lifted() || (MEM32(esp + 8) & 3)) { sub_100B6220_lifted(); return; }   /* odd widths: original */
    FIX_LOCALS;
    RECOMP_ENTER(0x100B6220u);
    int32_t h = (int32_t)eax, w = (int32_t)MEM32(esp + 8);
    uint32_t src = MEM32(esp + 4), dst = MEM32(esp + 12);
    if (h > 0 && w > 0) encode(host(src), host(dst), w, h, 1);
    RECOMP_FLAGS_OUT();
    esp += 4;                                         /* ret */
}

void sub_100B5EF0(void) {
    if (use_lifted() || (MEM32(esp + 4) & 3)) { sub_100B5EF0_lifted(); return; }
    FIX_LOCALS;
    RECOMP_ENTER(0x100B5EF0u);
    int32_t h = (int32_t)eax, w = (int32_t)MEM32(esp + 4);
    if (h > 0 && w > 0) encode(host(edx), host(ecx), w, h, 0);
    RECOMP_FLAGS_OUT();
    esp += 4;                                         /* ret */
}
