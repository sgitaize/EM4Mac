// FMS.swift - lokaler FMS-Statusserver ("FMS"): liest logfile.txt des Spiels, zeigt Fahrzeugstatus im Browser.
import Foundation
import Network
import CryptoKit

struct FMSVehicle { var log: String; var display: String; var group: String; var status: Int?; var since: Double }
/// Offener Einsatz (src/fix_fmsevents.c schreibt einsaetze.txt): Stichwort/Meldung aus dem Text des Spiels
struct FMSEvent { var id: Int; var keyword: String; var message: String; var since: Double; var x: Double? = nil; var y: Double? = nil }

/// Liest eine wachsende Textdatei zeilenweise nach (neu angelegte Datei = von vorn).
struct FileTail {
    let path: String
    private var offset: UInt64 = 0, inode: UInt64 = 0, partial = Data()
    private(set) var seen = false
    init(path: String) { self.path = path }

    static func fileID(_ path: String) -> (size: UInt64, ino: UInt64)? {
        var st = stat()
        guard stat(path, &st) == 0 else { return nil }
        return (UInt64(st.st_size), UInt64(st.st_ino))
    }
    static func splitLines(_ d: Data) -> [String] {
        d.split(whereSeparator: { $0 == 10 || $0 == 13 }).map { String(data: Data($0), encoding: .utf8) ?? String(data: Data($0), encoding: .isoLatin1) ?? "" }
    }
    /// ganze Datei als Zeilen, danach am Ende weiterlesen
    mutating func readAll() -> [String] {
        partial = Data()
        guard let id = FileTail.fileID(path), let data = FileManager.default.contents(atPath: path) else { offset = 0; inode = 0; return [] }
        inode = id.ino; offset = UInt64(data.count)
        return FileTail.splitLines(data)
    }
    /// neue vollstaendige Zeilen; restarted = Datei wurde neu angelegt oder gekuerzt
    mutating func poll() -> (lines: [String], restarted: Bool) {
        guard let id = FileTail.fileID(path) else { if seen { offset = 0; inode = 0; seen = false }; return ([], false) }
        seen = true
        var restarted = false
        if id.ino != inode || id.size < offset { inode = id.ino; offset = 0; partial = Data(); restarted = true }
        guard id.size > offset, let fh = FileHandle(forReadingAtPath: path) else { return ([], restarted) }
        defer { try? fh.close() }
        try? fh.seek(toOffset: offset)
        let d = fh.readDataToEndOfFile()
        offset += UInt64(d.count)
        var buf = partial; buf.append(d)
        // letzte unvollstaendige Zeile zurueckhalten
        guard let last = buf.lastIndex(where: { $0 == 10 || $0 == 13 }) else { partial = buf; return ([], restarted) }
        partial = Data(buf[(last + 1)...])
        return (FileTail.splitLines(Data(buf[buf.startIndex...last])), restarted)
    }
}

final class FMSServer {
    static let statusNames: [Int: String] = [
        1: "Frei über Funk", 2: "Einsatzbereit auf Wache", 3: "Einsatz übernommen", 4: "An Einsatzstelle",
        5: "Sprechwunsch", 6: "Nicht einsatzbereit", 7: "Patient aufgenommen", 8: "Bedingt einsatzbereit", 9: "Streife",
    ]

    private let q = DispatchQueue(label: "fms.server")
    private var listener: NWListener?
    private var timer: DispatchSourceTimer?
    let port: UInt16
    let password: String
    private let configPath: String?   // nil = keine Fahrzeugliste (Grundspiel): nur Einsaetze
    private let langDirs: [String]
    private var incidentParser: LogIncidentParser?   // Einsaetze aus logfile.txt (Mod-Profil logIncidents), nil = nur einsaetze.txt
    /// Karte (FMSMap.swift): Minimap + Umrechnung, Marker-Datei, PNG-Cache; nil = kein Karten-Reiter
    var map: FMSMapSource? { maps.first }
    /// alle Karten der aktiven Mod; die Seite wählt per ?karte=<Schlüssel> (ohne: die erste, Freeplay)
    var maps: [FMSMapSource] = []
    /// false = Mod-Profil ohne verlässliche Einsätze (Fuchsburg): keine Einsätze aus Log oder einsaetze.txt, kein Webhook dazu
    var showIncidents = true
    private func pickMap(_ comps: URLComponents?) -> FMSMapSource? {
        if let k = comps?.queryItems?.first(where: { $0.name == "karte" })?.value, let m = maps.first(where: { $0.key == k }) { return m }
        return map
    }
    var markers: FMSMarkerStore?
    var mapCacheDir = NSTemporaryDirectory() + "em4-fms-karten"
    var ffmpeg: String?
    private var mapPNG: [String: Data] = [:]

    // Zustand (nur auf q)
    private var groups: [String] = []
    private var vehicles: [String: FMSVehicle] = [:]     // Schluessel = log-Name
    private var order: [String: [String]] = [:]          // Gruppe -> log-Namen
    private var lastUpdate: Double = 0
    private var log: FileTail
    private var evlog: FileTail
    private var events: [Int: FMSEvent] = [:]           // offene Einsaetze, Schluessel = Einsatz-ID des Spiels
    private var strings: [String: String] = [:]         // Sprach-ID -> Text (ID_FREEPLAY_EVENT_…, BHint_…)

    var onReady: ((String?) -> Void)?   // nil = laeuft, sonst Fehlertext
    /// Live-Ereignisse (JSON-Objekt mit "ereignis"), aufgerufen auf q; nie beim Nachlesen in initTail
    var emitter: (([String: Any]) -> Void)?
    private var live = false
    /// Lagebild: alle lageInterval s ein "lage"-Ereignis, solange gameActive() true ist; einmal aktiv=false danach
    var gameActive: (() -> Bool)?
    var lageInterval: Double = 30
    private var lageNext: Double = 0, lageWasActive = false
    private var partieSince: Double = 0
    private func emit(_ name: String, _ d: [String: Any]) {
        guard live, let e = emitter else { return }
        var o = d; o["ereignis"] = name
        e(o)
    }

    /// langDirs: Ordner mit Sprachtabellen (*.xml), spaetere ueberschreiben fruehere
    init(port: UInt16, password: String, configPath: String?, logPath: String, eventsPath: String, langDirs: [String], logIncidents: LogIncidentParser? = nil) {
        incidentParser = logIncidents
        self.port = port; self.password = password; self.configPath = configPath; self.langDirs = langDirs
        log = FileTail(path: logPath); evlog = FileTail(path: eventsPath)
    }

    // MARK: config.json (tolerant: Kommas vor ] und } erlaubt)
    static func parseConfig(_ data: Data) -> (groups: [String], items: [String: [[String: String]]]) {
        var text = TextIO.decode(data) ?? ""
        text = text.replacingOccurrences(of: "\u{FEFF}", with: "")
        let fixed = text.replacingOccurrences(of: ",(\\s*[\\]}])", with: "$1", options: .regularExpression)
        guard let obj = try? JSONSerialization.jsonObject(with: Data(fixed.utf8)) as? [String: Any] else { return ([], [:]) }
        // Reihenfolge der Gruppen = Reihenfolge im Text
        var names: [String] = []
        if let re = try? NSRegularExpression(pattern: "\"((?:[^\"\\\\]|\\\\.)*)\"\\s*:\\s*\\[") {
            let ns = fixed as NSString
            for m in re.matches(in: fixed, range: NSRange(location: 0, length: ns.length)) {
                let raw = ns.substring(with: m.range(at: 1))
                if let d = try? JSONSerialization.jsonObject(with: Data("[\"\(raw)\"]".utf8)) as? [String], let n = d.first, obj[n] != nil, !names.contains(n) { names.append(n) }
            }
        }
        for k in obj.keys.sorted() where !names.contains(k) { names.append(k) }
        var items: [String: [[String: String]]] = [:]
        for (k, v) in obj {
            guard let arr = v as? [[String: Any]] else { continue }
            items[k] = arr.map { e in
                var r: [String: String] = [:]
                for (kk, vv) in e { r[kk] = "\(vv)" }
                return r
            }
        }
        return (names.filter { items[$0] != nil }, items)
    }

    private func loadConfig() {
        groups = []; vehicles = [:]; order = [:]
        guard let cp = configPath, let d = FileManager.default.contents(atPath: cp) else { return }
        let (names, items) = FMSServer.parseConfig(d)
        groups = names
        for g in names {
            for e in items[g] ?? [] {
                guard let log = e["log"] else { continue }
                vehicles[log] = FMSVehicle(log: log, display: e["display"] ?? log, group: g, status: nil, since: 0)
                // Anfangszustand der config.json bewusst nicht uebernommen: unbekannt bis zur Logzeile
                order[g, default: []].append(log)
            }
        }
    }

