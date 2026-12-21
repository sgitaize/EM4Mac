/*
 * main.c - em4-recomp host: maps Em4.exe and the DLLs it imports that are
 * lifted with it, binds every import (first to a lifted DLL's export, then to
 * a win32hle shim, else to a self-naming stub), runs the DLLs' entry points
 * and then Em4.exe's.
 *
 * Game folder: $EM4_GAME, else <user>/game-path, else ~/Games/Emergency4. It becomes drive C: and the
 * current directory. A DLL whose preferred base collides is lifted and mapped
 * from a rebased copy ($EM4_BUILD/dlls, tools/rebase_pe.py); the guest still
 * sees it under its name in the game folder.
 */
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <strings.h>
#include <unistd.h>
#include <sys/stat.h>
#include <sys/resource.h>
#ifdef __APPLE__
#include <CoreFoundation/CoreFoundation.h>
#endif
#include "win32hle.h"
#include "pe_loader.h"
#include "host.h"

extern const win32hle_shim em4_shims[];
extern const win32hle_shim em4_wide[];
void em4_fastcrt_register(void);
uint32_t em4_fastcrt_resolve(const char *name);

/* In load order: each one's imports are already mapped when its entry runs. */
static const struct { const char *name; int rebased; } k_dlls[] = {
    { "msvcr71.dll",  0 },
    { "msvcp71.dll",  0 },
    { "vBase71.dll",  1 },
    { "vision71.dll", 0 },
};
#define NDLL (int)(sizeof k_dlls / sizeof k_dlls[0])

static pe_image g_dll[NDLL];

typedef struct {
    uint32_t Characteristics, TimeDateStamp;
    uint16_t MajorVersion, MinorVersion;
    uint32_t Name, Base, NumberOfFunctions, NumberOfNames;
    uint32_t AddressOfFunctions, AddressOfNames, AddressOfNameOrdinals;
} pe_export_dir;

static uint32_t resolve(const char *name);

/* An export's VA, following a forwarder ("DLL.func") through resolve(). */
static uint32_t export_va(uint32_t base, uint32_t dir_rva, uint32_t dir_size, uint32_t rva) {
    if (!rva) return 0;
    if (rva >= dir_rva && rva < dir_rva + dir_size) {
        const char *fwd = (const char *)hle_ptr(base + rva);
        const char *dot = strchr(fwd, '.');
        return dot ? resolve(dot + 1) : 0;
    }
    return base + rva;
}

static const pe_export_dir *exports(uint32_t base, uint32_t *rva, uint32_t *size) {
    const uint8_t *h = hle_ptr(base);
    uint32_t nt = *(const uint32_t *)(h + 0x3C);
    *rva  = *(const uint32_t *)(h + nt + 24 + 96);
    *size = *(const uint32_t *)(h + nt + 24 + 100);
    return *rva ? (const pe_export_dir *)hle_ptr(base + *rva) : NULL;
}

static uint32_t by_name(uint32_t base, const char *name) {
    uint32_t drva, dsize;
    const pe_export_dir *e = exports(base, &drva, &dsize);
    if (!e) return 0;
    const uint32_t *names = hle_ptr(base + e->AddressOfNames);
    const uint16_t *ords  = hle_ptr(base + e->AddressOfNameOrdinals);
    const uint32_t *funcs = hle_ptr(base + e->AddressOfFunctions);
    uint32_t lo = 0, hi = e->NumberOfNames;            /* names are sorted */
    while (lo < hi) {
        uint32_t mid = lo + (hi - lo) / 2;
        int c = strcmp(name, (const char *)hle_ptr(base + names[mid]));
        if (!c) return export_va(base, drva, dsize, funcs[ords[mid]]);
        if (c < 0) hi = mid; else lo = mid + 1;
    }
    return 0;
}

static uint32_t by_ordinal(uint32_t base, uint32_t ord) {
    uint32_t drva, dsize;
    const pe_export_dir *e = exports(base, &drva, &dsize);
    if (!e || ord < e->Base || ord - e->Base >= e->NumberOfFunctions) return 0;
    const uint32_t *funcs = hle_ptr(base + e->AddressOfFunctions);
    return export_va(base, drva, dsize, funcs[ord - e->Base]);
}

