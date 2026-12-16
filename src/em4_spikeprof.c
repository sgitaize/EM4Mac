/*
 * em4_spikeprof.c - what the main thread does in slow frames (diagnosis of stutter).
 *
 * EM4_SPIKEPROF=<ms> (e.g. 25): a sampler thread suspends the main thread every
 * EM4_SPIKEPROF_US microseconds (default 1000), reads pc/lr and walks the frame-pointer chain
 * (arm64, the lift and the runtime keep frame pointers), and keeps the stacks in a ring.
 * At every SwapBuffers (em4_spikeprof_swap, from opengl32.c) a frame longer than <ms> writes
 * its stacks to EM4_SPIKEPROF_OUT (default <tmp>/em4_spikes.txt):
 *   "S <t_ms> <frame_ms> <nsamples>" then one line per sample: "T<thread> <hex pc> <hex caller> ..."
 * Every 100th normal frame is written as "N ..." in the same form, as a baseline.
 * Each stack line starts with "T<thread>" (T0 = main thread); EM4_SPIKEPROF_ALL=1 samples every
 * thread, to see who holds the machine (host_lite.c lock) while the main thread waits.
 * The first line "slide <hex>" is the image slide; tools/spikeprof.py symbolizes with atos.
 * Off unless the variable is set; no effect on the game otherwise.
 */
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <pthread.h>
#include <unistd.h>
#include <mach/mach.h>
#include <mach/mach_time.h>
#include <mach-o/dyld.h>

#define DEPTH 32
#define RING  65536
typedef struct { uint64_t t; uint32_t n, tid; uint64_t pc[DEPTH]; } sample_t;

static sample_t *g_ring;
static volatile uint64_t g_widx;              /* next write position (monotonic) */
static thread_t g_main;
static uintptr_t g_stk_lo, g_stk_hi;
static int g_on = -1, g_period_us = 1000;
static double g_thresh_us;
static FILE *g_out;
static mach_timebase_info_data_t g_tb;

static uint64_t now_us(void) { return mach_absolute_time() * g_tb.numer / g_tb.denom / 1000; }

/* one stack of thread th (suspended by the caller); bounds from its pthread, if it has one */
static void take(thread_t th, sample_t *s) {
    arm_thread_state64_t st;
    mach_msg_type_number_t cnt = ARM_THREAD_STATE64_COUNT;
    s->n = 0, s->tid = th;
    if (thread_get_state(th, ARM_THREAD_STATE64, (thread_state_t)&st, &cnt) != KERN_SUCCESS) return;
    uintptr_t lo = g_stk_lo, hi = g_stk_hi;
    if (th != g_main) {
        pthread_t pt = pthread_from_mach_thread_np(th);
        if (!pt) { lo = hi = 0; }
        else hi = (uintptr_t)pthread_get_stackaddr_np(pt), lo = hi - pthread_get_stacksize_np(pt);
    }
    s->pc[s->n++] = arm_thread_state64_get_pc(st);
    s->pc[s->n++] = arm_thread_state64_get_lr(st);
    uintptr_t fp = arm_thread_state64_get_fp(st);
    while (s->n < DEPTH && fp >= lo && fp + 16 <= hi && !(fp & 7)) {
        uintptr_t next = ((uintptr_t *)fp)[0], ret = ((uintptr_t *)fp)[1];
        if (!ret) break;
        s->pc[s->n++] = ret;
        if (next <= fp) break;
        fp = next;
    }
}

