/*
 * fix_vbase.c - vBase71.dll (rebased to 0x10300000) image loading hot spots, native.
 * BFEMP's map load spends ~40 % of a phase in these four (loading ~1 200 PNGs and
 * scaling them to power-of-two sizes). Addresses below are the rebased ones.
 *
 *   0x103105C0  stdcall(dst, src, a, b, c, d) ret 0x18: scale c rows of b pixels (d bytes
 *               each) to a pixels per row. a == b: copy a*c*d bytes (rep movsd/movsb).
 *               a > b: linear interpolation (floor/ceil of x += (b-1)/(a-1), x87 doubles).
 *               a < b: box average over [round(x), round(x+step)] (x += (b-1)/a), idiv.
 *               void; eax/ecx/edx are scratch (left alone), ebx/esi/edi/ebp as before.
 *   0x10385894  no args, value in st(0) (popped), result edx:eax = truncated int64, ecx scratch.
 *               MSVC's _ftol2-style fistp + correction; reproduced bit for bit (incl. ecx).
 *   0x10371A44  cdecl(png_ptr, row_info, row, prev_row, filter): libpng png_read_filter_row.
 *               Filters 1-4 native; filter 0 nothing; a bad filter type (warning call) and
 *               rowbytes < bpp (the original would run away) go to the lifted original.
 *   0x10321630  cdecl(strm, start): zlib inflate_fast (1.2.x layout: hold @+0x30, bits @+0x34,
 *               window/wsize/whave/write @+0x20..0x2C, lencode/distcode @+0x44/+0x48).
 *
 * All doubles are plain C doubles (the lift uses double for the x87 stack as well);
 * file-wide fp contract is off so a*b+c stays two roundings.
 *
 * EM4_LIFTED_VBASE=1  run the lifted originals.
 * EM4_VBASE_CHECK=1   run native and lifted on identical state (regs, x87, memory restored in
 *                     between), compare results, statistics via atexit on stderr.
 */
#define RECOMP_GENERATED_CODE
#include "recomp_types.h"
#include <math.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#pragma clang fp contract(off)

void sub_103105C0_lifted(void);
void sub_10385894_lifted(void);
void sub_10371A44_lifted(void);
void sub_10321630_lifted(void);

#define FIX_LOCALS uint32_t _cf = 0, _flag_a = 0, _flag_b = 0, _flag_k = FK_NONE; (void)_cf

static inline uint8_t *H(uint32_t va) { return (uint8_t *)ADDR(va); }
static inline double rdd(uint32_t va) { double d; memcpy(&d, H(va), 8); return d; }
static inline uint32_t u32(const uint8_t *p) { uint32_t v; memcpy(&v, p, 4); return v; }

/* ---- mode ---------------------------------------------------------------- */
static int mode(void) {            /* 0 native, 1 lifted, 2 check */
    static int m = -1;
    if (m < 0) {
        const char *a = getenv("EM4_LIFTED_VBASE"), *b = getenv("EM4_VBASE_CHECK");
        m = (a && *a && *a != '0') ? 1 : (b && *b && *b != '0') ? 2 : 0;
    }
    return m;
}

enum { F_SCALE, F_FTOL, F_FILTER, F_INFLATE, F_N };
static const char *const fname[F_N] = { "105C0 scale", "85894 ftol", "71A44 filter", "21630 inflate_fast" };
static unsigned long long c_calls[F_N], c_bad[F_N], c_skip[F_N], c_native[F_N];
static unsigned long long c_scr[F_N];          /* differences in scratch regs (informational) */
static unsigned long long c_path[3], c_ftol_slow, c_inf[6];
static int stats_registered;
static void stats(void) {
    for (int i = 0; i < F_N; i++)
        fprintf(stderr, "[vbase-check] %-20s %llu calls, %llu compared, %llu skipped (fallback/too big), "
                "%llu MISMATCHES, scratch-register differences %llu\n",
                fname[i], c_calls[i], c_calls[i] - c_skip[i], c_skip[i], c_bad[i], c_scr[i]);
}
static void stats2(void) {
    fprintf(stderr, "[vbase-check] inflate paths: dist<=have %llu (len<3 %llu), window write==0 %llu, write<op %llu, write>=op %llu, bad distance %llu\n",
            c_inf[0], c_inf[5], c_inf[1], c_inf[2], c_inf[3], c_inf[4]);
    fprintf(stderr, "[vbase-check] scale paths: copy %llu, interpolate(a>b) %llu, box(a<b) %llu; slow ftol %llu\n",
            c_path[0], c_path[1], c_path[2], c_ftol_slow);
}
static void reg_stats(void) { if (!stats_registered) { stats_registered = 1; atexit(stats2); atexit(stats); } }

/* EM4_VBASE_TIME=1: wall time spent in the (native or lifted) bodies, printed at exit */
#include <time.h>
#include <stdatomic.h>
static int timing(void) { static int v = -1; if (v < 0) { const char *e = getenv("EM4_VBASE_TIME"); v = e && *e && *e != '0'; } return v; }
static _Atomic unsigned long long t_ns[F_N], t_n[F_N];
static unsigned long long now_ns(void) { struct timespec t; clock_gettime(CLOCK_MONOTONIC, &t); return (unsigned long long)t.tv_sec * 1000000000ull + t.tv_nsec; }
static void tstats(void) {
    for (int i = 0; i < F_N; i++) if (t_n[i]) fprintf(stderr, "[vbase-time] %-20s %llu calls %.3f s (%s)\n", fname[i], (unsigned long long)t_n[i], t_ns[i] / 1e9, mode() == 1 ? "lifted" : "native");
}
static unsigned long long tstart(void) { static int r; if (!r) { r = 1; atexit(tstats); } return now_ns(); }
#define TIME_BEGIN(f) unsigned long long _t0 = (timing() && mode() != 2) ? tstart() : 0; int _f = (f)
#define TIME_END() do { if (_t0) { t_ns[_f] += now_ns() - _t0; t_n[_f]++; } } while (0)

