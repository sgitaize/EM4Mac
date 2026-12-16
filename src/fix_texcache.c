/*
 * fix_texcache.c - persistent cache for the textures vision71.dll builds from image files.
 *
 * What it saves: loading one PNG (BFEMP: ~600 in the menu phase, ~14 ms each) is
 *   file -> libpng (inflate, unfilter) -> Image_cl maps -> BGR->RGBA copy (0x100EC850)
 *        -> mip chain by box filter (0x100BB9D0) -> DXT1/DXT5 per level (0x100BB860 -> 0x100BB360)
 *        -> glCompressedTexImage2D per level (small tail levels: glTexImage2D).
 * The result only depends on the file bytes and a few flags, so it is stored once and
 * replayed: ~0.3 ms instead of ~14 ms.
 *
 * Where it hooks (all other code of 0x100F0890 keeps running, so every side effect on guest
 * objects - texture object fields, GL id, binding tables, timestamps, Image_cl clean-up -
 * stays exactly as the original makes it):
 *   0x100F0890  VTextureObject load (thiscall ecx = manager, [esp+4] = texture, ret 4):
 *               scope, key, entry lookup, entry write after a normal load
 *   0x10312EB0  Image_cl::Load(stream) (ret 4): on a valid hit the file is not decoded; the
 *               global image 0x102789C8 gets blank maps of the recorded size instead
 *   0x100EC850  Image_cl -> RGB(A) copy: on a hit only the buffer is allocated
 *   0x100BB9D0 / 0x100BB860  mip chain / single level upload: on a hit the recorded GL
 *               uploads are replayed (host glCompressedTexImage2D / glTexImage2D, the
 *               unpack alignment calls of the original, the memory statistics counters
 *               0x10248028/0x1024802C); on a miss the guest calls to the two GL functions
 *               are tapped (their cells 0x10244DA8 / 0x100F9170 are swapped for a moment)
 *               and recorded
 * Freshness: the file the VFS really opened (CreateFileA observed, F_GETPATH of the fd) must
 * have the stored path, size and mtime; the key (hash of path + texture flags + settings +
 * encoder fingerprint) picks the entry file.
 *
 * Entry file ~/Library/Caches/em4-recomp/tex/<key>.tex (one per texture, mmap'ed, written
 * to a temp file and renamed). Header: magic/version/encoder fingerprint, the key material,
 * source identity, recorded Image_cl words, texture object state after the load, call and
 * op tables, payload (16-byte aligned). Wrong version/fingerprint/size = ignored and
 * replaced.
 *
 *   EM4_TEXCACHE=0|1     off/on (default: see TEXCACHE_DEFAULT_ON)
 *   EM4_TEXCACHE_CHECK=1 on a hit load the texture normally as well and compare the fresh
 *                        record with the entry byte for byte (stats at exit, expected 0)
 *   EM4_TEXCACHE_DIR     other cache folder
 *   EM4_TEXCACHE_MIN_US  only store textures whose normal load took at least this long (1000)
 *   EM4_TEXCACHE_DEBUG=1 one line per texture
 * The multi-core DXT encoder (fix_dxt.c) is part of the fingerprint: its output is hashed
 * at start, so changing dxt_encode.h or EM4_LIFTED_DXT invalidates older entries.
 */
#define RECOMP_GENERATED_CODE
#include "recomp_types.h"
#include "dxt_encode.h"
#include <OpenGL/gl.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <strings.h>
#include <time.h>
#include <errno.h>
#include <fcntl.h>
#include <unistd.h>
#include <sys/mman.h>
#include <sys/stat.h>

#define TEXCACHE_DEFAULT_ON 1
#define TEXCACHE_VERSION    2u

void sub_100F0890_lifted(void);
void sub_10312EB0_lifted(void);
void sub_100EC850_lifted(void);
void sub_100BB9D0_lifted(void);
void sub_100BB860_lifted(void);
void sub_10312340(void);          /* Image_cl::ClearImage            thiscall */
void sub_10313A70(void);          /* Image_cl::InsertColorMap(5)     thiscall ret 0x14 */
void sub_10313C50(void);          /* Image_cl::InsertOpacityMap(5)   thiscall ret 0x14 */

typedef struct { const char *name; void (*fn)(void); } texshim_t;
int win32hle_register(const texshim_t *shims);
uint32_t hle_resolve(const char *name);
int hle_file_fd(uint32_t h);
void *hle_heap_alloc(uint32_t n, int zero);
void hle_heap_free(void *p);

#define FIX_LOCALS uint32_t _cf = 0, _flag_a = 0, _flag_b = 0, _flag_k = FK_NONE; (void)_cf

#define IMG        0x102789C8u    /* the one global Image_cl the texture loader uses */
#define CELL_CTEX  0x10244DA8u    /* glCompressedTexImage2D (function pointer cell) */
#define CELL_TEX   0x100F9170u    /* glTexImage2D import cell */
#define CNT_IN     0x10248028u
#define CNT_OUT    0x1024802Cu
#define SIGLEN     64
#define IMGW       36             /* Image_cl words 0..0x8F */
#define TP_OFF     0x24
#define TP_LEN     0x3C           /* texture object bytes 0x24..0x5F after the load */

/* ------------------------------------------------------------------ config / stats */
static int cfg_on = -1, cfg_check, cfg_dbg;
static long cfg_min_us = 1000;
static char cache_dir[1024];

typedef struct {
    unsigned long long hits, misses, written, wbytes, nocache, invalid, stale, skipped, bypass;
    unsigned long long chk_n, chk_bad, tp_bad, replay_bad, hit_us, miss_us, write_fail, tp_fix, hit_bytes, miss_src_bytes;
} stats_t;
static stats_t st;

