// FMSLogIncidents.swift - Einsatzquelle aus dem Spiel-Log (logfile.txt) fuer Mods mit eigenem Einsatzskript (Fuchsburg: FOXCallManager).
// Liefert dieselben Ereignisse wie einsaetze.txt (NEU/ENDE/RESET); Einsatzliste, Lage und Webhook laufen danach ohne Sonderweg.
import Foundation

/// Profil-Feld ModProfile.logIncidents: Muster der Logzeilen, Textquelle und Kategorie je Meldertext-Schluessel.
struct LogIncidentProfile {
    var resetPattern: String          // neue Partie, Einsatzliste leeren
    var registerPattern: String       // Einsatz belegt einen Platz im Bereich [1, 2): Gruppen 1 und 2
    var eventPattern: String          // Meldertext-Nummer (Gruppe 1), nur Zeilen direkt nach register
    var startedPattern: String        // Einsatz steht (Gruppe 1 = Call-ID); Ersatz, falls kein Event kam
    var finishedPattern: String       // Einsatz abgeschlossen (Gruppe 1 = Platz)
    var eventScriptRel: String        // Skript mit "event == N) comment = "<Schluessel>"" (relativ zum Mod-Ordner)
    var defaultKey: String            // Schluessel, wenn das Skript zu einer Nummer nichts kennt (so macht es das Spiel)
    var keyKeywords: [(prefix: String, keyword: String)]   // Schluessel-Praefix -> Stichwort-Praefix (Kategorie), erster Treffer
    /// Objekt, das die Mod beim Anmelden eines Einsatzes an dessen Ort setzt (Name in fahrzeuge.txt); nil = Einsaetze ohne Ort
    var placeObjectName: String? = nil

    /// Fuchsburg: Scripts/Game/Command/FOXCallManager.script
    static let fox = LogIncidentProfile(
        resetPattern: #"FOX CALL MANAGER : Initialisation"#,
        registerPattern: #"FCM REGISTER : (\d+) (\d+) \d+"#,
        eventPattern: #"ShowEvent, (\d+) 0\s*$"#,
        startedPattern: #"FOX CALL MANAGER : Call started (\d+)"#,
        finishedPattern: #"FOX CALL MANAGER : Call finished (\d+)"#,
        eventScriptRel: "Scripts/Game/Command/FOXCallManager.script",
        defaultKey: "mod:Lang/de/Melder/ID_SUPERV_EVENTP07",
        keyKeywords: [
            ("mod:Lang/de/Melder/EVENT_POL", "POL"), ("mod:Lang/de/Melder/EVENT_RD", "RD"),
            ("mod:Lang/de/Melder/EVENT_TH", "TH"), ("mod:Lang/de/Melder/EVENT_HYD", "TH"), ("mod:Lang/de/Melder/EVENT_BAG", "TH"),
            ("mod:Lang/de/Melder/EVENT_G", "GSG"),
            ("mod:Lang/de/Melder/EVENT_FEU", "FEU"), ("mod:Lang/de/Melder/EVENT_RAUU", "FEU"), ("mod:Lang/de/Melder/EVENT_HEIM", "FEU"),
            ("mod:Lang/de/Melder/EVENT_BMA", "FEU"), ("mod:Lang/de/Melder/EVENT_UH", "FEU"),
        ],
        // RegisterCall: Game::CreateVehicle(PROTOIND, "FOXCM WAIT OBJECT") an der Einsatzstelle, im selben Zug ShowCall -> ShowEvent.
        // Bleibt bei "unklare Lage" (Standard) stehen, bis Kraefte eintreffen; sonst hoechstens ein Bild (dann kein Ort).
        placeObjectName: "FOXCM WAIT OBJECT")
}

enum LogIncidentAction {
    case reset
    case neu(id: Int, key: String, keyword: String)   // key = Sprach-ID des Meldertexts, keyword = Stichwort-Praefix (FEU/RD/POL/TH/GSG oder leer)
    case ende(id: Int)
}

/// Zustandsautomat ueber die Logzeilen (nur auf der FMS-Queue benutzen).
final class LogIncidentParser {
    private let p: LogIncidentProfile
    private let reset, register, event, started, finished: NSRegularExpression
    private var comments: [Int: String] = [:]          // Meldertext-Nummer -> Schluessel
    private var slots: [Int: Int] = [:]                // Platz -> Einsatz-ID (offen)
    private var nextID = 1
    private var pending: (start: Int, end: Int, created: Bool)?

    var placeObjectName: String? { p.placeObjectName }
    /// neue Partie: offene Plaetze vergessen (Meldertexte bleiben)
    func clearState() { slots = [:]; pending = nil }

