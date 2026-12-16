#!/bin/sh
# tools/make_kit_update.sh [--version <v>] [--no-kit] [<kit-ordner>] - öffentliches Update-Paket build/release/EM4Mac-Kit-<v>.zip
# (docs/UPDATER.md „Öffentliche Updates = Kit-Update“). Inhalt: das Build-Kit (tools/make_kit.sh, Standard build/kit; --no-kit:
# vorhandenes Kit nehmen statt neu zu bauen) + manifest.json. Eingespielt wird es mit tools/apply_kit_update.sh: das Kit baut die
# App auf dem Mac des Nutzers aus dessen eigenem Spiel neu (installer/kit/build.sh, mit Lift-Zwischenspeicher).
# Kein Lift, kein Spiel-Binary, keine Spieldatei ⇒ darf in ein öffentliches Release (tools/release.sh --kit).
# manifest.json: format "kit", version, lift_key (build.sh --lift-key; gleicher Schlüssel wie beim letzten Bau ⇒ kurzer Neubau),
# em4exe_sha256 (installer/kit/hashes.txt), files[] mit sha256 je Datei (Pfade kit/…). Version: --version, sonst EM4_VERSION,
# sonst die der Kit-App-Vorlage; sie wird in kit/app/Contents/Info.plist geschrieben (die gebaute App zeigt sie an).
# Ziel-Ordner: EM4_RELEASE_DIR (Standard build/release).
set -e
cd "$(dirname "$0")/.."
ver=${EM4_VERSION:-}; mk=1
while [ $# -gt 0 ]; do
    case "$1" in
    --version) ver=$2; shift 2 ;;
    --no-kit) mk=0; shift ;;
    -*) echo "usage: $0 [--version <v>] [--no-kit] [<kit-ordner>]"; exit 2 ;;
    *) break ;;
    esac
done
kit=${1:-build/kit}
if [ $mk = 1 ]; then EM4_VERSION=$ver tools/make_kit.sh "$kit"; fi
[ -f "$kit/build.sh" ] && [ -d "$kit/app/Contents" ] || { echo "Kit fehlt: $kit (erst tools/make_kit.sh)"; exit 1; }
kit=$(cd "$kit" && pwd -P)
[ -n "$ver" ] || ver=$(defaults read "$kit/app/Contents/Info" CFBundleShortVersionString)
echo "$ver" | grep -Eq '^[0-9]+\.[0-9]+\.[0-9]+$' || echo "Hinweis: Version $ver ist nicht X.Y.Z (der Launcher vergleicht dann nicht)"
em4exe=$(awk '$2=="Em4.exe"{print $1}' installer/kit/hashes.txt)
[ -n "$em4exe" ] || { echo "Em4.exe-sha256 fehlt in installer/kit/hashes.txt"; exit 1; }
w=$(mktemp -d); trap 'rm -rf "$w"' EXIT
pk="$w/EM4Mac-Kit-$ver"; mkdir -p "$pk"
ditto --norsrc "$kit" "$pk/kit"
plutil -replace CFBundleShortVersionString -string "$ver" "$pk/kit/app/Contents/Info.plist"
find "$pk" \( -name .DS_Store -o -name __pycache__ \) -prune -exec rm -rf {} +
xattr -cr "$pk" 2>/dev/null || true
# Gegenprobe wie make_kit.sh/export_public.sh: nichts Gelifteltes, kein Binary, keine Spieldatei, keine Verknüpfung
if find "$pk" \( -name 'recomp_[0-9]*.c' -o -name 'recomp_funcs.h' -o -iname '*.exe' -o -iname '*.dll' -o -name '*.dds' \
        -o -name '*.ogg' -o -name '*.m4a' -o -name 'em4' -o -name 'icon.icns' -o -name '*_gen[0-9]' -o -type l \) | grep .; then
    echo "Kit-Paket enthält Spieldaten, Geliftetes oder Verknüpfungen – abgebrochen"; exit 1
fi
key=$(sh "$pk/kit/build.sh" --lift-key)
{
    printf '{\n  "format": "kit",\n  "version": "%s",\n  "lift_key": "%s",\n  "em4exe_sha256": "%s",\n  "files": [\n' "$ver" "$key" "$em4exe"
    (cd "$pk" && find kit -type f | LC_ALL=C sort) | {
        first=1
        while IFS= read -r p; do
            case "$p" in *'"'*|*'\'*) echo "unzulässiger Dateiname: $p" >&2; exit 1 ;; esac
            h=$(shasum -a 256 "$pk/$p" | cut -d' ' -f1)
            [ $first = 1 ] || printf ',\n'; first=0
            printf '    {"path": "%s", "sha256": "%s"}' "$p" "$h"
        done
        printf '\n'
    }
    printf '  ]\n}\n'
} > "$pk/manifest.json"
plutil -extract lift_key raw -o - "$pk/manifest.json" >/dev/null || { echo "manifest.json ungültig"; exit 1; }
rel=${EM4_RELEASE_DIR:-build/release}
mkdir -p "$rel"; rel=$(cd "$rel" && pwd -P)
zip="$rel/EM4Mac-Kit-$ver.zip"
rm -f "$zip"
(cd "$w" && ditto -c -k --norsrc --keepParent "EM4Mac-Kit-$ver" "$zip")
echo "$zip ($(du -h "$zip" | cut -f1)), Version $ver, lift_key ${key%"${key#????????????}"}…, $(find "$pk/kit" -type f | wc -l | tr -d ' ') Dateien"
