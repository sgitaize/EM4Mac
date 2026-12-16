/*
 * fix_vision2.c - second wave of native replacements for hot lifted vision71.dll functions
 * (reference scene lst, profiles build/bench/results/011-k-lst-prof and 040-a-lst-prof; docs/HOTSPOTS.md K4/K5
 * and the light/sector assignment subtree under 0x100CA130). Compiled like generated code
 * (tools/apply_overrides.py renames the originals sub_X_lifted). Same pattern as fix_vision.c / fix_trace.c.
 *
 *   0x10094240  per-entity world box cache (cdecl idx -> eax = &box[idx], 6 x i32 at [0x1014EB20]+idx*0x18):
 *       recompute when [eb24+idx] is stale, completely native: 0x1008E150 (4x4 matrix -> 0x101385F0),
 *       0x100940F0 (model box, scaled by GetScaling 0x1000A400, BBox_t::Set 0x10003380 = fistp per component)
 *       and K4 0x1008FE10 (submodel union for animated models, 8 corners x 3x4 matrix, fistp with the guest
 *       rounding mode g_fpu_cw, min/max). Corner arithmetic exactly as the lift: products and sums in
 *       double in the same grouping per corner (corner 1 from float-rounded ints via 0x1008D610, the
 *       others from the fild doubles; the last corner sums its z row in another order), float-rounded
 *       stores, the scratch word 0x10210CD0. eax/ecx/edx/flags as the original on all three exits.
 *   0x100C8200  entities of one sector -> frustum/portal test -> visible list (the 0x10094240 call native,
 *       frustum 0x100BEE50 (native override in fix_culling.c), portals 0x100BF1E0, distance 0x1000A620 and
 *       array growth 0x1000B580/0x10044A40 as guest calls with the original stack layout).
 *   0x100C76A0  entity -> sector assignment list (max 0x4000) and the dynamic world array; the moved-entity
 *       branch calls 0x10094240 (native) and the guest helpers 0x100C2240/0x100C7190/0x100C6FA0 like the
 *       original; VBaseAlloc/VBaseDealloc and FatalError as guest calls.
 *   0x1004EDD0  VisionScene_cl::RunUpdateLoop with K5 0x1000A8C0 UpdateEntityChangedStatus inlined
 *       (GetPosition 0x10028870 inline, GetRotationMatrix 0x10028B70 inline unless it must rebuild the
 *       matrix from the Euler angles -> guest call; Free 0x1000A250 guest call). 0x1000A8C0 also standalone.
 *   0x100269B0  VisModelInterface_cl::GetSequenceByID (linear search; growth 0x10044A40 as guest call).
 *
 * Not reproduced: writes to the callee's own dead stack frame below the entry esp (locals, spill slots,
 * dummy return addresses of inlined calls). Argument slots at and above the entry esp are written like the
 * original (0x100C8200 reuses its argument slot as loop counter).
 *
 * EM4_LIFTED_VIS2=1  all of them as lifted (or a VA list: 10094240,100C8200,100C76A0,1004EDD0,1000A8C0,100269B0)
 * EM4_VIS2_CHECK=1   (or VA list) native first with an undo log of every guest write, roll back, lifted on the
 *                    same state, compare registers, flags, x87, every address either version may write (undo log +
 *                    per-function regions). Calls whose native run did something that cannot be rolled back
 *                    (guest Free, array growth, allocation, FatalError) are counted as "not checked".
 *                    Counts on stderr every 20 s and at exit ("[vis2-check] ...").
 */
#define RECOMP_GENERATED_CODE
#include "recomp_types.h"
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <strings.h>
#include <time.h>
#include <math.h>

#pragma clang fp contract(off)

void sub_10094240_lifted(void);
void sub_100C8200_lifted(void);
void sub_100C76A0_lifted(void);
void sub_1004EDD0_lifted(void);
void sub_1000A8C0_lifted(void);
void sub_100269B0_lifted(void);
void sub_10028B70(void);
void sub_1000A250(void);
void sub_100BEE50(void);
void sub_100BF1E0(void);
void sub_1000B580(void);
void sub_10044A40(void);
void sub_1000A620(void);
void sub_100C2240(void);
void sub_100C7190(void);
void sub_100C6FA0(void);
void sub_100145F0(void);
void sub_100149A0(void);

#define FIX_LOCALS uint32_t _cf = 0, _flag_a = 0, _flag_b = 0, _flag_k = FK_NONE; (void)_cf; (void)_flag_a; (void)_flag_b; (void)_flag_k

static inline float BFLT(uint32_t b) { float f; memcpy(&f, &b, 4); return f; }
static inline uint32_t FBITS(float f) { uint32_t b; memcpy(&b, &f, 4); return b; }
static inline double FD(uint32_t va) { return (double)BFLT(MEM32(va)); }
static inline uint32_t RF(double d) { return FBITS((float)d); }          /* fstp dword */
/* fld dword / fstp dword pair: float -> double -> float (a signalling NaN comes out quiet as in the lift) */
static inline uint32_t fdf(uint32_t b) {
    double d = (double)BFLT(b);
    __asm__ volatile("" : "+w"(d));
    return FBITS((float)d);
}
/* fistp dword with the guest rounding mode, as the lift's fp_to_int */
static inline uint32_t fist(double d) { return (uint32_t)(int32_t)fp_round_cw(d, g_fpu_cw); }

/* flags as published by the last flag-writing instruction */
static inline void fl_add(uint32_t a, uint32_t b) {
    g_flag_a = a; g_flag_b = b; g_flag_cf = (uint32_t)((uint32_t)(a + b) < a); g_flag_k = FK_ADD;
}

/* ------------------------------------------------------------------ switches, statistics */
enum { V_94240, V_C8200, V_C76A0, V_EDD0, V_A8C0, V_269B0, NV };
static const uint32_t VVA[NV] = { 0x10094240, 0x100C8200, 0x100C76A0, 0x1004EDD0, 0x1000A8C0, 0x100269B0 };
static signed char g_mode[NV];                      /* 0 native, 1 lifted, 2 check */
static int g_inited, g_any_check;
static unsigned long long g_calls[NV], g_bad[NV], g_skip[NV], g_items[NV], g_badf[NV][4];
static unsigned long long g_recomp94, g_anim94, g_guest_rot, g_free, g_heavy, g_grow;

static int sel(const char *e, uint32_t va) {
    char tok[16];
    if (!e || !*e || !strcmp(e, "0")) return 0;
    if (!strcmp(e, "1")) return 1;
    snprintf(tok, sizeof tok, "%X", va);
    return strcasestr(e, tok) != NULL;
}
static void stats(void) {
    for (int i = 0; i < NV; i++)
        if (g_mode[i] == 2)
            fprintf(stderr, "[vis2-check] 0x%X: %llu checked (%llu items), %llu differences [regs/flags %llu mem %llu "
                    "x87 %llu], %llu not checked\n", VVA[i], g_calls[i], g_items[i], g_bad[i], g_badf[i][0], g_badf[i][1],
                    g_badf[i][2], g_skip[i]);
    if (g_any_check)
        fprintf(stderr, "[vis2-check] native: 0x10094240 recomputed %llu (animated union %llu), rotation rebuilt by guest %llu, "
                "Free %llu, moved-entity branch %llu, growth %llu\n", g_recomp94, g_anim94, g_guest_rot, g_free, g_heavy, g_grow);
}
static void init(void) {
    if (g_inited) return;
    g_inited = 1;
    const char *l = getenv("EM4_LIFTED_VIS2"), *c = getenv("EM4_VIS2_CHECK");
    for (int i = 0; i < NV; i++) {
        g_mode[i] = sel(l, VVA[i]) ? 1 : sel(c, VVA[i]) ? 2 : 0;
        g_any_check |= g_mode[i] == 2;
        if (g_mode[i]) fprintf(stderr, "[vis2] 0x%X %s\n", VVA[i], g_mode[i] == 1 ? "lifted" : "check");
    }
    if (g_any_check) atexit(stats);
}
static int g_in_check;                              /* inside check_run: nested overrides run native */
static inline int mode(int i) {
    if (__builtin_expect(!g_inited, 0)) init();
    const int m = g_mode[i];
    return m == 2 && g_in_check ? 0 : m;
}
static void tick(void) {
    static time_t last;
    time_t now = time(NULL);
    if (!last) last = now;
    if (now - last >= 20) { last = now; stats(); }
}

