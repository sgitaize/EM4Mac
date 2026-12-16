/*
 * dxt_encode.h - header-only DXT1/DXT5 block encoder (shared by src/fix_dxt.c
 * and tests/dxt_selftest.c). Colour block: bounding box of the 16 texels,
 * inset by 1/16 of its range, then every texel takes the nearest of the four
 * palette entries. Alpha block: 8-value mode (a0 > a1) from min/max.
 * Pure functions on host memory; thread-safe.
 */
#ifndef DXT_ENCODE_H
#define DXT_ENCODE_H
#include <stdint.h>
#include <string.h>

static inline uint16_t dxt_565(int r, int g, int b) {
    return (uint16_t)((((r * 31 + 127) / 255) << 11) | (((g * 63 + 127) / 255) << 5) | ((b * 31 + 127) / 255));
}
static inline void dxt_unpack565(uint16_t c, int rgb[3]) {
    int r = (c >> 11) & 31, g = (c >> 5) & 63, b = c & 31;
    rgb[0] = (r << 3) | (r >> 2);
    rgb[1] = (g << 2) | (g >> 4);
    rgb[2] = (b << 3) | (b >> 2);
}

/* 4x4 texels at `src` (row stride `stride` bytes, `bpp` = 3 or 4 bytes per
 * texel, byte order R,G,B[,A]) -> 8 bytes. c0 > c1 unless the block is flat
 * (then all indices are 0). */
static inline void dxt_encode_color(const uint8_t *src, int stride, int bpp, uint8_t out[8]) {
    int px[16][3], lo[3] = {255, 255, 255}, hi[3] = {0, 0, 0};
    for (int y = 0; y < 4; y++)
        for (int x = 0; x < 4; x++) {
            const uint8_t *p = src + y * stride + x * bpp;
            for (int c = 0; c < 3; c++) {
                px[y * 4 + x][c] = p[c];
                if (p[c] < lo[c]) lo[c] = p[c];
                if (p[c] > hi[c]) hi[c] = p[c];
            }
        }
    for (int c = 0; c < 3; c++) {
        int in = (hi[c] - lo[c]) >> 4;
        hi[c] -= in;
        lo[c] += in;
    }
    uint16_t c0 = dxt_565(hi[0], hi[1], hi[2]), c1 = dxt_565(lo[0], lo[1], lo[2]);
    uint32_t idx = 0;
    if (c0 != c1) {
        int pal[4][3];
        dxt_unpack565(c0, pal[0]);
        dxt_unpack565(c1, pal[1]);
        for (int c = 0; c < 3; c++) {
            pal[2][c] = (2 * pal[0][c] + pal[1][c]) / 3;
            pal[3][c] = (pal[0][c] + 2 * pal[1][c]) / 3;
        }
        for (int i = 0; i < 16; i++) {
            int best = 0, bd = 1 << 30;
            for (int k = 0; k < 4; k++) {
                int dr = px[i][0] - pal[k][0], dg = px[i][1] - pal[k][1], db = px[i][2] - pal[k][2];
                int d = dr * dr + dg * dg + db * db;
                if (d < bd) { bd = d; best = k; }
            }
            idx |= (uint32_t)best << (2 * i);
        }
    }
    out[0] = (uint8_t)c0; out[1] = (uint8_t)(c0 >> 8);
    out[2] = (uint8_t)c1; out[3] = (uint8_t)(c1 >> 8);
    out[4] = (uint8_t)idx; out[5] = (uint8_t)(idx >> 8);
    out[6] = (uint8_t)(idx >> 16); out[7] = (uint8_t)(idx >> 24);
}

