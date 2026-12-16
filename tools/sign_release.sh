#!/bin/sh
# tools/sign_release.sh [Optionen] <release-ordner>
# Signiert den Installer <release-ordner>/EM4Mac-Installer.pkg (aus tools/make_installer.sh, ad-hoc) für die Weitergabe:
#   1. Paket entpacken (pkgutil --expand-full), Setup-App im Payload suchen
#   2. jede Mach-O-Datei im Kit (Contents/Resources/kit: Bibliotheken, ffmpeg, Launcher, libcapstone) einzeln, dann das
#      Setup-Programm und die App mit Hardened Runtime + sicherem Zeitstempel signieren (keine Entitlements nötig:
#      die Setup-App lädt nur Systembibliotheken; clang/python3 laufen als eigene Prozesse mit eigener Signatur)
#      – .o-Dateien sind kein ausführbarer Code und bleiben unsigniert
#   3. Paket mit derselben PackageInfo/Distribution/Scripts/Resources neu bauen, optional mit Installer-Identität signieren
#   4. Prüfen: codesign --verify --strict --deep, Hardened-Runtime-Flag überall, pkgutil --check-signature
# Notarisiert wird hier NICHT (CI-Job „notarize“, docs/CI.md). Das Kit-Update-Zip bleibt unverändert: seine Dateien
# signiert der lokale Bau ohnehin ad-hoc neu (bundle_libs.sh), und Downloads des Launchers tragen keine Quarantäne.
# Optionen:
#   --app-identity <name|sha1>        Standard: $SIGN_APP_IDENTITY, sonst erste „Developer ID Application“ im Schlüsselbund
#   --installer-identity <name|sha1>  Standard: $SIGN_INSTALLER_IDENTITY, sonst erste „Developer ID Installer“
#   --no-pkg-sign                     Paket nicht signieren (nur App-Inhalt; für lokale Tests ohne Installer-Zertifikat)
#   --keychain <pfad>                 nur in diesem Schlüsselbund suchen (Wegwerf-Schlüsselbund in CI/Tests)
#   --no-timestamp                    ohne Zeitstempel (lokale Tests ohne Netz; Notarisierung verlangt ihn)
#   --keep                            Arbeitsordner behalten
set -e
export COPYFILE_DISABLE=1
APPID=${SIGN_APP_IDENTITY:-}; INSTID=${SIGN_INSTALLER_IDENTITY:-}; PKGSIGN=1; KC=; TS=--timestamp; KEEP=0
while [ $# -gt 1 ]; do
    case "$1" in
        --app-identity) APPID=${2:?}; shift ;;
        --installer-identity) INSTID=${2:?}; shift ;;
        --no-pkg-sign) PKGSIGN=0 ;;
        --keychain) KC=${2:?}; shift ;;
        --no-timestamp) TS=--timestamp=none ;;
        --keep) KEEP=1 ;;
        *) echo "Unbekannte Option: $1"; exit 1 ;;
    esac
    shift
done
REL=${1:?Release-Ordner fehlt}
PKG="$REL/EM4Mac-Installer.pkg"
[ -f "$PKG" ] || { echo "Paket fehlt: $PKG"; exit 1; }
die() { echo "FEHLER: $*" >&2; exit 1; }

kcargs() { [ -n "$KC" ] && printf '%s\n' --keychain "$KC"; return 0; }
find_id() { # policy muster
    if [ -n "$KC" ]; then security find-identity -p "$1" "$KC"; else security find-identity -v -p "$1"; fi \
        | awk -v m="$2" 'index($0, "\"" m) {print $2; exit}'
}
[ -n "$APPID" ] || APPID=$(find_id codesigning "Developer ID Application")
[ -n "$APPID" ] || die "keine „Developer ID Application“-Identität gefunden (--app-identity angeben)"
if [ "$PKGSIGN" = 1 ]; then
    [ -n "$INSTID" ] || INSTID=$(find_id basic "Developer ID Installer")
    [ -n "$INSTID" ] || die "keine „Developer ID Installer“-Identität gefunden (--installer-identity oder --no-pkg-sign)"
fi
echo "== App-Identität: $APPID"; [ "$PKGSIGN" = 1 ] && echo "== Installer-Identität: $INSTID"

W=$(mktemp -d /tmp/em4-sign.XXXXXX)
[ "$KEEP" = 1 ] || trap 'rm -rf "$W"' EXIT
X="$W/x"
pkgutil --expand-full "$PKG" "$X"
COMP=$(find "$X" -maxdepth 1 -name '*.pkg' -type d | head -1)
[ -n "$COMP" ] && [ -f "$COMP/PackageInfo" ] || die "Komponentenpaket nicht gefunden"
APP="$COMP/Payload/EM4Mac Setup.app"
[ -d "$APP" ] || die "Setup-App fehlt im Payload"