typedef struct { uint32_t r_eax, r_ecx, r_edx, r_ebx, r_esi, r_edi, r_ebp, r_esp; } regs_t;   /* not register names: those are macros */
static void rget(regs_t *r) { r->r_eax = eax; r->r_ecx = ecx; r->r_edx = edx; r->r_ebx = ebx; r->r_esi = esi; r->r_edi = edi; r->r_ebp = ebp; r->r_esp = esp; }
static void rset(const regs_t *r) { eax = r->r_eax; ecx = r->r_ecx; edx = r->r_edx; ebx = r->r_ebx; esi = r->r_esi; edi = r->r_edi; ebp = r->r_ebp; esp = r->r_esp; }

/* a region of guest memory with a guard of 32 bytes on each side */
typedef struct { uint32_t va; uint32_t n; uint8_t *s0, *s1; } reg_t;
#define GUARD 32u
#define MAXREG (48u << 20)
static int reg_open(reg_t *r, uint32_t va, uint64_t n) {
    r->s0 = r->s1 = NULL;
    if (n > MAXREG || va < GUARD || (uint64_t)va + n + GUARD > 0xFFFFF000ull) return 0;
    r->va = va - GUARD; r->n = (uint32_t)n + 2 * GUARD;
    r->s0 = malloc(r->n); r->s1 = malloc(r->n);
    if (!r->s0 || !r->s1) { free(r->s0); free(r->s1); r->s0 = r->s1 = NULL; return 0; }
    memcpy(r->s0, H(r->va), r->n);
    return 1;
}
static void reg_native_done(reg_t *r) { memcpy(r->s1, H(r->va), r->n); memcpy(H(r->va), r->s0, r->n); }  /* keep native result, restore start */
static int reg_cmp(reg_t *r, const char *what) {
    int bad = memcmp(r->s1, H(r->va), r->n) != 0;
    if (bad) {
        for (uint32_t i = 0; i < r->n; i++)
            if (r->s1[i] != H(r->va)[i]) {
                fprintf(stderr, "[vbase-check] %s: memory differs at %08x (+%u of %u): native %02x lifted %02x\n",
                        what, r->va + i, i, r->n, r->s1[i], H(r->va)[i]);
                break;
            }
    }
    free(r->s0); free(r->s1);
    return bad;
}

/* ---- 0x10385894: truncation via fistp + correction -------------------------- */
static void ftol_exact(double x, uint32_t *peax, uint32_t *pedx, uint32_t *pecx) {
    int64_t q = fp_st0_to_i64(x, 0, g_fpu_cw);          /* fld st0 / fistp: shadow 0 */
    uint32_t lo = (uint32_t)q, hi = (uint32_t)((uint64_t)q >> 32);
    float fx = (float)x; uint32_t fxb; memcpy(&fxb, &fx, 4);
    uint32_t sgn = lo ? fxb : hi;                       /* edx at 'test edx, edx' */
    if (lo == 0 && (hi & 0x7FFFFFFFu) == 0) { *peax = 0; *pedx = hi; return; }
    double r = x - (double)q;
    float rf = (float)r; uint32_t rb; memcpy(&rb, &rf, 4);
    uint32_t c, e, carry;
    if ((int32_t)sgn < 0) {
        c = rb ^ 0x80000000u; e = c + 0x7FFFFFFFu; carry = e < c;
        uint32_t lo2 = lo + carry, cf2 = lo2 < lo;
        *peax = lo2; *pedx = hi + cf2;
    } else {
        c = rb; e = c + 0x7FFFFFFFu; carry = e < c;
        uint32_t lo2 = lo - carry, bw = lo < carry;
        *peax = lo2; *pedx = hi - bw;
    }
    *pecx = e;
}

/* low word of the truncated value, as `call 0x10385894` + eax; fast path when the
 * rounding mode is nearest and |v| < 2^31 (then it is exactly a C truncation) */
static inline int32_t ftol32(double v) {
    if (__builtin_expect(((g_fpu_cw >> 10) & 3) == 0 && v > -2147483648.0 && v < 2147483648.0, 1))
        return (int32_t)v;
    uint32_t a, d, c = 0;
    c_ftol_slow++;
    ftol_exact(v, &a, &d, &c);
    return (int32_t)a;
}

static void native_ftol(void) {
    double x = fp_pop_impl(g_st, &g_fp_top);
    uint32_t a, d;
    ftol_exact(x, &a, &d, &ecx);
    eax = a; edx = d;
}

