/*
 * em4_fixes.c - lifted functions replaced by hand. Each `void sub_XXXXXXXX(void)`
 * here takes over from the lift (tools/apply_overrides.py renames the lifted
 * definition sub_XXXXXXXX_lifted; make runs it). Compiled like generated code,
 * with the same register globals and macros.
 */
#define RECOMP_GENERATED_CODE
#include "recomp_types.h"
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

void sub_00730940_lifted(void);
void sub_0048CC10_lifted(void);

/* the flag snapshot every lifted function keeps (RECOMP_ENTER/CALL hand it on) */
#define FIX_LOCALS uint32_t _cf = 0, _flag_a = 0, _flag_b = 0, _flag_k = FK_NONE; (void)_cf

/* 0x480F80 / 0x48CC10: a vehicle and what is attached to it (people,
 * equipment). The vehicle keeps two lists, { 0x58C array, 0x598 count } and
 * { 0x59C, 0x5A8 }; an attached object points back with +0x5A4.
 * X->attach(V) (0x48CC10, thiscall, ret 4) takes X out of its old vehicle's
 * list (0x480E60 / 0x480F10 on that vehicle) and into V's; attach(0) only
 * takes it out. Deleting a vehicle (0x480F80) attaches its first entry to 0
 * until the lists are empty; deleting a person (0x4D10C0) attaches it to 0.
 *
 * BFEMP leaves the two sides disagreeing both ways: an entry in V's list that
 * does not point back to V (attach(0) never shortens V's list - the known
 * hang on the way back to the main menu), and an object pointing to V that V
 * does not list (V is deleted, then the object's attach(0) works on freed
 * memory - a crash). So: such an entry is taken out of V's list directly, a
 * deleted vehicle is remembered, and attach(0) from a deleted vehicle only
 * clears the back pointer. */
#define DEAD_N 4096
static uint32_t g_dead[DEAD_N];                       /* open addressing; 1 = a removed slot */
static uint32_t *dead_slot(uint32_t v, int insert) {
    uint32_t h = (v * 0x9E3779B1u) >> 20, *tomb = NULL;
    for (int i = 0; i < DEAD_N; i++, h = (h + 1) & (DEAD_N - 1)) {
        if (g_dead[h] == v) return &g_dead[h];
        if (g_dead[h] == 1 && !tomb) tomb = &g_dead[h];
        if (!g_dead[h]) return insert ? (tomb ? tomb : &g_dead[h]) : NULL;
    }
    return insert ? tomb : NULL;
}
static void dead_add(uint32_t v) { uint32_t *s = dead_slot(v, 1); if (s) *s = v; }
static void dead_del(uint32_t v) { uint32_t *s = dead_slot(v, 0); if (s) *s = 1; }
static int dead_has(uint32_t v) { return dead_slot(v, 0) != NULL; }

static int g_fix_reports;
#define FIX_REPORT(...) do { if (g_fix_reports++ < 20) fprintf(stderr, __VA_ARGS__); } while (0)

/* thiscall f(arg) on obj, ret 4 */
#define THISCALL1(f, obj, arg) do { ecx = (obj); PUSH32(esp, (arg)); RECOMP_CALL(f); } while (0)

static void detach_all(uint32_t self, uint32_t count_off, uint32_t list_off) {
    FIX_LOCALS;
    for (int32_t n; (n = (int32_t)MEM32(self + count_off)) > 0; ) {
        uint32_t x = MEM32(MEM32(self + list_off));
        if (x && MEM32(x + 0x5A4) == self) THISCALL1(sub_0048CC10, x, 0);
        if ((int32_t)MEM32(self + count_off) >= n) {  /* x does not point back: out of our list */
            FIX_REPORT("[fix] 0x480F80: vehicle %08X lists %08X (+%X) which points to %08X; unlisted\n",
                       self, x, count_off, x ? MEM32(x + 0x5A4) : 0);
            if (count_off == 0x598) THISCALL1(sub_00480E60, self, x);
            else                    THISCALL1(sub_00480F10, self, x);
            if ((int32_t)MEM32(self + count_off) >= n) MEM32(self + count_off) = (uint32_t)(n - 1);   /* x was not found either */
        }
    }
}

void sub_00480F80(void) {
    FIX_LOCALS;
    RECOMP_ENTER(0x00480F80u);
    uint32_t self = ecx, saved_esi = esi;
    esi = self;                                       /* the lift keeps this in esi */
    detach_all(self, 0x598, 0x58C);
    detach_all(self, 0x5A8, 0x59C);
    dead_add(self);
    esi = saved_esi;
    RECOMP_FLAGS_OUT();
    esp += 4;                                         /* ret */
}

