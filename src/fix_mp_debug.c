/*
 * fix_mp_debug.c - multiplayer stream string cache, traced (EM4_MPDEBUG=1 logs on stderr, "[mpdbg]").
 *
 * The event stream sends every string once in plain text (flag 1) and afterwards as an index (flag 0);
 * both sides keep a table (this = ECX of the three functions; +0x14 ring array, +0x18 capacity,
 * +0x24 head, +0x2C count):
 *   0x4EDAF0 write(stream, str)  : find in the map -> flag 0 + id, else flag 1 + chars (+ 0x4ED9F0 adds)
 *   0x4ED9F0 add(str)            : copy into the ring, id = count, map node
 *   0x4EDC70 read(stream, dst)   : flag 1 -> chars -> add -> dst.set; flag 0 -> id -> ring[(head+id)%cap]
 * 0x4EDC70 is rewritten here 1:1 (so the id can be seen); an id >= count leaves dst empty, which is
 * what ends in "Prototype not found: " and AddEntity(NULL).
 */
#define RECOMP_GENERATED_CODE
#include "recomp_types.h"
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

void sub_004ED9F0_lifted(void);
void sub_004EDAF0_lifted(void);
#define FIX_LOCALS uint32_t _cf = 0, _flag_a = 0, _flag_b = 0, _flag_k = FK_NONE; (void)_cf

static int mpdbg(void) { static int on = -1; if (on < 0) on = getenv("EM4_MPDEBUG") != NULL; return on; }
static const char *gstr(uint32_t p) { return p ? (const char *)(uintptr_t)ADDR(p) : "(null)"; }

void sub_004ED9F0(void) {
    uint32_t tab = ecx, s = MEM32(esp + 4);
    if (mpdbg()) fprintf(stderr, "[mpdbg] add   tab=%08X count=%d head=%d cap=%d '%s'\n", tab, (int)MEM32(tab + 0x2C), (int)MEM32(tab + 0x24), (int)MEM32(tab + 0x18), gstr(s));
    sub_004ED9F0_lifted();
}

void sub_004EDAF0(void) {
    if (mpdbg()) fprintf(stderr, "[mpdbg] write '%s'\n", gstr(MEM32(esp + 8)));
    sub_004EDAF0_lifted();
}

void sub_004EDC70(void) {
    FIX_LOCALS;
    RECOMP_ENTER(0x004EDC70u);
    uint32_t tab = ecx, stream = MEM32(esp + 4), dst = MEM32(esp + 8);
    uint32_t sv_ebx = ebx, sv_esi = esi, sv_edi = edi;
    esp -= 0x420;
    uint32_t buf = esp, flagp = buf + 0x400, idxp = buf + 0x408;
    MEM8(flagp) = 0;
    ecx = stream; PUSH32(esp, flagp); RECOMP_ICALL(MEM32(MEM32(stream) + 0x80));
    if (MEM8(flagp)) {
        uint32_t p = buf - 1;
        do {
            p++;
            ecx = stream; PUSH32(esp, p); RECOMP_ICALL(MEM32(MEM32(stream) + 0xA0));
        } while (MEM8(p) != 0 && p < buf + 0x3FF);
        MEM8(buf + 0x3FF) = 0;
        ecx = tab; PUSH32(esp, buf); RECOMP_CALL(sub_004ED9F0);
        if (mpdbg()) fprintf(stderr, "[mpdbg] read  new '%s' count=%d\n", gstr(buf), (int)MEM32(tab + 0x2C));
        ecx = dst; PUSH32(esp, buf); RECOMP_ICALL(MEM32(MEM32(dst) + 0x58));
    } else {
        ecx = stream; PUSH32(esp, idxp); RECOMP_ICALL(MEM32(MEM32(stream) + 0xB0));
        int32_t idx = (int32_t)MEM32(idxp), count = (int32_t)MEM32(tab + 0x2C);
        if (idx < count) {
            int32_t pos = ((int32_t)MEM32(tab + 0x24) + idx) % (int32_t)MEM32(tab + 0x18);
            uint32_t val = MEM32(MEM32(tab + 0x14) + (uint32_t)pos * 4);
            if (mpdbg()) fprintf(stderr, "[mpdbg] read  idx=%d count=%d head=%d cap=%d -> '%s'\n", idx, count, (int)MEM32(tab + 0x24), (int)MEM32(tab + 0x18), gstr(val));
            ecx = dst; PUSH32(esp, val); RECOMP_ICALL(MEM32(MEM32(dst) + 0x58));
        } else {
            fprintf(stderr, "[mpdbg] read  MISS idx=%d count=%d head=%d cap=%d tab=%08X (dst stays empty)\n", idx, count, (int)MEM32(tab + 0x24), (int)MEM32(tab + 0x18), tab);
        }
    }
    esp += 0x420;
    ebx = sv_ebx, esi = sv_esi, edi = sv_edi;
    RECOMP_FLAGS_OUT();
    esp += 12;                                        /* ret 8 */
}