static void report_tag(const char *tag) {
    if (!(st.hits + st.misses + st.nocache + st.invalid + st.stale)) return;
    fprintf(stderr, "[texcache] %s: hits %llu (%.2f s, %.0f MB from cache), misses %llu (%.2f s, %.0f MB source files; written %llu, %.1f MB), "
            "stale %llu, invalid %llu, not cacheable %llu, bypassed %llu, replay errors %llu, texobj diffs %llu (fixed %llu), write failures %llu\n",
            tag, st.hits, st.hit_us / 1e6, st.hit_bytes / 1048576.0, st.misses, st.miss_us / 1e6, st.miss_src_bytes / 1048576.0, st.written,
            st.wbytes / 1048576.0, st.stale, st.invalid, st.nocache, st.bypass, st.replay_bad, st.tp_bad, st.tp_fix, st.write_fail);
    if (cfg_check) fprintf(stderr, "[texcache-check] compared %llu entries, %llu with differences\n", st.chk_n, st.chk_bad);
}
/* em4_progress.c: end of a cover (direct start's load) - hit/miss counters so far (atexit does not run: hle_exit uses _exit) */
void em4_texcache_report(const char *tag) { report_tag(tag); }
extern void (*hle_on_exit)(int code);   /* win32hle.h */
static void (*prev_on_exit)(int);
static void on_exit_hook(int code) { report_tag("exit"); if (prev_on_exit) prev_on_exit(code); }

static double now_us(void) { struct timespec ts; clock_gettime(CLOCK_MONOTONIC, &ts); return ts.tv_sec * 1e6 + ts.tv_nsec / 1e3; }

static int envflag(const char *n, int dflt) {
    const char *e = getenv(n);
    if (!e) return dflt;
    return *e && *e != '0';
}

/* ------------------------------------------------------------------ hashing, encoder fingerprint */
static uint64_t fnv(const void *p, size_t n, uint64_t h) {
    const uint8_t *b = p;
    for (size_t i = 0; i < n; i++) { h ^= b[i]; h *= 0x100000001B3ull; }
    return h;
}
#define FNV0 0xCBF29CE484222325ull

static uint64_t enc_fp(void) {
    static uint64_t fp;
    if (fp) return fp;
    uint8_t rgba[32 * 32 * 4], rgb[32 * 32 * 3], d5[8 * 8 * 16], d1[8 * 8 * 8];
    uint32_t s = 12345;
    for (size_t i = 0; i < sizeof rgba; i++) { s = s * 1664525u + 1013904223u; rgba[i] = (uint8_t)(s >> 24); }
    for (size_t i = 0; i < sizeof rgb; i++) { s = s * 1664525u + 1013904223u; rgb[i] = (uint8_t)(s >> 24); }
    dxt5_encode_rows(rgba, 32, d5, 0, 8);
    dxt1_encode_rows(rgb, 32, d1, 0, 8);
    uint64_t h = fnv(d5, sizeof d5, FNV0);
    h = fnv(d1, sizeof d1, h);
    const char *l = getenv("EM4_LIFTED_DXT");
    uint8_t lf = (l && *l && *l != '0');
    h = fnv(&lf, 1, h);
    uint32_t v = TEXCACHE_VERSION;
    h = fnv(&v, 4, h);
    return fp = h ? h : 1;
}

/* ------------------------------------------------------------------ entry file format */
typedef struct {
    uint32_t magic, version;
    uint64_t enc_fp, total;
    uint8_t sig[SIGLEN];
    uint64_t src_size; int64_t mt_s, mt_ns;
    int32_t w0, h0; uint32_t has_op, ncalls;
    uint32_t nops, keylen, hostlen, pad;
    uint64_t imgmask;                         /* Image_cl words the real load changed */
    uint64_t key_off, host_off, calls_off, ops_off, pay_off, pay_size;
    uint32_t img[IMGW];
    uint8_t tpost[64];
} ehdr;                                       /* 8-byte aligned throughout */

typedef struct {                              /* one outer call of 0x100BB860 (kind 1) or 0x100BB9D0 (kind 2) */
    uint32_t kind, ifmt, w, h, fmt, type, level, border, nops, op0, d_in, d_out;
} ecall;

typedef struct {                              /* one GL upload */
    uint32_t kind, target, level, ifmt, w, h, border, fmt, type, size;   /* kind 1: compressed, 2: glTexImage2D */
    uint64_t off;
} eop;

#define EMAGIC 0x54344D45u                    /* "EM4T" */

typedef struct {
    uint64_t src_size; int64_t mt_s, mt_ns;
    char host[1024];
    int32_t w0, h0; uint32_t has_op; uint32_t img[IMGW]; uint64_t imgmask;
    ecall *calls; uint32_t ncalls, capc;
    eop *ops; uint32_t nops, capo;
    uint8_t *pay; uint64_t paylen, cappay;
    uint8_t tpost[64];
} rec_t;

/* ------------------------------------------------------------------ scope of one texture load */
enum { ST_NONE = 0, ST_HIT_PENDING, ST_HIT, ST_MISS_PENDING, ST_MISS, ST_NOCACHE };

typedef struct {
    int active, state, load_seen, in_sink, bad;
    int check;                                /* hit entry kept for the byte comparison */
    uint32_t t, mgr;
    char path[512];
    uint8_t sig[SIGLEN];
    uint64_t key;
    char file[1100];
    const uint8_t *map; size_t maplen; const ehdr *eh; const ecall *ec; const eop *eo; const uint8_t *pay;
    uint32_t ci;
    rec_t rec;
    int last_ok; char last_host[1024]; uint64_t last_size; int64_t last_mt_s, last_mt_ns;   /* last file the VFS opened */
} scope_t;

static __thread scope_t S;
static __thread int g_depth;

static void rec_free(rec_t *r) { free(r->calls); free(r->ops); free(r->pay); memset(r, 0, sizeof *r); }

static void scope_reset(scope_t *s) {
    if (s->map) munmap((void *)s->map, s->maplen);
    rec_free(&s->rec);
    memset(s, 0, sizeof *s);
}

