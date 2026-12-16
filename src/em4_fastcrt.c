/*
 * em4_fastcrt.c - msvcr71 exports answered natively. The lifted CRT is
 * correct but slow where the game leans on it: BFEMP's preload spends ~70 % of
 * a phase in the lifted sprintf (__output, write_char per character). Imports
 * of these names from Em4.exe, vision71, vBase71 and msvcp71 bind here
 * instead of to msvcr71 (main.c resolve()); msvcr71's own internal calls stay
 * lifted. Only functions without CRT state are here: no locale (the game runs
 * in the "C" locale), no errno, no FILE, no heap; math without errno or
 * matherr. EM4_NOFASTCRT=1 turns it off, EM4_NOFASTMATH=1 the math alone.
 *
 * All cdecl: the caller pops, so each returns with RET(x, 0).
 */
#include <stdint.h>
#include <stdlib.h>
#include <string.h>
#include <strings.h>
#include <stdio.h>
#include <math.h>
#include "win32hle.h"

/* ---- printf as msvcr71 does it, for the guest's arguments ----
 * Conversions go through the host's snprintf one at a time (a va_list cannot
 * be built from guest memory); %s and literal text are copied directly, so no
 * length limit. MSVC differences kept: three-digit exponents (1.5e+000), %p as
 * eight upper-case hex digits, %S/%ls a UTF-16 string, %n stores the count. */
typedef struct { char *out; size_t cap, len; } sink;

static void put(sink *k, const char *s, size_t n) {
    if (k->len < k->cap) {
        size_t m = k->cap - k->len < n ? k->cap - k->len : n;
        memcpy(k->out + k->len, s, m);
    }
    k->len += n;
}
static void pad(sink *k, char c, int n) { while (n-- > 0) put(k, &c, 1); }

/* glibc/BSD write e+05, MSVC e+005 */
static int msvc_exponent(char *s, int r, int size) {
    char *e = NULL;
    for (char *p = s; *p; p++) if ((*p == 'e' || *p == 'E') && (p[1] == '+' || p[1] == '-')) e = p;
    if (!e || strlen(e + 2) != 2 || r + 1 >= size) return r;
    memmove(e + 3, e + 2, 3);
    e[2] = '0';
    return r + 1;
}

