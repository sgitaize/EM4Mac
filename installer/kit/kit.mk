# installer/kit/kit.mk - der Spiel-Build auf dem Mac des Nutzers (aufgerufen von build.sh).
# Wie das Makefile im Repo (Produktionskonfiguration l4, GEN=4), aber: Laufzeit-Objekte (rt/*.o) und Bibliotheken
# (app/Contents/Frameworks) kommen fertig aus dem Kit, kompiliert werden nur die
# Lifts aus dem eigenen Spiel, die Overrides (src/) und die Dispatch-Tabelle.
# Werkzeuge: cc der Xcode Command Line Tools.

OBJ      := build/obj
EXE      := build/em4
MEM_BASE := 0x100000000000ull
IMAGES   := em4 msvcr71 msvcp71 vbase71 vision71
GEN      := 4
INC      := vendor/pcrecomp/runtime/recomp32
LIFTDEFS := -DRECOMP_LOCAL_REGS
# l4 wie Makefile V3_L4 / tools/make_portable_app.sh: v3-Lift mit statischem x87 (GEN=4), dieselben Schalter in JEDEM
# Objekt, auch in den fertigen Laufzeit-Objekten rt/*.o (tools/make_kit.sh baut sie so); ohne STEP2 (RECOMP_ICALL_CACHE)
STEP1    := -DRECOMP_NO_CURFUNC -DRECOMP_NO_ICALL_TRACE -DRECOMP_FP_COLD
V3_L4    := $(STEP1) -DRECOMP_CPU_STRUCT -DRECOMP_DIRECT_TAIL -DRECOMP_FLAG_LIVENESS -DRECOMP_REGS_DIRTY
DEFS     := -DRECOMP_MEM_BASE=$(MEM_BASE) -DRECOMP_X87_PTR -DRECOMP_MEM_PLAIN $(V3_L4)
MINOS    := -mmacosx-version-min=14.0
OPT_GEN  := -O1 -fno-strict-aliasing -ffp-contract=off $(MINOS)
OPT_RT   := -O1 -g $(MINOS)
CC       := cc
PY       ?= /usr/bin/python3
# link.txt: Bibliotheken (Pfade unter app/) und Frameworks, von tools/make_kit.sh erzeugt
LINK     := $(shell cat link.txt)

FIXES    := $(wildcard src/fix_*.c src/em4_fixes.c)
FIX_OBJ  := $(patsubst src/%.c,$(OBJ)/fix/%.o,$(FIXES))
RT_OBJ   := $(wildcard rt/*.o)
DISPATCH := build/dispatch_all.c

all: $(EXE)

define lift
$(1)_OBJ := $$(patsubst build/$(1)_gen$(GEN)/%.c,$(OBJ)/$(1)/%.o,$$(sort $$(wildcard build/$(1)_gen$(GEN)/recomp_[0-9]*.c)))
$(OBJ)/$(1)/%.o: build/$(1)_gen$(GEN)/%.c
	@mkdir -p $$(@D)
	@echo "@@CC $$<"
	@$(CC) -c $(OPT_GEN) -w $(DEFS) $(LIFTDEFS) -I$(INC) -include build/$(1)_gen$(GEN)/recomp_funcs.h $$< -o $$@
GEN_OBJ += $$($(1)_OBJ)
endef
$(foreach i,$(IMAGES),$(eval $(call lift,$(i))))

$(DISPATCH): $(foreach i,$(IMAGES),build/$(i)_gen$(GEN)/recomp_dispatch.c)
	$(PY) -s tools/merge_dispatch.py $@ $(foreach i,$(IMAGES),build/$(i)_gen$(GEN))

$(OBJ)/dispatch_all.o: $(DISPATCH)
	@mkdir -p $(@D)
	@echo "@@CC $<"
	@$(CC) -c -O1 $(MINOS) -w $(DEFS) -I$(INC) $< -o $@

$(OBJ)/fix/%.o: src/%.c
	@mkdir -p $(@D)
	@echo "@@CC $<"
	@$(CC) -c $(OPT_RT) -w $(DEFS) -I$(INC) -include build/em4_gen$(GEN)/recomp_funcs.h $< -o $@

$(EXE): $(GEN_OBJ) $(OBJ)/dispatch_all.o $(FIX_OBJ) $(RT_OBJ)
	@echo "@@LINK"
	$(CC) $(MINOS) $^ $(LINK) -lpthread -lm -o $@

.PHONY: all
