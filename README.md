# EM4Mac

**Emergency 4 nativ auf dem Mac.** EM4Mac lässt EMERGENCY 4 Deluxe auf Apple-Silicon-Macs laufen, ohne Emulator, ohne Wine
und ohne Windows-VM. Das Spielprogramm wird auf deinem eigenen Mac aus deiner eigenen Kopie des Spiels statisch nach ARM64
übersetzt und gegen eine eigene Windows-Laufzeit gelinkt.

> **Dieses Repo enthält nur eigenen Code.** Spiel und Mods sind nicht enthalten und werden nicht verteilt.
> Du brauchst eine eigene, rechtmäßig erworbene Kopie von EMERGENCY 4 Deluxe (siehe [Was du brauchst](#was-du-brauchst)).

> **Hinweis zur Entstehung:** EM4Mac ist zu rund 95 % mit KI-Unterstützung entstanden (Claude von Anthropic). Ziel war von
> Anfang an nur eins: dass das Spiel auf dem Mac läuft, und zwar gut. Wer das doof findet, muss EM4Mac nicht benutzen.

## Inhalt

- [Was du brauchst](#was-du-brauchst)
- [Installation](#installation)
- [Mods](#mods)
- [Was geht, was nicht](#was-geht-was-nicht)
- [Bauen (Entwickler)](#bauen-entwickler)
- [Danke](#danke)
- [Lizenz](#lizenz)
- [Rechtliches und Kontakt](#rechtliches-und-kontakt)

## Was du brauchst

| | |
|---|---|
| **Mac** | Apple Silicon (M1 oder neuer). Intel-Macs werden nicht unterstützt. |
| **macOS** | 14 Sonoma oder neuer |
| **Arbeitsspeicher** | mindestens 8 GB, 16 GB empfohlen (das einmalige Bauen braucht bis zu 7 GB) |
| **Speicherplatz** | mindestens 5 GB frei für den Bau, dazu der Spielordner (~3 GB) und je Mod ~1–2 GB |
| **Xcode Command Line Tools** | zum Übersetzen auf deinem Mac. Das Setup prüft das und installiert sie auf Knopfdruck (`xcode-select --install`). Das volle Xcode ist nicht nötig. |
| **Das Spiel** | ein vollständiger Spielordner von **EMERGENCY 4 Deluxe** mit der **Em4.exe in Version 1.3f** (siehe unten; Steam-Käufer: [Memory Patcher](#steam-version-em4exe-13f-über-den-em4-memory-patcher)) |
| **Internet** | nur für die Command Line Tools, Updates und – wenn du willst – Mods aus EmergencyX |

### Das Spiel: welche Version?

Das Setup prüft jede benötigte Datei per SHA-256 und sagt dir genau, was fehlt oder nicht passt.

- **Benötigt wird die `Em4.exe` von EMERGENCY 4 Deluxe 1.3f** (Build vom 11.10.2007, z. B. aus der DVD-Ausgabe), dazu der
  übrige Spielordner (`Data/`, `vBase71.dll`, `vision71.dll` usw.). Geprüft wird der Programmcode, nicht die ganze Datei:
  Dieselbe Exe mit gesetztem 4-GB-Flag oder anderem Symbol wird ebenfalls erkannt.
- **Die `Em4.exe` der Steam-Version wird nicht unterstützt.** Sie ist ein anderer Build (2010) und mit dem Kopierschutz
  SteamStub verschlüsselt. EM4Mac umgeht keinen Kopierschutz – das Setup erkennt diese Datei und erklärt das.
- Der `Data/`-Ordner sollte im Originalzustand sein. Hat ein Mod-Installer dort Dateien überschrieben, zeigt das Setup
  einen Hinweis, welche Dateien betroffen sind und wie du sie zurückbekommst. Mods laufen bei EM4Mac ohne Änderungen an
  `Data/` (siehe [Mods](#mods)).

### Spieldateien ohne Windows auf den Mac holen

Steam für Mac zeigt EMERGENCY 4 Deluxe nicht zum Installieren an, weil es ein reines Windows-Spiel ist. Die Dateien deines
Steam-Kaufs bekommst du trotzdem ohne Windows und ohne VM, mit **SteamCMD**, dem offiziellen Kommandozeilen-Werkzeug von Valve.

**Am einfachsten mit dem Skript** – in der Terminal-App einfügen:

```sh
/bin/bash -c "$(curl -fsSL https://raw.githubusercontent.com/sgitaize/EM4Mac/main/tools/spiel_von_steam.sh)"
```

Es besorgt SteamCMD (über Homebrew, falls installiert, sonst direkt von Valve, ohne Admin-Rechte), fragt nach deinem
Steam-Kontonamen, lädt das Spiel auf Deutsch nach `~/Games/Emergency4` und öffnet danach das Setup mit diesem Ordner.
Passwort und Steam-Guard-Code gibst du direkt bei Steam ein; das Skript sieht sie nicht. Einen vorhandenen Spielordner rührt
es nicht an. Anderer Ordner: Pfad anhängen, z. B. `… spiel_von_steam.sh)" -- ~/Games/Emergency4-Steam`.
[Skript ansehen](tools/spiel_von_steam.sh)

**Oder von Hand:**

```sh
brew install --cask steamcmd     # oder von https://developer.valvesoftware.com/wiki/SteamCMD
steamcmd +@sSteamCmdForcePlatformType windows \
         +force_install_dir ~/Games/Emergency4 \
         +login DEIN_STEAM_NAME \
         +app_set_config 757210 language german \
         +app_update 757210 validate \
         +quit
```

(`757210` ist die App-ID von EMERGENCY 4 Deluxe auf Steam. SteamCMD fragt nach Passwort und Steam-Guard-Code; bei der
Steam-Guard-App bestätigst du die Anmeldung dort – kommt keine Benachrichtigung, die App öffnen und unter dem Schild-Symbol nachsehen.
`DEIN_STEAM_NAME` ist der Kontoname, mit dem du dich anmeldest, nicht der Anzeigename im Profil. Ohne `language german` lädt
SteamCMD die **englische** Version; das Setup merkt das und sagt dir Bescheid. Die Passwortabfrage braucht ein echtes Terminal.)

Damit hast du den kompletten, originalen Spielordner – **aber mit der Steam-`Em4.exe`, die EM4Mac nicht unterstützt** (siehe
oben). **Steam allein reicht für EM4Mac also nicht:** Du brauchst zusätzlich die `Em4.exe` 1.3f aus einer Nicht-Steam-Ausgabe
von EMERGENCY 4 Deluxe, z. B. der DVD.

### Steam-Version: Em4.exe 1.3f über den EM4 Memory Patcher

Viele Spieler der Community nutzen unter Windows den
[EM4 Memory Patcher](https://github.com/annabelsandford/em4_mem_patch) (ein eigenständiges Community-Werkzeug, nicht Teil von
EM4Mac). Wählt man dort „Steam-Version: Ja“, ersetzt er die `Em4.exe` der Steam-Installation durch die Version 1.3f. EM4Mac
erkennt diese Exe. Danach den Spielordner vom Windows-PC auf den Mac kopieren.

Erkennt das Setup die `Em4.exe` nicht als 1.3f, fragt es nach der Wahl des Spielordners nach, wie du weitermachen willst:
**Selbst patchen** (Anleitung wie oben, Link zum Patcher) oder **Ich habe die Datei schon**: Du wählst eine Datei mit der
`Em4.exe` 1.3f, die du selbst bereitgestellt hast. Das Setup prüft sie (Windows-Programm, Code der 1.3f), sichert die bisherige
`Em4.exe` als `Em4-backup.exe` (eine vorhandene Sicherung wird nie überschrieben) und legt die neue Datei als `Em4.exe` in den
Spielordner. Das Setup lädt dabei nichts herunter. Du kannst von hier [EM4 Memory Patcher](https://github.com/annabelsandford/em4_mem_patch) auch die Em4.st Datei laden und für die 1.3f angeben, sie wird automatisch erkannt. An der Stelle nochmals: Em4Mac liefert keine Version mit entferntem Kopierschutz aus.

> **Hinweis:** Die Nutzung des Patchers erfolgt auf eigene Verantwortung. EM4Mac liefert keine `Em4.exe`, lädt keine herunter
> und steht in keiner Verbindung zum Patcher oder seiner Autorin. Ob die Nutzung in deinem Land und für deine Kopie des Spiels
> zulässig ist, musst du selbst prüfen; ich übernehme dafür keine Gewähr und keine Haftung. Der Patcher läuft nur unter Windows.

Andere Wege, den Spielordner auf den Mac zu bringen: von einem Windows-PC kopieren (USB-Stick, Netzwerk) oder von einer
vorhandenen Installation einer Nicht-Steam-Ausgabe. Wohin der Ordner kommt, ist egal; Standard ist `~/Games/Emergency4`.

## Installation

1. **`EM4Mac-Installer.pkg`** aus den [Releases](https://github.com/sgitaize/EM4Mac/releases) laden.
2. **Doppelklick auf das Paket.** Weil EM4Mac nicht bei Apple notarisiert ist (bewusst – siehe unten), blockiert macOS das
   Paket beim ersten Öffnen mit „… wurde nicht geöffnet“ bzw. „Apple konnte nicht überprüfen …“. Dann:
   1. Im Dialog **„Fertig“** klicken (nicht „In den Papierkorb legen“).
   2. **Systemeinstellungen › Datenschutz & Sicherheit** öffnen und ganz nach unten scrollen.
   3. Bei der Meldung zu „EM4Mac-Installer.pkg“ auf **„Dennoch öffnen“** klicken und mit Passwort bzw. Touch ID bestätigen.
   4. Das Paket öffnet sich, durchklicken. Es installiert nur das Programm **„EM4Mac Setup“** nach `/Programme`.
3. **EM4Mac Setup** startet danach von selbst:
   1. Spielordner wählen – die Dateien werden geprüft.
   2. Voraussetzungen – fehlen die Command Line Tools, installiert das Setup sie auf Knopfdruck.
   3. Ziel wählen (`/Programme` oder `~/Programme`).
   4. **Bauen.** Das dauert je nach Mac etwa 10 bis 40 Minuten, der Mac bleibt dabei wach. Abbrechen geht jederzeit.
4. Am Ende **„Spiel starten“**. Es entsteht `EM4Mac.app` – sie wurde auf deinem Mac gebaut und startet ohne weitere Rückfrage.
5. Beim ersten Start fragt macOS nach dem **Zugriff auf das lokale Netzwerk**. Für den Mehrspieler-Modus bitte erlauben.

**Warum nicht signiert/notarisiert?** EM4Mac ist ein Hobbyprojekt, und du sollst selbst entscheiden, ob du ihm vertraust: Der
komplette Quellcode liegt hier, das Paket wird von GitHub Actions aus genau diesem Code gebaut (siehe `Actions`). Mit
„Dennoch öffnen“ triffst du diese Entscheidung einmal bewusst.

**Updates:** Im Launcher unter **Info › Nach Updates suchen**. Ein Update bringt nur den eigenen Code von EM4Mac; das Spiel wird
danach lokal neu gebaut (meist in unter einer Minute).

**Daten und Logs:** Spielstände und Einstellungen unter `~/Library/Application Support/em4-recomp`, Logs unter
`~/Library/Logs/em4-recomp`. Deinstallieren: `EM4Mac.app` und `EM4Mac Setup.app` in den Papierkorb, bei Bedarf die beiden
Ordner dazu. Dein Spielordner wird von EM4Mac nicht verändert – einzige Ausnahme ist der Austausch der `Em4.exe`, wenn du ihn
im Setup selbst auslöst (siehe oben, mit Sicherung der alten Datei).

## Mods

Mods sind **optional** und werden **nicht mitgeliefert**. EM4Mac startet standardmäßig das Grundspiel. Im Launcher unter
**Mods** wählst du, ob du ohne Mod oder mit einer Mod spielst. Mods ändern bei EM4Mac nie deinen Spielordner: Was ein
Mod-Installer unter Windows nach `Data/` kopieren würde, blendet EM4Mac als eigene Schicht nur für diese Mod ein. So kannst du
gefahrlos zwischen Grundspiel und Mods wechseln.

Es gibt zwei Wege, eine Mod zu bekommen:

1. **Mods aus EmergencyX** (empfohlen): Auf der Mods-Seite einmal „Katalog von EmergencyX laden“ zustimmen. Dann kannst du die
   Mods aus dem Katalog von [EmergencyX](https://emergencyx.de) – derselbe Katalog wie im Emergency Explorer – direkt
   installieren, aktualisieren und entfernen. Jeder Download wird per SHA-512 geprüft.
2. **Mod hinzufügen …**: eine selbst heruntergeladene Mod als Zip oder Ordner auswählen. Reine Windows-Installer (`.exe`) kann
   EM4Mac nicht ausführen; dann die Mod unter Windows installieren und den Ordner aus `Mods/` kopieren.

Getestet ist EM4Mac z. B. mit **Bieberfelde** und **Fuchsburg**; für diese beiden gibt es Extras im Launcher (FMS-Ansicht im
Browser, Einsatzregler je Mod). Andere Mods aus dem Katalog sollten laufen, sind aber auf dem Mac noch ungetestet. Mit den
Mod-Teams ist EM4Mac nicht verbunden; es gelten die Nutzungsbestimmungen der jeweiligen Mod.

## Was geht, was nicht

**Geht:**
- Grundspiel: Kampagne, Freies Spiel/Endlosspiel, Herausforderungen, Speichern und Laden
- Multiplayer Mac ↔ Mac (LAN oder z. B. über Tailscale). Mit Konfig-Codes stellen alle Mitspieler dieselben Einsatzregler ein.
- Mods mit eigener Data-Schicht, Mods aus EmergencyX
- Launcher mit Einstellungen (Auflösung, Fenster, Bildrate), Einsatzregler, FMS-Ansicht im Browser samt Karte, Webhook
  (z. B. für Home Assistant), Updater

**Geht nicht / Grenzen:**
- Nur Apple Silicon, nur macOS 14+
- Nur die `Em4.exe` 1.3f, nicht die Steam-`Em4.exe`
- Multiplayer mit Windows-Spielern: technisch dasselbe Protokoll, aber kaum getestet
- Windows-Installer von Mods (`.exe`, `.e4mod`) laufen nicht auf dem Mac (siehe [Mods](#mods))
- Den Mod-Editor und andere Windows-Werkzeuge des Spiels gibt es nicht
- Fuchsburg im FMS: vorerst nur Fahrzeugstatus, ohne Einsätze und ohne Karte (Fuchsburg meldet Einsätze über eigene Anrufer
  statt über die Einsatzliste des Spiels; Einsatzort folgt in einem späteren Update)

**Fehler melden:** im Launcher unter *Info & Updates* → *Fehler melden*. EM4Mac legt ein Diagnose-Paket (Logs, Version, Mods,
keine Spieldateien, Benutzername entfernt) auf den Schreibtisch und öffnet wahlweise eine Mail mit dem Paket im Anhang oder
ein vorausgefülltes [Issue](https://github.com/sgitaize/EM4Mac/issues) – dort das Paket hineinziehen. Hochgeladen wird nichts
automatisch.

## Aufbau

| Ordner | Inhalt |
|---|---|
| `src/` | Host-Programm, Fixes und native Ersatzfunktionen |
| `launcher/` | SwiftUI-Launcher (Mods, FMS, Webhook, Updater) |
| `installer/` | Setup-App und Paket: baut das Spiel auf dem Mac des Nutzers aus seinen eigenen Dateien |
| `patches/` | Änderungen an [pcrecomp](https://github.com/sp00nznet/pcrecomp) (Basis `ef3f0da`) |
| `tools/` | Bau-, Test- und Messwerkzeuge |
| `tests/` | Eingabeskripte für unbeaufsichtigte Testläufe |
| `web/` | Versuch einer Browser-Version (WASM/WebGL) |
| `analysis/seeds/` | Adresslisten für den Lifter (keine Spielinhalte) |

## Bauen (Entwickler)

Voraussetzungen: Apple-Silicon-Mac, macOS 14+, Xcode-Kommandozeilenwerkzeuge, Homebrew mit `cmake ninja pkgconf python@3.12`.

1. `git clone https://github.com/sp00nznet/pcrecomp vendor/pcrecomp && git -C vendor/pcrecomp checkout ef3f0da`
   und `git -C vendor/pcrecomp apply ../../patches/pcrecomp-em4.patch`
2. Python-Umgebung für den Lifter: `python3.12 -m venv .venv && .venv/bin/pip install capstone==5.0.9 pefile==2024.8.26`
3. Eigene Spieldateien bereitstellen (Standard `~/Games/Emergency4`, `tools/data/em4-original.tsv` listet die erwarteten Prüfsummen).
4. Laufzeit-Bibliotheken (SDL, FreeType, LGPL-ffmpeg; Quellen gepinnt und geprüft): `tools/build_deps.sh`
5. `tools/make_portable_app.sh` – Lift + Kompilieren (10–40 min je nach Mac) und App `EM4Mac.app` in `build/portable/`.
   Schneller zum Ausprobieren mit Homebrew-Bibliotheken: `make`, dann `tools/make_app.sh`.

Installer-Paket ohne Spiel (wie in der CI): `tools/ci_kit.sh --version 1.0.0` → `build/release/`.

## Danke

- **[EmergencyX](https://emergencyx.de)** – für die Erlaubnis, den Mod-Katalog des Emergency Explorers in EM4Mac zu nutzen.
  Die Mod-Liste, die Versionsinfos und die Downloads unter „Mods aus EmergencyX“ kommen von dort (bzw. von den dort verlinkten
  Seiten der Mod-Teams). EM4Mac ist trotzdem ein eigenständiges Projekt und kein Angebot von EmergencyX – bei Problemen mit
  EM4Mac bitte nicht an EmergencyX wenden, sondern hier ein Issue aufmachen.
- **Den Mod-Teams** der EM4-Community, deren Arbeit das Spiel bis heute am Leben hält.
- **[pcrecomp](https://github.com/sp00nznet/pcrecomp)** (sp00nznet) – Lifter und Laufzeit, auf denen EM4Mac aufbaut.
- **SDL, FreeType, FFmpeg, Capstone, pefile** – siehe [Lizenz](#lizenz).
- **Sixteen Tons Entertainment** für EMERGENCY 4.

## Lizenz

Der eigene Code steht unter der **MIT-Lizenz** (`LICENSE`). Fremde Teile behalten ihre Lizenzen:

| Teil | Lizenz | Wie eingebunden |
|---|---|---|
| pcrecomp (Lifter, Laufzeit-Header) | MIT (`vendor/pcrecomp/LICENSE`, `NOTICE`, `LICENSES/`) | geholt + `patches/` |
| SDL3 / sdl2-compat / SDL2_ttf | zlib | `tools/build_deps.sh`, dynamisch |
| FreeType | FreeType License (FTL) | `tools/build_deps.sh`, dynamisch |
| FFmpeg (nur LGPL-Teile) | LGPL 2.1 | `tools/build_deps.sh`, dynamisch |
| Capstone, pefile (Lifter) | BSD, MIT | per pip |
| gl4es, pl_mpeg (nur Browser-Versuch `web/`) | MIT | nicht in der Mac-App |

Die Lizenztexte der Bibliotheken legt `tools/make_app.sh` in die App (`Contents/Resources/licenses`).

## Rechtliches und Kontakt

EMERGENCY ist eine Marke der jeweiligen Rechteinhaber. EM4Mac ist ein unabhängiges, nicht-kommerzielles Fanprojekt und weder mit
den Rechteinhabern des Spiels noch mit EmergencyX oder den Teams der genannten Mods verbunden. Mods werden nicht mitgeliefert;
es gelten deren Nutzungsbestimmungen.

- Das Repo und die Releases enthalten **nichts vom Spiel**: keine Spieldateien, keinen übersetzten Spielcode, keine fertige
  Spiel-App. Der Lift und der Bau laufen auf deinem Mac, aus deiner eigenen, rechtmäßig erworbenen Kopie.
  Die gebaute App ist nur für den eigenen Gebrauch und darf nicht weitergegeben werden.
- EM4Mac selbst umgeht keinen Kopierschutz: Die Steam-Version der Em4.exe (mit Kopierschutz) wird erkannt und nicht
  verarbeitet. EM4Mac enthält, verteilt und lädt keine Em4.exe. Der Hinweis auf den EM4 Memory Patcher ist ein Verweis auf ein
  fremdes Werkzeug, dessen Nutzung in der Verantwortung des Nutzers liegt.
- Die Dateien unter `src/` ersetzen einzelne Spielfunktionen durch eigene Implementierungen, damit das Spiel auf dem Mac
  läuft (Leistung, Fehlerbehebung, Mac-Anbindung). Sie funktionieren nur zusammen mit dem Original.

**Kontakt:** Simon Gutjahr · [kontakt@simongutjahr.de](mailto:kontakt@simongutjahr.de)
Rechteinhaber mit Einwänden erreichen mich per Mail oder über ein Issue in diesem Repo. Ich reagiere umgehend.
