/*
 * fix_fmsvehicles.c - positions of the vehicles for the FMS map (launcher/FMS.swift).
 *
 * All game objects sit in a tree on the object manager [0xA93F18] (+4: count,
 * +8: root; node: +0 parent, +4 left, +8 right, +0x10 object, +0x18 skip flag),
 * walked in order the same way Game::GetActors (0x8BB230) does with 0x57EBE0
 * (first) / 0x45F2D0 (next). An object has its type at +0x28 (Actor::GetType,
 * 0x871610; 8 = ACTOR_VEHICLE, parked civil cars included; 64 = ACTOR_VIRTUAL), its id at +0x2C and a
 * hidden flag at +0x65 (Actor::IsHidden, 0x871630); hidden ones are left out.
 *
 * Name and position come through the script's own Actor methods, on a script
 * Actor built on the guest stack the way 0x871920 builds one
 * { vtable 0xA1EF28, id, object }:
 *   0x871480 Actor::GetName()          thiscall -> const char *
 *   0x8714D0 Actor::GetPosition(Vector *out) thiscall, ret 4 (x, y, z floats)
 * Both first check that the id still names a live object (vtable +0x10).
 *
 * Once a second, after a frame of the main loop (0x477A60, drawing and
 * present; 0x477EF0 calls it every frame, in menus too) and only while a map
 * runs ([0xA93F20] set, objects in the tree), the vehicles go to $EM4_USER/fahrzeuge.txt (default
 * ~/Library/Application Support/em4-recomp), replaced as a whole, tab separated:
 *   # <unix time>
 *   <id>  <x>  <y>  <z>  <name as the game has it>
 *   # <number of lines>                          (last line: the file is whole)
 * The launcher matches the names to the radio call signs of the mod profile.
 * Offenders (persons, type 16, role ROLE_GANGSTER=3, not arrested) go in as well, named "!taeter <fleeing 0/1>":
 * Person::GetRole 0x872270 / IsFleeing 0x873110 read [obj+0x528]+4 / +8, IsArrested 0x8720B0 reads [obj+0x588]
 * (script Person = { vtbl, id, ., ., object }). On the game's minimap they are the small yellow symbols (e.g. a
 * shoplifter running away). EM4_FMS_TAETER=0 leaves them out.
 * Victims: Person::IsVictim (0x8740F0) = the object's tag set (obj+4) holds "v" (0x72E7F0 with a game string built
 * from 0x9EA058 by 0x72ED60, freed by 0x72F0A0) - the same test the game's victim counter uses; plus the injury state
 * [obj+0x4D8] (Person::IsInjured 0x872110 >= 1, IsComatose 0x872130 == 2, IsDead 0x872150 == 3; 0 written as 1) as "!opfer <state> <hidden 0/1>" - the small red symbols on the minimap; the
 * game's own counter (ID_TOOLTIP_VICTIMS "Opfer, die sich noch im Einsatzgebiet befinden") is compared in the log.
 * EM4_FMS_VEHICLES=0 turns it off; =all writes every named object with its
 * type in front of the id (to check the type value).
 */
#define RECOMP_GENERATED_CODE
#include "recomp_types.h"
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/time.h>

void sub_00477A60_lifted(void);
void sub_00871480(void);
void sub_008714D0(void);
void sub_0072ED60(void);                              /* game string ctor (thiscall, const char *) */
void sub_0072E7F0(void);                              /* tag set contains string (cdecl: set, string) */
void sub_0072F0A0(void);                              /* game string dtor (thiscall) */

#define FIX_LOCALS uint32_t _cf = 0, _flag_a = 0, _flag_b = 0, _flag_k = FK_NONE; (void)_cf

#define OBJ_MGR    0x00A93F18u
#define ACTOR_VTBL 0x00A1EF28u
#define TYPE_VEHICLE 8u
#define TYPE_PERSON 16u
#define ROLE_GANGSTER 3u
#define MAX_NODES  200000

static int g_mode = -1;
static int g_taeter = 1;                              /* EM4_FMS_TAETER=0: no offenders */                               /* 0 off, 1 vehicles, 2 all named objects */
static char g_path[1024], g_tmp[1040];
static double g_next;

static double fv_now(void) { struct timeval tv; gettimeofday(&tv, NULL); return tv.tv_sec + tv.tv_usec / 1e6; }

