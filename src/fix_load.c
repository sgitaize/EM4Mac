/*
 * fix_load.c - native replacements for the hot spots while BFEMP builds a map
 * (macOS sample of the main thread, t = 75..100 s of tests/bfemp_endless.txt).
 * Compiled like generated code (see tools/apply_overrides.py); every function
 * keeps the original's calling convention, registers it must preserve and
 * results. Indirect calls (vtables, callbacks) stay guest calls (RECOMP_ICALL),
 * except where the target is a known pure function (then it is inlined).
 *
 *   Em4.exe
 *   0x8FF1C0  CINT-style "find member by name": two arrays of members, each
 *             asked "name matches?" through a vtable (0x72FC60 -> 0x72FFC0
 *             -> _stricmp). 21 % of the phase with the callees. Native loop,
 *             the String vtable chain inlined when it is the known one.
 *   0x72FC60 / 0x72FFC0  String::equals(String&) / equals(const char*)
 *   0x6DDA90  (+0x6D33F0, 0x6C1570) path graph: merges points closer than an
 *             epsilon; O(n^2) loop asking a std::set<int> "is j taken" for
 *             every pair. The set only grows during the call, so a bitmap
 *             shadows it (set address = the frame's local at ((esp-4)&~7)-0x3C);
 *             "absent" answers come from the bitmap, everything else from the
 *             tree. 0x6D33F0 is the set<int>::find itself, native too.
 *   0x916310  triangle corner accessor (tri, idx) -> vertex pointer
 *   0x8F5B60  the three corners of a triangle (callback of the tree builder)
 *   0x980C90  centroid coordinate of a triangle (x87 result in st0)
 *   0x980A70  bounding box of a triangle list (calls 0x980DF0)
 *   0x916470  lexicographic compare of two float3
 *   vision71.dll
 *   0x100EE3A0 texture lookup by (file)name in the resource manager
 *
 * EM4_LIFTED_LOAD=1  everything as lifted (or a list of VAs: 8FF1C0,980A70)
 * EM4_LOAD_CHECK=1   run replacement and original, count differences (stats at
 *                    exit; also a list of VAs). All of these are pure except
 *                    the box store of 0x980A70 (idempotent) and the callbacks.
 */
#define RECOMP_GENERATED_CODE
#include "recomp_types.h"
#include <math.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <strings.h>

#pragma clang fp contract(off)

void sub_00916310_lifted(void);
void sub_00916470_lifted(void);
void sub_008F5B60_lifted(void);
void sub_00980C90_lifted(void);
void sub_00980A70_lifted(void);
void sub_008FF1C0_lifted(void);
void sub_0072FC60_lifted(void);
void sub_0072FFC0_lifted(void);
void sub_100EE3A0_lifted(void);
void sub_006D33F0_lifted(void);
void sub_006C1570_lifted(void);
void sub_006DDA90_lifted(void);
void sub_00980DF0(void);

#define FIX_LOCALS uint32_t _cf = 0, _flag_a = 0, _flag_b = 0, _flag_k = FK_NONE; (void)_cf

enum { F_916310, F_916470, F_8F5B60, F_980C90, F_980A70, F_8FF1C0, F_72FC60, F_72FFC0,
       F_100EE3A0, F_6D33F0, F_6DDA90, NF };
static const uint32_t FVA[NF] = { 0x916310, 0x916470, 0x8F5B60, 0x980C90, 0x980A70, 0x8FF1C0,
                                  0x72FC60, 0x72FFC0, 0x100EE3A0, 0x6D33F0, 0x6DDA90 };
static signed char g_mode[NF];                      /* 0 native, 1 lifted, 2 check */
static int g_inited, g_any_check;
static unsigned long long g_calls[NF], g_bad[NF], g_skipped[NF];
static unsigned long long g_sh_hits, g_sh_finds, g_sh_inserts;

