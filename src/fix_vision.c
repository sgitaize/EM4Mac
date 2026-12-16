/*
 * fix_vision.c - native replacements for the hottest lifted vision71.dll functions in the running game
 * (docs/HOTSPOTS.md, profile build/scn/base1/r1_1512: vision71 is 52 % of the main thread).
 * Compiled like generated code (tools/apply_overrides.py renames the originals sub_X_lifted).
 *
 *   K1  0x10038150  VisRenderLoopHelper_cl::PerformHardwareOcclusionQuery. Its tail is a jmp into
 *       0x10048920, which the lifter inlined into this body (0x10048920 itself has no other caller), so
 *       the override replaces 0x10038150: the prologue stays a sequence of guest calls (as lifted), the
 *       0x10048920 part is native: the loop over all VisObjs (count [0x10144F24], array [0x10136E80]),
 *       0x10048760 (query bookkeeping per object: entry+4 bit 0 "due", bit 1 cleared, [obj+0x38]=0) and,
 *       when the slot vtable+0xC holds VisVisibilityObjectAABox_cl::Render 0x10048A10, that Render
 *       (distance test 0x10048450 in double like the lift, sets entry+4 bit 1). Other Render targets,
 *       the dynamic-array growth 0x1000B580, the GL bracket 0x100A2B30 / 0x100A1ED0 and the query draw
 *       0x100A1CC0 stay guest calls. Only without GL_NV_occlusion_query ([0x10144F73] == 0, i.e. no
 *       query handles: 0x100A1310 returns 0); with the extension the lifted original runs.
 *       Not skipped: the bits it sets decide which VisObjs 0x10048990 runs PerformQuery on in the next
 *       frame (that loop calls vtable+0x10 only for entries whose byte +4 is nonzero), i.e. it is the
 *       (re)test schedule of the VisObj culling, not dead query code.
 *   K2  0x1001AE90  "remember positions" (from OnFinishScene): entity pos -> old pos, light pos -> old pos,
 *       midpoint of every VisObj box, camera pos -> old pos. All memory it writes is reproduced,
 *       including its stack scratch, registers and the published flags; x87 arithmetic as the lift does
 *       it (double, float-rounded where the guest stores a float).
 *
 *   K1 step 2  0x10048990 (PerformQuery on VisObjs whose entry byte +4 is set; AABox PerformQuery 0x10048B30
 *       native, other vtable targets guest) and 0x1003A210 (visible VisObj / MeshBufferObject lists,
 *       WasVisibleLastFrame 0x100486B0 inlined, list growth through guest operator new/delete).
 *   K3  0x100663B0  PerformCollisionMeshTraceTest; calls whose hit would run the callback chain stay lifted.
 *
 * EM4_LIFTED_VIS=1   all of them as lifted (or a list of VAs, e.g. 10038150,1001AE90,100663B0,10048990,1003A210)
 * EM4_VIS_CHECK=1    run native and lifted on the same state, compare (or a list of VAs). Counts go to
 *                    stderr every 20 s and at exit ("[vis-check] ...").
 */
#define RECOMP_GENERATED_CODE
#include "recomp_types.h"
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <strings.h>
#include <time.h>

#pragma clang fp contract(off)

void sub_10038150_lifted(void);
void sub_1001AE90_lifted(void);
void sub_100663B0_lifted(void);
void sub_10012000(void);
void sub_10048920(void);            /* lifted standalone copy of the inlined tail (check mode only) */
void sub_10070BE0(void);
void sub_10070B90(void);
void sub_100A26D0(void);
void sub_100C81A0(void);
void sub_100A2BB0(void);
void sub_100A2B30(void);
void sub_100A1ED0(void);
void sub_1000B580(void);
void sub_100A1CC0(void);

#define FIX_LOCALS uint32_t _cf = 0, _flag_a = 0, _flag_b = 0, _flag_k = FK_NONE; (void)_cf

/* ------------------------------------------------------------------ switches, statistics */
enum { V_38150, V_1AE90, V_663B0, V_48990, V_3A210, NV };
static const uint32_t VVA[NV] = { 0x10038150, 0x1001AE90, 0x100663B0, 0x10048990, 0x1003A210 };
static signed char g_mode[NV];                      /* 0 native, 1 lifted, 2 check */
static int g_inited;
static unsigned long long g_calls[NV], g_bad[NV], g_skip[NV], g_items[NV];
static unsigned long long g_k1_other, g_k1_query, g_grow;
static unsigned long long g_k3_deleg, g_k3_tris, g_k3_in, g_k3_best;
static unsigned long long g_s2_other, g_s2_qres, g_s2_lgrow;
static unsigned long long g_badf[NV][8];            /* which field differed first */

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
            fprintf(stderr, "[vis-check] 0x%X: %llu checked (%llu items), %llu differences "
                    "[regs %llu mem %llu stack %llu x87 %llu], %llu not checked\n",
                    VVA[i], g_calls[i], g_items[i], g_bad[i], g_badf[i][0], g_badf[i][1], g_badf[i][2],
                    g_badf[i][3], g_skip[i]);
    if (g_mode[V_38150] == 2)
        fprintf(stderr, "[vis-check] 0x10038150: other Render targets %llu, query draws %llu, growth %llu\n",
                g_k1_other, g_k1_query, g_grow);
    if (g_mode[V_663B0] == 2)
        fprintf(stderr, "[vis-check] 0x100663B0: items = hits; triangles tested %llu, inside %llu, best-hit updates %llu, calls kept lifted (callback mode) %llu\n",
                g_k3_tris, g_k3_in, g_k3_best, g_k3_deleg);
    if (g_mode[V_48990] == 2 || g_mode[V_3A210] == 2)
        fprintf(stderr, "[vis-check] step 2: other PerformQuery targets %llu, query results %llu, list growth %llu\n",
                g_s2_other, g_s2_qres, g_s2_lgrow);
}
static void init(void) {
    if (g_inited) return;
    g_inited = 1;
    const char *l = getenv("EM4_LIFTED_VIS"), *c = getenv("EM4_VIS_CHECK");
    int any = 0;
    for (int i = 0; i < NV; i++) {
        g_mode[i] = sel(l, VVA[i]) ? 1 : sel(c, VVA[i]) ? 2 : 0;
        any |= g_mode[i] == 2;
        if (g_mode[i]) fprintf(stderr, "[vis] 0x%X %s\n", VVA[i], g_mode[i] == 1 ? "lifted" : "check");
    }
    if (any) atexit(stats);
}
static inline int mode(int i) { if (__builtin_expect(!g_inited, 0)) init(); return g_mode[i]; }
static void tick(void) {                            /* periodic stats in check mode (runs get killed) */
    static time_t last;
    time_t now = time(NULL);
    if (!last) last = now;
    if (now - last >= 20) { last = now; stats(); }
}