void sub_10385894(void) {
    int m = mode();
    if (m == 1) { sub_10385894_lifted(); return; }
    FIX_LOCALS;
    if (m == 2) {
        reg_stats(); c_calls[F_FTOL]++;
        regs_t r0, r1, r2; rget(&r0);
        double xv = g_st[0]; int64_t xs = g_st_i64[0];
        int top0 = g_fp_top;
        RECOMP_ENTER(0x10385894u);
        native_ftol(); esp += 4; rget(&r1); int top1 = g_fp_top;
        rset(&r0);
        fp_push_impl(g_st, &g_fp_top, xv); g_st_i64[0] = xs;      /* put the operand back */
        (void)top0;
        sub_10385894_lifted(); rget(&r2);
        if (r1.r_eax != r2.r_eax || r1.r_edx != r2.r_edx || r1.r_esp != r2.r_esp || r1.r_ebx != r2.r_ebx || r1.r_esi != r2.r_esi ||
            r1.r_edi != r2.r_edi || r1.r_ebp != r2.r_ebp || r1.r_ecx != r2.r_ecx || top1 != g_fp_top) {
            c_bad[F_FTOL]++;
            if (c_bad[F_FTOL] < 10)
                fprintf(stderr, "[vbase-check] ftol(%.17g) native eax=%08x edx=%08x ecx=%08x top=%d / lifted eax=%08x edx=%08x ecx=%08x top=%d\n",
                        xv, r1.r_eax, r1.r_edx, r1.r_ecx, top1, r2.r_eax, r2.r_edx, r2.r_ecx, g_fp_top);
        }
        return;
    }
    RECOMP_ENTER(0x10385894u);
    native_ftol();
    RECOMP_FLAGS_OUT();
    esp += 4;                                   /* ret */
}

/* ---- 0x103105C0: scale rows ---------------------------------------------------- */
typedef struct { int32_t n, f; double frac, w; } colA_t;
typedef struct { int32_t lo, hi, cnt; } colB_t;

/* returns 0 when it could not run (allocation) and nothing was written */
static int scale(uint32_t dst, uint32_t src, int32_t a, int32_t b, int32_t c, int32_t d) {
    c_path[a == b ? 0 : a > b ? 1 : 2]++;
    if (a == b) {
        uint32_t n = (uint32_t)a * (uint32_t)c * (uint32_t)d;
        uint8_t *D = H(dst), *S = H(src);
        if (D + n <= S || S + n <= D) memcpy(D, S, n);
        else {                                  /* rep movsd forward, then rep movsb */
            uint32_t w = n >> 2;
            while (w--) { uint32_t t; memcpy(&t, S, 4); memcpy(D, &t, 4); D += 4; S += 4; }
            for (uint32_t k = n & 3; k; k--) *D++ = *S++;
        }
        return 1;
    }
    if (c <= 0 || a <= 0 || d <= 0) return 1;   /* the loops never write */
    double K0 = rdd(0x1038A298u), K1 = rdd(0x1038AC30u), Kc = rdd(0x1038AC18u);
    if (a > b) {
        double step = (double)(b - 1) / (double)(a - 1);
        colA_t *col = malloc((size_t)a * sizeof *col);
        if (!col) return 0;
        double x = K0;
        for (int32_t i = 0; i < a; i++) {
            double fl = floor(x), ce = ceil(x);
            col[i].n = ftol32(ce);
            col[i].f = ftol32(fl);
            col[i].frac = x - fl;
            col[i].w = K1 - (x - fl);
            x = x + step;
        }
        uint32_t ra = 0, rb = 0;
        for (int32_t r = 0; r < c; r++, ra += (uint32_t)a, rb += (uint32_t)b) {
            for (int32_t i = 0; i < a; i++) {
                uint8_t *o = H((ra + (uint32_t)i) * (uint32_t)d + dst);
                const colA_t *k = &col[i];
                if (k->n > b - 1) {
                    uint32_t idx = ((uint32_t)k->f + rb) * (uint32_t)d;
                    for (int32_t j = 0; j < d; j++) o[j] = H(idx + (uint32_t)j + src)[0];
                } else {
                    uint32_t i1 = ((uint32_t)k->n + rb) * (uint32_t)d, i2 = ((uint32_t)k->f + rb) * (uint32_t)d;
                    for (int32_t j = 0; j < d; j++) {
                        double A = (double)H(i1 + (uint32_t)j + src)[0] * k->frac;
                        double P = (double)H(i2 + (uint32_t)j + src)[0] * k->w;
                        o[j] = (uint8_t)ftol32(P + A);
                    }
                }
            }
        }
        free(col);
    } else {
        double step = (double)(b - 1) / (double)a;
        colB_t *col = malloc((size_t)a * sizeof *col);
        if (!col) return 0;
        double x = K0;
        for (int32_t i = 0; i < a; i++) {
            double xe = x + Kc, ce = ceil(x);
            int32_t lo = ftol32(ce > xe ? floor(x) : ce);
            if (lo < 0) lo = 0;
            x = x + step;
            xe = x + Kc; ce = ceil(x);
            int32_t hi = ftol32(ce > xe ? floor(x) : ce);
            if (hi > b - 1) hi = b - 1;
            col[i].lo = lo; col[i].hi = hi; col[i].cnt = hi - lo + 1;
        }
        uint32_t ra = 0, rb = 0;
        for (int32_t r = 0; r < c; r++, ra += (uint32_t)a, rb += (uint32_t)b) {
            for (int32_t i = 0; i < a; i++) {
                uint8_t *o = H((ra + (uint32_t)i) * (uint32_t)d + dst);
                const colB_t *k = &col[i];
                for (int32_t j = 0; j < d; j++) {
                    int32_t sum = 0;
                    if (k->lo <= k->hi) {
                        uint32_t p = ((rb + (uint32_t)k->lo) * (uint32_t)d + (uint32_t)j) + src;
                        for (int32_t t = k->cnt; t; t--, p += (uint32_t)d) sum += H(p)[0];
                    }
                    o[j] = (uint8_t)(k->cnt ? sum / k->cnt : 0);
                }
            }
        }
        free(col);
    }
    return 1;
}

static int native_scale(void) {
    return scale(MEM32(esp + 4), MEM32(esp + 8), (int32_t)MEM32(esp + 12), (int32_t)MEM32(esp + 16),
                 (int32_t)MEM32(esp + 20), (int32_t)MEM32(esp + 24));
}