static int sel(const char *e, uint32_t va) {
    char tok[16];
    if (!e || !*e || !strcmp(e, "0")) return 0;
    if (!strcmp(e, "1")) return 1;
    snprintf(tok, sizeof tok, "%X", va);
    return strcasestr(e, tok) != NULL;
}
static void stats(void) {
    for (int i = 0; i < NF; i++)
        if (g_mode[i] == 2)
            fprintf(stderr, "[load-check] 0x%X: %llu checked, %llu differences, %llu not checked (callbacks)\n",
                    FVA[i], g_calls[i], g_bad[i], g_skipped[i]);
    fprintf(stderr, "[load-check] 0x6DDA90 shadow: %llu finds (%llu answered from the bitmap), %llu inserts\n",
            g_sh_finds, g_sh_hits, g_sh_inserts);
}
static void init_modes(void) {
    const char *l = getenv("EM4_LIFTED_LOAD"), *c = getenv("EM4_LOAD_CHECK");
    for (int i = 0; i < NF; i++) {
        g_mode[i] = sel(l, FVA[i]) ? 1 : sel(c, FVA[i]) ? 2 : 0;
        if (g_mode[i] == 2) g_any_check = 1;
    }
    g_inited = 1;
    if (g_any_check || getenv("EM4_LOAD_STATS")) atexit(stats);
}
#define MODE(i) (__builtin_expect(g_inited, 1) ? (int)g_mode[i] : (init_modes(), (int)g_mode[i]))

static inline float F(uint32_t va) { union { uint32_t u; float f; } c; c.u = MEM32(va); return c.f; }
static inline int lc(int c) { return c >= 'A' && c <= 'Z' ? c + 32 : c; }
/* _stricmp(a, b) == 0 (the same fold as em4_fastcrt.c) */
static inline int ieq(const uint8_t *a, const uint8_t *b) {
    while (lc(*a) == lc(*b)) { if (!*a) return 1; a++, b++; }
    return 0;
}
#define HP(va) ((const uint8_t *)(uintptr_t)ADDR(va))

/* ---------------------------------------------------------------- 0x916310 */
/* thiscall (tri, idx) ret 8: corner idx of triangle tri. this+0x888 = optional
 * callback cb(user=[+0x890], tri, buf=this+0x828) (cdecl) that fills a buffer
 * of 3 vertices (12 bytes each); else the index table [+0x800] (3 per
 * triangle), looked up in the vertex array [+0x814] (12-byte vertices) unless
 * [+0x8BC] says the table holds pointers already. */
static inline uint32_t elem_plain(uint32_t self, uint32_t tri, uint32_t idx) {
    uint32_t i3 = MEM32(MEM32(self + 0x800) + (idx + tri * 2 + tri) * 4);
    if (MEM8(self + 0x8BC) == 0) return MEM32(self + 0x814) + i3 * 12;
    return i3;
}
static uint32_t elem_cb(uint32_t self, uint32_t tri, uint32_t idx, uint32_t cb) {
    FIX_LOCALS;
    PUSH32(esp, self + 0x828);
    PUSH32(esp, tri);
    PUSH32(esp, MEM32(self + 0x890));
    RECOMP_ICALL(cb);
    esp += 12;
    return self + (idx * 3 + 0x20A) * 4;
}
static inline uint32_t elem(uint32_t self, uint32_t tri, uint32_t idx) {
    uint32_t cb = MEM32(self + 0x888);
    return cb ? elem_cb(self, tri, idx, cb) : elem_plain(self, tri, idx);
}

void sub_00916310(void) {
    int m = MODE(F_916310);
    if (m == 1) { sub_00916310_lifted(); return; }
    uint32_t self = ecx, tri = MEM32(esp + 4), idx = MEM32(esp + 8);
    if (m == 2) {
        if (MEM32(self + 0x888)) { g_skipped[F_916310]++; sub_00916310_lifted(); return; }
        uint32_t r = elem_plain(self, tri, idx);
        sub_00916310_lifted();
        g_calls[F_916310]++;
        if (eax != r) g_bad[F_916310]++;
        return;
    }
    uint32_t cb = MEM32(self + 0x888);
    if (cb) {
        FIX_LOCALS;
        RECOMP_ENTER(0x00916310u);
        eax = elem_cb(self, tri, idx, cb);
        RECOMP_FLAGS_OUT();
    } else eax = elem_plain(self, tri, idx);
    esp += 12;                                        /* ret 8 */
}