/* ------------------------------------------------------------------ cache folder, entry I/O */
static void mkdirs(const char *p) {
    char b[1024];
    snprintf(b, sizeof b, "%s", p);
    for (char *c = b + 1; *c; c++)
        if (*c == '/') { *c = 0; mkdir(b, 0755); *c = '/'; }
    mkdir(b, 0755);
}

static void cfg_init(void) {
    if (cfg_on >= 0) return;
    cfg_on = envflag("EM4_TEXCACHE", TEXCACHE_DEFAULT_ON);
    cfg_check = envflag("EM4_TEXCACHE_CHECK", 0);
    cfg_dbg = envflag("EM4_TEXCACHE_DEBUG", 0);
    const char *m = getenv("EM4_TEXCACHE_MIN_US");
    if (m && *m) cfg_min_us = atol(m);
    const char *d = getenv("EM4_TEXCACHE_DIR");
    if (d && *d) snprintf(cache_dir, sizeof cache_dir, "%s", d);
    else snprintf(cache_dir, sizeof cache_dir, "%s/Library/Caches/em4-recomp/tex", getenv("HOME") ? getenv("HOME") : "/tmp");
    if (cfg_on || cfg_check) {
        if (cfg_check) cfg_on = 1;
        mkdirs(cache_dir);
        prev_on_exit = hle_on_exit; hle_on_exit = on_exit_hook;
    }
}

static int hdr_valid(const uint8_t *m, size_t n, const ehdr **out) {
    if (n < sizeof(ehdr)) return 0;
    const ehdr *h = (const ehdr *)m;
    if (h->magic != EMAGIC || h->version != TEXCACHE_VERSION || h->enc_fp != enc_fp() || h->total != n) return 0;
    if (h->key_off + h->keylen > n || h->host_off + h->hostlen > n) return 0;
    if (h->calls_off + (uint64_t)h->ncalls * sizeof(ecall) > n || h->ops_off + (uint64_t)h->nops * sizeof(eop) > n) return 0;
    if (h->pay_off + h->pay_size > n || (h->calls_off & 7) || (h->ops_off & 7) || (h->pay_off & 15)) return 0;
    if (h->w0 <= 0 || h->h0 <= 0 || h->ncalls == 0) return 0;
    const eop *o = (const eop *)(m + h->ops_off);
    for (uint32_t i = 0; i < h->nops; i++)
        if (o[i].off + o[i].size > h->pay_size) return 0;
    const ecall *c = (const ecall *)(m + h->calls_off);
    for (uint32_t i = 0; i < h->ncalls; i++)
        if ((uint64_t)c[i].op0 + c[i].nops > h->nops) return 0;
    *out = h;
    return 1;
}

/* open the entry for the scope's key; fills s->map & co, returns 1 if usable */
static int ent_open(scope_t *s) {
    int fd = open(s->file, O_RDONLY);
    if (fd < 0) return 0;
    struct stat sb;
    if (fstat(fd, &sb) != 0 || sb.st_size < (off_t)sizeof(ehdr)) { close(fd); st.invalid++; return 0; }
    void *m = mmap(NULL, (size_t)sb.st_size, PROT_READ, MAP_PRIVATE, fd, 0);
    close(fd);
    if (m == MAP_FAILED) return 0;
    const ehdr *h;
    if (!hdr_valid(m, (size_t)sb.st_size, &h) || memcmp(h->sig, s->sig, SIGLEN) != 0 ||
        h->keylen != strlen(s->path) + 1 || memcmp((const char *)m + h->key_off, s->path, h->keylen) != 0) {
        munmap(m, (size_t)sb.st_size);
        st.invalid++;
        return 0;
    }
    s->map = m; s->maplen = (size_t)sb.st_size; s->eh = h;
    s->ec = (const ecall *)((const uint8_t *)m + h->calls_off);
    s->eo = (const eop *)((const uint8_t *)m + h->ops_off);
    s->pay = (const uint8_t *)m + h->pay_off;
    return 1;
}

static void ent_drop(scope_t *s) {
    if (s->map) munmap((void *)s->map, s->maplen);
    s->map = NULL; s->eh = NULL; s->ec = NULL; s->eo = NULL; s->pay = NULL;
}

static size_t al(size_t v, size_t a) { return (v + a - 1) & ~(a - 1); }

static int ent_write(scope_t *s) {
    rec_t *r = &s->rec;
    ehdr h;
    memset(&h, 0, sizeof h);
    h.magic = EMAGIC; h.version = TEXCACHE_VERSION; h.enc_fp = enc_fp();
    memcpy(h.sig, s->sig, SIGLEN);
    h.src_size = r->src_size; h.mt_s = r->mt_s; h.mt_ns = r->mt_ns;
    h.w0 = r->w0; h.h0 = r->h0; h.has_op = r->has_op; h.ncalls = r->ncalls; h.nops = r->nops;
    h.keylen = (uint32_t)strlen(s->path) + 1; h.hostlen = (uint32_t)strlen(r->host) + 1;
    memcpy(h.img, r->img, sizeof h.img);
    h.imgmask = r->imgmask;
    memcpy(h.tpost, r->tpost, sizeof h.tpost);
    size_t p = sizeof(ehdr);
    h.key_off = p; p = al(p + h.keylen, 8);
    h.host_off = p; p = al(p + h.hostlen, 8);
    h.calls_off = p; p = al(p + (size_t)r->ncalls * sizeof(ecall), 8);
    h.ops_off = p; p = al(p + (size_t)r->nops * sizeof(eop), 16);
    h.pay_off = p; h.pay_size = r->paylen; p += r->paylen;
    h.total = p;
    uint8_t *buf = calloc(1, p);
    if (!buf) return 0;
    memcpy(buf, &h, sizeof h);
    memcpy(buf + h.key_off, s->path, h.keylen);
    memcpy(buf + h.host_off, r->host, h.hostlen);
    memcpy(buf + h.calls_off, r->calls, (size_t)r->ncalls * sizeof(ecall));
    memcpy(buf + h.ops_off, r->ops, (size_t)r->nops * sizeof(eop));
    memcpy(buf + h.pay_off, r->pay, r->paylen);
    char tmp[1200];
    snprintf(tmp, sizeof tmp, "%s.tmp%d", s->file, (int)getpid());
    int fd = open(tmp, O_WRONLY | O_CREAT | O_TRUNC, 0644);
    int ok = 0;
    if (fd >= 0) {
        size_t off = 0;
        ok = 1;
        while (off < p) {
            ssize_t k = write(fd, buf + off, p - off);
            if (k <= 0) { ok = 0; break; }
            off += (size_t)k;
        }
        if (close(fd) != 0) ok = 0;
        if (ok && rename(tmp, s->file) != 0) ok = 0;
        if (!ok) unlink(tmp);
    }
    free(buf);
    if (ok) { st.written++; st.wbytes += p; } else st.write_fail++;
    return ok;
}

