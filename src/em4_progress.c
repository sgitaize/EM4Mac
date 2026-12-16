/*
 * em4_progress.c - a loading screen drawn over the black window while the game
 * loads (a mod takes ~50 s). The game logs every step to logfile.txt; the file
 * write (kernel32_ext.c) hands those lines to em4_progress_write, and the
 * progress is drawn straight into the window from the logging thread, which
 * holds the GL context.
 *
 * Active while the game presents no frames of its own: it is off once the
 * game made two SwapBuffers within 0.5 s (em4_progress_swap, opengl32.c), and
 * on again when a line is logged after 0.5 s without one (a map being loaded).
 * The lines a phase took are kept per mod and phase in
 * ~/Library/Caches/em4-recomp/progress.txt, so the next time there is a percent.
 * EM4_NOPROGRESS=1 turns it off; EM4_PROGRESS_SHOT=file.ppm saves the overlay.
 *
 * Cover (em4_progress_cover, script command "cover on <title>" / "cover off"): the launcher's direct start
 * clicks/commands its way through the menu while the player sees only a loading screen. While on, every
 * present of the game is painted over in full (em4_progress_bar, after the game's picture went into the
 * back buffer), and logged lines draw it while the game presents nothing. Its percent counts the lines of
 * the whole cover ("<mod>|cover|<title>", remembered when it ends with "cover off").
 * "cover on <key> | <name>" shows "Lade <name>" (the key alone keeps the remembered total); while the
 * cover is on, the game's sound is muted (hle_dsound_set_master, intro and menu music unheard).
 *
 * By default only a percentage is shown (0-100 %); Tab shows/hides the details (the last lines the game
 * logged). EM4_PROGRESS_DETAILS=1 starts with them shown.
 */
#define GL_SILENCE_DEPRECATION
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <SDL2/SDL.h>
#include <SDL2/SDL_ttf.h>
#include <OpenGL/gl.h>
#include <OpenGL/glext.h>
#include "win32hle.h"
GLuint hle_gl_window_fbo(void);                       /* opengl32.c: framebuffer standing for the window (0, or HLE_GL_LAYER) */
void hle_gl_window_swap(SDL_Window *w);

#define SWAP_WINDOW_MS 500     /* two swaps this close: the game renders again */
#define DRAW_EVERY_MS  100
#define REG_SWAPS      10      /* REG_SWAPS swaps within REG_MS: the game renders regularly, the phase is over */
#define REG_MS         1000
#define BAR_AFTER_MS   1000    /* the bar over the game's picture shows once a phase lasted this long */
#define MAX_PHASES     64
#define MIN_PHASE_MS   2000    /* shorter ones are not a load worth remembering */
#define HIST           8       /* log lines shown with the details */

static struct { char key[160]; uint32_t lines; } g_phase[MAX_PHASES];
static int g_nphase, g_loaded;

static struct {
    int init, off, loading, shown, ever;       /* shown: the game presented a picture of its own in this phase */
    uint32_t lines, t_start, t_swap, t_draw, t_shot;
    uint32_t ring[REG_SWAPS];            /* times of the last swaps, ring[pos] the oldest */
    int pos;
    char key[160], step[256], part[512];
    int part_n;
    int cover;                           /* em4_progress_cover: paint every present over */
    uint32_t cover_lines, cover_t0, cover_draws;
    char cover_key[160], cover_title[96];
    int details, tab_down;               /* Tab: the log lines shown below the percentage */
    char hist[HIST][100];                /* the last HIST lines, hist[hist_pos] the oldest */
    int hist_pos;
    int menu;                            /* the main menu is up (version shown): 'Loading gamma ramp' seen, no model/map load since */
} pg;

extern const char em4_version[], em4_version_date[];   /* em4_version.c */