/* ---------------------------------------------------------------- 0x8F5B60 */
/* cdecl (tri, uint32 out[3], mesh): out[i] = 0x916310(mesh, tri, i) */
void sub_008F5B60(void) {
    int m = MODE(F_8F5B60);
    if (m == 1) { sub_008F5B60_lifted(); return; }
    uint32_t tri = MEM32(esp + 4), out = MEM32(esp + 8), mesh = MEM32(esp + 12), r = 0;
    if (m == 2) {
        if (MEM32(mesh + 0x888)) { g_skipped[F_8F5B60]++; sub_008F5B60_lifted(); return; }
        uint32_t n[3];
        for (int i = 0; i < 3; i++) n[i] = elem_plain(mesh, tri, i);
        sub_008F5B60_lifted();
        g_calls[F_8F5B60]++;
        for (int i = 0; i < 3; i++) if (MEM32(out + 4 * i) != n[i]) { g_bad[F_8F5B60]++; break; }
        return;
    }
    FIX_LOCALS;
    uint32_t cb = MEM32(mesh + 0x888);
    if (cb) RECOMP_ENTER(0x008F5B60u);
    for (uint32_t i = 0; i < 3; i++) {
        r = cb ? elem_cb(mesh, tri, i, cb) : elem_plain(mesh, tri, i);
        MEM32(out + 4 * i) = r;
    }
    if (cb) RECOMP_FLAGS_OUT();
    eax = r;
    esp += 4;                                         /* ret */
}

/* ---------------------------------------------------------------- 0x980C90 */
/* thiscall (tri, axis) ret 8, result in st0: (c2 + c1 + c0) * k for the three
 * corner pointers c0..c2 of triangle tri, read at float index axis. The
 * corners come from the callback [[this+0x1C]+0xC](tri, &out3, [[this+0x1C]+8]);
 * when that is 0x8F5B60 (and it is not replaced by a list entry) it is inlined. */
static inline int tri_inline_ok(uint32_t cb, uint32_t ctx) {
    return cb == 0x8F5B60u && g_mode[F_8F5B60] != 1 && g_inited && !MEM32(ctx + 0x888);
}
/* fills v[3]; may run the guest callback (esp is restored) */
static void tri_corners(uint32_t cb, uint32_t ctx, uint32_t tri, uint32_t *v) {
    if (tri_inline_ok(cb, ctx)) {
        for (uint32_t i = 0; i < 3; i++) v[i] = elem_plain(ctx, tri, i);
        return;
    }
    FIX_LOCALS;
    uint32_t sp = esp, buf;
    esp -= 16;                                        /* below: the callback's frame */
    buf = esp + 4;
    MEM32(buf) = MEM32(buf + 4) = MEM32(buf + 8) = 0;
    PUSH32(esp, ctx);
    PUSH32(esp, buf);
    PUSH32(esp, tri);
    RECOMP_ICALL(cb);
    esp = sp;
    v[0] = MEM32(buf); v[1] = MEM32(buf + 4); v[2] = MEM32(buf + 8);
}

static double centroid(uint32_t self, uint32_t tri, uint32_t axis, int *pure) {
    uint32_t obj = MEM32(self + 0x1C), cb = MEM32(obj + 0xC), ctx = MEM32(obj + 8), v[3];
    if (pure) *pure = tri_inline_ok(cb, ctx);
    tri_corners(cb, ctx, tri, v);
    double s = (double)F(v[2] + axis * 4);
    s += (double)F(v[1] + axis * 4);
    s += (double)F(v[0] + axis * 4);
    s *= (double)F(0x9D36C0);
    return s;
}

void sub_00980C90(void) {
    int m = MODE(F_980C90);
    if (m == 1) { sub_00980C90_lifted(); return; }
    FIX_LOCALS;
    uint32_t self = ecx, tri = MEM32(esp + 4), axis = MEM32(esp + 8);
    if (m == 2) {
        uint32_t obj = MEM32(self + 0x1C);
        if (!tri_inline_ok(MEM32(obj + 0xC), MEM32(obj + 8))) { g_skipped[F_980C90]++; sub_00980C90_lifted(); return; }
        double d = centroid(self, tri, axis, NULL);
        sub_00980C90_lifted();
        g_calls[F_980C90]++;
        if (memcmp(&d, &_st[0], 8) != 0) g_bad[F_980C90]++;
        return;
    }
    RECOMP_ENTER(0x00980C90u);
    double d = centroid(self, tri, axis, NULL);
    RECOMP_FLAGS_OUT();
    fp_push(d);
    esp += 12;                                        /* ret 8 */
}

