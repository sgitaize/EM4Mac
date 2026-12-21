/*
 * fix_kartierer.c - "Kartierer": the game photographs its own map from straight above, tile by tile,
 * for a high resolution FMS map (docs/FMS-KARTE.md, Stufe 6). Off unless EM4_KARTIERER is set.
 *
 *   EM4_KARTIERER=<dir>          tiles + kacheln.txt go there; the game quits when done
 *   EM4_KARTIERER_HALF=16384     half terrain width in world units (launcher: from the .e4m header)
 *   EM4_KARTIERER_HOEHE=10000    camera height (world z)
 *   EM4_KARTIERER_WARTE=45       frames per tile before the shot (streaming, LOD)
 *
 * Camera: the game's camera controller is [[0xA93F18]+0x308E4] (Camera::SetMaxCamZ 0x8BEE70 writes +0x50,
 * SetMaxCamPitch 0x8BEED0 +0x58, Camera::LookAt 0x8BE900 -> 0x5E5350 sets the rotation of its camera
 * object at +0x14, a VisObject3D_cl). We set that object's position/orientation through the vision71
 * import thunks right before each frame is drawn (kartierer_frame, called from the 0x477A60 override in
 * fix_fmsvehicles.c):
 *   0x94C3A4 VisObject3D_cl::SetPosition(float x, float y, float z)      thiscall
 *   0x94C39E VisObject3D_cl::SetOrientation(float yaw, float pitch, float roll)  (pitch 90 = straight down)
 *   0x94C73A VisObject3D_cl::GetPosition(VisVector_cl &out)
 *   0x94C788 VisObject3D_cl::GetOrientation(float &yaw, float &pitch, float &roll)
 * Interface: Mission::HideInterface (script wrapper 0x8943D0) -> 0x8BF0A0. (Game::SetTime -> 0x8B9470(h, m, s) is not
 * used: jumping the clock pays the subsidy and its message box covers every tile.)
 * Ground: Game::GetGroundHeight -> 0x8B9560(float x, float y), cdecl, result on the x87 stack.
 *
 * Measured (20.12.2026, mini, 1512x982 window): yaw 0 pitch 90 shows +x at the top of the picture, +y to the
 * left; the picture is a 4:3 frustum stretched to the window: the visible strip along x is about
 * 0.688 * (camera z - ground) units, along y 4/3 of that. kacheln.txt records what the stitcher needs.
 */
#define RECOMP_GENERATED_CODE
#include "recomp_types.h"
#include <math.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

void hle_gl_request_shot(const char *path);   /* win32hle (gl): PPM of the next presented frame */
void hle_exit(int code);

void sub_0094C3A4(void);
void sub_0094C39E(void);
void sub_0094C73A(void);
void sub_0094C788(void);
void sub_008BF0A0(void);
void sub_008B9560(void);

#define FIX_LOCALS uint32_t _cf = 0, _flag_a = 0, _flag_b = 0, _flag_k = FK_NONE; (void)_cf

#define K_SPAN 0.688        /* visible strip along world x per unit of height above ground (measured) */

static int k_on = -1;
static char k_dir[900];
static double k_half = 16384, k_h = 10000;
static unsigned k_wait = 45;
static int k_nx, k_ny;                       /* tiles along x (picture rows) and y (picture columns) */
static unsigned k_frames, k_tile, k_phase, k_ticks;
static FILE *k_list;

static uint32_t fbits(float f) { uint32_t u; memcpy(&u, &f, 4); return u; }
static float bitsf(uint32_t u) { float f; memcpy(&f, &u, 4); return f; }

static uint32_t k_cam(void) {
    uint32_t mgr = MEM32(0x00A93F18u);
    if (!mgr) return 0;
    uint32_t ctl = MEM32(mgr + 0x308E4u);
    return ctl ? MEM32(ctl + 0x14) : 0;
}

/* Guest calls on a scratch area below the live stack; registers back as they were. */
#define GUEST_BEGIN FIX_LOCALS; uint32_t s_eax = eax, s_ecx = ecx, s_edx = edx, s_esp = esp; \
    uint32_t base = (s_esp - 0x400u) & ~0xFu; (void)base
#define GUEST_END eax = s_eax; ecx = s_ecx; edx = s_edx; esp = s_esp

static void k_set(uint32_t cam, double x, double y, double z) {
    GUEST_BEGIN;
    esp = base; PUSH32(esp, fbits((float)z)); PUSH32(esp, fbits((float)y)); PUSH32(esp, fbits((float)x)); ecx = cam;
    RECOMP_CALL(sub_0094C3A4);
    esp = base; PUSH32(esp, fbits(0.0f)); PUSH32(esp, fbits(90.0f)); PUSH32(esp, fbits(0.0f)); ecx = cam;
    RECOMP_CALL(sub_0094C39E);
    GUEST_END;
}

