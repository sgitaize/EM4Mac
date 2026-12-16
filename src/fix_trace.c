/*
 * fix_trace.c - vision71.dll entity trace (line of sight), native early-out.
 *
 * Cause of the amok frame-rate collapse (STATUS.md 11.11.): the gunman logic Em4 0x4A1240 (via 0x4A6800)
 * checks every frame for every candidate target in range a line of sight with 0x4A10D0 ->
 * VisCollisionToolkit_cl::TraceLine 0x10012680 -> 0x100BE130 -> 0x100BDCD0. 0x100BDCD0 has no spatial
 * structure: it walks ALL entities (1..[0x1014EA7C], array [0x101364A8]) and calls 0x100BD470 for each
 * with a nonzero trace mask; 0x100BD470 builds the entity's trace box (0x100BD090: custom trace box,
 * model box or the animated box 0x1000AFE0, scaling, position) and only then rejects it against the box
 * of the line. Nearly every entity is rejected there, but in the lift that costs ~150 x87 operations,
 * four guest calls and a 0xB4-byte guest frame per entity per trace.
 *
 *   0x100BD470  cdecl (start*, dir*, float len, entity, type, info*, flags, linebox*) -> eax 0/1
 *       native: type 0 (no collision) and, for every type except 2 (oriented box) and 3 (sphere), the
 *       complete path up to the box rejection, with the lift's arithmetic (double, float-rounded where the
 *       guest stores), the same guest writes (*info = 0, static box 0x10248044.. with its init guard
 *       0x10248064), the same registers (eax, ecx, edx, ebx/esi/edi/ebp, published flags) and x87 state.
 *       The animated box 0x1000AFE0 is a guest call unless 0x10094240 would return its per-frame cache.
 *       Entities whose box overlaps the line box, and types 2/3, run the lifted original (from the start).
 *   0x100BC1B0  cdecl (entity, fromLast, start*, dir*, best*, hit*, tri*, plane*) -> eax: triangle loop over the
 *       entity's collision mesh (plane side test, 0x10010E70, VTriangle::GetTraceIntersection vBase71 0x1033F940)
 *       completely native in the lift's arithmetic; GetCollisionMeshEntity/EnsureLoaded stay guest calls.
 *
 *   0x100BDCD0  (12.11.) the all-entity loop itself native: cached last hit, then 1..[0x1014EA7C]; 0x100BC780 inline,
 *       0x100BD470 called with the original argument block on the guest stack (see bdcd0_native at the end).
 *
 * EM4_LIFTED_TRACE=1  lifted originals (or a VA list: 100BD470,100BC1B0,100BDCD0)
 * EM4_TRACE_CHECK=1   (or VA list) 0x100BC1B0: native, roll back outputs/registers, lifted, compare.
 *                     0x100BD470: native decision first; on a native rejection the state is rolled back and the lifted
 *                     original runs on the same input; registers, flags, x87, eax, the info word and the static box compared.
 *                     0x100BDCD0: native and lifted loop on the same state, every 0x100BD470 call recorded (entity,
 *                     type, info, flags, result) and the sequences compared, plus registers/flags/x87 and the
 *                     last-hit cache [0x10248070]/[0x1024806C] and, with an out pointer (arg 5), the copied hit block.
 *                     Counts on stderr every 20 s and at exit ("[trace-check] ...").
 * EM4_TRACE_STATS=1   diagnostic counters every 5 s ("[trace-stats] ...": gunman updates 0x4A1240, line-of-
 *                     sight checks 0x4A10D0, entity traces 0x100BDCD0 with entity count, 0x100BD470 by type).
 */
#define RECOMP_GENERATED_CODE
#include "recomp_types.h"
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>
#include <math.h>
#include <strings.h>

#pragma clang fp contract(off)

void sub_100BD470_lifted(void);
void sub_100BDCD0_lifted(void);
void sub_004A10D0_lifted(void);
void sub_004A1240_lifted(void);
void sub_1000AFE0(void);
void sub_100BC1B0_lifted(void);

#define FIX_LOCALS uint32_t _cf = 0, _flag_a = 0, _flag_b = 0, _flag_k = FK_NONE; (void)_cf

static inline float BFLT(uint32_t b) { float f; memcpy(&f, &b, 4); return f; }
static inline uint32_t FBITS(float f) { uint32_t b; memcpy(&b, &f, 4); return b; }
static inline double FD(uint32_t va) { return (double)BFLT(MEM32(va)); }
static inline uint32_t RF(double d) { return FBITS((float)d); }      /* fstp dword */

/* ------------------------------------------------------------------ switches, statistics */
static int g_mode = -1;                             /* 0x100BD470: 0 native, 1 lifted, 2 check */
static int g_mode2;                                 /* 0x100BC1B0: same */
static int g_mode3;                                 /* 0x100BDCD0: same */
static unsigned long long d_calls, d_bad, d_badf[5], s_tris;
static int g_stats;
static unsigned long long c_calls, c_bad, c_rej, c_fall, c_badf[6];
static unsigned long long s_gun, s_los, s_tr, s_trent, s_470[9], s_rej, s_type0, s_afe0_guest;
static uint32_t s_shooter[16]; static int s_nshooter;
static int g_afe0_guest;                            /* last native call recomputed the animated box */
static unsigned long long c_edx_skip;