/* ------------------------------------------------------------------ check-mode machinery */
static int g_log;                                   /* native writes go to the undo log */
static int g_untracked;                             /* native run did something that cannot be rolled back */
typedef struct { uint32_t a; uint8_t sz; uint32_t old, neu; } ul_t;
static ul_t *g_ul; static size_t g_ul_n, g_ul_cap;
static uint32_t rdsz(uint32_t a, int sz) { return sz == 4 ? MEM32(a) : sz == 2 ? MEM16(a) : MEM8(a); }
static void wrsz(uint32_t a, int sz, uint32_t v) {
    if (sz == 4) MEM32(a) = v; else if (sz == 2) MEM16(a) = (uint16_t)v; else MEM8(a) = (uint8_t)v;
}
static void ul_push(uint32_t a, int sz) {
    if (g_ul_n == g_ul_cap) { g_ul_cap = g_ul_cap ? g_ul_cap * 2 : 8192; g_ul = realloc(g_ul, g_ul_cap * sizeof *g_ul); }
    g_ul[g_ul_n].a = a; g_ul[g_ul_n].sz = (uint8_t)sz; g_ul[g_ul_n].old = rdsz(a, sz); g_ul_n++;
}
static inline void w32(uint32_t a, uint32_t v) { if (__builtin_expect(g_log, 0)) ul_push(a, 4); MEM32(a) = v; }
static inline void w16(uint32_t a, uint32_t v) { if (__builtin_expect(g_log, 0)) ul_push(a, 2); MEM16(a) = (uint16_t)v; }
static inline void w8(uint32_t a, uint32_t v) { if (__builtin_expect(g_log, 0)) ul_push(a, 1); MEM8(a) = (uint8_t)v; }
/* a guest call writes these too: log them so the rollback restores them */
static inline void logw(uint32_t a, uint32_t n) { if (__builtin_expect(g_log, 0)) for (uint32_t k = 0; k < n; k += 4) ul_push(a + k, 4); }

/* regions both versions may write (catch writes only the lifted version does) */
typedef struct { uint32_t a, n; } reg_t;
static reg_t *g_rg; static size_t g_rg_n, g_rg_cap;
static void rg_add(uint32_t a, uint32_t n) {
    if (!n) return;
    if (g_rg_n == g_rg_cap) { g_rg_cap = g_rg_cap ? g_rg_cap * 2 : 1024; g_rg = realloc(g_rg, g_rg_cap * sizeof *g_rg); }
    g_rg[g_rg_n].a = a; g_rg[g_rg_n].n = n; g_rg_n++;
}
static uint8_t *g_rb0, *g_rb1; static size_t g_rb_cap;
static size_t rg_total(void) { size_t t = 0; for (size_t i = 0; i < g_rg_n; i++) t += g_rg[i].n; return t; }
static void rg_save(uint8_t *b) { for (size_t i = 0; i < g_rg_n; i++) { memcpy(b, (void *)ADDR(g_rg[i].a), g_rg[i].n); b += g_rg[i].n; } }
static void rg_load(const uint8_t *b) { for (size_t i = 0; i < g_rg_n; i++) { memcpy((void *)ADDR(g_rg[i].a), b, g_rg[i].n); b += g_rg[i].n; } }
static long rg_diff(const uint8_t *b) {
    for (size_t i = 0; i < g_rg_n; i++) {
        const uint8_t *m = (const uint8_t *)ADDR(g_rg[i].a);
        for (uint32_t k = 0; k < g_rg[i].n; k++) if (m[k] != b[k]) return (long)(g_rg[i].a + k);
        b += g_rg[i].n;
    }
    return -1;
}

typedef struct { uint32_t r[8], fk, fa, fb, fcf; int top; double st[8]; } gstate_t;
static void gs_save(gstate_t *s) {
    s->r[0] = eax; s->r[1] = ecx; s->r[2] = edx; s->r[3] = ebx;
    s->r[4] = esp; s->r[5] = ebp; s->r[6] = esi; s->r[7] = edi;
    s->fk = g_flag_k; s->fa = g_flag_a; s->fb = g_flag_b; s->fcf = g_flag_cf;
    s->top = g_fp_top; memcpy(s->st, g_st, sizeof s->st);
}
static void gs_load(const gstate_t *s) {
    eax = s->r[0]; ecx = s->r[1]; edx = s->r[2]; ebx = s->r[3];
    esp = s->r[4]; ebp = s->r[5]; esi = s->r[6]; edi = s->r[7];
    g_flag_k = s->fk; g_flag_a = s->fa; g_flag_b = s->fb; g_flag_cf = s->fcf;
    g_fp_top = s->top; memcpy(g_st, s->st, sizeof s->st);
}
static const char *RN[8] = { "eax", "ecx", "edx", "ebx", "esp", "ebp", "esi", "edi" };

/* run native and lifted on the same state and compare; g_rg must hold the regions for this call */
static void check_run(int id, void (*native)(void), void (*lifted)(void), unsigned long long items) {
    gstate_t s0, s1, s2;
    g_in_check = 1;
    gs_save(&s0);
    size_t tot = rg_total();
    if (tot > g_rb_cap) { g_rb_cap = tot; g_rb0 = realloc(g_rb0, tot); g_rb1 = realloc(g_rb1, tot); }
    rg_save(g_rb0);
    g_ul_n = 0; g_untracked = 0; g_log = 1;
    native();
    g_log = 0;
    gs_save(&s1);
    if (g_untracked) { g_skip[id]++; g_in_check = 0; tick(); return; }
    rg_save(g_rb1);
    for (size_t k = 0; k < g_ul_n; k++) g_ul[k].neu = rdsz(g_ul[k].a, g_ul[k].sz);
    for (size_t k = g_ul_n; k-- > 0;) wrsz(g_ul[k].a, g_ul[k].sz, g_ul[k].old);
    rg_load(g_rb0);
    gs_load(&s0);
    lifted();
    gs_save(&s2);
    g_in_check = 0;
    g_calls[id]++; g_items[id] += items;
    int bad = 0;
    char why[200] = "";
    for (int r = 0; r < 8; r++)
        if (s1.r[r] != s2.r[r]) {
            if (!bad++) { g_badf[id][0]++; snprintf(why, sizeof why, "%s native %08X lifted %08X", RN[r], s1.r[r], s2.r[r]); }
            break;
        }
    if (s1.fk != s2.fk || s1.fa != s2.fa || s1.fb != s2.fb || s1.fcf != s2.fcf)
        if (!bad++) {
            g_badf[id][0]++;
            snprintf(why, sizeof why, "flags native k%u a%08X b%08X cf%u lifted k%u a%08X b%08X cf%u", s1.fk, s1.fa, s1.fb,
                     s1.fcf, s2.fk, s2.fa, s2.fb, s2.fcf);
        }
    for (size_t k = 0; k < g_ul_n; k++)
        if (rdsz(g_ul[k].a, g_ul[k].sz) != g_ul[k].neu) {
            if (!bad++) {
                g_badf[id][1]++;
                snprintf(why, sizeof why, "mem %08X (%u B) native %08X lifted %08X", g_ul[k].a, g_ul[k].sz, g_ul[k].neu,
                         rdsz(g_ul[k].a, g_ul[k].sz));
            }
            break;
        }
    long d = rg_diff(g_rb1);
    if (d >= 0 && !bad++) {
        g_badf[id][1]++;
        uint32_t rb = 0, rn = 0;
        for (size_t i = 0; i < g_rg_n; i++) if ((uint32_t)d >= g_rg[i].a && (uint32_t)d - g_rg[i].a < g_rg[i].n) { rb = g_rg[i].a; rn = g_rg[i].n; break; }
        uint8_t nb = 0; { const uint8_t *b = g_rb1; for (size_t i = 0; i < g_rg_n; i++) { if (g_rg[i].a == rb) { nb = b[(uint32_t)d - rb]; break; } b += g_rg[i].n; } }
        snprintf(why, sizeof why, "region byte %08lX (region %08X+%X) native %02X lifted %02X", d, rb, rn, nb, MEM8((uint32_t)d));
    }
    if (s1.top != s2.top || memcmp(s1.st, s2.st, sizeof s1.st)) if (!bad++) { g_badf[id][2]++; snprintf(why, sizeof why, "x87"); }
    if (bad) {
        if (g_bad[id] < 20) fprintf(stderr, "[vis2-check] 0x%X diff: %s\n", VVA[id], why);
        g_bad[id]++;
    }
    tick();
}