/* alpha of the RGBA texels (byte 3) -> 8 bytes, a0 > a1 or all-zero indices */
static inline void dxt_encode_alpha(const uint8_t *src, int stride, uint8_t out[8]) {
    int a[16], lo = 255, hi = 0;
    for (int y = 0; y < 4; y++)
        for (int x = 0; x < 4; x++) {
            int v = src[y * stride + x * 4 + 3];
            a[y * 4 + x] = v;
            if (v < lo) lo = v;
            if (v > hi) hi = v;
        }
    out[0] = (uint8_t)hi; out[1] = (uint8_t)lo;
    uint64_t bits = 0;
    if (hi != lo) {
        int pal[8];
        pal[0] = hi; pal[1] = lo;
        for (int k = 1; k <= 6; k++) pal[1 + k] = ((7 - k) * hi + k * lo + 3) / 7;
        for (int i = 0; i < 16; i++) {
            int best = 0, bd = 1 << 30;
            for (int k = 0; k < 8; k++) {
                int d = a[i] - pal[k]; if (d < 0) d = -d;
                if (d < bd) { bd = d; best = k; }
            }
            bits |= (uint64_t)best << (3 * i);
        }
    }
    for (int i = 0; i < 6; i++) out[2 + i] = (uint8_t)(bits >> (8 * i));
}

/* block rows [br0, br1) of an image `w` wide (w multiple of 4); src is the
 * image start, dst the first output block */
static inline void dxt5_encode_rows(const uint8_t *src, int w, uint8_t *dst, int br0, int br1) {
    int bw = w / 4;
    for (int by = br0; by < br1; by++) {
        const uint8_t *row = src + (size_t)by * 4 * w * 4;
        uint8_t *o = dst + (size_t)by * bw * 16;
        for (int bx = 0; bx < bw; bx++, o += 16) {
            dxt_encode_alpha(row + bx * 16, w * 4, o);
            dxt_encode_color(row + bx * 16, w * 4, 4, o + 8);
        }
    }
}
static inline void dxt1_encode_rows(const uint8_t *src, int w, uint8_t *dst, int br0, int br1) {
    int bw = w / 4;
    for (int by = br0; by < br1; by++) {
        const uint8_t *row = src + (size_t)by * 4 * w * 3;
        uint8_t *o = dst + (size_t)by * bw * 8;
        for (int bx = 0; bx < bw; bx++, o += 8)
            dxt_encode_color(row + bx * 12, w * 3, 3, o);
    }
}

/* reference decoders (used by the self-test): out = RGBA8 w*h */
static inline void dxt_decode_color(const uint8_t *b, uint8_t *out, int stride, int has_alpha_ch) {
    uint16_t c0 = (uint16_t)(b[0] | b[1] << 8), c1 = (uint16_t)(b[2] | b[3] << 8);
    int pal[4][3];
    dxt_unpack565(c0, pal[0]);
    dxt_unpack565(c1, pal[1]);
    for (int c = 0; c < 3; c++) {
        pal[2][c] = (2 * pal[0][c] + pal[1][c]) / 3;
        pal[3][c] = (pal[0][c] + 2 * pal[1][c]) / 3;
    }
    uint32_t idx = b[4] | b[5] << 8 | b[6] << 16 | (uint32_t)b[7] << 24;
    for (int i = 0; i < 16; i++) {
        uint8_t *p = out + (i >> 2) * stride + (i & 3) * 4;
        int k = (idx >> (2 * i)) & 3;
        p[0] = (uint8_t)pal[k][0]; p[1] = (uint8_t)pal[k][1]; p[2] = (uint8_t)pal[k][2];
        if (!has_alpha_ch) p[3] = 255;
    }
}
static inline void dxt_decode_alpha(const uint8_t *b, uint8_t *out, int stride) {
    int pal[8];
    pal[0] = b[0]; pal[1] = b[1];
    if (b[0] > b[1]) for (int k = 1; k <= 6; k++) pal[1 + k] = ((7 - k) * b[0] + k * b[1]) / 7;
    else { for (int k = 1; k <= 4; k++) pal[1 + k] = ((5 - k) * b[0] + k * b[1]) / 5; pal[6] = 0; pal[7] = 255; }
    uint64_t bits = 0;
    for (int i = 0; i < 6; i++) bits |= (uint64_t)b[2 + i] << (8 * i);
    for (int i = 0; i < 16; i++) out[(i >> 2) * stride + (i & 3) * 4 + 3] = (uint8_t)pal[(bits >> (3 * i)) & 7];
}
#endif
