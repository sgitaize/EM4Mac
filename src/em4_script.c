/*
 * em4_script.c - scripted input for runs nobody watches (EM4_SCRIPT=file).
 * One command a line, run in order on the game's thread from the pump hook:
 *
 *   wait <ms>        pause
 *   base <w> <h>     from here on, move's x,y are in a w x h grid (the screen the coordinates were
 *                    measured on), converted to the game's real resolution (r_xres x r_yres)
 *   move <x> <y> [anchor]
 *                    put the cursor at x,y (game pixels, or base grid): DirectInput gets a
 *                    jump to the corner and back out, the window WM_MOUSEMOVE. With a base the
 *                    anchor says how the point follows the real size: scale (proportional, default),
 *                    center (offset from the middle of the screen stays in pixels), topleft,
 *                    topright, bottomleft, bottomright (offset from that corner stays in pixels),
 *                    centertop / centerbottom (x from the centre, y from that edge),
 *                    left / right (x from that edge, y proportional)
 *   lockinput on|off the player's real mouse and keyboard are dropped while on; off at script end
 *   down | up        left button
 *   click            down, 120 ms, up
 *   rclick           the right button, the same
 *   key <dik>        a key (DIK code, hex) down, 120 ms, up
 *   keydown <dik> | keyup <dik>
 *                    hold / release a key (DIK, hex): DirectInput state, GetAsyncKeyState and WM_KEYDOWN/UP,
 *                    e.g. "keydown 1d" (left Ctrl, Input::LCtrlPressed), 9d right Ctrl, 2a/36 Shift, 38/b8 Alt;
 *                    clicks meanwhile carry MK_CONTROL/MK_SHIFT. Held keys are released at script end
 *   type <text>      the text as keys (DirectInput state + WM_KEYDOWN, i.e. what a real key press does; US layout: letters, digits, space, . : - _ /,
 *                    capitals and : _ with Shift), 80 ms down + 80 ms up each; "\n" in the text = Enter
 *   log <text>       a line on stderr
 *   waitlog <text> [timeout_ms]
 *                    wait until a line containing <text> (case-insensitive) shows up in the
 *                    game's logfile.txt ($EM4_USER, default ~/Library/Application Support/
 *                    em4-recomp; CR line ends), read incrementally from the offset at start,
 *                    polled at most every 200 ms. On timeout (default 600000) a line on
 *                    stderr and on with the script. The text may be several words.
 *   keyuntil <dik> <interval_ms> <text> [timeout_ms]
 *                    press the key every interval until a logfile.txt line holds <text>
 *                    (Esc through the start videos until the first "Loading gamma ramp"; the log is
 *                    checked before each press, on the game's own thread, so no press follows the line)
 *   shot <abs.ppm>   save the next presented game frame as PPM (HLE_GLSHOT's writer)
 *   melden           what Cmd+B does: picture + GL trace of one frame to ~/Library/Logs/em4-recomp/Meldungen
 *   mark <name>      "[script] mark <name> t=<s since script start>" on stderr, for timing
 *   close            what Cmd+Q / the window's close button does (SDL_QUIT: WM_CLOSE to the game's window)
 *   cover on [title] | cover off
 *                    loading screen over everything the game presents (em4_progress.c), e.g. for a start
 *                    through the menu the player should not see; "off" also remembers the line count for
 *                    the percent next time. Still on when the script ends (or aborts): off then
 *   console <text>   run <text> as an Em4 console command, on the game's thread, now (Em4.exe: console
 *                    0x4799F0, execute 0x73C2D0); e.g. "console freeplay" starts the endless free play of
 *                    the mod's mod:Maps/freeplay.e4m, as the menu does. The script waits meanwhile (a map load
 *                    runs inside the call; the pump hook does not step the script while it runs)
 *   poke8 <va> <value> | peek8 <va>
 *                    write / log (stderr) one byte of guest memory (hex VA, value hex), on the game's thread;
 *                    e.g. "poke8 B89704 1": Em4's map choice in the free play menu (1 = the mod's freeplay.e4m with
 *                    fp_params_endless.xml / freeplaybase.xml, as Singleplayer > Bieberfelde sets it; 0 = the _d files)
 *   try <n> <timeout_ms> <text> ... end
 *                    run the lines up to "end", then wait for a logfile.txt line holding <text>; none within
 *                    the timeout: run them again, at most n times in all, then it counts as a timeout
 *   onfail abort | continue
 *                    what a timeout of waitlog/keyuntil/try does: continue (default) goes on with the next
 *                    line, abort ends the script (input free, cover off, "[script] ABORT" on stderr)
 *   quit             end the process
 *
 * '#' starts a comment.
 */
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <strings.h>
#include <time.h>
#include <sys/stat.h>
#include "win32hle.h"
#ifndef __EMSCRIPTEN__
#include <SDL2/SDL.h>
#endif
void hle_screen_fullscreen(int on);                   /* screen.c (Alt+Enter) */

