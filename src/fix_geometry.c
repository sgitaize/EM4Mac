/*
 * fix_geometry.c - Em4's 2D segment tests, native. BFEMP's game start spends
 * over half of a phase in them (a polygon edge loop calling a segment-segment
 * intersection for every edge, x87 in the lift). Same double arithmetic and
 * order as the original, so the same answers. EM4_LIFTED_GEOM=1: the lift.
 * 0x73D670 (line-line intersection) is the inner step of 0x5306B0, which BFEMP's scripts
 * run against every object of the map: a large share of the slow frames with many units.
 */
#define RECOMP_GENERATED_CODE
#include "recomp_types.h"
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

/* no fused multiply-add: the x87 code (and the lift) rounds after every operation */
#pragma clang fp contract(off)

void sub_0073D590_lifted(void);
void sub_0073D670_lifted(void);
void sub_006DB4B0_lifted(void);

static int lifted(void) {
    static int v = -1;
    if (v < 0) { const char *e = getenv("EM4_LIFTED_GEOM"); v = e && *e && *e != '0'; }
    return v;
}

static double rdd(uint32_t va) { double d; memcpy(&d, (const void *)ADDR(va), 8); return d; }
static float  rdf(uint32_t va) { float f;  memcpy(&f, (const void *)ADDR(va), 4); return f; }
static void   wrd(uint32_t va, double d) { memcpy((void *)ADDR(va), &d, 8); }

/* 0x73D590: does segment (x1,y1)-(x2,y2) cross (x3,y3)-(x4,y4)? If so, t along
 * the first and the crossing point. Decompiled:
 *   d3 = (y2-y4)(x1-x4) - (y1-y4)(x2-x4);  d2 = (y2-y3)(x1-x3) - (y1-y3)(x2-x3)
 *   if d2*d3 < 0: d1 = (y4-y1)(x3-x1) - (y3-y1)(x4-x1); d3 = d2 + d1 - d3
 *     if d3*d1 < 0: t = d1/(d1-d3); x = (x2-x1)t + x1; y = (y2-y1)t + y1; 1 */
static int seg_cross(double x1, double y1, double x2, double y2, double x3, double y3,
                     double x4, double y4, double *t, double *x, double *y) {
    double d3 = (y2 - y4) * (x1 - x4) - (y1 - y4) * (x2 - x4);
    double d2 = (y2 - y3) * (x1 - x3) - (y1 - y3) * (x2 - x3);
    if (d2 * d3 < 0.0) {
        double d1 = (y4 - y1) * (x3 - x1) - (y3 - y1) * (x4 - x1);
        d3 = (d2 + d1) - d3;
        if (d3 * d1 < 0.0) {
            d1 = d1 / (d1 - d3);
            *t = d1;
            *x = (x2 - x1) * d1 + x1;
            *y = (y2 - y1) * *t + y1;
            return 1;
        }
    }
    return 0;
}

/* cdecl (x1,y1,x2,y2,x3,y3,x4,y4 as doubles, double *t, *x, *y) -> eax */
void sub_0073D590(void) {
    if (lifted()) { sub_0073D590_lifted(); return; }
    uint32_t a = esp + 4;
    double t, x, y;
    int r = seg_cross(rdd(a), rdd(a + 8), rdd(a + 16), rdd(a + 24), rdd(a + 32), rdd(a + 40),
                      rdd(a + 48), rdd(a + 56), &t, &x, &y);
    if (r) wrd(MEM32(a + 64), t), wrd(MEM32(a + 68), x), wrd(MEM32(a + 72), y);
    eax = (uint32_t)r;
    esp += 4;                                         /* ret */
}

/* 0x6DB4B0: polygon::crosses(x1,y1,x2,y2) (thiscall, 4 floats, ret 0x10):
 * points { float x, y, ... } 16 bytes apart at [this], count at this+0xC;
 * true if the segment crosses any edge (i, i+1 wrapping). */
void sub_006DB4B0(void) {
    if (lifted()) { sub_006DB4B0_lifted(); return; }
    uint32_t self = ecx, pts = MEM32(self);
    double x1 = rdf(esp + 4), y1 = rdf(esp + 8), x2 = rdf(esp + 12), y2 = rdf(esp + 16);
    int32_t n = (int32_t)MEM32(self + 0xC);
    int r = 0;
    for (int32_t i = 0; i < n && !r; i++) {
        int32_t j = i < n - 1 ? i + 1 : 0;
        double t, x, y;
        r = seg_cross(x1, y1, x2, y2, rdf(pts + 16 * i), rdf(pts + 16 * i + 4),
                      rdf(pts + 16 * j), rdf(pts + 16 * j + 4), &t, &x, &y);
    }
    eax = (eax & 0xFFFFFF00u) | (uint32_t)r;
    esp += 20;                                        /* ret 0x10 */
}

/* 0x73D670: crossing point of the lines through (x1,y1)-(x2,y2) and (x3,y3)-(x4,y4) as
 * slope/intercept (vertical: slope 1e10). cdecl (8 doubles, double *x, double *y), no return
 * value; leaves eax/ecx = the two pointers. Same operations and order as the x87 code:
 *   m1 = dx1 == 0 ? 1e10 : dy1/dx1;  m2 likewise;  b1 = y1 - m1*x1;  b2 = y3 - m2*x3
 *   inv = 1 / (m1*-1 - m2*-1);  *x = (b2*-1 - b1*-1)*inv;  *y = (b1*m2 - b2*m1)*inv */
/* EM4_GEOM_CHECK=1: 0x73D670 also runs the lift and compares (count at exit, expected 0) */
static unsigned g_chk_n, g_chk_bad;
static void chk_report(void) { fprintf(stderr, "[geom] 0x73D670 check: %u calls, %u differ\n", g_chk_n, g_chk_bad); }
static int check(void) {
    static int v = -1;
    if (v < 0) { const char *e = getenv("EM4_GEOM_CHECK"); v = e && *e && *e != '0'; if (v) atexit(chk_report); }
    return v;
}
void sub_0073D670(void) {
    if (lifted()) { sub_0073D670_lifted(); return; }
    uint32_t a = esp + 4;
    double cx = 0, cy = 0;
    if (check()) {
        uint32_t sp = esp;
        sub_0073D670_lifted();
        cx = rdd(MEM32(a + 64)), cy = rdd(MEM32(a + 68));
        esp = sp;
    }
    double x1 = rdd(a), y1 = rdd(a + 8), x2 = rdd(a + 16), y2 = rdd(a + 24);
    double x3 = rdd(a + 32), y3 = rdd(a + 40), x4 = rdd(a + 48), y4 = rdd(a + 56);
    double d1 = x2 - x1, m1 = d1 == 0.0 ? 10000000000.0 : (y2 - y1) / d1;
    double d2 = x4 - x3, m2 = d2 == 0.0 ? 10000000000.0 : (y4 - y3) / d2;
    double b1 = y1 - m1 * x1, b2 = y3 - m2 * x3;
    double inv = 1.0 / (m1 * -1.0 - m2 * -1.0);
    eax = MEM32(a + 64), ecx = MEM32(a + 68);
    wrd(eax, (b2 * -1.0 - b1 * -1.0) * inv);
    wrd(ecx, (b1 * m2 - b2 * m1) * inv);
    if (check()) {
        double nx = rdd(eax), ny = rdd(ecx);
        g_chk_n++;
        if (memcmp(&nx, &cx, 8) || memcmp(&ny, &cy, 8)) g_chk_bad++;
    }
    esp += 4;                                         /* ret */
}
