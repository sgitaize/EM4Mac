#!/bin/sh
# tools/bundle_libs.sh <App.app> - Homebrew-Bibliotheken (oder, mit DEPS=<prefix>, die eigenen
# Builds aus tools/build_deps.sh) (SDL2, ffmpeg, …) ins
# Bundle kopieren (Contents/Frameworks) und alle Verweise per install_name_tool
# auf @executable_path/../Frameworks umschreiben, damit die App auf einem Mac
# ohne Homebrew läuft. Danach ad-hoc signieren (Apple Silicon verlangt eine
# gültige Signatur nach jeder Änderung).
set -e
app=$1
DEPS=${DEPS:-}
[ -d "$app/Contents/MacOS" ] || { echo "kein App-Bundle: $app"; exit 1; }
fw="$app/Contents/Frameworks"
mkdir -p "$fw"
# Quelle der Bibliotheken: $DEPS/lib (eigene Builds, tools/build_deps.sh), sonst Homebrew.
# Pfade koennen Leerzeichen enthalten (alles zeilenweise, immer in Anfuehrungszeichen).
if [ -n "$DEPS" ]; then
    LIBDIR=$(cd "$DEPS/lib" && pwd -P) || { echo "DEPS/lib nicht gefunden: $DEPS"; exit 1; }
    PFX=$(cd "$DEPS" && pwd -P)
    # logischer Pfad dazu (z. B. /tmp/… statt /private/tmp/…): so steht er in den Verweisen des gelinkten Binarys
    PFXL=$(cd "$DEPS" && pwd -L)
else
    LIBDIR=/opt/homebrew/lib; PFX=/opt/homebrew; PFXL=$PFX
fi
# otool -L ohne Kopfzeile, nur der Pfad (Versionsklammer abschneiden, Leerzeichen im Pfad bleiben)
otool_paths() { otool -L "$1" | tail -n +2 | sed -E 's/^[[:space:]]+//; s/ \(compatibility version .*$//'; }
# Verweise, die ins Bundle gehoeren: Pfade unter dem Prefix (auch /opt/homebrew, wenn DEPS nicht
# gesetzt ist) sowie @rpath/@loader_path
is_ext() { case "$1" in "$PFX"/*|"$PFXL"/*|/opt/homebrew/*|@rpath/*|@loader_path/*) return 0 ;; esac; return 1; }
# Abhängigkeiten als absolute Quellpfade; @rpath/@loader_path-Verweise über $LIBDIR auflösen
deps() {
    otool_paths "$1" | while IFS= read -r d; do
        case "$d" in
            @rpath/*|@loader_path/*) b=$(basename "$d"); if [ -f "$LIBDIR/$b" ]; then printf '%s\n' "$LIBDIR/$b"; fi ;;
            *) if is_ext "$d"; then printf '%s\n' "$d"; fi ;;
        esac
    done
}
refs() { otool_paths "$1" | while IFS= read -r d; do if is_ext "$d"; then printf '%s\n' "$d"; fi; done; }
# sdl2-compat lädt SDL3 zur Laufzeit als @loader_path/libSDL3.dylib (libSDL3.0.dylib -> libSDL3.dylib)
cp -L "$LIBDIR/libSDL3.0.dylib" "$fw/libSDL3.dylib"; chmod u+w "$fw/libSDL3.dylib"
# alle Abhängigkeiten des Spiel-Binarys und von SDL3, rekursiv (Warteschlange
# zeilenweise in einer Datei: Bundle-Pfade enthalten Leerzeichen)
queue=$(mktemp); seen=" libSDL3.dylib libSDL3.0.dylib "
printf '%s\n%s\n' "$app/Contents/MacOS/em4" "$fw/libSDL3.dylib" > "$queue"
while [ -s "$queue" ]; do
    f=$(head -n 1 "$queue"); tail -n +2 "$queue" > "$queue.n"; mv "$queue.n" "$queue"
    deps "$f" > "$queue.d"
    while IFS= read -r d; do
        base=$(basename "$d")
        case "$seen" in *" $base "*) continue ;; esac
        seen="$seen$base "
        cp -L "$d" "$fw/$base"; chmod u+w "$fw/$base"
        printf '%s\n' "$fw/$base" >> "$queue"
    done < "$queue.d"
done
rm -f "$queue" "$queue.d"
fix() {   # $1 = Datei: jeden Prefix-/rpath-Verweis auf die Kopie im Bundle umbiegen
    refs "$1" > "$fw/.refs"
    while IFS= read -r d; do
        b=$(basename "$d"); [ "$b" = libSDL3.0.dylib ] && b=libSDL3.dylib
        [ -f "$fw/$b" ] && install_name_tool -change "$d" "@executable_path/../Frameworks/$b" "$1" 2>/dev/null
    done < "$fw/.refs"
    rm -f "$fw/.refs"
}
for lib in "$fw"/*.dylib; do
    install_name_tool -id "@executable_path/../Frameworks/$(basename "$lib")" "$lib" 2>/dev/null
    fix "$lib"
done
fix "$app/Contents/MacOS/em4"
left=$( (otool -L "$app/Contents/MacOS/em4"; for l in "$fw"/*.dylib; do otool -L "$l" | tail -n +2; done) | grep -c -E -e "/opt/homebrew/|@rpath/|@loader_path/" -e "$PFX/" -e "$PFXL/" || true)
for lib in "$fw"/*.dylib; do codesign --force -s - "$lib" 2>/dev/null; done
codesign --force -s - "$app/Contents/MacOS/em4" 2>/dev/null
codesign --force -s - "$app/Contents/MacOS/launcher" 2>/dev/null || true
codesign --force -s - "$app" 2>/dev/null || true
echo "$(ls "$fw" | wc -l | tr -d ' ') Bibliotheken eingebettet, offene Homebrew-Verweise: $left"