static void selftest_once(void);
static void sub_103105C0_body(void);
void sub_103105C0(void) { selftest_once(); TIME_BEGIN(F_SCALE); sub_103105C0_body(); TIME_END(); }
static void sub_103105C0_body(void) {
    int m = mode();
    if (m == 1) { sub_103105C0_lifted(); return; }
    FIX_LOCALS;
    if (m == 2) {
        reg_stats(); c_calls[F_SCALE]++;
        uint32_t dst = MEM32(esp + 4);
        int32_t a = (int32_t)MEM32(esp + 12), c = (int32_t)MEM32(esp + 20), d = (int32_t)MEM32(esp + 24);
        uint64_t n = (a > 0 && c > 0 && d > 0) ? (uint64_t)((uint32_t)a * (uint32_t)c * (uint32_t)d) : 0;
        reg_t R;
        if (!reg_open(&R, dst, n)) { c_skip[F_SCALE]++; sub_103105C0_lifted(); return; }
        regs_t r0, r1, r2; rget(&r0);
        RECOMP_ENTER(0x103105C0u);
        int ok = native_scale();
        esp += 4 + 0x18; rget(&r1); int top1 = g_fp_top;
        reg_native_done(&R);
        rset(&r0);
        int top0 = g_fp_top; (void)top0;
        if (!ok) { c_skip[F_SCALE]++; free(R.s0); free(R.s1); sub_103105C0_lifted(); return; }
        sub_103105C0_lifted(); rget(&r2);
        int bad = reg_cmp(&R, "scale");
        if (r1.r_esp != r2.r_esp || r1.r_ebx != r2.r_ebx || r1.r_esi != r2.r_esi || r1.r_edi != r2.r_edi || r1.r_ebp != r2.r_ebp)
            { bad = 1; fprintf(stderr, "[vbase-check] scale: callee-saved regs/esp differ\n"); }
        (void)top1;
        if (r1.r_eax != r2.r_eax || r1.r_ecx != r2.r_ecx || r1.r_edx != r2.r_edx) c_scr[F_SCALE]++;
        c_bad[F_SCALE] += bad;
        return;
    }
    RECOMP_ENTER(0x103105C0u);
    if (!native_scale()) { sub_103105C0_lifted(); return; }
    RECOMP_FLAGS_OUT();
    esp += 4 + 0x18;                            /* ret 0x18 */
}

/* ---- 0x10371A44: png_read_filter_row ------------------------------------------ */
/* per-byte arithmetic on packed bytes (no carry between lanes) */
static inline uint32_t add8x4(uint32_t a, uint32_t b) { return ((a & 0x7F7F7F7Fu) + (b & 0x7F7F7F7Fu)) ^ ((a ^ b) & 0x80808080u); }
static inline uint64_t add8x8(uint64_t a, uint64_t b) { return ((a & 0x7F7F7F7F7F7F7F7Full) + (b & 0x7F7F7F7F7F7F7F7Full)) ^ ((a ^ b) & 0x8080808080808080ull); }
static inline uint32_t avg8x4(uint32_t a, uint32_t b) { return (a & b) + (((a ^ b) >> 1) & 0x7F7F7F7Fu); }   /* floor((a+b)/2) per byte */
static inline uint32_t ld32(const uint8_t *p) { uint32_t v; memcpy(&v, p, 4); return v; }
static inline void st32(uint8_t *p, uint32_t v) { memcpy(p, &v, 4); }
static inline void st24(uint8_t *p, uint32_t v) { p[0] = (uint8_t)v; p[1] = (uint8_t)(v >> 8); p[2] = (uint8_t)(v >> 16); }
static inline int paeth_pred(int a, int b, int c) {
    int p = b - c, q = a - c, s = p + q;
    int pa = p < 0 ? -p : p, pb = q < 0 ? -q : q, pc = s < 0 ? -s : s;
    return (pa > pb || pa > pc) ? ((pb > pc) ? c : b) : a;
}

