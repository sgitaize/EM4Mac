/*
 * fix_culling.c - vision71.dll box-against-frustum test, native.
 *   0x100BEE50  cdecl: [esp+4] float *min(x,y,z), [esp+8] float *max, [esp+12] frustum*
 *   ret AL = 0: box entirely outside one plane (all 8 corner values !< 0.0), AL = 1: possibly visible.
 * Frustum: u16 plane count @+0x220, skip byte per plane @+0x200+i (nonzero = skip),
 * plane i = floats nx,ny,nz,d at frustum+16*i. Corner value = ((n*a + b) + c) + d, with the
 * same float-rounded temporaries and operand order as the original x87 code (double math);
 * "less than 0.0" is the only way to stay in the loop (NaN counts as not less).
 * eax/ecx/edx are scratch in the original; we reproduce them (AH = last x87 status word).
 * EM4_LIFTED_CULL=1 runs the lifted original; EM4_CULL_CHECK=1 runs both and counts differences.
 */
#define RECOMP_GENERATED_CODE
#include "recomp_types.h"
#include <stdio.h>
#include <stdlib.h>

void sub_100BEE50_lifted(void);

static inline float F(uint32_t va) { union { uint32_t u; float f; } c; c.u = MEM32(va); return c.f; }
#define LT(v) ((v) < 0.0)       /* constant at 0x100F9BA4 is 0.0f */
#define ST(v) ((v) < 0.0 ? 0x0100u : (v) > 0.0 ? 0u : (v) == 0.0 ? 0x4000u : 0x4500u)

#define FIX_LOCALS uint32_t _cf = 0, _flag_a = 0, _flag_b = 0, _flag_k = FK_NONE; (void)_cf

/* field and local names must not be register names (eax.. are macros, g_cpu members with RECOMP_CPU_STRUCT) */
typedef struct { uint32_t ra, rc, rd; } regs_t;

static void cull(uint32_t mn, uint32_t mx, uint32_t fr, regs_t *r) {
    uint32_t ax = r->ra, cx = r->rc, dx = 0;
    uint32_t n = MEM16(fr + 0x220);
    float minx = F(mn), miny = F(mn + 4), minz = F(mn + 8), maxx = F(mx), maxy = F(mx + 4), maxz = F(mx + 8);
    int out = 0;
    if (n) cx = fr + 4;
    for (; dx < n; dx++, cx += 16) {
        uint8_t sk = MEM8(fr + 0x200 + dx);
        ax = (ax & ~0xFFu) | sk;
        if (sk) continue;
        uint32_t p = cx - 4;
        double nx = F(p), ny = F(p + 4), nz = F(p + 8), d = F(p + 12), v, B, G;
        float A, C, Dx, E, Fv, H, I, Dx2;
        A = (float)((double)minz * nz);
        B = (double)miny * ny;
        C = (float)((double)A + B);
        Dx = (float)(nx * minx);
        v = ((nx * minx) + C) + d;                 ax = (ax & 0xFFFF0000u) | ST(v); if (LT(v)) continue;
        E = (float)((double)maxz * nz);
        Fv = (float)((double)E + B);
        v = ((double)Fv + Dx) + d;                 ax = (ax & 0xFFFF0000u) | ST(v); if (LT(v)) continue;
        G = (double)maxy * ny;
        H = (float)((double)A + G);
        v = (((double)A + G) + Dx) + d;            ax = (ax & 0xFFFF0000u) | ST(v); if (LT(v)) continue;
        I = (float)((double)E + G);
        v = ((double)I + Dx) + d;                  ax = (ax & 0xFFFF0000u) | ST(v); if (LT(v)) continue;
        Dx2 = (float)(nx * maxx);
        v = ((nx * maxx) + C) + d;                 ax = (ax & 0xFFFF0000u) | ST(v); if (LT(v)) continue;
        v = ((double)Dx2 + Fv) + d;                ax = (ax & 0xFFFF0000u) | ST(v); if (LT(v)) continue;
        v = ((double)Dx2 + H) + d;                 ax = (ax & 0xFFFF0000u) | ST(v); if (LT(v)) continue;
        v = ((double)Dx2 + I) + d;                 ax = (ax & 0xFFFF0000u) | ST(v); if (LT(v)) continue;
        out = 1; break;
    }
    r->rc = cx; r->rd = dx;
    r->ra = (ax & ~0xFFu) | (out ? 0u : 1u);
}

static int mode(void) {            /* 0 native, 1 lifted, 2 check */
    static int m = -1;
    if (m < 0) {
        const char *a = getenv("EM4_LIFTED_CULL"), *b = getenv("EM4_CULL_CHECK");
        m = (a && *a && *a != '0') ? 1 : (b && *b && *b != '0') ? 2 : 0;
    }
    return m;
}

static unsigned long long g_calls, g_bad_al, g_bad_eax, g_bad_ecx_edx, g_out;
static void stats(void) {
    fprintf(stderr, "[cull-check] %llu calls (%llu outside), AL mismatches %llu, eax(full) mismatches %llu, ecx/edx mismatches %llu\n",
            g_calls, g_out, g_bad_al, g_bad_eax, g_bad_ecx_edx);
}

void sub_100BEE50(void) {
    int m = mode();
    if (m == 1) { sub_100BEE50_lifted(); return; }
    FIX_LOCALS;
    RECOMP_ENTER(0x100BEE50u);
    regs_t r = { eax, ecx, edx };
    cull(MEM32(esp + 4), MEM32(esp + 8), MEM32(esp + 12), &r);
    if (m == 2) {
        static int reg;
        if (!reg) { reg = 1; atexit(stats); }
        uint32_t flag_save[4] = { 0 };
        (void)flag_save;
        sub_100BEE50_lifted();                 /* restores its own saved regs; esp += 4 */
        g_calls++;
        if (!(r.ra & 0xFF)) {} else g_out += 0;
        if ((eax & 0xFF) != (r.ra & 0xFF)) g_bad_al++;
        if (eax != r.ra) g_bad_eax++;
        if (ecx != r.rc || edx != r.rd) g_bad_ecx_edx++;
        if (!(eax & 0xFF)) g_out++;
        return;
    }
    eax = r.ra; ecx = r.rc; edx = r.rd;
    RECOMP_FLAGS_OUT();
    esp += 4;                                   /* ret */
}
