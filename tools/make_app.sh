#!/bin/sh
# tools/make_app.sh [--exe <binary>] [--name <App-Name>] [--log <logname>] [ziel.app] - ein Binary
# (Standard build/em4) als macOS-App verpacken.
#   Standard: ~/Applications/<App-Name>.app, App-Name "EM4Mac" (Bundle-ID de.sgitaize.em4mac), Log em4
#   Test-App neben der normalen (eigene Bundle-ID de.sgitaize.em4mac.<name> und eigenes Log):
#     tools/make_app.sh --exe build/em4-app --name "EM4Mac Test" --log em4-test
# Version: EM4_VERSION=0.x.y (Release, tools/release.sh) -> CFBundleShortVersionString; sonst ein Tag v0.x.y genau auf
# HEAD, sonst der Git-Kurzhash des Binarys. CFBundleVersion ist immer "<hash> <datum>" (Build).
# Symbol: launcher/assets/EM4Mac.icns (eigenes, tools/make_icon.sh) -> Resources/EM4Mac.icns.
#   (oder make app EXE=… APP_NAME=… APP_LOG=…, mit den Build-Variablen des Binarys, sonst baut make es neu)
# Das Bundle enthält eine Kopie des Binarys und des umbasierten vBase71.dll
# (EM4_BUILD zeigt auf Resources), damit ein späterer Entwickler-Build die App
# nicht verändert. Spieldaten bleiben in ~/Games/Emergency4, Spielstände im
# Benutzerordner (~/Library/Application Support/em4-recomp). Start: Vollbild,
# Ton, Mod laut Launcher-Auswahl (Standard Grundspiel); Log nach ~/Library/Logs/em4-recomp/<logname>.log (vorheriges .1, Info.plist EM4LogName).
# Die SDL2-/ffmpeg-Bibliotheken kommen aus Homebrew (nicht eingebettet).
# Contents/MacOS/launcher ist der native SwiftUI-Launcher (launcher/*.swift, build/launcher),
# em4 das Spiel, em4-run das bisherige Startskript (Direktstart ohne Launcher:
# "launcher --direct [Argumente]" oder EM4_DIRECT=1).
# tools/make_app.sh --launcher baut nur build/launcher (Makefile-Ziel "launcher").
# EM4_PORTABLE=1 bettet SDL2/ffmpeg & Co. ein (tools/bundle_libs.sh) – für einen anderen Mac; mit DEPS=<prefix> (eigene
# Bibliotheken, macOS 14) auch ffmpeg-Programm + Lizenzen: das ist tools/make_portable_app.sh.
# EM4_EXE=<binary> wie --exe. EM4_KIT=1 (tools/make_kit.sh): App-Vorlage für den
# Installer – eingebettete Bibliotheken + ffmpeg, aber nichts aus dem Spiel (kein Binary,
# kein vBase71.dll, keine Launcher-Musik; das Symbol ist eigenes); die setzt installer/kit/build.sh ein.
set -e
cd "$(dirname "$0")/.."
build_launcher() {
    mkdir -p build
    if [ ! -x build/launcher ] || [ -n "$(find launcher -name '*.swift' -newer build/launcher)" ]; then
        swiftc -O -parse-as-library -swift-version 5 -target arm64-apple-macos14.0 launcher/*.swift -o build/launcher
    fi
}
if [ "$1" = "--launcher" ]; then build_launcher; echo build/launcher; exit 0; fi
build_launcher
exe=${EM4_EXE:-build/em4}
name="EM4Mac"
logname=em4
while [ $# -gt 0 ]; do
    case "$1" in
    --exe) exe=$2; shift 2 ;;
    --name) name=$2; shift 2 ;;
    --log) logname=$2; shift 2 ;;
    *) break ;;
    esac
done
app=${1:-"$HOME/Applications/$name.app"}
# Bundle-ID je Name (die Test-App ist ein eigenes Programm neben der normalen). Früher de.simon.em4-recomp; Spielstände,
# launcher.json und Logs hängen nicht an der Bundle-ID (~/Library/Application Support/em4-recomp, ~/Library/Logs/em4-recomp).
bid=de.sgitaize.em4mac
[ "$name" != "EM4Mac" ] && bid="de.sgitaize.em4mac.$(printf %s "$name" | tr -cs 'A-Za-z0-9' '-' | tr 'A-Z' 'a-z' | sed 's/^-//; s/-$//')"
[ -x "$exe" ] || { echo "$exe fehlt – erst make"; exit 1; }
rm -rf "$app.tmp"
mkdir -p "$app.tmp/Contents/MacOS" "$app.tmp/Contents/Resources/dlls"
cp "$exe" "$app.tmp/Contents/MacOS/em4"
# Vorlage (EM4_KIT): $exe ist nur ein Probe-Binary mit den Link-Flags des Spiels (tools/make_kit.sh, für bundle_libs.sh),
# es wird unten wieder entfernt; vBase71.dll kommt erst beim Nutzer dazu (installer/kit/build.sh)
if [ -z "$EM4_KIT" ]; then
    [ -f build/dlls/vBase71.dll ] || { echo "build/dlls/vBase71.dll fehlt (tools/rebase_pe.py)"; exit 1; }
    cp build/dlls/vBase71.dll "$app.tmp/Contents/Resources/dlls/"
fi
# eigenes App-Symbol (Funkmeldeempfänger, launcher/assets; nichts aus dem Spiel)
cp launcher/assets/EM4Mac.icns "$app.tmp/Contents/Resources/EM4Mac.icns"
cp build/launcher "$app.tmp/Contents/MacOS/launcher"
cat > "$app.tmp/Contents/MacOS/em4-run" <<SH
#!/bin/sh
here=\$(cd "\$(dirname "\$0")" && pwd)
logs="\$HOME/Library/Logs/em4-recomp"
mkdir -p "\$logs"
[ -f "\$logs/$logname.log" ] && mv -f "\$logs/$logname.log" "\$logs/$logname.log.1"
export EM4_BUILD="\$here/../Resources"
# Mod: EM4_MOD aus der Umgebung (auch leer = Grundspiel, vom Launcher so gesetzt), sonst "mod" aus launcher.json, sonst Grundspiel
if [ -z "\${EM4_MOD+x}" ]; then
    EM4_MOD=\$(sed -n 's/.*"mod" *: *"\\([^"]*\\)".*/\\1/p' "\${EM4_USER:-\$HOME/Library/Application Support/em4-recomp}/launcher.json" 2>/dev/null | head -n 1)
fi
export EM4_MOD
# Versionsanzeige im Spiel-Hauptmenü: "EM4Mac <Version>" bei Release-Version (0.x.y), sonst meldet das Spiel "EM4Mac dev <hash>"
av=\$(defaults read "\$here/../Info" CFBundleShortVersionString 2>/dev/null || true)
case "\$av" in [0-9]*.[0-9]*) export EM4_APP_VERSION="\$av" ;; *) unset EM4_APP_VERSION ;; esac
exec "\$here/em4" "\$@" > "\$logs/$logname.log" 2>&1
SH
chmod +x "$app.tmp/Contents/MacOS/em4-run" "$app.tmp/Contents/MacOS/launcher"
if [ -d launcher/scripts ]; then
    mkdir -p "$app.tmp/Contents/Resources/scripts"
    cp launcher/scripts/* "$app.tmp/Contents/Resources/scripts/" 2>/dev/null || true
fi
# Update einspielen aus dem Launcher (Info-Fenster); kommt über Resources/scripts auch per Update-Paket (make_update.sh)
mkdir -p "$app.tmp/Contents/Resources/scripts"
cp tools/apply_update.sh "$app.tmp/Contents/Resources/scripts/apply_update.sh"
chmod +x "$app.tmp/Contents/Resources/scripts/apply_update.sh"
# Version: die des Binarys ($exe.version vom Makefile: "<hash>[-dirty] <datum>"), sonst aus git
if [ -z "$EM4_KIT" ] && [ -f "$exe.version" ]; then build=$(cut -d' ' -f1 "$exe.version"); verdate=$(cut -d' ' -f2- "$exe.version")
else build=$(git describe --always --dirty --abbrev=7 2>/dev/null || echo dev); verdate=$(date +%d.%m.%Y); fi
ver=${EM4_VERSION:-}
[ -n "$ver" ] || ver=$(git describe --tags --exact-match --match 'v[0-9]*' 2>/dev/null | sed 's/^v//' || true)
[ -n "$ver" ] || ver=$build
case "$ver" in v[0-9]*) ver=${ver#v} ;; esac
cat > "$app.tmp/Contents/Info.plist" <<PL
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleName</key><string>$name</string>
<key>CFBundleDisplayName</key><string>$name</string>
<key>EM4Subtitle</key><string>Emergency 4 nativ auf dem Mac</string>
<key>CFBundleIdentifier</key><string>$bid</string>
<key>EM4LogName</key><string>$logname</string>
<key>EM4Binary</key><string>$(basename "$exe") $(date +%Y-%m-%d)</string>
<key>CFBundleExecutable</key><string>launcher</string>
<key>CFBundleIconFile</key><string>EM4Mac</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleShortVersionString</key><string>$ver</string>
<key>CFBundleVersion</key><string>$build $verdate</string>
<key>LSMinimumSystemVersion</key><string>14.0</string>
<key>NSHighResolutionCapable</key><false/>
<key>NSPrincipalClass</key><string>NSApplication</string>
<key>NSLocalNetworkUsageDescription</key><string>Der FMS-Statusserver ist im lokalen Netz erreichbar.</string>
<key>LSApplicationCategoryType</key><string>public.app-category.simulation-games</string>
</dict></plist>
PL
# ffmpeg-Programm (DEPS-Build, LGPL) neben das Spiel (Launcher: Paths.ffmpeg = <MacOS>/ffmpeg), seine Verweise auf Frameworks
embed_ffmpeg() {
    ff="${DEPS:?EM4_KIT braucht DEPS}/bin/ffmpeg"
    cp "$ff" "$app.tmp/Contents/MacOS/ffmpeg"; chmod u+w "$app.tmp/Contents/MacOS/ffmpeg"
    fw="$app.tmp/Contents/Frameworks"
    # was nur ffmpeg braucht (libavfilter, libavdevice) dazukopieren, dann alle DEPS-Verweise
    # von ffmpeg und den neuen Bibliotheken auf Frameworks umbiegen
    for d in $(otool -L "$ff" | tail -n +2 | awk '{print $1}' | grep "^$DEPS/"); do
        b=$(basename "$d")
        [ -f "$fw/$b" ] && continue
        cp -L "$d" "$fw/$b"; chmod u+w "$fw/$b"
        install_name_tool -id "@executable_path/../Frameworks/$b" "$fw/$b" 2>/dev/null
    done
    for f in "$app.tmp/Contents/MacOS/ffmpeg" "$fw"/*.dylib; do
        for d in $(otool -L "$f" | tail -n +2 | awk '{print $1}' | grep "^$DEPS/"); do
            b=$(basename "$d"); [ "$b" = libSDL3.0.dylib ] && b=libSDL3.dylib
            [ -f "$fw/$b" ] || { echo "$(basename "$f") braucht $b, fehlt in Frameworks"; exit 1; }
            install_name_tool -change "$d" "@executable_path/../Frameworks/$b" "$f" 2>/dev/null
        done
    done
}
# EM4_PORTABLE=1: Homebrew-Bibliotheken einbetten (für einen Mac ohne Homebrew) und die
# Launcher-Titelmusik schon hier umwandeln (dort gibt es kein ffmpeg; Bilder aus dem Spiel nutzt der Launcher nicht mehr)
if [ -n "$EM4_KIT" ]; then
    tools/bundle_libs.sh "$app.tmp"
    embed_ffmpeg
    rm -f "$app.tmp/Contents/MacOS/em4"
    rm -rf "$app.tmp/Contents/Resources/dlls"
    rm -rf "$app"; mv "$app.tmp" "$app"
    echo "$app (Vorlage, $ver, unsigniert)"; exit 0
elif [ -n "$EM4_PORTABLE" ]; then
    tools/bundle_libs.sh "$app.tmp"
    # mit DEPS (eigene Bibliotheken, macOS 14): wie im Installer-Kit auch das ffmpeg-Programm und die Lizenzen
    if [ -n "$DEPS" ]; then
        embed_ffmpeg
        [ -d "$DEPS/share/licenses" ] && cp -R "$DEPS/share/licenses" "$app.tmp/Contents/Resources/licenses"
        for lib in "$app.tmp"/Contents/Frameworks/*.dylib "$app.tmp/Contents/MacOS/ffmpeg"; do codesign --force -s - "$lib" 2>/dev/null; done
    fi
    g=${EM4_GAME:-$HOME/Games/Emergency4}; la="$app.tmp/Contents/Resources/launcher-assets"
    mkdir -p "$la"
    ffmpeg -v error -y -i "$g/Data/Audio/Soundtracks/01_maintheme.ogg" -c:a aac -b:a 160k -vn "$la/maintheme.m4a" || true
fi
rm -rf "$app"
mv "$app.tmp" "$app"
# zuletzt das ganze Bundle ad-hoc signieren (Apple Silicon; sonst meldet Gatekeeper „beschädigt“)
codesign --force --deep -s - "$app" 2>/dev/null && codesign -v --deep --strict "$app"
echo "$app ($ver, $exe, Log $logname.log)"
