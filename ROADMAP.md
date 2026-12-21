# Roadmap

Was nach 1.0 geplant ist – ohne feste Termine, Reihenfolge ungefähr wie aufgeführt.

## Neu in 1.3

- **Wachen im Multiplayer automatisch verteilen** – im Launcher (Seite „Multiplayer“) die Aufteilung der Wachen je
  Spielerzahl einstellen, bei Bieberfelde mit der Empfehlung aus dem Handbuch. Beim Start der Partie initialisiert der Host
  alle Wachen selbst und jeder Spieler bekommt seine Fahrzeuge; das Spiel erkennt die Spielerzahl. Mitspieler – auch unter
  Windows – brauchen dafür nichts.
- **Multiplayer mit Windows-Spielern und Mods** – getestet mit Bieberfelde und drei Spielern (zwei Macs, ein Windows-PC).
  Schalter „Mit Windows-Spielern“: Einsätze im Original, damit Windows-Spieler mit unveränderter Mod beitreten können.
- **FMS:** Opfer (mit Liegezeit) und flüchtige Personen auf der Karte, Opferzahl wie im Spiel, „Opfer im Umkreis“ beim
  Antippen eines Einsatzes, Einsatz in der Liste antippen zeigt ihn auf der Karte, Lage-Spalte im Vollbild, Umschalter
  „FMS-Board | Karte“, Brandmeldeanlagen als „ausgelöst“, Freispiel- und Mehrspielerkarte zusammengelegt, wenn sie gleich sind.
- **FMS als Web-App:** Anleitung zum Installieren auf iPad/iPhone und Android, anderes FMS im Netz suchen und wählen,
  Melder-Piepton und „Bildschirm wach halten“ (beides abschaltbar, Standard aus).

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

- **Fuchsburg im FMS: Einsätze mit Einsatzort** – der Ort wird schon erkannt; vor dem Einschalten wird die Alarmierung in einer
  echten Sitzung mit Windows verglichen.
- **Multiplayer mit Windows-Spielern** – Gegenrichtung (Windows-Host) testen.
- **Verbesserungen auch für Windows** – Launcher und Ladezeit-Fixes für Windows-Spieler herausbringen (Plan, kein Muss
  für gemeinsame Partien).
- **Weitere Mods** – mehr Mods aus dem EmergencyX-Katalog auf dem Mac testen und, wo sinnvoll, Profile anlegen
  (FMS-Fahrzeuge, Einsatzregler).
- **Eigene Alarmtöne** – die Alarmierungstöne einer Mod (Bieberfelde hat mehrere, je nach Stichwort) im Launcher gegen
  eigene Töne austauschen.
- **FMS als App für iOS und Android** – das FMS als eigene App in App Store und Play Store veröffentlichen.
- Fertige Luftbilder für EmergencyX-Mods gibt es nur mit Zustimmung des jeweiligen Mod-Teams, für das Grundspiel nie.

## Schon da (1.0 bis 1.3)

- Grundspiel, Kampagne, Freies Spiel, Multiplayer Mac ↔ Mac mit Konfig-Codes
- Mods aus EmergencyX und eigene Mods, Einsatzregler je Mod
- FMS im Browser mit Karte (Luftbild bis 16k, Fahrzeuge, Opfer, Marker, Abgleich im Multiplayer), Webhook, Updater, Fehler melden
- Wachen-Aufteilung im Multiplayer, Multiplayer mit Windows-Spielern (Mac als Host)
- Spiel ohne Windows per Skript von Steam laden (`tools/spiel_von_steam.sh`)

Wünsche und Fehler bitte als [Issue](https://github.com/sgitaize/EM4Mac/issues).