/* ---------------------------------------------------------------- 0x980A70 */
/* thiscall (uint32 *list, count, float6 *box) ret 12: bounding box of the
 * triangles list[0..count) (corner pointers as above), then 0x980DF0(box,
 * &min, &max) stores centre/extent into *box. AL = 0 for an empty list.
 * "v <= min" in the original is "!(min < v)" on the x87 flags (NaN too). */
static uint32_t box_run(uint32_t self, uint32_t list, uint32_t count, uint32_t box) {
    FIX_LOCALS;
    uint32_t obj = MEM32(self + 0x1C), cb = MEM32(obj + 0xC), ctx = MEM32(obj + 8);
    uint32_t sp = esp;
    float mn[3] = { 3.4028235e+38f, 3.4028235e+38f, 3.4028235e+38f };
    float mx[3] = { -3.4028235e+38f, -3.4028235e+38f, -3.4028235e+38f };
    if (!list || !count) return 0;
    for (uint32_t k = 0; k < count; k++, list += 4) {
        uint32_t v[3];
        tri_corners(cb, ctx, MEM32(list), v);
        for (int i = 0; i < 3; i++)
            for (int c = 0; c < 3; c++) { float x = F(v[i] + 4 * c); if (!(mn[c] < x)) mn[c] = x; }
        for (int i = 0; i < 3; i++)
            for (int c = 0; c < 3; c++) { float x = F(v[i] + 4 * c); if (!(mx[c] > x)) mx[c] = x; }
    }
    esp = sp - 0x40;                                  /* min/max live on the guest stack, 980DF0 reads them */
    uint32_t pmn = esp + 0x10, pmx = esp + 0x20;
    memcpy((void *)(uintptr_t)ADDR(pmn), mn, 12);
    memcpy((void *)(uintptr_t)ADDR(pmx), mx, 12);
    PUSH32(esp, pmx);
    PUSH32(esp, pmn);
    ecx = box;
    RECOMP_CALL(sub_00980DF0);                        /* thiscall, ret 8 */
    esp = sp;
    return 1;
}

void sub_00980A70(void) {
    int m = MODE(F_980A70);
    if (m == 1) { sub_00980A70_lifted(); return; }
    FIX_LOCALS;
    uint32_t self = ecx, list = MEM32(esp + 4), count = MEM32(esp + 8), box = MEM32(esp + 12), sp = esp;
    if (m == 2) {
        uint32_t obj = MEM32(self + 0x1C);
        if (!tri_inline_ok(MEM32(obj + 0xC), MEM32(obj + 8))) { g_skipped[F_980A70]++; sub_00980A70_lifted(); return; }
        uint32_t r = box_run(self, list, count, box), b[6];
        for (int i = 0; i < 6; i++) b[i] = MEM32(box + 4 * i);
        esp = sp; ecx = self;
        sub_00980A70_lifted();
        g_calls[F_980A70]++;
        int bad = (eax & 0xFF) != r;
        for (int i = 0; i < 6; i++) if (MEM32(box + 4 * i) != b[i]) bad = 1;
        g_bad[F_980A70] += bad;
        return;
    }
    RECOMP_ENTER(0x00980A70u);
    uint32_t r = box_run(self, list, count, box);
    eax = r;
    RECOMP_FLAGS_OUT();
    esp = sp + 16;                                    /* ret 0xC */
}

/* ---------------------------------------------------------------- 0x916470 */
/* cdecl (float3 *a, float3 *b): -1 / 0 / 1, lexicographic; NaN components
 * compare as equal (the x87 code only looks at ordered "<" and ">") */