static void check_stats(void) {
    fprintf(stderr, "[trace-check] 0x100BD470: %llu calls, %llu native rejections checked, %llu differences "
            "[eax %llu regs %llu flags %llu x87 %llu info %llu box %llu], %llu passed to lifted, "
            "edx not compared %llu (animated box recomputed)\n",
            c_calls, c_rej, c_bad, c_badf[0], c_badf[1], c_badf[2], c_badf[3], c_badf[4], c_badf[5], c_fall, c_edx_skip);
    if (g_mode3 == 2) {
        extern unsigned long long e_calls, e_bad, e_skip, e_ents, e_regskip;
        fprintf(stderr, "[trace-check] 0x100BDCD0: %llu calls checked (%llu 0x100BD470 calls compared), %llu differences, "
                "%llu of them with out pointer (nearest hit), ecx/edx not compared %llu (animated box recomputed)\n",
                e_calls, e_ents, e_bad, e_skip, e_regskip);
    }
    if (g_mode2 == 2)
        fprintf(stderr, "[trace-check] 0x100BC1B0: %llu calls checked, %llu differences [eax %llu regs %llu flags %llu "
                "x87 %llu outputs %llu], triangles %llu\n", d_calls, d_bad, d_badf[0], d_badf[1], d_badf[2], d_badf[3],
                d_badf[4], s_tris);
}
static int sel(const char *e, const char *va) {     /* "1" = all, else a list of VAs */
    if (!e || !*e || !strcmp(e, "0")) return 0;
    if (!strcmp(e, "1")) return 1;
    return strcasestr(e, va) != NULL;
}
static void init_consts(void);
static void init(void) {
    const char *l = getenv("EM4_LIFTED_TRACE"), *c = getenv("EM4_TRACE_CHECK"), *s = getenv("EM4_TRACE_STATS");
    g_mode = sel(l, "100BD470") ? 1 : sel(c, "100BD470") ? 2 : 0;
    g_mode2 = sel(l, "100BC1B0") ? 1 : sel(c, "100BC1B0") ? 2 : 0;
    g_mode3 = sel(l, "100BDCD0") ? 1 : sel(c, "100BDCD0") ? 2 : 0;
    if (g_mode3) fprintf(stderr, "[trace] 0x100BDCD0 %s\n", g_mode3 == 1 ? "lifted" : "check");
    g_stats = s && *s && *s != '0';
    if (g_mode) fprintf(stderr, "[trace] 0x100BD470 %s\n", g_mode == 1 ? "lifted" : "check");
    if (g_mode2) fprintf(stderr, "[trace] 0x100BC1B0 %s\n", g_mode2 == 1 ? "lifted" : "check");
    if (g_mode == 2 || g_mode2 == 2 || g_mode3 == 2) atexit(check_stats);
    init_consts();
}
static inline int mode(void) { if (__builtin_expect(g_mode < 0, 0)) init(); return g_mode; }

static void stats_tick(void) {
    static struct timespec t0;
    struct timespec t;
    clock_gettime(CLOCK_MONOTONIC, &t);
    if (!t0.tv_sec) t0 = t;
    double dt = (double)(t.tv_sec - t0.tv_sec) + (double)(t.tv_nsec - t0.tv_nsec) * 1e-9;
    if (dt < 5.0) return;
    t0 = t;
    fprintf(stderr, "[trace-stats] per s: gunman %.0f (%d distinct), los %.0f, traces %.0f, entities/trace %.0f, "
            "bd470 %.0f (type0 %.0f t1 %.0f t2 %.0f t3 %.0f t7 %.0f other %.0f), native rejected %.0f, "
            "animated box guest %.0f, mesh triangles %.0f; [0x1014EA7C]=%u count=%u\n",
            s_gun / dt, s_nshooter, s_los / dt, s_tr / dt, s_tr ? (double)s_trent / s_tr : 0.0,
            (s_470[0] + s_470[1] + s_470[2] + s_470[3] + s_470[7] + s_470[8]) / dt, s_470[0] / dt, s_470[1] / dt,
            s_470[2] / dt, s_470[3] / dt, s_470[7] / dt, s_470[8] / dt, s_rej / dt, s_afe0_guest / dt, s_tris / dt,
            MEM32(0x1014EA7C), MEM32(0x10138B00));
    if (g_mode == 2) check_stats();
    s_gun = s_los = s_tr = s_trent = s_rej = s_type0 = s_afe0_guest = 0;
    if (g_mode2 != 2) s_tris = 0;
    memset(s_470, 0, sizeof s_470);
    s_nshooter = 0;
}

/* ------------------------------------------------------------------ diagnostic wrappers (EM4_TRACE_STATS) */
void sub_004A1240(void) {                           /* gunman target search (fastcall ecx = behaviour) */
    if (__builtin_expect(g_mode < 0, 0)) init();
    if (g_stats) {
        s_gun++;
        int k;
        for (k = 0; k < s_nshooter && s_shooter[k] != ecx; k++) {}
        if (k == s_nshooter && s_nshooter < 16) s_shooter[s_nshooter++] = ecx;
    }
    sub_004A1240_lifted();
}
void sub_004A10D0(void) {                           /* line of sight shooter -> target */
    if (g_stats) s_los++;
    sub_004A10D0_lifted();
}
void sub_100BDCD0_impl(void);
void sub_100BDCD0(void) {                           /* all-entity trace */
    if (__builtin_expect(g_mode < 0, 0)) init();
    if (g_stats) { s_tr++; s_trent += MEM32(0x1014EA7C); stats_tick(); }
    sub_100BDCD0_impl();
}

/* ------------------------------------------------------------------ 0x100BD470 native early-out */
typedef struct { uint32_t r[8], fk, fa, fb, fcf; double st[8]; } gstate_t;
static void gs_save(gstate_t *s) {
    s->r[0] = eax; s->r[1] = ecx; s->r[2] = edx; s->r[3] = ebx;
    s->r[4] = esp; s->r[5] = ebp; s->r[6] = esi; s->r[7] = edi;
    s->fk = g_flag_k; s->fa = g_flag_a; s->fb = g_flag_b; s->fcf = g_flag_cf;
    memcpy(s->st, g_st, sizeof s->st);
}
static void gs_load(const gstate_t *s) {
    eax = s->r[0]; ecx = s->r[1]; edx = s->r[2]; ebx = s->r[3];
    esp = s->r[4]; ebp = s->r[5]; esi = s->r[6]; edi = s->r[7];
    g_flag_k = s->fk; g_flag_a = s->fa; g_flag_b = s->fb; g_flag_cf = s->fcf;
}