static int env_on(const char *name) {
    const char *v = getenv(name);
    return v && *v && strcmp(v, "0");
}
static const char *cache_file(void) {
    static char path[512];
    const char *home = getenv("HOME");
    if (!home) return NULL;
    snprintf(path, sizeof path, "%s/Library/Caches/em4-recomp/progress.txt", home);
    return path;
}
static void phases_load(void) {
    g_loaded = 1;
    const char *p = cache_file();
    FILE *f = p ? fopen(p, "r") : NULL;
    char line[256];
    while (f && g_nphase < MAX_PHASES && fgets(line, sizeof line, f)) {
        char *tab = strrchr(line, '\t');
        if (!tab) continue;
        *tab = 0;
        snprintf(g_phase[g_nphase].key, sizeof g_phase[0].key, "%s", line);
        g_phase[g_nphase++].lines = (uint32_t)strtoul(tab + 1, NULL, 10);
    }
    if (f) fclose(f);
}
static void phase_store(const char *key, uint32_t lines) {
    int i = 0;
    while (i < g_nphase && strcmp(g_phase[i].key, key)) i++;
    if (i == g_nphase) {
        if (g_nphase == MAX_PHASES) memmove(g_phase, g_phase + 1, sizeof g_phase - sizeof *g_phase), i--;
        else g_nphase++;
    }
    snprintf(g_phase[i].key, sizeof g_phase[0].key, "%s", key);
    g_phase[i].lines = lines;
    const char *p = cache_file();
    if (!p) return;
    char dir[512];
    snprintf(dir, sizeof dir, "%s", p);
    *strrchr(dir, '/') = 0;
    char up[512];
    snprintf(up, sizeof up, "%s", dir);
    *strrchr(up, '/') = 0;
    mkdir(up, 0755), mkdir(dir, 0755);
    FILE *f = fopen(p, "w");
    if (!f) return;
    for (int k = 0; k < g_nphase; k++) fprintf(f, "%s\t%u\n", g_phase[k].key, g_phase[k].lines);
    fclose(f);
}
static uint32_t phase_known(const char *key) {
    for (int i = 0; i < g_nphase; i++) if (!strcmp(g_phase[i].key, key)) return g_phase[i].lines;
    return 0;
}

/* ---- drawing ---- */
static struct { GLuint tex; int w, h, px; char text[256]; } g_txt[4 + HIST];
static TTF_Font *g_fonts[4];
static int g_fonts_px[4];
static TTF_Font *g_font;                                  /* the one text_tex renders with */

static TTF_Font *font_for(int px) {
    for (int i = 0; i < 4; i++) if (g_fonts_px[i] == px) return g_font = g_fonts[i];   /* NULL: searched, none (browser) */
    static int next;                                      /* a free slot, else the oldest again */
    int slot = next;
    next = (next + 1) % 4;
    if (!TTF_WasInit() && TTF_Init() != 0) return NULL;
    if (g_fonts[slot]) TTF_CloseFont(g_fonts[slot]);
    g_font = NULL;
    const char *cand[] = { hle_font_file("MS Sans Serif", 0, 0), "/System/Library/Fonts/Supplemental/Arial.ttf",
                           "/System/Library/Fonts/Helvetica.ttc" };
    for (int i = 0; i < 3 && !g_font; i++) if (cand[i]) g_font = TTF_OpenFont(cand[i], px);
    g_fonts[slot] = g_font, g_fonts_px[slot] = px;
    return g_font;
}
/* text into texture slot s (rendered again only when it changed) */
static int text_tex(int s, const char *text, int px) {
    if (!font_for(px)) return 0;
    if (g_txt[s].tex && !strcmp(g_txt[s].text, text) && g_txt[s].h && g_txt[s].px == px) return 1;
    SDL_Color white = { 255, 255, 255, 255 };
    SDL_Surface *t = *text ? TTF_RenderUTF8_Blended(g_font, text, white) : NULL;
    SDL_Surface *c = t ? SDL_ConvertSurfaceFormat(t, SDL_PIXELFORMAT_RGBA32, 0) : NULL;
    if (t) SDL_FreeSurface(t);
    if (!c) { g_txt[s].h = 0; return 0; }
    if (!g_txt[s].tex) glGenTextures(1, &g_txt[s].tex);
    glBindTexture(GL_TEXTURE_2D, g_txt[s].tex);
    glPixelStorei(GL_UNPACK_ALIGNMENT, 1);
    glPixelStorei(GL_UNPACK_ROW_LENGTH, c->pitch / 4);
    glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MIN_FILTER, GL_LINEAR);
    glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MAG_FILTER, GL_LINEAR);
    glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_WRAP_S, GL_CLAMP_TO_EDGE);
    glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_WRAP_T, GL_CLAMP_TO_EDGE);
    glTexImage2D(GL_TEXTURE_2D, 0, GL_RGBA, c->w, c->h, 0, GL_RGBA, GL_UNSIGNED_BYTE, c->pixels);
    g_txt[s].w = c->w, g_txt[s].h = c->h, g_txt[s].px = px;
    snprintf(g_txt[s].text, sizeof g_txt[s].text, "%s", text);
    SDL_FreeSurface(c);
    return 1;
}
static void quad(float x0, float y0, float x1, float y1) {
    glBegin(GL_QUADS);
    glTexCoord2f(0, 0), glVertex2f(x0, y0);
    glTexCoord2f(1, 0), glVertex2f(x1, y0);
    glTexCoord2f(1, 1), glVertex2f(x1, y1);
    glTexCoord2f(0, 1), glVertex2f(x0, y1);
    glEnd();
}
static void draw_text(int s, float cx, float y) {
    if (!g_txt[s].h) return;
    glEnable(GL_TEXTURE_2D);
    glBindTexture(GL_TEXTURE_2D, g_txt[s].tex);
    quad(cx - g_txt[s].w / 2.0f, y, cx + g_txt[s].w / 2.0f, y + g_txt[s].h);
    glDisable(GL_TEXTURE_2D);
}
static void draw_text_left(int s, float x, float y) { draw_text(s, x + g_txt[s].w / 2.0f, y); }

