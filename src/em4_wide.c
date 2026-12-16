/*
 * em4_wide.c - the wide calls Em4.exe makes through MSLU (unicows.lib), done
 * the way unicows.dll does them on Windows 9x: each UTF-16 string argument is
 * narrowed to Windows-1252 in this thread's scratch, its stack slot is pointed
 * at the copy, and the ANSI shim runs on the same frame (same stdcall purge).
 * Out strings come back through a scratch buffer and are widened.
 */
#include <stdint.h>
#include <string.h>
#include "win32hle.h"

#define MAX_PATH 260
#define ERROR_INSUFFICIENT_BUFFER 122u

static const uint16_t k_cp1252_hi[32] = {
    0x20AC, 0x0081, 0x201A, 0x0192, 0x201E, 0x2026, 0x2020, 0x2021, 0x02C6, 0x2030, 0x0160, 0x2039, 0x0152, 0x008D, 0x017D, 0x008F,
    0x0090, 0x2018, 0x2019, 0x201C, 0x201D, 0x2022, 0x2013, 0x2014, 0x02DC, 0x2122, 0x0161, 0x203A, 0x0153, 0x009D, 0x017E, 0x0178 };

static uint8_t narrow_ch(uint16_t w) {
    if (w < 0x80 || (w >= 0xA0 && w < 0x100)) return (uint8_t)w;
    for (int i = 0; i < 32; i++) if (k_cp1252_hi[i] == w) return (uint8_t)(0x80 + i);
    return '?';
}
static uint16_t wide_ch(uint8_t c) { return c >= 0x80 && c < 0xA0 ? k_cp1252_hi[c - 0x80] : c; }

/* Narrow the wide string in argument slot i in place (NULL stays NULL). */
static void narrow_arg(int i) {
    uint32_t w = A32(i);
    if (!w) return;
    const uint16_t *s = hle_ptr(w);
    uint32_t n = 0;
    while (s[n]) n++;
    uint32_t a = hle_scratch(n + 1);
    uint8_t *d = hle_ptr(a);
    for (uint32_t k = 0; k < n; k++) d[k] = narrow_ch(s[k]);
    d[n] = 0;
    MEM32(g_esp + 4u + 4u * (uint32_t)i) = a;
}

static void widen(uint16_t *dst, const char *src, uint32_t n) {
    uint32_t k = 0;
    for (; k + 1 < n && src[k]; k++) dst[k] = wide_ch((uint8_t)src[k]);
    if (n) dst[k] = 0;
}

/* Run the ANSI shim on the current frame; it pops it and sets g_eax. */
static void call_ansi(const char *name) {
    uint32_t va = hle_resolve(name);
    recomp_func_t f = va ? recomp_lookup_import(va) : NULL;
    if (!f) hle_fatal("em4_wide: no %s", name);
    f();
}

/* Strings in, nothing out: narrow the listed slots, hand over. */
#define FORWARD(wname, aname, ...)                                   \
    static void w_##wname(void) {                                    \
        static const int slots[] = { __VA_ARGS__ };                  \
        uint32_t mark = hle_scratch_mark();                          \
        for (size_t k = 0; k < sizeof slots / sizeof *slots; k++)    \
            narrow_arg(slots[k]);                                    \
        call_ansi(aname);                                            \
        hle_scratch_release(mark);                                   \
    }
FORWARD(CreateDirectoryW,     "CreateDirectoryA",     0)
FORWARD(CreateFileW,          "CreateFileA",          0)
FORWARD(DeleteFileW,          "DeleteFileA",          0)
FORWARD(RemoveDirectoryW,     "RemoveDirectoryA",     0)
FORWARD(SetCurrentDirectoryW, "SetCurrentDirectoryA", 0)
FORWARD(GetDriveTypeW,        "GetDriveTypeA",        0)
FORWARD(GetFileAttributesW,   "GetFileAttributesA",   0)
FORWARD(SetFileAttributesW,   "SetFileAttributesA",   0)
FORWARD(CopyFileW,            "CopyFileA",            0, 1)
FORWARD(MoveFileW,            "MoveFileA",            0, 1)
FORWARD(CreateMutexW,         "CreateMutexA",         2)
FORWARD(OpenMutexW,           "OpenMutexA",           2)

/* GetModuleFileNameW(hModule, buf, size): the ANSI answer, widened. */
static void w_GetModuleFileNameW(void) {
    uint32_t buf = A32(1), size = A32(2);
    uint32_t mark = hle_scratch_mark();
    uint32_t a = hle_scratch(MAX_PATH + 1);
    MEM32(g_esp + 8) = a;
    MEM32(g_esp + 12) = MAX_PATH + 1;
    call_ansi("GetModuleFileNameA");
    if (g_eax && buf && size) {
        uint32_t n = g_eax < size ? g_eax : size - 1;
        widen(hle_ptr(buf), hle_ptr(a), n + 1);
        g_eax = n;
    }
    hle_scratch_release(mark);
}

/* WIN32_FIND_DATA: 44 bytes of attributes, times and sizes alike in both,
 * then cFileName[260] and cAlternateFileName[14] in chars or WCHARs. */
#define FIND_FIXED 44
static void find_widen(uint32_t w, uint32_t a) {
    memcpy(hle_ptr(w), hle_ptr(a), FIND_FIXED);
    widen(hle_ptr(w + FIND_FIXED), hle_ptr(a + FIND_FIXED), MAX_PATH);
    widen(hle_ptr(w + FIND_FIXED + 2 * MAX_PATH), hle_ptr(a + FIND_FIXED + MAX_PATH), 14);
}

static void w_FindFirstFileW(void) {                  /* (name, WIN32_FIND_DATAW *) */
    uint32_t data = A32(1);
    uint32_t mark = hle_scratch_mark();
    uint32_t a = hle_scratch(FIND_FIXED + MAX_PATH + 14);
    narrow_arg(0);
    MEM32(g_esp + 8) = a;
    call_ansi("FindFirstFileA");
    if (g_eax != 0xFFFFFFFFu && data) find_widen(data, a);
    hle_scratch_release(mark);
}

static void w_FindNextFileW(void) {                   /* (handle, WIN32_FIND_DATAW *) */
    uint32_t data = A32(1);
    uint32_t mark = hle_scratch_mark();
    uint32_t a = hle_scratch(FIND_FIXED + MAX_PATH + 14);
    MEM32(g_esp + 8) = a;
    call_ansi("FindNextFileA");
    if (g_eax && data) find_widen(data, a);
    hle_scratch_release(mark);
}

const win32hle_shim em4_wide[] = {
    { "CreateDirectoryW",     w_CreateDirectoryW },
    { "CreateFileW",          w_CreateFileW },
    { "DeleteFileW",          w_DeleteFileW },
    { "RemoveDirectoryW",     w_RemoveDirectoryW },
    { "SetCurrentDirectoryW", w_SetCurrentDirectoryW },
    { "GetDriveTypeW",        w_GetDriveTypeW },
    { "GetFileAttributesW",   w_GetFileAttributesW },
    { "SetFileAttributesW",   w_SetFileAttributesW },
    { "CopyFileW",            w_CopyFileW },
    { "MoveFileW",            w_MoveFileW },
    { "CreateMutexW",         w_CreateMutexW },
    { "OpenMutexW",           w_OpenMutexW },
    { "GetModuleFileNameW",   w_GetModuleFileNameW },
    { "FindFirstFileW",       w_FindFirstFileW },
    { "FindNextFileW",        w_FindNextFileW },
    { 0, 0 }
};