void sub_00916470(void) {
    int m = MODE(F_916470);
    if (m == 1) { sub_00916470_lifted(); return; }
    uint32_t a = MEM32(esp + 4), b = MEM32(esp + 8);
    int32_t r = 0;
    for (uint32_t k = 0; k < 12; k += 4) {
        float x = F(a + k), y = F(b + k);
        if (x < y) { r = -1; break; }
        if (x > y) { r = 1; break; }
    }
    if (m == 2) {
        sub_00916470_lifted();
        g_calls[F_916470]++;
        if (eax != (uint32_t)r) g_bad[F_916470]++;
        return;
    }
    eax = (uint32_t)r;
    esp += 4;                                         /* ret */
}

/* ------------------------------------------------- 0x72FFC0 / 0x72FC60 */
/* String (vtable 0xA02A60): +4 char *buf. 0x72FFC0 thiscall (const char *s)
 * ret 4: _stricmp(s, buf) == 0. 0x72FC60 thiscall (String *o) ret 4:
 * this->vt[0x60](o->vt[0x94]()) = equals(o's text); 0x8FE580 is the getter. */
void sub_0072FFC0(void) {
    int m = MODE(F_72FFC0);
    uint32_t self = ecx, s = MEM32(esp + 4), buf = MEM32(self + 4);
    if (m == 1 || !s || !buf) { sub_0072FFC0_lifted(); return; }
    uint32_t r = ieq(HP(s), HP(buf)) ? 1 : 0;
    if (m == 2) {
        sub_0072FFC0_lifted();
        g_calls[F_72FFC0]++;
        if (eax != r) g_bad[F_72FFC0]++;
        return;
    }
    eax = r;
    esp += 8;                                         /* ret 4 */
}

/* this->vt[0x60](other->vt[0x94]()), the two known methods inlined */
static uint32_t str_equals_other(uint32_t self, uint32_t other) {
    uint32_t vt = MEM32(self), ovt = MEM32(other);
    uint32_t get = MEM32(ovt + 0x94), eq = MEM32(vt + 0x60);
    if (get == 0x8FE580u && eq == 0x72FFC0u && g_mode[F_72FFC0] != 1) {
        uint32_t s = MEM32(other + 4), buf = MEM32(self + 4);
        if (s && buf) return ieq(HP(s), HP(buf)) ? 1 : 0;
    }
    FIX_LOCALS;
    ecx = other;
    RECOMP_ICALL(get);
    PUSH32(esp, eax);
    ecx = self;
    RECOMP_ICALL(eq);
    return eax;
}

void sub_0072FC60(void) {
    int m = MODE(F_72FC60);
    if (m == 1) { sub_0072FC60_lifted(); return; }
    FIX_LOCALS;
    uint32_t self = ecx, other = MEM32(esp + 4), sp = esp;
    if (m == 2) {
        uint32_t vt = MEM32(self), ovt = MEM32(other);
        if (!(MEM32(ovt + 0x94) == 0x8FE580u && MEM32(vt + 0x60) == 0x72FFC0u)) { g_skipped[F_72FC60]++; sub_0072FC60_lifted(); return; }
        uint32_t r = str_equals_other(self, other);
        esp = sp; ecx = self;
        sub_0072FC60_lifted();
        g_calls[F_72FC60]++;
        if (eax != r) g_bad[F_72FC60]++;
        return;
    }
    RECOMP_ENTER(0x0072FC60u);
    eax = str_equals_other(self, other);
    RECOMP_FLAGS_OUT();
    esp = sp + 8;                                     /* ret 4 */
}

/* ---------------------------------------------------------------- 0x8FF1C0 */
/* thiscall (String *name) ret 4: first member whose object (member+8, then the
 * embedded matcher at +0x878) answers vt[0x5c](name) true; two arrays:
 * { this+0x0 data, +0x4 count } is searched after { +0xC data, +0x10 count }.
 * Returns the member's [+8] or 0. */