/* Tab pressed since the last look: details on/off (the keyboard state SDL keeps; the game's input may be
 * locked under the cover, the window still gets its events) */
static void poll_details_key(void) {
    const Uint8 *k = SDL_GetKeyboardState(NULL);
    int down = k && k[SDL_SCANCODE_TAB];
    if (down && !pg.tab_down) pg.details = !pg.details;
    pg.tab_down = down;
}
static void hist_add(const char *line) {
    char *h = pg.hist[pg.hist_pos];
    while (*line == '|' || *line == ' ' || *line == '\t' || *line == '!' || *line == '?') line++;   /* the log's level marks */
    if (!*line) return;
    snprintf(h, sizeof pg.hist[0], "%s", line);
    for (unsigned char *p = (unsigned char *)h; *p; p++) if (*p < 32 || *p > 126) *p = '?';
    size_t n = strlen(h);
    if (n > 90) memcpy(h + 87, "...", 4);
    pg.hist_pos = (pg.hist_pos + 1) % HIST;
}

/* EM4_PROGRESS_SEQ=prefix: every 500 ms a half-size picture of what the overlay left in the back buffer */
static void seq_save(int dw, int dh, int full) {
    static uint32_t last; static int n;
    const char *pre = getenv("EM4_PROGRESS_SEQ");
    if (!pre || SDL_GetTicks() - last < 500) return;
    last = SDL_GetTicks();
    int w2 = dw / 2, h2 = dh / 2;
    uint8_t *px = malloc((size_t)dw * dh * 3), *o = malloc((size_t)w2 * h2 * 3);
    char name[700];
    snprintf(name, sizeof name, "%s_%04d_%s.ppm", pre, n++, full == 2 ? "cover" : full ? "full" : "bar");
    FILE *f = px && o ? fopen(name, "wb") : NULL;
    if (f) {
        glBindFramebufferEXT(GL_READ_FRAMEBUFFER_EXT, hle_gl_window_fbo());
        glReadBuffer(hle_gl_window_fbo() ? GL_COLOR_ATTACHMENT0_EXT : GL_BACK);
        glPixelStorei(GL_PACK_ALIGNMENT, 1);
        glReadPixels(0, 0, dw, dh, GL_RGB, GL_UNSIGNED_BYTE, px);
        for (int y = 0; y < h2; y++) for (int x = 0; x < w2; x++)
            memcpy(o + ((size_t)y * w2 + x) * 3, px + ((size_t)(dh - 1 - 2 * y) * dw + 2 * x) * 3, 3);
        fprintf(f, "P6\n%d %d\n255\n", w2, h2);
        fwrite(o, 1, (size_t)w2 * h2 * 3, f);
        fclose(f);
    }
    free(px), free(o);
}