/* ------------------------------------------------------------------ recording */
static void rec_op(rec_t *r, eop *o, const void *data, size_t n) {
    if (r->nops == r->capo) { r->capo = r->capo ? r->capo * 2 : 32; r->ops = realloc(r->ops, r->capo * sizeof *r->ops); }
    size_t at = al(r->paylen, 16);
    if (at + n > r->cappay) { r->cappay = (at + n) * 2; r->pay = realloc(r->pay, r->cappay); }
    memset(r->pay + r->paylen, 0, at - r->paylen);
    memcpy(r->pay + at, data, n);
    o->off = at;
    r->paylen = at + n;
    r->ops[r->nops++] = *o;
}

static void rec_begin_call(scope_t *s, uint32_t kind, uint32_t sp) {
    rec_t *r = &s->rec;
    if (r->ncalls == r->capc) { r->capc = r->capc ? r->capc * 2 : 4; r->calls = realloc(r->calls, r->capc * sizeof *r->calls); }
    ecall *c = &r->calls[r->ncalls];
    memset(c, 0, sizeof *c);
    c->kind = kind; c->op0 = r->nops;
    if (kind == 1) {            /* (target, level, ifmt, w, h, border, fmt, type, data) */
        c->level = MEM32(sp + 8); c->ifmt = MEM32(sp + 12); c->w = MEM32(sp + 16); c->h = MEM32(sp + 20);
        c->border = MEM32(sp + 24); c->fmt = MEM32(sp + 28); c->type = MEM32(sp + 32);
    } else {                    /* (target, ifmt, w, h, fmt, type, data) */
        c->ifmt = MEM32(sp + 8); c->w = MEM32(sp + 12); c->h = MEM32(sp + 16); c->fmt = MEM32(sp + 20); c->type = MEM32(sp + 24);
    }
    c->d_in = MEM32(CNT_IN); c->d_out = MEM32(CNT_OUT);
}

static void rec_end_call(scope_t *s) {
    rec_t *r = &s->rec;
    ecall *c = &r->calls[r->ncalls];
    c->nops = r->nops - c->op0;
    c->d_in = MEM32(CNT_IN) - c->d_in;
    c->d_out = MEM32(CNT_OUT) - c->d_out;
    r->ncalls++;
}

/* the two taps replace the guest-visible function cells while one outer call is recorded */
static void tap_ctex(void) {                  /* stdcall (target, level, ifmt, w, h, border, size, data) */
    uint32_t a[8];
    for (int i = 0; i < 8; i++) a[i] = MEM32(esp + 4 + 4 * i);
    scope_t *s = &S;
    if (s->active && s->state == ST_MISS && s->in_sink) {
        eop o = { 1, a[0], a[1], a[2], a[3], a[4], a[5], 0, 0, a[6], 0 };
        if (a[7] && a[6] && a[6] < (64u << 20)) rec_op(&s->rec, &o, (const void *)ADDR(a[7]), a[6]);
        else s->bad = 1;
    }
    glCompressedTexImage2D(a[0], (GLint)a[1], a[2], (GLsizei)a[3], (GLsizei)a[4], (GLint)a[5], (GLsizei)a[6], a[7] ? (const void *)ADDR(a[7]) : NULL);
    eax = 0;
    esp += 4 + 4 * 8;
}

static void tap_tex(void) {                   /* stdcall (target, level, ifmt, w, h, border, fmt, type, data) */
    uint32_t a[9];
    for (int i = 0; i < 9; i++) a[i] = MEM32(esp + 4 + 4 * i);
    scope_t *s = &S;
    if (s->active && s->state == ST_MISS && s->in_sink) {
        size_t bpp = a[6] == 0x1907 ? 3 : a[6] == 0x1908 ? 4 : 0;
        size_t n = bpp * a[3] * a[4];
        if (bpp && a[7] == 0x1401 && a[8] && n && n <= (1u << 22) && a[3] <= 4096 && a[4] <= 4096) {
            eop o = { 2, a[0], a[1], a[2], a[3], a[4], a[5], a[6], a[7], (uint32_t)n, 0 };
            rec_op(&s->rec, &o, (const void *)ADDR(a[8]), n);
        } else s->bad = 1;
    }
    glTexImage2D(a[0], (GLint)a[1], (GLint)a[2], (GLsizei)a[3], (GLsizei)a[4], (GLint)a[5], a[6], a[7], a[8] ? (const void *)ADDR(a[8]) : NULL);
    eax = 0;
    esp += 4 + 4 * 9;
}

static uint32_t va_ctex, va_tex, va_cfa, va_cfa_orig;
static int taps_ready;

static uint32_t va_cfw, va_cfw_orig;