/* EM4_SCRIPT_NOWM: DirectInput only, no window messages (which one the game reads) */
static int g_nowm;
#define hle_input_mouse(m, x, y) do { if (!g_nowm) hle_input_mouse(m, x, y); } while (0)

#define WM_MOUSEMOVE   0x0200
#define WM_LBUTTONDOWN 0x0201
#define WM_LBUTTONUP   0x0202
#define WM_RBUTTONDOWN 0x0204
#define WM_RBUTTONUP   0x0205

static char **g_lines;
static int g_n, g_at;
static uint32_t g_next;
static int g_x, g_y, g_buttons;
static int g_base_w, g_base_h, g_done;
static int g_ku_dik = -1;                 /* keyuntil: the key being pressed while waiting, -1 none */
static uint32_t g_ku_next, g_ku_interval;

/* base grid point -> game pixels, by anchor */
static void base_to_game(int x, int y, const char *anchor, int *ox, int *oy) {
    int W, H;
    *ox = x, *oy = y;
    if (g_base_w <= 0 || g_base_h <= 0) return;
    if (!hle_screen_game_size(&W, &H)) {
        fprintf(stderr, "[script] base: game size not known yet, move taken as is\n");
        return;
    }
    int sx = (int)((long long)x * W / g_base_w), sy = (int)((long long)y * H / g_base_h);   /* scale */
    int cx = W / 2 + (x - g_base_w / 2), cy = H / 2 + (y - g_base_h / 2);
    int rx = W - (g_base_w - x), by = H - (g_base_h - y);
    if (!anchor[0] || !strcmp(anchor, "scale")) *ox = sx, *oy = sy;
    else if (!strcmp(anchor, "center")) *ox = cx, *oy = cy;
    else if (!strcmp(anchor, "topleft")) *ox = x, *oy = y;
    else if (!strcmp(anchor, "topright")) *ox = rx, *oy = y;
    else if (!strcmp(anchor, "bottomleft")) *ox = x, *oy = by;
    else if (!strcmp(anchor, "bottomright")) *ox = rx, *oy = by;
    else if (!strcmp(anchor, "centertop")) *ox = cx, *oy = y;
    else if (!strcmp(anchor, "centerbottom")) *ox = cx, *oy = by;
    else if (!strcmp(anchor, "left")) *ox = x, *oy = sy;
    else if (!strcmp(anchor, "right")) *ox = rx, *oy = sy;
    else fprintf(stderr, "[script] unknown anchor '%s', scale taken\n", anchor), *ox = sx, *oy = sy;
    if (*ox < 0) *ox = 0;
    if (*oy < 0) *oy = 0;
    if (*ox >= W) *ox = W - 1;
    if (*oy >= H) *oy = H - 1;
}
static int g_release_key = -1, g_release_buttons = -1, g_pending_move;