static void shot_save(int dw, int dh, int full) {
    seq_save(dw, dh, full);
    const char *shot = getenv("EM4_PROGRESS_SHOT");
    char name[600];
    if (shot && !full) snprintf(name, sizeof name, "%s.bar.ppm", shot), shot = name;   /* the strip over the game's picture */
    if (!shot || SDL_GetTicks() - pg.t_shot < 2000) return;
    uint8_t *px = malloc((size_t)dw * dh * 3);
    FILE *f = px ? fopen(shot, "wb") : NULL;
    if (f) {
        glBindFramebufferEXT(GL_READ_FRAMEBUFFER_EXT, hle_gl_window_fbo());
        glReadBuffer(hle_gl_window_fbo() ? GL_COLOR_ATTACHMENT0_EXT : GL_BACK);
        glPixelStorei(GL_PACK_ALIGNMENT, 1);
        glReadPixels(0, 0, dw, dh, GL_RGB, GL_UNSIGNED_BYTE, px);
        fprintf(f, "P6\n%d %d\n255\n", dw, dh);
        for (int y = dh - 1; y >= 0; y--) fwrite(px + (size_t)y * dw * 3, 1, (size_t)dw * 3, f);
        fclose(f);
    }
    free(px);
    pg.t_shot = SDL_GetTicks();
}

/* one frame of the overlay; the game's GL state is saved and put back.
 * full: 0 the strip over the game's picture, 1 the loading screen (swapped here), 2 the loading screen over
 * the game's picture, which goes out with the game's own present (cover) */