/* ================================================================== 0x10094240 + 0x1008E150/0x100940F0/0x1008FE10 */
/* 0x1008E150(idx, m): 4x4 matrix from rotation [ea94]+idx*0x24 and position [ea9c]+idx*0x10 */
static void n_e150(uint32_t idx, uint32_t m) {
    const uint32_t r = idx * 0x24u, p = idx << 4;
    w32(m, MEM32(r + MEM32(0x1014EA94)));
    w32(m + 4, MEM32(r + MEM32(0x1014EA94) + 4));
    w32(m + 8, MEM32(r + MEM32(0x1014EA94) + 8));
    w32(m + 0xC, MEM32(p + MEM32(0x1014EA9C)));
    w32(m + 0x10, MEM32(r + MEM32(0x1014EA94) + 0xC));
    w32(m + 0x14, MEM32(r + MEM32(0x1014EA94) + 0x10));
    w32(m + 0x18, MEM32(r + MEM32(0x1014EA94) + 0x14));
    w32(m + 0x1C, MEM32(p + MEM32(0x1014EA9C) + 4));
    w32(m + 0x20, MEM32(r + MEM32(0x1014EA94) + 0x18));
    w32(m + 0x24, MEM32(r + MEM32(0x1014EA94) + 0x1C));
    w32(m + 0x28, MEM32(r + MEM32(0x1014EA94) + 0x20));
    w32(m + 0x2C, MEM32(p + MEM32(0x1014EA9C) + 8));
    w32(m + 0x30, 0); w32(m + 0x34, 0); w32(m + 0x38, 0); w32(m + 0x3C, 0x3F800000u);
}

/* BBox_t::Set 0x10003380 with pad 0: int box from the float box (min +0..8, max +0x10..0x18) */
static void n_set(const uint32_t fb[7], int32_t o[6]) {
    static const int K[6] = { 0, 1, 2, 4, 5, 6 };
    uint32_t v = 0;
    for (int k = 0; k < 6; k++) { v = fist((double)BFLT(fb[K[k]])); o[k] = (int32_t)v; }
    w32(0x10210CD0, v);
}

/* 0x100940F0(out, idx, m): model box (scaled when [eb78+idx]) -> int box; the matrix copy into the
 * local BBox_t (+0x18..) is dead in 0x10094240's frame and not reproduced */
static void n_940f0(uint32_t idx, int32_t o[6]) {
    const uint32_t mdl = MEM32(MEM32(0x1014EAFC) + idx * 4);
    if (!mdl) { for (int k = 0; k < 6; k++) o[k] = 0; return; }
    uint32_t fb[7];
    for (int k = 0; k < 7; k++) fb[k] = MEM32(mdl + 0x70 + 4u * k);
    if (MEM8(MEM32(0x1014EB78) + idx)) {
        const uint32_t S = MEM32(MEM32(0x101364A8) + idx * 4) + 0x170;   /* GetScaling */
        const double sx = FD(S), sy = FD(S + 4), sz = FD(S + 8);
        fb[4] = RF((double)BFLT(fb[4]) * sx); fb[5] = RF((double)BFLT(fb[5]) * sy); fb[6] = RF((double)BFLT(fb[6]) * sz);
        fb[0] = RF((double)BFLT(fb[0]) * sx); fb[1] = RF((double)BFLT(fb[1]) * sy); fb[2] = RF((double)BFLT(fb[2]) * sz);
    }
    n_set(fb, o);
}

/* one corner: three float components, each fld/fstp/fld/fistp, then max/min update */
static inline void fe10_acc(int32_t o[6], const float r[3], uint32_t *last) {
    for (int k = 0; k < 3; k++) {
        const uint32_t v = fist((double)BFLT(fdf(FBITS(r[k]))));
        if ((int32_t)v > o[3 + k]) o[3 + k] = (int32_t)v;
        if ((int32_t)v < o[k]) o[k] = (int32_t)v;
        *last = v;
    }
}
static inline void fe10_corner(int32_t o[6], const double m[12], double X, double Y, double Z, int last_corner, uint32_t *lv) {
    float r[3];
    r[0] = (float)((((X * m[0]) + (Y * m[1])) + (Z * m[2])) + m[3]);
    r[1] = (float)((((Z * m[6]) + (X * m[4])) + (Y * m[5])) + m[7]);
    if (!last_corner) r[2] = (float)((((X * m[8]) + (Y * m[9])) + (Z * m[10])) + m[11]);
    else r[2] = (float)((((Y * m[9]) + (Z * m[10])) + (X * m[8])) + m[11]);
    fe10_acc(o, r, lv);
}

/* 0x1008FE10(int box*, idx, matrix) -> ecx as the original leaves it */
static uint32_t n_fe10(const int32_t *pin, uint32_t idx, uint32_t pm) {
    const uint32_t out = MEM32(0x1014EB20) + idx * 0x18u;
    const uint32_t mdl = MEM32(MEM32(0x1014EAFC) + idx * 4);
    int32_t lb[6];
    const int32_t *b = pin;
    if (mdl) {
        const uint32_t e84 = MEM32(MEM32(0x1014EA84) + idx * 4);
        if (e84 && MEM32(e84 + 0x50)) {
            for (int k = 0; k < 6; k++) if (MEM32(out + 4u * k)) return mdl;
        }
        if (MEM8(mdl + 0x1FE) && MEM8(0x1013717D) && MEM32(mdl + 0x210) && MEM8(e84 + 0x120)) {
            g_anim94++;
            lb[0] = lb[1] = lb[2] = 32000000; lb[3] = lb[4] = lb[5] = -32000000;
            uint32_t cnt = MEM8(e84 + 0x120), p = e84 + 0x60;
            do {
                const int32_t n = (int32_t)MEM8(p + 0x2D);
                for (int32_t j = 0; j < n; j++) {
                    const uint32_t c = MEM32(p + (uint32_t)j * 4), d = MEM32(c + 0x24);
                    const int32_t s = (int32_t)(int16_t)MEM16(p + 0x10 + (uint32_t)j * 2);
                    const uint32_t a = (!d || s < 0 || s >= (int32_t)MEM32(c + 4)) ? 0 : ((uint32_t)s << 6) + d;
                    for (int k = 0; k < 3; k++) {
                        const int32_t lo = (int32_t)MEM32(a + 0x20 + 4u * k), hi = (int32_t)MEM32(a + 0x2C + 4u * k);
                        if (lo < lb[k]) lb[k] = lo;
                        if (hi > lb[3 + k]) lb[3 + k] = hi;
                    }
                }
                p += 0x30;
            } while (--cnt);
            b = lb;
        }
    }
    int32_t o[6] = { 32000000, 32000000, 32000000, -32000000, -32000000, -32000000 };
    double m[12];
    for (int k = 0; k < 12; k++) m[k] = FD(pm + 4u * k);
    uint32_t lv = 0;
    {   /* corner 1 through 0x1008D610: float arguments */
        const double x = (double)(float)(double)b[0], y = (double)(float)(double)b[1], z = (double)(float)(double)b[2];
        float r[3];
        r[0] = (float)((((y * m[1]) + (z * m[2])) + (x * m[0])) + m[3]);
        r[1] = (float)((((x * m[4]) + (y * m[5])) + (z * m[6])) + m[7]);
        r[2] = (float)((((x * m[8]) + (y * m[9])) + (z * m[10])) + m[11]);
        fe10_acc(o, r, &lv);
    }
    const double B0 = b[0], B1 = b[1], B2 = b[2], B3 = b[3], B4 = b[4], B5 = b[5];
    fe10_corner(o, m, B0, B1, B5, 0, &lv);
    fe10_corner(o, m, B0, B4, B2, 0, &lv);
    fe10_corner(o, m, B0, B4, B5, 0, &lv);
    fe10_corner(o, m, B3, B1, B2, 0, &lv);
    fe10_corner(o, m, B3, B1, B5, 0, &lv);
    fe10_corner(o, m, B3, B4, B2, 0, &lv);
    fe10_corner(o, m, B3, B4, B5, 1, &lv);
    w32(0x10210CD0, lv);
    for (int k = 0; k < 6; k++) w32(out + 4u * k, (uint32_t)o[k]);
    return lv;
}

