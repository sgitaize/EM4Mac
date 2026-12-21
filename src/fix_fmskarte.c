/*
 * fix_fmskarte.c - name of the loaded map for the FMS map page (launcher/FMS.swift).
 *
 * Game::LoadMap (0x62CCD0, thiscall, its own "Game::LoadMap" profiling label) gets the
 * map path as the game's string class (vtable 0xA029A8; +4 buffer, +8 length) - from
 * free play ("mod:Maps/freeplay.e4m"), the multiplayer start ("mod:Maps/multiplayer.e4m"),
 * the campaign and saved games alike. The argument at [esp+4] is a pointer to that
 * object (0x62CD0A hands it on as one); its vtable is checked before anything else is read.
 *
 * Before the load, the path goes to $EM4_USER/karte.txt (default ~/Library/Application
 * Support/em4-recomp), one line, replaced as a whole; removed at program start.
 * EM4_FMS_VEHICLES=0 turns it off together with fahrzeuge.txt.
 */
#define RECOMP_GENERATED_CODE
#include "recomp_types.h"
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

void sub_0062CCD0_lifted(void);

#define STR_VTBL 0x00A029A8u

static char g_kpath[1024], g_ktmp[1040];
static int g_kon = -1;

static void fk_init(void) {
    const char *e = getenv("EM4_FMS_VEHICLES");
    g_kon = !(e && !strcmp(e, "0"));
    const char *u = getenv("EM4_USER"), *h = getenv("HOME");
    if (u && *u) snprintf(g_kpath, sizeof g_kpath, "%s/karte.txt", u);
    else snprintf(g_kpath, sizeof g_kpath, "%s/Library/Application Support/em4-recomp/karte.txt", h ? h : ".");
    snprintf(g_ktmp, sizeof g_ktmp, "%s.tmp", g_kpath);
}

__attribute__((constructor)) static void fk_clear_early(void) { fk_init(); if (g_kon) remove(g_kpath); }

/* text of a game string object at va (narrow or UTF-16 buffer); 0 = not one */
static int fk_text(uint32_t obj, char *out, int cap) {
    if (MEM32(obj) != STR_VTBL) return 0;
    uint32_t buf = MEM32(obj + 4), len = MEM32(obj + 8);
    if (!buf || len == 0 || len > 512) return 0;
    int wide = len > 1 && MEM8(buf + 1) == 0;
    int k = 0;
    for (uint32_t i = 0; i < len && k < cap - 1; i++) {
        uint32_t c = wide ? (uint32_t)MEM8(buf + 2 * i) | (uint32_t)MEM8(buf + 2 * i + 1) << 8 : MEM8(buf + i);
        if (!c) break;
        out[k++] = c < 0x20 ? ' ' : c < 0x80 ? (char)c : '?';
    }
    out[k] = 0;
    return k > 0;
}

void sub_0062CCD0(void) {
    if (g_kon < 0) fk_init();
    if (g_kon) {
        uint32_t a = MEM32(esp + 4);                  /* the code passes it on as the object pointer (0x62CD0A) */
        char t[600];
        int ok = a >= 0x10000u && fk_text(a, t, sizeof t);
        static int logged;
        if (logged++ < 3) fprintf(stderr, "[fmskarte] Game::LoadMap(%s)\n", ok ? t : "?");
        if (ok) {
            FILE *f = fopen(g_ktmp, "w");
            if (f) { fprintf(f, "%s\n", t); fclose(f); rename(g_ktmp, g_kpath); }
        }
    }
    sub_0062CCD0_lifted();
}