static void overlay_draw(SDL_Window *w, uint32_t now, int full) {
    int dw, dh;
    SDL_GL_GetDrawableSize(w, &dw, &dh);
    if (dw <= 0 || dh <= 0) return;
    GLint draw_fb = 0, read_fb = 0, tex = 0, unit = 0, prog = 0;
    glGetIntegerv(GL_DRAW_FRAMEBUFFER_BINDING_EXT, &draw_fb);
    glGetIntegerv(GL_READ_FRAMEBUFFER_BINDING_EXT, &read_fb);
    glGetIntegerv(GL_ACTIVE_TEXTURE, &unit);
    glGetIntegerv(GL_CURRENT_PROGRAM, &prog);
    glActiveTexture(GL_TEXTURE0);
    glGetIntegerv(GL_TEXTURE_BINDING_2D, &tex);
    glPushAttrib(GL_ALL_ATTRIB_BITS);
    glPushClientAttrib(GL_CLIENT_ALL_ATTRIB_BITS);
    glMatrixMode(GL_PROJECTION), glPushMatrix(), glLoadIdentity();
    glOrtho(0, dw, dh, 0, -1, 1);
    glMatrixMode(GL_MODELVIEW), glPushMatrix(), glLoadIdentity();
    glMatrixMode(GL_TEXTURE), glPushMatrix(), glLoadIdentity();
    glMatrixMode(GL_MODELVIEW);
    glUseProgram(0);
    glBindFramebufferEXT(GL_FRAMEBUFFER_EXT, hle_gl_window_fbo());   /* the window, or its IOSurface FBO (opengl32.c HLE_GL_LAYER) */
    glDrawBuffer(hle_gl_window_fbo() ? GL_COLOR_ATTACHMENT0_EXT : GL_BACK);
    glViewport(0, 0, dw, dh);
    glColorMask(GL_TRUE, GL_TRUE, GL_TRUE, GL_TRUE);
    glDisable(GL_DEPTH_TEST), glDisable(GL_CULL_FACE), glDisable(GL_LIGHTING), glDisable(GL_SCISSOR_TEST);
    glDisable(GL_STENCIL_TEST), glDisable(GL_FOG), glDisable(GL_ALPHA_TEST);
    for (int u = 3; u >= 0; u--) glActiveTexture(GL_TEXTURE0 + u), glDisable(GL_TEXTURE_2D);
    glTexEnvi(GL_TEXTURE_ENV, GL_TEXTURE_ENV_MODE, GL_MODULATE);
    glEnable(GL_BLEND);
    glBlendFunc(GL_SRC_ALPHA, GL_ONE_MINUS_SRC_ALPHA);

    poll_details_key();
    uint32_t known = pg.cover ? phase_known(pg.cover_key) : phase_known(pg.key);
    uint32_t lines = pg.cover ? pg.cover_lines : pg.lines;
    char head[200], pcts[16] = "";
    int pct = known ? (int)((uint64_t)lines * 100 / known) : -1;
    if (pct > 99) pct = 99;
    if (pct >= 0) snprintf(pcts, sizeof pcts, "%d %%", pct);
    const char *t = pg.cover && pg.cover_title[0] ? pg.cover_title : NULL;
    snprintf(head, sizeof head, "Lade %s", t ? t : "\xe2\x80\xa6");
    const char *hint = pg.details ? "Tab \xe2\x80\x93 Details ausblenden" : "Tab \xe2\x80\x93 Details";
    if (full == 3) {                                     /* main menu: the version, small, in the bottom right corner */
        char ver[120];
        const char *av = getenv("EM4_APP_VERSION");      /* set by em4-run from the app's CFBundleShortVersionString (release 0.x.y) */
        if (av && av[0]) snprintf(ver, sizeof ver, "EM4Mac %s", av);
        else snprintf(ver, sizeof ver, "EM4Mac dev %s%s%s", em4_version, em4_version_date[0] ? " \xc2\xb7 " : "", em4_version_date);
        int vpx = dh / 60 < 11 ? 11 : dh / 60;
        if (text_tex(3, ver, vpx)) {
            float x = dw - g_txt[3].w - vpx * 0.8f, y = dh - g_txt[3].h - vpx * 0.5f;
            glColor4f(0, 0, 0, 0.55f);
            draw_text_left(3, x + 1, y + 1);
            glColor4f(1, 1, 1, 0.6f);
            draw_text_left(3, x, y);
        }
        goto restore;
    }
    if (!full) {                                         /* a slim strip along the bottom over the game's picture */
        int bpx = dh / 45 < 12 ? 12 : dh / 45;
        char strip[220];
        snprintf(strip, sizeof strip, "%s%s%s", head, pct >= 0 ? "  " : "", pcts);
        text_tex(0, strip, bpx), text_tex(1, pg.details ? pg.step : "", bpx);
        float sh = bpx * 2.4f, ys = dh - sh, line = bpx / 5 < 3 ? 3 : bpx / 5;
        glDisable(GL_TEXTURE_2D);
        glColor4f(0, 0, 0, 0.55f);
        quad(0, ys, (float)dw, (float)dh);
        glColor4f(1, 1, 1, 0.15f);
        quad(0, ys, (float)dw, ys + line);
        glColor4f(0.25f, 0.65f, 1.0f, 0.9f);
        if (pct >= 0) quad(0, ys, dw * pct / 100.0f, ys + line);
        else {
            float ph = (now % 1600) / 800.0f;
            if (ph > 1) ph = 2 - ph;
            quad((dw - dw / 5.0f) * ph, ys, (dw - dw / 5.0f) * ph + dw / 5.0f, ys + line);
        }
        float ty = ys + line + (sh - line - g_txt[0].h) / 2.0f, x = (float)bpx;
        glColor4f(1, 1, 1, 0.95f);
        draw_text(0, x + g_txt[0].w / 2.0f, ty);
        if (pg.details) {
            glColor4f(0.75f, 0.78f, 0.84f, 0.95f);
            draw_text(1, x + g_txt[0].w + bpx * 1.5f + g_txt[1].w / 2.0f, ty);
        }
        goto done;
    }
    /* the loading screen: "Lade <name>", a bar, the percentage; the details (last log lines) only on Tab */
    int px = dh / 26 < 14 ? 14 : dh / 26, big = px * 2, small = px * 6 / 10 < 11 ? 11 : px * 6 / 10;
    text_tex(0, head, px), text_tex(1, pcts, big), text_tex(2, hint, small);

    glClearColor(0.07f, 0.08f, 0.10f, 1);
    glClear(GL_COLOR_BUFFER_BIT);
    float cx = dw / 2.0f, cy = dh * (pg.details ? 0.36f : 0.5f), bw = dw * 0.5f, bh = dh / 90.0f < 6 ? 6 : dh / 90.0f;
    float x0 = cx - bw / 2, y0 = cy - bh / 2;
    glDisable(GL_TEXTURE_2D);
    glColor4f(0.2f, 0.22f, 0.26f, 1);
    quad(x0, y0, x0 + bw, y0 + bh);
    glColor4f(0.25f, 0.65f, 1.0f, 1);
    if (pct >= 0) quad(x0, y0, x0 + bw * pct / 100.0f, y0 + bh);
    else {                                               /* no known total: a block sliding to and fro */
        float ph = (now % 1600) / 800.0f;
        if (ph > 1) ph = 2 - ph;
        quad(x0 + (bw - bw / 5) * ph, y0, x0 + (bw - bw / 5) * ph + bw / 5, y0 + bh);
    }
    glColor4f(1, 1, 1, 1);
    draw_text(0, cx, y0 - g_txt[0].h - bh * 2.0f);
    glColor4f(0.25f, 0.65f, 1.0f, 1);
    draw_text(1, cx, y0 + bh * 2.5f);
    float yb = y0 + bh * 2.5f + (g_txt[1].h ? g_txt[1].h : big);
    glColor4f(0.55f, 0.58f, 0.64f, 1);
    draw_text(2, cx, yb + small);
    if (pg.details) {                                    /* the last lines, oldest first, left-aligned under the bar */
        float y = yb + small * 3.5f;
        for (int i = 0; i < HIST; i++) {
            const char *l = pg.hist[(pg.hist_pos + i) % HIST];
            if (!*l || !text_tex(4 + i, l, small)) continue;
            glColor4f(0.7f, 0.74f, 0.8f, 0.35f + 0.65f * (i + 1) / HIST);
            draw_text_left(4 + i, x0, y);
            y += small * 1.5f;
        }
    }

done:
    shot_save(dw, dh, full);
    if (full == 1) hle_gl_window_swap(w);                /* the strip and the cover go out with the game's own present */
restore:

    glMatrixMode(GL_TEXTURE), glPopMatrix();
    glMatrixMode(GL_MODELVIEW), glPopMatrix();
    glMatrixMode(GL_PROJECTION), glPopMatrix();
    glPopClientAttrib();
    glPopAttrib();
    glActiveTexture(GL_TEXTURE0);
    glBindTexture(GL_TEXTURE_2D, (GLuint)tex);
    glActiveTexture((GLenum)unit);
    glUseProgram((GLuint)prog);
    glBindFramebufferEXT(GL_DRAW_FRAMEBUFFER_EXT, (GLuint)draw_fb);
    glBindFramebufferEXT(GL_READ_FRAMEBUFFER_EXT, (GLuint)read_fb);
}