/* 0x10094240 body; returns eax, sets ecx/edx through the pointers */
static uint32_t n_94240(uint32_t idx, uint32_t *pecx, uint32_t *pedx) {
    const uint32_t eab0 = MEM32(0x1014EAB0), eb24 = MEM32(0x1014EB24);
    const uint32_t u = MEM32(eb24 + idx * 4), v = MEM32(eab0 + idx * 4);
    if (v < u && u != 0) { *pecx = eab0; *pedx = idx * 3; return MEM32(0x1014EB20) + idx * 0x18u; }
    const uint32_t fr = MEM32(0x10136F7C);
    if (!(u < fr)) { *pecx = idx * 3; *pedx = MEM32(0x1014EB20); return *pedx + idx * 0x18u; }
    g_recomp94++;
    w32(eb24 + idx * 4, fr);
    n_e150(idx, 0x101385F0u);
    int32_t bx[6];
    n_940f0(idx, bx);
    *pecx = n_fe10(bx, idx, 0x101385F0u);
    *pedx = idx * 3;
    return MEM32(0x1014EB20) + idx * 0x18u;
}

/* 0x10094240 from a native caller (honours EM4_LIFTED_VIS2=10094240); sp = esp before its push */
static uint32_t call94240(uint32_t idx, uint32_t sp, uint32_t *pecx, uint32_t *pedx) {
    if (g_mode[V_94240] == 1) {
        FIX_LOCALS;
        esp = sp;
        PUSH32(esp, idx);
        RECOMP_CALL(sub_10094240_lifted);
        esp = sp;
        *pecx = ecx; *pedx = edx;
        return eax;
    }
    return n_94240(idx, pecx, pedx);
}

static void n94240_entry(void) {
    const uint32_t E = esp;
    uint32_t c, d;
    const uint32_t a = n_94240(MEM32(E + 4), &c, &d);
    eax = a; ecx = c; edx = d;
    fl_add(E - 0x58u, 0x58u);
    esp = E + 4;
}

void sub_10094240(void) {
    const int m = mode(V_94240);
    if (m == 1) { sub_10094240_lifted(); return; }
    if (m == 0) { n94240_entry(); return; }
    const uint32_t idx = MEM32(esp + 4);
    g_rg_n = 0;
    rg_add(MEM32(0x1014EB20) + idx * 0x18u, 0x18); rg_add(MEM32(0x1014EB24) + idx * 4, 4);
    rg_add(0x101385F0u, 0x40); rg_add(0x10210CD0u, 4); rg_add(esp + 4, 0xC);
    check_run(V_94240, n94240_entry, sub_10094240_lifted, 1);
}

/* ================================================================== 0x100C8200 */
/* guest call with the args already pushed; esp as the original has it before the call */
#define GCALL(fn) do { FIX_LOCALS; RECOMP_CALL(fn); } while (0)

static int c8200_growth_needed(uint32_t ctx, uint32_t sec);

static void n_c8200(void) {
    const uint32_t E = esp, F1 = E - 0x5Cu;
    const uint32_t s_ebx = ebx, s_ebp = ebp, s_esi = esi, s_edi = edi;
    MEM32(E - 0x10) = 0; MEM32(E - 0xC) = 0; MEM32(E - 8) = 0; MEM32(E - 4) = 0;    /* local vector */
    const uint32_t ctx = MEM32(0x10144A14);          /* GetCurrentContext 0x10031930 */
    const uint32_t sec = (uint32_t)((int32_t)(int16_t)MEM16(E + 4) * 100);
    uint32_t r_eax = MEM32(0x10151C20), r_edx = sec;
    uint32_t r_ecx = MEM16(sec + r_eax + 0x24);
    uint32_t end = MEM16(sec + r_eax + 0x26) + r_ecx;
    w32(E + 4, r_ecx);
    unsigned long long it = 0;
    if (r_ecx < end) {
        for (;;) {
            const uint32_t id16 = MEM16(MEM32(0x1015BC48) + r_ecx * 2);
            const uint32_t si = (uint32_t)(int32_t)(int16_t)id16;
            it++;
            if (MEM32(MEM32(0x1014EB08) + si * 4) == MEM32(0x10136F7C)) goto next_noreload;
            const uint32_t mdl = MEM32(MEM32(0x1014EAFC) + si * 4);
            if (!mdl) goto next_noreload;
            {
                uint32_t dc, dd;
                const uint32_t P = call94240(si, F1, &dc, &dd);
                if ((int32_t)MEM32(MEM32(0x1014EB44) + si * 4) > 0) {
                    /* distance: vector camera - box centre, length 0x1000A620 (guest, x87 result) */
                    for (int k = 0; k < 3; k++) {
                        const uint32_t s = MEM32(P + 0xC + 4u * k) + MEM32(P + 4u * k);
                        const uint32_t h = (uint32_t)((int32_t)(s - (uint32_t)((int32_t)s >> 31)) >> 1);
                        MEM32(E - 0x10 + 4u * k) = RF(FD(0x1020A5A4 + 4u * k) - (double)(int32_t)h);
                    }
                    esp = F1;
                    PUSH32(esp, E - 0x10);
                    logw(0x10210CCC, 4);
                    GCALL(sub_1000A620);
                    const double len = fp_pop();
                    esp = F1;
                    const double prod = FD(MEM32(0x1014EB74) + si * 4) * FD(mdl + 0x28);
                    const uint32_t iv = fist((double)BFLT(RF(len - prod)));
                    w32(0x10210CD0, iv);
                    if ((int32_t)iv > (int32_t)MEM32(MEM32(0x1014EB44) + si * 4)) goto next_reload;
                }
                /* frustum test on the float box */
                for (int k = 0; k < 3; k++) {
                    MEM32(F1 + 0x28 + 4u * k) = MEM32(P + 4u * k);
                    MEM32(F1 + 0x1C + 4u * k) = MEM32(P + 0xC + 4u * k);
                    MEM32(F1 + 0x40 + 4u * k) = FBITS((float)(double)(int32_t)MEM32(P + 4u * k));
                    MEM32(F1 + 0x34 + 4u * k) = FBITS((float)(double)(int32_t)MEM32(P + 0xC + 4u * k));
                }
                esp = F1;
                PUSH32(esp, MEM32(0x1020C758) * 0x22Cu + 0x1021C4E0u);
                PUSH32(esp, F1 + 0x34);
                PUSH32(esp, F1 + 0x40);
                GCALL(sub_100BEE50);
                esp = F1;
                if (!(eax & 0xFF)) goto next_reload;
                const uint32_t np = MEM32(0x1020A5BC);
                for (uint32_t j = 0; j < np; j++) {
                    PUSH32(esp, MEM32(0x10151BA0 + j * 4));
                    PUSH32(esp, F1 + 0x1C);
                    PUSH32(esp, F1 + 0x28);
                    GCALL(sub_100BF1E0);
                    esp = F1;
                    if (!(eax & 0xFF)) goto next_reload;
                }
                /* visible: context arrays (growth through the guest), stamps, list */
                uint32_t sz = MEM32(ctx + 0x10);
                if (si >= sz) {
                    uint32_t n = sz < 0x10u ? 0x10u : sz;
                    while (n < si + 1) n += n;
                    PUSH32(esp, n); ecx = ctx + 0xC; GCALL(sub_1000B580); esp = F1;
                    g_untracked = 1; g_grow++;
                }
                w8(MEM32(ctx + 0x14) + si * 8, 1);
                sz = MEM32(ctx + 0x64);
                if (si >= sz) {
                    uint32_t n = sz < 0x10u ? 0x10u : sz;
                    while (n < si + 1) n += n;
                    PUSH32(esp, n); ecx = ctx + 0x60; GCALL(sub_10044A40); esp = F1;
                    g_untracked = 1; g_grow++;
                }
                w32(MEM32(ctx + 0x68) + si * 4, MEM32(0x10136F7C));
                w32(MEM32(0x1014EB08) + si * 4, MEM32(0x10136F7C));
                const uint32_t k = MEM32(0x1020A58C) + 1;
                w32(0x1020A58C, k);
                w16(MEM32(0x1014EB04) + k * 2, id16);
            }
        next_reload:
            r_eax = MEM32(0x10151C20); r_edx = sec; r_ecx = MEM32(E + 4);
        next_noreload:
            end = MEM16(r_edx + r_eax + 0x24) + MEM16(r_edx + r_eax + 0x26);
            r_ecx++;
            w32(E + 4, r_ecx);
            if (!(r_ecx < end)) break;
        }
    }
    ebx = s_ebx; ebp = s_ebp; esi = s_esi; edi = s_edi;
    eax = r_eax; ecx = r_ecx; edx = r_edx;
    fl_add(E - 0x4Cu, 0x4Cu);
    esp = E + 4;
    (void)it;
}

