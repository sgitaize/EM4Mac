#!/bin/sh
# tools/make_installer.sh [--skip-kit] [--kit <ordner>]
# Baut den Installer build/release/EM4Mac-Installer.pkg:
#   1. Build-Kit (tools/make_kit.sh, Standard build/kit; --skip-kit nimmt das vorhandene)
#   2. Setup-App (SwiftUI) → build/installer/EM4Mac Setup.app, Kit in Contents/Resources/kit
#   3. pkgbuild + productbuild (Willkommen, Hinweise, Lizenzen auf Deutsch, postinstall)
# Das .pkg wird hier NICHT installiert. Enthält kein Spiel und keinen Spielcode.
set -e
export COPYFILE_DISABLE=1
cd "$(dirname "$0")/.."
KIT=build/kit
SKIP=0
while [ $# -gt 0 ]; do
    case "$1" in
        --skip-kit) SKIP=1 ;;
        --kit) KIT=${2:?--kit braucht einen Ordner}; SKIP=1; shift ;;
        *) echo "Unbekannte Option: $1"; exit 1 ;;
    esac
    shift
done

if [ "$SKIP" = 0 ]; then tools/make_kit.sh "$KIT"; fi
[ -f "$KIT/build.sh" ] || { echo "Kit fehlt ($KIT/build.sh) – tools/make_kit.sh ausführen oder --kit angeben"; exit 1; }

REV=$(git rev-parse --short HEAD 2>/dev/null || echo dev)
# Versionsnummer für Setup und Paket: muss bei jedem Release wachsen. Bis 1.0.1 stand hier der Git-Hash – macOS vergleicht
# CFBundleVersion beim Installieren und hat das neue Setup übersprungen, wenn der alte Hash „größer“ aussah (910908f > f0baef0).
VER=${EM4_VERSION:-0.0.0}
BUILD=${EM4_BUILD:-$(git log -1 --format=%ct 2>/dev/null || date +%s)}   # Commit-Zeit, wächst mit jedem Stand
OUT=build/installer
APP="$OUT/EM4Mac Setup.app"
REL=build/release
PKG="$REL/EM4Mac-Installer.pkg"
rm -rf "$OUT"; mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources" "$REL"

echo "== Setup-App bauen"
swiftc -O -parse-as-library -swift-version 5 -target arm64-apple-macos14.0 \
    installer/setup/*.swift -o "$APP/Contents/MacOS/EM4MacSetup"
cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
 <key>CFBundleIdentifier</key><string>de.sgitaize.em4mac.setup</string>
 <key>CFBundleName</key><string>EM4Mac Setup</string>
 <key>CFBundleDisplayName</key><string>EM4Mac Setup</string>
 <key>CFBundleExecutable</key><string>EM4MacSetup</string>
 <key>CFBundlePackageType</key><string>APPL</string>
 <key>CFBundleIconFile</key><string>EM4Mac</string>
 <key>CFBundleShortVersionString</key><string>$VER</string>
 <key>CFBundleVersion</key><string>$VER.$BUILD</string>
 <key>EM4MacRevision</key><string>$REV</string>
 <key>LSMinimumSystemVersion</key><string>14.0</string>
 <key>LSArchitecturePriority</key><array><string>arm64</string></array>
 <key>NSHighResolutionCapable</key><true/>
 <key>NSPrincipalClass</key><string>NSApplication</string>
 <key>CFBundleDevelopmentRegion</key><string>de</string>
</dict></plist>
PLIST
cp launcher/assets/EM4Mac.icns "$APP/Contents/Resources/EM4Mac.icns"
echo "== Kit kopieren ($KIT)"
ditto --noextattr --noqtn "$KIT" "$APP/Contents/Resources/kit"
chmod +x "$APP/Contents/Resources/kit/build.sh"
codesign --force --deep -s - "$APP"

echo "== Paket bauen"
STAGE=$OUT/pkgroot; SCRIPTS=$OUT/scripts
mkdir -p "$STAGE" "$SCRIPTS" "$OUT/res"
ditto --noextattr --noqtn "$APP" "$STAGE/EM4Mac Setup.app"
cp installer/pkg/postinstall "$SCRIPTS/postinstall"; chmod +x "$SCRIPTS/postinstall"
cp installer/pkg/welcome.html installer/pkg/readme.html installer/pkg/license.html "$OUT/res/"
# Nicht relocatable: immer nach /Applications
pkgbuild --analyze --root "$STAGE" "$OUT/components.plist" >/dev/null
plutil -replace 0.BundleIsRelocatable -bool NO "$OUT/components.plist"
# Setup immer ersetzen (auch bei gleicher/„älterer“ Version, z. B. Neuinstallation eines Releases)
plutil -replace 0.BundleIsVersionChecked -bool NO "$OUT/components.plist"
plutil -replace 0.BundleHasStrictIdentifier -bool NO "$OUT/components.plist"
pkgbuild --root "$STAGE" --component-plist "$OUT/components.plist" \
    --identifier de.sgitaize.em4mac.setup.pkg --version "$VER.$BUILD" \
    --install-location /Applications --scripts "$SCRIPTS" "$OUT/setup-component.pkg"
cat > "$OUT/distribution.xml" <<XML
<?xml version="1.0" encoding="utf-8"?>
<installer-gui-script minSpecVersion="2">
    <title>EM4Mac – Emergency 4 nativ auf dem Mac</title>
    <welcome file="welcome.html" mime-type="text/html"/>
    <license file="license.html" mime-type="text/html"/>
    <readme file="readme.html" mime-type="text/html"/>
    <options customize="never" require-scripts="false" hostArchitectures="arm64"/>
    <allowed-os-versions><os-version min="14.0"/></allowed-os-versions>
    <domains enable_anywhere="false" enable_currentUserHome="false" enable_localSystem="true"/>
    <choices-outline><line choice="default"><line choice="de.sgitaize.em4mac.setup.pkg"/></line></choices-outline>
    <choice id="default"/>
    <choice id="de.sgitaize.em4mac.setup.pkg" visible="false" title="EM4Mac Setup">
        <pkg-ref id="de.sgitaize.em4mac.setup.pkg"/>
    </choice>
    <pkg-ref id="de.sgitaize.em4mac.setup.pkg" version="$VER.$BUILD" onConclusion="none">setup-component.pkg</pkg-ref>
</installer-gui-script>
XML
rm -f "$PKG"
productbuild --distribution "$OUT/distribution.xml" --resources "$OUT/res" --package-path "$OUT" "$PKG"

echo "== Ergebnis"
ls -lh "$PKG" | awk '{print $5, $9}'
pkgutil --payload-files "$PKG" | head -25
echo "   … $(pkgutil --payload-files "$PKG" | wc -l | tr -d ' ') Einträge im Payload"