/* ---- from the game ---- */
static void phase_begin(const char *line, uint32_t now) {
    const char *mod = getenv("EM4_MOD");
    pg.loading = 1, pg.shown = 0, pg.lines = 0, pg.t_start = now;
    snprintf(pg.key, sizeof pg.key, "%s|%.100s", mod ? mod : "", line);
    for (char *p = pg.key; *p; p++) if (*p == '\t') *p = ' ';
}

extern void em4_texcache_report(const char *tag) __attribute__((weak));   /* fix_texcache.c */
extern int em4_gl_represent(void) __attribute__((weak));   /* opengl32.c: the last picture into the window again */

void em4_progress_line(const char *line) {
    if (!pg.init) pg.init = 1, pg.off = env_on("EM4_NOPROGRESS"), pg.details = env_on("EM4_PROGRESS_DETAILS");
    if (pg.off || !*line) return;
    if (strstr(line, "Loading gamma ramp")) pg.menu = 1;                          /* the menu is loaded */
    else if (pg.menu && (strstr(line, "Loading Model") || strstr(line, "Loading parameters for event") ||
                         !strncmp(line, "Loading World", 13))) pg.menu = 0;   /* a map: its first model load comes while the game's own LOADING picture is up */
    uint32_t now = SDL_GetTicks();
    if (!g_loaded) phases_load();
    hist_add(line);
    if (pg.cover) {                                      /* the direct start: our screen whatever the game does */
        pg.cover_lines++;
        const char *c = strstr(line, "Loading");
        snprintf(pg.step, sizeof pg.step, "%s", c ? c : line);
        for (unsigned char *p = (unsigned char *)pg.step; *p; p++) if (*p < 32 || *p > 126) *p = '?';
        size_t n = strlen(pg.step);
        if (n > 72) {
            char cut[96];
            snprintf(cut, sizeof cut, "%.27s\xe2\x80\xa6%s", pg.step, pg.step + n - 42);
            memcpy(pg.step, cut, strlen(cut) + 1);
        }
        if (now - pg.t_draw < DRAW_EVERY_MS || now - pg.t_swap < 300) return;   /* the game presents: em4_progress_bar covers it */
        SDL_Window *w = hle_screen_gl_window();
        if (!w || !SDL_GL_GetCurrentContext()) return;
        overlay_draw(w, now, 1);
        pg.t_draw = SDL_GetTicks();
        return;
    }
    if (!pg.loading && (!pg.t_swap || now - pg.t_swap >= SWAP_WINDOW_MS || !strncmp(line, "Loading World", 13))) phase_begin(line, now);
    if (!pg.loading) return;
    pg.lines++;
    const char *s = strstr(line, "Loading");
    s = s ? s : line;
    snprintf(pg.step, sizeof pg.step, "%s", s);
    for (unsigned char *p = (unsigned char *)pg.step; *p; p++) if (*p < 32 || *p > 126) *p = '?';
    size_t n = strlen(pg.step);
    if (n > 72) {                                        /* long path: head, ellipsis, tail */
        char cut[96];
        snprintf(cut, sizeof cut, "%.27s\xe2\x80\xa6%s", pg.step, pg.step + n - 42);
        memcpy(pg.step, cut, strlen(cut) + 1);
    }
    if (pg.ever) {                                       /* the game has shown a picture: never a full screen of ours; */
        if (now - pg.t_start >= BAR_AFTER_MS && now - pg.t_swap >= DRAW_EVERY_MS && now - pg.t_draw >= DRAW_EVERY_MS &&
            em4_gl_represent && em4_gl_represent())      /* present its last one again, with the strip over it */
            pg.t_draw = SDL_GetTicks();
        return;
    }
    if (now - pg.t_draw < DRAW_EVERY_MS || now - pg.t_swap < 300) return;   /* never over a picture the game just showed */
    SDL_Window *w = hle_screen_gl_window();
    if (!w || !SDL_GL_GetCurrentContext()) return;
    overlay_draw(w, now, 1);
    pg.t_draw = SDL_GetTicks();
}