/* would the native run grow a context array (not reproducible in check mode)? */
static int c8200_growth_needed(uint32_t ctx, uint32_t sec) {
    const uint32_t base = MEM32(0x10151C20);
    const uint32_t c = MEM16(sec + base + 0x24), end = c + MEM16(sec + base + 0x26);
    for (uint32_t i = c; i < end; i++) {
        const uint32_t si = (uint32_t)(int32_t)(int16_t)MEM16(MEM32(0x1015BC48) + i * 2);
        if (si >= MEM32(ctx + 0x10) || si >= MEM32(ctx + 0x64)) return 1;
    }
    return 0;
}

void sub_100C8200(void) {
    const int m = mode(V_C8200);
    if (m == 1) { sub_100C8200_lifted(); return; }
    if (m == 0) { n_c8200(); return; }
    const uint32_t ctx = MEM32(0x10144A14);
    const uint32_t sec = (uint32_t)((int32_t)(int16_t)MEM16(esp + 4) * 100);
    if (c8200_growth_needed(ctx, sec)) { g_skip[V_C8200]++; sub_100C8200_lifted(); return; }
    const uint32_t base = MEM32(0x10151C20);
    const uint32_t c = MEM16(sec + base + 0x24), end = c + MEM16(sec + base + 0x26);
    g_rg_n = 0;
    for (uint32_t i = c; i < end; i++) {
        const uint32_t si = (uint32_t)(int32_t)(int16_t)MEM16(MEM32(0x1015BC48) + i * 2);
        rg_add(MEM32(0x1014EB08) + si * 4, 4); rg_add(MEM32(0x1014EB20) + si * 0x18u, 0x18);
        rg_add(MEM32(0x1014EB24) + si * 4, 4); rg_add(MEM32(ctx + 0x14) + si * 8, 1); rg_add(MEM32(ctx + 0x68) + si * 4, 4);
    }
    rg_add(0x1020A58C, 4); rg_add(MEM32(0x1014EB04) + MEM32(0x1020A58C) * 2 + 2, (end - c) * 2);
    rg_add(0x10210CD0, 4); rg_add(0x10210CCC, 4); rg_add(0x101385F0, 0x40); rg_add(esp + 4, 0xC);
    check_run(V_C8200, n_c8200, sub_100C8200_lifted, end - c);
}

/* ================================================================== 0x100C76A0 */
static void c76_fatal_list(uint32_t F, uint32_t n) {        /* "Maximum Assignment List Size exceeded!" */
    esp = F;
    PUSH32(esp, 0x4000u); PUSH32(esp, n); PUSH32(esp, 0x10106C14u); PUSH32(esp, 3); PUSH32(esp, 0x101448A8u);
    GCALL(sub_100145F0);
    esp = F;
    g_untracked = 1;
}

/* append entity si to the assignment list of sector secid (0x100C7855 / 0x100C793F / 0x100C7A12);
 * on entry *pecx = list count, already incremented and stored */
static inline void c76_link(uint32_t F, uint32_t si, uint32_t secid, uint32_t *pecx, uint32_t *pedx, uint32_t *peax) {
    uint32_t r_ecx = *pecx;
    if (r_ecx > 0x4000u) { c76_fatal_list(F, r_ecx); r_ecx = MEM32(0x102682A8); }
    uint32_t r_edx = MEM32(0x10151C20);
    const uint32_t off = (uint32_t)((int32_t)secid * 100);
    const uint32_t tail = MEM16(off + r_edx + 0x26);
    if (MEM16(off + r_edx + 0x24) == 0) {
        w16(off + r_edx + 0x24, r_ecx);
        r_ecx = MEM32(0x102682A8); r_edx = MEM32(0x10151C20);
    }
    w32(r_ecx * 8 + 0x10248118u, si);
    w32(r_ecx * 8 + 0x1024811Cu, 0);
    w16(off + r_edx + 0x26, r_ecx);
    r_ecx = MEM32(0x102682A8);                      /* every exit reloads it (0x100C78C3 / 0x100C7A7E / 0x100C7985) */
    if (tail) w32(tail * 8 + 0x1024811Cu, r_ecx);
    *pecx = r_ecx; *pedx = r_edx; *peax = off;
}