/* guest register/flag/x87 snapshot for check mode */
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
}
static int gs_x87_eq(const gstate_t *a, const gstate_t *b) {
    return a->top == b->top && !memcmp(a->st, b->st, sizeof a->st);
}

/* undo log of 32-bit guest writes (check mode) */
static uint32_t *g_ul_a, *g_ul_v, *g_ul_new;
static size_t g_ul_n, g_ul_cap;
static void ul_push(uint32_t a) {
    if (g_ul_n == g_ul_cap) {
        g_ul_cap = g_ul_cap ? g_ul_cap * 2 : 4096;
        g_ul_a = realloc(g_ul_a, g_ul_cap * 4); g_ul_v = realloc(g_ul_v, g_ul_cap * 4);
        g_ul_new = realloc(g_ul_new, g_ul_cap * 4);
    }
    g_ul_a[g_ul_n] = a; g_ul_v[g_ul_n] = MEM32(a); g_ul_n++;
}
#define W32(a, v) do { uint32_t _wa = (a), _wv = (v); if (LOG) ul_push(_wa); MEM32(_wa) = _wv; } while (0)

static inline uint32_t FBITS(float f) { uint32_t b; memcpy(&b, &f, 4); return b; }
static inline float BFLT(uint32_t b) { float f; memcpy(&f, &b, 4); return f; }
static inline double FD(uint32_t va) { return (double)BFLT(MEM32(va)); }
/* fld dword / fstp dword through the x87 (double in the lift): a real float->double->float, so a
 * signalling NaN comes out quiet as in the lift; the asm keeps clang from folding the pair away */
static inline uint32_t fdf(uint32_t b) {
    double d = (double)BFLT(b);
    __asm__ volatile("" : "+w"(d));
    return FBITS((float)d);
}

/* ================================================================== K2: 0x1001AE90 */
static inline __attribute__((always_inline)) void k2_body(const int LOG, unsigned long long *items) {
    FIX_LOCALS;
    const uint32_t E = esp, S = E - 0x3C;           /* S = esp after sub esp,0x30 and three pushes */
    unsigned long long it = 0;
    W32(S + 8, ebx); W32(S + 4, esi); W32(S, edi);
    /* entities: old pos = pos (GetPosition 0x100283A0 = this+0x38) */
    int32_t n = (int32_t)MEM32(0x10138B00);
    for (int32_t i = 0; i < n; i++) {
        uint32_t e = MEM32(MEM32(0x101364A8) + (uint32_t)i * 4);
        if (!e) continue;
        W32(S - 4, RECOMP_RETADDR);
        uint32_t x = MEM32(e + 0x38), y = MEM32(e + 0x3C), z = MEM32(e + 0x40);
        W32(e + 0x140, fdf(x)); W32(S + 0x34, z); W32(e + 0x148, z); W32(e + 0x144, fdf(y));
        it++;
    }
    /* lights */
    n = (int32_t)MEM32(0x10139098);
    for (int32_t i = 0; i < n; i++) {
        uint32_t l = MEM32(MEM32(0x101365C0) + (uint32_t)i * 4);
        if (!l) continue;
        uint32_t x = MEM32(l + 0x80), z = MEM32(l + 0x88), y = MEM32(l + 0x84);
        W32(S + 0x14, z); W32(l + 0xC4, z); W32(l + 0xBC, fdf(x)); W32(l + 0xC0, fdf(y));
        it++;
    }
    /* VisObjs: box midpoint; x sum stays on the x87 (double), y/z sums are stored as float */
    n = (int32_t)MEM32(0x10144F24);
    const double half = FD(0x100F9FA0);
    for (int32_t i = 0; i < n; i++) {
        uint32_t v = MEM32(MEM32(0x10136E80) + (uint32_t)i * 4);
        if (!v) continue;
        double xs = FD(v + 0xC) + FD(v + 0x1C);
        float ys = (float)(FD(v + 0x20) + FD(v + 0x10));
        W32(S + 0x10, FBITS(ys));
        float zs = (float)(FD(v + 0x24) + FD(v + 0x14));
        W32(S + 0x14, FBITS(zs));
        double xm = xs * half;
        double ym = (double)ys * half;
        float zm = (float)((double)zs * half);
        W32(S + 0x34, FBITS(zm));
        W32(v + 0x54, FBITS(zm)); W32(v + 0x4C, FBITS((float)xm)); W32(v + 0x50, FBITS((float)ym));
        it++;
    }
    /* main camera of the current context, then every camera: old pos = pos */
    uint32_t ctx = MEM32(0x10144A1C);
    W32(S - 4, RECOMP_RETADDR);                     /* call 0x10031920 */
    uint32_t cam = MEM32(ctx + 0x80);
    W32(S - 4, RECOMP_RETADDR);                     /* call 0x10031940 */
    W32(S - 4, S + 0x1C);                           /* push eax (&local vec) */
    W32(S + 0x1C, 0); W32(S + 0x20, 0); W32(S + 0x24, 0); W32(S + 0x28, 0);
    W32(S - 8, RECOMP_RETADDR);                     /* call 0x10013030 (ret 4) */
    uint32_t px = MEM32(cam + 0x18); W32(S + 0x1C, px);
    uint32_t py = MEM32(cam + 0x1C); W32(S + 0x20, py);
    uint32_t pz = MEM32(cam + 0x20); W32(S + 0x24, pz);
    W32(S - 4, RECOMP_RETADDR);                     /* call 0x10012B90 */
    uint32_t r_eax = cam + 0x88, r_ecx, r_edx;
    W32(r_eax, px); W32(r_eax + 4, py); W32(r_eax + 8, pz);
    r_ecx = pz; r_edx = py;
    n = (int32_t)MEM32(0x10138B0C);
    for (int32_t i = 0; i < n; i++) {
        r_edx = MEM32(0x101364C4);
        uint32_t c = MEM32(r_edx + (uint32_t)i * 4);
        if (!c) continue;
        W32(S - 4, S + 0x1C);
        W32(S - 8, RECOMP_RETADDR);
        px = MEM32(c + 0x18); W32(S + 0x1C, px);
        py = MEM32(c + 0x1C); W32(S + 0x20, py);
        pz = MEM32(c + 0x20); W32(S + 0x24, pz);
        W32(S - 4, RECOMP_RETADDR);
        r_eax = c + 0x88;
        W32(r_eax, px); W32(r_eax + 4, py); W32(r_eax + 8, pz);
        r_ecx = pz; r_edx = py;
        it++;
    }
    eax = r_eax; ecx = r_ecx; edx = r_edx;          /* ebx/esi/edi: pushed and popped, unchanged */
    _flag_a = S + 0xC; _flag_b = 0x30u;             /* add esp, 0x30 */
    _cf = (uint32_t)((uint32_t)(_flag_a + _flag_b) < (uint32_t)_flag_a);
    _flag_k = FK_ADD;
    RECOMP_FLAGS_OUT();
    esp = E + 4;                                    /* ret */
    if (items) *items += it;
}