/* returns 0 = not handled (bad filter / rowbytes < bpp), nothing written */
static int unfilter(uint32_t ri, uint32_t rowva, uint32_t prevva, uint32_t filter) {
    if (filter == 0) return 1;
    if (filter > 4) return 0;
    uint32_t bpp = (uint32_t)(((int32_t)H(ri)[0xB] + 7) >> 3);
    uint32_t rb = u32(H(ri + 4));
    uint8_t *row = H(rowva); const uint8_t *prev = H(prevva);
    uint32_t i;
    switch (filter) {
    case 1:                                                    /* Sub; jae: nothing if bpp >= rb */
        i = bpp;
        if (bpp == 4) {
            uint32_t l = ld32(row);
            for (; i + 4 <= rb; i += 4) { l = add8x4(ld32(row + i), l); st32(row + i, l); }
        } else if (bpp == 3) {
            uint32_t l = ld32(row) & 0xFFFFFFu;
            for (; i + 4 <= rb; i += 3) { l = add8x4(ld32(row + i), l) & 0xFFFFFFu; st24(row + i, l); }
        }
        for (; i < rb; i++) row[i] = (uint8_t)(row[i] + row[i - bpp]);
        return 1;
    case 2:                                                    /* Up */
        for (i = 0; i + 8 <= rb; i += 8) {
            uint64_t x, y; memcpy(&x, row + i, 8); memcpy(&y, prev + i, 8);
            x = add8x8(x, y); memcpy(row + i, &x, 8);
        }
        for (; i < rb; i++) row[i] = (uint8_t)(row[i] + prev[i]);
        return 1;
    case 3:                                                    /* Average */
        if (rb < bpp) return 0;
        for (i = 0; i < bpp; i++) row[i] = (uint8_t)(row[i] + (prev[i] >> 1));
        if (bpp == 4) {
            uint32_t l = ld32(row);
            for (; i + 4 <= rb; i += 4) { l = add8x4(ld32(row + i), avg8x4(l, ld32(prev + i))); st32(row + i, l); }
        } else if (bpp == 3) {
            uint32_t l = ld32(row) & 0xFFFFFFu;
            for (; i + 4 <= rb; i += 3) { l = add8x4(ld32(row + i), avg8x4(l, ld32(prev + i))) & 0xFFFFFFu; st24(row + i, l); }
        }
        for (; i < rb; i++) row[i] = (uint8_t)(row[i] + (((uint32_t)row[i - bpp] + prev[i]) >> 1));
        return 1;
    default:                                                   /* Paeth */
        if (rb < bpp) return 0;
        for (i = 0; i < bpp; i++) row[i] = (uint8_t)(row[i] + prev[i]);
        if (bpp == 4) {
            int a0 = row[0], a1 = row[1], a2 = row[2], a3 = row[3], c0 = prev[0], c1 = prev[1], c2 = prev[2], c3 = prev[3];
            for (; i + 4 <= rb; i += 4) {
                int b0 = prev[i], b1 = prev[i + 1], b2 = prev[i + 2], b3 = prev[i + 3];
                a0 = (row[i]     + paeth_pred(a0, b0, c0)) & 0xFF; row[i]     = (uint8_t)a0;
                a1 = (row[i + 1] + paeth_pred(a1, b1, c1)) & 0xFF; row[i + 1] = (uint8_t)a1;
                a2 = (row[i + 2] + paeth_pred(a2, b2, c2)) & 0xFF; row[i + 2] = (uint8_t)a2;
                a3 = (row[i + 3] + paeth_pred(a3, b3, c3)) & 0xFF; row[i + 3] = (uint8_t)a3;
                c0 = b0; c1 = b1; c2 = b2; c3 = b3;
            }
        } else if (bpp == 3) {
            int a0 = row[0], a1 = row[1], a2 = row[2], c0 = prev[0], c1 = prev[1], c2 = prev[2];
            for (; i + 3 <= rb; i += 3) {
                int b0 = prev[i], b1 = prev[i + 1], b2 = prev[i + 2];
                a0 = (row[i]     + paeth_pred(a0, b0, c0)) & 0xFF; row[i]     = (uint8_t)a0;
                a1 = (row[i + 1] + paeth_pred(a1, b1, c1)) & 0xFF; row[i + 1] = (uint8_t)a1;
                a2 = (row[i + 2] + paeth_pred(a2, b2, c2)) & 0xFF; row[i + 2] = (uint8_t)a2;
                c0 = b0; c1 = b1; c2 = b2;
            }
        }
        for (; i < rb; i++) row[i] = (uint8_t)(row[i] + paeth_pred(row[i - bpp], prev[i], prev[i - bpp]));
        return 1;
    }
}

static int native_unfilter(void) {
    return unfilter(MEM32(esp + 8), MEM32(esp + 12), MEM32(esp + 16), MEM32(esp + 20));
}

static void sub_10371A44_body(void);
void sub_10371A44(void) { TIME_BEGIN(F_FILTER); sub_10371A44_body(); TIME_END(); }
static void sub_10371A44_body(void) {
    int m = mode();
    if (m == 1) { sub_10371A44_lifted(); return; }
    FIX_LOCALS;
    uint32_t filt = MEM32(esp + 20);
    if (filt > 4) { sub_10371A44_lifted(); return; }          /* bad type: warning call */
    if (m == 2) {
        reg_stats(); c_calls[F_FILTER]++;
        uint32_t rb = u32(H(MEM32(esp + 8) + 4));
        reg_t R;
        if (!reg_open(&R, MEM32(esp + 12), rb)) { c_skip[F_FILTER]++; sub_10371A44_lifted(); return; }
        regs_t r0, r1, r2; rget(&r0);
        RECOMP_ENTER(0x10371A44u);
        int ok = native_unfilter();
        esp += 4; rget(&r1);
        reg_native_done(&R);
        rset(&r0);
        if (!ok) { c_skip[F_FILTER]++; free(R.s0); free(R.s1); sub_10371A44_lifted(); return; }
        sub_10371A44_lifted(); rget(&r2);
        int bad = reg_cmp(&R, "filter");
        if (r1.r_esp != r2.r_esp || r1.r_ebx != r2.r_ebx || r1.r_esi != r2.r_esi || r1.r_edi != r2.r_edi || r1.r_ebp != r2.r_ebp)
            { bad = 1; fprintf(stderr, "[vbase-check] filter: callee-saved regs/esp differ\n"); }
        if (r1.r_eax != r2.r_eax || r1.r_ecx != r2.r_ecx || r1.r_edx != r2.r_edx) c_scr[F_FILTER]++;
        c_bad[F_FILTER] += bad;
        return;
    }
    RECOMP_ENTER(0x10371A44u);
    if (!native_unfilter()) { sub_10371A44_lifted(); return; }
    RECOMP_FLAGS_OUT();
    esp += 4;                                   /* ret */
}

/* ---- 0x10321630: inflate_fast ------------------------------------------------- */
/* forward copy of exactly n bytes with LZ77 overlap semantics (what the original's byte loops do);
 * 8-byte chunks when the ranges do not overlap closer than 8 */