/* return of 0x100BD470 with eax = 0 (pop esi/edi/ebp/ebx, add esp,0xA4, ret) */
static inline void ret0(uint32_t E, uint32_t r_ecx, uint32_t r_edx) {
    FIX_LOCALS;
    eax = 0; ecx = r_ecx; edx = r_edx;
    _flag_a = E - 0xA4u; _flag_b = 0xA4u;
    _cf = (uint32_t)((uint32_t)(_flag_a + _flag_b) < (uint32_t)_flag_a);
    _flag_k = FK_ADD;
    RECOMP_FLAGS_OUT();
    esp = E + 4;
}

/* 1 = handled (returned 0 like the original), 0 = run the lifted original (state as at entry, apart from
 * the guest writes the original repeats identically: *info = 0, static box guard/init, animated box) */
static int bd470_native(void) {
    const uint32_t E = esp;
    const uint32_t ent = MEM32(E + 0x10), type = MEM32(E + 0x14), info = MEM32(E + 0x18);
    const uint32_t flags = MEM32(E + 0x1C), lb = MEM32(E + 0x20);
    if (g_stats) s_470[type == 0 || type == 1 || type == 2 || type == 3 || type == 7 ? type : 8]++;
    if (info) MEM32(info) = 0;
    if (type == 0) { if (g_stats) s_type0++; ret0(E, ecx, edx); return 1; }
    if (type == 2 || type == 3) return 0;
    const uint32_t s_eax = eax, s_ecx = ecx, s_edx = edx;
    const uint32_t fk = g_flag_k, fa = g_flag_a, fb = g_flag_b, fcf = g_flag_cf;

    /* box selection (0x100BD4C0..0x100BD5A9); r_edx = edx at the call of 0x100BD090 */
    const uint32_t m = MEM32(MEM32(0x1014EAFC) + MEM32(ent + 0xD8) * 4u);
    uint32_t box = 0, r_edx = E - 0xA0u;
    int anim = 0;
    uint32_t lbox[6] = { 0x7F7FFFFFu, 0x7F7FFFFFu, 0x7F7FFFFFu, 0xFF7FFFFFu, 0xFF7FFFFFu, 0xFF7FFFFFu };
    if (!m) box = 0;
    else if (type == 7) { box = m + 0x90; anim = 1; r_edx = MEM32(0x1014EAFC); }
    else if (MEM8(E + 0x1C) & 8) { box = m + 0x90; r_edx = E - 0x68u; }   /* 0x100BD533: lea edx,[esp+0x58] */
    else box = m + 0x70;
    (void)flags;
    g_afe0_guest = 0;

    /* 0x100BD090 */
    const uint32_t cb = MEM32(ent + 0x130);
    const uint8_t guard = MEM8(0x10248064);
    r_edx = (r_edx & ~0xFFu) | guard;
    if (!(guard & 1)) {
        MEM32(0x10248064) |= 1u;
        MEM32(0x10248044) = 0x7F7FFFFFu; MEM32(0x10248048) = 0x7F7FFFFFu; MEM32(0x1024804C) = 0x7F7FFFFFu;
        MEM32(0x10248050) = 0;
        MEM32(0x10248054) = 0xFF7FFFFFu; MEM32(0x10248058) = 0xFF7FFFFFu; MEM32(0x1024805C) = 0xFF7FFFFFu;
        MEM32(0x10248060) = 0;
    }
    uint32_t b[6];
    if (anim) {
        /* GetCurrentVisBoundingBox 0x1000AFE0 -> 0x10094240(idx): cached unless ([eab0+i] >= u || u == 0)
         * && u < frame; the int box is converted with fild/fstp (exact int->float rounding) */
        const uint32_t idx = MEM32(ent + 0xD8);
        const uint32_t u = MEM32(MEM32(0x1014EB24) + idx * 4u), v = MEM32(MEM32(0x1014EAB0) + idx * 4u);
        if ((v >= u || u == 0) && u < MEM32(0x10136F7C)) {
            FIX_LOCALS;
            PUSH32(esp, 0x10248044u);
            ecx = ent;
            RECOMP_CALL(sub_1000AFE0);                  /* ret 4 */
            r_edx = edx;
            g_afe0_guest = 1;
            if (g_stats) s_afe0_guest++;
        } else {
            const uint32_t p = MEM32(0x1014EB20) + idx * 0x18u;
            MEM32(0x10248044) = FBITS((float)(int32_t)MEM32(p));
            MEM32(0x10248048) = FBITS((float)(int32_t)MEM32(p + 4));
            MEM32(0x1024804C) = FBITS((float)(int32_t)MEM32(p + 8));
            MEM32(0x10248054) = FBITS((float)(int32_t)MEM32(p + 0xC));
            MEM32(0x10248058) = FBITS((float)(int32_t)MEM32(p + 0x10));
            MEM32(0x1024805C) = FBITS((float)(int32_t)MEM32(p + 0x14));
            /* edx as left by 0x10094240: exit 0x1009426A loads [0x1014EB20], exit 0x100942AC idx*3 */
            r_edx = (v >= u || u == 0) ? MEM32(0x1014EB20) : idx * 3u;
        }
        const uint32_t P = ent + 0x38;
        MEM32(0x10248044) = RF(FD(0x10248044) - FD(P));
        MEM32(0x10248048) = RF(FD(0x10248048) - FD(P + 4));
        MEM32(0x1024804C) = RF(FD(0x1024804C) - FD(P + 8));
        MEM32(0x10248054) = RF(FD(0x10248054) - FD(P));
        MEM32(0x10248058) = RF(FD(0x10248058) - FD(P + 4));
        MEM32(0x1024805C) = RF(FD(0x1024805C) - FD(P + 8));
        for (int i = 0; i < 3; i++) { b[i] = MEM32(0x10248044 + 4u * i); b[3 + i] = MEM32(0x10248054 + 4u * i); }
    } else {
        const uint32_t bx = cb ? cb : box;
        if (bx) for (int i = 0; i < 3; i++) { b[i] = MEM32(bx + 4u * i); b[3 + i] = MEM32(bx + 0x10 + 4u * i); }
        else memcpy(b, lbox, sizeof b);              /* local inverted box of 0x100BD54B */
    }
    const double half = FD(0x100F9FA0);
    uint32_t h[3], c[3];
    for (int i = 0; i < 3; i++) h[i] = RF((BFLT(b[3 + i]) - (double)BFLT(b[i])) * half);
    for (int i = 0; i < 3; i++) c[i] = RF(((double)BFLT(b[i]) + (double)BFLT(b[3 + i])) * half);
    if (!anim) {                                    /* GetScaling = ent+0x170 */
        const uint32_t S = ent + 0x170;
        for (int i = 0; i < 3; i++) h[i] = RF(FD(S + 4u * i) * (double)BFLT(h[i]));
        for (int i = 0; i < 3; i++) c[i] = RF(FD(S + 4u * i) * (double)BFLT(c[i]));
    }
    /* 0x100BD6E9: position, box of the entity, rejection against the line box (0x100BD834) */
    const uint32_t P = ent + 0x38;
    float lo[3], hi[3];
    for (int i = 0; i < 3; i++) {
        c[i] = RF((double)BFLT(c[i]) + FD(P + 4u * i));
        lo[i] = BFLT(RF((double)BFLT(c[i]) - (double)BFLT(h[i])));
        hi[i] = BFLT(RF((double)BFLT(h[i]) + (double)BFLT(c[i])));
    }
    const int rej = lo[0] > BFLT(MEM32(lb + 0xC)) || lo[1] > BFLT(MEM32(lb + 0x10)) || lo[2] > BFLT(MEM32(lb + 0x14))
                 || hi[0] < BFLT(MEM32(lb)) || hi[1] < BFLT(MEM32(lb + 4)) || hi[2] < BFLT(MEM32(lb + 8));
    if (rej) {
        if (g_stats) s_rej++;
        esp = E;
        ret0(E, lb, r_edx);
        return 1;
    }
    esp = E;
    eax = s_eax; ecx = s_ecx; edx = s_edx;
    g_flag_k = fk; g_flag_a = fa; g_flag_b = fb; g_flag_cf = fcf;
    return 0;
}