void sub_1001AE90(void) {
    int m = mode(V_1AE90);
    if (m == 1) { sub_1001AE90_lifted(); return; }
    if (m == 0) { k2_body(0, NULL); return; }
    gstate_t s0, s1, s2;
    uint8_t stk1[0x44], stk2[0x44];
    const uint32_t E = esp, lo = E - 0x44;
    gs_save(&s0);
    g_ul_n = 0;
    k2_body(1, &g_items[V_1AE90]);
    gs_save(&s1);
    memcpy(stk1, (void *)ADDR(lo), sizeof stk1);
    for (size_t k = 0; k < g_ul_n; k++) g_ul_new[k] = MEM32(g_ul_a[k]);
    for (size_t k = g_ul_n; k-- > 0;) MEM32(g_ul_a[k]) = g_ul_v[k];
    gs_load(&s0);
    sub_1001AE90_lifted();
    gs_save(&s2);
    memcpy(stk2, (void *)ADDR(lo), sizeof stk2);
    int bad = 0;
    if (memcmp(s1.r, s2.r, sizeof s1.r) || s1.fk != s2.fk || s1.fa != s2.fa || s1.fb != s2.fb || s1.fcf != s2.fcf) {
        if (!bad++) g_badf[V_1AE90][0]++;
    }
    for (size_t k = 0; k < g_ul_n; k++)
        if (MEM32(g_ul_a[k]) != g_ul_new[k]) {
            if (!bad++) {
                g_badf[V_1AE90][1]++;
                if (g_bad[V_1AE90] < 20)
                    fprintf(stderr, "[vis-check] 1AE90 mem 0x%08X lifted %08X native %08X\n",
                            g_ul_a[k], MEM32(g_ul_a[k]), g_ul_new[k]);
            }
        }
    if (memcmp(stk1, stk2, sizeof stk1)) { if (!bad++) g_badf[V_1AE90][2]++; }
    if (!gs_x87_eq(&s1, &s2)) { if (!bad++) g_badf[V_1AE90][3]++; }
    g_calls[V_1AE90]++;
    if (bad) g_bad[V_1AE90]++;
    tick();
}

/* ================================================================== K1: 0x10038150 / 0x10048920 */
/* inline size check of DynArray<8 B> at ctx+0x34 ({?, size @+4, data @+8}) before an index: grow via
 * 0x1000B580 (thiscall, ret 4) to the next power of two >= max(16, idx+1), as every caller does */
static inline void arr_need(uint32_t ctx, uint32_t idx) {
    uint32_t sz = MEM32(ctx + 0x38);
    if (__builtin_expect(idx < sz, 1)) return;
    FIX_LOCALS;
    uint32_t n = sz < 0x10u ? 0x10u : sz;
    while (n < idx + 1) n += n;
    PUSH32(esp, n);
    ecx = ctx + 0x34;
    RECOMP_CALL(sub_1000B580);
    g_grow++;
}
static inline uint32_t ent(uint32_t ctx, uint32_t idx) { return MEM32(ctx + 0x3C) + idx * 8; }

/* 0x10048760 (fastcall ecx=obj) -> AL */
static inline int k1_prep(uint32_t obj) {
    const uint32_t ctx = MEM32(0x10144A14);
    const uint32_t idx = MEM32(obj + 8);
    arr_need(ctx, idx);
    uint32_t e = ent(ctx, idx);
    if (MEM8(obj + 0x38)) MEM8(e + 4) |= 1; else MEM8(e + 4) &= 0xFE;
    if (MEM32(obj + 0x44) & 0x100) {
        uint32_t c2 = MEM32(0x10144A14), i2 = MEM32(obj + 8);
        arr_need(c2, i2);
        uint32_t iv = MEM16(ent(c2, i2) + 6) == 0 ? MEM16(obj + 0x34) : MEM16(obj + 0x36);
        uint32_t fc = MEM32(MEM32(0x10144A14) + 0x100);
        uint32_t r1 = iv ? fc % iv : 0;
        uint32_t r2 = iv ? (uint32_t)((int32_t)idx % (int32_t)iv) : 0;
        if (r1 == r2) { arr_need(ctx, idx); MEM8(ent(ctx, idx) + 4) |= 1; }
    }
    MEM8(obj + 0x38) = 0;
    arr_need(ctx, idx);
    MEM8(ent(ctx, idx) + 4) &= 0xFD;
    arr_need(ctx, idx);
    return MEM8(ent(ctx, idx) + 4) & 1;
}

/* 0x10048450 (thiscall ecx=box: min @+0, max @+0x10; arg point) -> squared distance point..box, as the
 * lift computes it: clamped x/y stored as float, z clamped on the x87, differences x/y float-rounded */
static inline double k1_boxdist2(uint32_t box, const uint32_t p[3]) {
    const float px = BFLT(p[0]), py = BFLT(p[1]), pz = BFLT(p[2]);
    uint32_t cx = p[0], cy = p[1];
    if (FD(box + 0x10) < (double)px) cx = MEM32(box + 0x10);
    if (FD(box + 0x14) < (double)py) cy = MEM32(box + 0x14);
    double cz = (double)pz;
    if (cz > FD(box + 0x18)) cz = FD(box + 0x18);
    if (FD(box) > (double)BFLT(cx)) cx = MEM32(box);
    if (FD(box + 4) > (double)BFLT(cy)) cy = MEM32(box + 4);
    if (cz < FD(box + 8)) cz = FD(box + 8);
    const float dx = (float)((double)BFLT(cx) - (double)px);
    const float dy = (float)((double)BFLT(cy) - (double)py);
    const double dz = cz - (double)pz;
    double r = dz * dz;
    r = r + (double)dy * (double)dy;
    r = r + (double)dx * (double)dx;
    return r;
}

