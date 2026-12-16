#!/bin/sh
# tools/apply_update.sh [--force] <EM4-Update-….zip> [<App>]   Update einspielen
# tools/apply_update.sh --rollback [<App>]                      zur vorherigen Version zurück (tauscht App und .app.prev)
# Standard-App: ~/Applications/EM4Mac.app, sonst der alte Name ~/Applications/Emergency 4 Bieberfelde (nativ).app. Ablauf (docs/UPDATER.md):
#  Prüfungen (Dateisummen, Version unterschiedlich [--force: auch gleiche], Em4.exe-sha256 des Spielordners, vBase71.dll der
#  installierten App) -> <App>.new aus Kopie der alten App + Paketdateien -> xattr entfernen (VOR dem Signieren) -> jede dylib/
#  Programm einzeln ad-hoc signieren, dann die App -> Selbsttest (codesign -v --deep --strict, otool -L ohne Fremdpfade, Version)
#  -> erst dann <App> -> <App>.prev und <App>.new -> <App>. Jeder Fehler davor lässt die installierte App unberührt.
# Spielordner für die Em4.exe-Prüfung: EM4_GAME, sonst <EM4_USER oder ~/Library/Application Support/em4-recomp>/game-path,
# sonst ~/Games/Emergency4 (nicht gefunden: nur Warnung).
# Kit-Paket (EM4Mac-Kit-….zip, tools/make_kit_update.sh, öffentliche Updates ohne Spielcode): gleiche Prüfungen (Summen, nichts
# außerhalb des Manifests, keine Verknüpfungen, Version), Em4.exe im Spielordner ist Pflicht; statt Dateien zu ersetzen baut
# kit/build.sh die App als <App>.new aus dem eigenen Spiel neu (Lift-Zwischenspeicher ⇒ kurz, sonst voller Bau 10–40 min;
# Ausgabe mit @@STEP/@@PCT), danach derselbe Selbsttest und Tausch. EM4_WORK/EM4_LIFT_CACHE/EM4_JOBS gehen an build.sh.
set -e
die() { echo "FEHLER: $*" >&2; exit 1; }
force=0; rollback=0
while [ $# -gt 0 ]; do
    case "$1" in
    --force) force=1; shift ;;
    --rollback) rollback=1; shift ;;
    -*) die "unbekannte Option $1" ;;
    *) break ;;
    esac
done
zip=
if [ $rollback = 0 ]; then
    [ $# -ge 1 ] || die "usage: $0 [--force] <zip> [<App>] | --rollback [<App>]"
    zip=$1; shift
    [ -f "$zip" ] || die "Paket fehlt: $zip"
fi
app=${1:-}
if [ -z "$app" ]; then
    app="$HOME/Applications/EM4Mac.app"
    [ -d "$app" ] || app="$HOME/Applications/Emergency 4 Bieberfelde (nativ).app"
fi
app=${app%/}
[ -d "$app/Contents" ] || die "App fehlt: $app"
prev="$app.prev"; new="$app.new"
if [ $rollback = 1 ]; then
    [ -d "$prev" ] || die "keine vorherige Version ($prev)"
    codesign -v --deep --strict "$prev" 2>/dev/null || die "vorherige Version ist nicht gültig signiert"
    sw="$app.swap"; rm -rf "$sw"
    mv "$app" "$sw"
    mv "$prev" "$app" || { mv "$sw" "$app"; die "Tausch fehlgeschlagen, nichts geändert"; }
    mv "$sw" "$prev"
    echo "zurückgetauscht: jetzt $(defaults read "$app/Contents/Info" CFBundleShortVersionString), vorher $(defaults read "$prev/Contents/Info" CFBundleShortVersionString) (als .app.prev)"
    exit 0
fi
w=$(mktemp -d)
cleanup() { rm -rf "$w"; [ "$ok" = 1 ] || rm -rf "$new" "$new.tmp"; }
ok=0; trap cleanup EXIT
ditto -x -k "$zip" "$w" || die "Paket nicht lesbar"
pk=$(ls -d "$w"/EM4-Update-* "$w"/EM4Mac-Kit-* 2>/dev/null | head -1)
mf="$pk/manifest.json"
rd() { plutil -extract "$1" raw -o - "$mf" 2>/dev/null; }
kit=0
case "$(basename "$pk")" in EM4Mac-Kit-*) kit=1 ;; esac
if [ $kit = 1 ]; then
    [ -f "$mf" ] && [ -f "$pk/kit/build.sh" ] && [ "$(rd format)" = kit ] || die "kein gültiges Kit-Paket"
    root="$pk"; top=kit
    [ -z "$(find "$pk" -type l | head -1)" ] || die "Kit-Paket enthält Verknüpfungen"