static inline void cpy(uint8_t *d, const uint8_t *s, uint32_t n) {
    if ((uintptr_t)(d - s) - 1u >= 7u)
        while (n >= 8) { uint64_t t; memcpy(&t, s, 8); memcpy(d, &t, 8); d += 8; s += 8; n -= 8; }
    while (n) { *d++ = *s++; n--; }
}
#define SH(n) ((n) & 31u)
static void inflate_fast(uint32_t strm, uint32_t start) {
    uint32_t state = MEM32(strm + 0x1C);
    uint8_t *in = H(MEM32(strm)) - 1;
    uint32_t avail_in = MEM32(strm + 4);
    const uint8_t *last = in + avail_in - 5;
    uint8_t *out0 = H(MEM32(strm + 0xC)) - 1, *out = out0;
    uint32_t avail_out = MEM32(strm + 0x10);
    const uint8_t *end = out + avail_out - 0x101;
    uint32_t have0 = start - avail_out;                /* out - beg = (out - out0) + have0 */
    uint32_t wsize = MEM32(state + 0x20), whave = MEM32(state + 0x24), write = MEM32(state + 0x28);
    uint32_t window = MEM32(state + 0x2C);
    uint32_t hold = MEM32(state + 0x30), bits = MEM32(state + 0x34);
    uint32_t lcode = MEM32(state + 0x44), dcode = MEM32(state + 0x48);
    uint32_t lmask = (1u << SH(MEM32(state + 0x4C))) - 1, dmask = (1u << SH(MEM32(state + 0x50))) - 1;
    uint32_t here, op, len, dist;

    do {
        if (bits < 15) {
            hold += (uint32_t)in[1] << SH(bits); in++; bits += 8;
            hold += (uint32_t)in[1] << SH(bits); in++; bits += 8;
        }
        here = u32(H(lcode + (hold & lmask) * 4));
        hold >>= SH(here >> 8 & 0xFF); bits -= here >> 8 & 0xFF;
        op = here & 0xFF;
        while (op != 0) {
            if (op & 0x10) goto dolen;
            if (op & 0x40) {
                if (op & 0x20) { MEM32(state) = 0xB; goto done; }
                MEM32(strm + 0x18) = 0x1038E0B0u; MEM32(state) = 0x1B; goto done;
            }
            here = u32(H(lcode + ((hold & ((1u << SH(op)) - 1)) + (here >> 16)) * 4));
            hold >>= SH(here >> 8 & 0xFF); bits -= here >> 8 & 0xFF;
            op = here & 0xFF;
        }
        *++out = (uint8_t)(here >> 16);                 /* literal */
        goto next;
    dolen:
        len = here >> 16;
        op &= 0xF;
        if (op) {
            if (bits < op) { hold += (uint32_t)in[1] << SH(bits); in++; bits += 8; }
            len += hold & ((1u << SH(op)) - 1);
            hold >>= SH(op); bits -= op;
        }
        if (bits < 15) {
            hold += (uint32_t)in[1] << SH(bits); in++; bits += 8;
            hold += (uint32_t)in[1] << SH(bits); in++; bits += 8;
        }
        here = u32(H(dcode + (hold & dmask) * 4));
        hold >>= SH(here >> 8 & 0xFF); bits -= here >> 8 & 0xFF;
        op = here & 0xFF;
        while (!(op & 0x10)) {
            if (op & 0x40) { MEM32(strm + 0x18) = 0x1038E098u; MEM32(state) = 0x1B; goto done; }
            here = u32(H(dcode + ((hold & ((1u << SH(op)) - 1)) + (here >> 16)) * 4));
            hold >>= SH(here >> 8 & 0xFF); bits -= here >> 8 & 0xFF;
            op = here & 0xFF;
        }
        dist = here >> 16;
        op &= 0xF;
        if (bits < op) {
            hold += (uint32_t)in[1] << SH(bits); in++; bits += 8;
            if (bits < op) { hold += (uint32_t)in[1] << SH(bits); in++; bits += 8; }
        }
        dist += hold & ((1u << SH(op)) - 1);
        hold >>= SH(op); bits -= op;
        {
            uint32_t have = (uint32_t)(out - out0) + have0;       /* out - beg */
            if (dist <= have) {
                c_inf[0]++; c_inf[5] += len < 3;
                if (len > 2) {                                    /* the original's 3-byte loop writes exactly len bytes */
                    cpy(out + 1, out + 1 - dist, len);
                    out += len;
                } else {
                    const uint8_t *from = out - dist;
                    do {
                        out[1] = from[1]; out[2] = from[2]; out[3] = from[3];
                        out += 3; from += 3; len -= 3;
                    } while (len > 2);
                    if (len) {
                        *++out = *++from;
                        if (len > 1) *++out = *++from;
                    }
                }
            } else {
                op = dist - have;
                if (op > whave) { c_inf[4]++; MEM32(strm + 0x18) = 0x1038E078u; MEM32(state) = 0x1B; goto done; }
                uint32_t fva = window - 1;                         /* from, as a guest address */
                int fromwin = 1;                                  /* 1: continue with `from`, 0: from = out - dist */
                c_inf[write == 0 ? 1 : write < op ? 2 : 3]++;
                if (write == 0) {
                    fva += wsize - op;
                    if (op < len) {
                        len -= op;
                        cpy(out + 1, H(fva + 1), op); out += op; fva += op;
                        fromwin = 0;
                    }
                } else if (write < op) {
                    fva += wsize + write - op;
                    op -= write;
                    if (op < len) {
                        len -= op;
                        cpy(out + 1, H(fva + 1), op); out += op; fva += op;
                        fva = window - 1;
                        if (write < len) {
                            op = write; len -= op;
                            cpy(out + 1, H(fva + 1), op); out += op; fva += op;
                            fromwin = 0;
                        }
                    }
                } else {
                    fva += write - op;
                    if (op < len) {
                        len -= op;
                        cpy(out + 1, H(fva + 1), op); out += op; fva += op;
                        fromwin = 0;
                    }
                }
                {
                    const uint8_t *f = fromwin ? H(fva) : out - dist;
                    if (len) { cpy(out + 1, f + 1, len); out += len; }
                }
            }
        }
    next:;
    } while (in < last && out < end);
done:
    len = bits >> 3;
    in -= len;
    bits -= len << 3;
    hold &= (1u << SH(bits)) - 1;
    {
        uint32_t inva = (uint32_t)(uintptr_t)(in - (uint8_t *)ADDR(0));
        uint32_t outva = (uint32_t)(uintptr_t)(out - (uint8_t *)ADDR(0));
        MEM32(strm) = inva + 1;
        MEM32(strm + 0xC) = outva + 1;
        MEM32(strm + 4) = (uint32_t)(last - in) + 5;
        MEM32(strm + 0x10) = (uint32_t)(end - out) + 0x101;
    }
    MEM32(state + 0x30) = hold;
    MEM32(state + 0x34) = bits;
}

