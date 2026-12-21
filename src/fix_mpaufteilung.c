/*
 * fix_mpaufteilung.c - unit split in multiplayer (launcher: Multiplayer > Aufteilung der Wachen, docs/MP-AUFTEILUNG.md).
 *
 * Mods like Bieberfelde hand out vehicles per station: a "Leitstand" vehicle (e.g. Feuerwehr_BF01) is
 * bought, its command (VCmdStartInit / DUMMYStartSpawn) creates the station's vehicles and gives each the
 * Leitstand's owner:  v.SetPlayerMP(Caller->GetPlayerMP());
 * So the owner of a station is whatever Actor::GetPlayerMP returns for its Leitstand. This hook answers that
 * question from a table the launcher writes, so one click on "Initialisieren" gives the station to the player
 * the host planned - no matter who bought the Leitstand. No mod file is changed (MP content check stays equal).
 *
 * Script API (CINT stubs found through G__memfunc_setup and the method names):
 *   0x8655B0 Actor::GetPlayerMP()      thiscall, this = script object { vtbl, id, actor, object }; [object+0x498]
 *            or -1 when not in a multiplayer game (game mode [[0xA93F20]+0x210] via 0x622340)
 *   0x865520 Actor::GetPrototypeName() thiscall -> const char *  (e.g. "Feuerwehr_BF01")
 *   0x622C70 number of players         thiscall on the game [0xA93F20]: counts the 4 slots at +0x250 (0xA8 each);
 *            SetPlayerMP (0x8655F0) accepts 0 <= p < that number
 *
 * Table: $EM4_USER/mp-aufteilung.txt (default ~/Library/Application Support/em4-recomp), only present when the
 * host switched the split on. Lines "<players> <prototype name> <player 1..4>", '#' comments, e.g.
 *   2 Feuerwehr_BF01 1
 * Player n is index n-1 (1 = host). Without a line for the running player count nothing changes.
 * Log lines on stderr: "[mpauf] ...". EM4_MPAUF=0 turns it off.
 *
 * Automatic start (mpa_autoinit_tick, called every frame from fix_fmsvehicles.c): on the host of a multiplayer game
 * the stations of the table for the running player count are created and initialised once, ~10 s after the game
 * world is up - what Bieberfelde's single-player "BFE_ALL" does (Scripts/Game/Command/VCmdStart.script):
 *   Vehicle v = Game::CreateVehicle("mod:Prototypes/Vehicles/__Leitstand/<proto>.e4p", "Unnamed");
 *   v.PushActionWait(ACTION_NEWLIST, 2*i);  v.PushActionExecuteCommand(ACTION_APPEND, "VCmdStartInit", &v, 0, false);
 * Natives (from the CINT stubs 0x8903A0 / 0x880270 / 0x882010):
 *   0x8BA7E0 Game::CreateVehicle  cdecl (Vehicle *ret, const char *proto, const char *name); 0x874BC0 = ~Vehicle
 *   0x869350 Actor::PushActionWait            thiscall (int mode, float seconds), ret 8
 *   0x86A2B0 Actor::PushActionExecuteCommand  thiscall (int mode, const char *cmd, Actor *target, int child, bool), ret 0x14
 *   ACTION_APPEND = 0, ACTION_NEWLIST = 4 (enum strings in the exe)
 * Host = the game listens for TCP (hle_net_host from wsock32.c); multiplayer = 0x622340([game+0x210]) as in GetPlayerMP.
 * EM4_MPAUF_AUTO=0 turns only the automatic start off.
 */
#define RECOMP_GENERATED_CODE
#include "recomp_types.h"
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/time.h>

void sub_008655B0_lifted(void);
void sub_008655F0_lifted(void);
void sub_00865520(void);
void sub_00622C70(void);
void sub_00622340(void);
void sub_008BA7E0(void);
void sub_00874BC0(void);
void sub_00869350(void);
void sub_0086A2B0(void);
extern volatile int hle_net_host;

#define FIX_LOCALS uint32_t _cf = 0, _flag_a = 0, _flag_b = 0, _flag_k = FK_NONE; (void)_cf
#define GAME_PTR 0x00A93F20u
#define MAXE 128

typedef struct { int n; char proto[48]; int player; } MpaEntry;
static MpaEntry g_e[MAXE];
static int g_ne = -1;                                  /* -1: not read yet */
static int g_trace = -1;                               /* EM4_MPAUF_TRACE=1: every GetPlayerMP/SetPlayerMP of the scripts */

static int mpa_trace(void) { if (g_trace < 0) { const char *e = getenv("EM4_MPAUF_TRACE"); g_trace = e && *e && strcmp(e, "0"); } return g_trace; }
static double mpa_now(void) { struct timeval tv; gettimeofday(&tv, NULL); return tv.tv_sec + tv.tv_usec / 1e6; }