static int box_eq(const uint32_t *a, const uint32_t *b) { return !memcmp(a, b, 9 * 4); }
static void box_get(uint32_t *o) { for (int i = 0; i < 9; i++) o[i] = MEM32(0x10248044u + 4u * i); }
static void box_put(const uint32_t *o) { for (int i = 0; i < 9; i++) MEM32(0x10248044u + 4u * i) = o[i]; }

/* check mode of 0x100BDCD0: every 0x100BD470 call is recorded (entity, type, info, flags, result) */
typedef struct { uint32_t ent, type, info, flags, res; } rec_t;
static rec_t *g_rec; static size_t g_rec_n, g_rec_cap; static int g_recording, g_rec_afe;
static void sub_100BD470_body(void);
void sub_100BD470(void) {
    if (__builtin_expect(g_recording, 0)) {
        if (g_rec_n == g_rec_cap) { g_rec_cap = g_rec_cap ? 2 * g_rec_cap : 65536; g_rec = realloc(g_rec, g_rec_cap * sizeof *g_rec); }
        rec_t *r = &g_rec[g_rec_n++];
        r->ent = MEM32(esp + 0x10); r->type = MEM32(esp + 0x14); r->info = MEM32(esp + 0x18); r->flags = MEM32(esp + 0x1C);
        g_afe0_guest = 0;
        sub_100BD470_body();
        r = &g_rec[g_rec_n - 1];
        r->res = eax;
        g_rec_afe |= g_afe0_guest;
        return;
    }
    sub_100BD470_body();
}
static void sub_100BD470_body(void) {
    const int m = mode();
    if (m == 1) { sub_100BD470_lifted(); return; }
    if (m == 0) { if (!bd470_native()) { if (g_stats) c_fall++; sub_100BD470_lifted(); } return; }
    /* check mode */
    gstate_t s0, s1, s2;
    uint32_t B0[9], B1[9], B2[9];
    const uint32_t info = MEM32(esp + 0x18);
    const uint32_t i0 = info ? MEM32(info) : 0;
    gs_save(&s0); box_get(B0);
    c_calls++;
    if (!bd470_native()) { c_fall++; sub_100BD470_lifted(); return; }
    gs_save(&s1); box_get(B1);
    const uint32_t i1 = info ? MEM32(info) : 0;
    box_put(B0); if (info) MEM32(info) = i0;
    gs_load(&s0);
    sub_100BD470_lifted();
    gs_save(&s2); box_get(B2);
    const uint32_t i2 = info ? MEM32(info) : 0;
    c_rej++;
    int bad = 0;
    if (s1.r[0] != s2.r[0]) { if (!bad++) c_badf[0]++; }
    /* after a native recompute of the animated box the lifted run takes the cached exit of 0x10094240
     * (other edx); in a real run the lifted code would have recomputed too, so edx is not compared then */
    if (g_afe0_guest) { s1.r[2] = s2.r[2]; c_edx_skip++; }
    if (memcmp(s1.r + 1, s2.r + 1, 7 * 4)) { if (!bad++) c_badf[1]++; }
    if (s1.fk != s2.fk || s1.fa != s2.fa || s1.fb != s2.fb || s1.fcf != s2.fcf) { if (!bad++) c_badf[2]++; }
    if (memcmp(s1.st, s2.st, sizeof s1.st)) { if (!bad++) c_badf[3]++; }
    if (i1 != i2) { if (!bad++) c_badf[4]++; }
    if (!box_eq(B1, B2)) { if (!bad++) c_badf[5]++; }
    if (bad) {
        if (c_bad < 20)
            fprintf(stderr, "[trace-check] diff type %u ent %08X: eax %X/%X ecx %X/%X edx %X/%X esp %X/%X fk %u/%u box0 %08X/%08X\n",
                    MEM32(s0.r[4] + 0x14), MEM32(s0.r[4] + 0x10), s1.r[0], s2.r[0], s1.r[1], s2.r[1], s1.r[2], s2.r[2],
                    s1.r[4], s2.r[4], s1.fk, s2.fk, B1[0], B2[0]);
        c_bad++;
    }
    static time_t last;
    time_t now = time(NULL);
    if (!last) last = now;
    if (now - last >= 20) { last = now; check_stats(); }
}