/* pe_bind hands a name, or "dll#N" (lower case) for an import by ordinal. */
static uint32_t resolve(const char *name) {
    const char *hash = strchr(name, '#');
    uint32_t fast = hash ? 0 : em4_fastcrt_resolve(name);   /* hot msvcr71 calls, native (em4_fastcrt.c) */
    if (fast) return fast;
    for (int i = 0; i < NDLL; i++) {
        if (!g_dll[i].base) continue;
        uint32_t va;
        if (hash) {
            size_t n = (size_t)(hash - name);
            if (strlen(k_dlls[i].name) != n || strncasecmp(name, k_dlls[i].name, n)) continue;
            va = by_ordinal(g_dll[i].base, (uint32_t)strtoul(hash + 1, NULL, 10));
        } else {
            va = by_name(g_dll[i].base, name);
        }
        if (va) return va;
    }
    if (!strncmp(name, "ws2_32.dll#", 11)) {  /* Winsock 2 kept Winsock 1.1's ordinals, except 10-12 */
        uint32_t own = hle_resolve(name);        /* ws2_32.dll#10 ioctlsocket, #11 inet_addr, #12 inet_ntoa (wsock32.c) */
        if (own) return own;
        char alias[48];
        snprintf(alias, sizeof alias, "wsock32.dll#%s", name + 11);
        uint32_t va = hle_resolve(alias);
        if (va) return va;
        static const struct { int ord; const char *name; } k_ws2[] = {   /* ws2_32's own numbering where it differs */
            { 1, "accept" }, { 18, "select" }, { 22, "shutdown" }, { 51, "gethostbyaddr" },
            { 55, "getservbyname" }, { 56, "getservbyport" }, { 151, "__WSAFDIsSet" } };
        int ord = atoi(name + 11);
        for (size_t i = 0; i < sizeof k_ws2 / sizeof *k_ws2; i++)
            if (k_ws2[i].ord == ord && (va = hle_resolve(k_ws2[i].name))) return va;
    }
    if (!hle_resolve(name)) fprintf(stderr, "[em4] stub %s\n", name);
    return hle_resolve_or_stub(name);
}

/* The delay-load imports nothing answers (a delay-load helper raises
 * 0xC06D007E/7F when one is reached): named at boot, as the IAT's are. */
static void check_delay_imports(const pe_image *img, const char *who) {
    const uint8_t *h = hle_ptr(img->base);
    uint32_t nt = *(const uint32_t *)(h + 0x3C);
    uint32_t rva = *(const uint32_t *)(h + nt + 24 + 96 + 13 * 8);
    if (!rva) return;
    for (const uint32_t *d = hle_ptr(img->base + rva); d[1]; d += 8) {   /* ImgDelayDescr: attrs, name, hmod, IAT, INT, ... */
        int rvas = d[0] & 1;                                               /* VC7: RVAs; VC6: VAs */
        uint32_t base = rvas ? img->base : 0;
        const char *dll = hle_ptr(base + d[1]);
        for (const uint32_t *t = hle_ptr(base + d[4]); *t; t++) {
            if (*t & 0x80000000u) continue;
            const char *name = hle_ptr(base + *t + 2);
            int lifted = 0;
            for (int i = 0; i < NDLL; i++) if (g_dll[i].base && by_name(g_dll[i].base, name)) lifted = 1;
            if (!lifted && !hle_resolve(name)) fprintf(stderr, "[em4] %s: delay import %s!%s unanswered\n", who, dll, name);
        }
    }
}

static int map_module(const char *host, const char *guest_name, pe_image *img, int main_image) {
    if (recomp_pe_map(host, img) != 0) return 1;
    if (img->base != img->image_base) {
        fprintf(stderr, "[em4] %s not at its base 0x%08X: the lift would be wrong\n", host, img->image_base);
        return 1;
    }
    char guest[300];
    snprintf(guest, sizeof guest, "C:\\%s", guest_name);
    hle_module_add(guest, img->base, img->resource_rva, img->resource_size, main_image);
    return 0;
}

void em4_display_mode(int w, int h);
void em4_script_start(const char *path, void (*inner_pump)(void));

