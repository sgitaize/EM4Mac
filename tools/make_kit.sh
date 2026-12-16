#!/bin/sh
# tools/make_kit.sh [kit-ordner] - das Build-Kit für den Installer (installer/kit/build.sh)
# zusammenstellen, Standard build/kit. Enthält nur eigenen bzw. frei lizenzierten Code:
# pcrecomp (Lifter, MIT), unsere Overrides und Werkzeuge, Seeds (Adresslisten), fertige
# Laufzeit-Objekte (win32hle + src/, gegen DEPS gebaut, macOS 14), die App-Vorlage mit
# Launcher und den Bibliotheken aus DEPS (SDL, LGPL-ffmpeg), capstone + pefile.
# Nichts aus dem Spiel: kein Lift, kein Binary, keine Spieldateien.
# Konfiguration l4 wie tools/make_portable_app.sh (GEN=4, V3_L4, -ffp-contract=off): die Laufzeit-Objekte müssen mit
# denselben -D-Schaltern gebaut sein wie die Lifts, die der Installer auf dem Mac des Nutzers erzeugt (installer/kit/kit.mk).
# Voraussetzung: tools/build_deps.sh (DEPS=build/deps/prefix), .venv mit capstone + pefile, vendor/pcrecomp mit Patch.
# Kein Spiel und kein Lift nötig (RELEASE-PLAN Abschnitt 5, Autopilot 7.1): gebaut werden nur die Laufzeit-Objekte
# (make rt – sie hängen nicht vom Lift-Header ab, nur Overrides und Lift-Objekte tun das, und die baut build.sh beim Nutzer);
# die Link-Liste kommt aus einem Probe-Binary mit denselben Link-Flags wie das Spiel (make print-libs).
set -e
cd "$(dirname "$0")/.."
KIT=${1:-build/kit}
DEPS=${DEPS:-build/deps/prefix}
RTOBJ=${RTOBJ:-build/obj10/rt-portable}
[ -d "$DEPS/lib" ] || { echo "DEPS fehlt ($DEPS) – erst tools/build_deps.sh"; exit 1; }
DEPS=$(cd "$DEPS" && pwd)
export DEPS
MK="make DEPS=$DEPS GEN=4 OBJ=build/obj10 RTOBJ=$RTOBJ"
$MK OPTDEFS='$(V3_L4)' OPT_GEN='-O1 -fno-strict-aliasing -ffp-contract=off' -j"$(sysctl -n hw.ncpu)" rt
LIBS=$($MK -s print-libs)

# Probe-Binary statt des früheren Referenz-Builds mit Lift: die Laufzeit-Objekte mit den Link-Flags des Spiels, die
# Symbole aus Lift und Overrides offen gelassen (-undefined dynamic_lookup; wird nie gestartet). Daraus bettet make_app.sh
# die Bibliotheken ein, und daraus kommt die Link-Liste – mit denselben Einträgen wie beim echten Link (auch Autolink-
# Frameworks aus den Objekten, z. B. CoreFoundation)
probe=$(mktemp -d)
# shellcheck disable=SC2086
cc -mmacosx-version-min=14.0 "$RTOBJ"/*.o $LIBS -lpthread -lm -Wl,-undefined,dynamic_lookup -o "$probe/em4" \
    || { echo "Probe-Link fehlgeschlagen"; exit 1; }

rm -rf "$KIT"
mkdir -p "$KIT"/tools "$KIT"/src "$KIT"/analysis "$KIT"/rt "$KIT"/py "$KIT"/vendor/pcrecomp/runtime/recomp32
cp installer/kit/build.sh installer/kit/kit.mk installer/kit/hashes.txt installer/kit/steam-hashes.txt installer/kit/code-hashes.txt installer/kit/em4_codehash.py "$KIT"/
# Prüfsummen des Original-Data-Ordners (nur Hashes) für die Data-Prüfung im Setup (installer/setup, Hinweis bei Mod-Resten)
cp tools/data/em4-original.tsv "$KIT"/data-original.tsv
cp tools/apply_overrides.py tools/merge_dispatch.py tools/rebase_pe.py "$KIT"/tools/
cp -R analysis/seeds "$KIT"/analysis/
cp src/fix_*.c src/em4_fixes.c src/dxt_encode.h "$KIT"/src/
# pcrecomp: Lifter (Python) + Header der Laufzeit
cp -R vendor/pcrecomp/tools vendor/pcrecomp/templates "$KIT"/vendor/pcrecomp/
cp vendor/pcrecomp/LICENSE vendor/pcrecomp/NOTICE "$KIT"/vendor/pcrecomp/
cp -R vendor/pcrecomp/LICENSES "$KIT"/vendor/pcrecomp/
cp vendor/pcrecomp/runtime/recomp32/*.h "$KIT"/vendor/pcrecomp/runtime/recomp32/
# Python-Pakete für das System-python3 (capstone lädt libcapstone.dylib per ctypes)
SP=$(echo .venv/lib/python3*/site-packages)
cp -R "$SP"/capstone "$SP"/pefile.py "$SP"/peutils.py "$SP"/ordlookup "$KIT"/py/
find "$KIT" -name __pycache__ -prune -exec rm -rf {} +
find "$KIT" -name '.DS_Store' -delete
# Laufzeit-Objekte (ohne Overrides – die kompiliert build.sh gegen den eigenen Lift)
find "$RTOBJ" -maxdepth 1 -name '*.o' -exec cp {} "$KIT"/rt/ \;

# App-Vorlage (Launcher, Frameworks, ffmpeg; nichts aus dem Spiel)
EM4_KIT=1 EM4_EXE="$probe/em4" tools/make_app.sh "$KIT/app"


# Link-Liste aus dem Probe-Binary: Bibliotheken → Kopie in der Vorlage, System-Frameworks
: > "$KIT"/link.txt
otool -L "$probe/em4" | tail -n +2 | awk '{print $1}' | while read -r d; do
    case "$d" in
        /System/Library/Frameworks/*) f=${d#/System/Library/Frameworks/}; printf ' -framework %s' "${f%%.framework*}" ;;
        /usr/lib/*) ;;
        *) b=$(basename "$d"); [ "$b" = libSDL3.0.dylib ] && b=libSDL3.dylib
           [ -f "$KIT/app/Contents/Frameworks/$b" ] || { echo "fehlt in der Vorlage: $b" >&2; exit 1; }
           printf ' app/Contents/Frameworks/%s' "$b" ;;
    esac
done >> "$KIT"/link.txt
rm -rf "$probe"

# Lizenzen der eingebetteten Bibliotheken (tools/build_deps.sh legt sie ab)
if [ -d "$DEPS/share/licenses" ]; then cp -R "$DEPS/share/licenses" "$KIT"/app/Contents/Resources/licenses; fi
cp installer/LIESMICH.txt "$KIT"/ 2>/dev/null || true

# Gegenprobe: nichts Gelifteltes oder aus dem Spiel im Kit
if find "$KIT" \( -name 'recomp_[0-9]*.c' -o -name 'recomp_funcs.h' -o -iname '*.exe' -o -iname '*.dll' \
        -o -name '*.dds' -o -name '*.ogg' -o -name '*.m4a' -o -name 'em4' -o -name 'icon.icns' \) | grep .; then
    echo "Kit enthält Spieldaten oder geliftetes – abgebrochen"; exit 1
fi
echo "Kit: $KIT ($(du -sh "$KIT" | cut -f1)), Link: $(cat "$KIT"/link.txt)"