static uint32_t member_find(uint32_t self, uint32_t name) {
    static const uint32_t arr[2] = { 0xC, 0x0 }, cnt[2] = { 0x10, 0x4 };
    for (int a = 0; a < 2; a++) {
        for (int32_t i = 0; i < (int32_t)MEM32(self + cnt[a]); i++) {
            uint32_t x = MEM32(MEM32(self + arr[a]) + (uint32_t)i * 4);
            uint32_t mem = MEM32(x + 8);
            if (!mem) continue;
            uint32_t obj = mem + 0x878, f = MEM32(MEM32(obj) + 0x5C);
            int hit;
            if (f == 0x72FC60u && g_mode[F_72FC60] == 0) hit = str_equals_other(obj, name) & 0xFF;
            else {
                FIX_LOCALS;
                ecx = obj;
                PUSH32(esp, name);
                RECOMP_ICALL(f);
                hit = eax & 0xFF;
            }
            if (hit) return mem;
        }
    }
    return 0;
}

void sub_008FF1C0(void) {
    int m = MODE(F_8FF1C0);
    if (m == 1) { sub_008FF1C0_lifted(); return; }
    FIX_LOCALS;
    uint32_t self = ecx, name = MEM32(esp + 4), sp = esp;
    if (m == 2) {
        uint32_t r = member_find(self, name);
        esp = sp; ecx = self;
        sub_008FF1C0_lifted();
        g_calls[F_8FF1C0]++;
        if (eax != r) g_bad[F_8FF1C0]++;
        return;
    }
    RECOMP_ENTER(0x008FF1C0u);
    eax = member_find(self, name);
    RECOMP_FLAGS_OUT();
    esp = sp + 8;                                     /* ret 4 */
}

/* -------------------------------------------------------------- 0x100EE3A0 */
/* vision71, thiscall (name, a2, a3, a4, float a5, char byfile) ret 0x18:
 * VResourceManager::FindTexture. Resource i = list(+0xC, data at +0x14)[i],
 * count +0x18. A resource counts when used ([+0x35]&1), pathname [+0xC] set,
 * [+0x2C]==a3, [+0x40]==a4, (a4==0 || |a5-[+0x44]| < [0x100FAE74]),
 * [+0x30]==a2, and the names match (_stricmp): name against the pathname, or
 * (byfile) VFileHelper::GetFilename(name) [IAT 0x100F965C] against the part of
 * the pathname behind its last '\'. All accessors are plain field reads. */
static uint32_t find_texture(uint32_t mgr, uint32_t name, uint32_t a2, uint32_t a3, uint32_t a4,
                             float a5, int byfile, int *fallback) {
    FIX_LOCALS;
    uint32_t keyva = name;
    *fallback = 0;
    if (byfile) {
        PUSH32(esp, name);
        RECOMP_ICALL(MEM32(0x100F965C));
        esp += 4;
        keyva = eax;
    }
    if (!keyva) { *fallback = 1; return 0; }          /* the original would crash in _stricmp */
    const uint8_t *key = HP(keyva);
    int32_t cnt = (int32_t)MEM32(mgr + 0x18);
    uint32_t data = MEM32(mgr + 0x14);
    double eps = (double)F(0x100FAE74);
    for (int32_t i = 0; i < cnt; i++) {
        uint32_t r = MEM32(data + (uint32_t)i * 4);
        if (!r || !(MEM8(r + 0x35) & 1)) continue;
        uint32_t path = MEM32(r + 0xC);
        if (!path || MEM32(r + 0x2C) != a3 || MEM32(r + 0x40) != a4) continue;
        if (a4 && !(fabs((double)a5 - (double)F(r + 0x44)) < eps)) continue;
        if (MEM32(r + 0x30) != a2) continue;
        const uint8_t *s = HP(path);
        if (byfile) { const uint8_t *p = (const uint8_t *)strrchr((const char *)s, '\\'); if (p) s = p + 1; }
        if (ieq(key, s)) return r;
    }
    return 0;
}