/* The port's own folder over the game's (win32hle's overlay): what the game
 * writes (em4.cfg, logfile.txt, saves) lands there, the game folder stays as
 * installed; em4.cfg is read from the game's until the game has written one. */
static void user_dir(char *out, size_t n) {
    const char *env = getenv("EM4_USER");
    if (env && *env) snprintf(out, n, "%s", env);
    else snprintf(out, n, "%s/Library/Application Support/em4-recomp", getenv("HOME") ? getenv("HOME") : ".");
    mkdir(out, 0755);
}

/* r_xres / r_yres from em4.cfg (UTF-16LE XML: <var name="r_xres" value="1512" />) */
static void cfg_mode(const char *cfg) {
    FILE *f = fopen(cfg, "rb");
    if (!f) return;
    char line[512];
    size_t n = 0;
    int c, w = 0, h = 0;
    while ((c = fgetc(f)) != EOF) {
        if (fgetc(f) == EOF) break;                      /* the high byte: ASCII is all we read */
        if (c != '\n' && n + 1 < sizeof line) { line[n++] = (char)c; continue; }
        line[n] = 0, n = 0;
        const char *v = strstr(line, "value=\"");
        if (!v) continue;
        if (strstr(line, "\"r_xres\"")) w = atoi(v + 7);
        if (strstr(line, "\"r_yres\"")) h = atoi(v + 7);
    }
    fclose(f);
    if (w > 0 && h > 0) em4_display_mode(w, h);
    fprintf(stderr, "[em4] em4.cfg: %dx%d\n", w, h);
}

/* EM4_AUTORES: write r_xres/r_yres of the display's desktop mode (points) into the user's em4.cfg.
 * The game picks its mode from the cfg (Vision checks it against EnumDisplaySettingsA, which offers
 * the desktop mode and the cfg mode), so the file is what has to say it. Only the two value
 * attributes change; the file stays UTF-16LE with BOM. A cfg that exists only in the game folder is
 * copied into the user folder first (the game folder stays as installed). */
static void cfg_set_res(const char *src, const char *dst, int w, int h) {
    FILE *f = fopen(src, "rb");
    if (!f) { fprintf(stderr, "[em4] EM4_AUTORES: no em4.cfg to patch (%s)\n", src); return; }
    fseek(f, 0, SEEK_END);
    long n = ftell(f);
    fseek(f, 0, SEEK_SET);
    unsigned char *raw = malloc((size_t)n + 2);
    if (!raw || (long)fread(raw, 1, (size_t)n, f) != n) { fclose(f); free(raw); return; }
    fclose(f);
    size_t i0 = (n >= 2 && raw[0] == 0xFF && raw[1] == 0xFE) ? 2 : 0;
    size_t m = ((size_t)n - i0) / 2;
    char *a = malloc(m + 1);
    for (size_t i = 0; i < m; i++) a[i] = (char)raw[i0 + 2 * i];      /* ASCII is all the cfg holds */
    a[m] = 0;
    free(raw);
    size_t cap = m + 64;
    char *o = malloc(cap);
    size_t on = 0;
    int done = 0;
    for (char *p = a; *p;) {
        char *e = strchr(p, '\n');
        size_t ln = e ? (size_t)(e - p) + 1 : strlen(p);
        char line[1024];
        snprintf(line, sizeof line, "%.*s", (int)(ln < sizeof line - 1 ? ln : sizeof line - 1), p);
        int isx = strstr(line, "\"r_xres\"") != NULL, isy = strstr(line, "\"r_yres\"") != NULL;
        char *v = (isx || isy) ? strstr(line, "value=\"") : NULL;
        if (v) {
            char *q = strchr(v + 7, '"');
            char nl[1100];
            snprintf(nl, sizeof nl, "%.*s%d%s", (int)(v + 7 - line), line, isx ? w : h, q ? q : "\"/>\r\n");
            if (on + strlen(nl) + 1 >= cap) { cap = cap * 2 + strlen(nl); o = realloc(o, cap); }
            memcpy(o + on, nl, strlen(nl)), on += strlen(nl), done++;
        } else {
            if (on + ln + 1 >= cap) { cap = cap * 2 + ln; o = realloc(o, cap); }
            memcpy(o + on, p, ln), on += ln;
        }
        p += ln;
    }
    free(a);
    if (done >= 2) {
        FILE *g = fopen(dst, "wb");
        if (g) {
            fputc(0xFF, g), fputc(0xFE, g);
            for (size_t i = 0; i < on; i++) fputc((unsigned char)o[i], g), fputc(0, g);
            fclose(g);
        }
    } else fprintf(stderr, "[em4] EM4_AUTORES: r_xres/r_yres not found in %s\n", src);
    free(o);
}