/* forwards to the real CreateFileA/W and remembers which file a read-only open of the scope reached */
static void createfile_tap(uint32_t orig_va, int wide) {
    void (*real)(void) = (void (*)(void))recomp_lookup_import(orig_va);
    uint32_t name = MEM32(esp + 4), access = MEM32(esp + 8), disp = MEM32(esp + 20);
    real();
    scope_t *s = &S;
    if (!s->active || !(s->state == ST_HIT_PENDING || s->state == ST_MISS_PENDING) || s->load_seen) return;
    if (!name || !(access & 0x80000000u) || (access & 0x40000000u) || disp != 3 || eax == 0xFFFFFFFFu) return;
    int fd = hle_file_fd(eax);
    struct stat sb;
    char pth[1024];
    if (fd >= 0 && fstat(fd, &sb) == 0 && S_ISREG(sb.st_mode) && fcntl(fd, F_GETPATH, pth) != -1) {
        snprintf(s->last_host, sizeof s->last_host, "%s", pth);
        s->last_size = (uint64_t)sb.st_size; s->last_mt_s = sb.st_mtimespec.tv_sec; s->last_mt_ns = sb.st_mtimespec.tv_nsec;
        s->last_ok = 1;
        if (cfg_dbg) fprintf(stderr, "[texcache] open%s %s\n", wide ? "W" : "A", pth);
    } else s->last_ok = 0;
}
static void tap_createfile(void)  { createfile_tap(va_cfa_orig, 0); }
static void tap_createfilew(void) { createfile_tap(va_cfw_orig, 1); }

static void taps_init(void) {
    if (taps_ready) return;
    taps_ready = 1;
    static const texshim_t sh[] = {
        { "em4_texcache_tap_ctex", tap_ctex }, { "em4_texcache_tap_tex", tap_tex },
        { "em4_texcache_tap_createfile", tap_createfile }, { "em4_texcache_tap_createfilew", tap_createfilew }, { NULL, NULL } };
    win32hle_register(sh);
    va_ctex = hle_resolve("em4_texcache_tap_ctex");
    va_tex = hle_resolve("em4_texcache_tap_tex");
    va_cfa = hle_resolve("em4_texcache_tap_createfile");
    va_cfa_orig = hle_resolve("CreateFileA");
    va_cfw = hle_resolve("em4_texcache_tap_createfilew");
    va_cfw_orig = hle_resolve("CreateFileW");
    if (cfg_dbg) fprintf(stderr, "[texcache] taps: ctex=%08x tex=%08x cfa=%08x orig=%08x\n", va_ctex, va_tex, va_cfa, va_cfa_orig);
    /* every cell of the images that holds a CreateFileA/W stub now holds the forwarder */
    if (va_cfa_orig && va_cfa && va_cfw_orig && va_cfw) {
        static const struct { uint32_t base, span; } img[] = {
            { 0x00400000u, 0xA08000u }, { 0x7C340000u, 0x56000u }, { 0x7C3A0000u, 0x7B000u },
            { 0x10300000u, 0xD8000u }, { 0x10000000u, 0x291000u } };
        for (size_t k = 0; k < sizeof img / sizeof *img; k++)
            for (uint32_t o = 0; o + 4 <= img[k].span; o += 4) {
                uint32_t v = MEM32(img[k].base + o);
                if (v == va_cfa_orig) MEM32(img[k].base + o) = va_cfa;
                else if (v == va_cfw_orig) MEM32(img[k].base + o) = va_cfw;
            }
    }
}

/* ------------------------------------------------------------------ compare (EM4_TEXCACHE_CHECK) */
static int tp_masked_eq(const uint8_t *a, const uint8_t *b, int report_it, const char *path) {
    int bad = 0;
    for (int i = 0; i < TP_LEN; i++) {
        int off = TP_OFF + i;
        if ((off >= 0x4C && off < 0x50) || (off >= 0x54 && off < 0x58) || (off >= 0x58 && off < 0x5C) || (off >= 0x3D && off < 0x40)) continue;   /* anim ptr, GL id, heap ptr */     /* anim pointer, GL id */
        if (a[i] != b[i]) { bad = 1; if (report_it) fprintf(stderr, "[texcache] texobj byte 0x%02x differs (cached run %02x, normal %02x): %s\n", off, a[i], b[i], path); }
    }
    return bad;
}

static int compare_rec(scope_t *s) {
    const rec_t *r = &s->rec;
    const ehdr *h = s->eh;
    const char *why = NULL;
    if (r->w0 != h->w0 || r->h0 != h->h0 || r->has_op != h->has_op) why = "image size/alpha";
    else if (r->src_size != h->src_size || r->mt_s != h->mt_s || r->mt_ns != h->mt_ns) why = "source identity";
    else if (r->ncalls != h->ncalls || r->nops != h->nops) why = "number of calls/ops";
    else if (memcmp(r->calls, s->ec, (size_t)r->ncalls * sizeof(ecall)) != 0) why = "call table";
    else if (memcmp(r->img, h->img, sizeof r->img) != 0) {
        int bad = 0;
        for (int i = 0; i < IMGW; i++) { int o = i * 4; if (o == 0 || (o >= 0x10 && o <= 0x34) || o == 0x8C || !(((r->imgmask | h->imgmask) >> i) & 1)) continue; if (r->img[i] != h->img[i]) { bad = 1; if (cfg_dbg) fprintf(stderr, "[texcache-check] image word 0x%02x: fresh %08x cached %08x\n", o, r->img[i], h->img[i]); } }
        if (bad) why = "Image_cl words";
    }
    if (!why) {
        for (uint32_t i = 0; i < r->nops; i++) {
            const eop *a = &r->ops[i], *b = &s->eo[i];
            if (a->kind != b->kind || a->target != b->target || a->level != b->level || a->ifmt != b->ifmt || a->w != b->w || a->h != b->h ||
                a->border != b->border || a->fmt != b->fmt || a->type != b->type || a->size != b->size) { why = "op header"; break; }
            if (memcmp(r->pay + a->off, s->pay + b->off, a->size) != 0) { why = "pixel/DXT data"; break; }
        }
    }
    if (!why && tp_masked_eq(r->tpost, h->tpost, 0, s->path)) why = "texture object after load";
    st.chk_n++;
    if (why) { st.chk_bad++; fprintf(stderr, "[texcache-check] DIFFERENCE (%s): %s\n", why, s->path); return 1; }
    return 0;
}