static double k_ground(double x, double y) {
    GUEST_BEGIN;
    esp = base; PUSH32(esp, fbits((float)y)); PUSH32(esp, fbits((float)x));
    RECOMP_CALL(sub_008B9560);
    double g = fp_pop();
    GUEST_END;
    return g;
}

static void k_prepare(uint32_t cam) {
    GUEST_BEGIN;
    uint32_t v = base + 0x100, o = base + 0x120;
    memset((void *)ADDR(v), 0, 16); memset((void *)ADDR(o), 0, 12);
    esp = base; PUSH32(esp, v); ecx = cam; RECOMP_CALL(sub_0094C73A);
    esp = base; PUSH32(esp, o + 8); PUSH32(esp, o + 4); PUSH32(esp, o); ecx = cam; RECOMP_CALL(sub_0094C788);
    fprintf(stderr, "[kartierer] game camera: pos %.1f %.1f %.1f  ypr %.2f %.2f %.2f\n",
            bitsf(MEM32(v)), bitsf(MEM32(v + 4)), bitsf(MEM32(v + 8)), bitsf(MEM32(o)), bitsf(MEM32(o + 4)), bitsf(MEM32(o + 8)));
    esp = base; RECOMP_CALL(sub_008BF0A0);                                   /* all HUD windows off */
    GUEST_END;
}

static void k_init(void) {
    const char *e = getenv("EM4_KARTIERER");
    k_on = e && *e;
    if (!k_on) return;
    snprintf(k_dir, sizeof k_dir, "%s", e);
    const char *s;
    if ((s = getenv("EM4_KARTIERER_HALF")) && atof(s) > 100) k_half = atof(s);
    if ((s = getenv("EM4_KARTIERER_HOEHE")) && atof(s) > 500) k_h = atof(s);
    if ((s = getenv("EM4_KARTIERER_WARTE")) && atoi(s) > 0) k_wait = (unsigned)atoi(s);
    /* 30 % overlap at ground level 0; the stitcher only uses the middle of each tile */
    double sx = 0.7 * K_SPAN * k_h, sy = sx * 4.0 / 3.0;
    k_nx = (int)ceil(2 * k_half / sx); k_ny = (int)ceil(2 * k_half / sy);
    char p[1000];
    snprintf(p, sizeof p, "%s/kacheln.txt", k_dir);
    k_list = fopen(p, "w");
    if (!k_list) { fprintf(stderr, "[kartierer] cannot write %s\n", p); k_on = 0; return; }
    fprintf(k_list, "# EM4Mac Kartierer: datei x y kamera_z boden (Welt); Bild oben = +x, links = +y, 4:3-Sicht\n");
    fprintf(k_list, "half %.1f\nhoehe %.1f\nraster %d %d\nspan %.4f\n", k_half, k_h, k_nx, k_ny, K_SPAN);
    fflush(k_list);
    fprintf(stderr, "[kartierer] on: %s half %.0f height %.0f grid %dx%d\n", k_dir, k_half, k_h, k_nx, k_ny);
}

void kartierer_frame(void) {
    if (k_on < 0) k_init();
    if (!k_on || !MEM32(0x00A93F20u)) return;
    uint32_t cam = k_cam();
    if (!cam) return;
    k_frames++;
    if (k_frames < 600) { if (k_frames == 599) k_prepare(cam); return; }   /* ~10 s: map settled */
    int n = k_nx * k_ny;
    if ((int)k_tile >= n) {                                                 /* last shot is written on present */
        if (++k_ticks == 30) {
            if (k_list) { fprintf(k_list, "fertig\n"); fclose(k_list); k_list = NULL; }
            fprintf(stderr, "[kartierer] done: %d tiles\n", n);
            hle_exit(0);
        }
        return;
    }
    int r = (int)k_tile / k_ny, c = (int)k_tile % k_ny;
    double x = -k_half + (r + 0.5) * 2 * k_half / k_nx, y = -k_half + (c + 0.5) * 2 * k_half / k_ny;
    k_set(cam, x, y, k_h);
    if (++k_phase < k_wait) return;
    char name[64], path[1000];
    snprintf(name, sizeof name, "k_%02d_%02d.ppm", r, c);
    snprintf(path, sizeof path, "%s/%s", k_dir, name);
    hle_gl_request_shot(path);
    double g = k_ground(x, y);
    fprintf(k_list, "%s %.1f %.1f %.1f %.1f\n", name, x, y, k_h, g);
    fflush(k_list);
    if (k_tile % 10 == 0) fprintf(stderr, "[kartierer] tile %u/%d at %.0f %.0f ground %.1f\n", k_tile + 1, n, x, y, g);
    k_phase = 0; k_tile++;
}