#ifdef __EMSCRIPTEN__
/* EM4_CFG_DEFAULTS="name=value;...": the browser's start values for em4.cfg, those of the native app's user folder
 * (index.html sets them: shadows as the app has them, r_usevbo 0). Written once into the user's em4.cfg (copied from
 * the game's if there is none yet); <user>/.cfg-defaults-<tag> remembers it (EM4_CFG_DEFAULTS_TAG), so a player's
 * own changes in the game's options stay. Only existing <var name="..."> lines change; UTF-16LE with BOM as read. */
static void cfg_defaults(const char *user, const char *cfg) {
    const char *list = getenv("EM4_CFG_DEFAULTS"), *tag = getenv("EM4_CFG_DEFAULTS_TAG");
    char mark[1300], dst[1200];
    if (!list || !*list) return;
    snprintf(mark, sizeof mark, "%s/.cfg-defaults-%s", user, tag && *tag ? tag : "1");
    if (access(mark, F_OK) == 0) return;
    snprintf(dst, sizeof dst, "%s/em4.cfg", user);
    FILE *f = fopen(cfg, "rb");
    if (!f) return;
    fseek(f, 0, SEEK_END);
    long n = ftell(f);
    fseek(f, 0, SEEK_SET);
    unsigned char *raw = malloc((size_t)n + 2);
    if (!raw || (long)fread(raw, 1, (size_t)n, f) != n) { fclose(f); free(raw); return; }
    fclose(f);
    size_t i0 = (n >= 2 && raw[0] == 0xFF && raw[1] == 0xFE) ? 2 : 0, m = ((size_t)n - i0) / 2;
    char *a = malloc(m + 1);
    for (size_t i = 0; i < m; i++) a[i] = (char)raw[i0 + 2 * i];
    a[m] = 0;
    free(raw);
    size_t cap = m * 2 + 4096, on = 0;
    char *o = malloc(cap);
    int changed = 0;
    for (char *p = a; *p;) {
        char *e = strchr(p, '\n');
        size_t ln = e ? (size_t)(e - p) + 1 : strlen(p);
        char line[1024], nl[2200];
        snprintf(line, sizeof line, "%.*s", (int)(ln < sizeof line - 1 ? ln : sizeof line - 1), p);
        const char *out = NULL;
        char *nm = strstr(line, "name=\""), *v = strstr(line, "value=\"");
        if (nm && v && ln < sizeof line - 1) {
            char key[128];
            const char *q = strchr(nm + 6, '"');
            snprintf(key, sizeof key, "%.*s", q ? (int)(q - nm - 6) : 0, nm + 6);
            for (const char *it = list; *it && key[0];) {             /* "k=v;k=v" */
                const char *eq = strchr(it, '='), *end = strchr(it, ';');
                if (!end) end = it + strlen(it);
                if (eq && eq < end && (size_t)(eq - it) == strlen(key) && !strncmp(it, key, (size_t)(eq - it))) {
                    const char *vq = strchr(v + 7, '"');
                    snprintf(nl, sizeof nl, "%.*s%.*s%s", (int)(v + 7 - line), line, (int)(end - eq - 1), eq + 1, vq ? vq : "\" />\r\n");
                    out = nl, changed++;
                    break;
                }
                it = *end ? end + 1 : end;
            }
        }
        size_t k = out ? strlen(out) : ln;
        if (on + k + 1 >= cap) { cap = cap * 2 + k; o = realloc(o, cap); }
        memcpy(o + on, out ? out : p, k), on += k;
        p += ln;
    }
    free(a);
    FILE *g = changed ? fopen(dst, "wb") : NULL;
    if (g) {
        fputc(0xFF, g), fputc(0xFE, g);
        for (size_t i = 0; i < on; i++) fputc((unsigned char)o[i], g), fputc(0, g);
        fclose(g);
        FILE *mk = fopen(mark, "w");
        if (mk) fclose(mk);
    }
    free(o);
    fprintf(stderr, "[em4] EM4_CFG_DEFAULTS: %d values set in %s\n", changed, dst);
}
#endif