/* the file write: bytes into lines (CR and LF both end one) */
void em4_progress_write(const char *buf, uint32_t n) {
    if (pg.off) return;
    for (uint32_t i = 0; i < n; i++) {
        if (buf[i] == '\r' || buf[i] == '\n') {
            pg.part[pg.part_n] = 0;
            if (pg.part_n) em4_progress_line(pg.part);
            pg.part_n = 0;
        } else if (pg.part_n < (int)sizeof pg.part - 1) pg.part[pg.part_n++] = buf[i];
    }
}

/* a SwapBuffers of the game's own. A phase is over once the game swaps
 * REG_SWAPS times within REG_MS; a loading picture it redraws once or twice a
 * second is no end. */
void em4_progress_swap(void) {
    if (pg.off) return;
    uint32_t now = SDL_GetTicks();
    pg.t_swap = now;
    uint32_t oldest = pg.ring[pg.pos];
    pg.ring[pg.pos] = now, pg.pos = (pg.pos + 1) % REG_SWAPS;
    if (!pg.loading) return;
    if (oldest && now - oldest <= REG_MS) {
        pg.loading = 0, pg.shown = 0;
        if (pg.lines && now - pg.t_start >= MIN_PHASE_MS) phase_store(pg.key, pg.lines);
    } else pg.shown = 1;
}

