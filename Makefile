# em4-recomp: Em4.exe + DLL-Lifts + win32hle (based, macOS arm64)
#
#   make -j7          # Lift-Objekte + Runtime + Link -> build/em4
#
# Erwartet je Image einen Lift in build/<name>_gen
# (python -m tools <pe> --all -o build/<name>_gen, aus vendor/pcrecomp).

PCR      := vendor/pcrecomp/runtime
OBJ      ?= build/obj2
EXE      ?= build/em4
MEM_BASE := 0x100000000000ull
IMAGES   := em4 msvcr71 msvcp71 vbase71 vision71
# GEN=2 builds from build/<img>_gen2 (a second lift beside the first, e.g. with
# other lifter settings); give it its own OBJ and EXE
GEN      ?= 2
# pcrecomp opt-ins (recomp_types.h): registers as locals in each lifted body,
# the x87 stack as a moving pointer, guest memory not volatile. Together ~+45 %
# fps in game over the defaults; -fno-strict-aliasing is required (MEM32 and
# MEMF alias; without it msvcr71's frexp/ldexp miscompile and Vorbis music
# decodes to full-scale noise)
LIFTDEFS ?= -DRECOMP_LOCAL_REGS

CC       := cc
PY       := .venv/bin/python
FFMPEG   := libavformat libavcodec libswscale libswresample libavutil
# DEPS=build/deps/prefix (tools/build_deps.sh): eigene Bibliotheken statt Homebrew. Flags nur aus
# $(DEPS)/lib/pkgconfig (PKG_CONFIG_LIBDIR, Homebrew zieht nicht mit); Laufzeit-Objekte und Link
# mit -mmacosx-version-min=14.0; die Lift-Objekte auch (bestehende in $(OBJ) werden dafür nicht neu gebaut)
ifdef DEPS
PKGCONF  := PKG_CONFIG_PATH= PKG_CONFIG_LIBDIR='$(abspath $(DEPS))/lib/pkgconfig' pkg-config
MINOS    := -mmacosx-version-min=14.0
else
PKGCONF  := pkg-config
MINOS    :=
endif
SDL      := $(shell $(PKGCONF) --cflags sdl2 SDL2_ttf $(FFMPEG)) -DHLE_WITH_FFMPEG
SDL_LIBS := $(shell $(PKGCONF) --libs sdl2 SDL2_ttf $(FFMPEG))
# Release switches (recomp_types.h, docs/LIFTER-V3.md B5/D3/C), each A/B-able on its own; they go into every
# compile (lift, fixes, runtime), so a variant needs its own OBJ/RTOBJ/EXE. Debug build (g_cur_func, ICALL ring,
# old lookup chain): make OPTDEFS= OBJ=build/obj-dbg EXE=build/em4-dbg
#   STEP1: no g_cur_func bookkeeping, no ICALL trace ring, fp_recentre out of line/cold
#   STEP2: inline cache per ICALL/ITAIL site + per-shim trampolines (host_lite.c), lookup_manual off the fast path
STEP1    := -DRECOMP_NO_CURFUNC -DRECOMP_NO_ICALL_TRACE -DRECOMP_FP_COLD
STEP2    := -DRECOMP_ICALL_CACHE
# LIFTER-V3 structural steps (docs/LIFTER-V3.md, lift with tools/lift_gen.sh: GEN=3 = v3 emission,
# GEN=4 = v3 + static x87). The v3 text compiles to the classic protocol without these, so each
# step is a define on the same lift:
#   L1: register file as one struct (D1) + direct tail calls (D2)     L2: + flag liveness (B1)
#   L3: L2 on the static-x87 lift (A; with OPT_GEN += -ffp-contract=off)   L4: + dirty-register sync (B3)
# Debug checks: -DRECOMP_FLAGS_CHECK, -DRECOMP_X87_CHECK, -DRECOMP_REGS_DIRTY_CHECK ([v3-check] on stderr)
V3_L1    := $(STEP1) -DRECOMP_CPU_STRUCT -DRECOMP_DIRECT_TAIL
V3_L2    := $(V3_L1) -DRECOMP_FLAG_LIVENESS
V3_L4    := $(V3_L2) -DRECOMP_REGS_DIRTY
OPTDEFS  ?= $(STEP1) $(STEP2)
DEFS     := -DRECOMP_MEM_BASE=$(MEM_BASE) -DRECOMP_X87_PTR -DRECOMP_MEM_PLAIN $(OPTDEFS)
OPT_GEN  ?= -O1 -fno-strict-aliasing
OPT_RT   := -O1 -g