static size_t guest_vformat(sink *k, const char *fmt, uint32_t args) {
    while (*fmt) {
        const char *lit = fmt;
        while (*fmt && *fmt != '%') fmt++;
        if (fmt > lit) put(k, lit, (size_t)(fmt - lit));
        if (!*fmt) break;
        if (fmt[1] == '%') { put(k, "%", 1); fmt += 2; continue; }
        char spec[40];
        size_t s = 0;
        int left = 0, width = 0, prec = -1;
        spec[s++] = *fmt++;
        while (*fmt && strchr("-+ #0", *fmt)) { if (*fmt == '-') left = 1; if (s < 8) spec[s++] = *fmt; fmt++; }
        if (*fmt == '*') { width = (int32_t)MEM32(args); args += 4; fmt++; if (width < 0) left = 1, width = -width; }
        else while (*fmt >= '0' && *fmt <= '9') width = width * 10 + (*fmt++ - '0');
        if (*fmt == '.') {
            fmt++, prec = 0;
            if (*fmt == '*') { prec = (int32_t)MEM32(args); args += 4; fmt++; }
            else while (*fmt >= '0' && *fmt <= '9') prec = prec * 10 + (*fmt++ - '0');
        }
        if (width > 4096) width = 4096;
        if (prec > 512) prec = 512;
        int wide64 = 0, shrt = 0, lng = 0;
        for (;;) {
            if (*fmt == 'h') shrt = 1, fmt++;
            else if (*fmt == 'l') { lng = 1; if (fmt[1] == 'l') wide64 = 1, fmt++; fmt++; }
            else if (*fmt == 'L' || *fmt == 'w') lng = *fmt == 'w', fmt++;
            else if (fmt[0] == 'I' && fmt[1] == '6' && fmt[2] == '4') wide64 = 1, fmt += 3;
            else if (fmt[0] == 'I' && fmt[1] == '3' && fmt[2] == '2') fmt += 3;
            else if (*fmt == 'I') fmt++;
            else break;
        }
        char c = *fmt;
        if (!c) break;
        fmt++;
        if (width) s += (size_t)snprintf(spec + s, sizeof spec - s, "%d", width);
        if (prec >= 0) s += (size_t)snprintf(spec + s, sizeof spec - s, ".%d", prec);
        char piece[600];
        int r = 0;
        switch (c) {
        case 'd': case 'i': case 'u': case 'x': case 'X': case 'o':
            if (wide64) {
                uint64_t v = (uint64_t)MEM32(args) | (uint64_t)MEM32(args + 4) << 32;
                args += 8;
                snprintf(spec + s, sizeof spec - s, "ll%c", c);
                r = c == 'd' || c == 'i' ? snprintf(piece, sizeof piece, spec, (long long)v)
                                         : snprintf(piece, sizeof piece, spec, (unsigned long long)v);
            } else {
                uint32_t v = MEM32(args);
                args += 4;
                if (shrt) v = c == 'd' || c == 'i' ? (uint32_t)(int32_t)(int16_t)v : (uint16_t)v;
                snprintf(spec + s, sizeof spec - s, "%c", c);
                r = c == 'd' || c == 'i' ? snprintf(piece, sizeof piece, spec, (int)(int32_t)v)
                                         : snprintf(piece, sizeof piece, spec, (unsigned)v);
            }
            break;
        case 'c': case 'C':
            piece[0] = (char)MEM32(args), args += 4;
            pad(k, ' ', left ? 0 : width - 1);
            put(k, piece, 1);
            pad(k, ' ', left ? width - 1 : 0);
            continue;
        case 'e': case 'E': case 'f': case 'g': case 'G': {
            uint64_t bits = (uint64_t)MEM32(args) | (uint64_t)MEM32(args + 4) << 32;
            double d;
            memcpy(&d, &bits, 8);
            args += 8;
            snprintf(spec + s, sizeof spec - s, "%c", c);
            r = snprintf(piece, sizeof piece, spec, d);
            if (r > 0 && r < (int)sizeof piece && c != 'f') r = msvc_exponent(piece, r, (int)sizeof piece);
            break;
        }
        case 's': case 'S': {
            uint32_t va = MEM32(args);
            args += 4;
            int w = (c == 'S') != lng;                       /* %S and %ls: wide; %hs narrow */
            if (shrt) w = 0;
            size_t n = 0;
            char tmp[1024];
            const char *str;
            if (!va) str = "(null)", n = 6;
            else if (!w) {
                str = (const char *)hle_ptr(va);
                size_t lim = prec >= 0 ? (size_t)prec : (size_t)-1;
                const char *z = memchr(str, 0, lim == (size_t)-1 ? 1u << 24 : lim);
                n = z ? (size_t)(z - str) : (lim == (size_t)-1 ? strlen(str) : lim);
            } else {
                const uint16_t *ws = (const uint16_t *)hle_ptr(va);
                while (ws[n] && n < sizeof tmp && (prec < 0 || (int)n < prec)) tmp[n] = ws[n] < 256 ? (char)ws[n] : '?', n++;
                str = tmp;
            }
            if (prec >= 0 && n > (size_t)prec) n = (size_t)prec;
            if (!left) pad(k, ' ', width - (int)n);
            put(k, str, n);
            if (left) pad(k, ' ', width - (int)n);
            continue;
        }
        case 'p':
            r = snprintf(piece, sizeof piece, "%08X", MEM32(args));
            args += 4;
            break;
        case 'n':
            if (MEM32(args)) MEM32(MEM32(args)) = (uint32_t)k->len;
            args += 4;
            continue;
        default:                                             /* not a conversion: as written */
            put(k, &c, 1);
            continue;
        }
        if (r < 0) r = 0;
        if (r >= (int)sizeof piece) r = (int)sizeof piece - 1;
        put(k, piece, (size_t)r);
    }
    return k->len;
}

