/*
 * em4_shims.c - imports Em4.exe and its DLLs reach that win32hle does not
 * answer (yet). Registered ahead of win32hle's own modules (main.c).
 *
 * The wide calls no MSLU thunk reaches answer ERROR_CALL_NOT_IMPLEMENTED, as on
 * Windows 95, the same as win32hle's kernel32_crt.c does for the locale ones:
 * msvcr71 then takes the ANSI path.
 */
#include <stdint.h>
#include <stdio.h>
#include "win32hle.h"

#define ERROR_CALL_NOT_IMPLEMENTED 120u
#define E_FAIL                     0x80004005u

#define NOT_IMPL(argc, ret) \
    static void ni_##argc##_##ret(void) { hle_set_last_error(ERROR_CALL_NOT_IMPLEMENTED); RET(ret##u, argc); }
NOT_IMPL(2, 0)
NOT_IMPL(4, 0)
NOT_IMPL(5, 0)
NOT_IMPL(10, 0)

static void ok_1(void) { RET(1, 1); }
static void ok_2(void) { RET(1, 2); }
static void zero_1(void) { RET(0, 1); }
static void zero_2(void) { RET(0, 2); }
static void void_0(void) { RETV(0); }

static void k_GetConsoleCP(void)       { RET(1252, 0); }
static void u_GetDoubleClickTime(void) { RET(500, 0); }
static void o_CoTaskMemAlloc(void)     { RETP(hle_alloc(A32(0)), 1); }
static void o_CoTaskMemFree(void)      { if (A32(0)) hle_free(APTR(0)); RETV(1); }
static void url_DownloadToCacheFileA(void) { RET(E_FAIL, 6); }   /* (caller, url, buf, n, reserved, cb): no network fetch */

/* gdi32 */
static void g_CreateDCA(void) { RET(hle_gdi_window_dc(), 4); }   /* ("DISPLAY", ...): the screen's */
static void g_GetDeviceGammaRamp(void) {                         /* (hdc, WORD ramp[3][256]) */
    uint16_t *r = APTR(1);
    for (int c = 0; c < 3; c++) for (int i = 0; i < 256; i++) r[c * 256 + i] = (uint16_t)(i * 257);
    RET(1, 2);
}

/* user32: display modes. DEVMODEA: dmSize at 36, dmFields at 40, dmBitsPerPel
 * at 104, dmPelsWidth/Height at 108/112, dmDisplayFrequency at 120. */
static const struct { int w, h; } k_modes[] = {
    { 640, 480 }, { 800, 600 }, { 1024, 768 }, { 1152, 864 }, { 1280, 720 }, { 1280, 960 },
    { 1280, 1024 }, { 1600, 900 }, { 1600, 1200 }, { 1920, 1080 }, { 1920, 1200 },
};
/* the mode em4.cfg asks for (r_xres/r_yres), offered too: any size is one
 * the window can take (em4_display_mode, main.c) */
static int g_cfg_w, g_cfg_h;
void em4_display_mode(int w, int h) { g_cfg_w = w, g_cfg_h = h; }

