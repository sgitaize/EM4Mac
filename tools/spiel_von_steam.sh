#!/bin/bash
# tools/spiel_von_steam.sh – EMERGENCY 4 Deluxe mit deinem eigenen Steam-Konto auf den Mac laden (ohne Windows).
#
#   /bin/bash -c "$(curl -fsSL https://raw.githubusercontent.com/sgitaize/EM4Mac/main/tools/spiel_von_steam.sh)"
#   oder: bash tools/spiel_von_steam.sh [Zielordner]     (Standard ~/Games/Emergency4 – dort sucht das Setup zuerst)
#
# Ablauf: SteamCMD besorgen (vorhandenes steamcmd → Homebrew, falls installiert → sonst Valves offizielles Archiv nach
# ~/Library/Application Support/EM4Mac/steamcmd, ohne Admin-Rechte), mit deinem Steam-Konto anmelden (Passwort und
# Steam Guard gibst du selbst ein, das Skript sieht sie nie), App 757210 als Windows-Version auf Deutsch laden und prüfen.
# Danach das Setup öffnen – der Ordner ist vorausgewählt.
#
# Das Skript lädt nur von Steam, und nur, was zu deinem Konto gehört. EM4Mac selbst liefert und lädt keine Spieldateien.
# Die Steam-Em4.exe ist nicht die 1.3f; den Weg dahin zeigt dir danach das Setup.
#
# Umgebung (Tests): EM4_STEAMCMD_DIR (eigener Ort für SteamCMD), EM4_STEAM_USER (Kontoname ohne Rückfrage),
#                   EM4_NO_SETUP=1 (Setup am Ende nicht öffnen), EM4_STEAMCMD_FORCE_ARCHIVE=1 (Valve-Archiv erzwingen)
set -euo pipefail

APP=757210
VALVE_URL=https://steamcdn-a.akamaihd.net/client/installer/steamcmd_osx.tar.gz
SCDIR=${EM4_STEAMCMD_DIR:-"$HOME/Library/Application Support/EM4Mac/steamcmd"}

say()  { printf '\033[1m%s\033[0m\n' "$*"; }
fail() { printf '\033[31mFehler:\033[0m %s\n' "$*" >&2; exit 1; }

[ "$(uname -s)" = Darwin ] || fail "Das Skript ist für macOS."
[ "$(uname -m)" = arm64 ] || echo "Hinweis: EM4Mac läuft nur auf Apple Silicon; das Laden geht trotzdem."
[ -t 0 ] || fail "Bitte in der Terminal-App ausführen (Steam fragt nach Passwort und Steam-Guard-Code)."

# --- Zielordner -------------------------------------------------------------------------------------------------------
DEST=${1:-"$HOME/Games/Emergency4"}
case "$DEST" in "~"*) DEST="$HOME${DEST#\~}";; esac
mkdir -p "$(dirname "$DEST")"
DEST="$(cd "$(dirname "$DEST")" && pwd)/$(basename "$DEST")"
if [ -d "$DEST" ] && [ -n "$(ls -A "$DEST" 2>/dev/null)" ]; then
    # nur einen Ordner fortsetzen/prüfen, den SteamCMD selbst angelegt hat – nie einen fremden Spielordner überschreiben
    [ -f "$DEST/steamapps/appmanifest_$APP.acf" ] || fail "$DEST ist nicht leer und stammt nicht von diesem Skript.
       Er wird nicht angerührt. Gib einen anderen Ordner an, z. B.:  bash spiel_von_steam.sh ~/Games/Emergency4-Steam"
    say "Ordner $DEST wurde schon mit SteamCMD geladen – wird geprüft und ergänzt."
    if [ -f "$DEST/Em4-backup.exe" ] && [ -f "$DEST/Em4.exe" ]; then
        # das Setup hat hier schon eine 1.3f eingesetzt; Steam setzt Em4.exe zurück → aufheben
        cp -p "$DEST/Em4.exe" "$DEST/Em4-vor-steam-pruefung.exe"
        echo "Deine bisherige Em4.exe liegt als Em4-vor-steam-pruefung.exe daneben (Steam ersetzt Em4.exe)."
    fi
fi
mkdir -p "$DEST"

# --- SteamCMD besorgen ------------------------------------------------------------------------------------------------
STEAMCMD=""
if [ -z "${EM4_STEAMCMD_FORCE_ARCHIVE:-}" ]; then
    if command -v steamcmd >/dev/null 2>&1; then STEAMCMD=$(command -v steamcmd)
    elif command -v brew >/dev/null 2>&1; then
        say "SteamCMD wird über Homebrew installiert …"
        brew install --cask steamcmd && STEAMCMD=$(command -v steamcmd || true)
    fi
