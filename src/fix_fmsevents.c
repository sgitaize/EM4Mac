/*
 * fix_fmsevents.c - open freeplay events for the FMS page (launcher/FMS.swift).
 *
 * Every event the player sees goes through the in-game event list, a ring of
 * 0x3C-byte entries on the GUI object [0xB88EE4] (+0xFC):
 *   0x70DCA0 add(const wchar16 *text, const float pos[3], int id) thiscall, ret 0xC
 *   0x70CD90 finish(int id, char success, int points)            thiscall, ret 0xC
 * add comes from the freeplay manager (0x615830: single player and MP host,
 * text = the event's lang ID, e.g. ID_FREEPLAY_EVENT_CIVILCARDEFECT), from the
 * MP client's MPShowFreeplayEvent (0x613E50) and from the script call
 * Game::ShowEvent (0x8BA1D0; BFEMP: "BHint_14", or plain text such as
 * "FEU 1 # Unklare Feuermeldung"; ids from 1000000 on). finish likewise from
 * 0x617270, the MP client and Game::SetEventFinished (0x8BAFC0).
 *
 * Both are passed on unchanged; each call also appends a line to
 * $EM4_USER/einsaetze.txt (default ~/Library/Application Support/em4-recomp),
 * emptied when the program starts, tab separated:
 *   <unix time>  NEU   <id>  <x>  <y>  <z>  <text as the game has it>
 *   <unix time>  ENDE  <id>  <1 success | 0 failed>  <points>
 *   <unix time>  RESET                       (a new game: ids start over)
 * The launcher translates lang IDs itself from the game's string tables.
 */
#define RECOMP_GENERATED_CODE
#include "recomp_types.h"
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/time.h>

void sub_0070DCA0_lifted(void);
void sub_0070CD90_lifted(void);

static FILE *g_ev;
static int g_ev_tried;
static int32_t g_ev_last = -1;                        /* counter behind the last id (manager +0xB2C) */

static FILE *ev_file(void) {
    if (g_ev_tried) return g_ev;
    g_ev_tried = 1;
    char path[1024];
    const char *u = getenv("EM4_USER"), *h = getenv("HOME");
    if (u && *u) snprintf(path, sizeof path, "%s/einsaetze.txt", u);
    else snprintf(path, sizeof path, "%s/Library/Application Support/em4-recomp/einsaetze.txt", h ? h : ".");
    g_ev = fopen(path, "w");
    return g_ev;
}

/* at program start, so the launcher never shows events of an earlier run */
__attribute__((constructor)) static void ev_open_early(void) { ev_file(); }

/* the text is the engine's wide string (UTF-16LE, e.g. "I\0D\0_\0…"); out as UTF-8 on one line */
static void ev_text(char *out, size_t cap, const uint8_t *s) {
    size_t o = 0;
    for (int i = 0; i < 255 && o + 4 < cap; i++) {
        unsigned c = s[2 * i] | (unsigned)s[2 * i + 1] << 8;
        if (!c) break;
        if (c == '\t' || c == '\r' || c == '\n') c = ' ';
        if (c < 0x80) out[o++] = (char)c;
        else if (c < 0x800) { out[o++] = (char)(0xC0 | c >> 6); out[o++] = (char)(0x80 | (c & 0x3F)); }
        else { out[o++] = (char)(0xE0 | c >> 12); out[o++] = (char)(0x80 | (c >> 6 & 0x3F)); out[o++] = (char)(0x80 | (c & 0x3F)); }
    }
    out[o] = 0;
}

static double ev_now(void) { struct timeval tv; gettimeofday(&tv, NULL); return tv.tv_sec + tv.tv_usec / 1e6; }

void sub_0070DCA0(void) {
    uint32_t text = MEM32(esp + 4), pos = MEM32(esp + 8);
    int32_t id = (int32_t)MEM32(esp + 12);
    FILE *f = ev_file();
    if (f) {
        int32_t c = id >= 1000000 ? id - 1000000 : id;
        if (c <= g_ev_last) fprintf(f, "%.3f\tRESET\n", ev_now());
        g_ev_last = c;
        float p[3] = { 0, 0, 0 };
        if (pos) memcpy(p, (const void *)ADDR(pos), sizeof p);
        char t[512] = "";
        if (text) ev_text(t, sizeof t, (const uint8_t *)ADDR(text));
        fprintf(f, "%.3f\tNEU\t%d\t%.1f\t%.1f\t%.1f\t%s\n", ev_now(), id, p[0], p[1], p[2], t);
        fflush(f);
    }
    sub_0070DCA0_lifted();
}

void sub_0070CD90(void) {
    int32_t id = (int32_t)MEM32(esp + 4), points = (int32_t)MEM32(esp + 12);
    int ok = (MEM32(esp + 8) & 0xFF) != 0;
    FILE *f = ev_file();
    if (f) { fprintf(f, "%.3f\tENDE\t%d\t%d\t%d\n", ev_now(), id, ok, points); fflush(f); }
    sub_0070CD90_lifted();
}