static void n_c76a0(void) {
    const uint32_t E = esp, F = E - 0x42Cu;
    const uint32_t s_ebx = ebx, s_ebp = ebp, s_esi = esi, s_edi = edi;
    uint32_t r_eax, r_ecx = ecx, r_edx = edx, r_ebx = 0;
    unsigned long long it = 0;
    w32(0x102682A0, 0); w32(0x102682A8, 0);
    const uint32_t mask = MEM32(MEM32(0x10144A14) + 0x110);
    r_eax = MEM32(0x1014EA7C);
    uint32_t si = 1;
    if (r_eax >= 1) {
        r_ecx = MEM32(0x102682A8);
        uint32_t posoff = 0x10;
        const double one = FD(0x100F9BA8);
        do {
            it++;
            r_edx = MEM32(MEM32(0x1014EAFC) + si * 4);
            if (!r_edx) goto next;
            r_eax = MEM32(0x1014EB60);
            if (MEM8(r_eax + si)) goto next;
            r_eax = MEM32(0x1014EB5C);
            if (!(MEM32(r_eax + si * 4) & mask)) goto next;
            {
                const uint32_t mdl = r_edx;
                if (FD(mdl + 0x28) < one) goto next;      /* fcomp / fnstsw / test ah,5 / jnp */
                r_eax = MEM32(mdl + 0x1C);
                if (r_eax < 1) goto next;
                uint32_t bp = 1;
                {
                    const uint32_t pos = MEM32(0x1014EA9C) + posoff;
                    MEM32(F + 0x1C) = fdf(MEM32(pos)); MEM32(F + 0x20) = fdf(MEM32(pos + 4)); MEM32(F + 0x24) = fdf(MEM32(pos + 8));
                    MEM32(F + 0x28) = RF(FD(MEM32(0x1014EB74) + si * 4) * FD(mdl + 0x28));
                }
                r_eax = MEM32(MEM32(0x1014EAB0) + si * 4);
                r_edx = MEM32(0x1014EB3C);
                uint32_t secid;
                if (r_eax < MEM32(r_edx + si * 4) && (r_eax = MEM32(0x1014EAE0), MEM8(r_eax + si) < 2)) {
                    /* unchanged entity: one entry for its sector */
                    r_edx = MEM32(0x1014EAD8);
                    r_ecx++;
                    w32(0x102682A8, r_ecx);
                    secid = (uint32_t)(int32_t)(int16_t)MEM16(r_edx + si * 2);
                    c76_link(F, si, secid, &r_ecx, &r_edx, &r_eax);
                    goto next;
                }
                /* moved entity (0x100C77A6) */
                g_heavy++;
                r_eax = MEM32(0x1014EAD8);
                r_eax = (r_eax & 0xFFFF0000u) | MEM16(r_eax + si * 2);
                if ((r_eax & 0xFFFF) != 0) {
                    r_ecx = MEM32(0x1014EADC);
                    if (MEM8(r_ecx + si)) { w8(r_ecx + si, 0); goto calc; }
                    r_edx = (uint32_t)((int32_t)(int16_t)(r_eax & 0xFFFF) * 100);
                    r_eax = MEM32(0x10151C20);
                    esp = F;
                    PUSH32(esp, F + 0x1C);
                    r_ecx = r_edx + r_eax + 0x40;
                    PUSH32(esp, r_ecx);
                    logw(0x10210CD0, 4);
                    ecx = r_ecx; edx = r_edx; eax = r_eax; esi = si; ebp = bp; ebx = 0; edi = posoff;
                    GCALL(sub_100C2240);
                    esp = F;
                    r_eax = eax; r_ecx = ecx; r_edx = edx;
                    if (!(r_eax & 0xFF)) goto after_calc;
                }
            calc:
                {
                    uint32_t dc, dd;
                    esi = si; ebp = bp; ebx = 0; edi = posoff;
                    const uint32_t P = call94240(si, F, &dc, &dd);
                    MEM32(F - 4) = si;              /* push esi (the argument slot of 0x10094240) */
                    esp = F - 4;
                    PUSH32(esp, F + 0x1C);
                    PUSH32(esp, P);
                    logw(0x10138984, 4); if (g_log) ul_push(0x102682B0, 1);
                    eax = P; ecx = dc; edx = dd;
                    GCALL(sub_100C7190);
                    esp = F;
                    r_eax = eax;
                    r_ecx = MEM32(0x1014EAD8);
                    w16(r_ecx + si * 2, r_eax);
                }
            after_calc:
                {
                    r_edx = MEM32(0x1014EAD8);
                    const uint32_t di = (uint32_t)(int32_t)(int16_t)MEM16(r_edx + si * 2);
                    esp = F;
                    PUSH32(esp, F + 0x2C); PUSH32(esp, di); PUSH32(esp, si);
                    eax = F + 0x2C; edx = r_edx; ecx = r_ecx; esi = si; ebp = bp; ebx = 0; edi = di;
                    GCALL(sub_100C6FA0);
                    esp = F;
                    const uint32_t res = eax;
                    r_ecx = MEM32(0x1014EB3C); r_edx = MEM32(0x10136F7C);
                    w32(r_ecx + si * 4, r_edx);
                    if (!(res & 0xFF)) {
                        r_eax = MEM32(0x1014EAE0);
                        w8(r_eax + si, 1);
                        r_ecx = MEM32(0x1014EAD8);
                        w16(r_ecx + si * 2, di);
                        r_ecx = MEM32(0x102682A8) + 1;
                        w32(0x102682A8, r_ecx);
                        c76_link(F, si, di, &r_ecx, &r_edx, &r_eax);
                        goto next;
                    }
                    if ((res & 0xFF) == 2) {
                        r_edx = (r_edx & ~0xFFu) | MEM8(F + 0x2C);
                        r_eax = MEM32(0x1014EAE0);
                        w8(r_eax + si, r_edx);
                        r_ecx = (r_ecx & 0xFFFF0000u) | MEM16(F + 0x30);
                        r_edx = MEM32(0x1014EAD8);
                        w16(r_edx + si * 2, r_ecx);
                    } else if ((res & 0xFF) == 1) {
                        r_ecx = (r_ecx & ~0xFFu) | MEM8(F + 0x2C);
                        r_edx = MEM32(0x1014EAE0);
                        w8(r_edx + si, r_ecx);
                        r_eax = (res & 0xFFFF0000u) | MEM16(F + 0x30);
                        r_ecx = MEM32(0x1014EAD8);
                        w16(r_ecx + si * 2, r_eax);
                    } else {
                        r_eax = res;
                        goto reload_ecx;
                    }
                    if (MEM32(F + 0x2C) < 1) goto reload_ecx;
                    r_ecx = MEM32(0x102682A8);
                    do {
                        r_ecx++;
                        w32(0x102682A8, r_ecx);
                        c76_link(F, si, MEM32(F + bp * 4 + 0x2C), &r_ecx, &r_edx, &r_eax);
                        r_eax = MEM32(F + 0x2C);
                        bp++;
                    } while (bp <= r_eax);
                    goto next;
                }
            }
        reload_ecx:
            r_ecx = MEM32(0x102682A8);
        next:
            r_eax = MEM32(0x1014EA7C);
            si++;
            posoff += 0x10;
        } while (si <= r_eax);
        si = 1;
    }
    /* dynamic world array: per sector its entities in list order (0x100C7AA2) */
    if (!(MEM32(0x1020C754) < si)) {
        uint32_t sno = si, so = 0x64;
        do {
            r_ecx = MEM32(0x10151C20);
            if (MEM16(so + r_ecx + 0x24) != 0) {
                r_eax = MEM32(0x1015BC48);
                if (!r_eax) {
                    r_edx = MEM32(0x1014EA7C);
                    esp = F;
                    PUSH32(esp, r_edx + r_edx + 2);
                    { FIX_LOCALS; RECOMP_ICALL(MEM32(0x100F999C)); }
                    esp = F;
                    g_untracked = 1;
                    uint32_t p = eax;
                    w32(0x1015BC48, p);
                    if (!p) {
                        PUSH32(esp, 0x10106A2Cu); PUSH32(esp, 0x101448A8u);
                        GCALL(sub_100149A0);
                        esp = F;
                        p = MEM32(0x1015BC48);
                    }
                    const uint32_t nb = MEM32(0x1014EA7C) * 2 + 2;
                    memset((void *)ADDR(p), 0, nb);
                    r_eax = MEM32(0x1014EA7C);
                    w32(0x10210C38, r_eax);
                    r_edx = MEM32(0x10210C3C) + r_eax * 2 + 2;
                    w32(0x10210C3C, r_edx);
                    r_eax = MEM32(0x1015BC48);
                }
                r_ecx = MEM32(0x102682A0);
                r_edx = MEM32(0x10151C20);
                uint32_t bp = MEM16(so + r_edx + 0x24);
                r_ecx++;
                const uint32_t first = r_ecx;
                for (;;) {
                    r_ecx = MEM32(0x10210C38);
                    const uint32_t cur = MEM32(0x102682A0);
                    r_edx = r_ecx - 1;
                    if (!(cur < r_edx)) {
                        /* grow by 0x800 entries (or free at the wrap value) */
                        g_untracked = 1;
                        r_edx = r_ecx + 0x800;
                        if (!r_edx) {
                            if (r_eax) { esp = F; PUSH32(esp, r_eax); { FIX_LOCALS; RECOMP_ICALL(MEM32(0x100F9998)); } esp = F; }
                            r_eax = 0;
                        } else {
                            esp = F;
                            PUSH32(esp, r_ecx + r_ecx + 0x1002);
                            { FIX_LOCALS; RECOMP_ICALL(MEM32(0x100F999C)); }
                            esp = F;
                            w32(0x10210C40, eax);
                            r_eax = MEM32(0x10210C38);
                            w32(0x10210C3C, MEM32(0x10210C3C) + r_eax * 2 + 0x1002);
                            if (!(r_eax < r_eax + 0x800)) {
                                PUSH32(esp, 0x101069ECu); PUSH32(esp, 0x57Eu); PUSH32(esp, 0x101069A0u); PUSH32(esp, 0x101448A8u);
                                GCALL(sub_100149A0);
                                esp = F;
                                r_eax = MEM32(0x10210C38);
                            }
                            memset((void *)ADDR(MEM32(0x10210C40)), 0, r_eax * 2 + 0x1002);
                            r_edx = r_eax * 2 + 0x1002;
                            memmove((void *)ADDR(MEM32(0x10210C40)), (void *)ADDR(MEM32(0x1015BC48)), MEM32(0x10210C38) * 2 + 2);
                            r_eax = MEM32(0x1015BC48);
                            if (r_eax) { esp = F; PUSH32(esp, r_eax); { FIX_LOCALS; RECOMP_ICALL(MEM32(0x100F9998)); } esp = F; }
                            r_eax = MEM32(0x10210C40);
                        }
                        r_ecx = MEM32(0x10210C38) + 0x800;
                        w32(0x1015BC48, r_eax);
                        w32(0x10210C38, r_ecx);
                    }
                    r_ecx = MEM32(0x102682A0) + 1;
                    r_edx = (r_edx & 0xFFFF0000u) | MEM16(bp * 8 + 0x10248118u);
                    w32(0x102682A0, r_ecx);
                    w16(r_eax + r_ecx * 2, r_edx);
                    bp = MEM32(bp * 8 + 0x1024811Cu);
                    r_ebx++;
                    if (!bp) break;
                    r_eax = MEM32(0x1015BC48);
                }
                r_eax = MEM32(0x10151C20);
                r_ecx = (r_ecx & 0xFFFF0000u) | (first & 0xFFFF);
                w16(so + r_eax + 0x24, r_ecx);
                r_edx = MEM32(0x10151C20);
                w16(so + r_edx + 0x26, r_ebx);
                r_ebx = 0;
            }
            r_eax = sno + 1;
            r_ecx = MEM32(0x1020C754);
            so += 0x64;
            sno = r_eax;
        } while (r_eax <= r_ecx);
    }
    ebx = s_ebx; ebp = s_ebp; esi = s_esi; edi = s_edi;
    eax = r_eax; ecx = r_ecx; edx = r_edx;
    fl_add(E - 0x41Cu, 0x41Cu);
    esp = E + 4;
    (void)it;
}