fi
if [ -z "$STEAMCMD" ]; then
    if [ ! -x "$SCDIR/MacOS/steamcmd.sh" ]; then
        say "SteamCMD wird von Valve geladen (steamcdn-a.akamaihd.net) …"
        mkdir -p "$SCDIR/MacOS"
        curl -fL --retry 3 --progress-bar "$VALVE_URL" | tar -xz -C "$SCDIR/MacOS"
        rm -rf "$SCDIR/MacOS/Frameworks"   # wie Homebrew: beim ersten Start legt SteamCMD das selbst neu an
    fi
    STEAMCMD="$SCDIR/MacOS/steamcmd.sh"
fi
[ -x "$STEAMCMD" ] || fail "SteamCMD nicht gefunden ($STEAMCMD)."

# --- Steam-Konto ------------------------------------------------------------------------------------------------------
USER_NAME=${EM4_STEAM_USER:-}
if [ -z "$USER_NAME" ]; then
    hint=""
    vdf="$HOME/Library/Application Support/Steam/config/loginusers.vdf"   # nur lokal gelesen, falls der Steam-Client da ist
    [ -f "$vdf" ] && hint=$(sed -n 's/.*"AccountName"[[:space:]]*"\([^"]*\)".*/\1/p' "$vdf" | head -1)
    echo
    echo "Steam-Kontoname = der Name, mit dem du dich anmeldest (nicht der Anzeigename im Profil)."
    if [ -n "$hint" ]; then read -r -p "Steam-Kontoname [$hint]: " USER_NAME; USER_NAME=${USER_NAME:-$hint}
    else read -r -p "Steam-Kontoname: " USER_NAME; fi
fi
[ -n "$USER_NAME" ] || fail "Kein Kontoname."

echo
say "Anmeldung bei Steam und Download (ca. 2 GB) nach $DEST"
echo "SteamCMD fragt gleich nach deinem Passwort (wird nicht angezeigt) und ggf. dem Steam-Guard-Code."
echo "Mit der Steam-App auf dem Handy: dort die Anmeldung bestätigen – kommt keine Mitteilung, die App öffnen (Schild-Symbol)."
echo
LOG=$(mktemp -t em4-steamcmd)
set +e
"$STEAMCMD" +@sSteamCmdForcePlatformType windows +force_install_dir "$DEST" +login "$USER_NAME" \
    +app_set_config $APP language german +app_update $APP validate +quit 2>&1 | tee "$LOG"
set -e

# --- Prüfen -----------------------------------------------------------------------------------------------------------
echo
grep -q "Success! App '$APP' fully installed" "$LOG" || {
    grep -q "Invalid Password" "$LOG" && fail "Steam hat die Anmeldung abgelehnt (Kontoname oder Passwort falsch). Einfach noch einmal starten."
    grep -q "No subscription" "$LOG" && fail "Dieses Steam-Konto besitzt EMERGENCY 4 Deluxe nicht (App $APP)."
    fail "SteamCMD hat den Download nicht abgeschlossen (Ausgabe oben). Einfach noch einmal starten – es geht dort weiter."
}
rm -f "$LOG"
[ -f "$DEST/Em4.exe" ] && [ -d "$DEST/Data/Lang/de" ] || fail "Download unvollständig: Em4.exe oder Data/Lang/de fehlt."
if [ -d "$DEST/Data/Lang/en" ]; then
    # Rest einer früheren englischen Ladung (ohne language german); das Spiel braucht ihn nicht
    rm -rf "$DEST/Data/Lang/en"; echo "Englische Sprachdateien aus einem früheren Download entfernt."
fi
say "Fertig: EMERGENCY 4 Deluxe (Steam, deutsch) liegt in $DEST"

# --- Setup öffnen -----------------------------------------------------------------------------------------------------
SETUP="/Applications/EM4Mac Setup.app"
if [ -z "${EM4_NO_SETUP:-}" ] && [ -d "$SETUP" ]; then
    echo "Das EM4Mac-Setup öffnet sich jetzt mit diesem Ordner."
    open -n -a "$SETUP" --env EM4_SETUP_GAME="$DEST"
else
    echo "Jetzt EM4Mac-Installer.pkg öffnen (https://github.com/sgitaize/EM4Mac/releases) und im Setup diesen Ordner wählen."
fi