/* ------------------------------------------------------------------ 0x100BC1B0 collision-mesh trace, native */
/* VTriangle::GetTraceIntersection (vBase71 0x1033F940, thiscall tri {v0*,v1*,v2*}, (S*, D*, bool, float *t),
 * ret 0x10, AL) with the lift's arithmetic: VVertex3f operator- 0x10340220 (float-rounded components),
 * Cross 0x1033FDB0 (double products, double difference, float), Dot 0x1033FE40 (double, NOT rounded: the
 * result stays on the x87 and is used unrounded unless the guest stores it) */
static inline void v_sub(float o[3], const float a[3], const float b[3]) {
    for (int i = 0; i < 3; i++) o[i] = (float)((double)a[i] - (double)b[i]);
}
static inline void v_cross(float a[3], const float b[3]) {      /* a = a x b as 0x1033FDB0 */
    const double ax = a[0], ay = a[1], az = a[2], bx = b[0], by = b[1], bz = b[2];
    const double Y = bx * az - bz * ax;
    const double Z = by * ax - ay * bx;
    const double X = bz * ay - by * az;
    a[0] = (float)X; a[1] = (float)Y; a[2] = (float)Z;
}
static inline double v_dot(const float t[3], const float a[3]) { /* this=t, arg=a as 0x1033FE40 */
    return ((double)a[2] * (double)t[2] + (double)a[1] * (double)t[1]) + (double)a[0] * (double)t[0];
}
static inline void ldv(float o[3], uint32_t va) { for (int i = 0; i < 3; i++) o[i] = BFLT(MEM32(va + 4u * i)); }

static double g_k_zero_bc;                               /* [0x100F9BA4] f (vision) */
static double g_k_mul, g_k_eps, g_k_one, g_k_zero;       /* [0x10390128] f, [0x1038A280] d, [0x1038A2A4] f, [0x1038A290] f */

static int gti(uint32_t tv0, uint32_t tv1, uint32_t tv2, const float S[3], const float D[3], int both, float *t) {
    float v0[3], v1[3], v2[3], e1[3], e2[3], P[3], w[3], Q[3];
    ldv(v0, tv0); ldv(v1, tv1); ldv(v2, tv2);
    memcpy(P, D, sizeof P);
    v_sub(e2, v2, v0);
    v_cross(P, e2);
    v_sub(e1, v1, v0);
    const float det = (float)(v_dot(e1, P) * g_k_mul);
    if (both) {
        if (fabs((double)det) <= g_k_eps) return 0;                  /* continue iff |det| > eps or NaN */
        const float inv = (float)(g_k_one / (double)det);
        v_sub(w, S, v0);
        const double u = v_dot(w, P) * (double)inv;
        const float uf = (float)u;
        if (u < g_k_zero) return 0;
        if ((double)uf > g_k_one) return 0;
        memcpy(Q, w, sizeof Q);
        v_cross(Q, e1);
        const double v = v_dot(D, Q) * (double)inv;
        if (v < g_k_zero) return 0;
        if ((double)uf + v > g_k_one) return 0;
        const double tt = v_dot(e2, Q) * (double)inv;
        *t = (float)tt;
        return !(tt < g_k_zero);
    }
    if ((double)det < g_k_eps) return 0;                              /* continue iff !(det < eps) */
    v_sub(w, S, v0);
    const double u = v_dot(w, P);
    const float uf = (float)u;
    if (u < g_k_zero) return 0;
    if ((double)uf > (double)det) return 0;
    memcpy(Q, w, sizeof Q);
    v_cross(Q, e1);
    const double v = v_dot(D, Q);
    if (v < g_k_zero) return 0;
    if ((double)uf + v > (double)det) return 0;
    const double d2 = v_dot(e2, Q);
    *t = (float)(d2 * (g_k_one / (double)det));
    return 1;
}

void sub_1002EA50(void);

/* 0x100BC1B0 cdecl (entity, int fromLast, S*, D*, float *best, float *hit, int *tri, float *plane) -> eax.
 * Guest calls kept: VisPhysics_cl::GetCollisionMeshEntity 0x1002EA50, VStreamResource::EnsureLoaded [0x100F9904].
 * Reproduced: eax, ebx/esi/edi/ebp, esp, published flags, x87, all outputs, the argument slot [esp+8] the
 * original reuses as its flag pointer. Not reproduced: ecx/edx (scratch; the only caller 0x100BD2F0 and its
 * callers reload them before use). */
