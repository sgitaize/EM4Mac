#!/bin/sh
# installer/kit/build.sh <Spielordner> <Ziel.app> - baut die native App auf diesem Mac aus
# dem eigenen Spiel des Nutzers. Das Kit (dieser Ordner) enthält nur eigenen Code:
# pcrecomp (Lifter), Overrides, fertige Laufzeit-Objekte, Bibliotheken, Launcher.
# Ablauf: Dateien prüfen (sha256) → vBase71 umbasieren → 5 Images liften → Overrides →
# kompilieren + linken → App zusammensetzen (Binary, vBase71, Icon, Launcher-Bilder/-Musik)
# → ad-hoc signieren → Spielordner merken (<user>/game-path).
# Braucht die Xcode Command Line Tools (cc, python3). Fortschritt für die Setup-App
# auf stdout: "@@STEP i/n Text", "@@PCT n" (0–100, gesamt), "@@ERROR Text", "@@DONE Pfad".
# Umgebung: EM4_WORK (Arbeitsordner, Standard ~/Library/Caches/em4-recomp/build),
# EM4_JOBS (parallele Compiler), EM4_USER (Benutzerordner des Spiels), EM4_KEEP=1 (Arbeitsordner behalten),
# EM4_LIFT_CACHE (Ordner des Lift-Zwischenspeichers, Standard ~/Library/Caches/em4-recomp/lift; "0" = aus).
# Lift-Zwischenspeicher (Kit-Update, docs/UPDATER.md): nach einem erfolgreichen Bau bleiben Lift + kompilierte Lift-Objekte
# unter <cache>/<lift_key> liegen. lift_key = sha256 über alles, was Lift und Lift-Objekte bestimmt (Lifter, Vorlagen,
# Laufzeit-Header, Seeds, rebase_pe.py, kit.mk, hashes.txt, Liste der Override-VAs = RECOMP_OPAQUE). Gleicher Schlüssel + gleicher Compiler beim nächsten Bau
# (z. B. Kit-Update) ⇒ Lift entfällt, kompiliert werden nur die geänderten Overrides; sonst voller Bau.
#   build.sh --lift-key   gibt nur den Schlüssel aus (tools/make_kit_update.sh schreibt ihn ins Manifest).
set -e
KIT=$(cd "$(dirname "$0")" && pwd)
# Produktionskonfiguration l4 (wie tools/lift_gen.sh 4 x87): v3-Lift mit statischem x87-Stack; die VAs unserer Overrides
# (src/fix_*.c, src/em4_fixes.c) sind für den Lifter undurchsichtig (RECOMP_OPAQUE) – die Liste bestimmt also den Lift mit
opaque_list() {
    grep -ho '^void sub_[0-9A-F]\{8\}(void) {' "$KIT"/src/fix_*.c "$KIT"/src/em4_fixes.c | sed 's/void sub_\([0-9A-F]*\).*/\1/' \
        | LC_ALL=C sort -u
}
lift_key() {
    [ -d "$KIT/vendor/pcrecomp/tools" ] && [ -d "$KIT/analysis/seeds" ] || { echo "kein vollständiges Kit: $KIT" >&2; exit 1; }
    { ( cd "$KIT" && find vendor/pcrecomp/tools vendor/pcrecomp/templates vendor/pcrecomp/runtime analysis/seeds \
        tools/rebase_pe.py kit.mk hashes.txt -type f ! -name '.DS_Store' ! -path '*/__pycache__/*' | LC_ALL=C sort \
        | while IFS= read -r f; do printf '%s  %s\n' "$(shasum -a 256 "$f" | cut -d' ' -f1)" "$f"; done )
      printf 'opaque  %s\n' "$(opaque_list | shasum -a 256 | cut -d' ' -f1)"; } \
        | shasum -a 256 | cut -d' ' -f1
}
if [ "$1" = --lift-key ]; then lift_key; exit 0; fi
GAME=${1:?Spielordner fehlt}
DEST=${2:?Ziel-App fehlt}
WORK=${EM4_WORK:-$HOME/Library/Caches/em4-recomp/build}
USERDIR=${EM4_USER:-$HOME/Library/Application Support/em4-recomp}
# Parallelität nach Kernen und RAM: der größte Lift (Em4.exe) braucht ~6,5 GB, die größten
# Lift-Dateien beim Kompilieren ~5 GB je Compiler; mit wenig RAM lieber weniger parallel
# als auslagern
MEM_GB=$(( $(sysctl -n hw.memsize) / 1073741824 ))
# alle Kerne (Effizienzkerne helfen beim Kompilieren mit; nur P-Kerne ergab auf dem Mac mini 2 parallel ⇒ 13 statt ~6 min)
CORES=$(sysctl -n hw.physicalcpu 2>/dev/null || sysctl -n hw.ncpu)
JOBS_MEM=$(( (MEM_GB - 2) / 3 )); [ $JOBS_MEM -lt 1 ] && JOBS_MEM=1
JOBS=${EM4_JOBS:-$(( CORES < JOBS_MEM ? CORES : JOBS_MEM ))}
PY=/usr/bin/python3
export PYTHONPATH="$KIT/py" PYTHONDONTWRITEBYTECODE=1
STEPS=7