extern const char em4_version[], em4_version_date[];   /* em4_version.c */

int main(int argc, char **argv) {
    char game[1024], build[1024], path[2100];
    fprintf(stderr, "em4-recomp %s %s\n", em4_version, em4_version_date);   /* first line of em4.log */
#ifndef __EMSCRIPTEN__
    /* SIGTERM (the launcher's "end game"), SIGINT, SIGHUP leave through hle_exit like ExitProcess: display-sleep
     * lock, sound, GL and window closed in order (a zombie kept the Mac awake). Before any thread. */
    hle_exit_on_signals();
#endif
#ifdef __APPLE__
    /* No "reopen windows?" alert after a crash or kill: AppKit's NSPersistentUIRestorer runs it modally while SDL shows
     * the window, the game then hangs before its first frame (seen 20.12.2026 on the mini after a killed run; in
     * fullscreen the alert may not even be visible). A game has no windows to restore. */
    CFPreferencesSetAppValue(CFSTR("ApplePersistenceIgnoreState"), kCFBooleanTrue, kCFPreferencesCurrentApplication);
#endif
    /* NULL reads as zeros unless asked not to (HLE_NULL_READ=0): BFEMP scripts
     * now and then hand a deleted object to the engine (guest_mem.c) */
    setenv("HLE_NULL_READ", "1", 0);
    /* more file descriptors than macOS' default 256 (Finder, launchd, ssh): Windows has no such limit and the game
     * keeps many files/searches open (BFEMP's main menu failed to load at 256) */
    {
        struct rlimit rl;
        if (getrlimit(RLIMIT_NOFILE, &rl) == 0 && rl.rlim_cur < 10240) {
            rlim_t want = rl.rlim_max < 10240 ? rl.rlim_max : 10240;
            if (want > rl.rlim_cur) { rl.rlim_cur = want; setrlimit(RLIMIT_NOFILE, &rl); }
        }
    }
    char user[1100], cfg[1200];
    user_dir(user, sizeof user);
    /* the game folder: $EM4_GAME, else the one the installer chose (<user>/game-path,
     * first line), else ~/Games/Emergency4 */
    const char *env = getenv("EM4_GAME");
    game[0] = 0;
    if (env && *env) snprintf(game, sizeof game, "%s", env);
    else {
        snprintf(path, sizeof path, "%s/game-path", user);
        FILE *gp = fopen(path, "r");
        if (gp) {
            if (fgets(game, sizeof game, gp)) game[strcspn(game, "\r\n")] = 0;
            fclose(gp);
        }
    }
    if (!game[0]) snprintf(game, sizeof game, "%s/Games/Emergency4", getenv("HOME") ? getenv("HOME") : ".");
    env = getenv("EM4_BUILD");
    if (env && *env) snprintf(build, sizeof build, "%s", env);
    else if (!realpath("build", build)) snprintf(build, sizeof build, "build");
    if (chdir(game) != 0) { perror(game); return 66; }
    hle_set_drive('C', game);
    hle_set_overlay(game, user);
    {   /* EM4_DATA_LAYER=<folder>: a mod's copy of Data (e.g. Mods/BFEMP/1_DATA_FILES), read-only, read
         * between the user's folder and the game's; empty or unset: none */
        const char *layer = getenv("EM4_DATA_LAYER");
        char data[1200];
        if (layer && *layer) {
            hle_host_path_base("C:\\Data", data, sizeof data);   /* Data as the game folder spells it */
            hle_set_data_layer(data, layer);
            char probe[1200];
            int on = hle_data_layer_of(data, probe, sizeof probe) == 1;
            fprintf(stderr, "[em4] data layer %s over %s%s\n", layer, data, on ? "" : ": NOT FOUND, off");
        }
    }
    snprintf(cfg, sizeof cfg, "%s/em4.cfg", user);
    if (access(cfg, F_OK) != 0) snprintf(cfg, sizeof cfg, "%s/em4.cfg", game);
#ifdef __EMSCRIPTEN__
    cfg_defaults(user, cfg);
    snprintf(cfg, sizeof cfg, "%s/em4.cfg", user);
    if (access(cfg, F_OK) != 0) snprintf(cfg, sizeof cfg, "%s/em4.cfg", game);
#endif
    cfg_mode(cfg);
    fprintf(stderr, "[em4] game %s, user %s\n", game, user);

    win32hle_register(em4_shims);             /* ahead of win32hle's own */
    win32hle_register(em4_wide);
    em4_fastcrt_register();
    recomp_host_init();
    hle_screen_open_gl("Emergency 4", getenv("EM4_WINDOW") == NULL, getenv("EM4_HEADLESS") != NULL);   /* full screen unless EM4_WINDOW */

    {   /* EM4_AUTORES=1: the chosen display's own size (SDL desktop mode, in points) instead of r_xres/r_yres */
        int dw, dh;
        const char *ar = getenv("EM4_AUTORES");
        if (ar && *ar && strcmp(ar, "0") && hle_screen_desktop(&dw, &dh) && dw > 0 && dh > 0) {
            em4_display_mode(dw, dh);
            char dst[1200];
            snprintf(dst, sizeof dst, "%s/em4.cfg", user);
            cfg_set_res(cfg, dst, dw, dh);
            fprintf(stderr, "[em4] EM4_AUTORES: %dx%d (display %s)\n", dw, dh, getenv("EM4_DISPLAY") ? getenv("EM4_DISPLAY") : "0");
        }
    }

    /* the command line Em4.exe sees: ours, or "-game -mod $EM4_MOD". WinMain sets
     * the modification only from three tokens with "-mod" second; two tokens
     * start the second as a mission. */
    static char cmdline[1024];
    int at = snprintf(cmdline, sizeof cmdline, "\"C:\\Em4.exe\"");
    const char *mod = getenv("EM4_MOD");
    if (argc > 1)
        for (int i = 1; i < argc && at < (int)sizeof cmdline; i++) at += snprintf(cmdline + at, sizeof cmdline - (size_t)at, " %s", argv[i]);
    else if (mod && *mod)
        snprintf(cmdline + at, sizeof cmdline - (size_t)at, " -game -mod %s", mod);
    hle_set_command_line(cmdline);
    fprintf(stderr, "[em4] command line: %s\n", cmdline);
    win32hle_trace = getenv("EM4_TRACE") != NULL;  /* every import call */
    if (getenv("EM4_SCRIPT")) em4_script_start(getenv("EM4_SCRIPT"), hle_screen_pump);   /* an absolute path: the cwd is the game's */

    for (int i = 0; i < NDLL; i++) {
        if (k_dlls[i].rebased) snprintf(path, sizeof path, "%s/dlls/%s", build, k_dlls[i].name);
        else                   snprintf(path, sizeof path, "%s/%s", game, k_dlls[i].name);
        if (map_module(path, k_dlls[i].name, &g_dll[i], 0)) return 2;
    }
    pe_image exe;
    snprintf(path, sizeof path, "%s/Em4.exe", game);
    if (map_module(path, "Em4.exe", &exe, 1)) return 2;

    int unresolved = 0;
    for (int i = 0; i < NDLL; i++) unresolved += recomp_pe_bind(&g_dll[i], resolve);
    unresolved += recomp_pe_bind(&exe, resolve);
    fprintf(stderr, "[em4] %d imports left to stubs\n", unresolved);
    for (int i = 0; i < NDLL; i++) check_delay_imports(&g_dll[i], k_dlls[i].name);
    check_delay_imports(&exe, "Em4.exe");

    for (int i = 0; i < NDLL; i++) {
        uint32_t args[3] = { g_dll[i].base, 1 /* DLL_PROCESS_ATTACH */, 0 };
        uint32_t ok = hle_call_guest(g_dll[i].entry, 3, args);
        fprintf(stderr, "[em4] %s DllMain -> %u\n", k_dlls[i].name, ok);
        if (!ok) return 3;
    }

    uint32_t none[1];
    return (int)hle_call_guest(exe.entry, 0, none);
}