static void bc1b0_native(void) {
    FIX_LOCALS;
    const uint32_t E = esp;
    const uint32_t ent = MEM32(E + 4), fromLast = MEM32(E + 8), pS = MEM32(E + 0xC), pD = MEM32(E + 0x10);
    const uint32_t pBest = MEM32(E + 0x14), pHit = MEM32(E + 0x18), pTri = MEM32(E + 0x1C), pPl = MEM32(E + 0x20);
    const uint32_t s_ebx = ebx, s_esi = esi, s_edi = edi, s_ebp = ebp;
    esp = E - 0x44;                                  /* frame: sub 0x38, push ebx/esi/edi */
    PUSH32(esp, MEM32(0x1013C554));
    PUSH32(esp, ent);
    ecx = 0x101395B8u;
    RECOMP_CALL(sub_1002EA50);                      /* thiscall, ret 8 */
    const uint32_t mesh = eax;
    ecx = mesh;
    RECOMP_ICALL(MEM32(0x100F9904));                /* EnsureLoaded(mesh) */
    ebx = s_ebx; esi = s_esi; edi = s_edi; ebp = s_ebp;
    float S[3], D[3];
    ldv(S, pS); ldv(D, pD);
    int32_t count = (int32_t)MEM32(mesh + 0x2C), i = 0;
    uint32_t ret = 0;
    if (fromLast) {
        i = (int32_t)MEM32(ent + 0x164);
        if (i < 0) goto out;
        count = i + 1;
    }
    {
        uint32_t pl = MEM32(mesh + 0x68) + (uint32_t)i * 16u, fp = MEM32(mesh + 0x7C) + (uint32_t)i;
        const uint32_t m38 = mesh + 0x38, vb = MEM32(m38 + 4), ib = MEM32(m38 + 0xC);
        const uint8_t skip2 = MEM8(0x1013705C);
        MEM32(E + 8) = fp;
        for (; i < count; i++, pl += 16u, fp++, MEM32(E + 8) = fp) {
            const uint8_t fl = MEM8(fp);
            if ((fl & 2) && skip2) continue;
            const int both = (fl & 1) != 0;
            if (!both) {
                const double nx = FD(pl), ny = FD(pl + 4), nz = FD(pl + 8);
                const double v1 = (((double)S[1] * ny + (double)S[0] * nx) + nz * (double)S[2]) + FD(pl + 0xC);
                if (v1 <= g_k_zero_bc) continue;
                const double v2 = ((double)BFLT(MEM32(pD + 4)) * ny + (double)BFLT(MEM32(pD)) * nx) + nz * (double)BFLT(MEM32(pD + 8));
                if (v2 >= g_k_zero_bc) continue;
            }
            uint32_t a, b, c;                       /* 0x10010E70 */
            if (!ib) { a = vb + (uint32_t)i * 0x24u; b = a + 0xC; c = vb + ((uint32_t)i * 9u + 6u) * 4u; }
            else {
                const uint32_t q = ib + (uint32_t)i * 6u;
                a = vb + (uint32_t)MEM16(q) * 0xCu; b = vb + (uint32_t)MEM16(q + 2) * 0xCu; c = vb + (uint32_t)MEM16(q + 4) * 0xCu;
            }
            float t = 0;
            if (g_stats) s_tris++;
            if (!gti(a, b, c, S, D, both, &t)) continue;
            if (!pBest) { MEM32(pTri) = (uint32_t)i; ret = 1; goto out; }
            if (!(t < BFLT(MEM32(pBest)))) continue;
            MEM32(pBest) = FBITS(t);
            ret = 1;
            for (int k = 0; k < 3; k++) MEM32(pHit + 4u * k) = RF((double)D[k] * (double)t + (double)S[k]);
            for (int k = 0; k < 4; k++) MEM32(pPl + 4u * k) = MEM32(pl + 4u * k);
            MEM32(pTri) = (uint32_t)i;
        }
    }
out:
    eax = ret;
    _flag_a = E - 0x38u; _flag_b = 0x38u;            /* add esp, 0x38 */
    _cf = (uint32_t)((uint32_t)(_flag_a + _flag_b) < (uint32_t)_flag_a);
    _flag_k = FK_ADD;
    RECOMP_FLAGS_OUT();
    esp = E + 4;
}

static void init_consts(void) {
    g_k_zero_bc = FD(0x100F9BA4);
    g_k_mul = FD(0x10390128); g_k_eps = *(double *)ADDR(0x1038A280); g_k_one = FD(0x1038A2A4); g_k_zero = FD(0x1038A290);
    if (MEM32(0x100F95A0) != 0x1033F940u && g_mode2 != 1) {   /* import not bound to the lifted vBase71 copy */
        fprintf(stderr, "[trace] 0x100BC1B0: GetTraceIntersection import is 0x%08X, keeping lifted\n", MEM32(0x100F95A0));
        g_mode2 = 1;
    }
}

void sub_100BC1B0(void) {
    if (__builtin_expect(g_mode < 0, 0)) init();
    const int m = g_mode2;
    if (m == 1) { sub_100BC1B0_lifted(); return; }
    if (m == 0) { bc1b0_native(); return; }
    gstate_t s0, s1, s2;
    const uint32_t E = esp;
    const uint32_t pBest = MEM32(E + 0x14), pHit = MEM32(E + 0x18), pTri = MEM32(E + 0x1C), pPl = MEM32(E + 0x20);
    uint32_t o0[10], o1[10], o2[10];
#define OUTS(o) do { (o)[0] = MEM32(E + 8); (o)[1] = pBest ? MEM32(pBest) : 0; (o)[2] = pTri ? MEM32(pTri) : 0; \
        for (int k = 0; k < 3; k++) (o)[3 + k] = pHit ? MEM32(pHit + 4u * k) : 0; \
        for (int k = 0; k < 4; k++) (o)[6 + k] = pPl ? MEM32(pPl + 4u * k) : 0; } while (0)
#define PUTS(o) do { MEM32(E + 8) = (o)[0]; if (pBest) MEM32(pBest) = (o)[1]; if (pTri) MEM32(pTri) = (o)[2]; \
        if (pHit) for (int k = 0; k < 3; k++) MEM32(pHit + 4u * k) = (o)[3 + k]; \
        if (pPl) for (int k = 0; k < 4; k++) MEM32(pPl + 4u * k) = (o)[6 + k]; } while (0)
    OUTS(o0); gs_save(&s0);
    bc1b0_native();
    gs_save(&s1); OUTS(o1);
    PUTS(o0); gs_load(&s0);
    sub_100BC1B0_lifted();
    gs_save(&s2); OUTS(o2);
    d_calls++;
    int bad = 0;
    if (s1.r[0] != s2.r[0]) { if (!bad++) d_badf[0]++; }
    if (s1.r[3] != s2.r[3] || s1.r[4] != s2.r[4] || s1.r[5] != s2.r[5] || s1.r[6] != s2.r[6] || s1.r[7] != s2.r[7]) { if (!bad++) d_badf[1]++; }
    if (s1.fk != s2.fk || s1.fa != s2.fa || s1.fb != s2.fb || s1.fcf != s2.fcf) { if (!bad++) d_badf[2]++; }
    if (memcmp(s1.st, s2.st, sizeof s1.st)) { if (!bad++) d_badf[3]++; }
    if (memcmp(o1, o2, sizeof o1)) { if (!bad++) d_badf[4]++; }
    if (bad) {
        if (d_bad < 20)
            fprintf(stderr, "[trace-check] 1B0 diff: eax %X/%X best %08X/%08X tri %u/%u hit %08X/%08X slot %08X/%08X\n",
                    s1.r[0], s2.r[0], o1[1], o2[1], o1[2], o2[2], o1[3], o2[3], o1[0], o2[0]);
        d_bad++;
    }
}