fail() { echo "@@ERROR $*"; exit 1; }
step() { echo "@@STEP $1/$STEPS $2"; }
pct() { echo "@@PCT $1"; }

# --- 1. Voraussetzungen und Spieldateien ---------------------------------------------
step 1 "Spieldateien prüfen"
xcrun --find clang >/dev/null 2>&1 || fail "Xcode Command Line Tools fehlen (xcode-select --install)"
"$PY" -c 'import sys' 2>/dev/null || fail "python3 der Command Line Tools fehlt"
[ "$(uname -m)" = arm64 ] || fail "Nur Apple Silicon wird unterstützt"
[ -d "$GAME" ] || fail "Spielordner nicht gefunden: $GAME"
while read -r sum file; do
    case "$sum" in ''|\#*) continue ;; esac
    [ -f "$GAME/$file" ] || fail "$file fehlt im Spielordner"
    have=$(shasum -a 256 "$GAME/$file" | awk '{print $1}')
    if [ "$have" != "$sum" ] && [ "$file" = Em4.exe ] \
       && code=$("$PY" "$KIT/em4_codehash.py" "$GAME/$file" 2>/dev/null) && grep -q "^$code $file\$" "$KIT/code-hashes.txt" 2>/dev/null; then
        echo "Em4.exe: gleicher Code wie 1.3f (Dateikopf/Ressourcen abweichend) – ok"
        have=$sum
    fi
    if [ "$have" != "$sum" ]; then
        if [ "$file" = Em4.exe ] && grep -q "^$have " "$KIT/steam-hashes.txt" 2>/dev/null; then
            fail "Em4.exe ist die Steam-Version (mit Kopierschutz). Benötigt wird Em4.exe 1.3f (2007)."
        fi
        fail "$file passt nicht (sha256 $have). Benötigt: Emergency 4 Deluxe 1.3f."
    fi
done < "$KIT/hashes.txt"
[ -n "$(ls "$GAME/Mods" 2>/dev/null)" ] || echo "Hinweis: keine Mods im Spielordner (optional, Auswahl später im Launcher)"
mkdir -p "$WORK"
free_kb=$(df -k "$WORK" | awk 'NR==2{print $4}')
[ "${free_kb:-0}" -gt 4000000 ] || fail "Zu wenig freier Speicher: mindestens 4 GB nötig"
pct 2