/* ---- type: ASCII -> DIK (+ Shift) ---- */
static char *g_type;
static int g_type_i, g_type_phase, g_type_dik, g_type_shift, g_type_vk;
/* the Windows virtual key for a character, as screen.c's SDL path would send it (WM_KEYDOWN -> TranslateMessage -> WM_CHAR) */
static int vk_of(int c) {
    if (c >= 'a' && c <= 'z') return c - 32;
    if (c >= 'A' && c <= 'Z') return c;
    if (c >= '0' && c <= '9') return c;
    switch (c) {
    case ' ': return 0x20;
    case '.': return 0xBE;
    case ',': return 0xBC;
    case '-': case '_': return 0xBD;
    case ':': return 0xBA;
    case '/': return 0xBF;
    case '\n': return 0x0D;
    default: return 0;
    }
}
/* DIK -> virtual key for keydown/keyup: the modifiers by side, and the common keys */
static int dik_vk(int dik) {
    static const char *r1 = "QWERTYUIOP", *r2 = "ASDFGHJKL", *r3 = "ZXCVBNM";
    if (dik >= 0x10 && dik <= 0x19) return r1[dik - 0x10];
    if (dik >= 0x1E && dik <= 0x26) return r2[dik - 0x1E];
    if (dik >= 0x2C && dik <= 0x32) return r3[dik - 0x2C];
    if (dik >= 0x02 && dik <= 0x0A) return '1' + dik - 0x02;
    if (dik >= 0x3B && dik <= 0x44) return 0x70 + dik - 0x3B;   /* F1..F10 */
    switch (dik) {
    case 0x1D: return 0xA2; case 0x9D: return 0xA3;              /* Ctrl */
    case 0x2A: return 0xA0; case 0x36: return 0xA1;              /* Shift */
    case 0x38: return 0xA4; case 0xB8: return 0xA5;              /* Alt */
    case 0x0B: return '0'; case 0x01: return 0x1B; case 0x1C: return 0x0D; case 0x39: return 0x20;
    case 0x0F: return 0x09; case 0x0E: return 0x08; case 0x57: return 0x7A; case 0x58: return 0x7B;
    case 0xC8: return 0x26; case 0xD0: return 0x28; case 0xCB: return 0x25; case 0xCD: return 0x27;
    case 0xC7: return 0x24; case 0xCF: return 0x23; case 0xC9: return 0x21; case 0xD1: return 0x22;
    case 0xD2: return 0x2D; case 0xD3: return 0x2E;
    default: return 0;
    }
}
static uint8_t g_held[256];               /* keydown: keys a script holds, released at its end */
static void hold_key(int dik, int down) {
    int vk = dik_vk(dik);
    if (dik <= 0 || dik > 255) return;
    hle_dinput_inject_key(dik, down);
    if (vk) hle_input_key(down, (uint32_t)vk, (uint32_t)((dik & 0x7F) | (dik & 0x80 ? 0x100 : 0)));
    g_held[dik] = (uint8_t)down;
}

static int dik_of(int c, int *shift) {
    static const char *r1 = "qwertyuiop", *r2 = "asdfghjkl", *r3 = "zxcvbnm";
    static const int b1 = 0x10, b2 = 0x1E, b3 = 0x2C;
    const char *p;
    *shift = 0;
    if (c >= 'A' && c <= 'Z') { *shift = 1; c += 32; }
    if (c >= 'a' && c <= 'z') {
        if ((p = strchr(r1, c))) return b1 + (int)(p - r1);
        if ((p = strchr(r2, c))) return b2 + (int)(p - r2);
        p = strchr(r3, c); return b3 + (int)(p - r3);
    }
    if (c >= '1' && c <= '9') return 0x02 + c - '1';
    switch (c) {
    case '0': return 0x0B;
    case ' ': return 0x39;
    case '.': return 0x34;
    case ',': return 0x33;
    case '-': return 0x0C;
    case '_': *shift = 1; return 0x0C;
    case ':': *shift = 1; return 0x27;
    case '/': return 0x35;
    case '\n': return 0x1C;
    default: return 0;
    }
}