/* EM4_SPIKEPROF_ALL=1: every thread of the process (who holds the machine while main waits) */
static int g_all;
static void *sampler(void *arg) {
    (void)arg;
    thread_t me = mach_thread_self();
    for (;;) {
        usleep(g_period_us);
        thread_act_array_t list = NULL;
        mach_msg_type_number_t nl = 0;
        if (g_all && task_threads(mach_task_self(), &list, &nl) != KERN_SUCCESS) nl = 0;
        if (!g_all) list = &g_main, nl = 1;
        uint64_t t = now_us();
        for (mach_msg_type_number_t i = 0; i < nl; i++) {
            thread_t th = list[i];
            if (th == me || thread_suspend(th) != KERN_SUCCESS) continue;
            sample_t *s = &g_ring[g_widx % RING];
            take(th, s);
            thread_resume(th);
            s->t = t;
            __atomic_store_n(&g_widx, g_widx + 1, __ATOMIC_RELEASE);
        }
        if (g_all) {
            for (mach_msg_type_number_t i = 0; i < nl; i++) if (list[i] != g_main) mach_port_deallocate(mach_task_self(), list[i]);
            vm_deallocate(mach_task_self(), (vm_address_t)list, nl * sizeof *list);
        }
    }
    return NULL;
}

static void dump(char kind, uint64_t t0, uint64_t t1) {
    uint64_t w = __atomic_load_n(&g_widx, __ATOMIC_ACQUIRE), lo = w > RING - 64 ? w - (RING - 64) : 0;
    unsigned n = 0;
    for (uint64_t i = lo; i < w; i++) n += g_ring[i % RING].t > t0 && g_ring[i % RING].t <= t1 && g_ring[i % RING].tid == g_main;
    fprintf(g_out, "%c %.1f %.2f %u\n", kind, t0 / 1000.0, (t1 - t0) / 1000.0, n);
    for (uint64_t i = lo; i < w; i++) {
        sample_t *s = &g_ring[i % RING];
        if (s->t <= t0 || s->t > t1) continue;
        fprintf(g_out, "T%u", s->tid == g_main ? 0 : s->tid);
        for (uint32_t k = 0; k < s->n; k++) fprintf(g_out, " %llx", (unsigned long long)s->pc[k]);
        fputc('\n', g_out);
    }
}

void em4_spikeprof_swap(void) {
    static uint64_t prev, frames;
    if (g_on < 0) {
        const char *e = getenv("EM4_SPIKEPROF");
        g_on = e && *e && atof(e) > 0;
        if (!g_on) return;
        g_thresh_us = atof(e) * 1000;
        const char *p = getenv("EM4_SPIKEPROF_US");
        if (p && atoi(p) > 0) g_period_us = atoi(p);
        g_all = getenv("EM4_SPIKEPROF_ALL") != NULL;
        mach_timebase_info(&g_tb);
        const char *o = getenv("EM4_SPIKEPROF_OUT");
        char def[1024];
        snprintf(def, sizeof def, "%s/em4_spikes.txt", getenv("TMPDIR") ? getenv("TMPDIR") : "/tmp");
        g_out = fopen(o && *o ? o : def, "w");
        g_ring = calloc(RING, sizeof *g_ring);
        if (!g_out || !g_ring) { g_on = 0; return; }
        setvbuf(g_out, NULL, _IOFBF, 1 << 20);
        fprintf(g_out, "slide %llx\n", (unsigned long long)_dyld_get_image_vmaddr_slide(0));
        pthread_t self = pthread_self();
        g_stk_hi = (uintptr_t)pthread_get_stackaddr_np(self);
        g_stk_lo = g_stk_hi - pthread_get_stacksize_np(self);
        g_main = mach_thread_self();
        pthread_t th;
        pthread_create(&th, NULL, sampler, NULL);
        fprintf(stderr, "[spikeprof] frames > %.0f ms, sampling every %d us -> %s\n", g_thresh_us / 1000, g_period_us, o && *o ? o : def);
        prev = now_us();
        return;
    }
    if (!g_on) return;
    uint64_t t = now_us();
    if (t - prev > g_thresh_us) dump('S', prev, t);
    else if (++frames % 100 == 0) dump('N', prev, t);
    if (frames % 600 == 0) fflush(g_out);
    prev = t;
}