# --- 2. Arbeitsordner: Kit verlinken, Lift aus dem Zwischenspeicher oder alte Lifts weg ---
cd "$WORK"
rm -rf build
CACHE=${EM4_LIFT_CACHE:-$HOME/Library/Caches/em4-recomp/lift}
KEY=$(lift_key)
CCV=$(cc --version 2>/dev/null | head -1)
cached=0
if [ "$CACHE" != 0 ] && [ -f "$CACHE/$KEY/complete" ] && [ "$(cat "$CACHE/$KEY/complete")" = "$CCV" ]; then
    rm -f "$CACHE/$KEY/complete"          # bis zum Erfolg ungültig (Abbruch mitten im Bau ⇒ beim nächsten Mal voller Bau)
    mv "$CACHE/$KEY/build" build && cached=1
    echo "Lift aus dem Zwischenspeicher ($KEY)"
fi
[ $cached = 1 ] || rm -rf build
# alte Schlüssel weg (nur einer wird aufgehoben; nur Ordner mit 64-stelligem Hex-Namen)
[ "$CACHE" = 0 ] || [ ! -d "$CACHE" ] || find -E "$CACHE" -mindepth 1 -maxdepth 1 -type d -regex '.*/[0-9a-f]{64}' -exec rm -rf {} +
mkdir -p build/dlls
for d in src tools analysis vendor rt app kit.mk link.txt; do ln -sfn "$KIT/$d" "$d"; done
step 2 "vBase71.dll umbasieren"
"$PY" -s tools/rebase_pe.py "$GAME/vBase71.dll" build/dlls/vBase71.dll 0x10300000 >build/rebase.log 2>&1 \
    || fail "Umbasieren fehlgeschlagen (build/rebase.log)"
pct 3

# --- 3. Liften (Em4.exe dauert am längsten, die DLLs laufen nebenher) ---------------
if [ $cached = 1 ]; then
step 3 "Spielcode übersetzen (aus dem Zwischenspeicher)"
else
step 3 "Spielcode übersetzen (Lift, ca. 5–10 min)"
opaque_list > build/v3_opaque.txt
lift() {   # $1 Image-Name, $2 PE-Datei
    ( cd "$KIT/vendor/pcrecomp" && RECOMP_LIFT_V3=1 RECOMP_X87_STATIC=1 RECOMP_OPAQUE="$WORK/build/v3_opaque.txt" \
        RECOMP_SEEDS="$KIT/analysis/seeds/$1.json" \
        "$PY" -s -m tools "$2" --all -o "$WORK/build/$1_gen4" ) >"build/$1_lift.log" 2>&1
}
lift em4 "$GAME/Em4.exe" & p_em4=$!
# unter 16 GB die DLLs erst nach Em4.exe (sonst lagert macOS aus)
[ "$MEM_GB" -lt 16 ] && { wait $p_em4 || fail "Lift von Em4.exe fehlgeschlagen (build/em4_lift.log)"; }
( lift msvcr71 "$GAME/msvcr71.dll" && lift msvcp71 "$GAME/msvcp71.dll" &&
  lift vision71 "$GAME/vision71.dll" && lift vbase71 "$WORK/build/dlls/vBase71.dll" ) & p_dll=$!
# Fortschritt grob über die Zeit (Em4.exe ~320 s auf einem M4 Pro)
t=0
while kill -0 $p_em4 2>/dev/null; do
    sleep 5; t=$((t + 5))
    p=$((3 + t * 22 / 420)); [ $p -gt 24 ] && p=24
    pct $p
done
wait $p_em4 2>/dev/null || [ "$MEM_GB" -lt 16 ] || fail "Lift von Em4.exe fehlgeschlagen (build/em4_lift.log)"
wait $p_dll || fail "Lift der DLLs fehlgeschlagen (build/*_lift.log)"
fi
pct 25

# --- 4. Overrides (unsere Ersatzfunktionen) einhängen --------------------------------
step 4 "Verbesserungen einbauen"
OVR_GEN=4 "$PY" -s tools/apply_overrides.py src/fix_*.c src/em4_fixes.c >build/overrides.log 2>&1 \
    || fail "Overrides fehlgeschlagen (build/overrides.log)"
pct 26