void sub_0048CC10(void) {
    uint32_t self = ecx, to = MEM32(esp + 4), from = MEM32(self + 0x5A4);
    if (to) dead_del(to);                             /* attached to: alive (a new object at a freed address) */
    if (from && from != to && dead_has(from)) {
        FIX_LOCALS;
        RECOMP_ENTER(0x0048CC10u);
        FIX_REPORT("[fix] 0x48CC10: %08X left deleted vehicle %08X\n", self, from);
        MEM32(self + 0x5A4) = 0;
        if (!to) {
            MEM32(self + 0x138) = 0xFFFFFFFFu;
            RECOMP_FLAGS_OUT();
            esp += 8;                                 /* ret 4 */
            return;
        }
    }
    sub_0048CC10_lifted();                            /* from 0 on: the original attaches */
}

/* 0x730940: String::operator+=(const char *s) (thiscall, ret 4). The string
 * is { vtable 0xA02A60, char *buf (+4), uint32 cap (+8), allocator flag (+12) };
 * 0x479D10 (on this+4) replaces buf with a fresh block of exactly the size
 * asked and drops the old text. So the original copies the whole string
 * (0x730220), regrows to exactly the new length, and sprintf("%s%s")s it back:
 * every append copies everything twice, in lifted byte loops. BFEMP appends
 * thousands of names to one string while it loads (~80 % of the remaining
 * load time). Here the same growth (to exactly the new length + 1, only when
 * cap <= that: other code takes cap for the text's size - over-allocating
 * broke BFEMP's scripts), but the text is kept with one native memcpy. */
void sub_00730940(void) {
    FIX_LOCALS;
    uint32_t self = ecx, s = MEM32(esp + 4);
    if (MEM32(self) != 0x00A02A60u) { sub_00730940_lifted(); return; }   /* a subclass: as written */
    RECOMP_ENTER(0x00730940u);
    uint32_t buf = MEM32(self + 4);
    if (s) {
        size_t cur = buf ? strlen((const char *)(uintptr_t)ADDR(buf)) : 0, add = strlen((const char *)(uintptr_t)ADDR(s));
        char *tail = malloc(add + 1);                 /* s may point into buf */
        memcpy(tail, (const void *)ADDR(s), add + 1);
        if (MEM32(self + 8) <= cur + add + 1) {
            char *old = malloc(cur + 1);
            if (cur) memcpy(old, (const void *)ADDR(buf), cur);
            old[cur] = 0;
            uint32_t want = (uint32_t)(cur + add + 1);
            uint32_t save_esi = esi, save_edi = edi, save_ebx = ebx, save_ebp = ebp;
            ecx = self + 4;
            PUSH32(esp, want);
            RECOMP_CALL(sub_00479D10);                /* thiscall, ret 4 */
            esi = save_esi, edi = save_edi, ebx = save_ebx, ebp = save_ebp;
            buf = MEM32(self + 4);
            if (buf) memcpy((void *)ADDR(buf), old, cur + 1);
            free(old);
        }
        if (buf) memcpy((char *)ADDR(buf) + cur, tail, add + 1);
        free(tail);
    }
    eax = MEM32(self + 4);
    RECOMP_FLAGS_OUT();
    esp += 8;                                         /* ret 4 */
}

/* 0x4D10C0: delete a game object (thiscall (obj), ret 4); it ends in the
 * object's virtual destructor. Leaving a BFEMP game, a vehicle's destructor
 * (0x4FF460) deletes the object it holds directly at +0x538 again although it
 * is already gone: its vtable reads 0x17C, the virtual call lands nowhere,
 * leaves the stack one argument off, and the next destructor runs on NULL
 * (crash). Every Em4 class has its vtable in Em4's .rdata, so an object whose
 * first word points elsewhere is not one; it is left alone. */
void sub_004D10C0_lifted(void);
void sub_004D10C0(void) {
    uint32_t obj = MEM32(esp + 4);
    if (obj) {
        uint32_t vt = MEM32(obj);
        if (vt < 0x009D2000u || vt >= 0x00A86000u) {
            FIX_LOCALS;
            RECOMP_ENTER(0x004D10C0u);
            FIX_REPORT("[fix] 0x4D10C0: object %08X has no Em4 vtable (%08X), not deleted again\n", obj, vt);
            RECOMP_FLAGS_OUT();
            esp += 8;                                 /* ret 4 */
            return;
        }
    }
    sub_004D10C0_lifted();
}

/* 0x4D16E0: `jmp 0x4D10C0` (the vehicle destructor's way in), lifted as its own
 * copy of the body; through the guarded entry instead. */
void sub_004D16E0(void) { sub_004D10C0(); }