void sub_100C76A0(void) {
    const int m = mode(V_C76A0);
    if (m == 1) { sub_100C76A0_lifted(); return; }
    if (m == 0) { n_c76a0(); return; }
    const uint32_t n = MEM32(0x1014EA7C) + 1;
    g_rg_n = 0;
    rg_add(MEM32(0x1014EADC), n); rg_add(MEM32(0x1014EAE0), n); rg_add(MEM32(0x1014EAD8), n * 2); rg_add(MEM32(0x1014EB3C), n * 4);
    rg_add(0x10248118u, 0x4002u * 8); rg_add(MEM32(0x10151C20), (MEM32(0x1020C754) + 1) * 100);
    rg_add(0x102682A0, 4); rg_add(0x102682A8, 4); rg_add(0x10210C38, 12);
    if (MEM32(0x1015BC48)) rg_add(MEM32(0x1015BC48), MEM32(0x10210C38) * 2 + 2);
    /* vision71 .data whole: the moved-entity helpers (0x100C7190 / 0x100C6FA0) keep static state there; restoring it
     * before the lifted run makes their second execution see the same inputs */
    /* except the u16 traversal stamp 0x10248074 (inc in 0x100BCE49): the helpers mark visited portals/sectors in heap
     * objects with it; those marks are not rolled back, so the second (lifted) traversal skips some and counts less */
    rg_add(0x10136000u, 0x10248074u - 0x10136000u);
    rg_add(0x10248076u, 0x10278D54u - 0x10248076u);
    check_run(V_C76A0, n_c76a0, sub_100C76A0_lifted, n);
}

/* ================================================================== 0x1000A8C0 / 0x1004EDD0 */
/* UpdateEntityChangedStatus(e); E = esp at its entry (return address). Registers as the original leaves them. */
static void n_a8c0(uint32_t e, uint32_t E, uint32_t *pa, uint32_t *pc, uint32_t *pd) {
    uint32_t r_eax = *pa, r_ecx = *pc, r_edx = *pd;
    if (MEM8(e + 0xB0) & 9) {
        r_eax = MEM32(0x10136F7C) + 1;
        w32(MEM32(0x1014EAB8) + MEM32(e + 0xD8) * 4, r_eax);
        r_eax = MEM32(0x10136F7C) - 1;
        w32(MEM32(0x1014EB00) + MEM32(e + 0xD8) * 4, r_eax);
        r_eax = (MEM32(e + 0xD8) << 4) + MEM32(0x1014EA9C);
        r_edx = MEM32(e + 0x38); w32(r_eax, r_edx);         /* GetPosition 0x10028870 */
        r_edx = MEM32(e + 0x3C); w32(r_eax + 4, r_edx);
        r_ecx = MEM32(e + 0x40); w32(r_eax + 8, r_ecx);
    }
    if ((MEM8(e + 0xB0) & 0xB) || ((MEM8(e + 0xF0) & 1) && (MEM32(e + 0xEC) & 0x18000u))) {
        r_ecx = MEM32(0x10136F7C) + 1;
        w32(MEM32(0x1014EAB0) + MEM32(e + 0xD8) * 4, r_ecx);
        r_edx = MEM32(e + 0xEC) | 0x00800000u;
        w32(e + 0xEC, r_edx);
        const uint32_t dst = MEM32(0x1014EA94) + MEM32(e + 0xD8) * 0x24u;
        /* GetRotationMatrix 0x10028B70 */
        if ((MEM8(e + 0xB0) & 0x20) && (MEM8(e + 0xB4) & 1)) {
            const uint32_t s_esi = esi, s_edi = edi;
            esp = E - 4;                            /* push esi */
            esi = e;
            PUSH32(esp, dst);
            logw(e + 0x78, 0x24); logw(e + 0xB4, 4); logw(dst, 0x24);
            ecx = e; eax = dst; edx = r_edx;
            GCALL(sub_10028B70);
            esp = E;
            esi = s_esi; edi = s_edi;
            r_eax = eax; r_ecx = ecx; r_edx = edx;
            g_guest_rot++;
        } else {
            w32(dst, fdf(MEM32(e + 0x78)));
            for (int k = 1; k < 9; k++) w32(dst + 4u * k, MEM32(e + 0x78 + 4u * k));
            r_eax = dst; r_ecx = MEM32(dst + 0x1C); r_edx = MEM32(dst + 0x20);
        }
    }
    const uint32_t b0 = MEM32(e + 0xB0);
    if (b0 & 0x10000u) {
        const uint32_t f = MEM32(0x10136F7C);
        r_ecx = f + 1; r_edx = MEM32(e + 0xD8); r_eax = MEM32(0x1014EAB4);
        w32(r_eax + r_edx * 4, r_ecx);
        g_flag_a = f; g_flag_b = 1; g_flag_cf = 0; g_flag_k = FK_INC;
    } else {
        g_flag_a = b0; g_flag_b = 0x10000u; g_flag_cf = 0; g_flag_k = FK_TEST;
    }
    *pa = r_eax; *pc = r_ecx; *pd = r_edx;
}