    init?(profile: LogIncidentProfile, modDir: String) {
        func re(_ s: String) -> NSRegularExpression? { try? NSRegularExpression(pattern: s) }
        guard let a = re(profile.resetPattern), let b = re(profile.registerPattern), let c = re(profile.eventPattern),
              let d = re(profile.startedPattern), let e = re(profile.finishedPattern) else { return nil }
        p = profile; reset = a; register = b; event = c; started = d; finished = e
        if let text = TextIO.readFile(modDir + "/" + profile.eventScriptRel),
           let map = try? NSRegularExpression(pattern: #"event\s*==\s*(\d+)\s*\)\s*comment\s*=\s*"([^"]+)""#) {
            let ns = text as NSString
            for m in map.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
                if let n = Int(ns.substring(with: m.range(at: 1))) { comments[n] = ns.substring(with: m.range(at: 2)) }
            }
        }
    }

    private func groups(_ r: NSRegularExpression, _ line: String) -> [Int]? {
        let ns = line as NSString
        guard let m = r.firstMatch(in: line, range: NSRange(location: 0, length: ns.length)) else { return nil }
        return (1..<m.numberOfRanges).compactMap { Int(ns.substring(with: m.range(at: $0))) }
    }
    private func keyword(for key: String) -> String {
        p.keyKeywords.first { key.hasPrefix($0.prefix) }?.keyword ?? ""
    }
    private func create(event n: Int) -> [LogIncidentAction] {
        guard let pend = pending, !pend.created else { return [] }
        pending?.created = true
        let slot = (pend.start..<pend.end).first { slots[$0] == nil } ?? pend.start
        let id = nextID; nextID += 1
        slots[slot] = id
        let key = comments[n] ?? p.defaultKey
        return [.neu(id: id, key: key, keyword: keyword(for: key))]
    }

    func feed(_ line: String) -> [LogIncidentAction] {
        guard line.contains("FOX") || line.contains("ShowEvent") || line.contains("FCM") else { return [] }   // billiger Vorfilter
        if reset.firstMatch(in: line, range: NSRange(location: 0, length: (line as NSString).length)) != nil {
            slots = [:]; nextID = 1; pending = nil; return [.reset]
        }
        if let g = groups(register, line), g.count >= 2 { pending = (g[0], g[1], false); return [] }
        if pending != nil, let g = groups(event, line), let n = g.first { return create(event: n) }
        if let g = groups(started, line), let n = g.first {
            let out = create(event: n)   // nur wenn kein ShowEvent kam (z. B. Brandmeldeanlage): Call-ID als Meldertext-Nummer
            pending = nil; return out
        }
        if let g = groups(finished, line), let slot = g.first, let id = slots[slot] { slots[slot] = nil; return [.ende(id: id)] }
        return []
    }
}

/// Ort fuer Log-Einsaetze: jedes neue Platzhalter-Objekt der Mod (fahrzeuge.txt, aufsteigende Objekt-ID = Anlegereihenfolge) gehoert
/// zum naechsten neuen Einsatz aus dem Log, in derselben Reihenfolge (das Log kann dem Objekt nachlaufen und umgekehrt).
/// Unverbrauchte Eintraege verfallen nach maxAge Sekunden, damit ein verlorener Partner die Reihenfolge nicht dauerhaft verschiebt.
final class LogIncidentPlacer {
    let name: String
    var maxAge: Double = 90
    private var seen = Set<Int>()
    private var primed = false   // erster Stand nach dem Launcher-Start: vorhandene Objekte gehoeren zu Einsaetzen, die wir nicht kennen
    private var places: [(t: Double, x: Double, y: Double)] = []
    private var waiting: [(t: Double, id: Int)] = []
    init(name: String) { self.name = name }

    func reset() { seen = []; places = []; waiting = [] }

    /// neuer Stand von fahrzeuge.txt
    func positions(_ ps: [FMSVehiclePos], now: Double) -> [(id: Int, x: Double, y: Double)] {
        if !primed { primed = true; seen = Set(ps.filter { $0.name == name }.map(\.id)); return [] }
        for p in ps.filter({ $0.name == name && !seen.contains($0.id) }).sorted(by: { $0.id < $1.id }) {
            seen.insert(p.id); places.append((now, p.x, p.y))
        }
        return pair(now)
    }
    /// neuer Einsatz aus dem Log
    func incident(_ id: Int, now: Double) -> [(id: Int, x: Double, y: Double)] {
        waiting.append((now, id)); return pair(now)
    }
    private func pair(_ now: Double) -> [(id: Int, x: Double, y: Double)] {
        places.removeAll { now - $0.t > maxAge }; waiting.removeAll { now - $0.t > maxAge }
        var out: [(id: Int, x: Double, y: Double)] = []
        while !places.isEmpty && !waiting.isEmpty {
            let p = places.removeFirst(), w = waiting.removeFirst()
            out.append((w.id, p.x, p.y))
        }
        return out
    }
}