    // MARK: Sprachtabellen (<string name="ID">Text</string>, UTF-16 mit BOM)
    private static let stringRE = try! NSRegularExpression(pattern: "<string\\s+name=\"([^\"]+)\"\\s*>(.*?)</string>", options: [.dotMatchesLineSeparators])
    private func loadStrings() {
        strings = [:]
        let fm = FileManager.default
        for dir in langDirs {
            for f in ((try? fm.contentsOfDirectory(atPath: dir)) ?? []).sorted() where f.lowercased().hasSuffix(".xml") {
                guard let d = fm.contents(atPath: dir + "/" + f), let text = TextIO.decode(d) else { continue }
                let ns = text as NSString
                for m in FMSServer.stringRE.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
                    strings[ns.substring(with: m.range(at: 1))] = FMSServer.unescapeXML(ns.substring(with: m.range(at: 2)))
                }
            }
        }
    }
    static func unescapeXML(_ s: String) -> String {
        s.replacingOccurrences(of: "&lt;", with: "<").replacingOccurrences(of: "&gt;", with: ">")
         .replacingOccurrences(of: "&quot;", with: "\"").replacingOccurrences(of: "&apos;", with: "'")
         .replacingOccurrences(of: "&amp;", with: "&")
    }

    /// "FEU-M / Kurzschluss in Gebäude", "KT // Krankentransport", "#POL-DEMO - Großdemo", "FEU 1 # Unklare Feuermeldung"
    static func splitEventText(_ raw: String) -> (keyword: String, message: String) {
        var t = raw.trimmingCharacters(in: .whitespaces)
        while t.hasPrefix("#") { t = String(t.dropFirst()).trimmingCharacters(in: .whitespaces) }
        for sep in [" // ", " / ", " # ", " - "] {
            if let r = t.range(of: sep) {
                let k = t[..<r.lowerBound].trimmingCharacters(in: .whitespaces), m = t[r.upperBound...].trimmingCharacters(in: .whitespaces)
                if !k.isEmpty, !m.isEmpty { return (k, m) }
            }
        }
        return (t, "")
    }

    // MARK: Start/Stop
    func start() {
        q.async { [self] in
            loadConfig()
            loadStrings()
            initTail()
            live = true
            let t = DispatchSource.makeTimerSource(queue: q)
            t.schedule(deadline: .now() + 0.5, repeating: 0.4)
            t.setEventHandler { [weak self] in self?.poll() }
            t.resume(); timer = t
            do {
                let p = NWParameters.tcp
                p.allowLocalEndpointReuse = true
                let l = try NWListener(using: p, on: NWEndpoint.Port(rawValue: port)!)
                l.stateUpdateHandler = { [weak self] s in
                    switch s {
                    case .ready: self?.onReady?(nil)
                    case .failed(let e): self?.onReady?("Server-Fehler: \(e)")
                    default: break
                    }
                }
                l.newConnectionHandler = { [weak self] c in self?.accept(c) }
                l.start(queue: q)
                listener = l
            } catch { onReady?("Port \(port): \(error.localizedDescription)") }
        }
    }
    func stop() {
        q.sync { listener?.cancel(); listener = nil; timer?.cancel(); timer = nil }
    }

    // MARK: Logdateien
    private func initTail() {
        // zurueck bis zur letzten "Status 6 begonnen"-Zeile, damit ein spaeter geoeffnetes Fenster den Stand kennt
        let lines = log.readAll()
        var startIdx: Int? = nil
        for (i, l) in lines.enumerated() where l.contains("STARTSCRIPT: Status 6 begonnen") { startIdx = i }
        if let s = startIdx { for l in lines[s...] { process(l) } }
        for l in lines { logIncident(l) }   // Einsaetze aus dem Log (nur mit Mod-Profil logIncidents); Reset-Zeile trennt Partien
        // einsaetze.txt gehoert immer zum laufenden (oder letzten) Spielprozess; RESET-Zeilen trennen Partien
        if incidentParser == nil { events = [:] }
        for l in evlog.readAll() { processEvent(l) }
    }
    /// Neuer Spielstart aus dem Launcher: nichts aus einer frueheren Partie/einem frueheren Programmstart darf stehen bleiben.
    /// Der Launcher hat einsaetze.txt vorher geleert; die Tails springen ans aktuelle Dateiende.
    func newGame() {
        q.async { [self] in
            events = [:]
            for k in vehicles.keys { vehicles[k]?.status = nil }
            partieSince = Date().timeIntervalSince1970
            _ = log.readAll(); _ = evlog.readAll()
            incidentParser?.clearState()
        }
    }
    private func poll() {
        let (lines, restarted) = log.poll()
        if restarted { for k in vehicles.keys { vehicles[k]?.status = nil } }   // Datei vom Spiel neu angelegt
        for l in lines { process(l); logIncident(l) }
        let (evs, evRestarted) = evlog.poll()
        if evRestarted { events = [:] }
        for l in evs { processEvent(l) }
        lageTick()
    }
    private func lageTick() {
        let now = Date().timeIntervalSince1970
        guard live, emitter != nil, now >= lageNext, let ga = gameActive else { return }
        lageNext = now + lageInterval
        let aktiv = ga()
        if !aktiv && !lageWasActive { return }
        lageWasActive = aktiv
        var counts: [String: Int] = [:]
        var known = 0
        for v in vehicles.values where !v.group.lowercased().hasPrefix("bettenbelegung") {
            if let s = v.status { counts[String(s), default: 0] += 1; known += 1 }
        }
        let evs = events.values.sorted { ($0.since, $0.id) < ($1.since, $1.id) }
        emit("lage", ["aktiv": aktiv, "offen": evs.count, "status": counts, "bekannt": known,
                      "einsaetze": evs.suffix(6).map { ["id": $0.id, "stichwort": $0.keyword, "kategorie": FMSEventKind.category(forKeyword: $0.keyword), "seit": Int($0.since)] },
                      "partie_seit": Int(partieSince), "zeit": Int(now)])
    }
    private func processEvent(_ line: String) {
        // Mods mit eigenem Einsatzsystem (Fuchsburg: FOXCallManager, Einsätze nur aus dem Log): die Basis-Einsätze des Spiels
        // aus einsaetze.txt gehören nicht ins FMS (der Entwickler 16.12.); außerdem überschnitten sich sonst die Nummern beider Quellen.
        if incidentParser != nil || !showIncidents { return }
        let f = line.split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
        guard f.count >= 2, let t = Double(f[0]) else { return }
        switch f[1] {
        case "RESET": events = [:]
        case "NEU" where f.count >= 7:
            guard let id = Int(f[2]) else { return }
            let raw = f[6...].joined(separator: "\t")
            let (k, m) = FMSServer.splitEventText(strings[raw] ?? raw)
            incidentNew(id: id, keyword: k, message: m, t: t)
            // Weltposition (x, y; z = Hoehe); 0/0/0 = Spiel hat keine Position geliefert
            if let x = Double(f[3]), let y = Double(f[4]), x.isFinite, y.isFinite, x != 0 || y != 0 { events[id]?.x = x; events[id]?.y = y }
        case "ENDE" where f.count >= 3:
            if let id = Int(f[2]) {
                incidentEnd(id: id, erfolg: f.count > 3 && f[3] == "1", punkte: f.count > 4 ? (Int(f[4]) ?? 0) : 0, t: t)
            }
        default: break
        }
    }
    private func incidentNew(id: Int, keyword k: String, message m: String, t: Double) {
        if events[id] == nil {
            emit("einsatz_neu", ["id": id, "stichwort": k, "meldung": m, "kategorie": FMSEventKind.category(forKeyword: k), "zeit": Int(t)])
        }
        events[id] = FMSEvent(id: id, keyword: k, message: m, since: t)
    }
    private func incidentEnd(id: Int, erfolg: Bool, punkte: Int, t: Double) {
        let ev = events[id]
        emit("einsatz_ende", ["id": id, "stichwort": ev?.keyword ?? "", "meldung": ev?.message ?? "",
                              "kategorie": FMSEventKind.category(forKeyword: ev?.keyword ?? ""),
                              "erfolg": erfolg, "punkte": punkte,
                              "dauer_s": ev.map { Int(max(0, t - $0.since)) } ?? 0, "zeit": Int(t)])
        events[id] = nil
    }
    /// Einsaetze aus dem Spiel-Log (Mod-Profil logIncidents); Zeit = Lesezeitpunkt (das Log hat keine Zeitstempel)
    private func logIncident(_ line: String) {
        guard showIncidents, let p = incidentParser else { return }
        let now = Date().timeIntervalSince1970
        for a in p.feed(line) {
            switch a {
            case .reset: events = [:]
            case .neu(let id, let key, let kw):
                let text = strings[key] ?? ""
                incidentNew(id: id, keyword: kw.isEmpty ? FMSServer.splitEventText(text).keyword : kw,
                            message: kw.isEmpty ? FMSServer.splitEventText(text).message : text, t: now)
            case .ende(let id): incidentEnd(id: id, erfolg: true, punkte: 0, t: now)
            }
        }
    }
    private static let lineRE = try! NSRegularExpression(pattern: "!([\\w 0-9]+) (.+) \\-\\-(\\d+)\\-\\-")
    private func process(_ line: String) {
        if line.contains("STARTSCRIPT: Status 6 begonnen") {
            for k in vehicles.keys { vehicles[k]?.status = nil }; events = [:]
            partieSince = Date().timeIntervalSince1970
            emit("partie", ["art": "start", "zeit": Int(Date().timeIntervalSince1970)]); return
        }
        guard configPath != nil else { return }   // ohne Mod-FMS keine Fahrzeugstatus
        let ns = line as NSString
        guard let m = FMSServer.lineRE.firstMatch(in: line, range: NSRange(location: 0, length: ns.length)) else { return }
        let name = ns.substring(with: m.range(at: 1)) + " " + ns.substring(with: m.range(at: 2))
        guard let st = Int(ns.substring(with: m.range(at: 3))) else { return }
        let now = Date().timeIntervalSince1970
        var key = name
        if vehicles[key] == nil {
            if let k = vehicles.keys.first(where: { $0.lowercased() == name.lowercased() }) { key = k }
            else {
                vehicles[key] = FMSVehicle(log: key, display: key, group: "Weitere", status: nil, since: 0)
                if !groups.contains("Weitere") { groups.append("Weitere") }
                order["Weitere", default: []].append(key)
            }
        }
        if vehicles[key]?.status != st {
            vehicles[key]?.since = now
            if let v = vehicles[key], !v.group.lowercased().hasPrefix("bettenbelegung") {
                // Status 5 = eigenes Ereignis "sprechwunsch" (statt "status")
                emit(st == 5 ? "sprechwunsch" : "status",
                     ["fahrzeug": v.display, "gruppe": v.group, "status": st, "status_text": FMSServer.statusNames[st] ?? "",
                      "vorher": v.status.map { $0 as Any } ?? NSNull(), "zeit": Int(now)])
            }
        }
        vehicles[key]?.status = st
        lastUpdate = now
    }

    // MARK: state.json
    private func stateJSON() -> Data {
        var counts: [String: Int] = [:]
        var gs: [[String: Any]] = []
        var known = 0, total = 0
        for g in groups {
            // Bettenbelegung: der Wert ist die Zahl freier Betten, kein FMS-Status (zaehlt nicht mit)
            let beds = g.lowercased().hasPrefix("bettenbelegung")
            var vs: [[String: Any]] = []
            for k in order[g] ?? [] {
                guard let v = vehicles[k] else { continue }
                if !beds { total += 1 }
                if let s = v.status, !beds { counts[String(s), default: 0] += 1; known += 1 }
                vs.append(["id": v.log, "name": v.display, "status": v.status.map { $0 as Any } ?? NSNull(), "since": v.since])
            }
            if !vs.isEmpty { gs.append(["name": g, "vehicles": vs, "beds": beds]) }
        }
        let evs: [[String: Any]] = events.values.sorted { ($0.since, $0.id) < ($1.since, $1.id) }
            .map { e in
                var o: [String: Any] = ["id": e.id, "keyword": e.keyword, "message": e.message, "since": e.since,
                                        "kategorie": FMSEventKind.category(forKeyword: e.keyword)]
                if let x = e.x, let y = e.y { o["x"] = Int(x.rounded()); o["y"] = Int(y.rounded()) }
                return o
            }
        let obj: [String: Any] = [
            "now": Date().timeIntervalSince1970, "lastUpdate": lastUpdate, "known": known,
            "total": total, "counts": counts, "groups": gs, "events": evs,
            "states": FMSServer.statusNames.reduce(into: [String: String]()) { $0[String($1.key)] = $1.value },
            "fms": configPath != nil,
            "logFound": log.seen || FileTail.fileID(log.path) != nil,
            "karte": map?.key ?? NSNull(),
            "einsaetze": showIncidents,
        ]
        return (try? JSONSerialization.data(withJSONObject: obj)) ?? Data("{}".utf8)
    }

    /// offene Einsaetze flach (REST fuer Home Assistant)
    private func einsaetzeJSON() -> Data {
        let list: [[String: Any]] = events.values.sorted { ($0.since, $0.id) < ($1.since, $1.id) }.map { e in
            var o: [String: Any] = ["id": e.id, "stichwort": e.keyword, "meldung": e.message, "kategorie": FMSEventKind.category(forKeyword: e.keyword), "seit": Int(e.since)]
            if let x = e.x, let y = e.y { o["x"] = Int(x.rounded()); o["y"] = Int(y.rounded()) }
            return o
        }
        return (try? JSONSerialization.data(withJSONObject: ["anzahl": list.count, "einsaetze": list])) ?? Data("{}".utf8)
    }

    // MARK: HTTP
    private func accept(_ c: NWConnection) {
        c.start(queue: q)
        receive(c, Data())
    }
    private func receive(_ c: NWConnection, _ acc: Data) {
        c.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] data, _, done, err in
            guard let self = self else { c.cancel(); return }
            var buf = acc; if let d = data { buf.append(d) }
            if let r = buf.range(of: Data("\r\n\r\n".utf8)), buf.count - r.upperBound >= FMSServer.contentLength(buf[..<r.lowerBound]) || buf.count > 32768 { self.respond(c, buf) }
            else if buf.range(of: Data("\r\n\r\n".utf8)) == nil && buf.count > 16384 { self.respond(c, buf) }
            else if done || err != nil { c.cancel() }
            else { self.receive(c, buf) }
        }
    }
    /// Content-Length aus dem Kopf (hoechstens 16 KB Koerper)
    static func contentLength(_ head: Data) -> Int {
        let t = String(data: head, encoding: .isoLatin1) ?? ""
        for l in t.components(separatedBy: "\r\n") where l.lowercased().hasPrefix("content-length:") {
            return min(16384, max(0, Int(l.dropFirst(15).trimmingCharacters(in: .whitespaces)) ?? 0))
        }
        return 0
    }
    private func token() -> String {
        SHA256.hash(data: Data(("em4fms:" + password).utf8)).map { String(format: "%02x", $0) }.joined()
    }
    private func send(_ c: NWConnection, _ code: Int, _ reason: String, _ type: String, _ body: Data, extra: [String] = [], head: Bool = false) {
        var h = "HTTP/1.1 \(code) \(reason)\r\nContent-Type: \(type)\r\nContent-Length: \(body.count)\r\nCache-Control: no-store\r\nConnection: close\r\n"
        for e in extra { h += e + "\r\n" }
        h += "\r\n"
        var out = Data(h.utf8); if !head { out.append(body) }
        c.send(content: out, contentContext: .finalMessage, isComplete: true, completion: .contentProcessed { _ in c.cancel() })
    }
    private func respond(_ c: NWConnection, _ req: Data) {
        let text = String(data: req, encoding: .isoLatin1) ?? ""
        let lines = text.components(separatedBy: "\r\n")
        let parts = (lines.first ?? "").split(separator: " ")
        guard parts.count >= 2 else { return send(c, 400, "Bad Request", "text/plain", Data("bad request".utf8)) }
        let method = String(parts[0]), target = String(parts[1])
        guard ["GET", "HEAD", "POST", "DELETE"].contains(method) else { return send(c, 405, "Method Not Allowed", "text/plain", Data("nur GET".utf8)) }
        var headers: [String: String] = [:]
        for l in lines.dropFirst() { if let i = l.firstIndex(of: ":") { headers[l[..<i].lowercased()] = l[l.index(after: i)...].trimmingCharacters(in: .whitespaces) } }
        let comps = URLComponents(string: "http://x" + target)
        let path = comps?.path ?? "/"
        var setCookie: [String] = []
        if !password.isEmpty {
            var ok = false
            if let k = comps?.queryItems?.first(where: { $0.name == "k" })?.value, k == password { ok = true; setCookie = ["Set-Cookie: fmsk=\(token()); Path=/; SameSite=Lax"] }
            if !ok, let a = headers["authorization"], a.lowercased().hasPrefix("basic "),
               let d = Data(base64Encoded: String(a.dropFirst(6))), let s = String(data: d, encoding: .utf8),
               let i = s.firstIndex(of: ":"), String(s[s.index(after: i)...]) == password { ok = true }
            if !ok, let ck = headers["cookie"], ck.split(separator: ";").contains(where: { $0.trimmingCharacters(in: .whitespaces) == "fmsk=" + token() }) { ok = true }
            if !ok {
                return send(c, 401, "Unauthorized", "text/plain; charset=utf-8", Data("Passwort erforderlich".utf8),
                            extra: ["WWW-Authenticate: Basic realm=\"EM4Mac FMS\", charset=\"UTF-8\""], head: method == "HEAD")
            }
        }
        let head = method == "HEAD"
        if method == "POST" || method == "DELETE" {
            // nur Marker; JSON-Pflicht => Fremdseiten im Browser brauchen einen CORS-Vorabcheck, den es hier nicht gibt
            guard path == "/api/marker" else { return send(c, 405, "Method Not Allowed", "text/plain", Data("nur GET".utf8)) }
            if method == "POST", !(headers["content-type"] ?? "").lowercased().hasPrefix("application/json") {
                return send(c, 415, "Unsupported Media Type", "text/plain; charset=utf-8", Data("JSON erwartet".utf8))
            }
            var body = Data()
            if let r = req.range(of: Data("\r\n\r\n".utf8)) { body = Data(req[r.upperBound...]) }
            return markerChange(c, map: pickMap(comps), method: method, id: comps?.queryItems?.first(where: { $0.name == "id" })?.value, body: body, setCookie: setCookie)
        }
        switch path {
        case "/api/karte":
            guard let m = pickMap(comps) else { return send(c, 404, "Not Found", "application/json; charset=utf-8", Data("{\"karte\":null}".utf8), head: head) }
            var o = m.infoJSON; o["marker"] = markers?.list(m.key) ?? []; o["symbole"] = FMSMarkerStore.symbols
            o["karten"] = maps.map { ["karte": $0.key, "name": $0.label] }
            send(c, 200, "OK", "application/json; charset=utf-8", (try? JSONSerialization.data(withJSONObject: o)) ?? Data("{}".utf8), extra: setCookie, head: head)
        case "/karte.png":
            let m = pickMap(comps)
            if let m = m, mapPNG[m.key] == nil { mapPNG[m.key] = m.png(cacheDir: mapCacheDir, ffmpeg: ffmpeg) }
            guard let png = m.flatMap({ mapPNG[$0.key] }) else { return send(c, 404, "Not Found", "text/plain; charset=utf-8", Data("kein Kartenbild (ffmpeg fehlt?)".utf8), head: head) }
            send(c, 200, "OK", "image/png", png, extra: setCookie, head: head)
        case "/api/marker":
            guard let m = pickMap(comps), let st = markers else { return send(c, 404, "Not Found", "text/plain; charset=utf-8", Data("keine Karte".utf8), head: head) }
            send(c, 200, "OK", "application/json; charset=utf-8", (try? JSONSerialization.data(withJSONObject: ["karte": m.key, "marker": st.list(m.key)])) ?? Data("{}".utf8), extra: setCookie, head: head)
        case "/", "/index.html": send(c, 200, "OK", "text/html; charset=utf-8", Data(FMSPage.html.utf8), extra: setCookie, head: head)
        case "/api/einsaetze": send(c, 200, "OK", "application/json; charset=utf-8", einsaetzeJSON(), extra: setCookie, head: head)
        case "/state.json", "/api/state": send(c, 200, "OK", "application/json; charset=utf-8", stateJSON(), extra: setCookie, head: head)
        default: send(c, 404, "Not Found", "text/plain; charset=utf-8", Data("nicht gefunden".utf8), head: head)
        }
    }

    private func markerChange(_ c: NWConnection, map: FMSMapSource?, method: String, id: String?, body: Data, setCookie: [String]) {
        let j = "application/json; charset=utf-8"
        func err(_ code: Int, _ reason: String, _ t: String) {
            send(c, code, reason, j, (try? JSONSerialization.data(withJSONObject: ["fehler": t])) ?? Data())
        }
        guard let m = map, let st = markers else { return err(404, "Not Found", "keine Karte") }
        if method == "DELETE" {
            guard let id = id, !id.isEmpty else { return err(400, "Bad Request", "id fehlt") }
            return st.remove(m.key, id: id) ? send(c, 200, "OK", j, Data("{\"ok\":true}".utf8), extra: setCookie) : err(404, "Not Found", "Marker nicht gefunden")
        }
        switch st.add(m.key, body: body, half: m.half) {
        case .success(let mk): send(c, 201, "Created", j, (try? JSONSerialization.data(withJSONObject: mk)) ?? Data("{}".utf8), extra: setCookie)
        case .failure(let e): err(400, "Bad Request", e.text)
        }
    }

    // MARK: Adressen
    static func lanAddresses() -> [String] {
        var res: [String] = []
        var ifa: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifa) == 0, let first = ifa else { return [] }
        defer { freeifaddrs(ifa) }
        var p: UnsafeMutablePointer<ifaddrs>? = first
        while let cur = p {
            let i = cur.pointee
            if let sa = i.ifa_addr, sa.pointee.sa_family == UInt8(AF_INET), (i.ifa_flags & UInt32(IFF_UP)) != 0, (i.ifa_flags & UInt32(IFF_LOOPBACK)) == 0 {
                var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
                if getnameinfo(sa, socklen_t(sa.pointee.sa_len), &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST) == 0 {
                    let ip = String(cString: host)
                    if !ip.hasPrefix("169.254.") { res.append(ip) }
                }
            }
            p = i.ifa_next
        }
        return res
    }
}