static void a8c0_entry(void) {
    const uint32_t E = esp;
    uint32_t a = eax, c = ecx, d = edx;
    n_a8c0(ecx, E, &a, &c, &d);
    eax = a; ecx = c; edx = d;
    esp = E + 4;
}

void sub_1000A8C0(void) {
    const int m = mode(V_A8C0);
    if (m == 1) { sub_1000A8C0_lifted(); return; }
    if (m == 0) { a8c0_entry(); return; }
    const uint32_t e = ecx, idx = MEM32(e + 0xD8);
    g_rg_n = 0;
    rg_add(e + 0xB0, 8); rg_add(e + 0xEC, 4); rg_add(e + 0x78, 0x24);
    rg_add(MEM32(0x1014EAB8) + idx * 4, 4); rg_add(MEM32(0x1014EB00) + idx * 4, 4); rg_add(MEM32(0x1014EA9C) + idx * 16, 12);
    rg_add(MEM32(0x1014EAB0) + idx * 4, 4); rg_add(MEM32(0x1014EA94) + idx * 0x24, 0x24); rg_add(MEM32(0x1014EAB4) + idx * 4, 4);
    check_run(V_A8C0, a8c0_entry, sub_1000A8C0_lifted, 1);
}

static void n_edd0(void) {
    const uint32_t E = esp;
    const uint32_t s_ebx = ebx, s_esi = esi, s_edi = edi;
    uint32_t r_eax = eax, r_ecx = ecx, r_edx = edx;
    const uint32_t n = MEM32(0x10138B00);
    if ((int32_t)n <= 0) {
        g_flag_a = n; g_flag_b = n; g_flag_cf = 0; g_flag_k = FK_TEST;
        esp = E + 4;
        return;
    }
    int32_t i = 0;
    do {
        r_eax = MEM32(0x101364A8);
        const uint32_t e = MEM32(r_eax + (uint32_t)i * 4);
        if (!e) goto next;
        r_eax = (r_eax & ~0xFFu) | MEM8(e + 0xE8);
        if (r_eax & 0xFF) {                         /* Free 0x1000A250 */
            esp = E - 0xC;
            ebx = n; edi = (uint32_t)i; esi = e; ecx = e; eax = r_eax; edx = r_edx;
            GCALL(sub_1000A250);
            esp = E - 0xC;
            r_eax = eax; r_ecx = ecx; r_edx = edx;
            g_untracked = 1; g_free++;
            goto next;
        }
        r_eax = MEM32(e + 0xB0);
        if (r_eax || (MEM32(e + 0xEC) & 0x18000u)) {
            r_ecx = e;
            esi = e; edi = (uint32_t)i; ebx = n;
            n_a8c0(e, E - 0x10, &r_eax, &r_ecx, &r_edx);
        }
        r_ecx = MEM32(e + 0xEC) & 0xFFFE7FFFu;
        r_eax = MEM32(e + 0xB0) & 0xFFFFFFE0u;
        w32(e + 0xEC, r_ecx);
        w32(e + 0xB0, r_eax);
    next:
        i++;
    } while (i < (int32_t)n);
    g_flag_a = (uint32_t)i; g_flag_b = n; g_flag_cf = 0; g_flag_k = FK_CMP;
    ebx = s_ebx; esi = s_esi; edi = s_edi;
    eax = r_eax; ecx = r_ecx; edx = r_edx;
    esp = E + 4;
}

void sub_1004EDD0(void) {
    const int m = mode(V_EDD0);
    if (m == 1) { sub_1004EDD0_lifted(); return; }
    if (m == 0) { n_edd0(); return; }
    const uint32_t n = MEM32(0x10138B00), ne = MEM32(0x1014EA7C) + 1;
    for (int32_t i = 0; i < (int32_t)n; i++) {             /* Free cannot run twice */
        const uint32_t e = MEM32(MEM32(0x101364A8) + (uint32_t)i * 4);
        if (e && MEM8(e + 0xE8)) { g_skip[V_EDD0]++; sub_1004EDD0_lifted(); return; }
    }
    g_rg_n = 0;
    for (int32_t i = 0; i < (int32_t)n; i++) {
        const uint32_t e = MEM32(MEM32(0x101364A8) + (uint32_t)i * 4);
        if (e) { rg_add(e + 0xB0, 8); rg_add(e + 0xEC, 4); rg_add(e + 0x78, 0x24); }
    }
    rg_add(MEM32(0x1014EAB8), ne * 4); rg_add(MEM32(0x1014EB00), ne * 4); rg_add(MEM32(0x1014EA9C), ne * 16);
    rg_add(MEM32(0x1014EAB0), ne * 4); rg_add(MEM32(0x1014EA94), ne * 0x24); rg_add(MEM32(0x1014EAB4), ne * 4);
    check_run(V_EDD0, n_edd0, sub_1004EDD0_lifted, n);
}

/* ================================================================== 0x100269B0 GetSequenceByID */
static void n_269b0(void) {
    const uint32_t E = esp, self = ecx, id = MEM32(E + 4);
    uint32_t r_eax, r_ecx = ecx, r_edx = edx;
    uint32_t i = 0;
    if (MEM32(self + 0x44) != 0) {
        do {
            r_eax = MEM32(self + 0x4C);
            if (!(i < r_eax)) {                     /* DynArray growth 0x10044A40 */
                if (r_eax < 0x10u) r_eax = 0x10u;
                r_ecx = i + 1;
                while (r_eax < r_ecx) r_eax += r_eax;
                const uint32_t s_ebx = ebx, s_ebp = ebp, s_esi = esi, s_edi = edi;
                esp = E - 0x10;
                ebx = self; ebp = id; esi = i; edi = self + 0x48;
                PUSH32(esp, r_eax);
                ecx = self + 0x48; eax = r_eax; edx = r_edx;
                GCALL(sub_10044A40);
                r_ecx = ecx; r_edx = edx;
                ebx = s_ebx; ebp = s_ebp; esi = s_esi; edi = s_edi;
                g_untracked = 1; g_grow++;
            }
            r_eax = MEM32(MEM32(self + 0x50) + i * 4);
            if (r_eax && MEM32(r_eax + 0x18) == id) {
                g_flag_a = id; g_flag_b = id; g_flag_cf = 0; g_flag_k = FK_CMP;
                eax = r_eax; ecx = r_ecx; edx = r_edx;
                esp = E + 8;
                return;
            }
            i++;
        } while (i < MEM32(self + 0x44));
    }
    g_flag_a = 0; g_flag_b = 0; g_flag_cf = 0; g_flag_k = FK_TEST;
    eax = 0; ecx = r_ecx; edx = r_edx;
    esp = E + 8;
}

void sub_100269B0(void) {
    const int m = mode(V_269B0);
    if (m == 1) { sub_100269B0_lifted(); return; }
    if (m == 0) { n_269b0(); return; }
    if (MEM32(ecx + 0x4C) < MEM32(ecx + 0x44)) { g_skip[V_269B0]++; sub_100269B0_lifted(); return; }
    g_rg_n = 0;
    check_run(V_269B0, n_269b0, sub_100269B0_lifted, 1);
}