#define NOLIMIT ((size_t)1 << 30)

static void c_sprintf(void) {                    /* (dest, fmt, ...) */
    sink k = { ASTR(0), NOLIMIT, 0 };
    size_t n = guest_vformat(&k, ASTR(1), g_esp + 12);
    k.out[n] = 0;
    RET(n, 0);
}
static void c_vsprintf(void) {                   /* (dest, fmt, va_list) */
    sink k = { ASTR(0), NOLIMIT, 0 };
    size_t n = guest_vformat(&k, ASTR(1), A32(2));
    k.out[n] = 0;
    RET(n, 0);
}
/* _snprintf: no terminator when it fills the buffer, -1 when cut */
static void snprintf_common(char *d, uint32_t cap, const char *f, uint32_t args) {
    sink k = { d, cap, 0 };
    size_t n = guest_vformat(&k, f, args);
    if (n < cap) d[n] = 0;
    RET(n <= cap ? (uint32_t)n : 0xFFFFFFFFu, 0);
}
static void c__snprintf(void)  { snprintf_common(ASTR(0), A32(1), ASTR(2), g_esp + 16); }
static void c__vsnprintf(void) { snprintf_common(ASTR(0), A32(1), ASTR(2), A32(3)); }

/* ---- strings and memory ---- */
static inline int lc(int c) { return c >= 'A' && c <= 'Z' ? c + 32 : c; }

static void c_strlen(void)  { RET(strlen(ASTR(0)), 0); }
static void c_strcmp(void)  { int r = strcmp(ASTR(0), ASTR(1)); RET(r < 0 ? -1 : r > 0, 0); }
static void c_strncmp(void) { int r = strncmp(ASTR(0), ASTR(1), A32(2)); RET(r < 0 ? -1 : r > 0, 0); }
static void c__stricmp(void) {
    const uint8_t *a = APTR(0), *b = APTR(1);
    int d;
    while (!(d = lc(*a) - lc(*b)) && *a) a++, b++;
    RET(d, 0);
}
static void c__strnicmp(void) {
    const uint8_t *a = APTR(0), *b = APTR(1);
    uint32_t n = A32(2);
    int d = 0;
    while (n-- && !(d = lc(*a) - lc(*b)) && *a) a++, b++;
    RET(d, 0);
}
static void c_strcpy(void)  { strcpy(ASTR(0), ASTR(1)); RET(A32(0), 0); }
static void c_strcat(void)  { strcat(ASTR(0), ASTR(1)); RET(A32(0), 0); }
static void c_strncpy(void) { strncpy(ASTR(0), ASTR(1), A32(2)); RET(A32(0), 0); }
static void c_strncat(void) { strncat(ASTR(0), ASTR(1), A32(2)); RET(A32(0), 0); }
static void c_strchr(void)  { char *p = strchr(ASTR(0), (char)A32(1));  RET(p ? hle_va(p) : 0, 0); }
static void c_strrchr(void) { char *p = strrchr(ASTR(0), (char)A32(1)); RET(p ? hle_va(p) : 0, 0); }
static void c_strstr(void)  { char *p = strstr(ASTR(0), ASTR(1));       RET(p ? hle_va(p) : 0, 0); }
static void c__strlwr(void) { for (uint8_t *p = APTR(0); *p; p++) *p = (uint8_t)lc(*p); RET(A32(0), 0); }
static void c__strupr(void) { for (uint8_t *p = APTR(0); *p; p++) if (*p >= 'a' && *p <= 'z') *p -= 32; RET(A32(0), 0); }
static void c_tolower(void) { int c = (int)A32(0); RET(c >= 'A' && c <= 'Z' ? c + 32 : c, 0); }
static void c_toupper(void) { int c = (int)A32(0); RET(c >= 'a' && c <= 'z' ? c - 32 : c, 0); }
static void c_memcpy(void)  { if (A32(2)) memmove(APTR(0), APTR(1), A32(2)); RET(A32(0), 0); }   /* MSVC's memcpy is memmove */
static void c_memmove(void) { if (A32(2)) memmove(APTR(0), APTR(1), A32(2)); RET(A32(0), 0); }
static void c_memset(void)  { if (A32(2)) memset(APTR(0), (int)A32(1), A32(2)); RET(A32(0), 0); }
static void c_memcmp(void)  { int r = A32(2) ? memcmp(APTR(0), APTR(1), A32(2)) : 0; RET(r < 0 ? -1 : r > 0, 0); }
static void c_memchr(void)  { void *p = A32(2) ? memchr(APTR(0), (int)A32(1), A32(2)) : NULL; RET(p ? hle_va(p) : 0, 0); }