sign() { # datei [extra…]
    f=$1; shift
    # shellcheck disable=SC2046
    codesign --force --options runtime $TS $(kcargs) -s "$APPID" "$@" "$f" || die "Signieren fehlgeschlagen: $f"
}
echo "== Kit-Code signieren"
# innen nach außen: jede Mach-O-Datei in Resources (außer Hauptprogrammen eingebetteter Bundles), dann eingebettete Bundles
# (kit/app = Launcher-App-Vorlage; Skripte in Contents/MacOS wie em4-run bekommen eine Signatur, dann das Bundle),
# zuletzt Setup-Programm und App. Der lokale Bau signiert die Vorlage später ohnehin ad-hoc neu.
find "$APP/Contents/Resources" -path '*/Contents/Info.plist' | sed 's|/Contents/Info.plist$||' > "$W/bundles"
while IFS= read -r b; do
    echo "$b/Contents/MacOS/$(plutil -extract CFBundleExecutable raw "$b/Contents/Info.plist")"
done < "$W/bundles" > "$W/mains"
find "$APP/Contents/Resources" -type f | while IFS= read -r f; do
    grep -qxF "$f" "$W/mains" && continue
    case "$(file -b "$f")" in
        Mach-O*object*) ;;
        Mach-O*) sign "$f" 2>/dev/null; echo "   $(echo "$f" | sed "s|^$APP/||")" ;;
    esac
done
while IFS= read -r b; do
    find "$b/Contents/MacOS" -type f -perm +111 | while IFS= read -r f; do
        grep -qxF "$f" "$W/mains" && continue
        case "$(file -b "$f")" in Mach-O*) ;; *) sign "$f" 2>/dev/null; echo "   $(echo "$f" | sed "s|^$APP/||") (Skript)" ;; esac
    done
    sign "$b" 2>/dev/null; echo "   $(echo "$b" | sed "s|^$APP/||")/ (Bundle)"
done < "$W/bundles"
echo "== Setup-App signieren"
sign "$APP/Contents/MacOS/EM4MacSetup"
sign "$APP"

echo "== Prüfen"
codesign --verify --strict --deep -v "$APP" 2>&1 | tail -2
find "$APP" -type f | while IFS= read -r f; do
    case "$(file -b "$f")" in Mach-O*object*) continue ;; Mach-O*) ;; *) continue ;; esac
    codesign -dv "$f" 2>&1 | grep -q 'flags=.*runtime' || { echo "   ohne Hardened Runtime: $f"; echo x >> "$W/bad"; }
    codesign --verify --strict "$f" 2>/dev/null || { echo "   ungültig: $f"; echo x >> "$W/bad"; }
done
while IFS= read -r b; do
    codesign --verify --strict --deep "$b" 2>/dev/null || { echo "   Bundle ungültig: $b"; echo x >> "$W/bad"; }
done < "$W/bundles"
[ -s "$W/bad" ] && die "$(wc -l < "$W/bad" | tr -d ' ') Dateien nicht korrekt signiert"
codesign -dvv "$APP" 2>&1 | grep -E '^(Identifier|Authority|TeamIdentifier|Timestamp|CodeDirectory)' | sed 's/^/   /'

echo "== Paket neu bauen"
id=$(sed -n 's/.*identifier="\([^"]*\)".*/\1/p' "$COMP/PackageInfo" | head -1)
ver=$(sed -n 's/.*<pkg-info[^>]* version="\([^"]*\)".*/\1/p' "$COMP/PackageInfo" | head -1)
loc=$(sed -n 's/.*install-location="\([^"]*\)".*/\1/p' "$COMP/PackageInfo" | head -1)
[ -n "$id" ] && [ -n "$ver" ] && [ -n "$loc" ] || die "PackageInfo unvollständig (id=$id ver=$ver loc=$loc)"
B="$W/b"; mkdir -p "$B"
pkgbuild --analyze --root "$COMP/Payload" "$B/components.plist" >/dev/null
plutil -replace 0.BundleIsRelocatable -bool NO "$B/components.plist"
sargs=; [ -d "$COMP/Scripts" ] && sargs="--scripts $COMP/Scripts"
# shellcheck disable=SC2086
pkgbuild --root "$COMP/Payload" --component-plist "$B/components.plist" --identifier "$id" --version "$ver" \
    --install-location "$loc" $sargs "$B/$(basename "$COMP")" >/dev/null
OUTPKG="$W/EM4Mac-Installer.pkg"
if [ "$PKGSIGN" = 1 ]; then
    # shellcheck disable=SC2046
    productbuild --distribution "$X/Distribution" --resources "$X/Resources" --package-path "$B" \
        --sign "$INSTID" $(kcargs) $( [ "$TS" = --timestamp ] && echo --timestamp ) "$OUTPKG" >/dev/null
    pkgutil --check-signature "$OUTPKG" | sed 's/^/   /' | head -8
else
    productbuild --distribution "$X/Distribution" --resources "$X/Resources" --package-path "$B" "$OUTPKG" >/dev/null
fi
# Gegenprobe: der neue Payload enthält die signierte App
pkgutil --expand-full "$OUTPKG" "$W/chk"
capp=$(find "$W/chk" -maxdepth 3 -name 'EM4Mac Setup.app' -type d | head -1)
codesign --verify --strict --deep "$capp" || die "Gegenprobe: App im neuen Paket ungültig"
sed "s|^$APP|$capp|" "$W/bundles" | while IFS= read -r b; do
    codesign --verify --strict --deep "$b" || die "Gegenprobe: eingebettetes Bundle ungültig: $b"
done
mv -f "$OUTPKG" "$PKG"
echo "== fertig: $PKG ($(ls -lh "$PKG" | awk '{print $5}'))"