static void fv_init(void) {
    const char *e = getenv("EM4_FMS_VEHICLES");
    g_mode = !e || !*e ? 1 : !strcmp(e, "0") ? 0 : !strcmp(e, "all") ? 2 : 1;
    const char *tt = getenv("EM4_FMS_TAETER");
    g_taeter = !(tt && !strcmp(tt, "0"));
    const char *u = getenv("EM4_USER"), *h = getenv("HOME");
    if (u && *u) snprintf(g_path, sizeof g_path, "%s/fahrzeuge.txt", u);
    else snprintf(g_path, sizeof g_path, "%s/Library/Application Support/em4-recomp/fahrzeuge.txt", h ? h : ".");
    snprintf(g_tmp, sizeof g_tmp, "%s.tmp", g_path);
}

/* at program start, so the launcher never shows vehicles of an earlier run */
__attribute__((constructor)) static void fv_clear_early(void) { fv_init(); if (g_mode) remove(g_path); }

/* in-order successor in the object tree (0x45F2D0) */
static uint32_t fv_next(uint32_t n) {
    for (;;) {
        uint32_t r = MEM32(n + 8);
        if (r) { n = r; while (MEM32(n + 4)) n = MEM32(n + 4); }
        else {
            uint32_t p = MEM32(n);
            while (p && MEM32(p + 8) == n) { n = p; p = MEM32(p); }
            n = p;
        }
        if (!n || !MEM8(n + 0x18)) return n;
    }
}

static uint32_t fv_first(uint32_t tree) {
    uint32_t n = MEM32(tree + 4);
    if (!n) return 0;
    while (MEM32(n + 4)) n = MEM32(n + 4);
    return !MEM8(n + 0x18) ? n : fv_next(n);
}