static void u_EnumDisplaySettingsA(void) {                       /* (device, mode, DEVMODEA *) */
    uint32_t mode = A32(1);
    uint8_t *dm = APTR(2);
    int w, h;
    if (mode == 0xFFFFFFFFu || mode == 0xFFFFFFFEu) {            /* ENUM_CURRENT/REGISTRY_SETTINGS */
        if (!hle_screen_desktop(&w, &h)) w = 1024, h = 768;
    } else if (mode < sizeof k_modes / sizeof *k_modes) {
        w = k_modes[mode].w, h = k_modes[mode].h;
    } else if (mode == sizeof k_modes / sizeof *k_modes && hle_screen_desktop(&w, &h)) {
        ;                                                        /* then the desktop's own size */
    } else if (mode == sizeof k_modes / sizeof *k_modes + 1 && g_cfg_w > 0 && g_cfg_h > 0) {
        w = g_cfg_w, h = g_cfg_h;                                /* and the configured one */
    } else {
        RET(0, 3);
    }
    if (win32hle_trace) fprintf(stderr, "[em4] EnumDisplaySettingsA(%d) -> %dx%d\n", (int)mode, w, h);
    *(uint16_t *)(dm + 36) = 124;
    *(uint32_t *)(dm + 40) = 0x00040000u | 0x00080000u | 0x00100000u | 0x00400000u;   /* BITSPERPEL|PELSWIDTH|PELSHEIGHT|DISPLAYFREQUENCY */
    *(uint32_t *)(dm + 104) = 32;
    *(uint32_t *)(dm + 108) = (uint32_t)w;
    *(uint32_t *)(dm + 112) = (uint32_t)h;
    *(uint32_t *)(dm + 120) = 60;
    RET(1, 3);
}
static void u_ChangeDisplaySettingsA(void) {
    if (win32hle_trace && A32(0)) fprintf(stderr, "[em4] ChangeDisplaySettingsA(%ux%u, %u bpp, flags %u)\n",
                                          MEM32(A32(0) + 108), MEM32(A32(0) + 112), MEM32(A32(0) + 104), A32(1));
    RET(0, 2);
}       /* DISP_CHANGE_SUCCESSFUL: the window is the display */
static void u_SystemParametersInfoA(void) {                     /* (action, uiParam, pv, winIni) */
    uint32_t pv = A32(2);
    int w, h;
    switch (A32(0)) {
    case 0x30:                                                   /* SPI_GETWORKAREA */
        if (!hle_screen_desktop(&w, &h)) w = 1024, h = 768;
        if (pv) MEM32(pv) = 0, MEM32(pv + 4) = 0, MEM32(pv + 8) = (uint32_t)w, MEM32(pv + 12) = (uint32_t)h;
        break;
    case 0x10: case 0x0E: case 0x22: case 0x6A:                  /* screen saver active/timeout, keyboard pref, mouse speed... */
        if (pv) MEM32(pv) = 0;
        break;
    default:                                                     /* the SET ones (screen saver running, sticky keys): taken */
        break;
    }
    RET(1, 4);
}
static void u_GetKeyboardLayout(void) { RET(0x04070407u, 1); }  /* German */

/* the interfaces Em4 can do without: creation fails, as with no driver */
static void d3d8_Create(void)  { RET(0, 1); }                    /* Direct3DCreate8(sdk): NULL */
static void shl_DeleteKeyA(void) { RET(0, 2); }

const win32hle_shim em4_shims[] = {
    /* gdi32, user32: display */
    { "CreateDCA",                g_CreateDCA },
    { "GetDeviceGammaRamp",       g_GetDeviceGammaRamp },
    { "SetDeviceGammaRamp",       ok_2 },
    { "EnumDisplaySettingsA",     u_EnumDisplaySettingsA },
    { "ChangeDisplaySettingsA",   u_ChangeDisplaySettingsA },
    { "GetKeyboardLayout",        u_GetKeyboardLayout },
    { "SystemParametersInfoA",    u_SystemParametersInfoA },
    { "Direct3DCreate8",          d3d8_Create },
    { "SHDeleteKeyA",             shl_DeleteKeyA },
    /* kernel32: wide calls with no MSLU path (em4_wide.c has those) */
    { "CreateProcessW",           ni_10_0 },
    { "GetCurrentDirectoryW",     ni_2_0 },
    { "GetFullPathNameW",         ni_4_0 },
    { "SetEnvironmentVariableW",  ni_2_0 },
    /* kernel32: console (there is none) */
    { "GetConsoleCP",             k_GetConsoleCP },
    { "GetConsoleOutputCP",       k_GetConsoleCP },
    { "ReadConsoleA",             ni_5_0 },
    { "ReadConsoleW",             ni_5_0 },
    { "ReadConsoleInputW",        ni_4_0 },
    { "WriteConsoleW",            ni_5_0 },
    { "SetConsoleTextAttribute",  ok_2 },
    /* kernel32: the rest */
    { "DisableThreadLibraryCalls", ok_1 },
    { "Beep",                     ok_2 },
    { "HeapCompact",              zero_2 },
    { "HeapWalk",                 zero_2 },        /* no more entries */
    { "IsDBCSLeadByteEx",         zero_2 },        /* cp 1252 has no lead bytes */
    { "SetThreadPriorityBoost",   ok_2 },
    /* user32 */
    { "GetDoubleClickTime",       u_GetDoubleClickTime },
    { "GetQueueStatus",           zero_1 },
    { "UnregisterClassA",         ok_2 },
    /* ole32, urlmon */
    { "CoTaskMemAlloc",           o_CoTaskMemAlloc },
    { "CoTaskMemFree",            o_CoTaskMemFree },
    { "CoFreeUnusedLibraries",    void_0 },
    { "URLDownloadToCacheFileA",  url_DownloadToCacheFileA },
    { 0, 0 }
};