/* ------------------------------------------------------------------ 0x100F0890 */
static int ext_ok(const char *p) {
    const char *d = strrchr(p, '.');
    if (!d) return 0;
    d++;
    return !strcasecmp(d, "png") || !strcasecmp(d, "jpg") || !strcasecmp(d, "jpeg") || !strcasecmp(d, "bmp") || !strcasecmp(d, "tga");
}

static void build_sig(scope_t *s, uint32_t t, uint32_t mgr) {
    uint8_t *g = s->sig;
    memset(g, 0, SIGLEN);
    int n = 0;
    g[n++] = 'S'; g[n++] = '1';
    for (uint32_t o = 0x28; o <= 0x3C; o++) g[n++] = MEM8(t + o);        /* mode, flags, filter bytes (0x3D.. vary per object) */
    for (uint32_t o = 0x40; o < 0x44; o++) g[n++] = MEM8(t + o);
    for (uint32_t o = 0x50; o < 0x54; o++) g[n++] = MEM8(mgr + o);       /* texture size reduction */
    g[n++] = MEM8(mgr + 0x68);
    for (uint32_t o = 0x74; o < 0x78; o++) g[n++] = MEM8(mgr + o);       /* anisotropy */
    for (uint32_t o = 0x10248020u; o < 0x10248024u; o++) g[n++] = MEM8(o);   /* compression switches */
    g[n++] = MEM8(0x101388B8u);
    g[n++] = MEM8(0x10144F77u);
}

static void passthrough_w(void) {
    g_depth++;
    sub_100F0890_lifted();
    g_depth--;
}

void sub_100F0890(void) {
    cfg_init();
    scope_t *s = &S;
    if (!cfg_on) { sub_100F0890_lifted(); return; }
    if (g_depth > 0 || s->active) {                   /* a frame of an animated texture: never cached */
        if (s->active && (s->state == ST_MISS || s->state == ST_MISS_PENDING || s->state == ST_HIT_PENDING)) s->state = ST_NOCACHE;
        st.bypass++;
        passthrough_w();
        return;
    }
    FIX_LOCALS;
    uint32_t sp = esp, self = ecx, t = MEM32(sp + 4);
    if (MEM8(t + 0x3C) != 0 || MEM32(t + 0x40) != 0 || MEM32(t + 0x4C) != 0) { st.bypass++; passthrough_w(); return; }
    ecx = t; RECOMP_ICALL(MEM32(0x100F9758));         /* VTextureObject::GetPathname */
    uint32_t pv = eax;
    esp = sp; ecx = self;
    if (!pv || !MEM8(pv)) { passthrough_w(); return; }
    const char *path = (const char *)ADDR(pv);
    if (strlen(path) >= sizeof s->path || !ext_ok(path)) { passthrough_w(); return; }
    taps_init();
    memset(s, 0, sizeof *s);
    snprintf(s->path, sizeof s->path, "%s", path);
    s->t = t; s->mgr = self;
    build_sig(s, t, self);
    uint64_t k = fnv(s->sig, SIGLEN, FNV0);
    for (const char *c = s->path; *c; c++) { uint8_t ch = (uint8_t)(*c >= 'A' && *c <= 'Z' ? *c + 32 : *c); k = fnv(&ch, 1, k); }
    s->key = k;
    snprintf(s->file, sizeof s->file, "%s/%016llx.tex", cache_dir, (unsigned long long)k);
    int have = ent_open(s);
    s->state = have ? ST_HIT_PENDING : ST_MISS_PENDING;
    s->check = have && cfg_check;
    s->active = 1;
    double t0 = now_us();
    ecx = self; esp = sp;
    passthrough_w();
    double dt = now_us() - t0;
    uint32_t ret = eax;
    uint8_t tpost[64];
    memcpy(tpost, (const void *)ADDR(t + TP_OFF), TP_LEN);
    switch (s->state) {
    case ST_HIT:
        st.hits++; st.hit_us += (unsigned long long)dt; st.hit_bytes += s->maplen;
        /* texobj 0x5C..0x5F (colour value computed from the pixels by the real load) stays 0 on a replay: set it from the entry */
        if (memcmp(tpost + (0x5C - TP_OFF), s->eh->tpost + (0x5C - TP_OFF), 4) != 0) {
            memcpy((void *)ADDR(t + 0x5C), s->eh->tpost + (0x5C - TP_OFF), 4);
            memcpy(tpost + (0x5C - TP_OFF), s->eh->tpost + (0x5C - TP_OFF), 4);
            st.tp_fix++;
        }
        if (tp_masked_eq(tpost, s->eh->tpost, 1, s->path)) st.tp_bad++;
        if (s->ci != s->eh->ncalls) s->bad = 1;
        if (s->bad) st.replay_bad++;
        if (cfg_dbg) fprintf(stderr, "[texcache] HIT  %6.0f us %s\n", dt, s->path);
        if (s->bad) unlink(s->file);
        break;
    case ST_MISS:
        st.misses++; st.miss_us += (unsigned long long)dt; st.miss_src_bytes += s->last_size;
        memcpy(s->rec.tpost, tpost, 64);
        if (ret == 1 && !s->bad && s->rec.ncalls > 0 && s->rec.nops > 0 && s->last_ok) {
            if (s->check && s->eh) compare_rec(s);
            else if (dt >= (double)cfg_min_us) {
                if (cfg_dbg) fprintf(stderr, "[texcache] MISS %6.0f us %s -> %s\n", dt, s->path, s->file);
                ent_write(s);
            }
        } else { st.nocache++; if (cfg_dbg) fprintf(stderr, "[texcache] NOCACHE(end) ret=%u bad=%d calls=%u ops=%u last_ok=%d %s\n", ret, s->bad, s->rec.ncalls, s->rec.nops, s->last_ok, s->path); }
        break;
    case ST_HIT_PENDING: st.skipped++; break;
    case ST_MISS_PENDING: break;
    default: st.nocache++; break;
    }
    scope_reset(s);
    eax = ret;
}