/* VisVisibilityObjectAABox_cl::Render 0x10048A10 (thiscall ecx=obj) */
static void k1_render_aabox(uint32_t obj) {
    FIX_LOCALS;
    const uint32_t ctx = MEM32(0x10144A14);
    arr_need(ctx, MEM32(obj + 8));
    if (!(MEM8(obj + 0x44) & 2)) return;
    if (MEM8(ent(ctx, MEM32(obj + 8)) + 6) & 5) return;
    const uint32_t cam = MEM32(ctx + 0x80);
    const uint32_t p[3] = { MEM32(cam + 0x18), MEM32(cam + 0x1C), MEM32(cam + 0x20) };
    const double d2 = k1_boxdist2(obj + 0xC, p);
    const double t = FD(0x10137184) * FD(0x10137184);
    if (!(t < d2)) return;
    /* 0x10048700: fetch a query handle when the slot has none (0x100A1310 = 0 without the extension) */
    const uint32_t c2 = MEM32(0x10144A14);
    arr_need(c2, MEM32(obj + 8));
    if (!(MEM32(ent(c2, MEM32(obj + 8))) & 0xFFFFFFu)) {
        arr_need(c2, MEM32(obj + 8));
        /* MEM32(entry) += 0 */
    }
    arr_need(ctx, MEM32(obj + 8));
    MEM8(ent(ctx, MEM32(obj + 8)) + 4) |= 2;
    arr_need(ctx, MEM32(obj + 8));
    if (MEM32(ent(ctx, MEM32(obj + 8)))) {          /* a handle exists: draw the query box (guest) */
        arr_need(ctx, MEM32(obj + 8));
        uint32_t h = MEM32(ent(ctx, MEM32(obj + 8)));
        PUSH32(esp, h); PUSH32(esp, obj + 0x1C); PUSH32(esp, obj + 0xC);
        RECOMP_CALL(sub_100A1CC0);
        esp += 0xC;
        g_k1_query++;
    }
}

/* the 0x10048920 part: entered like the jmp (esp -> return address of 0x10038150's caller) */
static void k1_occl_native(void) {
    FIX_LOCALS;
    const uint32_t ctx = MEM32(0x10144A14);
    if (!(MEM32(ctx + 0x104) & 0x400)) { esp += 4; return; }
    const int32_t n = (int32_t)MEM32(0x10144F24);
    if (n < 1) { esp += 4; return; }
    const uint32_t mask = MEM32(ctx + 0x110);
    const uint32_t E = esp;
    esp = E - 16;                                   /* push esi, ebx, ebp, edi */
    RECOMP_CALL(sub_100A2B30);
    for (int32_t i = 0; i < n; i++) {
        uint32_t obj = MEM32(MEM32(0x10136E80) + (uint32_t)i * 4);
        if (!obj || !(MEM32(obj + 0x74) & mask)) continue;
        if (!k1_prep(obj)) continue;
        uint32_t fn = MEM32(MEM32(obj) + 0xC);
        if (fn == 0x10048A10u) k1_render_aabox(obj);
        else { ecx = obj; edx = MEM32(obj); RECOMP_ICALL(fn); g_k1_other++; }
    }
    esp = E;                                        /* pop edi, ebp, ebx, esi; jmp 0x100A1ED0 */
    sub_100A1ED0();                                 /* GL state back; its ret pops our return address */
}

typedef struct { uint32_t obj; uint8_t b; } objb_t;
static objb_t *g_ob; static size_t g_ob_cap;
static uint8_t *g_arr0, *g_arr1; static size_t g_arr_cap;

static void k1_check(void) {
    gstate_t s0, s1, s2;
    gs_save(&s0);
    const uint32_t ctx = MEM32(0x10144A14);
    const uint32_t ap = MEM32(ctx + 0x3C), an = MEM32(ctx + 0x38);
    const int32_t n = (int32_t)MEM32(0x10144F24);
    size_t nb = (size_t)an * 8, no = 0;
    if (nb > g_arr_cap) { g_arr_cap = nb; g_arr0 = realloc(g_arr0, nb); g_arr1 = realloc(g_arr1, nb); }
    if (n > 0 && (size_t)n > g_ob_cap) { g_ob_cap = (size_t)n; g_ob = realloc(g_ob, g_ob_cap * sizeof *g_ob); }
    if (nb) memcpy(g_arr0, (void *)ADDR(ap), nb);
    for (int32_t i = 0; i < n; i++) {
        uint32_t obj = MEM32(MEM32(0x10136E80) + (uint32_t)i * 4);
        if (obj) { g_ob[no].obj = obj; g_ob[no].b = MEM8(obj + 0x38); no++; }
    }
    const uint32_t gl0[3] = { MEM32(0x1021092C), MEM32(0x10210928), MEM8(0x10210985) };
    const unsigned long long grow0 = g_grow;

    k1_occl_native();
    gs_save(&s1);
    g_calls[V_38150]++; g_items[V_38150] += no;
    if (g_grow != grow0 || MEM32(ctx + 0x3C) != ap || MEM32(ctx + 0x38) != an) { g_skip[V_38150]++; return; }
    if (nb) memcpy(g_arr1, (void *)ADDR(ap), nb);
    uint8_t *ob1 = malloc(no ? no : 1);
    for (size_t k = 0; k < no; k++) ob1[k] = MEM8(g_ob[k].obj + 0x38);
    const uint32_t gl1[3] = { MEM32(0x1021092C), MEM32(0x10210928), MEM8(0x10210985) };
    /* back to the state before, run the lifted 0x10048920 */
    if (nb) memcpy((void *)ADDR(ap), g_arr0, nb);
    for (size_t k = 0; k < no; k++) MEM8(g_ob[k].obj + 0x38) = g_ob[k].b;
    MEM32(0x1021092C) = gl0[0]; MEM32(0x10210928) = gl0[1]; MEM8(0x10210985) = (uint8_t)gl0[2];
    gs_load(&s0);
    sub_10048920();
    gs_save(&s2);
    int bad = 0;
    if (s1.r[3] != s2.r[3] || s1.r[4] != s2.r[4] || s1.r[5] != s2.r[5] || s1.r[6] != s2.r[6] || s1.r[7] != s2.r[7])
        { if (!bad++) g_badf[V_38150][0]++; }
    if (MEM32(ctx + 0x3C) != ap || MEM32(ctx + 0x38) != an || (nb && memcmp(g_arr1, (void *)ADDR(ap), nb))) {
        if (!bad++) {
            g_badf[V_38150][1]++;
            if (g_bad[V_38150] < 20)
                for (size_t k = 0; k < nb; k++)
                    if (g_arr1[k] != MEM8(ap + k)) {
                        fprintf(stderr, "[vis-check] 38150 entry %zu +%zu lifted %02X native %02X\n",
                                k / 8, k % 8, MEM8(ap + k), g_arr1[k]);
                        break;
                    }
        }
    }
    for (size_t k = 0; k < no; k++) if (MEM8(g_ob[k].obj + 0x38) != ob1[k]) { if (!bad++) g_badf[V_38150][1]++; break; }
    if (gl1[0] != MEM32(0x1021092C) || gl1[1] != MEM32(0x10210928) || gl1[2] != MEM8(0x10210985))
        { if (!bad++) g_badf[V_38150][1]++; }
    if (!gs_x87_eq(&s1, &s2)) { if (!bad++) g_badf[V_38150][3]++; }
    if (bad) g_bad[V_38150]++;
    free(ob1);
    tick();
}