# DEBUG_FIXES=src/debug/fix_mp_debug.c etc.: diagnostic overrides, not in a normal build
FIXES    := $(wildcard src/fix_*.c src/em4_fixes.c) $(DEBUG_FIXES)
RT_SRC   := $(filter-out %_selftest.c,$(wildcard $(PCR)/win32hle/*.c)) $(filter-out $(FIXES),$(wildcard src/*.c))
# runtime objects; parallel builds: own RTOBJ + EXE each
RTOBJ    ?= $(OBJ)/rt
RT_OBJ   := $(patsubst %.c,$(RTOBJ)/%.o,$(notdir $(RT_SRC)))
DISPATCH := build/dispatch_all$(GEN).c

vpath %.c $(PCR)/win32hle src

all: $(EXE)

# Ein Lift: build/<img>_gen/recomp_NNNN.c -> build/obj/<img>/recomp_NNNN.o
# (die eigene recomp_dispatch.c bleibt draußen, siehe DISPATCH)
define lift
$(1)_OBJ := $$(patsubst build/$(1)_gen$(GEN)/%.c,$(OBJ)/$(1)/%.o,$$(sort $$(wildcard build/$(1)_gen$(GEN)/recomp_[0-9]*.c)))
$(OBJ)/$(1)/%.o: build/$(1)_gen$(GEN)/%.c build/$(1)_gen$(GEN)/recomp_funcs.h $(PCR)/recomp32/recomp_types.h
	@mkdir -p $$(@D)
	$(CC) -c $(OPT_GEN) $(MINOS) -w $(DEFS) $(LIFTDEFS) -I$(PCR)/recomp32 -include build/$(1)_gen$(GEN)/recomp_funcs.h $$< -o $$@
GEN_OBJ += $$($(1)_OBJ)
endef
$(foreach i,$(IMAGES),$(eval $(call lift,$(i))))

$(DISPATCH): $(foreach i,$(IMAGES),build/$(i)_gen$(GEN)/recomp_dispatch.c) tools/merge_dispatch.py
	$(PY) tools/merge_dispatch.py $@ $(foreach i,$(IMAGES),build/$(i)_gen$(GEN))

$(OBJ)/dispatch_all.o: $(DISPATCH)
	@mkdir -p $(@D)
	$(CC) -c -O1 $(MINOS) -w $(DEFS) -I$(PCR)/recomp32 $< -o $@

$(RTOBJ)/%.o: %.c
	@mkdir -p $(@D)
	$(CC) -c $(OPT_RT) $(MINOS) $(VERDEF) -Wall -Wno-unused-function -Wno-unused-but-set-variable $(DEFS) \
	  -I$(PCR)/recomp32 -I$(PCR)/win32hle $(SDL) $< -o $@

# Version (src/em4_version.c): Commit-Hash (+ "-dirty" bei uncommittetem Stand) und Datum; nur dieses Objekt
# wird neu gebaut, wenn sie sich ändern (Stempeldatei wird nur bei Änderung neu geschrieben)
EM4_VERSION      := $(shell git describe --always --dirty --abbrev=7 2>/dev/null || echo dev)
EM4_VERSION_DATE := $(shell date +%d.%m.%Y)
$(RTOBJ)/version.stamp: FORCE
	@mkdir -p $(@D); echo '$(EM4_VERSION) $(EM4_VERSION_DATE)' | cmp -s - $@ || echo '$(EM4_VERSION) $(EM4_VERSION_DATE)' > $@
$(RTOBJ)/em4_version.o: $(RTOBJ)/version.stamp
$(RTOBJ)/em4_version.o: VERDEF := -DEM4_VERSION='"$(EM4_VERSION)"' -DEM4_VERSION_DATE='"$(EM4_VERSION_DATE)"'
FORCE:

# Hand-written replacements for lifted functions (src/em4_fixes.c, src/fix_*.c,
# compiled like generated code) (tools/apply_overrides.py
# renames the lifted definitions sub_X_lifted; run on every make, it only
# touches the files whose overrides changed)
OVR_STAMP := $(shell OVR_GEN='$(GEN)' $(PY) tools/apply_overrides.py $(FIXES) >/dev/null && echo ok)
FIX_OBJ   := $(patsubst src/%.c,$(RTOBJ)/fix/%.o,$(FIXES))
$(RTOBJ)/fix/%.o: src/%.c build/em4_gen$(GEN)/recomp_funcs.h $(PCR)/recomp32/recomp_types.h
	@mkdir -p $(@D)
	$(CC) -c $(OPT_RT) $(MINOS) -w $(DEFS) -I$(PCR)/recomp32 -include build/em4_gen$(GEN)/recomp_funcs.h $< -o $@

$(EXE): $(GEN_OBJ) $(OBJ)/dispatch_all.o $(FIX_OBJ) $(RT_OBJ)
	$(CC) $(MINOS) $^ $(SDL_LIBS) -framework OpenGL -lpthread -lm -o $@
	@cp $(RTOBJ)/version.stamp $@.version   # Version des Binarys für tools/make_app.sh (Info.plist)

# macOS-App: ~/Applications/$(APP_NAME).app mit $(EXE) (tools/make_app.sh). Ein anderes Binary nur mit
# seinen Build-Variablen (sonst baut make es aus build/obj2 neu), z. B. die Test-App:
#   make app GEN=4 OBJ=build/obj10 RTOBJ=build/obj10/rt-app EXE=build/em4-app OPTDEFS='$$(V3_L4)' \
#     OPT_GEN='-O1 -fno-strict-aliasing -ffp-contract=off' APP_NAME='EM4Mac Test' APP_LOG=em4-test
APP_NAME ?= EM4Mac
APP_LOG  ?= em4
app: $(EXE) launcher
	tools/make_app.sh --exe '$(EXE)' --name '$(APP_NAME)' --log '$(APP_LOG)'

# nativer SwiftUI-Launcher (launcher/*.swift) -> build/launcher
launcher:
	tools/make_app.sh --launcher

# Weitergabe an einen anderen Mac (docs/LAUNCHER.md "App direkt weitergeben"): App mit eingebetteten
# Bibliotheken (DEPS, macOS 14) + Launcher-Assets, als Zip in build/release/ (baut ein eigenes Binary)
portable:
	tools/make_portable_app.sh
	@ls -la build/release

clean-rt:
	rm -rf $(RTOBJ) $(EXE)

# Nur die Laufzeit-Objekte (win32hle + src/ ohne Overrides) – brauchen keinen Lift und kein Spiel (tools/make_kit.sh,
# Kit ohne Spiel, z. B. auf GitHub Actions). print-libs: die Link-Flags (Bibliotheken + Frameworks) für die Link-Liste des Kits
rt: $(RT_OBJ) $(RTOBJ)/version.stamp
print-libs:
	@echo '$(SDL_LIBS) -framework OpenGL'

.PHONY: all app launcher portable clean-rt rt print-libs FORCE

# Makefile.web liegt daneben: ohne diese leere Regel versucht GNU make, `Makefile` per
# eingebauter Regel (%:: %.web -> tangle) neu zu erzeugen (sonst braucht `make` ein -r)
Makefile: ;

# DXT encoder self-test (src/dxt_encode.h): PSNR on synthetic images
dxt-selftest: tests/dxt_selftest.c src/dxt_encode.h
	$(CC) -O2 -Wall -o build/dxt_selftest $< -lm
	build/dxt_selftest
.PHONY: dxt-selftest

# Installer (.pkg mit Setup-App + Build-Kit, "bring your own game"): build/release/EM4Mac-Installer.pkg
installer:
	tools/make_installer.sh
.PHONY: installer