static void sub_10321630_body(void);
void sub_10321630(void) { TIME_BEGIN(F_INFLATE); sub_10321630_body(); TIME_END(); }
static void sub_10321630_body(void) {
    int m = mode();
    if (m == 1) { sub_10321630_lifted(); return; }
    FIX_LOCALS;
    if (m == 2) {
        reg_stats(); c_calls[F_INFLATE]++;
        uint32_t strm = MEM32(esp + 4), state = MEM32(strm + 0x1C);
        uint32_t nout = MEM32(strm + 0x10), outva = MEM32(strm + 0xC);
        reg_t S, T, O;
        int ok = reg_open(&S, strm, 0x38);
        int ok2 = ok && reg_open(&T, state, 0x60);
        int ok3 = ok2 && reg_open(&O, outva, nout);
        if (!ok3) {
            if (ok) { free(S.s0); free(S.s1); }
            if (ok2) { free(T.s0); free(T.s1); }
            c_skip[F_INFLATE]++; sub_10321630_lifted(); return;
        }
        regs_t r0, r1, r2; rget(&r0);
        RECOMP_ENTER(0x10321630u);
        inflate_fast(strm, MEM32(esp + 8));
        esp += 4; rget(&r1);
        reg_native_done(&S); reg_native_done(&T); reg_native_done(&O);
        rset(&r0);
        sub_10321630_lifted(); rget(&r2);
        int bad = 0;
        bad |= reg_cmp(&S, "inflate strm"); bad |= reg_cmp(&T, "inflate state"); bad |= reg_cmp(&O, "inflate out");
        if (r1.r_esp != r2.r_esp || r1.r_ebx != r2.r_ebx || r1.r_esi != r2.r_esi || r1.r_edi != r2.r_edi || r1.r_ebp != r2.r_ebp)
            { bad = 1; fprintf(stderr, "[vbase-check] inflate: callee-saved regs/esp differ\n"); }
        if (r1.r_eax != r2.r_eax || r1.r_ecx != r2.r_ecx || r1.r_edx != r2.r_edx) c_scr[F_INFLATE]++;
        c_bad[F_INFLATE] += bad;
        return;
    }
    RECOMP_ENTER(0x10321630u);
    inflate_fast(MEM32(esp + 4), MEM32(esp + 8));
    RECOMP_FLAGS_OUT();
    esp += 4;                                   /* ret */
}