static void fv_scan(void) {
    FIX_LOCALS;
    uint32_t mgr = MEM32(OBJ_MGR);
    if (!mgr || (int32_t)MEM32(mgr + 4) <= 0) return;
    FILE *f = fopen(g_tmp, "w");
    if (!f) return;
    uint32_t r_eax = eax, r_ecx = ecx, r_edx = edx, r_ebx = ebx, r_esi = esi, r_edi = edi, r_ebp = ebp, r_esp = esp;
    uint32_t base = (r_esp - 0x400u) & ~0xFu;          /* free guest stack below the caller's */
    uint32_t act = base + 0x100, vec = base + 0x110, vstr = base + 0x140;   /* vstr: game string "v" (0x40 bytes) */
    esp = base; PUSH32(esp, 0x009EA058u); ecx = vstr;
    RECOMP_CALL(sub_0072ED60);
    int count = 0, nodes = 0, noname = 0, roles[6] = {0};
    static int dbg = 1;
    fprintf(f, "# %.3f\n", fv_now());
    for (uint32_t n = fv_first(mgr + 4); n && nodes < MAX_NODES; n = fv_next(n), nodes++) {
        uint32_t obj = MEM32(n + 0x10);
        if (!obj) continue;
        uint32_t type = MEM32(obj + 0x28);
        int offender = -1;                            /* person: -1 no offender, else fleeing 0/1 */
        int victim = 0;                               /* person: injury state 1 injured, 2 comatose, 3 dead */
        if (type == TYPE_PERSON) {
            uint32_t r = MEM32(obj + 0x528);
            if (r >= 0x10000u) {
                uint32_t role = MEM32(r + 4);
                if (role <= 5) roles[role]++;
                if (role == ROLE_GANGSTER && !MEM8(obj + 0x588) && g_taeter) offender = MEM8(r + 8) ? 1 : 0;
            }
            /* victims: second pass below over the game's person list, rule of the victim counter 0x8BD640 */
        }
        if (g_mode == 1 && type != TYPE_VEHICLE && offender < 0 && !victim) continue;
        int hidden = MEM8(obj + 0x65) != 0;           /* hidden (Actor::IsHidden 0x871630), e.g. BFEMP's parking helpers P_03_44_01 */
        if (hidden && !victim) continue;              /* hidden victims (in houses ...) still count for the FMS total, "!opfer <state> 1" */
        MEM32(act) = ACTOR_VTBL; MEM32(act + 4) = MEM32(obj + 0x2C); MEM32(act + 8) = obj;
        char name[64];
        if (offender >= 0) snprintf(name, sizeof name, "!taeter %d", offender);
        else if (victim) snprintf(name, sizeof name, "!opfer %d %d", victim, hidden);
        else {
            esp = base; ecx = act;
            RECOMP_CALL(sub_00871480);
            uint32_t np = eax;
            if (!np || !MEM8(np)) { noname++; continue; }
            int k = 0;
            for (; k < 63; k++) {
                char c = (char)MEM8(np + k);
                if (!c) break;
                name[k] = (c == '\t' || c == '\r' || c == '\n') ? ' ' : c;
            }
            name[k] = 0;
        }
        esp = base; PUSH32(esp, vec); ecx = act;
        RECOMP_CALL(sub_008714D0);
        float p[3];
        memcpy(p, (const void *)ADDR(vec), sizeof p);
        if (g_mode == 2) fprintf(f, "%u\t", type);
        fprintf(f, "%u\t%.1f\t%.1f\t%.1f\t%s\n", MEM32(obj + 0x2C), p[0], p[1], p[2], name);
        count++;
    }
    /* Victims like the game's counter "Opfer im Einsatzgebiet" = GetNumInjuredPersonNotOnTransport (0x8BD640):
     * person list [0xA93F18]+0x64 (same tree layout), person = node+0x10; not an animal (role 5), injury state
     * [p+0x4D8] >= 1, and not carried away: carrier [p+0x5A0] == 0, or carrier's [c+0x5C8] type 0 / 0x19..0x1D
     * (0x4F2830) or 0x66. Dead persons (3) count too (the counter's default argument 0). */
    int victims = 0;
    if (g_taeter) {
        int pn = 0;
        for (uint32_t n = fv_first(mgr + 0x64); n && pn < MAX_NODES; n = fv_next(n), pn++) {
            uint32_t ps = MEM32(n + 0x10);
            if (!ps) continue;
            uint32_t r = MEM32(ps + 0x528);
            if (r >= 0x10000u && MEM32(r + 4) == 5) continue;
            uint32_t st = MEM32(ps + 0x4D8);
            if ((int32_t)st < 1) continue;
            uint32_t c = MEM32(ps + 0x5A0);
            if (c) {
                uint32_t ty = MEM32(c + 0x5C8), k = ty ? MEM32(ty + 4) : 0xFFFFFFFFu;
                int ok = ty && (k == 0 || (k >= 0x19 && k <= 0x1D));
                if (!ok && !(ty && k == 0x66)) continue;
            }
            int hidden = MEM8(ps + 0x65) != 0;
            if (hidden) continue;                         /* BFEMP keeps ~100 injured helpers hidden off the map; the HUD does not count them */
            MEM32(act) = ACTOR_VTBL; MEM32(act + 4) = MEM32(ps + 0x2C); MEM32(act + 8) = ps;
            esp = base; PUSH32(esp, vec); ecx = act;
            RECOMP_CALL(sub_008714D0);
            float p[3];
            memcpy(p, (const void *)ADDR(vec), sizeof p);
            if (g_mode == 2) fprintf(f, "%u\t", TYPE_PERSON);
            fprintf(f, "%u\t%.1f\t%.1f\t%.1f\t!opfer %d %d\n", MEM32(ps + 0x2C), p[0], p[1], p[2], st <= 3 ? (int)st : 1, hidden);
            victims++; count++;
        }
    }
    esp = base; ecx = vstr;
    RECOMP_CALL(sub_0072F0A0);
    eax = r_eax; ecx = r_ecx; edx = r_edx; ebx = r_ebx; esi = r_esi; edi = r_edi; ebp = r_ebp; esp = r_esp;
    if (dbg > 0 && nodes > 0) { dbg--; fprintf(stderr, "[fmsveh] first scan with objects: %d objects, %d written, %d without name\n", nodes, count, noname); }
    static int last_vic = -1;
    if (victims != last_vic) { last_vic = victims; fprintf(stderr, "[fmsveh] Opfer wie Spielzaehler: %d\n", victims); }
    static int last_gang = -1;                        /* persons per role whenever the number of offenders changes */
    if (roles[ROLE_GANGSTER] != last_gang) {
        last_gang = roles[ROLE_GANGSTER];
        fprintf(stderr, "[fmsveh] Personen je Rolle: unbekannt %d, zivil %d, Einsatzkraft %d, Taeter %d, ertrinkend %d, Tier %d\n",
                roles[0], roles[1], roles[2], roles[3], roles[4], roles[5]);
    }
    fprintf(f, "# %d\n", count);
    fclose(f);
    rename(g_tmp, g_path);
}

void kartierer_frame(void);                           /* fix_kartierer.c: camera for the map photographer, before drawing */

void mpa_autoinit_tick(void);                          /* fix_mpaufteilung.c: host starts the stations by itself */
void sub_00477A60(void) {
    kartierer_frame();
    sub_00477A60_lifted();
    mpa_autoinit_tick();
    if (g_mode < 0) fv_init();
    if (!g_mode || !MEM32(0x00A93F20u)) return;
    double t = fv_now();
    if (t < g_next) return;
    g_next = t + 1.0;
    fv_scan();
}