void sub_10038150(void) {
    int m = mode(V_38150);
    if (m == 1 || MEM8(0x10144F73)) { sub_10038150_lifted(); return; }
    int _fpu_cmp = 0; (void)_fpu_cmp;
    FIX_LOCALS;
    RECOMP_ENTER(0x10038150u);
    /* 0x10038150..0x1003818E as lifted */
    PUSH32(esp, esi);
    PUSH32(esp, edi);
    _flag_a = 0; _flag_b = 0; edi = 0; _cf = 0; _flag_k = FK_TEST;
    PUSH32(esp, edi);
    esi = ecx;
    RECOMP_CALL(sub_10070BE0);
    RECOMP_FLAGS_IN();
    _flag_a = (uint32_t)(esp); _flag_b = (uint32_t)(4);
    _cf = (uint32_t)((uint32_t)(_flag_a + _flag_b) < (uint32_t)_flag_a);
    esp = esp + 4;
    _flag_k = FK_ADD;
    RECOMP_CALL(sub_10070B90);
    RECOMP_FLAGS_IN();
    RECOMP_CALL(sub_100A26D0);
    RECOMP_FLAGS_IN();
    _flag_a = (uint32_t)(MEM32(esi + 0x38)); _flag_b = (uint32_t)(edi);
    _cf = (uint32_t)CMP_B(_flag_a, _flag_b);
    _flag_k = FK_CMP;
    if (!CMP_EQ(_flag_a, _flag_b)) {
        MEM32(0x102108CC) = edi;
        MEM32(0x10210CB0) = edi;
        MEM32(0x10210CB4) = edi;
        MEM32(esi + 0x38) = edi;
    }
    RECOMP_CALL(sub_100C81A0);
    RECOMP_FLAGS_IN();
    RECOMP_CALL(sub_100A2BB0);
    RECOMP_FLAGS_IN();
    edi = POP32_VAL(esp);
    esi = POP32_VAL(esp);
    RECOMP_FLAGS_OUT();
    if (m == 2) { k1_check(); return; }
    k1_occl_native();
}


/* ================================================================== K1 step 2: VisObj culling and lists */
/* 0x10048990 (from the render loop 0x10072C30 when render flag 0x400): PerformQuery (vtable+0x10) for
 * every VisObj whose context entry byte +4 is nonzero; PerformQuery of VisVisibilityObjectAABox_cl
 * 0x10048B30 native (mask, far distance 0x10048450 like the lift, frame-count test, frustum through the
 * guest call 0x100BEE50, the query-result branch 0x100A1370 as guest call when a handle exists).
 * 0x1003A210 (fastcall ecx = scene lists): visible VisObjs and MeshBufferObjects into two growing lists
 * (WasVisibleLastFrame 0x100486B0 inlined; growth through the guest operator new/delete). */
void sub_10048990_lifted(void);
void sub_1003A210_lifted(void);
void sub_100BEE50(void);
void sub_100A1370(void);
void sub_100F2BF8(void);
void sub_100F2C30(void);

static uint32_t s2_query_aabox(uint32_t obj) {
    FIX_LOCALS;
    const uint32_t ctx = MEM32(0x10144A14);
    arr_need(ctx, MEM32(obj + 8));
    const uint32_t e = ent(ctx, MEM32(obj + 8));
    uint32_t res = 0;
    if (!(MEM32(obj + 0x74) & MEM32(ctx + 0x110))) res = 0x1000;
    else {
        int done = 0;
        if (MEM8(obj + 0x44) & 8) {
            const uint32_t cam = MEM32(ctx + 0x80);
            const uint32_t p[3] = { MEM32(cam + 0x18), MEM32(cam + 0x1C), MEM32(cam + 0x20) };
            const double d2 = k1_boxdist2(obj + 0xC, p);
            if (d2 >= FD(obj + 0x70)) { res = 8; done = 1; }
        }
        if (!done) {
            const uint32_t f = MEM32(obj + 0x44);
            if ((f & 4) && MEM32(0x10136F7C) > MEM32(obj + 0x30)) res = 4;
            else if (f & 1) {
                PUSH32(esp, 0x1021C4E0u); PUSH32(esp, obj + 0x1C); PUSH32(esp, obj + 0xC);
                RECOMP_CALL(sub_100BEE50);
                esp += 0xC;
                if (!(eax & 0xFF)) res = 1;
            }
        }
    }
    if ((MEM8(e + 4) & 2) && (MEM32(ctx + 0x104) & 0x400) && MEM32(e)) {
        const uint32_t loc = esp - 0x10;            /* a local the result goes to */
        esp -= 0x10;
        PUSH32(esp, loc); PUSH32(esp, MEM32(e));
        RECOMP_CALL(sub_100A1370);
        uint32_t r = MEM32(loc);
        esp += 0x18;
        g_s2_qres++;
        if (r < 5) res |= 2;
    }
    MEM16(e + 6) = (uint16_t)res;
    return res & 0xFFFF;
}