static double t_now(void) {
    struct timespec ts;
    clock_gettime(CLOCK_MONOTONIC, &ts);
    return ts.tv_sec + ts.tv_nsec * 1e-9;
}
static double g_t0;

void em4_progress_cover(int on, const char *title, int ok);
static int g_onfail_abort, g_busy;
/* try ... end */
static int g_try_start = -1, g_try_left, g_try_waiting;
static long g_try_tmo;
static char g_try_text[256];

/* ---- waitlog: tail logfile.txt ---- */
static char g_logpath[1024];
static off_t g_logpos = -1;            /* bytes consumed so far */
static char g_pend[1024];              /* unfinished last line */
static size_t g_pend_n;
static int g_waiting;
static char g_needle[256];
static uint32_t g_wait_deadline, g_wait_poll;

static int line_has(const char *l) { return strcasestr(l, g_needle) != NULL; }

/* read what was appended since the last call; 1 when a complete line holds the needle */
static int log_poll(void) {
    struct stat st;
    if (stat(g_logpath, &st) != 0) return 0;
    if (g_logpos < 0) g_logpos = 0;
    if (st.st_size < g_logpos) g_logpos = 0, g_pend_n = 0;     /* game restarted the file */
    if (st.st_size == g_logpos) return 0;
    FILE *f = fopen(g_logpath, "rb");
    if (!f) return 0;
    fseeko(f, g_logpos, SEEK_SET);
    char buf[4096];
    size_t n;
    int hit = 0;
    off_t base = g_logpos;
    while (!hit && (n = fread(buf, 1, sizeof buf, f)) > 0) {
        for (size_t i = 0; i < n && !hit; i++) {
            char c = buf[i];
            if (c == '\r' || c == '\n') {
                g_pend[g_pend_n] = 0;
                if (g_pend_n && line_has(g_pend)) hit = 1;
                g_pend_n = 0;
            } else if (g_pend_n < sizeof g_pend - 1) g_pend[g_pend_n++] = c;
            g_logpos = base + (off_t)i + 1;      /* a hit leaves the rest for the next waitlog */
        }
        base += (off_t)n;
        if (!hit) g_logpos = base;
    }
    fclose(f);
    return hit;
}