else
    [ -f "$mf" ] && [ -d "$pk/payload/Contents" ] || die "kein gültiges Update-Paket"
    root="$pk/payload"; top=Contents
fi
newver=$(rd version) || true; [ -n "$newver" ] || die "Manifest ohne version"
em4exe=$(rd em4exe_sha256); vbase=$(rd vbase71_sha256) || true
[ -n "$em4exe" ] && { [ -n "$vbase" ] || [ $kit = 1 ]; } || die "Manifest unvollständig"
# 1. Dateisummen (und keine Datei im Paket, die nicht im Manifest steht)
n=$(rd files) || die "Manifest ohne files"
i=0; listed="$w/listed"; : > "$listed"
while [ $i -lt "$n" ]; do
    p=$(rd files.$i.path); h=$(rd files.$i.sha256)
    case "$p" in "$top"/*) ;; *) die "unzulässiger Pfad im Manifest: $p" ;; esac
    case "$p" in *..*) die "unzulässiger Pfad im Manifest: $p" ;; esac
    [ -f "$root/$p" ] || die "Datei fehlt im Paket: $p"
    [ "$(shasum -a 256 "$root/$p" | cut -d' ' -f1)" = "$h" ] || die "sha256 falsch: $p (Paket beschädigt oder manipuliert)"
    echo "$p" >> "$listed"; i=$((i+1))
done
sort "$listed" > "$listed.sorted"
(cd "$root" && find "$top" -type f | sort) | cmp -s - "$listed.sorted" || die "Paket enthält Dateien außerhalb des Manifests"
if [ $kit = 1 ]; then echo "Kit-Paket ok: Version $newver, $n Dateien"; else echo "Paket ok: Version $newver, $n Dateien"; fi
# 2. Version
cur=$(defaults read "$app/Contents/Info" CFBundleShortVersionString)
if [ "$cur" = "$newver" ] && [ $force = 0 ]; then die "Version $cur ist bereits installiert (--force zum Erzwingen)"; fi
# 3. Em4.exe des Spielordners
user=${EM4_USER:-$HOME/Library/Application Support/em4-recomp}
game=${EM4_GAME:-}
[ -n "$game" ] || game=$(head -n1 "$user/game-path" 2>/dev/null || true)
[ -n "$game" ] || game=$HOME/Games/Emergency4
if [ -f "$game/Em4.exe" ]; then
    if [ "$(shasum -a 256 "$game/Em4.exe" | cut -d' ' -f1)" != "$em4exe" ]; then
        # Kit: gleiche Em4.exe mit anderem Dateikopf/Ressourcen (Code-Hash, installer/kit/em4_codehash.py) ist ok
        code=
        [ $kit = 1 ] && [ -f "$pk/kit/em4_codehash.py" ] && code=$(/usr/bin/python3 "$pk/kit/em4_codehash.py" "$game/Em4.exe" 2>/dev/null) || true
        [ -n "$code" ] && grep -q "^$code Em4.exe\$" "$pk/kit/code-hashes.txt" 2>/dev/null \
            || die "Em4.exe in $game passt nicht zum Paket (sha256)"
    fi
elif [ $kit = 1 ]; then
    die "Spielordner nicht gefunden ($game) – das Kit-Update baut die App aus dem Spiel neu"
else
    echo "Warnung: $game/Em4.exe nicht gefunden, Prüfung übersprungen"
fi
rm -rf "$new" "$new.tmp"
if [ $kit = 1 ]; then
# 4+5. Kit: <App>.new aus dem eigenen Spiel bauen (prüft die Spieldateien selbst, signiert, entfernt Quarantäne)
key=$(rd lift_key) || true
echo "Neubau aus dem Spiel in $game (lift_key ${key:-?})"
st="$w/build.status"
{ EM4_USER=$user sh "$pk/kit/build.sh" "$game" "$new" 2>&1; echo $? > "$st"; } | while IFS= read -r line; do echo "$line"; done
[ "$(cat "$st" 2>/dev/null)" = 0 ] && [ -d "$new/Contents" ] || die "Neubau fehlgeschlagen, installierte App unverändert"
C="$new/Contents"
else
# 4. vBase71.dll der installierten App
[ "$(shasum -a 256 "$app/Contents/Resources/dlls/vBase71.dll" | cut -d' ' -f1)" = "$vbase" ] || die "vBase71.dll der installierten App passt nicht zum Paket"
# 5. <App>.new zusammensetzen
ditto "$app" "$new"
C="$new/Contents"
rm -rf "$C/Frameworks" "$C/Resources/scripts" "$C/Resources/licenses" "$C/_CodeSignature"
for f in em4 launcher em4-run ffmpeg; do rm -f "$C/MacOS/$f"; done
ditto --norsrc "$pk/payload/Contents" "$C"
chmod +x "$C/MacOS/em4" "$C/MacOS/launcher" "$C/MacOS/em4-run" "$C/MacOS/ffmpeg"
# Quarantäne/erweiterte Attribute VOR dem Signieren entfernen (die Signatur eines Skripts steht selbst in xattrs)
xattr -cr "$new" 2>/dev/null || true
# 6. Signieren: jede dylib/jedes Programm einzeln, dann die App
for f in "$C"/Frameworks/*.dylib "$C/MacOS/ffmpeg" "$C/MacOS/em4" "$C/MacOS/em4-run" "$C/MacOS/launcher"; do
    codesign --force -s - "$f" 2>/dev/null || die "Signieren fehlgeschlagen: $f"
done
codesign --force --deep -s - "$new" 2>/dev/null || die "Signieren der App fehlgeschlagen"
fi
# 7. Selbsttest
codesign -v --deep --strict "$new" || die "Selbsttest: codesign -v fehlgeschlagen"
for f in "$C/MacOS/em4" "$C/MacOS/launcher" "$C/MacOS/ffmpeg" "$C"/Frameworks/*.dylib; do
    if otool -L "$f" | tail -n +2 | grep -E "/opt/homebrew|/usr/local|@rpath|@loader_path"; then die "Selbsttest: Fremdpfad in $f"; fi
    otool -L "$f" | tail -n +2 | sed -E 's/^[[:space:]]+//; s/ \(compat.*$//' | grep '^@executable_path/' | while IFS= read -r r; do
        [ -f "$C/MacOS/${r#@executable_path/}" ] || { echo "fehlt: $r (in $f)" >&2; exit 1; }
    done || die "Selbsttest: Verweis ins Leere"
done
[ "$(defaults read "$C/Info" CFBundleShortVersionString)" = "$newver" ] || die "Selbsttest: Version in Info.plist stimmt nicht"
[ -f "$C/Resources/dlls/vBase71.dll" ] || die "Selbsttest: vBase71.dll fehlt"
echo "Selbsttest ok"
# 8. Tauschen
rm -rf "$prev"
mv "$app" "$prev"
if ! mv "$new" "$app"; then mv "$prev" "$app"; die "Tausch fehlgeschlagen, alte App wiederhergestellt"; fi
ok=1
echo "eingespielt: $cur -> $newver (vorherige Version: $prev; Rückfall: tools/apply_update.sh --rollback)"
# 9. Übergang alte App: heißt sie noch „Emergency 4 Bieberfelde (nativ).app“, jetzt in EM4Mac.app umbenennen (samt .prev; die Daten
#    liegen im Benutzerordner und bleiben). Gibt es EM4Mac.app im selben Ordner schon, bleibt der alte Name (kein Überschreiben).
#    Das Umbenennen ändert die Signatur nicht. Letzte Zeile "NEUER-PFAD: <App>" liest der Launcher für den Neustart.
final=$app
case "$(basename "$app")" in
"Emergency 4 Bieberfelde"*.app)
    target="$(dirname "$app")/EM4Mac.app"
    if [ -e "$target" ] || [ -e "$target.prev" ]; then
        echo "Hinweis: $target gibt es schon – die App behält den alten Namen. Eine der beiden bitte löschen."
    elif mv "$app" "$target"; then
        [ -d "$prev" ] && mv "$prev" "$target.prev"
        final=$target
        echo "umbenannt: $(basename "$app") -> EM4Mac.app"
        echo "Hinweis: Dock-Symbol der alten App entfernen und EM4Mac.app neu ins Dock ziehen; Spotlight findet sie nach kurzer Zeit unter „EM4Mac“. macOS fragt wegen der neuen App-Kennung einmal neu nach dem Zugriff aufs lokale Netz."
    else
        echo "Hinweis: Umbenennen in EM4Mac.app fehlgeschlagen, die App behält den alten Namen"
    fi ;;
esac
echo "NEUER-PFAD: $final"