/* prototype name of a script object (this = { vtbl, id, actor, object }) via 0x865520; registers kept */
static void mpa_proto(uint32_t self, char *out, int cap) {
    FIX_LOCALS;
    out[0] = 0;
    uint32_t r_eax = eax, r_ecx = ecx, r_edx = edx, r_ebx = ebx, r_esi = esi, r_edi = edi, r_ebp = ebp, r_esp = esp;
    esp = (r_esp - 0x200u) & ~0xFu; ecx = self;
    RECOMP_CALL(sub_00865520);
    uint32_t np = eax;
    if (np) { int k = 0; for (; k < cap - 1; k++) { char c = (char)MEM8(np + k); if (!c) break; out[k] = c; } out[k] = 0; }
    eax = r_eax; ecx = r_ecx; edx = r_edx; ebx = r_ebx; esi = r_esi; edi = r_edi; ebp = r_ebp; esp = r_esp;
}

static void mpa_load(void) {
    g_ne = 0;
    const char *off = getenv("EM4_MPAUF");
    if (off && !strcmp(off, "0")) return;
    char path[1024];
    const char *u = getenv("EM4_USER"), *h = getenv("HOME");
    if (u && *u) snprintf(path, sizeof path, "%s/mp-aufteilung.txt", u);
    else snprintf(path, sizeof path, "%s/Library/Application Support/em4-recomp/mp-aufteilung.txt", h ? h : ".");
    FILE *f = fopen(path, "r");
    if (!f) return;
    char line[256];
    while (fgets(line, sizeof line, f) && g_ne < MAXE) {
        if (line[0] == '#') continue;
        MpaEntry e;
        if (sscanf(line, "%d %47s %d", &e.n, e.proto, &e.player) == 3 && e.n >= 1 && e.n <= 4 && e.player >= 1 && e.player <= 4)
            g_e[g_ne++] = e;
    }
    fclose(f);
    fprintf(stderr, "[mpauf] %d Zuordnungen aus %s\n", g_ne, path);
}

/* Actor::GetPlayerMP */
void sub_008655B0(void) {
    if (g_ne < 0) mpa_load();
    uint32_t self = ecx;
    sub_008655B0_lifted();                             /* returns, eax = owner or -1 */
    int32_t real = (int32_t)eax;
    if (mpa_trace() && real >= 0) {
        char pn[64]; mpa_proto(self, pn, sizeof pn);
        uint32_t obj = MEM32(self + 0xC);
        fprintf(stderr, "[mpauf] %.3f GetPlayerMP %s id=%u -> %d\n", mpa_now(), pn[0] ? pn : "?", obj ? MEM32(obj + 0x2C) : 0, real);
    }
    if (g_ne == 0 || real < 0) return;                 /* no table, or not multiplayer */
    FIX_LOCALS;
    uint32_t r_eax = eax, r_ecx = ecx, r_edx = edx, r_ebx = ebx, r_esi = esi, r_edi = edi, r_ebp = ebp, r_esp = esp;
    uint32_t base = (r_esp - 0x200u) & ~0xFu;          /* free guest stack below the caller's */
    esp = base; ecx = self;
    RECOMP_CALL(sub_00865520);
    uint32_t np = eax;
    char proto[48] = "";
    if (np) { int k = 0; for (; k < 47; k++) { char c = (char)MEM8(np + k); if (!c) break; proto[k] = c; } proto[k] = 0; }
    int players = 0;
    uint32_t game = MEM32(GAME_PTR);
    if (proto[0] && game) { esp = base; ecx = game; RECOMP_CALL(sub_00622C70); players = (int)eax; }
    eax = r_eax; ecx = r_ecx; edx = r_edx; ebx = r_ebx; esi = r_esi; edi = r_edi; ebp = r_ebp; esp = r_esp;
    static int dumped;
    if (!dumped && game) {                             /* once: what the 4 player slots hold (index -> name?) */
        dumped = 1;
        for (int sl = 0; sl < 4; sl++) {
            uint32_t b = game + 0x250 + sl * 0xA8;
            char txt[200]; int k = 0;
            for (int o = 0; o < 0xA8 && k < 190; o++) {
                uint8_t c = MEM8(b + o);
                txt[k++] = (c >= 0x20 && c < 0x7F) ? (char)c : '.';
            }
            txt[k] = 0;
            fprintf(stderr, "[mpauf] Platz %d: %08X %08X %08X %08X |%s|\n", sl, MEM32(b), MEM32(b + 4), MEM32(b + 8), MEM32(b + 12), txt);
        }
    }
    if (!proto[0] || players < 1) return;
    for (int i = 0; i < g_ne; i++) {
        if (g_e[i].n != players || strcmp(g_e[i].proto, proto)) continue;
        int want = g_e[i].player - 1;
        if (want >= players) return;
        static int logged;
        if (logged < 40) { logged++; fprintf(stderr, "[mpauf] %s: Spieler %d (Index %d, vorher %d, %d Spieler)\n", proto, want + 1, want, real, players); }
        eax = (uint32_t)want;
        return;
    }
}