static void step(void) {
    if (g_busy) return;                                  /* a console command runs (and pumps messages) */
    uint32_t now = hle_ticks_ms();
    if (now < g_next) return;
    if (g_waiting) {
        if (g_ku_dik >= 0 && g_release_key >= 0) { hle_dinput_inject_key(g_release_key, 0); g_release_key = -1; }
        if ((int32_t)(now - g_wait_poll) < 0) return;
        g_wait_poll = now + 200;
        if (log_poll()) {
            fprintf(stderr, "[script] waitlog hit: %s (t=%.1f)\n", g_needle, t_now() - g_t0);
            g_waiting = 0; g_ku_dik = -1;
            if (g_try_waiting) g_try_waiting = 0, g_try_start = -1;
        }
        else if ((int32_t)(now - g_wait_deadline) >= 0) {
            g_waiting = 0, g_ku_dik = -1;
            if (g_try_waiting && g_try_left > 0) {          /* try: the block once more */
                fprintf(stderr, "[script] try: no '%s' (t=%.1f), again (%d left)\n", g_needle, t_now() - g_t0, g_try_left);
                g_try_left--, g_at = g_try_start, g_try_waiting = 0;
                return;
            }
            fprintf(stderr, "[script] waitlog TIMEOUT: %s (t=%.1f)\n", g_needle, t_now() - g_t0);
            g_try_waiting = 0, g_try_start = -1;
            if (g_onfail_abort) { fprintf(stderr, "[script] ABORT t=%.1f\n", t_now() - g_t0); g_at = g_n; return; }
        } else {
            if (g_ku_dik >= 0 && (int32_t)(now - g_ku_next) >= 0) {
                hle_dinput_inject_key(g_ku_dik, 1);
                g_release_key = g_ku_dik;
                g_ku_next = now + g_ku_interval;
                g_next = now + 120;
                g_wait_poll = now;
            }
            return;
        }
    }
    if (g_type) {
        if (g_type_phase == 0) {
            int c = (unsigned char)g_type[g_type_i];
            if (c == '\\' && g_type[g_type_i + 1] == 'n') c = '\n', g_type_i++;
            if (!c) { free(g_type); g_type = NULL; g_next = now + 100; return; }
            g_type_dik = dik_of(c, &g_type_shift);
            g_type_vk = vk_of(c);
            if (g_type_dik) {
                if (g_type_shift) { hle_dinput_inject_key(0x2A, 1); hle_input_key(1, 0xA0, 0x2A); }
                hle_dinput_inject_key(g_type_dik, 1);
                if (g_type_vk) hle_input_key(1, (uint32_t)g_type_vk, (uint32_t)g_type_dik);
            }
            g_type_phase = 1, g_next = now + 80;
        } else {
            if (g_type_dik) {
                if (g_type_vk) hle_input_key(0, (uint32_t)g_type_vk, (uint32_t)g_type_dik);
                hle_dinput_inject_key(g_type_dik, 0);
                if (g_type_shift) { hle_input_key(0, 0xA0, 0x2A); hle_dinput_inject_key(0x2A, 0); }
            }
            g_type_i++, g_type_phase = 0, g_next = now + 80;
        }
        return;
    }
    if (g_pending_move) {
        g_pending_move = 0;
        hle_dinput_inject_mouse(g_x, g_y, g_buttons);
        hle_input_mouse(WM_MOUSEMOVE, g_x, g_y);
        g_next = now + 100;
        return;
    }
    if (g_release_key >= 0) { hle_dinput_inject_key(g_release_key, 0); g_release_key = -1; }
    if (g_release_buttons >= 0) {
        int was = g_buttons;
        g_buttons = g_release_buttons, g_release_buttons = -1;
        hle_dinput_inject_mouse(0, 0, g_buttons);
        if ((was & 1) && !(g_buttons & 1)) hle_input_mouse(WM_LBUTTONUP, g_x, g_y);
        if ((was & 2) && !(g_buttons & 2)) hle_input_mouse(WM_RBUTTONUP, g_x, g_y);
    }
    while (g_at < g_n) {
        char cmd[16] = "", rest[256] = "";
        const char *l = g_lines[g_at++];
        if (sscanf(l, "%15s %255[^\n]", cmd, rest) < 1 || cmd[0] == '#') continue;
        if (!strcmp(cmd, "wait")) { g_next = now + (uint32_t)atoi(rest); return; }
        if (!strcmp(cmd, "move")) {
            int x = 0, y = 0;
            char anchor[32] = "";
            sscanf(rest, "%d %d %31s", &x, &y, anchor);
            base_to_game(x, y, anchor, &x, &y);
            hle_dinput_inject_mouse(-100000, -100000, g_buttons);      /* to the corner, wherever the game had it */
            g_x = x, g_y = y, g_pending_move = 1;                      /* then out, on a later read */
            g_next = now + 100;
            return;
        }
        if (!strcmp(cmd, "base")) { g_base_w = atoi(rest); const char *sp = strchr(rest, ' '); g_base_h = sp ? atoi(sp) : 0; continue; }
        if (!strcmp(cmd, "lockinput")) {
            hle_input_locked = !strncmp(rest, "on", 2) || rest[0] == '1';
            fprintf(stderr, "[script] input %s t=%.1f\n", hle_input_locked ? "locked" : "free", t_now() - g_t0);
            continue;
        }
        if (!strcmp(cmd, "down")) { g_buttons |= 1; hle_dinput_inject_mouse(0, 0, g_buttons); hle_input_mouse(WM_LBUTTONDOWN, g_x, g_y); continue; }
        if (!strcmp(cmd, "up")) { g_buttons &= ~1; hle_dinput_inject_mouse(0, 0, g_buttons); hle_input_mouse(WM_LBUTTONUP, g_x, g_y); continue; }
        if (!strcmp(cmd, "click") || !strcmp(cmd, "rclick")) {
            int bit = cmd[0] == 'r' ? 2 : 1;
            g_release_buttons = g_buttons;
            g_buttons |= bit;
            hle_dinput_inject_mouse(0, 0, g_buttons);
            hle_input_mouse(bit == 1 ? WM_LBUTTONDOWN : WM_RBUTTONDOWN, g_x, g_y);
            g_next = now + 120;
            return;
        }
        if (!strcmp(cmd, "key")) {
            int dik = (int)strtol(rest, NULL, 16);
            hle_dinput_inject_key(dik, 1);
            g_release_key = dik;
            g_next = now + 120;
            return;
        }
        if (!strcmp(cmd, "keydown") || !strcmp(cmd, "keyup")) { hold_key((int)strtol(rest, NULL, 16), cmd[3] == 'd'); continue; }
        if (!strcmp(cmd, "type")) {
            char *e = rest + strlen(rest);
            while (e > rest && (e[-1] == '\r' || e[-1] == '\n')) *--e = 0;     /* spaces inside/at the end belong to the text */
            free(g_type);
            g_type = strdup(rest), g_type_i = 0, g_type_phase = 0;
            g_next = now;
            return;
        }
        if (!strcmp(cmd, "log")) { fprintf(stderr, "[script] %s\n", rest); continue; }
        if (!strcmp(cmd, "waitlog")) {
            char *e = rest + strlen(rest);
            while (e > rest && (e[-1] == ' ' || e[-1] == '\t' || e[-1] == '\r')) *--e = 0;
            long tmo = 600000;
            char *sp = strrchr(rest, ' ');                       /* optional trailing number = timeout */
            if (sp && sp[1] && strspn(sp + 1, "0123456789") == strlen(sp + 1)) { tmo = atol(sp + 1); *sp = 0; }
            snprintf(g_needle, sizeof g_needle, "%s", rest);
            if (g_logpos < 0) g_logpos = 0;
            g_waiting = 1;
            g_wait_poll = now;
            g_wait_deadline = now + (uint32_t)tmo;
            fprintf(stderr, "[script] waitlog '%s' (timeout %ld ms) t=%.1f\n", g_needle, tmo, t_now() - g_t0);
            return;
        }
        if (!strcmp(cmd, "keyuntil")) {
            int dik = 0, iv = 1000;
            char text[256] = "";
            long tmo = 600000;
            int n = sscanf(rest, "%x %d %255[^\n]", &dik, &iv, text);
            if (n < 3) { fprintf(stderr, "[script] keyuntil: <dik> <interval_ms> <text> [timeout_ms]\n"); continue; }
            char *e = text + strlen(text);
            while (e > text && (e[-1] == ' ' || e[-1] == '\t' || e[-1] == '\r')) *--e = 0;
            char *sp = strrchr(text, ' ');
            if (sp && sp[1] && strspn(sp + 1, "0123456789") == strlen(sp + 1)) { tmo = atol(sp + 1); *sp = 0; }
            snprintf(g_needle, sizeof g_needle, "%s", text);
            if (g_logpos < 0) g_logpos = 0;
            g_ku_dik = dik, g_ku_interval = (uint32_t)(iv > 200 ? iv : 200), g_ku_next = now;
            g_waiting = 1, g_wait_poll = now, g_wait_deadline = now + (uint32_t)tmo;
            fprintf(stderr, "[script] keyuntil %02X every %d ms until '%s' (timeout %ld ms) t=%.1f\n", dik, iv, g_needle, tmo, t_now() - g_t0);
            return;
        }
        if (!strcmp(cmd, "melden")) { hle_gl_report(); g_next = now + 500; return; }   /* = Cmd+B */
        if (!strcmp(cmd, "shot")) { char *e = rest + strlen(rest); while (e > rest && (e[-1] == '\r' || e[-1] == ' ')) *--e = 0; hle_gl_request_shot(rest); g_next = now + 300; return; }
        if (!strcmp(cmd, "mark")) { char *e = rest + strlen(rest); while (e > rest && (e[-1] == '\r' || e[-1] == ' ')) *--e = 0; fprintf(stderr, "[script] mark %s t=%.1f\n", rest, t_now() - g_t0); continue; }
        if (!strcmp(cmd, "fullscreen")) { hle_screen_fullscreen(atoi(rest)); fprintf(stderr, "[script] fullscreen %d\n", atoi(rest)); g_next = now + 500; return; }
#ifndef __EMSCRIPTEN__
        if (!strcmp(cmd, "winsize")) {                   /* winsize W H: the game window's size in points (tests, docs/SPARSAM.md C) */
            const char *sp = strchr(rest, ' ');
            if (hle_screen_gl_window()) SDL_SetWindowSize(hle_screen_gl_window(), atoi(rest), sp ? atoi(sp) : atoi(rest));
            fprintf(stderr, "[script] winsize %s\n", rest);
            g_next = now + 500; return;
        }
#endif
        if (!strcmp(cmd, "cover")) {
            char *e = rest + strlen(rest); while (e > rest && (e[-1] == '\r' || e[-1] == ' ')) *--e = 0;
            if (!strncmp(rest, "on", 2)) { const char *t = rest + 2; while (*t == ' ') t++; em4_progress_cover(1, t, 0); }
            else em4_progress_cover(0, NULL, 1);
            continue;
        }
        if (!strcmp(cmd, "poke8") || !strcmp(cmd, "peek8")) {
            unsigned va = 0, v = 0;
            int n = sscanf(rest, "%x %x", &va, &v);
            if (n < 1 || va < 0x10000u || (cmd[1] == 'o' && n < 2)) { fprintf(stderr, "[script] %s: bad args '%s'\n", cmd, rest); continue; }
            uint8_t *b = (uint8_t *)hle_ptr(va);
            if (cmd[1] == 'o') { fprintf(stderr, "[script] poke8 %08X: %02X -> %02X\n", va, *b, v & 0xFF); *b = (uint8_t)v; }
            else fprintf(stderr, "[script] peek8 %08X = %02X t=%.1f\n", va, *b, t_now() - g_t0);
            continue;
        }
        if (!strcmp(cmd, "onfail")) { g_onfail_abort = !strncmp(rest, "abort", 5); continue; }
        if (!strcmp(cmd, "console")) {
            char *e = rest + strlen(rest); while (e > rest && (e[-1] == '\r' || e[-1] == ' ')) *--e = 0;
            fprintf(stderr, "[script] console '%s' t=%.1f\n", rest, t_now() - g_t0);
            uint32_t esp0 = g_esp, buf = (g_esp - 1024u) & ~15u;   /* the text below the guest's stack, unused room */
            snprintf((char *)hle_ptr(buf), 256, "%s", rest);
            g_esp = buf - 64u;
            g_busy = 1;
            uint32_t con = hle_call_guest(0x004799F0u, 0, NULL);   /* the console (made on first use) */
            uint32_t ok = 0;
            if (con) { g_ecx = con; ok = hle_call_guest(0x0073C2D0u, 1, &buf) & 0xFF; }   /* thiscall execute(text) */
            g_busy = 0;
            g_esp = esp0;
            fprintf(stderr, "[script] console '%s' -> %u t=%.1f\n", rest, ok, t_now() - g_t0);
            g_next = hle_ticks_ms() + 100;
            return;
        }
        if (!strcmp(cmd, "try")) {
            int n = 1; long tmo = 60000; char text[256] = "";
            if (sscanf(rest, "%d %ld %255[^\n]", &n, &tmo, text) < 3) { fprintf(stderr, "[script] try: <n> <timeout_ms> <text>\n"); continue; }
            char *e = text + strlen(text); while (e > text && (e[-1] == '\r' || e[-1] == ' ')) *--e = 0;
            snprintf(g_try_text, sizeof g_try_text, "%s", text);
            g_try_start = g_at, g_try_left = n - 1, g_try_tmo = tmo, g_try_waiting = 0;
            continue;
        }
        if (!strcmp(cmd, "end")) {
            if (g_try_start < 0) continue;
            snprintf(g_needle, sizeof g_needle, "%s", g_try_text);
            if (g_logpos < 0) g_logpos = 0;
            g_waiting = 1, g_try_waiting = 1, g_wait_poll = now, g_wait_deadline = now + (uint32_t)g_try_tmo;
            fprintf(stderr, "[script] try: waiting for '%s' (timeout %ld ms) t=%.1f\n", g_needle, g_try_tmo, t_now() - g_t0);
            return;
        }
        if (!strcmp(cmd, "close")) { SDL_Event q; SDL_zero(q); q.type = SDL_QUIT; SDL_PushEvent(&q); fprintf(stderr, "[script] close\n"); continue; }
        if (!strcmp(cmd, "quit")) { fprintf(stderr, "[script] quit\n"); hle_exit(0); }   /* the way ExitProcess goes (closes in order) */
        fprintf(stderr, "[script] unknown: %s\n", l);
    }
    if (!g_done) {                                       /* the script ran out: the player has the input back */
        g_done = 1;
        for (int d = 1; d < 256; d++) if (g_held[d]) hold_key(d, 0);
        if (hle_input_locked) fprintf(stderr, "[script] end, input free t=%.1f\n", t_now() - g_t0);
        hle_input_locked = 0;
        em4_progress_cover(0, NULL, 0);                  /* a cover still on: the script did not get there */
    }
}