static void s2_queries_native(void) {
    FIX_LOCALS;
    const uint32_t E = esp;
    const uint32_t n = MEM32(0x10144F24);
    const uint32_t ctx = MEM32(0x10144A14);
    esp = E - 0x14;                                 /* push ecx, ebp, esi, edi, ebx */
    for (uint32_t i = 0; i < n; i++) {
        uint32_t obj = MEM32(MEM32(0x10136E80) + i * 4);
        if (!obj) continue;
        arr_need(ctx, i);
        if (!MEM8(ent(ctx, i) + 4)) continue;
        uint32_t fn = MEM32(MEM32(obj) + 0x10);
        if (fn == 0x10048B30u) s2_query_aabox(obj);
        else { ecx = obj; eax = MEM32(obj); RECOMP_ICALL(fn); g_s2_other++; }
    }
    esp = E + 4;
}

/* WasVisibleLastFrame(obj, NULL, NULL) */
static inline int s2_wvlf(uint32_t obj) {
    if (!(MEM32(obj + 0x44) & 0x100)) return 1;
    const uint32_t ctx = MEM32(0x10144A14);
    arr_need(ctx, MEM32(obj + 8));
    return MEM16(ent(ctx, MEM32(obj + 8)) + 6) == 0;
}
/* list {count, cap, grow, data}: append as 0x1003A210 does */
static void s2_append(uint32_t l, uint32_t v) {
    FIX_LOCALS;
    if (MEM32(l) >= MEM32(l + 4)) {
        const uint32_t nc = MEM32(l + 8) + MEM32(l + 4);
        PUSH32(esp, nc * 4);
        RECOMP_CALL(sub_100F2BF8);
        esp += 4;
        const uint32_t p = eax, cnt = MEM32(l), old = MEM32(l + 0xC);
        if (cnt) memmove((void *)ADDR(p), (void *)ADDR(old), (size_t)cnt * 4);
        PUSH32(esp, old);
        MEM32(l + 4) = nc;
        RECOMP_CALL(sub_100F2C30);
        esp += 4;
        MEM32(l + 0xC) = p;
        g_s2_lgrow++;
    }
    MEM32(MEM32(l + 0xC) + MEM32(l) * 4) = v;
    MEM32(l) = MEM32(l) + 1;
}
static void s2_lists_native(void) {
    const uint32_t E = esp, sc = ecx;
    esp = E - 0x24;                                 /* sub esp,0x14 + four pushes */
    const int32_t n = (int32_t)MEM32(0x10144F24);
    for (int32_t i = 0; i < n; i++) {
        uint32_t obj = MEM32(MEM32(0x10136E80) + (uint32_t)i * 4);
        if (!obj || !s2_wvlf(obj)) continue;
        s2_append(MEM32(sc + 8), obj);
    }
    const uint32_t m = MEM32(0x10144E94);
    MEM32(0x10144E8C) = 0;
    for (uint32_t j = 0; j < m; j++) {
        uint32_t mbo = MEM32(MEM32(0x10136E70) + j * 4);
        if (!mbo) continue;
        MEM32(0x10144E8C) |= MEM32(mbo + 0x48);
        if (!MEM8(mbo + 0x54)) continue;
        uint32_t vo = MEM32(mbo + 0x58);
        if (vo && !s2_wvlf(vo)) continue;
        s2_append(MEM32(sc + 0x24), mbo);
    }
    esp = E + 4;
}

/* check: snapshot the context array (and for the lists their headers + contents), native, record,
 * restore, lifted, compare. Growth of the array or a list during the native run: not checked */
void sub_10048990(void) {
    int m = mode(V_48990);
    if (m == 1) { sub_10048990_lifted(); return; }
    if (m == 0) { s2_queries_native(); return; }
    gstate_t s0, s1, s2;
    gs_save(&s0);
    const uint32_t ctx = MEM32(0x10144A14);
    const uint32_t ap = MEM32(ctx + 0x3C), an = MEM32(ctx + 0x38);
    size_t nb = (size_t)an * 8;
    if (nb > g_arr_cap) { g_arr_cap = nb; g_arr0 = realloc(g_arr0, nb); g_arr1 = realloc(g_arr1, nb); }
    if (nb) memcpy(g_arr0, (void *)ADDR(ap), nb);
    const unsigned long long grow0 = g_grow;
    s2_queries_native();
    gs_save(&s1);
    g_calls[V_48990]++; g_items[V_48990] += MEM32(0x10144F24);
    if (g_grow != grow0 || MEM32(ctx + 0x3C) != ap || MEM32(ctx + 0x38) != an) { g_skip[V_48990]++; return; }
    if (nb) { memcpy(g_arr1, (void *)ADDR(ap), nb); memcpy((void *)ADDR(ap), g_arr0, nb); }
    gs_load(&s0);
    sub_10048990_lifted();
    gs_save(&s2);
    int bad = 0;
    if (s1.r[3] != s2.r[3] || s1.r[4] != s2.r[4] || s1.r[5] != s2.r[5] || s1.r[6] != s2.r[6] || s1.r[7] != s2.r[7])
        { if (!bad++) g_badf[V_48990][0]++; }
    if (MEM32(ctx + 0x3C) != ap || MEM32(ctx + 0x38) != an || (nb && memcmp(g_arr1, (void *)ADDR(ap), nb))) {
        if (!bad++) {
            g_badf[V_48990][1]++;
            if (g_bad[V_48990] < 20)
                for (size_t k = 0; k < nb; k++)
                    if (g_arr1[k] != MEM8(ap + k)) {
                        fprintf(stderr, "[vis-check] 48990 entry %zu +%zu lifted %02X native %02X\n",
                                k / 8, k % 8, MEM8(ap + k), g_arr1[k]);
                        break;
                    }
        }
    }
    if (!gs_x87_eq(&s1, &s2)) { if (!bad++) g_badf[V_48990][3]++; }
    if (bad) g_bad[V_48990]++;
    tick();
}

typedef struct { uint32_t l, cnt, cap, grow, data; uint32_t *buf; } lsnap_t;
static void ls_take(lsnap_t *s, uint32_t l) {
    s->l = l; s->cnt = MEM32(l); s->cap = MEM32(l + 4); s->grow = MEM32(l + 8); s->data = MEM32(l + 0xC);
    s->buf = malloc((size_t)(s->cap ? s->cap : 1) * 4);
    if (s->cap) memcpy(s->buf, (void *)ADDR(s->data), (size_t)s->cap * 4);
}
static int ls_same_hdr(const lsnap_t *a, const lsnap_t *b) {
    return a->cnt == b->cnt && a->cap == b->cap && a->grow == b->grow && a->data == b->data;
}
static void ls_put(const lsnap_t *s) {
    MEM32(s->l) = s->cnt; MEM32(s->l + 4) = s->cap; MEM32(s->l + 8) = s->grow; MEM32(s->l + 0xC) = s->data;
    if (s->cap) memcpy((void *)ADDR(s->data), s->buf, (size_t)s->cap * 4);
}