/* Actor::SetPlayerMP(int) - only traced */
void sub_008655F0(void) {
    if (mpa_trace()) {
        uint32_t self = ecx; int32_t v = (int32_t)MEM32(esp + 4);
        char pn[64]; mpa_proto(self, pn, sizeof pn);
        uint32_t obj = MEM32(self + 0xC);
        fprintf(stderr, "[mpauf] %.3f SetPlayerMP %s id=%u <- %d\n", mpa_now(), pn[0] ? pn : "?", obj ? MEM32(obj + 0x2C) : 0, v);
    }
    sub_008655F0_lifted();
}

/* ---- automatic start of the stations on the host (see header) ---- */
static void mpa_wstr(uint32_t a, const char *s) { do { MEM8(a++) = (uint8_t)*s; } while (*s++); }

void mpa_autoinit_tick(void) {
    static int state;                                  /* 0 wait for game, 1 counting down, 2 done for this game */
    static double t_go;
    static int auto_on = -1;
    if (auto_on < 0) { const char *e = getenv("EM4_MPAUF_AUTO"); auto_on = !(e && !strcmp(e, "0")); }
    if (!auto_on) return;
    if (g_ne < 0) mpa_load();
    uint32_t game = MEM32(GAME_PTR);
    if (!game) { state = 0; return; }                  /* back in the menu: next game starts again */
    if (state == 2 || g_ne == 0 || !hle_net_host) return;
    FIX_LOCALS;
    uint32_t r_eax = eax, r_ecx = ecx, r_edx = edx, r_ebx = ebx, r_esi = esi, r_edi = edi, r_ebp = ebp, r_esp = esp;
    uint32_t base = (r_esp - 0x800u) & ~0xFu;          /* scratch: stack at base, data above it */
    esp = base; PUSH32(esp, MEM32(game + 0x210));
    RECOMP_CALL(sub_00622340);
    int mp = (eax & 0xFF) != 0;
    int players = 0;
    if (mp) { esp = base; ecx = game; RECOMP_CALL(sub_00622C70); players = (int)eax; }
    /* the lobby is multiplayer with players too: wait until the map is loaded (object tree filled, as fix_fmsvehicles.c) */
    uint32_t mgr = MEM32(0x00A93F18u);
    int world = mgr && (int32_t)MEM32(mgr + 4) > 1000;
    if (!mp || players < 2 || !world) { eax = r_eax; ecx = r_ecx; edx = r_edx; ebx = r_ebx; esi = r_esi; edi = r_edi; ebp = r_ebp; esp = r_esp; return; }
    double now = mpa_now();
    if (state == 0) { state = 1; t_go = now + 20.0; fprintf(stderr, "[mpauf] Mehrspielerpartie als Host, Karte geladen (%d Objekte), %d Spieler: Wachen starten in 20 s\n", (int)MEM32(mgr + 4), players); }
    if (now < t_go) { eax = r_eax; ecx = r_ecx; edx = r_edx; ebx = r_ebx; esi = r_esi; edi = r_edi; ebp = r_ebp; esp = r_esp; return; }
    state = 2;
    uint32_t vb = base + 0x100, s_proto = base + 0x180, s_name = base + 0x280, s_cmd = base + 0x2A0;
    mpa_wstr(s_name, "Unnamed"); mpa_wstr(s_cmd, "VCmdStartInit");
    int k = 0;
    for (int i = 0; i < g_ne; i++) {
        if (g_e[i].n != players) continue;
        char path[160];
        snprintf(path, sizeof path, "mod:Prototypes/Vehicles/__Leitstand/%s.e4p", g_e[i].proto);
        mpa_wstr(s_proto, path);
        for (int z = 0; z < 0x40; z += 4) MEM32(vb + z) = 0;
        esp = base; PUSH32(esp, s_name); PUSH32(esp, s_proto); PUSH32(esp, vb);
        RECOMP_CALL(sub_008BA7E0);
        if (!MEM32(vb + 0xC) && !MEM32(vb + 0x8)) { fprintf(stderr, "[mpauf] %s: Leitstand nicht erzeugt\n", g_e[i].proto); continue; }
        union { float f; uint32_t u; } w; w.f = 2.0f * (float)k;
        esp = base; PUSH32(esp, w.u); PUSH32(esp, 4u); ecx = vb;          /* ACTION_NEWLIST */
        RECOMP_CALL(sub_00869350);
        esp = base; PUSH32(esp, 0u); PUSH32(esp, 0u); PUSH32(esp, vb); PUSH32(esp, s_cmd); PUSH32(esp, 0u); ecx = vb;   /* ACTION_APPEND */
        RECOMP_CALL(sub_0086A2B0);
        esp = base; ecx = vb;
        RECOMP_CALL(sub_00874BC0);
        fprintf(stderr, "[mpauf] automatisch: %s fuer Spieler %d (nach %d s)\n", g_e[i].proto, g_e[i].player, 2 * k);
        k++;
    }
    fprintf(stderr, "[mpauf] %d Wachen automatisch gestartet\n", k);
    eax = r_eax; ecx = r_ecx; edx = r_edx; ebx = r_ebx; esi = r_esi; edi = r_edi; ebp = r_ebp; esp = r_esp;
}
