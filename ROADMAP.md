# Roadmap

Was nach 1.0 geplant ist – ohne feste Termine, Reihenfolge ungefähr wie aufgeführt.

## Neu in 1.2

- **FMS-Karte als Luftbild** – „Luftbild erstellen“ im Launcher: Das Spiel fliegt die Freispiel-Karte einmal automatisch ab
  und setzt ein Luftbild zusammen, lokal auf deinem Mac (bis 16384 Pixel, je nach Stufe 1 bis 10 Minuten). Die Karten-Seite
  zoomt bis auf einzelne Dächer, auch per Fingergeste auf iPad und Handy; QR-Code im Launcher, als Web-App auf den
  Home-Bildschirm legbar.
- **FMS-Karte: Fahrzeuge mit Funkrufnamen** – die eigenen Fahrzeuge als Punkte in Statusfarbe auf der Karte, dazu eine Liste
  der aktiven Fahrzeuge neben der Karte; die Seite folgt der Karte, die im Spiel läuft.
- **Eigene Marker und Zeichnungen** – mehr Symbole (Einsatzleitung, Bereitstellungsraum, Verletztensammelstelle …), Linien und
  Flächen (z. B. Absperrungen), Export/Import als Datei und im Multiplayer automatisch zwischen den Mitspielern abgeglichen (die Launcher finden sich im Netz).
- **Multiplayer mit Windows-Spielern** – erster Test bestanden (Mac-Host, Windows-Mitspieler, Grundspiel).

## Als Nächstes

- **Einheiten-Aufteilung im Multiplayer** – die Wachen-Aufteilung je Spielerzahl (bei Bieberfelde die Empfehlung aus dem
  Handbuch) im Launcher einstellen; der Host verteilt die Wachen beim Initialisieren automatisch an die Mitspieler.
- **Fuchsburg im FMS: Einsätze mit Einsatzort** – der Ort wird schon erkannt; vor dem Einschalten wird die Alarmierung in einer
  echten Sitzung mit Windows verglichen.
- **Multiplayer mit Windows-Spielern** – Gegenrichtung (Windows-Host) und Mods testen.
- **Weitere Mods** – mehr Mods aus dem EmergencyX-Katalog auf dem Mac testen und, wo sinnvoll, Profile anlegen
  (FMS-Fahrzeuge, Einsatzregler).
- Fertige Luftbilder für EmergencyX-Mods gibt es nur mit Zustimmung des jeweiligen Mod-Teams, für das Grundspiel nie.

## Schon da (1.0 bis 1.2)

- Grundspiel, Kampagne, Freies Spiel, Multiplayer Mac ↔ Mac mit Konfig-Codes
- Mods aus EmergencyX und eigene Mods, Einsatzregler je Mod
- FMS im Browser mit Karte (Luftbild bis 16k, Fahrzeuge, Marker, Abgleich im Multiplayer), Webhook, Updater, Fehler melden
- Spiel ohne Windows per Skript von Steam laden (`tools/spiel_von_steam.sh`)

Wünsche und Fehler bitte als [Issue](https://github.com/sgitaize/EM4Mac/issues).