/* ------------------------------------------------------------------ 0x100BDCD0 native loop */
/* cdecl (start*, dir*, len, mask, out* (nearest hit, or 0 = first hit), flags, ignore1, ignore2, linebox*) -> eax 0/1. VisCollisionToolkit trace
 * over all entities: first the cached last hit ([0x10248070] / model [0x1024806C]), then 1..[0x1014EA7C].
 * Per entity the type of 0x100BC780 inline and 0x100BD470 with the original argument block on the guest
 * stack; line box 0x100BBC60, VMappingVertex ctor (vBase71 import) and the best-hit copy 0x10065690 stay guest
 * calls. Registers/flags as the original; the 0x8C-byte frame (hit info at esp+0x34) lives on the guest stack. */
void sub_100BBC60(void);
void sub_10065690(void);
unsigned long long e_calls, e_bad, e_skip, e_ents, e_regskip;

static inline uint32_t bc780(uint32_t ent, uint32_t fl) {
    if (fl & 0x100) return 1;
    if (fl & 0x200) return 2;
    if (fl & 0x400) return 7;
    return MEM32(ent + 0xFC);
}
/* 0x100BD470 with the argument block at sp (sp = esp after the pushes) */
static inline void call470(uint32_t sp, uint32_t a1, uint32_t a2, uint32_t a3, uint32_t ent, uint32_t type,
                           uint32_t info, uint32_t fl, uint32_t lb) {
    FIX_LOCALS;
    MEM32(sp) = a1; MEM32(sp + 4) = a2; MEM32(sp + 8) = a3; MEM32(sp + 0xC) = ent; MEM32(sp + 0x10) = type;
    MEM32(sp + 0x14) = info; MEM32(sp + 0x18) = fl; MEM32(sp + 0x1C) = lb;
    esp = sp;
    RECOMP_CALL(sub_100BD470);
}

static void bdcd0_native(void) {
    FIX_LOCALS;
    const uint32_t E = esp, F = E - 0x8Cu, G = F - 4;
    const uint32_t s_ebx = ebx, s_esi = esi, s_edi = edi, s_ebp = ebp;
    MEM32(F + 8) = s_ebx; MEM32(F + 4) = s_esi; MEM32(F) = s_edi;
    MEM32(F + 0x4C) = 0; MEM32(F + 0x50) = 0; MEM32(F + 0x54) = 0; MEM32(F + 0x58) = 0;
    for (uint32_t o = 0x64; o <= 0x80; o += 4) MEM32(F + o) = 0;
    esp = F;
    ecx = E - 8;
    RECOMP_ICALL(MEM32(0x100F9810));                /* VMappingVertex::VMappingVertex */
    esp = F;
    uint32_t r_eax = eax, r_ecx = ecx, r_edx = edx;
    const uint32_t a1 = MEM32(E + 4), a2 = MEM32(E + 8), a3 = MEM32(E + 0xC), mask = MEM32(E + 0x10), multi = MEM32(E + 0x14),
                   fl = MEM32(E + 0x18), ig1 = MEM32(E + 0x1C), ig2 = MEM32(E + 0x20);
    uint32_t lb = MEM32(E + 0x24);
    MEM32(F + 0x18) = 0; MEM32(F + 0x14) = 0x4B18967Fu; MEM32(F + 0x10) = 0;
    if (!lb) {
        esp = F;
        PUSH32(esp, F + 0x1C); PUSH32(esp, a3); PUSH32(esp, a2); PUSH32(esp, a1);
        ebx = 0; esi = 0; edi = s_edi;
        RECOMP_CALL(sub_100BBC60);
        esp = F;
        r_eax = eax; r_ecx = ecx; r_edx = edx;
        lb = F + 0x1C;
    }
    ebx = lb; esi = 0; edi = fl;
    r_eax = MEM32(0x10248070);
    if (!(r_eax < MEM32(0x10138B00))) { r_eax = 0; MEM32(0x10248070) = 0; }
    uint32_t info = 0;
    if (multi || (MEM8(0x10248084) & 1)) {
        info = F + 0x34; r_eax = info;
    } else if (r_eax) {
        r_edx = MEM32(0x1014EAFC); r_ecx = MEM32(0x1024806C);
        if (r_ecx == MEM32(r_edx + r_eax * 4)) {
            r_ecx = MEM32(0x101364A8);
            const uint32_t ent = MEM32(r_ecx + r_eax * 4);
            if (ent) {
                r_edx = mask;
                if (MEM32(ent + 0x100) & mask) {
                    const uint32_t ty = bc780(ent, fl);
                    esi = ent;
                    call470(F - 0x20, a1, a2, a3, ent, ty, 0, fl, lb);
                    esp = F;
                    if (eax) {
                        eax = 1;
                        ebx = s_ebx; esi = s_esi; edi = s_edi;
                        _flag_a = E - 0x80u; _flag_b = 0x80u; _cf = (uint32_t)((uint32_t)(_flag_a + _flag_b) < _flag_a); _flag_k = FK_ADD;
                        RECOMP_FLAGS_OUT();
                        esp = E + 4;
                        return;
                    }
                    r_eax = eax; r_ecx = ecx; r_edx = edx;
                    MEM32(F + 0x10) = ent;
                }
            }
        }
    }
    MEM32(F + 0xC) = info;
    const uint32_t skip = MEM32(F + 0x10);
    MEM32(G) = s_ebp;                               /* push ebp */
    r_eax = MEM32(0x1014EA7C);
    uint32_t bp = 1, res = 0;
    if (r_eax >= 1) {
        do {
            r_ecx = MEM32(0x101364A8);
            const uint32_t ent = MEM32(r_ecx + bp * 4);
            if (!ent) goto next;
            r_edx = mask;
            if (!(MEM32(ent + 0x100) & mask)) goto next;
            if (ent == ig1 || ent == ig2 || ent == skip) goto next;
            {
                const uint32_t ty = bc780(ent, fl);
                esi = ent; ebp = bp;
                call470(G - 0x20, a1, a2, a3, ent, ty, info, fl, lb);
                esp = G;
                r_eax = eax; r_ecx = ecx; r_edx = edx;
                if (r_eax != 1) goto next;
                r_ecx = multi;                      /* mov ecx, [esp+0xa4]; test ecx, ecx */
                if (!multi) {
                    r_eax = info;
                    if (!info) {
                        MEM32(0x10248070) = bp;
                        r_ecx = MEM32(0x1014EAFC); r_edx = MEM32(r_ecx + bp * 4);
                        MEM32(0x1024806C) = r_edx;
                        eax = 1; ecx = r_ecx; edx = r_edx;
                        ebx = s_ebx; esi = s_esi; edi = s_edi; ebp = s_ebp;
                        _flag_a = E - 0x80u; _flag_b = 0x80u; _cf = (uint32_t)((uint32_t)(_flag_a + _flag_b) < _flag_a); _flag_k = FK_ADD;
                        RECOMP_FLAGS_OUT();
                        esp = E + 4;
                        return;
                    }
                    goto next;
                }
                res = 1; MEM32(F + 0x18) = 1;
                if (FD(F + 0x48) < FD(F + 0x14)) {     /* fcomp / fnstsw / test ah,5 / jp */
                    esp = G;
                    PUSH32(esp, F + 0x34);
                    edx = F + 0x34;
                    ecx = multi;                    /* thiscall: *out = hit info (VisTraceLineInfo copy) */
                    RECOMP_CALL(sub_10065690);      /* ret 4 */
                    esp = G;
                    r_ecx = ecx; r_edx = edx;
                    MEM32(F + 0x14) = MEM32(F + 0x48);
                }
            }
        next:
            r_eax = MEM32(0x1014EA7C);
            bp++;
        } while (bp <= r_eax);
    }
    (void)res;
    eax = MEM32(F + 0x18); ecx = r_ecx; edx = r_edx;
    ebx = s_ebx; esi = s_esi; edi = s_edi; ebp = s_ebp;
    _flag_a = E - 0x80u; _flag_b = 0x80u; _cf = (uint32_t)((uint32_t)(_flag_a + _flag_b) < _flag_a); _flag_k = FK_ADD;
    RECOMP_FLAGS_OUT();
    esp = E + 4;
}