void sub_1003A210(void) {
    int m = mode(V_3A210);
    if (m == 1) { sub_1003A210_lifted(); return; }
    if (m == 0) { s2_lists_native(); return; }
    gstate_t s0, s1, s2;
    gs_save(&s0);
    const uint32_t sc = ecx;
    lsnap_t a0, b0, a1, b1, a2, b2;
    ls_take(&a0, MEM32(sc + 8)); ls_take(&b0, MEM32(sc + 0x24));
    const uint32_t m0 = MEM32(0x10144E8C);
    const unsigned long long g0 = g_s2_lgrow, gr0 = g_grow;
    s2_lists_native();
    gs_save(&s1);
    g_calls[V_3A210]++;
    ls_take(&a1, a0.l); ls_take(&b1, b0.l);
    g_items[V_3A210] += (a1.cnt - a0.cnt) + (b1.cnt - b0.cnt);
    const uint32_t m1 = MEM32(0x10144E8C);
    if (g_s2_lgrow != g0 || g_grow != gr0 || MEM32(sc + 8) != a0.l || MEM32(sc + 0x24) != b0.l) {
        g_skip[V_3A210]++;
    } else {
        ls_put(&a0); ls_put(&b0); MEM32(0x10144E8C) = m0;
        gs_load(&s0);
        sub_1003A210_lifted();
        gs_save(&s2);
        ls_take(&a2, a0.l); ls_take(&b2, b0.l);
        int bad = 0;
        if (s1.r[3] != s2.r[3] || s1.r[4] != s2.r[4] || s1.r[5] != s2.r[5] || s1.r[6] != s2.r[6] || s1.r[7] != s2.r[7])
            { if (!bad++) g_badf[V_3A210][0]++; }
        if (!ls_same_hdr(&a1, &a2) || !ls_same_hdr(&b1, &b2) || MEM32(0x10144E8C) != m1 ||
            (a1.cap && memcmp(a1.buf, a2.buf, (size_t)a1.cap * 4)) || (b1.cap && memcmp(b1.buf, b2.buf, (size_t)b1.cap * 4))) {
            if (!bad++) {
                g_badf[V_3A210][1]++;
                if (g_bad[V_3A210] < 20)
                    fprintf(stderr, "[vis-check] 3A210 lists lifted %u/%u native %u/%u, mask %08X/%08X\n",
                            a2.cnt, b2.cnt, a1.cnt, b1.cnt, MEM32(0x10144E8C), m1);
            }
        }
        if (!gs_x87_eq(&s1, &s2)) { if (!bad++) g_badf[V_3A210][3]++; }
        if (bad) g_bad[V_3A210]++;
        free(a2.buf); free(b2.buf);
    }
    free(a0.buf); free(b0.buf); free(a1.buf); free(b1.buf);
    tick();
}

/* ================================================================== K3: 0x100663B0 */
/* VisCollisionMesh_cl::PerformCollisionMeshTraceTest(const Vec &start, const Vec &end, const BBox_t &ibox,
 * int twoSided): thiscall, ret 0x10, EAX 0/1. Per triangle: int box overlap, plane side, t of the plane
 * crossing, hit point, 2D point-in-triangle (crossing count over the three edges, projection axis per
 * triangle). x87 as the lift computes it: double, float where the guest stores, and the lift's fdivp
 * rule (a divisor of 0.0 leaves the dividend). With [0x102108C0] != 0 and [0x10248084] & 2 a hit runs the
 * callback chain (0x100BBF90, 0x10049A80, 0x10065690): that whole call stays lifted. */
static inline int k3_edge(float Ui, float Uj, float U, float Zi, float Zj, float V) {
    if (!((Ui <= U && U < Uj) || (Uj <= U && U < Ui))) return 0;
    const double a = (double)Zj - (double)Zi, b = (double)U - (double)Ui, c = (double)Uj - (double)Ui;
    const double ab = a * b;
    const double q = c == 0.0 ? ab : ab / c;
    const double x = q + (double)Zi;
    return x > (double)V;
}