/* opengl32.c asks before each game present: bit 0 look at the picture (copy it if not black; at most 4 a
 * second), bit 1 loading: a black one is swapped for the copy */
int em4_progress_snap_due(void) {
    static uint32_t last;
    if (pg.off) return 0;
    uint32_t now = SDL_GetTicks();
    if (pg.loading && pg.ever) return 3;                 /* every swap while loading: black ones are replaced */
    if (now - last < 250) return 0;
    last = now;
    return 1;
}
/* opengl32.c frame limiter: a load is running (and a first picture is up) - do not slow its presents down */
int em4_progress_loading(void) { return pg.cover || (!pg.off && pg.loading && pg.ever); }
/* the game presented a picture that is not black: from now on only the strip, never a screen of ours */
void em4_progress_picture(void) { pg.ever = 1; }

/* before the game's present into the window (FB 0 bound): the strip over its picture */
void em4_progress_bar(void *window) {
    if (pg.cover) {                                      /* the whole picture: the player never sees the menu */
        overlay_draw((SDL_Window *)window, SDL_GetTicks(), 2);
        pg.cover_draws++;
        return;
    }
    if (pg.menu && !pg.loading && !pg.off) {             /* main menu, not a load: the version in the corner */
        overlay_draw((SDL_Window *)window, SDL_GetTicks(), 3);
        return;
    }
    if (pg.off || !pg.loading || !pg.ever) return;
    uint32_t now = SDL_GetTicks();
    if (now - pg.t_start < BAR_AFTER_MS) return;
    overlay_draw((SDL_Window *)window, now, 0);
}

/* em4_script.c "cover on <title>" / "cover off" (ok: the cover ended as planned - its line count becomes the
 * 100 % of the next time). Painting starts with the next present or logged line. */
void em4_progress_cover(int on, const char *title, int ok) {
    uint32_t now = SDL_GetTicks();
    if (on) {
        if (!g_loaded) phases_load();
        const char *mod = getenv("EM4_MOD");
        if (!pg.init) pg.init = 1, pg.off = env_on("EM4_NOPROGRESS"), pg.details = env_on("EM4_PROGRESS_DETAILS");
        char key[96];                                     /* "<key> | <name>": the key keeps the remembered total */
        snprintf(key, sizeof key, "%s", title ? title : "");
        char *bar = strchr(key, '|'), *name = key;
        if (bar) {
            name = bar + 1;
            while (*name == ' ') name++;
            *bar = 0;
            while (bar > key && bar[-1] == ' ') *--bar = 0;
        }
        snprintf(pg.cover_title, sizeof pg.cover_title, "%s", name);
        snprintf(pg.cover_key, sizeof pg.cover_key, "%s|cover|%.90s", mod ? mod : "", key);
        pg.cover_lines = 0, pg.cover_t0 = now, pg.cover_draws = 0;
        snprintf(pg.step, sizeof pg.step, "%s", "");
        pg.cover = 1;
        hle_dsound_set_master(0.0f);                     /* intro, menu music: not heard under the cover */
        fprintf(stderr, "[progress] cover on (%s, key %s), last time %u lines, sound muted\n", pg.cover_title, pg.cover_key,
                phase_known(pg.cover_key));
        return;
    }
    if (!pg.cover) return;
    pg.cover = 0;
    pg.loading = 0;                                      /* a phase begun under the cover is over with it */
    hle_dsound_set_master(1.0f);
    if (ok && pg.cover_lines) phase_store(pg.cover_key, pg.cover_lines);
    fprintf(stderr, "[progress] cover off after %.1f s: %u lines, %u game presents painted over%s\n",
            (now - pg.cover_t0) / 1000.0, pg.cover_lines, pg.cover_draws, ok ? "" : " (aborted)");
    if (em4_texcache_report) em4_texcache_report("Ladeende");
}
int em4_progress_covered(void) { return pg.cover; }
