#!/bin/sh
# tools/make_icon.sh - App-Symbol EM4Mac bauen: launcher/assets/em4mac-icon*.svg -> launcher/assets/EM4Mac.icns
# (alle Größen 16-1024; 16 px aus em4mac-icon-16.svg, 32 px (16@2x, 32@1x) aus em4mac-icon-32.svg, ab 64 px das Master-SVG).
# Nur macOS-Bordmittel (swiftc, NSImage-SVG, iconutil). Das .icns liegt im Repo, make_app.sh braucht dieses Skript also nicht.
set -e
cd "$(dirname "$0")/.."
A=launcher/assets
w=$(mktemp -d); trap 'rm -rf "$w"' EXIT
swiftc -O tools/icon_render.swift -o "$w/render"
set_=$w/EM4Mac.iconset; mkdir -p "$set_"
r() { "$w/render" "$A/$1" "$set_/$2" "$3"; }
r em4mac-icon-16.svg icon_16x16.png 16
r em4mac-icon-32.svg icon_16x16@2x.png 32
r em4mac-icon-32.svg icon_32x32.png 32
r em4mac-icon.svg icon_32x32@2x.png 64
r em4mac-icon.svg icon_128x128.png 128
r em4mac-icon.svg icon_128x128@2x.png 256
r em4mac-icon.svg icon_256x256.png 256
r em4mac-icon.svg icon_256x256@2x.png 512
r em4mac-icon.svg icon_512x512.png 512
r em4mac-icon.svg icon_512x512@2x.png 1024
iconutil -c icns "$set_" -o "$A/EM4Mac.icns"
# Vorschau-PNG fürs README/Launcher (512 px)
cp "$set_/icon_512x512.png" "$A/em4mac-icon-512.png"
echo "$A/EM4Mac.icns ($(du -h "$A/EM4Mac.icns" | cut -f1))"
