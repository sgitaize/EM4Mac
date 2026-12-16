/* Self-test of the DXT encoder core (src/dxt_encode.h): synthetic images,
 * encode -> reference decode -> PSNR. Build+run: make dxt-selftest */
#include "../src/dxt_encode.h"
#include <math.h>
#include <stdio.h>
#include <stdlib.h>

#define W 256
#define H 256
static uint8_t img[W * H * 4], dec[W * H * 4], rgb[W * H * 3], blk[W * H];

static double psnr(const uint8_t *a, const uint8_t *b, int ch_mask) {
    double se = 0; long n = 0;
    for (int i = 0; i < W * H; i++)
        for (int c = 0; c < 4; c++)
            if (ch_mask & (1 << c)) { double d = a[i * 4 + c] - b[i * 4 + c]; se += d * d; n++; }
    return se == 0 ? 99.0 : 10 * log10(255.0 * 255.0 / (se / n));
}

static int fails;
static void check(const char *name, double v, double min) {
    printf("%-28s PSNR %6.2f dB (min %.1f) %s\n", name, v, min, v >= min ? "ok" : "FAIL");
    if (v < min) fails++;
}

static void make(int kind) {
    srand(1234);
    for (int y = 0; y < H; y++)
        for (int x = 0; x < W; x++) {
            uint8_t *p = img + (y * W + x) * 4;
            switch (kind) {
            case 0: p[0] = x; p[1] = y; p[2] = (x + y) / 2; p[3] = 255; break;           /* colour gradient */
            case 1: p[0] = rand(); p[1] = rand(); p[2] = rand(); p[3] = 255; break;      /* noise */
            case 2: p[0] = 200; p[1] = 120; p[2] = 40; p[3] = x; break;                  /* alpha gradient */
            case 3: p[0] = p[1] = p[2] = ((x / 8 + y / 8) & 1) ? 230 : 25; p[3] = 255; break; /* checker */
            }
        }
}

int main(void) {
    static const char *names[] = {"gradient", "noise", "alpha gradient", "checker"};
    static const double min_c[] = {35, 11, 33, 35};       /* uniform RGB noise on 4 points of a line: ~12 dB is the norm */
    for (int k = 0; k < 4; k++) {
        make(k);
        char n[64];
        /* DXT5 */
        dxt5_encode_rows(img, W, blk, 0, H / 4);
        memset(dec, 0, sizeof dec);
        for (int by = 0; by < H / 4; by++)
            for (int bx = 0; bx < W / 4; bx++) {
                const uint8_t *b = blk + (by * (W / 4) + bx) * 16;
                uint8_t *o = dec + (by * 4 * W + bx * 4) * 4;
                dxt_decode_alpha(b, o, W * 4);
                dxt_decode_color(b + 8, o, W * 4, 1);
            }
        snprintf(n, sizeof n, "DXT5 %s (rgb)", names[k]);  check(n, psnr(img, dec, 7), min_c[k]);
        snprintf(n, sizeof n, "DXT5 %s (alpha)", names[k]); check(n, psnr(img, dec, 8), k == 2 ? 40 : 90);
        /* DXT1 */
        for (int i = 0; i < W * H; i++) memcpy(rgb + i * 3, img + i * 4, 3);
        dxt1_encode_rows(rgb, W, blk, 0, H / 4);
        memset(dec, 0, sizeof dec);
        for (int by = 0; by < H / 4; by++)
            for (int bx = 0; bx < W / 4; bx++)
                dxt_decode_color(blk + (by * (W / 4) + bx) * 8, dec + (by * 4 * W + bx * 4) * 4, W * 4, 0);
        for (int i = 0; i < W * H; i++) dec[i * 4 + 3] = img[i * 4 + 3] = 255;
        snprintf(n, sizeof n, "DXT1 %s", names[k]);        check(n, psnr(img, dec, 7), min_c[k]);
    }
    /* ordering rules: flat block -> zero indices, c0 > c1 otherwise */
    uint8_t flat[4 * 4 * 4], out[8]; memset(flat, 77, sizeof flat);
    dxt_encode_color(flat, 16, 4, out);
    if (out[4] | out[5] | out[6] | out[7]) { puts("flat block: indices not 0 FAIL"); fails++; }
    int bad = 0;
    make(1);
    for (int by = 0; by < H / 4; by++)
        for (int bx = 0; bx < W / 4; bx++) {
            dxt_encode_color(img + (by * 4 * W + bx * 4) * 4, W * 4, 4, out);
            if ((out[0] | out[1] << 8) <= (out[2] | out[3] << 8)) bad++;
        }
    printf("noise blocks with c0<=c1: %d %s\n", bad, bad ? "FAIL" : "ok");
    fails += bad != 0;
    puts(fails ? "dxt-selftest FAILED" : "dxt-selftest passed");
    return fails != 0;
}