static void (*g_inner)(void);
static void pump(void) {
    if (g_inner) g_inner();
    step();
}

/* Load the script and run it from the pump hook, after the host's own
 * (screen.c's), which is installed first. */
void em4_script_start(const char *path, void (*inner_pump)(void)) {
    FILE *f = fopen(path, "r");
    if (!f) { perror(path); return; }
    char line[512];
    while (fgets(line, sizeof line, f)) {
        g_lines = realloc(g_lines, sizeof *g_lines * (size_t)(g_n + 1));
        g_lines[g_n++] = strdup(line);
    }
    fclose(f);
    g_inner = inner_pump;
    g_t0 = t_now();
    for (int i = 0; i < g_n; i++) {                      /* a leading "cover on": now, before the game draws a first frame */
        const char *l = g_lines[i] + strspn(g_lines[i], " \t");
        if (!*l || *l == '#' || *l == '\r' || *l == '\n') continue;
        if (!strncmp(l, "cover on", 8)) {
            char t[128];
            snprintf(t, sizeof t, "%s", l + 8 + strspn(l + 8, " \t"));
            t[strcspn(t, "\r\n")] = 0;
            em4_progress_cover(1, t, 0);
            g_lines[i][0] = '#';
        }
        break;
    }
    {   /* start offset of logfile.txt: lines already there do not count */
        const char *u = getenv("EM4_USER"), *h = getenv("HOME");
        if (u && *u) snprintf(g_logpath, sizeof g_logpath, "%s/logfile.txt", u);
        else snprintf(g_logpath, sizeof g_logpath, "%s/Library/Application Support/em4-recomp/logfile.txt", h ? h : ".");
        struct stat st;
        g_logpos = stat(g_logpath, &st) == 0 ? st.st_size : 0;
    }
    g_nowm = getenv("EM4_SCRIPT_NOWM") != NULL;
    hle_set_pump_hook(pump);
    fprintf(stderr, "[script] %s: %d lines\n", path, g_n);
}