static uint32_t k3_trace(uint32_t mesh, uint32_t ps, uint32_t pe, uint32_t pb, uint32_t two) {
    const float sx = BFLT(MEM32(ps)), sy = BFLT(MEM32(ps + 4)), sz = BFLT(MEM32(ps + 8));
    const double ddz = (double)BFLT(MEM32(pe + 8)) - (double)sz;
    const double ddy = (double)BFLT(MEM32(pe + 4)) - (double)sy;
    const double ddx = (double)BFLT(MEM32(pe)) - (double)sx;
    const float dx = (float)ddx, dy = (float)ddy, dz = (float)ddz;
    const uint32_t proj0 = MEM32(mesh + 0x6C), pl0 = MEM32(mesh + 0x68), ib0 = MEM32(mesh + 0x70),
                   tr0 = MEM32(mesh + 0x3C);
    const int32_t cnt = (int32_t)MEM32(mesh + 0x2C);
    const int32_t q0 = (int32_t)MEM32(pb), q1 = (int32_t)MEM32(pb + 4), q2 = (int32_t)MEM32(pb + 8),
                  q3 = (int32_t)MEM32(pb + 0xC), q4 = (int32_t)MEM32(pb + 0x10), q5 = (int32_t)MEM32(pb + 0x14);
    const double zero = FD(0x100F9BA4), one = FD(0x100F9BA8);
    for (int32_t i = 0; i < cnt; i++) {
        const uint32_t ib = ib0 + (uint32_t)i * 0x18;
        if ((int32_t)MEM32(ib) > q3 || (int32_t)MEM32(ib + 4) > q4 || (int32_t)MEM32(ib + 8) > q5 ||
            (int32_t)MEM32(ib + 0xC) < q0 || (int32_t)MEM32(ib + 0x10) < q1 || (int32_t)MEM32(ib + 0x14) < q2)
            continue;
        g_k3_tris++;
        const uint32_t pl = pl0 + (uint32_t)i * 0x10;
        const double nx = FD(pl), ny = FD(pl + 4), nz = FD(pl + 8);
        double r = ny * (double)sy + nz * (double)sz;
        r = r + nx * (double)sx;
        r = r + FD(pl + 0xC);
        if (!two && r < zero) continue;
        double den = (double)dy * ny + (double)dz * nz;
        den = den + (double)dx * nx;
        const double nr = -r;
        const double t = den == 0.0 ? nr : nr / den;
        const float tf = (float)t;
        if (t < zero) continue;
        if ((double)tf > one) continue;
        /* hit point: 0x1000A580 (dir * t), 0x1000A5B0 (+ start), each component float-rounded */
        const float mx = (float)((double)tf * (double)dx), my = (float)((double)tf * (double)dy),
                    mz = (float)((double)tf * (double)dz);
        const float Px = (float)((double)mx + (double)sx), Py = (float)((double)my + (double)sy),
                    Pz = (float)((double)mz + (double)sz);
        const uint32_t tr = tr0 + (uint32_t)i * 0x24;
        const float v0x = BFLT(MEM32(tr)), v0y = BFLT(MEM32(tr + 4)), v0z = BFLT(MEM32(tr + 8)),
                    v1x = BFLT(MEM32(tr + 0xC)), v1y = BFLT(MEM32(tr + 0x10)), v1z = BFLT(MEM32(tr + 0x14)),
                    v2x = BFLT(MEM32(tr + 0x18)), v2y = BFLT(MEM32(tr + 0x1C)), v2z = BFLT(MEM32(tr + 0x20));
        int in;
        switch (MEM8(proj0 + (uint32_t)i)) {
        case 0:   /* (y, z) */
            in = k3_edge(v0y, v2y, Py, v0z, v2z, Pz);
            in ^= k3_edge(v1y, v0y, Py, v1z, v0z, Pz);
            in ^= k3_edge(v2y, v1y, Py, v2z, v1z, Pz);
            break;
        case 1:   /* (x, z) */
            in = k3_edge(v0x, v2x, Px, v0z, v2z, Pz);
            in ^= k3_edge(v1x, v0x, Px, v1z, v0z, Pz);
            in ^= k3_edge(v2x, v1x, Px, v2z, v1z, Pz);
            break;
        case 2:   /* (y, x) */
            in = k3_edge(v0y, v2y, Py, v0x, v2x, Px);
            in ^= k3_edge(v1y, v0y, Py, v1x, v0x, Px);
            in ^= k3_edge(v2y, v1y, Py, v2x, v1x, Px);
            break;
        default:
            continue;
        }
        if (!in) continue;
        g_k3_in++;
        if (!MEM8(0x102108C0)) return 1;
        if ((double)tf < FD(0x10248088)) {
            g_k3_best++;
            MEM32(0x1024809C) = MEM32(0x102480A4);
            MEM32(0x10248088) = FBITS(tf);
            MEM32(0x1024808C) = MEM32(pl); MEM32(0x10248090) = MEM32(pl + 4);
            MEM32(0x10248094) = MEM32(pl + 8); MEM32(0x10248098) = MEM32(pl + 0xC);
        }
        /* [0x10248084] & 2 (callback) was excluded before the call */
    }
    return 0;
}

static inline int k3_lifted_only(void) { return MEM8(0x102108C0) && (MEM8(0x10248084) & 2); }

static void k3_native(void) {
    FIX_LOCALS;
    const uint32_t E = esp, mesh = ecx;
    const uint32_t ps = MEM32(E + 4), pe = MEM32(E + 8), pb = MEM32(E + 0xC), two = MEM32(E + 0x10);
    /* SEH frame as the original (fs:[0] -> frame while 0x10012000 runs), then FUN_10012000(7) */
    const uint32_t fs0 = MEM32(FS_BASE + 0);
    PUSH32(esp, 0xFFFFFFFFu); PUSH32(esp, 0x100F50EEu); PUSH32(esp, fs0);
    MEM32(FS_BASE + 0) = esp;
    esp -= 0x44;
    PUSH32(esp, ebx); PUSH32(esp, ebp); PUSH32(esp, esi); PUSH32(esp, edi);
    PUSH32(esp, 7);
    ecx = mesh;
    RECOMP_CALL(sub_10012000);
    eax = k3_trace(mesh, ps, pe, pb, two);
    MEM32(FS_BASE + 0) = fs0;
    ecx = fs0;
    _flag_a = E - 0x50; _flag_b = 0x50u;
    _cf = (uint32_t)((uint32_t)(_flag_a + _flag_b) < (uint32_t)_flag_a);
    _flag_k = FK_ADD;
    RECOMP_FLAGS_OUT();
    esp = E + 0x14;                                 /* ret 0x10 */
}

void sub_100663B0(void) {
    int m = mode(V_663B0);
    if (m == 1 || k3_lifted_only()) { if (m != 1) g_k3_deleg++; sub_100663B0_lifted(); return; }
    if (m == 0) { k3_native(); return; }
    gstate_t s0, s1, s2;
    static const uint32_t G[] = { 0x10248088, 0x1024808C, 0x10248090, 0x10248094, 0x10248098, 0x1024809C };
    uint32_t g0[6], g1[6];
    gs_save(&s0);
    for (int k = 0; k < 6; k++) g0[k] = MEM32(G[k]);
    const uint32_t fsv = MEM32(FS_BASE + 0);
    k3_native();
    gs_save(&s1);
    for (int k = 0; k < 6; k++) { g1[k] = MEM32(G[k]); MEM32(G[k]) = g0[k]; }
    const uint32_t fs1 = MEM32(FS_BASE + 0);
    MEM32(FS_BASE + 0) = fsv;
    gs_load(&s0);
    sub_100663B0_lifted();
    gs_save(&s2);
    int bad = 0;
    if (s1.r[0] != s2.r[0] || s1.r[3] != s2.r[3] || s1.r[4] != s2.r[4] || s1.r[5] != s2.r[5] ||
        s1.r[6] != s2.r[6] || s1.r[7] != s2.r[7]) {
        if (!bad++) {
            g_badf[V_663B0][0]++;
            if (g_bad[V_663B0] < 20)
                fprintf(stderr, "[vis-check] 663B0 eax lifted %u native %u\n", s2.r[0], s1.r[0]);
        }
    }
    for (int k = 0; k < 6; k++) if (MEM32(G[k]) != g1[k]) { if (!bad++) g_badf[V_663B0][1]++; break; }
    if (MEM32(FS_BASE + 0) != fs1) { if (!bad++) g_badf[V_663B0][1]++; }
    if (!gs_x87_eq(&s1, &s2)) { if (!bad++) g_badf[V_663B0][3]++; }
    g_calls[V_663B0]++;
    g_items[V_663B0] += s2.r[0] == 1;
    if (bad) g_bad[V_663B0]++;
    tick();
}