/* ---- math ----
 * cdecl doubles come on the stack and go back in st(0); the _CI forms (what
 * MSVC emits for an intrinsic) take theirs on the x87 stack, st(0) the last
 * argument, and leave the result there; _ftol truncates st(0) into edx:eax.
 * The lifted versions switch the control word around every call (__ctrlfp,
 * __frnd): BFEMP's map load spent ~60 % of a phase in floor/ceil alone. */
static double darg(int i) { double d; memcpy(&d, hle_ptr(g_esp + 4u + 4u * (uint32_t)i), 8); return d; }
static void st_push(double v) { fp_push_impl(g_st, &g_fp_top, v); }
static double st_pop(void) { return fp_pop_impl(g_st, &g_fp_top); }
#define MATH1(name, expr) static void c_##name(void) { double x = darg(0); st_push(expr); RET(0, 0); }
#define MATH2(name, expr) static void c_##name(void) { double x = darg(0), y = darg(2); st_push(expr); RET(0, 0); }
MATH1(floor, floor(x))  MATH1(ceil, ceil(x))   MATH1(fabs, fabs(x))   MATH1(sqrt, sqrt(x))
MATH1(sin, sin(x))      MATH1(cos, cos(x))     MATH1(tan, tan(x))     MATH1(atan, atan(x))
MATH1(asin, asin(x))    MATH1(acos, acos(x))   MATH1(exp, exp(x))     MATH1(log, log(x))
MATH1(log10, log10(x))
MATH2(atan2, atan2(x, y)) MATH2(pow, pow(x, y)) MATH2(fmod, fmod(x, y))
static void c_ldexp(void) { st_push(ldexp(darg(0), (int)A32(2))); RET(0, 0); }
static void c_frexp(void) { int e; double m = frexp(darg(0), &e); MEM32(A32(2)) = (uint32_t)e; st_push(m); RET(0, 0); }
static void c_modf(void)  { double ip, f = modf(darg(0), &ip); memcpy(hle_ptr(A32(2)), &ip, 8); st_push(f); RET(0, 0); }
#define CI1(name, fn) static void c__CI##name(void) { double x = st_pop(); st_push(fn(x)); RET(0, 0); }
#define CI2(name, fn) static void c__CI##name(void) { double y = st_pop(), x = st_pop(); st_push(fn(x, y)); RET(0, 0); }
CI1(acos, acos) CI1(asin, asin) CI1(sinh, sinh) CI1(cosh, cosh) CI1(tanh, tanh)
CI1(sin, sin)   CI1(cos, cos)   CI1(tan, tan)   CI1(sqrt, sqrt) CI1(exp, exp)
CI1(log, log)   CI1(log10, log10) CI1(atan, atan)
CI2(pow, pow)   CI2(fmod, fmod) CI2(atan2, atan2)
static void c__ftol(void) {
    double v = st_pop();
    int64_t r = (v != v || fabs(v) >= 9.2233720368547758e18) ? INT64_MIN : (int64_t)v;   /* x87 "integer indefinite" */
    g_edx = (uint32_t)((uint64_t)r >> 32);
    RET((uint32_t)r, 0);
}
static void c_abs(void)   { int32_t v = (int32_t)A32(0); RET((uint32_t)(v < 0 ? -v : v), 0); }