void sub_100EE3A0(void) {
    int m = MODE(F_100EE3A0);
    if (m == 1) { sub_100EE3A0_lifted(); return; }
    FIX_LOCALS;
    uint32_t mgr = ecx, sp = esp, name = MEM32(esp + 4), a2 = MEM32(esp + 8), a3 = MEM32(esp + 12),
             a4 = MEM32(esp + 16), byfile = MEM8(esp + 24) != 0;
    float a5 = F(esp + 20);
    int fb;
    RECOMP_ENTER(0x100EE3A0u);
    uint32_t r = find_texture(mgr, name, a2, a3, a4, a5, byfile, &fb);
    esp = sp; ecx = mgr;
    if (fb) { sub_100EE3A0_lifted(); return; }
    if (m == 2) {
        sub_100EE3A0_lifted();
        g_calls[F_100EE3A0]++;
        if (eax != r) g_bad[F_100EE3A0]++;
        return;
    }
    eax = r;
    RECOMP_FLAGS_OUT();
    esp = sp + 28;                                    /* ret 0x18 */
}

/* ------------------------------------------- 0x6DDA90 / 0x6D33F0 / 0x6C1570 */
/* 0x6DDA90 (fastcall this): merges coincident path-graph points. Its local
 * std::set<int> (at ((esp-4)&~7)-0x3C) only gets keys via 0x6C1570 (insert, thiscall
 * (out, const int *key) ret 8), and is asked 0x6D33F0 (find, thiscall (out,
 * const int *key) ret 8; *out = node or the header [set+4]) ~n^2 times, almost
 * always "absent". While 0x6DDA90 runs, a bitmap over [0, 2*count) mirrors the
 * set; a find of an absent key in range answers "end" at once. Anything else
 * (present, out of range, another set) goes the normal way. */
static struct { uint32_t set; int32_t nbits; uint8_t *bits; int busy; } g_sh;

void sub_006DDA90(void) {
    int m = MODE(F_6DDA90);
    if (m == 1 || g_sh.busy) { sub_006DDA90_lifted(); return; }
    uint32_t n2 = MEM32(ecx + 0x1C) * 2u;
    if (n2 > (1u << 24)) { sub_006DDA90_lifted(); return; }
    g_sh.nbits = (int32_t)n2;
    g_sh.bits = calloc(n2 / 8 + 1, 1);
    g_sh.set = ((esp - 4) & ~7u) - 0x3C;           /* the lift: push ebp; and esp,-8; ... lea [esp+0x34] */
    g_sh.busy = 1;
    sub_006DDA90_lifted();
    g_sh.busy = 0;
    g_sh.set = 0;
    free(g_sh.bits);
    g_sh.bits = NULL;
}

void sub_006C1570(void) {
    if (g_sh.set && ecx == g_sh.set) {
        int32_t key = (int32_t)MEM32(MEM32(esp + 8));
        g_sh_inserts++;
        if (key >= 0 && key < g_sh.nbits) g_sh.bits[key >> 3] |= (uint8_t)(1u << (key & 7));
        else g_sh.set = 0;                            /* unexpected key: stop shadowing */
    }
    sub_006C1570_lifted();
}

static uint32_t rb_find(uint32_t set, int32_t key) {
    uint32_t hdr = MEM32(set + 4), cand = hdr, n = MEM32(hdr + 4);
    while (!MEM8(n + 0x11)) {
        if ((int32_t)MEM32(n + 0xC) >= key) { cand = n; n = MEM32(n); }
        else n = MEM32(n + 8);
    }
    if (cand == hdr || key < (int32_t)MEM32(cand + 0xC)) return hdr;
    return cand;
}

void sub_006D33F0(void) {
    int m = MODE(F_6D33F0);
    if (m == 1) { sub_006D33F0_lifted(); return; }
    uint32_t set = ecx, out = MEM32(esp + 4);
    int32_t key = (int32_t)MEM32(MEM32(esp + 8));
    uint32_t r;
    g_sh_finds++;
    if (g_sh.set && set == g_sh.set && key >= 0 && key < g_sh.nbits &&
        !((g_sh.bits[key >> 3] >> (key & 7)) & 1)) {
        r = MEM32(set + 4);                           /* absent: end() */
        g_sh_hits++;
    } else r = rb_find(set, key);
    if (m == 2) {
        sub_006D33F0_lifted();
        g_calls[F_6D33F0]++;
        if (MEM32(out) != r || eax != out || edx != r) g_bad[F_6D33F0]++;
        return;
    }
    MEM32(out) = r;
    eax = out;
    edx = r;
    esp += 12;                                        /* ret 8 */
}