/* ---- self test: random inputs through native and lifted (EM4_VBASE_SELFTEST=1) ------------- */
void *hle_heap_alloc(uint32_t n, int zero);
void hle_heap_free(void *p);
static uint32_t rng_s = 0x12345u;
static uint32_t rnd(uint32_t n) { rng_s = rng_s * 1664525u + 1013904223u; return (rng_s >> 8) % n; }
static uint32_t galloc(uint32_t n) { void *p = hle_heap_alloc(n, 1); return (uint32_t)((uintptr_t)p - (uintptr_t)ADDR(0)); }
static void selftest(void) {
    regs_t r0; rget(&r0);
    unsigned long long n_scale[3] = {0}, bad_scale = 0, n_filt[5] = {0}, bad_filt = 0, n_ftol = 0, bad_ftol = 0;
    for (int it = 0; it < 6000; it++) {
        int32_t a = 1 + rnd(48), b = 1 + rnd(48), c = 1 + rnd(4), d = 1 + rnd(5);
        if (it % 5 == 0) b = a;
        else if (it % 5 == 1 && b >= a) { b = 1 + rnd(a < 2 ? 1 : a - 1); if (b >= a) b = a == 1 ? 1 : a - 1; }
        n_scale[a == b ? 0 : a > b ? 1 : 2]++;
        uint32_t ss = (uint32_t)(b * c * d), ds = (uint32_t)(a * c * d);
        uint32_t sv = galloc(ss + 64), d1 = galloc(ds + 64), d2 = galloc(ds + 64);
        for (uint32_t i = 0; i < ss; i++) H(sv)[i] = (uint8_t)rnd(256);
        if (it % 7 == 0) for (uint32_t i = 0; i < ss; i++) H(sv)[i] = (uint8_t)(rnd(2) ? 255 : 0);
        memset(H(d1), 0xAA, ds + 64); memset(H(d2), 0xAA, ds + 64);
        scale(d1, sv, a, b, c, d);
        uint32_t sp = r0.r_esp - 0x80;
        MEM32(sp) = 0; MEM32(sp + 4) = d2; MEM32(sp + 8) = sv; MEM32(sp + 12) = (uint32_t)a; MEM32(sp + 16) = (uint32_t)b;
        MEM32(sp + 20) = (uint32_t)c; MEM32(sp + 24) = (uint32_t)d;
        esp = sp; sub_103105C0_lifted(); rset(&r0);
        if (memcmp(H(d1), H(d2), ds + 64)) { bad_scale++; if (bad_scale < 5) fprintf(stderr, "[vbase-selftest] scale a=%d b=%d c=%d d=%d differs\n", a, b, c, d); }
        hle_heap_free(H(sv)); hle_heap_free(H(d1)); hle_heap_free(H(d2));
    }
    for (int it = 0; it < 40000; it++) {
        uint32_t depths[] = { 1, 2, 4, 8, 16, 24, 32, 48, 64 };
        uint32_t depth = depths[rnd(9)], bpp = (depth + 7) >> 3, rb = rnd(70) + (it % 4 ? bpp : 0), f = 1 + rnd(4);
        uint32_t ri = galloc(0x20), r1 = galloc(rb + 64), r2 = galloc(rb + 64), pv = galloc(rb + 64);
        MEM32(ri + 4) = rb; H(ri)[0xB] = (uint8_t)depth;
        for (uint32_t i = 0; i < rb + 64; i++) { H(r1)[i] = H(r2)[i] = (uint8_t)rnd(256); H(pv)[i] = (uint8_t)rnd(256); }
        if (!unfilter(ri, r1, pv, f)) { hle_heap_free(H(ri)); hle_heap_free(H(r1)); hle_heap_free(H(r2)); hle_heap_free(H(pv)); continue; }
        n_filt[f]++;
        uint32_t sp = r0.r_esp - 0x80;
        MEM32(sp) = 0; MEM32(sp + 4) = 0; MEM32(sp + 8) = ri; MEM32(sp + 12) = r2; MEM32(sp + 16) = pv; MEM32(sp + 20) = f;
        esp = sp; sub_10371A44_lifted(); rset(&r0);
        if (memcmp(H(r1), H(r2), rb + 64)) { bad_filt++; if (bad_filt < 5) fprintf(stderr, "[vbase-selftest] filter %u depth %u rb %u differs\n", f, depth, rb); }
        hle_heap_free(H(ri)); hle_heap_free(H(r1)); hle_heap_free(H(r2)); hle_heap_free(H(pv));
    }
    /* ftol: random doubles incl. integral, halves, tiny, huge, negative, NaN/inf */
    for (int it = 0; it < 400000; it++) {
        double x; uint32_t k = rnd(10);
        if (k == 0) x = (double)(int32_t)rnd(2000000) - 1000000.0;
        else if (k == 1) x = ((double)(int32_t)rnd(2000000) - 1000000.0) + 0.5;
        else if (k == 2) x = ((double)(int32_t)rnd(2000) - 1000.0) / 1024.0;
        else if (k == 3) x = ((double)rnd(1000000)) * 1e-9 * (rnd(2) ? 1 : -1);
        else if (k == 4) x = ((double)rnd(1u << 30) * 4.0 + rnd(4)) * (rnd(2) ? 1 : -1) * 3.0;
        else if (k == 5) x = ((double)rnd(1u << 30)) * 1e12 * (rnd(2) ? 1 : -1);
        else if (k == 6) { static const double sp_[] = { NAN, INFINITY, -INFINITY, 0.0, -0.0, 1e-50, -1e-50, 0.49999999999999994, 0.5, -0.5, 255.99999999999997, 2147483647.5, -2147483648.5, 9.3e18, -9.3e18 }; x = sp_[rnd(15)]; }
        else x = ((double)(int32_t)rnd(2000000) - 1000000.0) / 7.0;
        regs_t r1, r2;
        eax = 0x11111111; ecx = 0x22222222; edx = 0x33333333;
        fp_push_impl(g_st, &g_fp_top, x); g_st_i64[0] = 0;
        uint32_t a, dd; ecx = 0x22222222; ftol_exact(x, &a, &dd, &ecx); eax = a; edx = dd; rget(&r1);
        rset(&r0); eax = 0x11111111; ecx = 0x22222222; edx = 0x33333333;
        esp = r0.r_esp - 0x80; MEM32(esp) = 0; sub_10385894_lifted(); rget(&r2);
        n_ftol++;
        if (r1.r_eax != r2.r_eax || r1.r_edx != r2.r_edx || r1.r_ecx != r2.r_ecx) { bad_ftol++; if (bad_ftol < 8) fprintf(stderr, "[vbase-selftest] ftol(%.17g) native %08x:%08x ecx %08x lifted %08x:%08x ecx %08x\n", x, r1.r_edx, r1.r_eax, r1.r_ecx, r2.r_edx, r2.r_eax, r2.r_ecx); }
        rset(&r0);
    }
    fprintf(stderr, "[vbase-selftest] scale: copy %llu, a>b %llu, a<b %llu, %llu bad; filter: sub %llu up %llu avg %llu paeth %llu, %llu bad; ftol %llu, %llu bad\n",
            n_scale[0], n_scale[1], n_scale[2], bad_scale, n_filt[1], n_filt[2], n_filt[3], n_filt[4], bad_filt, n_ftol, bad_ftol);
    rset(&r0);
}
static void selftest_once(void) {
    static int done;
    if (done) return; done = 1;
    const char *e = getenv("EM4_VBASE_SELFTEST");
    if (e && *e && *e != '0') selftest();
}