/* ------------------------------------------------------------------ 0x10312EB0 Image_cl::Load */
static uint32_t zbuf_va; static size_t zbuf_n;
static uint32_t zbuf(size_t n) {
    if (n > zbuf_n) {
        if (zbuf_va) hle_heap_free((void *)ADDR(zbuf_va));
        void *p = hle_heap_alloc((uint32_t)n, 1);
        if (!p) { zbuf_va = 0; zbuf_n = 0; return 0; }
        zbuf_va = (uint32_t)((uintptr_t)p - (uintptr_t)ADDR(0)); zbuf_n = n;
    }
    return zbuf_va;
}

/* blank maps of the recorded size into the (cleared) global image; 0 = failed, image cleared */
static int build_blank(scope_t *s, uint32_t img) {
    FIX_LOCALS;
    const ehdr *h = s->eh;
    uint32_t w = (uint32_t)h->w0, hh = (uint32_t)h->h0;
    uint32_t buf = zbuf((size_t)w * hh * 3);
    if (!buf) return 0;
    uint32_t sp = esp;
    ecx = img; RECOMP_CALL(sub_10312340);
    esp = sp;
    PUSH32(esp, buf); PUSH32(esp, 3); PUSH32(esp, hh); PUSH32(esp, w); PUSH32(esp, 0xFFFFFFFFu);
    ecx = img; RECOMP_CALL(sub_10313A70);
    uint32_t r = eax;
    esp = sp;
    if (r == 0 && h->has_op) {
        PUSH32(esp, 0); PUSH32(esp, 1); PUSH32(esp, hh); PUSH32(esp, w); PUSH32(esp, 0xFFFFFFFFu);
        ecx = img; RECOMP_CALL(sub_10313C50);
        r = eax;
        esp = sp;
    }
    if (r != 0) {
        ecx = img; RECOMP_CALL(sub_10312340);
        esp = sp;
        return 0;
    }
    for (int i = 1; i < IMGW; i++) {                 /* scalar words as the real loader left them */
        int o = i * 4;
        if ((o >= 0x10 && o <= 0x34) || o == 0x8C || !((h->imgmask >> i) & 1)) continue;
        if (MEM32(img + o) != h->img[i]) {
            if (cfg_dbg) fprintf(stderr, "[texcache] image word 0x%02x: %08x -> %08x (%s)\n", o, MEM32(img + o), h->img[i], s->path);
            MEM32(img + o) = h->img[i];
        }
    }
    return 1;
}

static int image_cacheable(uint32_t img) {
    if (MEM32(img + 0x40) != 0 || MEM32(img + 0x30) != 0) return 0;          /* raw (DDS) maps, height maps */
    uint32_t c = MEM32(img + 0x18);
    if (!c || MEM32(c) != 0) return 0;                                          /* exactly one colour map */
    uint32_t o = MEM32(img + 0x24);
    if (o && MEM32(o) != 0) return 0;                                           /* at most one opacity map */
    int32_t w = (int32_t)MEM32(img + 4), h = (int32_t)MEM32(img + 8);
    return w > 0 && h > 0 && w <= 8192 && h <= 8192;
}

void sub_10312EB0(void) {
    scope_t *s = &S;
    if (!s->active || s->load_seen || ecx != IMG || (s->state != ST_HIT_PENDING && s->state != ST_MISS_PENDING)) {
        sub_10312EB0_lifted();
        return;
    }
    s->load_seen = 1;
    uint32_t sp = esp, img = ecx;
    int src_ok = s->last_ok;
    if (s->state == ST_HIT_PENDING) {
        const ehdr *h = s->eh;
        const char *host = (const char *)s->map + h->host_off;
        int same = src_ok && !strcmp(host, s->last_host) && h->src_size == s->last_size && h->mt_s == s->last_mt_s && h->mt_ns == s->last_mt_ns;
        if (same && !s->check) {
            FIX_LOCALS;
            RECOMP_ENTER(0x10312EB0u);
            if (build_blank(s, img)) {
                s->state = ST_HIT;
                eax = 0;
                RECOMP_FLAGS_OUT();
                esp = sp + 8;                                                    /* ret 4 */
                return;
            }
        }
        if (!same) { st.stale++; if (cfg_dbg) fprintf(stderr, "[texcache] STALE %s (%s)\n", s->path, src_ok ? s->last_host : "no file observed"); }
        if (!(same && s->check)) ent_drop(s);                                    /* check mode keeps the entry for the comparison */
        s->state = ST_MISS_PENDING;
        esp = sp; ecx = img;
    }
    uint32_t before[IMGW];
    for (int i = 0; i < IMGW; i++) before[i] = MEM32(img + 4 * i);
    sub_10312EB0_lifted();
    uint32_t r = eax;
    if (r == 0 && src_ok && image_cacheable(img)) {
        rec_t *rc = &s->rec;
        rc->w0 = (int32_t)MEM32(img + 4); rc->h0 = (int32_t)MEM32(img + 8);
        rc->has_op = MEM32(img + 0x24) != 0;
        for (int i = 0; i < IMGW; i++) { rc->img[i] = MEM32(img + 4 * i); if (rc->img[i] != before[i]) rc->imgmask |= 1ull << i; }
        rc->src_size = s->last_size; rc->mt_s = s->last_mt_s; rc->mt_ns = s->last_mt_ns;
        snprintf(rc->host, sizeof rc->host, "%s", s->last_host);
        s->state = ST_MISS;
    } else {
        if (cfg_dbg) fprintf(stderr, "[texcache] NOCACHE(load) r=%d src_ok=%d img_ok=%d %s\n", (int)r, src_ok, r == 0 ? image_cacheable(img) : -1, s->path);
        s->state = ST_NOCACHE;
    }
    eax = r;
}