# --- 5. Kompilieren und linken --------------------------------------------------------
step 5 "Kompilieren (ca. 10–30 min, $JOBS parallel)"
# Overrides und Laufzeit kommen aus dem Kit: immer neu übersetzen bzw. neu linken (Zeitstempel aus dem Zip sind alt)
rm -rf build/obj/fix build/em4
total=$(( $(ls build/*_gen4/recomp_[0-9]*.c | wc -l) + $(ls src/fix_*.c src/em4_fixes.c | wc -l) + 1 ))
if [ $cached = 1 ]; then   # nur, was apply_overrides geändert hat, ist neuer als sein Objekt
    total=$(( $(ls src/fix_*.c src/em4_fixes.c | wc -l) + 1 + $(find build/*_gen4 -name 'recomp_[0-9]*.c' -newer build/obj/dispatch_all.o 2>/dev/null | wc -l) ))
fi
n=0
make -f kit.mk -j"$JOBS" PY="$PY" 2>build/make.err | while read -r line; do
    case "$line" in
        "@@CC "*) n=$((n + 1)); echo "@@PCT $((26 + n * 66 / total))" ;;
        "@@LINK"*) echo "@@PCT 92" ;;
    esac
done
[ -x build/em4 ] || { tail -20 build/make.err; fail "Kompilieren fehlgeschlagen (build/make.err)"; }
pct 93

# --- 6. App zusammensetzen -----------------------------------------------------------
step 6 "App zusammensetzen"
tmp="$DEST.tmp"
rm -rf "$tmp"
mkdir -p "$(dirname "$DEST")"
cp -R "$KIT/app" "$tmp"
cp build/em4 "$tmp/Contents/MacOS/em4"
mkdir -p "$tmp/Contents/Resources/dlls"
cp build/dlls/vBase71.dll "$tmp/Contents/Resources/dlls/"
ff="$tmp/Contents/MacOS/ffmpeg"
# Symbol: eigenes (EM4Mac.icns liegt schon in der Vorlage). Launcher: nur die Titelmusik aus den eigenen Spieldateien
la="$tmp/Contents/Resources/launcher-assets"; mkdir -p "$la"
"$ff" -v error -y -i "$GAME/Data/Audio/Soundtracks/01_maintheme.ogg" -c:a aac -b:a 160k -vn "$la/maintheme.m4a" || true
pct 96

# --- 7. Signieren, installieren, Spielordner merken ----------------------------------
step 7 "Signieren und installieren"
for lib in "$tmp"/Contents/Frameworks/*.dylib; do codesign --force -s - "$lib" 2>/dev/null; done
codesign --force --deep -s - "$tmp" >/dev/null 2>&1 || fail "Signieren fehlgeschlagen"
codesign -v --deep --strict "$tmp" >/dev/null 2>&1 || fail "Signatur ungültig"
xattr -dr com.apple.quarantine "$tmp" 2>/dev/null || true
rm -rf "$DEST"
mv "$tmp" "$DEST"
mkdir -p "$USERDIR"
printf '%s\n' "$GAME" > "$USERDIR/game-path"
# alte Launcher-Dateien neu aus der App übernehmen (logo/background nutzt der Launcher nicht mehr)
rm -f "$USERDIR/launcher-assets/maintheme.m4a" "$USERDIR/launcher-assets/logo.png" "$USERDIR/launcher-assets/background.jpg"
# Lift + Lift-Objekte für das nächste Update aufheben (ohne Binary, Override-Objekte, Logs)
if [ "$CACHE" != 0 ]; then
    rm -rf "$WORK/build/em4" "$WORK/build/obj/fix" "$WORK/build/dlls" "$WORK"/build/*.log "$WORK"/build/make.err
    mkdir -p "$CACHE/$KEY"
    if [ -n "$EM4_KEEP" ]; then cp -Rp "$WORK/build" "$CACHE/$KEY/build"; else mv "$WORK/build" "$CACHE/$KEY/build"; fi \
        && printf '%s\n' "$CCV" > "$CACHE/$KEY/complete"
elif [ -z "$EM4_KEEP" ]; then rm -rf "$WORK/build"; fi
pct 100
echo "@@DONE $DEST"