typedef struct { const char *name; recomp_func_t fn; } fast_entry;
static const fast_entry k_math[] = {
    { "floor", c_floor }, { "ceil", c_ceil }, { "fabs", c_fabs }, { "sqrt", c_sqrt },
    { "sin", c_sin }, { "cos", c_cos }, { "tan", c_tan }, { "atan", c_atan },
    { "asin", c_asin }, { "acos", c_acos }, { "exp", c_exp }, { "log", c_log }, { "log10", c_log10 },
    { "atan2", c_atan2 }, { "pow", c_pow }, { "fmod", c_fmod },
    { "ldexp", c_ldexp }, { "frexp", c_frexp }, { "modf", c_modf },
    { "_CIacos", c__CIacos }, { "_CIasin", c__CIasin }, { "_CIsinh", c__CIsinh },
    { "_CIcosh", c__CIcosh }, { "_CItanh", c__CItanh }, { "_CIsin", c__CIsin },
    { "_CIcos", c__CIcos }, { "_CItan", c__CItan }, { "_CIsqrt", c__CIsqrt },
    { "_CIexp", c__CIexp }, { "_CIlog", c__CIlog }, { "_CIlog10", c__CIlog10 },
    { "_CIatan", c__CIatan }, { "_CIpow", c__CIpow }, { "_CIfmod", c__CIfmod },
    { "_CIatan2", c__CIatan2 }, { "_ftol", c__ftol },
    { "abs", c_abs }, { "labs", c_abs },
};
static const fast_entry k_fast[] = {
    { "sprintf", c_sprintf }, { "vsprintf", c_vsprintf },
    { "_snprintf", c__snprintf }, { "_vsnprintf", c__vsnprintf },
    { "strlen", c_strlen }, { "strcmp", c_strcmp }, { "strncmp", c_strncmp },
    { "_stricmp", c__stricmp }, { "_strnicmp", c__strnicmp },
    { "_strcmpi", c__stricmp },
    { "strcpy", c_strcpy }, { "strcat", c_strcat }, { "strncpy", c_strncpy }, { "strncat", c_strncat },
    { "strchr", c_strchr }, { "strrchr", c_strrchr }, { "strstr", c_strstr },
    { "_strlwr", c__strlwr }, { "_strupr", c__strupr }, { "tolower", c_tolower }, { "toupper", c_toupper },
    { "memcpy", c_memcpy }, { "memmove", c_memmove }, { "memset", c_memset },
    { "memcmp", c_memcmp }, { "memchr", c_memchr },
};

/* The shims, registered as "fastcrt!name" so they never answer a system
 * DLL's import of the same name; resolve() asks for msvcr71 names only. */
#define NFAST (sizeof k_fast / sizeof *k_fast)
#define NMATH (sizeof k_math / sizeof *k_math)
static win32hle_shim g_fast[NFAST + NMATH + 1];
static char g_names[NFAST + NMATH][40];

static int math_off(void) { static int v = -1; if (v < 0) v = getenv("EM4_NOFASTMATH") != NULL; return v; }

void em4_fastcrt_register(void) {
    if (getenv("EM4_NOFASTCRT")) return;
    size_t n = 0;
    for (size_t i = 0; i < NFAST + NMATH; i++) {
        const fast_entry *e = i < NFAST ? &k_fast[i] : &k_math[i - NFAST];
        if (i >= NFAST && math_off()) break;
        snprintf(g_names[n], sizeof g_names[n], "fastcrt!%s", e->name);
        g_fast[n].name = g_names[n], g_fast[n].fn = e->fn, n++;
    }
    win32hle_register(g_fast);
}

/* the shim VA for an msvcr71 export answered here, else 0 */
uint32_t em4_fastcrt_resolve(const char *name) {
    static int off = -1;
    if (off < 0) off = getenv("EM4_NOFASTCRT") != NULL;
    if (off) return 0;
    char key[48];
    snprintf(key, sizeof key, "fastcrt!%s", name);
    return hle_resolve(key);
}