void sub_100BDCD0_impl(void) {
    const int m = g_mode3;
    if (m == 1) { sub_100BDCD0_lifted(); return; }
    if (m == 0) { bdcd0_native(); return; }
    /* check: with an out pointer (arg 5) the nearest hit is copied there by 0x10065690 (thiscall ecx = out,
     * 0x50 bytes + VMappingVertex at +0x50): that block is saved, restored before the lifted run and compared */
    const uint32_t outp = MEM32(esp + 0x14);
    uint8_t o0[0xA0], o1[0xA0];
    if (outp) memcpy(o0, (void *)ADDR(outp), sizeof o0);
    gstate_t s0, s1, s2;
    gs_save(&s0);
    const uint32_t c70 = MEM32(0x10248070), c6c = MEM32(0x1024806C);
    g_rec_n = 0; g_rec_afe = 0; g_recording = 1;
    bdcd0_native();
    g_recording = 0;
    gs_save(&s1);
    const size_t n1 = g_rec_n;
    const uint32_t n70 = MEM32(0x10248070), n6c = MEM32(0x1024806C);
    MEM32(0x10248070) = c70; MEM32(0x1024806C) = c6c;
    if (outp) { memcpy(o1, (void *)ADDR(outp), sizeof o1); memcpy((void *)ADDR(outp), o0, sizeof o0); }
    gs_load(&s0); memcpy(g_st, s0.st, sizeof s0.st);
    g_recording = 1;
    sub_100BDCD0_lifted();
    g_recording = 0;
    gs_save(&s2);
    e_calls++; e_ents += n1;
    int bad = 0;
    if (g_rec_n != 2 * n1 || memcmp(g_rec, g_rec + n1, n1 * sizeof *g_rec)) bad = 1;
    if (s1.r[0] != s2.r[0] || memcmp(s1.r + 3, s2.r + 3, 5 * 4)) bad |= 2;
    if (g_rec_afe) e_regskip++;
    else if (s1.r[1] != s2.r[1] || s1.r[2] != s2.r[2]) bad |= 2;
    if (s1.fk != s2.fk || s1.fa != s2.fa || s1.fb != s2.fb || s1.fcf != s2.fcf) bad |= 4;
    if (memcmp(s1.st, s2.st, sizeof s1.st)) bad |= 8;
    if (MEM32(0x10248070) != n70 || MEM32(0x1024806C) != n6c) bad |= 16;
    if (outp && memcmp(o1, (void *)ADDR(outp), sizeof o1)) bad |= 32;
    if (outp) e_skip++;                             /* counts the calls with an out pointer */
    if (bad) {
        if (e_bad < 20)
            fprintf(stderr, "[trace-check] BDCD0 diff mask %d: calls native %zu lifted %zu, eax %X/%X ecx %X/%X edx %X/%X\n",
                    bad, n1, g_rec_n - n1, s1.r[0], s2.r[0], s1.r[1], s2.r[1], s1.r[2], s2.r[2]);
        e_bad++;
    }
    static time_t last;
    time_t now = time(NULL);
    if (!last) last = now;
    if (now - last >= 20) { last = now; check_stats(); }
}