enum FMSPage {
    static let html = #"""
<!doctype html><html lang="de"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1">
<title>EM4Mac FMS – Einsatzübersicht</title>
<style>
:root{--bg:#0d1117;--card:#161b22;--line:#263040;--txt:#e6edf3;--dim:#8b98a8;--blue:#2f81f7;--orange:#f0883e;
  --f:20px;--fs:15px;--rh:56px;--hh:34px;--b:40px;--gp:12px;--cg:14px;--cw:360px}
*{box-sizing:border-box}
html,body{height:100%;margin:0;overflow:hidden}
body{display:flex;flex-direction:column;background:radial-gradient(1200px 500px at 20% -10%,#14233f 0,#0d1117 60%) #0d1117;color:var(--txt);
  font-family:-apple-system,BlinkMacSystemFont,"Helvetica Neue",sans-serif;line-height:1.25}
/* Kopfzeile + Legende: Groesse nur von der Fensterbreite abhaengig, nie unter 13-14 px */
header{flex:none;display:flex;align-items:center;gap:1.2em;padding:.5em 16px;font-size:clamp(14px,1.05vw,26px);border-bottom:3px solid var(--orange);background:#0a1426;min-width:0}
h1{margin:0;font-size:1.3em;letter-spacing:.5px;white-space:nowrap;overflow:hidden;text-overflow:ellipsis;min-width:0;flex:0 1 auto}h1 b{color:var(--orange)}
#foot{margin-left:auto;color:var(--dim);font-size:.9em;white-space:nowrap;overflow:hidden;text-overflow:ellipsis;min-width:0}
#conn{flex:none;font-size:.9em;color:var(--dim);display:flex;align-items:center;gap:.5em}
#dot{width:.7em;height:.7em;border-radius:50%;background:#6e7681}.on #dot{background:#3fb950;box-shadow:0 0 8px #3fb950}
#legend{flex:none;display:grid;grid-template-columns:repeat(9,1fr);gap:.45em;padding:.55em 16px;font-size:clamp(13px,.82vw,20px)}
.lg{display:flex;align-items:center;gap:.5em;min-width:0;background:var(--card);border:1px solid var(--line);border-left:.35em solid var(--sc);border-radius:.45em;padding:.3em .6em .3em .4em}
.lg i{font-style:normal;flex:none;display:inline-flex;align-items:center;justify-content:center;width:1.9em;height:1.9em;border-radius:50%;background:var(--sc);color:#0d1117;font-weight:800;font-size:1.1em}
.lg span{flex:1;min-width:0;color:#c9d4e0;line-height:1.15}
.lg em{font-style:normal;font-weight:700;font-size:1.45em;font-variant-numeric:tabular-nums}
.lg.z em{color:#5b6675}
@media(max-width:1650px){#legend{grid-template-columns:repeat(5,1fr)}}@media(max-width:860px){#legend{grid-template-columns:repeat(3,1fr)}}
/* Fahrzeuge: Spalten werden per JS berechnet (Schriftgroesse --f, Zeilenhoehe --rh, Spaltenbreite --cw) */
main{flex:1;min-height:0;display:flex;justify-content:center;align-items:flex-start;gap:var(--cg);padding:2px 16px 12px;overflow:hidden}
main.scroll{overflow-y:auto}
.col{flex:none;width:var(--cw);display:flex;flex-direction:column;gap:var(--gp)}
section{flex:none;background:var(--card);border:1px solid var(--line);border-radius:calc(var(--f)*.4);overflow:hidden}
section h2{margin:0;height:var(--hh);display:flex;align-items:center;gap:.6em;padding:0 calc(var(--f)*.55);font-size:max(14px,calc(var(--f)*.78));background:#1b2330;border-bottom:1px solid var(--line);color:#b8c4d4;letter-spacing:.06em;text-transform:uppercase;white-space:nowrap}
section h2 span{overflow:hidden;text-overflow:ellipsis;min-width:0}
section h2 small{margin-left:auto;color:var(--dim);font-size:.9em;letter-spacing:0;text-transform:none;font-weight:500}
section.cont h2{color:var(--dim)}
.v{height:var(--rh);display:flex;align-items:center;gap:calc(var(--f)*.55);padding:0 calc(var(--f)*.5) 0 calc(var(--f)*.35);border-left:calc(var(--f)*.25) solid var(--sc);border-top:1px solid #1e2633;background:linear-gradient(90deg,color-mix(in srgb,var(--sc) 13%,transparent),transparent 70%)}
section h2+.v{border-top:0}
.v i{font-style:normal;flex:none;display:inline-flex;align-items:center;justify-content:center;width:var(--b);height:var(--b);border-radius:50%;background:var(--sc);color:#0d1117;font-weight:800;font-size:calc(var(--b)*.62);font-variant-numeric:tabular-nums}
.v .n{flex:1;min-width:0}
.v .n b{display:block;font-size:var(--f);font-weight:600;white-space:nowrap;overflow:hidden;text-overflow:ellipsis;line-height:1.2}
.v .n small{display:block;font-size:var(--fs);color:#b3bfcd;white-space:nowrap;overflow:hidden;text-overflow:ellipsis;line-height:1.25}
.v time{flex:none;font-size:var(--fs);color:var(--dim);font-variant-numeric:tabular-nums}
.v.s5{background:linear-gradient(90deg,color-mix(in srgb,var(--sc) 30%,transparent),transparent 85%)}
.v.s5 i{animation:bl 1s infinite}@keyframes bl{50%{opacity:.35}}
.v.s6 i,.v.s0 i{color:#fff}
.v.bed.full{background:linear-gradient(90deg,color-mix(in srgb,var(--sc) 30%,transparent),transparent 85%)}
.v.bed.full i{animation:bl 1s infinite}
.v.s0{background:none}.v.s0 .n{opacity:.6}
body.nofms #legend,body.nofms #empty{display:none!important}
#empty{padding:40px 24px;color:var(--dim);text-align:center;display:none;font-size:clamp(15px,1.2vw,28px)}
/* Offene Einsaetze: Leiste unter der Kopfzeile, hoechstens zwei Zeilen, aelteste zuerst */
#events{flex:none;display:flex;flex-wrap:wrap;gap:.45em;padding:.55em 16px 0;font-size:clamp(13px,.95vw,22px);max-height:calc(2*2.5em + .45em + .55em);overflow:hidden}
#events .none{color:var(--dim);padding:.35em 0}
.ev{display:flex;align-items:center;gap:.6em;min-width:0;max-width:100%;background:#2a1517;border:1px solid #5c2a2e;border-left:.35em solid var(--red);border-radius:.45em;padding:0 .7em 0 .55em;height:2.5em}
.ev b{color:#ffd7d4;white-space:nowrap;font-weight:700;letter-spacing:.02em}
.ev span{color:#c9b4b3;white-space:nowrap;overflow:hidden;text-overflow:ellipsis;min-width:0}
.ev time{color:var(--dim);font-variant-numeric:tabular-nums;white-space:nowrap}
.ev.new{animation:evnew 1s 5}@keyframes evnew{50%{background:#5c1d22}}
/* Alarm bei neuem Einsatz: Seite rot, Melder mit zweizeiliger Anzeige, nach 5 s weg */
:root{--red:#f85149}
#alarm{position:fixed;inset:0;z-index:10;display:none;align-items:center;justify-content:center;background:rgba(190,20,30,.55);animation:alr .5s infinite alternate}
#alarm.on{display:flex}@keyframes alr{to{background:rgba(190,20,30,.3)}}
/* Melder im Querformat: rote Schale, schwarzes genarbtes Gehaeuse, Sichtfenster mit LCD, vier Tasten */
.pager{--u:min(560px,92vw);width:var(--u);aspect-ratio:1.5;position:relative;border-radius:calc(var(--u)*.075);background:#d42a26;
  box-shadow:0 22px 60px rgba(0,0,0,.65);padding:calc(var(--u)*.012) calc(var(--u)*.014) calc(var(--u)*.006)}
.shell{height:100%;border-radius:calc(var(--u)*.07);display:flex;flex-direction:column;
  background:radial-gradient(120% 90% at 30% 10%,#3b3d40,#1c1d1f 60%,#121314);box-shadow:inset 0 2px 1px rgba(255,255,255,.12),inset 0 -3px 6px rgba(0,0,0,.6);
  padding:calc(var(--u)*.085) calc(var(--u)*.07) calc(var(--u)*.06)}
.win{position:relative;border-radius:calc(var(--u)*.06)/calc(var(--u)*.08);background:linear-gradient(#0d0e10,#1a1b1e);
  box-shadow:inset 0 0 0 2px #050506,0 1px 0 rgba(255,255,255,.08);padding:calc(var(--u)*.07) calc(var(--u)*.07) calc(var(--u)*.055)}
.win .brand{position:absolute;top:calc(var(--u)*.018);right:calc(var(--u)*.07);color:#e3a51c;font-weight:800;font-size:calc(var(--u)*.036);letter-spacing:.04em}
.lcd{position:relative;height:calc(var(--u)*.22);border-radius:calc(var(--u)*.012);background:linear-gradient(#cfdde6,#a7bcc8);
  box-shadow:inset 0 2px 8px rgba(0,0,0,.35);color:#1f2a72;font-family:-apple-system,"Helvetica Neue",Arial,sans-serif;
  display:flex;flex-direction:column;justify-content:center;padding:0 calc(var(--u)*.06) 0 calc(var(--u)*.05)}
.lcd:before{content:"";position:absolute;left:calc(var(--u)*.014);top:calc(var(--u)*.03);width:calc(var(--u)*.012);height:calc(var(--u)*.012);border:1.5px solid #1f2a72;border-radius:50%;opacity:.7}
.lcd:after{content:"";position:absolute;right:calc(var(--u)*.016);bottom:calc(var(--u)*.022);width:calc(var(--u)*.022);height:calc(var(--u)*.026);
  background:linear-gradient(90deg,#1f2a72 0 35%,transparent 35% 55%,#1f2a72 55%);clip-path:polygon(0 30%,40% 30%,100% 0,100% 100%,40% 70%,0 70%);animation:bl .5s infinite}
.lcd div{white-space:nowrap;overflow:hidden;text-overflow:ellipsis;text-align:center;font-weight:800;font-size:calc(var(--u)*.058);line-height:1.15}
.lcd div+div{font-weight:600;font-size:calc(var(--u)*.036);white-space:normal;display:-webkit-box;-webkit-box-orient:vertical;-webkit-line-clamp:2}
.keys{flex:1;display:flex;align-items:center;gap:calc(var(--u)*.022);padding-top:calc(var(--u)*.04)}
.keys i{flex:none;display:flex;align-items:center;justify-content:center;height:calc(var(--u)*.08);border-radius:calc(var(--u)*.016);
  background:linear-gradient(#2c2e31,#1b1c1e);box-shadow:0 0 0 2px #0a0a0b,inset 0 1px 0 rgba(255,255,255,.12),0 3px 4px rgba(0,0,0,.5);color:#f2f2f2;font-style:normal;font-size:calc(var(--u)*.035)}
.keys i:nth-child(1),.keys i:nth-child(2){width:calc(var(--u)*.16)}
.keys i:nth-child(3){width:calc(var(--u)*.21);border-radius:calc(var(--u)*.04)}
.keys i:nth-child(4){width:calc(var(--u)*.23);height:calc(var(--u)*.11);margin-left:auto;border-radius:calc(var(--u)*.03) calc(var(--u)*.03) calc(var(--u)*.03) calc(var(--u)*.06)}
.keys b{display:block;width:calc(var(--u)*.03);height:calc(var(--u)*.03);border-radius:50%;background:#d6352b}
.keys i:nth-child(3) b{animation:bl .4s infinite}
.keys s{display:block;width:calc(var(--u)*.075);height:calc(var(--u)*.02);border-radius:4px;background:#5ee07a}
/* Karte (Reiter): Minimap + Einsatzpunkte + eigene Marker */
#tab{flex:none;display:none;font:inherit;font-size:.9em;color:var(--txt);background:var(--card);border:1px solid var(--line);border-radius:.45em;padding:.25em .8em;cursor:pointer}
#tab.has{display:block}#tab:hover{border-color:var(--orange)}
#mapview{flex:1;min-height:0;display:none;gap:16px;padding:10px 16px 12px;font-size:clamp(13px,.95vw,20px)}
body.map #legend,body.map #main,body.map #empty{display:none!important}body.map #mapview{display:flex}
#mapbox{position:relative;flex:none;aspect-ratio:1;height:100%;max-width:70%;max-height:600px;background:#0a0f16;border:1px solid var(--line);border-radius:6px;overflow:hidden;cursor:crosshair}
#mapbox img{position:absolute;inset:0;width:100%;height:100%;image-rendering:auto;user-select:none;-webkit-user-drag:none}
.pt,.mk{position:absolute;transform:translate(-50%,-50%);z-index:2}
.pt{width:1.1em;height:1.1em;border-radius:50%;background:var(--kc,#f85149);border:2px solid #fff;box-shadow:0 0 0 3px rgba(0,0,0,.45),0 0 14px var(--kc,#f85149);animation:bl 1.2s infinite;pointer-events:none}
.mk{min-width:1.7em;height:1.7em;padding:0 .2em;border-radius:.4em;background:rgba(13,17,23,.85);border:1px solid #f0c040;display:flex;align-items:center;justify-content:center;font-size:1em;cursor:pointer;z-index:3}
.mk:hover,.mk.sel{background:#3a2f0a}
#mapside{flex:1;min-width:0;display:flex;flex-direction:column;gap:10px;overflow-y:auto}
#mapside select{align-self:flex-start;font:inherit;padding:.35em .6em;background:var(--card);color:inherit;border:1px solid var(--line);border-radius:.4em}
#mapside h3{margin:.3em 0 .1em;font-size:.85em;color:#b8c4d4;letter-spacing:.06em;text-transform:uppercase}
#mapside .row{display:flex;align-items:center;gap:.6em;background:var(--card);border:1px solid var(--line);border-radius:.4em;padding:.35em .6em;min-width:0}
#mapside .row span{flex:1;min-width:0;white-space:nowrap;overflow:hidden;text-overflow:ellipsis}
#mapside .row small{color:var(--dim)}
#mapside .hint{color:var(--dim);font-size:.9em}
#mapside button,#pop button{font:inherit;font-size:.9em;color:var(--txt);background:#21262d;border:1px solid var(--line);border-radius:.35em;padding:.15em .6em;cursor:pointer}
#pop{position:absolute;z-index:5;display:none;background:#161b22;border:1px solid var(--orange);border-radius:.5em;padding:.6em;gap:.4em;flex-direction:column;width:15em;box-shadow:0 8px 24px rgba(0,0,0,.6);cursor:default}
#pop.on{display:flex}#pop select,#pop input{font:inherit;font-size:.9em;color:var(--txt);background:#0d1117;border:1px solid var(--line);border-radius:.35em;padding:.2em .4em}
#pop .b{display:flex;gap:.4em;justify-content:flex-end}#pop .e{color:var(--red);font-size:.85em}
</style></head><body>
<header><h1>EMERGENCY <b>X</b> &nbsp;Einsatzübersicht</h1><button id="tab" title="Zwischen Fahrzeugstatus und Karte wechseln">Karte</button><div id="foot"></div><div id="conn"><span id="dot"></span><span id="ct">verbinde…</span></div></header>
<div id="events"></div>
<div id="legend"></div>
<div id="alarm"><div class="pager"><div class="shell"><div class="win"><span class="brand">EMERGENCY X</span><div class="lcd"><div id="pk"></div><div id="pm"></div></div></div>
<div class="keys"><i>&#9664;</i><i>&#9654;</i><i><b></b></i><i><s></s></i></div></div></div></div>
<div id="empty">Noch keine Fahrzeugmeldungen. Sobald im Spiel eine Karte gestartet wird, erscheinen die Fahrzeuge hier.</div>
<main id="main"></main>
<div id="mapview"><div id="mapbox"><img id="mapimg" alt=""><div id="pop"></div></div><div id="mapside"></div></div>
<script>
const C={1:"#4ade80",2:"#15a34a",3:"#facc15",4:"#fb923c",5:"#f87171",6:"#6e7681",7:"#c084fc",8:"#60a5fa",9:"#22d3ee"};
let names={},last=null;
function el(t,c,x){const e=document.createElement(t);if(c)e.className=c;if(x!==undefined)e.textContent=x;return e}
function bedColor(b){return b<=0?"#f87171":b<=2?"#fb923c":b<=4?"#facc15":"#4ade80"}
function ago(s){if(!s)return"";const d=Math.max(0,Math.round(Date.now()/1000-s));return d<60?d+" s":d<3600?Math.floor(d/60)+" min":Math.floor(d/3600)+" h"}

// ---- Responsives Layout: Fahrzeuggruppen in Spalten, Groesse passend zu Fenster und Fahrzeuganzahl ----
// Schrift nie unter FMIN (Fahrzeugname) bzw. FSMIN (Nebentext). Reicht der Platz nicht: erst kompaktere
// Zeilen (ohne Statustext), dann mehr Spalten/kleinere Schrift bis FMIN, erst zuletzt senkrecht scrollen.
const FMIN=14,FSMIN=13,FULLMIN=17,FONT='-apple-system,BlinkMacSystemFont,"Helvetica Neue",sans-serif';
const cv=document.createElement("canvas").getContext("2d");
function tw(s,px,w){cv.font=w+" "+px+"px "+FONT;return cv.measureText(s).width}
function dims(f,full,lv){
  const fs=Math.max(FSMIN,Math.round(f*.74));
  const rh=Math.ceil(full?f*1.2+fs*1.25+f*.55:f*1.2+f*.6)+1;   // +1 Trennlinie
  const b=Math.round(Math.min(rh-6,full?f*2.1:f*1.55));
  const hh=Math.ceil(Math.max(14,f*.78)*1.25+f*.55);
  return{f,fs,rh,b,hh,full,lv:lv||0,gp:Math.round(f*.5),cg:Math.round(f*.7)};
}
// Spaltenaufteilung: Gruppen der Reihe nach, Spalte fuer Spalte; split=true erlaubt Fortsetzung in der naechsten Spalte
function pack(ns,k,H,d,split){
  const cols=[[]];let used=0;
  for(let g=0;g<ns.length;g++){let i=0;const n=ns[g];
    while(i<n){
      const gap=used?d.gp:0,fit=Math.floor((H-used-gap-d.hh-2)/d.rh),rest=n-i;
      if(fit>=rest){cols[cols.length-1].push({g,a:i,z:n});used+=gap+d.hh+2+rest*d.rh;i=n;continue}
      let take=split?fit:0;
      if(split&&rest-take===1&&take>=3)take--;         // keine einzelne Restzeile
      if(take>=Math.min(2,rest)||(take>=1&&!used)){cols[cols.length-1].push({g,a:i,z:i+take});i+=take}
      else if(!used)return null;                        // passt nicht mal in eine leere Spalte
      if(cols.length>=k)return null;
      cols.push([]);used=0;
    }
  }
  return cols;
}
function plan(groups,W,H){
  const ns=groups.map(g=>g.vehicles.length);
  let w100=0;for(const g of groups)for(const v of g.vehicles)w100=Math.max(w100,tw(v.name,100,"600"));
  const s100=Math.max(tw("Bedingt einsatzbereit",100,"400"),tw("noch keine Meldung",100,"400"));
  const t100=tw("59 min",100,"400");
  const fmax=Math.max(FMIN,Math.min(34,H/24,W/52));
  function colMin(d){
    // lv 0: Name bis 15 Zeichenbreiten; lv 1: Name frueher gekuerzt (…); lv 2: zusaetzlich ohne Zeitangabe
    const name=Math.min(Math.max(w100*d.f/100,d.f*7),d.f*(d.lv?9.5:15));
    const txt=d.full?Math.max(name,s100*d.fs/100):name;
    return Math.ceil(d.f*.25+d.f*.85+d.b+d.f*.55+txt+(d.lv>1?0:d.f*.55+t100*d.fs/100)+4);
  }
  function attempt(f,full,split,lv){
    const d=dims(f,full,lv),cm=colMin(d),k=Math.max(1,Math.floor((W+d.cg)/(cm+d.cg)));
    const cols=pack(ns,k,H,d,split);return cols?{d,cm,k,split,cols}:null;
  }
  function best(full,split,lv){
    for(let f=fmax;f>=(full?FULLMIN:FMIN);f-=.5){const a=attempt(f,full,split,lv);if(a)return a}
    return null;
  }
  let r=null;
  for(const[full,lv]of[[true,0],[false,0],[false,1],[false,2]]){
    const a=lv?null:best(full,false,lv),b=best(full,true,lv);
    r=a&&(!b||a.d.f>=b.d.f*.94)?a:b;                     // ganze Gruppen bevorzugen
    if(r)break;
  }
  let scroll=false;
  if(r){ // Spalten ausbalancieren: kleinste Spaltenhoehe, bei der alles noch passt
    let lo=r.d.hh+r.d.rh,hi=H;
    while(hi-lo>4){const m=(lo+hi)/2;const c=pack(ns,r.k,m,r.d,r.split);if(c&&c.length<=r.k)hi=m;else lo=m}
    r.cols=pack(ns,r.k,hi,r.d,r.split)||r.cols;
  }else{ // letzter Ausweg: kleinste Schrift, maximale Spaltenzahl, senkrecht scrollen
    const d=dims(FMIN,false,2),cm=colMin(d),k=Math.max(1,Math.floor((W+d.cg)/(cm+d.cg)));
    let Hc=H;while(!pack(ns,k,Hc,d,true))Hc*=1.15;
    r={d,cm,k,split:true,cols:pack(ns,k,Hc,d,true)};scroll=true;
  }
  const m=r.cols.length,cap=Math.max(r.cm,r.d.f*26);
  r.cw=Math.floor(Math.min(cap,(W-(m-1)*r.d.cg)/m));r.scroll=scroll;
  return r;
}
function layout(){
  const j=last;if(!j)return;
  const m=document.getElementById("main"),cs=getComputedStyle(m);
  const W=m.clientWidth-parseFloat(cs.paddingLeft)-parseFloat(cs.paddingRight);
  const H=m.clientHeight-parseFloat(cs.paddingTop)-parseFloat(cs.paddingBottom);
  if(W<=0||H<=0)return;   // ausgeblendet (Reiter Karte): sonst findet plan() nie eine Aufteilung
  const p=plan(j.groups,W,H),d=p.d;
  for(const[k,v]of[["--f",d.f],["--fs",d.fs],["--rh",d.rh],["--hh",d.hh],["--b",d.b],["--gp",d.gp],["--cg",d.cg],["--cw",p.cw]])m.style.setProperty(k,v+"px");
  m.classList.toggle("scroll",p.scroll);
  const out=[];
  for(const col of p.cols){const c=el("div","col");
    for(const pc of col){const g=j.groups[pc.g];const s=el("section",pc.a?"cont":"");
      const h=el("h2");h.append(el("span","",g.name+(pc.a?" (Forts.)":"")));
      if(g.beds){const free=g.vehicles.reduce((a,v)=>a+(v.status||0),0);h.append(el("small","",pc.a?"":free+" frei"))}
      else{const ok=g.vehicles.filter(v=>v.status).length;h.append(el("small","",pc.a?"":ok+"/"+g.vehicles.length))}
      s.append(h);
      for(const v of g.vehicles.slice(pc.a,pc.z)){
        if(g.beds){   // Wert = freie Betten: je weniger, desto kritischer
          const has=v.status!=null,b=v.status||0;
          const r=el("div","v bed"+(has?(b===0?" full":""):" s0"));r.style.setProperty("--sc",has?bedColor(b):"#3b4452");
          const st=has?(b===1?"1 freies Bett":b+" freie Betten"):"noch keine Meldung";
          r.title=v.name+" – "+st;
          const n=el("div","n");n.append(el("b","",v.name));if(d.full)n.append(el("small","",st));
          r.append(el("i","",has?b:"–"),n);if(d.lv<2)r.append(el("time","",""));s.append(r);continue}
        const r=el("div","v "+(v.status?"s"+v.status:"s0"));r.style.setProperty("--sc",C[v.status]||"#3b4452");
        const st=v.status?(names[v.status]||""):"noch keine Meldung";
        // Status 2 (einsatzbereit auf Wache) ist der Normalfall: keine Zeit dazu
        const t=v.status&&v.status!==2;
        r.title=v.name+" – "+(v.status?v.status+" "+st+(t?" · seit "+ago(v.since):""):st);
        const n=el("div","n");n.append(el("b","",v.name));if(d.full)n.append(el("small","",st));
        r.append(el("i","",v.status||"–"),n);if(d.lv<2)r.append(el("time","",t?ago(v.since):""));s.append(r)}
      c.append(s)}
    out.push(c)}
  m.replaceChildren(...out);
}
let rq=0;function relayout(){cancelAnimationFrame(rq);rq=requestAnimationFrame(layout)}
addEventListener("resize",relayout);addEventListener("orientationchange",relayout);
if(window.ResizeObserver)new ResizeObserver(relayout).observe(document.getElementById("main"));
// ---- Offene Einsaetze + Alarm ----
let skew=0,seenEv=null,alarmQ=[],alarmT=0;
function dur(s){const d=Math.max(0,Math.floor(Date.now()/1000+skew-s)),m=Math.floor(d/60);
  return m<60?m+":"+String(d%60).padStart(2,"0"):Math.floor(m/60)+" h "+String(m%60).padStart(2,"0")+" min"}
function renderEvents(){
  const box=document.getElementById("events"),evs=(last&&last.events)||[];
  if(!evs.length){box.replaceChildren(el("div","none",(last&&last.einsaetze===false)?"Einsätze werden für diese Mod im FMS noch nicht angezeigt (nur Fahrzeugstatus).":"Keine offenen Einsätze"));return}
  box.replaceChildren(...evs.map(e=>{const d=el("div","ev"+(Date.now()/1000+skew-e.since<5?" new":""));
    d.title=e.keyword+(e.message?" – "+e.message:"");d.append(el("b","",e.keyword));
    if(e.message)d.append(el("span","",e.message));d.append(el("time","",dur(e.since)));return d}));
}
function nextAlarm(){
  const a=document.getElementById("alarm"),e=alarmQ.shift();
  if(!e){a.classList.remove("on");alarmT=0;return}
  document.getElementById("pk").textContent=e.keyword;document.getElementById("pm").textContent=e.message||"";
  a.classList.add("on");alarmT=setTimeout(nextAlarm,5000);
}
function checkAlarm(j){
  const ids=new Set((j.events||[]).map(e=>e.id));
  // beim ersten Laden kein Alarm fuer laengst laufende Einsaetze
  if(seenEv)for(const e of j.events||[])if(!seenEv.has(e.id))alarmQ.push(e);
  seenEv=ids;
  if(alarmQ.length&&!alarmT)nextAlarm();
}
document.getElementById("alarm").addEventListener("click",()=>{clearTimeout(alarmT);nextAlarm()});
setInterval(renderEvents,1000);
function render(j){
  skew=j.now-Date.now()/1000;
  names=j.states;last=j;
  checkAlarm(j);renderEvents();if(!document.getElementById("pop").classList.contains("on"))renderMap();
  const lg=document.getElementById("legend");lg.replaceChildren();
  for(let s=1;s<=9;s++){const n=j.counts[s]||0,d=el("div","lg"+(n?"":" z"));d.style.setProperty("--sc",C[s]);d.append(el("i","",s),el("span","",names[s]||""),el("em","",n));lg.append(d)}
  document.body.classList.toggle("nofms",j.fms===false);
  document.getElementById("empty").style.display=j.total?"none":"block";
  if(j.fms===false){document.getElementById("foot").textContent=(j.events||[]).length+" offene Einsätze";layout();return}
  document.getElementById("foot").textContent=j.known+" von "+j.total+" Fahrzeugen gemeldet"+(j.lastUpdate?" · letzte Meldung vor "+ago(j.lastUpdate):"")+(j.logFound?"":" · Logdatei des Spiels noch nicht gefunden");
  layout();
}
async function tick(){
  try{const r=await fetch("state.json"+location.search,{cache:"no-store"});if(!r.ok)throw 0;render(await r.json());
    document.body.classList.add("on");document.getElementById("ct").textContent="live"}
  catch(e){document.body.classList.remove("on");document.getElementById("ct").textContent="Verbindung verloren"}
}
tick();setInterval(tick,1500);
// ---- Karte: Minimap des Spiels, offene Einsaetze als Punkte, eigene Marker (bleiben ueber Partien, je Karte) ----
const SYM={tuer:["🚪","Tür öffnen nötig"],radioaktiv:["☢️","Radioaktiv"],gefahrgut:["⚠️","Gefahrgut"],zufahrt:["🚧","Zufahrt eng"],hydrant:["💧","Hydrant"],text:["✎","Freitext"]};
const KC={feuer:"#f85149",rettung:"#f0f6fc",polizei:"#2f81f7",technik:"#facc15",gefahrgut:"#fb923c",sonst:"#c084fc"};
let mapInfo=null,markers=[],selMk=null;
const api=p=>p+location.search;
let mapSel=null;try{mapSel=localStorage.getItem("fmsKarteWahl")}catch(e){}
const mapApi=(p,extra)=>{const q=new URLSearchParams(location.search);if(mapSel)q.set("karte",mapSel);if(extra)for(const k in extra)q.set(k,extra[k]);const s=q.toString();return p+(s?"?"+s:"")};
function w2p(x,y){const w=mapInfo.welt;return[(x-w.xmin)/(w.xmax-w.xmin)*100,(w.ymax-y)/(w.ymax-w.ymin)*100]}
function p2w(px,py){const w=mapInfo.welt;return[w.xmin+px*(w.xmax-w.xmin),w.ymax-py*(w.ymax-w.ymin)]}
async function loadMap(){
  try{const r=await fetch(mapApi("api/karte"),{cache:"no-store"});if(!r.ok)throw 0;const j=await r.json();
    if(!mapInfo||mapInfo.karte!==j.karte)document.getElementById("mapimg").src=mapApi("karte.png",{karte:j.karte,v:"hq"});
    mapInfo=j;markers=j.marker||[];document.getElementById("tab").classList.add("has");renderMap()}
  catch(e){mapInfo=null;document.getElementById("tab").classList.remove("has");   // Mod ohne Karte (z. B. Fuchsburg): zurück zur Statusansicht
    if(document.body.classList.contains("map")){document.body.classList.remove("map");document.getElementById("tab").textContent="Karte";relayout()}}
}
function setMode(m){document.body.classList.toggle("map",m);document.getElementById("tab").textContent=m?"Status":"Karte";
  try{localStorage.setItem("fmsKarte",m?"1":"0")}catch(e){}if(m)loadMap();else relayout()}
document.getElementById("tab").addEventListener("click",()=>setMode(!document.body.classList.contains("map")));
function pin(cls,x,y){const d=el("div",cls),[l,t]=w2p(x,y);d.style.left=l+"%";d.style.top=t+"%";return d}
function renderMap(){
  if(!mapInfo||!document.body.classList.contains("map"))return;
  const box=document.getElementById("mapbox"),img=document.getElementById("mapimg"),pop=document.getElementById("pop");
  const evs=((last&&last.events)||[]),pos=evs.filter(e=>e.x!=null);
  const items=[img,pop];
  for(const e of pos){const d=pin("pt",e.x,e.y);d.style.setProperty("--kc",KC[e.kategorie]||KC.sonst);items.push(d)}
  for(const m of markers){const d=pin("mk"+(selMk===m.id?" sel":""),m.x,m.y);d.textContent=(SYM[m.symbol]||SYM.text)[0];
    d.title=(SYM[m.symbol]||SYM.text)[1]+(m.text?": "+m.text:"");d.dataset.id=m.id;items.push(d)}
  box.replaceChildren(...items);
  const side=document.getElementById("mapside");
  if(document.activeElement&&document.activeElement.id==="mapsel")return;   // Liste offen: Seitenleiste nicht neu aufbauen
  const out=[el("h3","",mapInfo.titel+" – Karte")];
  if((mapInfo.karten||[]).length>1){
    // dieselbe Auswahlliste weiterverwenden (bei jedem Neuaufbau neu erzeugt, klappte sie sofort wieder zu)
    let sel=document.getElementById("mapsel");const sig=mapInfo.karten.map(k=>k.karte).join("|");
    if(!sel||sel.dataset.sig!==sig){sel=el("select");sel.id="mapsel";sel.dataset.sig=sig;
      for(const k of mapInfo.karten){const o=el("option","",k.name);o.value=k.karte;sel.append(o)}
      sel.onchange=()=>{mapSel=sel.value;sel.blur();try{localStorage.setItem("fmsKarteWahl",mapSel)}catch(e){}closePop();loadMap()}}
    if(document.activeElement!==sel)sel.value=mapInfo.karte;out.push(sel)}
  else out.push(el("div","hint",mapInfo.name||""));
  out.push(el("div","hint","Klick auf die Karte setzt einen Marker. Klick auf einen Marker zeigt ihn an bzw. löscht ihn."));
  out.push(el("h3","","Offene Einsätze ("+evs.length+")"));
  if(!evs.length)out.push(el("div","hint","keine"));
  for(const e of evs){const r=el("div","row");r.append(el("b","",e.keyword),el("span","",e.message||""),el("small","",e.x!=null?dur(e.since):"ohne Ort"));out.push(r)}
  out.push(el("h3","","Eigene Marker ("+markers.length+")"));
  if(!markers.length)out.push(el("div","hint","noch keine"));
  for(const m of markers){const r=el("div","row"),s=SYM[m.symbol]||SYM.text,b=el("button","","Löschen");
    r.append(el("b","",s[0]),el("span","",s[1]+(m.text?": "+m.text:"")));b.onclick=()=>delMarker(m.id);r.append(b);
    r.onmouseenter=()=>{selMk=m.id;renderMarkSel()};r.onmouseleave=()=>{selMk=null;renderMarkSel()};out.push(r)}
  side.replaceChildren(...out);
}
function renderMarkSel(){for(const d of document.querySelectorAll(".mk"))d.classList.toggle("sel",d.dataset.id===selMk)}
function popAt(px,py){const p=document.getElementById("pop");p.style.left=Math.min(px*100,62)+"%";p.style.top=Math.min(py*100,70)+"%";p.classList.add("on");return p}
function closePop(){document.getElementById("pop").classList.remove("on")}
document.getElementById("mapbox").addEventListener("click",ev=>{
  if(!mapInfo||ev.target.closest("#pop"))return;
  const box=document.getElementById("mapbox"),r=box.getBoundingClientRect(),px=(ev.clientX-r.left)/r.width,py=(ev.clientY-r.top)/r.height;
  const mk=ev.target.closest(".mk");
  if(mk){const m=markers.find(x=>x.id===mk.dataset.id);if(!m)return;const s=SYM[m.symbol]||SYM.text,p=popAt(px,py),b=el("div","b"),del=el("button","","Löschen"),cl=el("button","","Schließen");
    del.onclick=()=>{closePop();delMarker(m.id)};cl.onclick=closePop;b.append(del,cl);
    p.replaceChildren(el("b","",s[0]+" "+s[1]),el("span","",m.text||""),el("small","","gesetzt "+new Date(m.erstellt*1000).toLocaleString("de-DE")),b);return}
  const[x,y]=p2w(px,py),p=popAt(px,py),sel=el("select"),inp=el("input"),e=el("div","e"),b=el("div","b"),ok=el("button","","Speichern"),cl=el("button","","Abbrechen");
  for(const k of mapInfo.symbole||Object.keys(SYM)){const o=el("option","",(SYM[k]||SYM.text)[0]+" "+(SYM[k]||SYM.text)[1]);o.value=k;sel.append(o)}
  inp.placeholder="Hinweis (optional)";inp.maxLength=120;
  ok.onclick=async()=>{try{const r=await fetch(mapApi("api/marker",{karte:mapInfo.karte}),{method:"POST",headers:{"Content-Type":"application/json"},body:JSON.stringify({x,y,symbol:sel.value,text:inp.value})});
    const j=await r.json();if(!r.ok){e.textContent=j.fehler||"Fehler";return}closePop();loadMap()}catch(_){e.textContent="Verbindung verloren"}};
  cl.onclick=closePop;inp.onkeydown=k=>{if(k.key==="Enter")ok.onclick();if(k.key==="Escape")closePop()};
  b.append(ok,cl);p.replaceChildren(el("b","","Marker setzen"),sel,inp,e,b);inp.focus();
});
async function delMarker(id){try{await fetch(mapApi("api/marker",{karte:mapInfo.karte,id}),{method:"DELETE"})}catch(e){}loadMap()}
loadMap();setInterval(()=>{if(document.body.classList.contains("map")&&!document.getElementById("pop").classList.contains("on"))loadMap()},10000);
try{if(localStorage.getItem("fmsKarte")==="1")setMode(true)}catch(e){}
</script></body></html>
"""#
}