/* ------------------------------------------------------------------ 0x100EC850 */
void sub_100EC850(void) {
    scope_t *s = &S;
    if (!(s->active && s->state == ST_HIT && ecx == IMG)) { sub_100EC850_lifted(); return; }
    FIX_LOCALS;
    RECOMP_ENTER(0x100EC850u);
    uint32_t sp = esp, img = ecx;
    uint32_t old = MEM32(img + 0x8C);
    if (old) {
        PUSH32(esp, old); RECOMP_ICALL(MEM32(0x100F9998)); esp = sp;
        MEM32(img + 0x8C) = 0;
    }
    uint32_t w = MEM32(img + 4), h = MEM32(img + 8);
    uint32_t n = w * h * (MEM32(img + 0x24) != 0 ? 4u : 3u);
    PUSH32(esp, n); RECOMP_ICALL(MEM32(0x100F999C)); esp = sp;
    uint32_t buf = eax;
    MEM32(img + 0x8C) = buf;
    eax = buf;
    RECOMP_FLAGS_OUT();
    esp = sp + 8;                                                                /* ret 4 */
}

/* ------------------------------------------------------------------ 0x100BB860 / 0x100BB9D0 */
static void replay_op(const scope_t *s, const eop *o) {
    const uint8_t *d = s->pay + o->off;
    if (o->kind == 1) glCompressedTexImage2D(o->target, (GLint)o->level, o->ifmt, (GLsizei)o->w, (GLsizei)o->h, (GLint)o->border, (GLsizei)o->size, d);
    else glTexImage2D(o->target, (GLint)o->level, (GLint)o->ifmt, (GLsizei)o->w, (GLsizei)o->h, (GLint)o->border, o->fmt, o->type, d);
}

/* returns 1 if replayed (registers/stack set for the return), 0 = run the original */
static int replay_call(scope_t *s, uint32_t kind, uint32_t sp) {
    if (s->ci >= s->eh->ncalls) { s->bad = 1; return 0; }
    const ecall *c = &s->ec[s->ci];
    int ok;
    if (kind == 1)
        ok = c->kind == 1 && c->level == MEM32(sp + 8) && c->ifmt == MEM32(sp + 12) && c->w == MEM32(sp + 16) && c->h == MEM32(sp + 20) &&
             c->border == MEM32(sp + 24) && c->fmt == MEM32(sp + 28) && c->type == MEM32(sp + 32) && MEM32(sp + 36) != 0;
    else
        ok = c->kind == 2 && c->ifmt == MEM32(sp + 8) && c->w == MEM32(sp + 12) && c->h == MEM32(sp + 16) && c->fmt == MEM32(sp + 20) &&
             c->type == MEM32(sp + 24) && MEM32(sp + 28) != 0;
    if (!ok) {
        s->bad = 1;
        fprintf(stderr, "[texcache] replay mismatch (call %u, kind %u): %s\n", s->ci, kind, s->path);
        return 0;
    }
    if (kind == 2) { glPixelStorei(0x0CF5, 1); glPixelStorei(0x0D05, 1); }
    for (uint32_t i = 0; i < c->nops; i++) replay_op(s, &s->eo[c->op0 + i]);
    MEM32(CNT_IN) += c->d_in;
    MEM32(CNT_OUT) += c->d_out;
    s->ci++;
    return 1;
}

static void sink_swap_in(void) { MEM32(CELL_CTEX) = va_ctex; MEM32(CELL_TEX) = va_tex; }

static uint32_t cell_ctex_save, cell_tex_save;

static void record_run(scope_t *s, uint32_t kind, void (*lifted)(void)) {
    uint32_t sp = esp;
    rec_begin_call(s, kind, sp);
    cell_ctex_save = MEM32(CELL_CTEX); cell_tex_save = MEM32(CELL_TEX);
    s->in_sink = 1;
    sink_swap_in();
    lifted();
    MEM32(CELL_CTEX) = cell_ctex_save; MEM32(CELL_TEX) = cell_tex_save;
    s->in_sink = 0;
    rec_end_call(s);
}

void sub_100BB860(void) {
    scope_t *s = &S;
    if (!s->active || s->in_sink) { sub_100BB860_lifted(); return; }
    if (s->state == ST_HIT) {
        uint32_t sp = esp;
        FIX_LOCALS;
        RECOMP_ENTER(0x100BB860u);
        if (replay_call(s, 1, sp)) { RECOMP_FLAGS_OUT(); esp = sp + 4; return; }          /* cdecl ret */
        sub_100BB860_lifted();
        return;
    }
    if (s->state == ST_MISS) {
        uint32_t sp = esp;
        record_run(s, 1, sub_100BB860_lifted);
        /* a glTexImage2D op outside the mip chain depends on the unpack alignment of the moment */
        const rec_t *r = &s->rec;
        for (uint32_t i = r->calls[r->ncalls - 1].op0; i < r->nops; i++)
            if (r->ops[i].kind == 2) s->bad = 1;
        (void)sp;
        return;
    }
    sub_100BB860_lifted();
}

void sub_100BB9D0(void) {
    scope_t *s = &S;
    if (!s->active || s->in_sink) { sub_100BB9D0_lifted(); return; }
    if (s->state == ST_HIT) {
        uint32_t sp = esp;
        FIX_LOCALS;
        RECOMP_ENTER(0x100BB9D0u);
        if (replay_call(s, 2, sp)) { eax = 0; RECOMP_FLAGS_OUT(); esp = sp + 4; return; }
        sub_100BB9D0_lifted();
        return;
    }
    if (s->state == ST_MISS) {
        record_run(s, 2, sub_100BB9D0_lifted);
        const rec_t *r = &s->rec;
        if (r->calls[r->ncalls - 1].nops == 0) s->bad = 1;           /* gluBuild2DMipmaps path etc. */
        return;
    }
    sub_100BB9D0_lifted();
}
