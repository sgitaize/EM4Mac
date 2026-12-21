// FMS.swift - lokaler FMS-Statusserver ("FMS"): liest logfile.txt des Spiels, zeigt Fahrzeugstatus im Browser.
import Foundation
import ImageIO
import UniformTypeIdentifiers
import Network
import CryptoKit

struct FMSVehicle { var log: String; var display: String; var group: String; var status: Int?; var since: Double; var rest: Int? = nil }   // rest: Ruhezustand aus config.json (Fahrzeuge 6, BMA 0)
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
    private var placer: LogIncidentPlacer?           // Ort dieser Einsaetze aus fahrzeuge.txt (Platzhalter-Objekt der Mod)
    /// Karte (FMSMap.swift): Minimap + Umrechnung, Marker-Datei, PNG-Cache; nil = kein Karten-Reiter
    var map: FMSMapSource? { maps.first }
    /// alle Karten der aktiven Mod; die Seite wählt per ?karte=<Schlüssel> (ohne: die erste, Freeplay)
    var maps: [FMSMapSource] = []
    /// false = Mod-Profil ohne verlässliche Einsätze (Fuchsburg): keine Einsätze aus Log oder einsaetze.txt, kein Webhook dazu
    var showIncidents = true
    private func pickMap(_ comps: URLComponents?) -> FMSMapSource? {
        if let k = comps?.queryItems?.first(where: { $0.name == "karte" })?.value, let m = maps.first(where: { $0.key == k }) { return m }
        return gameMap ?? map
    }
    var markers: FMSMarkerStore?
    /// Fahrzeugpositionen aus dem Spiel (src/fix_fmsvehicles.c, FMSVehicles.swift); nil = keine Punkte auf der Karte
    var vehiclesPath: String? { didSet { vehicleFile = vehiclesPath.map { FMSVehicleFile(path: $0) } } }
    private var vehicleFile: FMSVehicleFile?
    private var vpos: [String: FMSVehiclePos] = [:]   // Log-Name -> Position
    private var suspects: [FMSVehiclePos] = []          // Täter (flüchtige Personen) aus fahrzeuge.txt
    private var victims: [FMSVehiclePos] = []           // Opfer (verletzt/bewusstlos/tot) aus fahrzeuge.txt
    private var personSeen: [Int: Double] = [:]          // Objekt-ID -> erstes Auftauchen als Opfer/Täter (Timer auf der Karte)
    /// Karte, die im Spiel läuft (src/fix_fmskarte.c); nil = unbekannt (dann gilt die Auswahl der Seite)
    var gameMapPath: String? { didSet { gameMapFile = gameMapPath.map { FMSGameMapFile(path: $0) } } }
    private var gameMapFile: FMSGameMapFile?
    private var gameMap: FMSMapSource?
    var mapCacheDir = NSTemporaryDirectory() + "em4-fms-karten"
    var ffmpeg: String?
    private var mapPNG: [String: Data] = [:]
    private var aerialCache: [String: (Date, Data)] = [:]
    /// Luftbild des Kartierers (launcher/Kartierer.swift), falls erstellt: Übersicht 2048 px + Kachel-Pyramide; Stand = Änderungszeit der Übersicht
    func aerialStamp(_ m: FMSMapSource) -> Date? {
        (try? FileManager.default.attributesOfItem(atPath: Kartierer.overviewPath(cacheDir: mapCacheDir, key: m.key))[.modificationDate]) as? Date
    }
    private func aerialOverview(_ m: FMSMapSource) -> Data? {
        let p = Kartierer.overviewPath(cacheDir: mapCacheDir, key: m.key)
        guard let d = (try? FileManager.default.attributesOfItem(atPath: p)[.modificationDate]) as? Date else { return nil }
        if let c = aerialCache[p], c.0 == d { return c.1 }
        guard let data = FileManager.default.contents(atPath: p) else { return nil }
        aerialCache[p] = (d, data); return data
    }
    /// Kachel z/x/y der Pyramide (nur Zahlen im gültigen Bereich, kein Pfad aus der Anfrage)
    private func aerialTile(_ m: FMSMapSource, _ comps: URLComponents?) -> Data? {
        func q(_ n: String) -> Int? { comps?.queryItems?.first(where: { $0.name == n })?.value.flatMap { Int($0) } }
        guard let info = Kartierer.pyramidInfo(cacheDir: mapCacheDir, key: m.key), let z = q("z"), let x = q("x"), let y = q("y"),
              z >= 0, z < info.stufen, x >= 0, y >= 0, x < (1 << z), y < (1 << z) else { return nil }
        return FileManager.default.contents(atPath: Kartierer.pyramidDir(cacheDir: mapCacheDir, key: m.key) + "/\(z)/\(x)_\(y).jpg")
    }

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
        placer = logIncidents?.placeObjectName.map { LogIncidentPlacer(name: $0) }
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
                vehicles[log] = FMSVehicle(log: log, display: e["display"] ?? log, group: g, status: nil, since: 0, rest: e["state"].flatMap { Int($0) })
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
                // Bonjour: andere Launcher im Netz finden das FMS für den Marker-Abgleich (Model.browseFMS)
                if advertise {
                    let ips = FMSServer.lanAddresses().joined(separator: ",")
                    l.service = NWListener.Service(name: "\(syncName) :\(port)", type: FMSServer.bonjourType, domain: nil,
                                                   txtRecord: NWTXTRecord(["port": String(port), "ips": ips, "name": syncName]))
                }
                l.start(queue: q)
                listener = l
            } catch { onReady?("Port \(port): \(error.localizedDescription)") }
        }
    }
    func stop() {
        q.sync { listener?.cancel(); listener = nil; timer?.cancel(); timer = nil; syncTimer?.cancel(); syncTimer = nil }
    }

    /// App-Symbol als PNG (180 px) für „Zum Home-Bildschirm“; nil ohne Symbol in den Ressourcen
    static let iconPNG: Data? = {
        let p = Paths.resources + "/EM4Mac.icns"
        guard let src = CGImageSourceCreateWithURL(URL(fileURLWithPath: p) as CFURL, nil) else { return nil }
        var best: CGImage?
        for i in 0..<CGImageSourceGetCount(src) {
            guard let im = CGImageSourceCreateImageAtIndex(src, i, nil) else { continue }
            if im.width >= 180, best.map({ im.width < $0.width }) ?? true { best = im }
        }
        guard let b = best, let ctx = CGContext(data: nil, width: 180, height: 180, bitsPerComponent: 8, bytesPerRow: 0,
                                                 space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.setFillColor(CGColor(red: 0.05, green: 0.07, blue: 0.09, alpha: 1)); ctx.fill(CGRect(x: 0, y: 0, width: 180, height: 180))
        ctx.interpolationQuality = .high; ctx.draw(b, in: CGRect(x: 0, y: 0, width: 180, height: 180))
        guard let out = ctx.makeImage() else { return nil }
        let d = NSMutableData()
        guard let dst = CGImageDestinationCreateWithData(d, UTType.png.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(dst, out, nil)
        return CGImageDestinationFinalize(dst) ? d as Data : nil
    }()

    // MARK: Marker-Abgleich (Multiplayer): eigenes FMS <-> FMS eines Mitspielers, symmetrisch, alle 5 s
    /// Adresse des anderen FMS: "192.168.1.5", "192.168.1.5:8480" oder "http://host:8480/?k=passwort"; nil/leer = aus.
    /// Nur eine Seite braucht die Adresse – die Gegenseite gleicht über ihre Antwort mit ab.
    var syncPeer: String?
    static let bonjourType = "_em4fms._tcp"
    var advertise = true
    var syncName = Host.current().localizedName ?? "FMS"
    private var syncTimer: DispatchSourceTimer?
    private var syncBusy = false
    private var syncLastOK: Date?, syncError: String?
    private var syncSeen: [String: Date] = [:]          // wer zuletzt mit uns abgeglichen hat (Name -> Zeit)

    static func syncURL(_ peer: String, defaultPort: UInt16) -> URL? {
        var t = peer.trimmingCharacters(in: .whitespaces)
        guard !t.isEmpty else { return nil }
        if !t.contains("://") { t = "http://" + t }
        guard var c = URLComponents(string: t), let h = c.host, !h.isEmpty else { return nil }
        if c.port == nil { c.port = Int(defaultPort) }
        c.path = "/api/sync"
        return c.url
    }
    func halfFor(_ key: String) -> Double? { maps.first(where: { $0.key == key })?.half ?? 16384 }
    private func noteSyncPeer(_ headers: [String: String], _ o: [String: Any]) {
        let n = String(((o["von"] as? String) ?? "Mitspieler").prefix(40))
        syncSeen[n] = Date()
    }
    func startSync() {
        q.async { [self] in
            syncTimer?.cancel(); syncTimer = nil
            guard let peer = syncPeer, let url = FMSServer.syncURL(peer, defaultPort: port) else { return }
            let t = DispatchSource.makeTimerSource(queue: q)
            t.schedule(deadline: .now() + 1, repeating: 5)
            t.setEventHandler { [weak self] in self?.syncOnce(url) }
            t.resume(); syncTimer = t
        }
    }
    private func syncOnce(_ url: URL) {
        guard !syncBusy, let st = markers else { return }
        syncBusy = true
        var body = st.syncState(); body["von"] = syncName
        var r = URLRequest(url: url, timeoutInterval: 4)
        r.httpMethod = "POST"; r.setValue("application/json", forHTTPHeaderField: "Content-Type")
        r.httpBody = try? JSONSerialization.data(withJSONObject: body)
        URLSession.shared.dataTask(with: r) { [weak self] d, resp, e in
            guard let self = self else { return }
            self.q.async {
                self.syncBusy = false
                let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
                if code == 200, let d = d, let o = try? JSONSerialization.jsonObject(with: d) as? [String: Any] {
                    _ = st.merge(o, halfFor: { [weak self] k in self?.halfFor(k) })
                    self.syncLastOK = Date(); self.syncError = nil
                } else {
                    self.syncError = code == 401 ? "Passwort falsch (Adresse mit ?k=<Passwort> angeben)" : (e?.localizedDescription ?? "Antwort \(code)")
                }
            }
        }.resume()
    }
    /// Zustand für state.json: nil = Abgleich weder eingestellt noch von außen genutzt
    private func syncJSON() -> Any {
        let now = Date()
        let partner = syncSeen.filter { now.timeIntervalSince($0.value) < 30 }.keys.sorted()
        guard syncPeer?.isEmpty == false || !partner.isEmpty else { return NSNull() }
        var o: [String: Any] = ["partner": partner]
        if let p = syncPeer, !p.isEmpty {
            o["mit"] = p.replacingOccurrences(of: #"([?&]k=)[^&]*"#, with: "$1…", options: .regularExpression)
            o["ok"] = syncLastOK.map { now.timeIntervalSince($0) < 15 } ?? false
            if let e = syncError { o["fehler"] = e }
        }
        return o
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
            events = [:]; vpos = [:]; suspects = []; victims = []; personSeen = [:]; gameMap = nil
            for k in vehicles.keys { vehicles[k]?.status = nil }
            partieSince = Date().timeIntervalSince1970
            _ = log.readAll(); _ = evlog.readAll()
            incidentParser?.clearState(); placer?.reset()
        }
    }
    private func poll() {
        let (lines, restarted) = log.poll()
        if restarted { for k in vehicles.keys { vehicles[k]?.status = nil } }   // Datei vom Spiel neu angelegt
        for l in lines { process(l); logIncident(l) }
        if var vf = vehicleFile {
            vf.poll(); vehicleFile = vf
            if vf.changed {
                vpos = FMSVehicleFile.match(logKeys: Array(vehicles.keys), positions: vf.positions)
                suspects = vf.suspects; victims = vf.victims
                let now = Date().timeIntervalSince1970, ids = Set((suspects + victims).map(\.id))
                for i in ids where personSeen[i] == nil { personSeen[i] = now }
                personSeen = personSeen.filter { ids.contains($0.key) }   // geborgen/festgenommen: Timer weg
                if let pl = placer, showIncidents { place(pl.positions(vf.positions, now: Date().timeIntervalSince1970)) }
            }
        }
        if var gf = gameMapFile {
            gf.poll(); gameMapFile = gf
            if gf.changed { gameMap = gf.name.flatMap { n in maps.first { $0.mapName.lowercased() == n || $0.aliases.contains(n) } } }
        }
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
        // aus einsaetze.txt gehören nicht ins FMS; außerdem überschnitten sich sonst die Nummern beider Quellen.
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
            case .reset: events = [:]; placer?.reset()
            case .neu(let id, let key, let kw):
                let text = strings[key] ?? ""
                incidentNew(id: id, keyword: kw.isEmpty ? FMSServer.splitEventText(text).keyword : kw,
                            message: kw.isEmpty ? FMSServer.splitEventText(text).message : text, t: now)
                if live, let pl = placer { place(pl.incident(id, now: now)) }   // Altlast beim Nachlesen: Ort unbekannt
            case .ende(let id): incidentEnd(id: id, erfolg: true, punkte: 0, t: now)
            }
        }
    }
    private func place(_ ps: [(id: Int, x: Double, y: Double)]) {
        for p in ps where events[p.id] != nil { events[p.id]?.x = p.x; events[p.id]?.y = p.y }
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
        let showPos = !vpos.isEmpty && (gameActive?() ?? true)   // Spiel beendet: letzte Positionen nicht stehen lassen
        for g in groups {
            // Bettenbelegung: der Wert ist die Zahl freier Betten, kein FMS-Status (zaehlt nicht mit)
            let beds = g.lowercased().hasPrefix("bettenbelegung")
            var vs: [[String: Any]] = []
            for k in order[g] ?? [] {
                guard let v = vehicles[k] else { continue }
                if !beds { total += 1 }
                if let s = v.status, !beds { counts[String(s), default: 0] += 1; known += 1 }
                var o: [String: Any] = ["id": v.log, "name": v.display, "status": v.status.map { $0 as Any } ?? NSNull(), "since": v.since]
                if let r = v.rest { o["ruhe"] = r }
                if showPos, let p = vpos[k] { o["x"] = Int(p.x.rounded()); o["y"] = Int(p.y.rounded()) }
                vs.append(o)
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
            "spielkarte": gameMap?.key ?? NSNull(),   // Fahrzeugpunkte gelten nur auf dieser Karte
            // Täter auf der Karte (gelbes Symbol auf der Minimap des Spiels), nur solange das Spiel läuft und Einsätze gezeigt werden
            "taeter": (showIncidents && (gameActive?() ?? true)) ? suspects.map { ["x": Int($0.x.rounded()), "y": Int($0.y.rounded()), "flieht": $0.name.hasSuffix("1"), "seit": personSeen[$0.id] ?? 0] as [String: Any] } : [],
            "opfer": (showIncidents && (gameActive?() ?? true)) ? victims.filter { !$0.name.hasSuffix(" 1") || $0.name.split(separator: " ").count < 3 }.map { v -> [String: Any] in
                let f = v.name.split(separator: " ")
                return ["x": Int(v.x.rounded()), "y": Int(v.y.rounded()), "zustand": f.count > 1 ? Int(f[1]) ?? 1 : 1, "seit": personSeen[v.id] ?? 0]
            } : [],
            // Opfer im Einsatzgebiet (alle, auch nicht sichtbare), wie die Anzeige im Spiel; nil = Spiel läuft nicht
            "opferAnzahl": (showIncidents && (gameActive?() ?? true) && vehicleFile != nil) ? victims.count as Any : NSNull(),
            "abgleich": syncJSON(),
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
            if let r = buf.range(of: Data("\r\n\r\n".utf8)), buf.count - r.upperBound >= FMSServer.contentLength(buf[..<r.lowerBound]) || buf.count > 1_200_000 { self.respond(c, buf) }
            else if buf.range(of: Data("\r\n\r\n".utf8)) == nil && buf.count > 16384 { self.respond(c, buf) }
            else if done || err != nil { c.cancel() }
            else { self.receive(c, buf) }
        }
    }
    /// Content-Length aus dem Kopf (hoechstens 1 MB Koerper: Marker-Import/-Abgleich)
    static func contentLength(_ head: Data) -> Int {
        let t = String(data: head, encoding: .isoLatin1) ?? ""
        for l in t.components(separatedBy: "\r\n") where l.lowercased().hasPrefix("content-length:") {
            return min(1_048_576, max(0, Int(l.dropFirst(15).trimmingCharacters(in: .whitespaces)) ?? 0))
        }
        return 0
    }
    private func token() -> String {
        SHA256.hash(data: Data(("em4fms:" + password).utf8)).map { String(format: "%02x", $0) }.joined()
    }
    private func send(_ c: NWConnection, _ code: Int, _ reason: String, _ type: String, _ body: Data, extra: [String] = [], head: Bool = false) {
        var h = "HTTP/1.1 \(code) \(reason)\r\nContent-Type: \(type)\r\nContent-Length: \(body.count)\r\n"
        if !extra.contains(where: { $0.lowercased().hasPrefix("cache-control:") }) { h += "Cache-Control: no-store\r\n" }
        h += "Connection: close\r\n"
        // fremde FMS-Seiten (PWA auf einem anderen Host installiert) dürfen lesen und Marker setzen; Anmeldung läuft dann über ?k=
        h += "Access-Control-Allow-Origin: *\r\nAccess-Control-Allow-Private-Network: true\r\n"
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
        guard ["GET", "HEAD", "POST", "DELETE", "OPTIONS"].contains(method) else { return send(c, 405, "Method Not Allowed", "text/plain", Data("nur GET".utf8)) }
        var headers: [String: String] = [:]
        for l in lines.dropFirst() { if let i = l.firstIndex(of: ":") { headers[l[..<i].lowercased()] = l[l.index(after: i)...].trimmingCharacters(in: .whitespaces) } }
        let comps = URLComponents(string: "http://x" + target)
        let path = comps?.path ?? "/"
        var setCookie: [String] = []
        if method == "OPTIONS" {   // CORS-Vorabfrage (POST/DELETE mit JSON von einer anderen FMS-Seite)
            return send(c, 204, "No Content", "text/plain", Data(), extra: ["Access-Control-Allow-Methods: GET, POST, DELETE, OPTIONS",
                        "Access-Control-Allow-Headers: Content-Type, Authorization", "Access-Control-Max-Age: 600"])
        }
        if path == "/api/hello", method == "GET" || method == "HEAD" {   // Netzsuche der FMS-Seite: wer bin ich, ohne Anmeldung, ohne Spieldaten
            let m: [String: Any] = ["fms": "EM4Mac", "name": Host.current().localizedName ?? "Mac", "passwort": !password.isEmpty]
            return send(c, 200, "OK", "application/json; charset=utf-8", (try? JSONSerialization.data(withJSONObject: m)) ?? Data(), head: method == "HEAD")
        }
        if path == "/icon.png", method == "GET" || method == "HEAD" {   // Home-Bildschirm-Symbol: iOS lädt es ohne Anmeldung
            guard let d = FMSServer.iconPNG else { return send(c, 404, "Not Found", "text/plain", Data()) }
            return send(c, 200, "OK", "image/png", d, extra: ["Cache-Control: max-age=86400"], head: method == "HEAD")
        }
        if path == "/manifest.webmanifest", method == "GET" || method == "HEAD" {   // Web-App-Manifest (Android/Chrome), ohne Anmeldung
            // Start-Adresse mit Passwort nur, wenn das mitgegebene stimmt (sonst müsste man sich nach dem Öffnen neu anmelden)
            let k = comps?.queryItems?.first(where: { $0.name == "k" })?.value
            let start = (!password.isEmpty && k == password) ? "./?k=" + (k?.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? "") : "./"
            let m: [String: Any] = ["name": "EM4 FMS", "short_name": "EM4 FMS", "start_url": start, "scope": "./", "display": "standalone",
                                    "orientation": "any", "background_color": "#0d1117", "theme_color": "#0d1117", "lang": "de",
                                    "icons": FMSServer.iconPNG == nil ? [] : [["src": "icon.png", "sizes": "180x180", "type": "image/png", "purpose": "any"]]]
            let d = (try? JSONSerialization.data(withJSONObject: m)) ?? Data("{}".utf8)
            return send(c, 200, "OK", "application/manifest+json; charset=utf-8", d, extra: ["Cache-Control: no-cache"], head: method == "HEAD")
        }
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
            guard ["/api/marker", "/api/marker/import", "/api/sync"].contains(path) else { return send(c, 405, "Method Not Allowed", "text/plain", Data("nur GET".utf8)) }
            if method == "POST", !(headers["content-type"] ?? "").lowercased().hasPrefix("application/json") {
                return send(c, 415, "Unsupported Media Type", "text/plain; charset=utf-8", Data("JSON erwartet".utf8))
            }
            var body = Data()
            if let r = req.range(of: Data("\r\n\r\n".utf8)) { body = Data(req[r.upperBound...]) }
            if path == "/api/marker/import" {
                guard method == "POST", let m = pickMap(comps), let st = markers else { return send(c, 404, "Not Found", "application/json; charset=utf-8", Data("{\"fehler\":\"keine Karte\"}".utf8)) }
                let replace = comps?.queryItems?.first(where: { $0.name == "ersetzen" })?.value == "1"
                switch st.importMarkers(m.key, body: body, half: m.half, replace: replace) {
                case .success(let r): return send(c, 200, "OK", "application/json; charset=utf-8", (try? JSONSerialization.data(withJSONObject: r)) ?? Data("{}".utf8), extra: setCookie)
                case .failure(let e): return send(c, 400, "Bad Request", "application/json; charset=utf-8", (try? JSONSerialization.data(withJSONObject: ["fehler": e.text])) ?? Data())
                }
            }
            if path == "/api/sync" {   // Abgleich mit einem anderen FMS (Multiplayer): beide Stände vereinigen, eigenen zurück
                guard method == "POST", let st = markers, let o = try? JSONSerialization.jsonObject(with: body) as? [String: Any] else {
                    return send(c, 400, "Bad Request", "application/json; charset=utf-8", Data("{\"fehler\":\"Abgleich erwartet JSON\"}".utf8))
                }
                let r = st.merge(o, halfFor: { [weak self] k in self?.halfFor(k) })
                noteSyncPeer(headers, o)
                return send(c, 200, "OK", "application/json; charset=utf-8", (try? JSONSerialization.data(withJSONObject: r)) ?? Data("{}".utf8), extra: setCookie)
            }
            return markerChange(c, map: pickMap(comps), method: method, id: comps?.queryItems?.first(where: { $0.name == "id" })?.value, body: body, setCookie: setCookie)
        }
        switch path {
        case "/api/karte":
            guard let m = pickMap(comps) else { return send(c, 404, "Not Found", "application/json; charset=utf-8", Data("{\"karte\":null}".utf8), head: head) }
            var o = m.infoJSON; o["marker"] = markers?.list(m.key) ?? []; o["symbole"] = FMSMarkerStore.symbols
            o["karten"] = maps.map { ["karte": $0.key, "name": $0.label] }
            o["spiel"] = gameMap?.key ?? NSNull()
            o["luftbild"] = aerialStamp(m).map { Int($0.timeIntervalSince1970) } ?? NSNull()
            if aerialStamp(m) != nil, let pi = Kartierer.pyramidInfo(cacheDir: mapCacheDir, key: m.key) {
                o["luftbild_groesse"] = pi.groesse; o["luftbild_stufen"] = pi.stufen; o["luftbild_kachel"] = pi.kachel
            }
            send(c, 200, "OK", "application/json; charset=utf-8", (try? JSONSerialization.data(withJSONObject: o)) ?? Data("{}".utf8), extra: setCookie, head: head)
        case "/karte.png":
            let m = pickMap(comps)
            if let m = m, let jpg = aerialOverview(m) {
                return send(c, 200, "OK", "image/jpeg", jpg, extra: setCookie, head: head)
            }
            if let m = m, mapPNG[m.key] == nil { mapPNG[m.key] = m.png(cacheDir: mapCacheDir, ffmpeg: ffmpeg) }
            guard let png = m.flatMap({ mapPNG[$0.key] }) else { return send(c, 404, "Not Found", "text/plain; charset=utf-8", Data("kein Kartenbild (ffmpeg fehlt?)".utf8), head: head) }
            send(c, 200, "OK", "image/png", png, extra: setCookie, head: head)
        case "/karte/kachel":
            guard let m = pickMap(comps), let jpg = aerialTile(m, comps) else { return send(c, 404, "Not Found", "text/plain; charset=utf-8", Data("keine Kachel".utf8), head: head) }
            send(c, 200, "OK", "image/jpeg", jpg, extra: setCookie + ["Cache-Control: max-age=86400"], head: head)
        case "/api/marker/export":
            guard let m = pickMap(comps), let st = markers else { return send(c, 404, "Not Found", "text/plain; charset=utf-8", Data("keine Karte".utf8), head: head) }
            let o: [String: Any] = ["format": "em4mac-marker", "version": 1, "karte": m.key, "titel": m.title,
                                    "exportiert": Int(Date().timeIntervalSince1970), "marker": st.list(m.key)]
            let d = (try? JSONSerialization.data(withJSONObject: o, options: [.prettyPrinted, .sortedKeys])) ?? Data("{}".utf8)
            let fn = "marker-" + Kartierer.base(m.key) + ".json"
            send(c, 200, "OK", "application/json; charset=utf-8", d, extra: setCookie + ["Content-Disposition: attachment; filename=\"\(fn)\""], head: head)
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
<!doctype html><html lang="de"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1,viewport-fit=cover"><meta name="apple-mobile-web-app-capable" content="yes"><meta name="mobile-web-app-capable" content="yes"><meta name="apple-mobile-web-app-status-bar-style" content="black-translucent"><meta name="apple-mobile-web-app-title" content="EM4 FMS"><meta name="theme-color" content="#0d1117"><link rel="apple-touch-icon" href="icon.png"><link rel="manifest" id="mfl" href="manifest.webmanifest">
<title>EM4Mac FMS – Einsatzübersicht</title>
<style>
:root{--bg:#0d1117;--card:#161b22;--line:#263040;--txt:#e6edf3;--dim:#8b98a8;--blue:#2f81f7;--orange:#f0883e;
  --f:20px;--fs:15px;--rh:56px;--hh:34px;--b:40px;--gp:12px;--cg:14px;--cw:360px}
*{box-sizing:border-box}
html,body{height:100%;margin:0;overflow:hidden}
body{display:flex;flex-direction:column;background:radial-gradient(1200px 500px at 20% -10%,#14233f 0,#0d1117 60%) #0d1117;color:var(--txt);
  font-family:-apple-system,BlinkMacSystemFont,"Helvetica Neue",sans-serif;line-height:1.25}
/* Kopfzeile + Legende: Groesse nur von der Fensterbreite abhaengig, nie unter 13-14 px */
header{flex:none;display:flex;align-items:center;gap:1.2em;padding:calc(.5em + env(safe-area-inset-top)) calc(16px + env(safe-area-inset-right)) .5em calc(16px + env(safe-area-inset-left));font-size:clamp(14px,1.05vw,26px);border-bottom:3px solid var(--orange);background:#0a1426;min-width:0}
h1{margin:0;font-size:1.3em;letter-spacing:.5px;white-space:nowrap;overflow:hidden;text-overflow:ellipsis;min-width:0;flex:0 1 auto}h1 b{color:var(--orange)}
#foot{margin-left:auto;color:var(--dim);font-size:.9em;white-space:nowrap;overflow:hidden;text-overflow:ellipsis;min-width:0}
#conn{flex:none;font-size:.9em;color:var(--dim);display:flex;align-items:center;gap:.5em;cursor:pointer;padding:.2em .5em;border-radius:.4em;border:1px solid transparent}#conn:hover{border-color:var(--line)}
#gear{font-size:1.15em;line-height:1;color:var(--txt);opacity:.8}#conn:hover #gear{opacity:1}
#connpop{display:none;position:fixed;z-index:60;top:calc(3.6em + env(safe-area-inset-top));right:calc(12px + env(safe-area-inset-right));width:min(380px,92vw);max-height:75vh;overflow:auto;flex-direction:column;gap:.55em;padding:.9em;border:1px solid var(--line);border-radius:.7em;background:#11161d;box-shadow:0 8px 30px rgba(0,0,0,.5);font-size:15px}
#connpop.on{display:flex}#connpop small{color:var(--dim)}#connpop .r{display:flex;gap:.4em}#connpop input:not([type]){flex:1;min-width:0;font:inherit;padding:.4em .55em;border-radius:.4em;border:1px solid var(--line);background:#0d1117;color:var(--txt)}
#connpop button{font:inherit;font-size:.92em;color:var(--txt);background:#21262d;border:1px solid var(--line);border-radius:.4em;padding:.4em .7em;cursor:pointer}#connpop button:disabled{opacity:.5}
#connpop .b{display:flex;flex-wrap:wrap;gap:.4em}#connpop .e{color:var(--dim);font-size:.88em;min-height:1.1em}#connpop .cl{display:flex;flex-direction:column;gap:.35em}
#connpop .fh{display:flex;flex-direction:column;align-items:flex-start;text-align:left}#connpop .fh span{font-size:.82em;color:var(--dim)}#connpop .fh.cur{border-color:var(--orange,#f0883e)}
#connpop .pl{display:flex;align-items:center;gap:.5em;padding-top:.4em;border-top:1px solid var(--line)}#connpop .pl input{width:1.2em;height:1.2em}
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
#inst{flex:none;display:flex;align-items:center;gap:.8em;margin:.55em 16px 0;padding:.6em .8em;border:1px solid var(--orange,#f0883e);border-radius:.6em;background:#1c1a14;font-size:clamp(13px,.95vw,18px)}
#inst[hidden]{display:none}#inst img{width:2.6em;height:2.6em;border-radius:.6em;flex:none}#inst div{flex:1;line-height:1.35}#inst b{display:block}
#inst kbd{font:inherit;font-weight:700;padding:0 .3em;border:1px solid var(--line);border-radius:.3em;background:#0d1117}
#inst button{font:inherit;font-size:.9em;color:var(--txt);background:#21262d;border:1px solid var(--line);border-radius:.4em;padding:.3em .7em;cursor:pointer;flex:none}
#opfercount{flex:none;color:#ffb3ad;font-weight:600;font-size:.85em;padding:.2em .6em;border:1px solid #f8514966;border-radius:.4em;margin-left:auto}
.ev{display:flex;align-items:center;gap:.6em;min-width:0;max-width:100%;background:#2a1517;border:1px solid #5c2a2e;border-left:.35em solid var(--red);border-radius:.45em;padding:0 .7em 0 .55em;height:2.5em}
.ev b{color:#ffd7d4;white-space:nowrap;font-weight:700;letter-spacing:.02em}
.ev.go{cursor:pointer}.ev.go:hover{border-color:#f0883e}
.pt.hl{z-index:4;animation:none}.pt.hl::before{content:"";position:absolute;left:50%;top:50%;width:1em;height:1em;margin:-.5em 0 0 -.5em;border-radius:50%;border:3px solid #f0c040;animation:hlr 1.1s ease-out infinite}
@keyframes hlr{0%{transform:scale(1);opacity:1}100%{transform:scale(4.5);opacity:0}}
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
#tab{flex:none;display:none;gap:0;border:1px solid var(--line);border-radius:.5em;overflow:hidden;background:var(--card)}
#tab.has{display:flex}#tab button{font:inherit;font-size:.9em;color:var(--dim);background:transparent;border:0;padding:.3em .9em;cursor:pointer;white-space:nowrap}
#tab button+button{border-left:1px solid var(--line)}#tab button.on{color:#0d1117;background:var(--orange);font-weight:700}#tab button:not(.on):hover{color:var(--txt)}
#zc .bd{display:none;width:auto!important;padding:0 .7em!important;font-size:.85em!important;font-weight:700;white-space:nowrap}body.mapfull #zc .bd{display:block}
#mapview{flex:1;min-height:0;display:none;gap:16px;padding:10px 16px 12px;font-size:clamp(13px,.95vw,20px)}
body.map #legend,body.map #main,body.map #empty{display:none!important}body.map #mapview{display:flex}
#mapbox{position:relative;flex:none;aspect-ratio:1;height:100%;max-width:70%;max-height:600px;background:#0a0f16;border:1px solid var(--line);border-radius:6px;overflow:hidden;cursor:crosshair}
#mapbox img{position:absolute;inset:0;width:100%;height:100%;image-rendering:auto;user-select:none;-webkit-user-drag:none}
#mapbox.lb{max-height:none;touch-action:none}#mapbox.drag{cursor:grabbing}
#mapz{position:absolute;left:0;top:0;width:100%;height:100%;transform-origin:0 0}
/* Vollbild (iPad): Karte füllt den Bildschirm, Seitenleiste als einblendbare Spalte darüber */
body.mapfull #mapbox{position:fixed;inset:0;z-index:40;max-width:none;max-height:none;width:auto;height:auto;aspect-ratio:auto;border:0;border-radius:0}
body.mapfull #zc{top:calc(.5em + env(safe-area-inset-top));right:calc(.5em + env(safe-area-inset-right))}
body.mapfull #mapside{position:fixed;z-index:41;top:0;bottom:0;left:0;width:min(330px,80vw);padding:calc(10px + env(safe-area-inset-top)) 12px 12px calc(12px + env(safe-area-inset-left));background:rgba(13,17,23,.92);border-right:1px solid var(--line);-webkit-backdrop-filter:blur(6px);backdrop-filter:blur(6px)}
body.mapfull.sidehide #mapside{display:none}
#fsinfo{display:none}
body.mapfull.fsinfo #fsinfo{display:flex;flex-direction:column;gap:.7em;position:fixed;z-index:41;top:0;bottom:0;right:0;width:var(--fsw);overflow:auto;padding:calc(10px + env(safe-area-inset-top)) calc(12px + env(safe-area-inset-right)) 12px 12px;background:rgba(13,17,23,.88);border-left:1px solid var(--line);font-size:clamp(12px,1.05vw,16px);-webkit-backdrop-filter:blur(6px);backdrop-filter:blur(6px)}
body.mapfull.fsinfo #zc{right:calc(var(--fsw) + .5em)}
#fsinfo h4{margin:0;font-size:.8em;letter-spacing:.06em;text-transform:uppercase;color:var(--dim)}
#fsinfo .big{font-size:2.4em;font-weight:700;line-height:1;color:#ffb3ad}#fsinfo .big small{font-size:.38em;font-weight:500;color:var(--dim);margin-left:.4em}
#fsinfo .sub{font-size:.85em;color:var(--dim)}#fsinfo .tt{position:static;transform:none;color:#f2cc0c;font-weight:600}
#fsinfo .r{display:flex;flex-direction:column;gap:.1em;padding:.45em .55em;border-radius:.45em;background:#161b22;border-left:3px solid var(--kc,#f85149);cursor:pointer}
#fsinfo .r b{font-size:.95em}#fsinfo .r span{font-size:.82em;color:var(--dim);white-space:nowrap;overflow:hidden;text-overflow:ellipsis}
#fsinfo .r em{font-style:normal;font-size:.8em;color:#ffb3ad}
#fsinfo .chips{display:flex;flex-wrap:wrap;gap:.35em}#fsinfo .chips span{padding:.15em .5em;border-radius:.35em;font-size:.82em;font-weight:600;background:var(--sc,#3b4452);color:#0d1117}
/* Zeichnungen (Linie/Fläche) */
#mapz svg.shp{position:absolute;left:0;top:0;width:100%;height:100%;overflow:visible;pointer-events:none}
.shp polyline.v{fill:none}.shp .v{stroke-width:3;vector-effect:non-scaling-stroke;stroke-linejoin:round;stroke-linecap:round;pointer-events:none}
.shp polygon.v{fill-opacity:.2}.shp .hit{fill:none;stroke:transparent;stroke-width:22;vector-effect:non-scaling-stroke;pointer-events:stroke;cursor:pointer}
.shp g.sel .v{stroke-width:5}.shp .draft .v{stroke-dasharray:7 5}
#drawbar{position:absolute;left:.5em;bottom:calc(.5em + env(safe-area-inset-bottom));z-index:6;display:none;flex-wrap:wrap;align-items:center;gap:.4em;max-width:calc(100% - 1em);background:rgba(13,17,23,.92);border:1px solid var(--orange);border-radius:.5em;padding:.45em .6em;font-size:.9em}
#drawbar.on{display:flex}#drawbar select,#drawbar input{font:inherit;padding:.25em .4em;background:var(--card);color:inherit;border:1px solid var(--line);border-radius:.35em}
#drawbar input{width:11em}#drawbar button{font:inherit;color:var(--txt);background:#21262d;border:1px solid var(--line);border-radius:.35em;padding:.2em .7em;cursor:pointer}
#drawbar button:disabled{opacity:.4}#drawbar .e{color:var(--amber,#f0b429)}#mapside .draw{display:flex;gap:.5em;flex-wrap:wrap}
#zc .fs{display:none}body.mapfull #zc .fs{display:block}body.mapfull #zc{display:flex}
#tiles{position:absolute;inset:0;pointer-events:none}#tiles img{right:auto;bottom:auto;transition:opacity .15s}
@media (max-width:900px){#mapview{flex-direction:column;overflow-y:auto}#mapbox{width:100%;max-width:100%;height:auto}#mapside{flex:none;overflow:visible}}
#zc{position:absolute;right:.4em;top:.4em;z-index:4;display:none;flex-direction:column;gap:.25em}#mapbox.lb #zc{display:flex}
#zc button{width:1.8em;height:1.8em;font:inherit;font-weight:700;color:var(--txt);background:rgba(13,17,23,.85);border:1px solid var(--line);border-radius:.35em;cursor:pointer;padding:0}
#zc button:hover{border-color:var(--orange)}
.pt,.mk{position:absolute;transform:translate(-50%,-50%) scale(var(--iz,1));z-index:2}
.pt{width:1.1em;height:1.1em;border-radius:50%;background:var(--kc,#f85149);border:2px solid #fff;box-shadow:0 0 0 3px rgba(0,0,0,.45),0 0 14px var(--kc,#f85149);animation:bl 1.2s infinite;pointer-events:auto;cursor:pointer}
.mk{min-width:1.7em;height:1.7em;padding:0 .2em;border-radius:.4em;background:rgba(13,17,23,.85);border:1px solid #f0c040;display:flex;align-items:center;justify-content:center;font-size:1em;cursor:pointer;z-index:3}
.mk:hover,.mk.sel{background:#3a2f0a}
.fz{position:absolute;transform:translate(-50%,-50%) scale(var(--iz,1));z-index:2;display:flex;align-items:center;gap:.25em;pointer-events:auto;cursor:default}
.fz i{flex:none;width:.85em;height:.85em;border-radius:50%;background:var(--sc,#3b4452);border:1.5px solid #0d1117;box-shadow:0 0 0 1.5px rgba(255,255,255,.7)}
.fz b{position:absolute;left:1.1em;white-space:nowrap;font-size:.72em;font-weight:600;color:#e6edf3;text-shadow:0 0 3px #000,0 0 3px #000;pointer-events:none}
#mapbox.nolab .fz b{display:none}
.tt{position:absolute;transform:translate(-50%,-50%) scale(var(--iz,1));z-index:3;display:flex;align-items:center;pointer-events:auto;cursor:default}
.tt i{flex:none;width:.8em;height:.8em;transform:rotate(45deg);background:#f2cc0c;border:1.5px solid #0d1117;box-shadow:0 0 0 1.5px #f85149}
.tt.fl i{animation:bl 1s infinite}
.op{position:absolute;transform:translate(-50%,-50%) scale(var(--iz,1));z-index:3;display:flex;align-items:center;pointer-events:auto;cursor:default}
.op i{flex:none;width:.75em;height:.75em;border-radius:2px;background:#f85149;border:1.5px solid #fff;box-shadow:0 0 0 1px #0d1117}
.op.z2 i{animation:bl 1.4s infinite}.op.z3 i{background:#6e7681}
.fz,.tt,.op{cursor:pointer}.fz::after,.tt::after,.op::after{content:"";position:absolute;inset:-.6em}.pt::after{content:"";position:absolute;inset:-1.1em;border-radius:50%}
#pop .ol{display:flex;flex-direction:column;gap:.15em;max-height:12em;overflow:auto;font-size:.85em}
#pop .ol div{display:flex;gap:.5em;justify-content:space-between}#pop .ol .z2{color:#ff7b72}#pop .ol .z3{color:var(--dim)}
.op b{position:absolute;left:1.05em;white-space:nowrap;font-size:.68em;font-weight:600;color:#ffb3ad;text-shadow:0 0 3px #000,0 0 3px #000;pointer-events:none}
.tt b{position:absolute;left:1.1em;white-space:nowrap;font-size:.72em;font-weight:700;color:#f2cc0c;text-shadow:0 0 3px #000,0 0 3px #000;pointer-events:none}
#mapside{flex:1;min-width:0;display:flex;flex-direction:column;gap:10px;overflow-y:auto}
#mapside select{align-self:flex-start;font:inherit;padding:.35em .6em;background:var(--card);color:inherit;border:1px solid var(--line);border-radius:.4em}
#mapside h3{margin:.3em 0 .1em;font-size:.85em;color:#b8c4d4;letter-spacing:.06em;text-transform:uppercase}
#mapside .row{display:flex;align-items:center;gap:.6em;background:var(--card);border:1px solid var(--line);border-radius:.4em;padding:.35em .6em;min-width:0}
#mapside .row span{flex:1;min-width:0;white-space:nowrap;overflow:hidden;text-overflow:ellipsis}
#mapside .row small{color:var(--dim)}
#mapside .hint{color:var(--dim);font-size:.9em}#mapside .hint.warn{color:var(--amber,#f0b429)}
#mapside .tgl{font-size:.9em;color:var(--dim);display:flex;align-items:center;gap:.3em;cursor:pointer}
#mapside .fzr .st{flex:none;min-width:1.6em;text-align:center;border-radius:.3em;color:#0d1117;font-weight:700;padding:0 .2em}
#mapside .fzr.go{cursor:pointer}#mapside .fzr.go:hover{border-color:var(--orange)}
#mapside .io{display:flex;gap:.5em;flex-wrap:wrap}
#mapside a.btn{font-size:.9em;color:var(--txt);background:#21262d;border:1px solid var(--line);border-radius:.35em;padding:.15em .6em;text-decoration:none}
#mapside button,#pop button{font:inherit;font-size:.9em;color:var(--txt);background:#21262d;border:1px solid var(--line);border-radius:.35em;padding:.15em .6em;cursor:pointer}
#pop{position:absolute;z-index:5;display:none;background:#161b22;border:1px solid var(--orange);border-radius:.5em;padding:.6em;gap:.4em;flex-direction:column;width:15em;box-shadow:0 8px 24px rgba(0,0,0,.6);cursor:default}
#pop.on{display:flex}#pop select,#pop input{font:inherit;font-size:.9em;color:var(--txt);background:#0d1117;border:1px solid var(--line);border-radius:.35em;padding:.2em .4em}
#pop .b{display:flex;gap:.4em;justify-content:flex-end}#pop .e{color:var(--red);font-size:.85em}
</style></head><body>
<header><h1><b>EM4Mac</b> FMS</h1><div id="tab" title="Ansicht wechseln"><button data-m="0" class="on">▦ FMS-Board</button><button data-m="1">🗺 Karte</button></div><div id="foot"></div><span id="opfercount" hidden title="Wie die Anzeige im Spiel: Opfer, die sich noch im Einsatzgebiet befinden"></span><div id="conn" title="Einstellungen: Verbindung, Netz durchsuchen, Piepton, Bildschirm wach halten"><span id="dot"></span><span id="ct">verbinde…</span><span id="gear" aria-label="Einstellungen">⚙︎</span></div></header>
<div id="inst" hidden></div><div id="connpop"></div>
<div id="events"></div>
<div id="legend"></div>
<div id="alarm"><div class="pager"><div class="shell"><div class="win"><span class="brand">EM4Mac FMS</span><div class="lcd"><div id="pk"></div><div id="pm"></div></div></div>
<div class="keys"><i>&#9664;</i><i>&#9654;</i><i><b></b></i><i><s></s></i></div></div></div></div>
<div id="empty">Noch keine Fahrzeugmeldungen. Sobald im Spiel eine Karte gestartet wird, erscheinen die Fahrzeuge hier.</div>
<main id="main"></main>
<div id="mapview"><div id="mapbox"><div id="mapz"><img id="mapimg" alt=""></div><div id="zc"><button data-z="1" title="Vergrößern">+</button><button data-z="-1" title="Verkleinern">−</button><button data-z="0" title="Ganze Karte">⤢</button><button data-z="v" title="Vollbild ein/aus">⛶</button><button data-z="s" class="fs" title="Seitenleiste ein/aus">☰</button><button data-z="b" class="bd" title="Zurück zum FMS-Board">▦ FMS-Board</button></div><div id="pop"></div><div id="drawbar"><b id="dbT"></b><select id="dbF"></select><input id="dbX" maxlength="120" placeholder="Hinweis (optional)"><button id="dbU">Zurück</button><button id="dbOK">Fertig</button><button id="dbC">Abbrechen</button><span class="e" id="dbE"></span></div></div><div id="mapside"></div><div id="fsinfo"></div></div>
<script>
const C={1:"#4ade80",2:"#15a34a",3:"#facc15",4:"#fb923c",5:"#f87171",6:"#6e7681",7:"#c084fc",8:"#60a5fa",9:"#22d3ee"};
let names={},last=null;
// ---- Host: die Seite kann die Daten eines anderen FMS anzeigen (Adresse gespeichert); leer = dieser Rechner ----
let BASE="",HKEYS={};try{BASE=localStorage.getItem("fmsHost")||"";HKEYS=JSON.parse(localStorage.getItem("fmsHostKeys")||"{}")}catch(e){}
function hostQuery(){const q=new URLSearchParams(location.search);if(BASE){q.delete("k");if(HKEYS[BASE])q.set("k",HKEYS[BASE])}return q}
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
        if(v.ruhe!=null&&![1,2,6].includes(+v.ruhe)){   // Melder (BMA): keine Statuszahl, nur ausgelöst / in Ruhe
          const al=v.status!=null&&+v.status!==+v.ruhe,st=al?"ausgelöst":"in Ruhe";
          const r=el("div","v "+(al?"s7":"s0"));r.style.setProperty("--sc",al?"#f85149":"#3b4452");r.title=v.name+" – "+st+(al?" · seit "+ago(v.since):"");
          const n=el("div","n");n.append(el("b","",v.name));if(d.full)n.append(el("small","",st));
          r.append(el("i","",al?"!":"–"),n);if(d.lv<2)r.append(el("time","",al?ago(v.since):""));s.append(r);continue}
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
// ---- Als App installieren: Hinweis je Gerät (iPad/iPhone: Safari „Zum Home-Bildschirm“, Android: Chrome-Menü) ----
(function(){const q=new URLSearchParams(location.search).get("k");if(q)document.getElementById("mfl").href="manifest.webmanifest?k="+encodeURIComponent(q);
  const sa=navigator.standalone||matchMedia("(display-mode: standalone)").matches||matchMedia("(display-mode: fullscreen)").matches;
  let off=false;try{off=localStorage.getItem("fmsInstallHinweis")==="aus"}catch(e){}
  const ua=navigator.userAgent,ios=/iPad|iPhone|iPod/.test(ua)||(navigator.platform==="MacIntel"&&navigator.maxTouchPoints>1),and=/Android/i.test(ua);
  if(sa||off||!(ios||and))return;
  const pad=/iPad/.test(ua)||(navigator.platform==="MacIntel"&&navigator.maxTouchPoints>1),box=document.getElementById("inst"),tx=el("div");
  const share="<kbd>Teilen ⬆︎</kbd>";
  if(ios)tx.innerHTML="<b>Als App auf "+(pad?"dem iPad":"dem iPhone")+" nutzen</b>In Safari "+(pad?"oben rechts":"unten")+" auf "+share+" tippen, dann <kbd>Zum Home-Bildschirm</kbd> → <kbd>Hinzufügen</kbd>. Danach startet das FMS wie eine App im Vollbild, ohne Adressleiste.";
  else tx.innerHTML="<b>Als App auf dem Android-Gerät nutzen</b>In Chrome oben rechts auf <kbd>⋮</kbd> tippen, dann <kbd>Zum Startbildschirm hinzufügen</kbd> (oder <kbd>App installieren</kbd>). Das FMS liegt dann als Symbol auf dem Startbildschirm.";
  const ic=el("img");ic.src="icon.png";ic.alt="";ic.onerror=()=>ic.remove();
  const later=el("button","","Später"),never=el("button","","Nicht mehr zeigen");
  later.onclick=()=>{box.hidden=true;relayout()};never.onclick=()=>{try{localStorage.setItem("fmsInstallHinweis","aus")}catch(e){}box.hidden=true;relayout()};
  box.replaceChildren(ic,tx,later,never);box.hidden=false;relayout()})();
// Einsatz aus der Liste: zur Karte, hinzoomen, Punkt hervorheben (8 s pulsierend) und Details öffnen
let HL=null,HLT=0;
function showEvent(e){HL=e.id;clearTimeout(HLT);HLT=setTimeout(()=>{HL=null;renderMap()},8000);
  if(!document.body.classList.contains("map"))setMode(true);
  const go=(n)=>{if(!mapInfo||!document.getElementById("mapz").clientWidth){if(n<20)setTimeout(()=>go(n+1),150);return}
    if(ZM.z<3)zoomTo(3);centerOn(e.x,e.y);renderMap();setTimeout(()=>showObj({kind:"ev",o:e},.5,.42),250)};
  go(0)}
function renderEvents(){
  const box=document.getElementById("events"),evs=(last&&last.events)||[];
  const oc=document.getElementById("opfercount");if(oc){const n=last&&last.opferAnzahl;oc.hidden=n==null;oc.textContent="Opfer im Einsatzgebiet: "+(n==null?"–":n)}
  if(!evs.length){box.replaceChildren(el("div","none",(last&&last.einsaetze===false)?"Einsätze werden für diese Mod im FMS noch nicht angezeigt (nur Fahrzeugstatus).":"Keine offenen Einsätze"));return}
  box.replaceChildren(...evs.map(e=>{const d=el("div","ev"+(Date.now()/1000+skew-e.since<5?" new":"")+(e.x!=null&&mapInfo?" go":""));
    d.title=e.keyword+(e.message?" – "+e.message:"")+(e.x!=null&&mapInfo?" – antippen: auf der Karte zeigen":"");d.append(el("b","",e.keyword));
    if(e.x!=null&&mapInfo)d.onclick=()=>showEvent(e);
    if(e.message)d.append(el("span","",e.message));d.append(el("time","",dur(e.since)));return d}));
}
// ---- Melder-Piepton (Standard aus): Web Audio, auf iPad erst nach einer Berührung hörbar ----
let PIEP=false,AC=null;try{PIEP=localStorage.getItem("fmsPiep")==="an"}catch(e){}
function acUnlock(){try{AC=AC||new (window.AudioContext||window.webkitAudioContext)();if(AC.state==="suspended")AC.resume()}catch(e){}}
addEventListener("pointerdown",()=>{if(PIEP)acUnlock()},{passive:true});
function piep(){if(!PIEP)return;acUnlock();if(!AC)return;const t0=AC.currentTime+.02,g=AC.createGain();g.connect(AC.destination);g.gain.value=0;
  const o=AC.createOscillator();o.type="square";o.connect(g);
  for(let i=0;i<3;i++){const s=t0+i*.6;o.frequency.setValueAtTime(1100,s);o.frequency.setValueAtTime(850,s+.25);   // Zweiton wie ein Funkmelder
    g.gain.setValueAtTime(.12,s);g.gain.setValueAtTime(0,s+.5)}
  o.start(t0);o.stop(t0+1.9)}
// ---- Bildschirm wach halten (Standard aus): Wake Lock nur mit https, sonst stummes Endlos-Video (2 s, 16x16) ----
let WACH=false,WL=null,WV=null;try{WACH=localStorage.getItem("fmsWach")==="an"}catch(e){}
const WACH_MP4="data:video/mp4;base64,AAAAIGZ0eXBpc29tAAACAGlzb21pc28yYXZjMW1wNDEAAAMrbW9vdgAAAGxtdmhkAAAAAAAAAAAAAAAAAAAD6AAAB9AAAQAAAQAAAAAAAAAAAAAAAAEAAAAAAAAAAAAAAAAAAAABAAAAAAAAAAAAAAAAAABAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAgAAAlV0cmFrAAAAXHRraGQAAAADAAAAAAAAAAAAAAABAAAAAAAAB9AAAAAAAAAAAAAAAAAAAAAAAAEAAAAAAAAAAAAAAAAAAAABAAAAAAAAAAAAAAAAAABAAAAAABAAAAAQAAAAAAAkZWR0cwAAABxlbHN0AAAAAAAAAAEAAAfQAAAAAAABAAAAAAHNbWRpYQAAACBtZGhkAAAAAAAAAAAAAAAAAABAAAAAgABVxAAAAAAALWhkbHIAAAAAAAAAAHZpZGUAAAAAAAAAAAAAAABWaWRlb0hhbmRsZXIAAAABeG1pbmYAAAAUdm1oZAAAAAEAAAAAAAAAAAAAACRkaW5mAAAAHGRyZWYAAAAAAAAAAQAAAAx1cmwgAAAAAQAAAThzdGJsAAAAuHN0c2QAAAAAAAAAAQAAAKhhdmMxAAAAAAAAAAEAAAAAAAAAAAAAAAAAAAAAABAAEABIAAAASAAAAAAAAAABFUxhdmM2Mi4yOC4xMDIgbGlieDI2NAAAAAAAAAAAAAAAGP//AAAALmF2Y0MBQsAK/+EAFmdCwArZHsBEAAADAAQAAAMACDxImSABAAVoy4PLIAAAABBwYXNwAAAAAQAAAAEAAAAUYnRydAAAAAAAAApAAAAAAAAAABhzdHRzAAAAAAAAAAEAAAACAABAAAAAABRzdHNzAAAAAAAAAAEAAAABAAAAHHN0c2MAAAAAAAAAAQAAAAEAAAACAAAAAQAAABxzdHN6AAAAAAAAAAAAAAACAAAChgAAAAoAAAAUc3RjbwAAAAAAAAABAAADWwAAAGJ1ZHRhAAAAWm1ldGEAAAAAAAAAIWhkbHIAAAAAAAAAAG1kaXJhcHBsAAAAAAAAAAAAAAAALWlsc3QAAAAlqXRvbwAAAB1kYXRhAAAAAQAAAABMYXZmNjIuMTIuMTAyAAAACGZyZWUAAAKYbWRhdAAAAnAGBf//bNxF6b3m2Ui3lizYINkj7u94MjY0IC0gY29yZSAxNjUgcjMyMjIgYjM1NjA1YSAtIEguMjY0L01QRUctNCBBVkMgY29kZWMgLSBDb3B5bGVmdCAyMDAzLTIwMjUgLSBodHRwOi8vd3d3LnZpZGVvbGFuLm9yZy94MjY0Lmh0bWwgLSBvcHRpb25zOiBjYWJhYz0wIHJlZj0zIGRlYmxvY2s9MTowOjAgYW5hbHlzZT0weDE6MHgxMTEgbWU9aGV4IHN1Ym1lPTcgcHN5PTEgcHN5X3JkPTEuMDA6MC4wMCBtaXhlZF9yZWY9MSBtZV9yYW5nZT0xNiBjaHJvbWFfbWU9MSB0cmVsbGlzPTEgOHg4ZGN0PTAgY3FtPTAgZGVhZHpvbmU9MjEsMTEgZmFzdF9wc2tpcD0xIGNocm9tYV9xcF9vZmZzZXQ9LTIgdGhyZWFkcz0xIGxvb2thaGVhZF90aHJlYWRzPTEgc2xpY2VkX3RocmVhZHM9MCBucj0wIGRlY2ltYXRlPTEgaW50ZXJsYWNlZD0wIGJsdXJheV9jb21wYXQ9MCBjb25zdHJhaW5lZF9pbnRyYT0wIGJmcmFtZXM9MCB3ZWlnaHRwPTAga2V5aW50PTI1MCBrZXlpbnRfbWluPTEgc2NlbmVjdXQ9NDAgaW50cmFfcmVmcmVzaD0wIHJjX2xvb2thaGVhZD00MCByYz1jcmYgbWJ0cmVlPTEgY3JmPTIzLjAgcWNvbXA9MC42MCBxcG1pbj0wIHFwbWF4PTY5IHFwc3RlcD00IGlwX3JhdGlvPTEuNDAgYXE9MToxLjAwAIAAAAAOZYiEBb///w9FAAFPf4AAAAAGQZo4CvqA";
function wachVideo(){if(!WV){WV=document.createElement("video");WV.muted=true;WV.loop=true;WV.playsInline=true;WV.setAttribute("playsinline","");WV.setAttribute("muted","");
    WV.src=WACH_MP4;WV.style.cssText="position:fixed;left:0;bottom:0;width:2px;height:2px;opacity:.01;pointer-events:none";document.body.append(WV)}
  const p=WV.play();if(p&&p.catch)p.catch(()=>{})}
function wachAn(){if(!WACH)return;if(navigator.wakeLock&&window.isSecureContext){if(WL&&!WL.released)return;navigator.wakeLock.request("screen").then(l=>{WL=l}).catch(wachVideo)}else wachVideo()}
function wachAus(){try{if(WL)WL.release()}catch(e){}WL=null;if(WV){WV.pause();WV.remove();WV=null}}
addEventListener("pointerdown",()=>{if(WACH&&(!WV||WV.paused)&&!WL)wachAn()},{passive:true});   // iPad: Video erst nach einer Berührung
document.addEventListener("visibilitychange",()=>{if(document.visibilityState==="visible")wachAn()});
wachAn();
// ---- Verbindung: Host wählen, Netz durchsuchen, Piepton ----
function hostLabel(b){return b?b.replace(/^https?:\/\//,"").replace(/\/$/,""):"dieser Rechner ("+location.host+")"}
function normHost(s){s=s.trim();if(!s)return"";if(!/^https?:\/\//.test(s))s="http://"+s;if(!/:\d+(\/|$)/.test(s.replace(/^https?:\/\//,"")))s=s.replace(/\/?$/,":"+(location.port||"8480"));return s.replace(/\/?$/,"/")}
async function hello(b,ms){const c=new AbortController(),t=setTimeout(()=>c.abort(),ms||1500);
  try{const r=await fetch(b+"api/hello",{signal:c.signal,cache:"no-store"});const j=await r.json();return j&&j.fms==="EM4Mac"?j:null}catch(e){return null}finally{clearTimeout(t)}}
function setHost(b,k){BASE=b;if(b&&k!=null)HKEYS[b]=k;try{localStorage.setItem("fmsHost",b);localStorage.setItem("fmsHostKeys",JSON.stringify(HKEYS))}catch(e){}
  seenEv=null;alarmQ=[];mapInfo=null;closeConn();tick();if(document.body.classList.contains("map"))loadMap()}
function closeConn(){document.getElementById("connpop").classList.remove("on")}
async function pickHost(b){const h=await hello(b,2500),e=document.getElementById("cpE");if(!h){e.textContent="Kein FMS unter "+hostLabel(b);return}
  let k=HKEYS[b]||"";if(h.passwort&&!k){k=prompt("Passwort für das FMS auf „"+h.name+"“")||"";if(!k)return}setHost(b,k)}
function openConn(){const p=document.getElementById("connpop"),list=el("div","cl"),inp=el("input"),go=el("button","","Verbinden"),scan=el("button","","Netz durchsuchen"),
    here=el("button","","Dieser Rechner"),cl=el("button","","Schließen"),e=el("div","e"),pl=el("label","pl"),cb=el("input");e.id="cpE";
  inp.placeholder="IP oder Name, z. B. 192.168.1.20";inp.value=BASE?hostLabel(BASE):"";inp.autocapitalize="off";inp.spellcheck=false;
  go.onclick=()=>{const b=normHost(inp.value);if(b)pickHost(b)};inp.onkeydown=k=>{if(k.key==="Enter")go.onclick()};
  here.onclick=()=>setHost("");cl.onclick=closeConn;
  const add=(b,h)=>{if(list.querySelector('[data-b="'+b+'"]'))return;const r=el("button","fh");r.dataset.b=b;r.append(el("b","",h.name),el("span","",hostLabel(b)+(h.passwort?" · Passwort":"")));
    if(b===BASE||(!BASE&&b===location.origin+"/"))r.classList.add("cur");r.onclick=()=>pickHost(b===location.origin+"/"?"":b);list.append(r)};
  scan.onclick=async()=>{const m=/^(\d+\.\d+\.\d+)\.\d+$/.exec(location.hostname)||/^(\d+\.\d+\.\d+)\.\d+$/.exec(hostLabel(BASE).split(":")[0]);
    if(!m){e.textContent="Netz unbekannt – bitte die Seite einmal über die IP-Adresse öffnen";return}
    const port=location.port||"8480",ips=[];for(let i=1;i<255;i++)ips.push(m[1]+"."+i);let n=0,found=0;scan.disabled=true;
    const step=async()=>{while(ips.length){const ip=ips.shift(),b="http://"+ip+":"+port+"/",h=await hello(b,1200);n++;e.textContent="Suche… "+n+"/254";if(h){found++;add(b,h)}}};
    await Promise.all(Array.from({length:24},step));scan.disabled=false;e.textContent=found?found+" FMS gefunden":"Kein FMS gefunden (läuft das Spiel mit FMS?)"};
  cb.type="checkbox";cb.checked=PIEP;cb.onchange=()=>{PIEP=cb.checked;try{localStorage.setItem("fmsPiep",PIEP?"an":"aus")}catch(x){}if(PIEP){acUnlock();piep()}};
  pl.append(cb,el("span","","Melder-Piepton bei neuem Einsatz"));
  const wl=el("label","pl"),wc=el("input");wc.type="checkbox";wc.checked=WACH;
  wc.onchange=()=>{WACH=wc.checked;try{localStorage.setItem("fmsWach",WACH?"an":"aus")}catch(x){}if(WACH)wachAn();else wachAus()};
  wl.append(wc,el("span","","Bildschirm wach halten (Gerät schläft nicht ein)"));
  const row=el("div","r");row.append(inp,go);const b2=el("div","b");b2.append(scan,here,cl);
  p.replaceChildren(el("b","","Verbindung"),el("small","","Verbunden mit: "+hostLabel(BASE)),row,b2,e,list,pl,wl);p.classList.add("on");
  hello(location.origin+"/",1500).then(h=>{if(h)add(location.origin+"/",h)});if(BASE)hello(BASE,1500).then(h=>{if(h)add(BASE,h)})}
addEventListener("click",ev=>{if(!ev.target.closest("#connpop,#conn"))closeConn()});
document.getElementById("conn").addEventListener("click",ev=>{ev.stopPropagation();const p=document.getElementById("connpop");p.classList.contains("on")?closeConn():openConn()});
function nextAlarm(){
  const a=document.getElementById("alarm"),e=alarmQ.shift();
  if(!e){a.classList.remove("on");alarmT=0;return}
  document.getElementById("pk").textContent=e.keyword;document.getElementById("pm").textContent=e.message||"";
  a.classList.add("on");piep();alarmT=setTimeout(nextAlarm,5000);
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
  // neue Karte im Spiel: die Kartenseite folgt ihr (eigene Auswahl danach bleibt bis zum nächsten Kartenwechsel)
  if(j.spielkarte&&j.spielkarte!==spielKarte){spielKarte=j.spielkarte;
    if(mapSel!==spielKarte){mapSel=spielKarte;try{localStorage.setItem("fmsKarteWahl",mapSel)}catch(e){}
      if(document.body.classList.contains("map"))loadMap()}}
  checkAlarm(j);renderEvents();renderMap();renderFsInfo();   // Punkte laufen auch bei offenem Popup weiter (#pop liegt außerhalb von #mapz)
  const lg=document.getElementById("legend");lg.replaceChildren();
  for(let s=1;s<=9;s++){const n=j.counts[s]||0,d=el("div","lg"+(n?"":" z"));d.style.setProperty("--sc",C[s]);d.append(el("i","",s),el("span","",names[s]||""),el("em","",n));lg.append(d)}
  document.body.classList.toggle("nofms",j.fms===false);
  document.getElementById("empty").style.display=j.total?"none":"block";
  if(j.fms===false){document.getElementById("foot").textContent=(j.events||[]).length+" offene Einsätze";layout();return}
  document.getElementById("foot").textContent=j.known+" von "+j.total+" Fahrzeugen gemeldet"+(j.lastUpdate?" · letzte Meldung vor "+ago(j.lastUpdate):"")+(j.logFound?"":" · Logdatei des Spiels noch nicht gefunden");
  layout();
}
async function tick(){
  try{const r=await fetch(BASE+"state.json"+(hostQuery().toString()?"?"+hostQuery():""),{cache:"no-store"});if(!r.ok)throw 0;render(await r.json());
    document.body.classList.add("on");document.getElementById("ct").textContent=BASE?"live · "+hostLabel(BASE):"live"}
  catch(e){document.body.classList.remove("on");document.getElementById("ct").textContent="Verbindung verloren"}
}
tick();setInterval(tick,1500);
// ---- Karte: Minimap des Spiels, offene Einsaetze als Punkte, eigene Marker (bleiben ueber Partien, je Karte) ----
const SYM={tuer:["🚪","Tür öffnen nötig"],radioaktiv:["☢️","Radioaktiv"],gefahrgut:["⚠️","Gefahrgut"],zufahrt:["🚧","Zufahrt eng"],hydrant:["💧","Hydrant"],
  einsatzleitung:["🚩","Einsatzleitung"],bereitstellung:["🅿️","Bereitstellungsraum"],sammelstelle:["⛑️","Verletztensammelstelle"],
  absperrung:["⛔","Absperrung"],landeplatz:["🚁","Hubschrauber-Landeplatz"],wasser:["🌊","Wasserentnahme"],text:["✎","Freitext"],
  linie:["〰","Linie"],flaeche:["▱","Fläche"]};
const KC={feuer:"#f85149",rettung:"#f0f6fc",polizei:"#2f81f7",technik:"#facc15",gefahrgut:"#fb923c",sonst:"#c084fc"};
let mapInfo=null,markers=[],selMk=null;
const api=p=>p+location.search;
let mapSel=null,spielKarte=null;try{mapSel=localStorage.getItem("fmsKarteWahl")}catch(e){}
const mapApi=(p,extra)=>{const q=hostQuery();if(mapSel)q.set("karte",mapSel);if(extra)for(const k in extra)q.set(k,extra[k]);const s=q.toString();return BASE+p+(s?"?"+s:"")};
function w2p(x,y){const w=mapInfo.welt;return[(x-w.xmin)/(w.xmax-w.xmin)*100,(w.ymax-y)/(w.ymax-w.ymin)*100]}
function p2w(px,py){const w=mapInfo.welt;return[w.xmin+px*(w.xmax-w.xmin),w.ymax-py*(w.ymax-w.ymin)]}
async function loadMap(){
  try{const r=await fetch(mapApi("api/karte"),{cache:"no-store"});if(!r.ok)throw 0;const j=await r.json();
    if(!mapInfo||mapInfo.karte!==j.karte||mapInfo.luftbild!==j.luftbild){
      document.getElementById("mapimg").src=mapApi("karte.png",j.luftbild?{karte:j.karte,v:"lb"+j.luftbild}:{karte:j.karte,v:"hq"});
      tilesEl.replaceChildren();document.getElementById("mapbox").classList.toggle("lb",!!j.luftbild);if(!mapInfo||mapInfo.karte!==j.karte||!j.luftbild)zoomTo(1)}
    mapInfo=j;markers=j.marker||[];document.getElementById("tab").classList.add("has");renderMap()}
  catch(e){mapInfo=null;document.getElementById("tab").classList.remove("has");   // Mod ohne Karte (z. B. Fuchsburg): zurück zur Statusansicht
    if(document.body.classList.contains("map")){document.body.classList.remove("map");tabMark(false);relayout()}}
}
function tabMark(m){for(const b of document.querySelectorAll("#tab button"))b.classList.toggle("on",(b.dataset.m==="1")===!!m)}
function setMode(m){document.body.classList.toggle("map",m);tabMark(m);
  try{localStorage.setItem("fmsKarte",m?"1":"0")}catch(e){}if(m)loadMap();else{document.body.classList.remove("mapfull");relayout()}}
document.getElementById("tab").addEventListener("click",ev=>{const b=ev.target.closest("button");if(b)setMode(b.dataset.m==="1")});
function pin(cls,x,y){const d=el("div",cls),[l,t]=w2p(x,y);d.style.left=l+"%";d.style.top=t+"%";return d}
function renderMap(){
  if(!mapInfo||!document.body.classList.contains("map"))return;
  const box=document.getElementById("mapbox"),img=document.getElementById("mapimg"),pop=document.getElementById("pop");
  const evs=((last&&last.events)||[]),pos=evs.filter(e=>e.x!=null);
  const items=[img,tilesEl,shapeSvg()];
  MO=[];const reg=(d,kind,o)=>{d.dataset.mo=MO.length;MO.push({kind,o});return d};
  for(const e of pos){const d=reg(pin("pt"+(e.id===HL?" hl":""),e.x,e.y),"ev",e);d.style.setProperty("--kc",KC[e.kategorie]||KC.sonst);d.title=e.keyword+(e.message?" – "+e.message:"");items.push(d)}
  const fz=[];if(!last||!last.spielkarte||last.spielkarte===mapInfo.karte)   // Punkte nur auf der Karte, die im Spiel läuft
    for(const g of ((last&&last.groups)||[]))if(!g.beds)for(const v of g.vehicles)if(v.x!=null&&(!onlyAct||isAct(v)))fz.push(v);
  for(const v of fz){const d=reg(pin("fz",v.x,v.y),"fz",v),names=(last&&last.states)||{};d.style.setProperty("--sc",C[v.status]||"#3b4452");
    d.title=v.name+" – "+(v.status?v.status+" "+(names[v.status]||""):"noch keine Meldung");d.append(el("i"));if(onlyAct)d.append(el("b","",v.name));items.push(d)}
  if(!last||!last.spielkarte||last.spielkarte===mapInfo.karte)for(const s of ((last&&last.taeter)||[])){const d=reg(pin("tt"+(s.flieht?" fl":""),s.x,s.y),"tt",s);
    d.title=s.flieht?"Flüchtige Person":"Täter";d.append(el("i"));items.push(d)}
  if(!last||!last.spielkarte||last.spielkarte===mapInfo.karte)for(const o of ((last&&last.opfer)||[])){const z=["","verletzt","bewusstlos","tot"][o.zustand]||"verletzt";
    const d=reg(pin("op z"+o.zustand,o.x,o.y),"op",o);d.title="Opfer – "+z;d.append(el("i"));items.push(d)}
  box.classList.toggle("nolab",fz.length>40);
  for(const m of markers){if(m.punkte)continue;const d=pin("mk"+(selMk===m.id?" sel":""),m.x,m.y);d.textContent=(SYM[m.symbol]||SYM.text)[0];
    d.title=(SYM[m.symbol]||SYM.text)[1]+(m.text?": "+m.text:"");d.dataset.id=m.id;items.push(d)}
  document.getElementById("mapz").replaceChildren(...items);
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
  out.push(el("div","hint","Tippen auf die Karte setzt einen Marker, Tippen auf einen Marker oder eine Zeichnung zeigt sie an bzw. löscht sie."));
  out.push(el("h3","","Offene Einsätze ("+evs.length+")"));
  if(!evs.length)out.push(el("div","hint","keine"));
  for(const e of evs){const r=el("div","row");r.append(el("b","",e.keyword),el("span","",e.message||""),el("small","",e.x!=null?dur(e.since):"ohne Ort"));out.push(r)}
  const opz=last&&last.opferAnzahl,ops=(last&&last.opfer)||[],tts=(last&&last.taeter)||[];
  if(opz!=null){const k=n=>ops.filter(o=>o.zustand===n).length;
    out.push(el("h3","","Opfer im Einsatzgebiet ("+opz+")"));
    out.push(el("div","hint",[k(1)+" verletzt",k(2)+" bewusstlos",k(3)+" tot"].join(" · ")+(opz>ops.length?" · "+(opz-ops.length)+" nicht sichtbar (z. B. in Gebäuden)":"")))}
  if(tts.length)out.push(el("div","hint",tts.length+(tts.length===1?" Täter":" Täter")+", davon "+tts.filter(s=>s.flieht).length+" flüchtig"));
  if(fz.length)out.push(el("div","hint",fz.length+" Fahrzeuge auf der Karte"+(fz.length>40?" (Namen beim Überfahren)":"")));
  // aktive Fahrzeuge (nicht 1/2 = frei, nicht 6 = außer Dienst, nicht ohne Meldung): Tippen zeigt das Fahrzeug auf der Karte
  const act=[];for(const g of ((last&&last.groups)||[]))if(!g.beds)for(const v of g.vehicles)if(isAct(v))act.push(v);
  if(last&&last.groups&&last.groups.length){
    out.push(el("h3","","Aktive Fahrzeuge ("+act.length+")"));
    const tg=el("label","tgl"),cb=el("input");cb.type="checkbox";cb.checked=onlyAct;
    cb.onchange=()=>{onlyAct=cb.checked;try{localStorage.setItem("fmsNurAktiv",onlyAct?"1":"0")}catch(e){}renderMap()};
    tg.append(cb,document.createTextNode(" nur aktive Fahrzeuge auf der Karte"));out.push(tg);
    if(!act.length)out.push(el("div","hint","keine (Status 1/2 = frei, 6 = außer Dienst)"));
    const names=(last&&last.states)||{};
    act.sort((a,b)=>(a.status-b.status)||String(a.name).localeCompare(String(b.name),"de"));
    for(const v of act){const bma=v.ruhe!=null&&![1,2,6].includes(+v.ruhe),r=el("div","row fzr"),b=el("b","st",bma?"!":String(v.status));b.style.background=bma?"#f85149":C[v.status]||"#3b4452";
      r.append(b,el("span","",v.name),el("small","",(bma?"ausgelöst":(names[v.status]||""))+(v.x==null?" · ohne Ort":"")));
      if(v.x!=null){r.classList.add("go");r.onclick=()=>centerOn(v.x,v.y)}out.push(r)}}
  out.push(el("h3","","Eigene Marker ("+markers.length+")"));
  if(!markers.length)out.push(el("div","hint","noch keine"));
  const dw=el("div","draw"),dl=el("button","","〰 Linie zeichnen"),df=el("button","","▱ Fläche zeichnen");
  dl.onclick=()=>startDraw("linie");df.onclick=()=>startDraw("flaeche");dw.append(dl,df);out.push(dw);
  for(const m of markers){const r=el("div","row fzr go"),s=SYM[m.symbol]||SYM.text,b=el("button","","Löschen");
    const ico=el("b","",s[0]);if(m.punkte)ico.style.color=(FARBE[m.farbe]||FARBE.rot)[0];
    r.append(ico,el("span","",s[1]+(m.punkte?" ("+m.punkte.length+" Punkte)":"")+(m.text?": "+m.text:"")));
    b.onclick=ev=>{ev.stopPropagation();delMarker(m.id)};r.append(b);r.onclick=()=>centerOn(m.x,m.y);
    r.onmouseenter=()=>{selMk=m.id;renderMarkSel()};r.onmouseleave=()=>{selMk=null;renderMarkSel()};out.push(r)}
  // Export/Import der Marker dieser Karte, Abgleich mit Mitspielern
  const io=el("div","io"),ex=el("a","btn","Exportieren"),im=el("button","","Importieren …");
  ex.href=mapApi("api/marker/export",{karte:mapInfo.karte});ex.setAttribute("download","");
  im.onclick=()=>impFile.click();io.append(ex,im);out.push(io);
  if(impMsg)out.push(el("div","hint",impMsg));
  const ab=last&&last.abgleich;
  if(ab){const t=(ab.mit?"Abgleich mit "+ab.mit+": "+(ab.ok?"verbunden":(ab.fehler||"keine Antwort")):"")+
      (ab.partner&&ab.partner.length?(ab.mit?" · ":"")+"gleicht ab: "+ab.partner.join(", "):"");
    out.push(el("div","hint"+(ab.mit&&!ab.ok?" warn":""),t))}
  side.replaceChildren(...out);
}
let onlyAct=false;try{onlyAct=localStorage.getItem("fmsNurAktiv")==="1"}catch(e){}
// aktiv: Fahrzeuge außer Status 1/2/6; Objekte mit anderem Ruhezustand (BMA: 0 = scharf, 1 = ausgelöst) nur abweichend davon
function isAct(v){if(v.status==null)return false;if(v.ruhe!=null&&![1,2,6].includes(+v.ruhe))return +v.status!==+v.ruhe;return![1,2,6].includes(+v.status)}
function centerOn(x,y){const box=document.getElementById("mapbox"),W=box.clientWidth,H=box.clientHeight,[l,t]=w2p(x,y);
  const z=Math.max(ZM.z,mapInfo&&mapInfo.luftbild?4:1);ZM.z=z;const S=SZ();ZM.x=W/2-l/100*S*z;ZM.y=H/2-t/100*S*z;applyZoom()}
// Import: ein festes Datei-Feld (die Seitenleiste wird laufend neu gebaut, ein Feld darin verlöre die Auswahl)
let impMsg="";const impFile=document.createElement("input");impFile.type="file";impFile.accept=".json,application/json";impFile.style.display="none";
document.body.append(impFile);
impFile.onchange=async()=>{const f=impFile.files[0];impFile.value="";if(!f||!mapInfo)return;
  const rep=confirm("Marker aus „"+f.name+"“ importieren.\nOK = zu den vorhandenen hinzufügen, Abbrechen = gar nicht importieren.");if(!rep)return;
  try{const r=await fetch(mapApi("api/marker/import",{karte:mapInfo.karte}),{method:"POST",headers:{"Content-Type":"application/json"},body:await f.text()});
    const j=await r.json();impMsg=r.ok?("Import: "+j.neu+" neu, "+j.vorhanden+" schon da"+(j.ungueltig?", "+j.ungueltig+" ungültig":"")+(j.andere_karte?" (Datei war für "+j.andere_karte+")":"")):("Import fehlgeschlagen: "+(j.fehler||r.status))}
  catch(e){impMsg="Import fehlgeschlagen: "+e}
  loadMap()};
// Zeichnungen: Linie/Fläche als Marker mit Punktliste (Server prüft, Abgleich/Export wie Marker)
const FARBE={rot:["#e5484d","Rot"],gelb:["#f2c94c","Gelb"],blau:["#4c8dff","Blau"],gruen:["#3fbf6a","Grün"],weiss:["#eef1f5","Weiß"]};
const SVGNS="http://www.w3.org/2000/svg";let DRAW=null;
function svgEl(t,a){const e=document.createElementNS(SVGNS,t);for(const k in a)e.setAttribute(k,a[k]);return e}
function shapeG(pts,typ,farbe,cls){const g=svgEl("g",{class:cls||""}),P=pts.map(p=>w2p(p[0],p[1]).map(v=>v.toFixed(3)).join(",")).join(" "),t=typ==="flaeche"?"polygon":"polyline",c=(FARBE[farbe]||FARBE.rot)[0];
  g.append(svgEl(t,{points:P,class:"v",stroke:c,fill:typ==="flaeche"?c:"none"}),svgEl(t,{points:P,class:"hit"}));return g}
function shapeSvg(){const sv=svgEl("svg",{class:"shp",viewBox:"0 0 100 100",preserveAspectRatio:"none"});
  for(const m of markers)if(m.punkte){const g=shapeG(m.punkte,m.symbol,m.farbe,"sh"+(selMk===m.id?" sel":""));g.dataset.id=m.id;
    const ti=svgEl("title");ti.textContent=(SYM[m.symbol]||SYM.text)[1]+(m.text?": "+m.text:"");g.append(ti);sv.append(g)}
  if(DRAW&&DRAW.pts.length){const g=shapeG(DRAW.pts,DRAW.pts.length>=3?DRAW.typ:"linie",DRAW.farbe,"draft"),[l,t]=w2p(DRAW.pts[0][0],DRAW.pts[0][1]);
    g.append(svgEl("circle",{cx:l,cy:t,r:(.7/ZM.z).toFixed(3),fill:(FARBE[DRAW.farbe]||FARBE.rot)[0]}));sv.append(g)}
  return sv}
function updShapes(){const z=document.getElementById("mapz"),o=z.querySelector("svg.shp");if(o)o.replaceWith(shapeSvg())}
const dbF=document.getElementById("dbF");for(const k in FARBE){const o=el("option","",FARBE[k][1]);o.value=k;dbF.append(o)}
function startDraw(typ){if(!mapInfo)return;closePop();let f="rot";try{f=localStorage.getItem("fmsFarbe")||"rot"}catch(e){}
  DRAW={typ,pts:[],farbe:FARBE[f]?f:"rot"};dbF.value=DRAW.farbe;document.getElementById("dbX").value="";document.getElementById("dbE").textContent="";
  if(innerWidth<700&&document.body.classList.contains("mapfull"))document.body.classList.add("sidehide");
  document.getElementById("drawbar").classList.add("on");updDraw()}
function updDraw(){if(!DRAW)return;const n=DRAW.pts.length,min=DRAW.typ==="linie"?2:3;
  document.getElementById("dbT").textContent=(DRAW.typ==="linie"?"Linie":"Fläche")+": "+n+" Punkt"+(n===1?"":"e")+(n<min?" – auf die Karte tippen":"");
  document.getElementById("dbOK").disabled=n<min;document.getElementById("dbU").disabled=!n;updShapes()}
function endDraw(){DRAW=null;document.getElementById("drawbar").classList.remove("on");updShapes()}
dbF.onchange=()=>{if(!DRAW)return;DRAW.farbe=dbF.value;try{localStorage.setItem("fmsFarbe",dbF.value)}catch(e){}updDraw()};
document.getElementById("dbU").onclick=()=>{if(DRAW){DRAW.pts.pop();updDraw()}};
document.getElementById("dbC").onclick=endDraw;
document.getElementById("dbOK").onclick=async()=>{if(!DRAW)return;const e=document.getElementById("dbE");
  try{const r=await fetch(mapApi("api/marker",{karte:mapInfo.karte}),{method:"POST",headers:{"Content-Type":"application/json"},
      body:JSON.stringify({symbol:DRAW.typ,punkte:DRAW.pts.map(p=>[Math.round(p[0]),Math.round(p[1])]),farbe:DRAW.farbe,text:document.getElementById("dbX").value})});
    const j=await r.json();if(!r.ok){e.textContent=j.fehler||"Fehler";return}endDraw();loadMap()}catch(_){e.textContent="Verbindung verloren"}};
document.getElementById("dbX").onkeydown=k=>{if(k.key==="Enter"&&!document.getElementById("dbOK").disabled)document.getElementById("dbOK").onclick();if(k.key==="Escape")endDraw()};
function renderMarkSel(){for(const d of document.querySelectorAll(".mk"))d.classList.toggle("sel",d.dataset.id===selMk)}
function popAt(px,py){const p=document.getElementById("pop");p.style.left=Math.min(px*100,62)+"%";p.style.top=Math.min(py*100,70)+"%";p.classList.add("on");return p}
function closePop(){document.getElementById("pop").classList.remove("on")}
// Zoom/Verschieben (Luftbild): #mapz wird skaliert/verschoben, Punkte und Marker gegenskaliert (--iz), Rand bleibt bedeckt.
// Darüber die Kachel-Pyramide (Kartierer): je Zoom die Stufe, deren Pixel etwa den Bildschirmpixeln entsprechen, nur sichtbare Kacheln.
const ZM={z:1,x:0,y:0};let dragged=false;
function SZ(){const b=document.getElementById("mapbox");return Math.min(b.clientWidth,b.clientHeight)||600}const tilesEl=el("div");tilesEl.id="tiles";let tileRaf=0;
function zmax(){const W=SZ();return mapInfo&&mapInfo.luftbild_groesse?Math.min(64,Math.max(10,mapInfo.luftbild_groesse*2/W)):10}
function zoomTo(z,cx,cy){const box=document.getElementById("mapbox"),W=box.clientWidth,H=box.clientHeight;
  z=Math.max(1,Math.min(zmax(),z));if(cx==null){cx=W/2;cy=H/2}
  ZM.x=cx-(cx-ZM.x)*z/ZM.z;ZM.y=cy-(cy-ZM.y)*z/ZM.z;ZM.z=z;applyZoom()}
function applyZoom(){const box=document.getElementById("mapbox"),W=box.clientWidth,H=box.clientHeight,mz=document.getElementById("mapz");
  const S=SZ(),C=S*ZM.z;mz.style.width=mz.style.height=S+"px";
  ZM.x=C<=W?(W-C)/2:Math.min(0,Math.max(W-C,ZM.x));ZM.y=C<=H?(H-C)/2:Math.min(0,Math.max(H-C,ZM.y));
  mz.style.transform="translate("+ZM.x+"px,"+ZM.y+"px) scale("+ZM.z+")";mz.style.setProperty("--iz",1/ZM.z);
  if(!tileRaf)tileRaf=setTimeout(()=>{tileRaf=0;updTiles()},30)}   // kein requestAnimationFrame: ruht in unsichtbaren Ansichten
function updTiles(){
  const st=mapInfo&&mapInfo.luftbild&&mapInfo.luftbild_stufen;if(!st){tilesEl.replaceChildren();return}
  const box=document.getElementById("mapbox"),W=box.clientWidth,H=box.clientHeight,S=SZ(),ts=mapInfo.luftbild_kachel||512;
  const need=S*ZM.z*(window.devicePixelRatio||1);let L=0;while(L<st-1&&ts*(1<<L)<need)L++;
  if(ts*(1<<L)<=2048){tilesEl.replaceChildren();return}          // die Übersicht (2048) reicht
  const n=1<<L,f=v=>Math.max(0,Math.min(n-1,v));
  const x0=f(Math.floor(-ZM.x/(S*ZM.z)*n)),x1=f(Math.ceil((W-ZM.x)/(S*ZM.z)*n)-1),y0=f(Math.floor(-ZM.y/(S*ZM.z)*n)),y1=f(Math.ceil((H-ZM.y)/(S*ZM.z)*n)-1);
  const have={};for(const c of tilesEl.children)have[c.dataset.k]=c;const keep=[];
  for(let y=y0;y<=y1;y++)for(let x=x0;x<=x1;x++){const k=L+"/"+x+"/"+y;let im=have[k];
    if(!im){im=document.createElement("img");im.dataset.k=k;im.alt="";im.draggable=false;const w=100/n;
      im.style.cssText="left:"+(x*w)+"%;top:"+(y*w)+"%;width:"+(w+.02)+"%;height:"+(w+.02)+"%;opacity:0";
      im.onload=()=>{im.style.opacity=1};im.src=mapApi("karte/kachel",{karte:mapInfo.karte,z:L,x,y,v:"lb"+mapInfo.luftbild})}
    keep.push(im)}
  // gröbere/feinere Kacheln bleiben stehen, bis die neuen geladen sind (kein Flackern); danach weg
  const old=[...tilesEl.children].filter(c=>!keep.includes(c));tilesEl.replaceChildren(...old,...keep);
  if(old.length){const t=setTimeout(()=>{for(const o of old)o.remove()},700);keep.forEach(k=>k.addEventListener("load",()=>{},{once:true}));void t}}
document.getElementById("zc").addEventListener("click",ev=>{ev.stopPropagation();const b=ev.target.closest("button");if(!b)return;
  if(b.dataset.z==="v"){setFull(!document.body.classList.contains("mapfull"));return}
  if(b.dataset.z==="b"){setFull(false);setMode(false);return}
  if(b.dataset.z==="s"){document.body.classList.toggle("sidehide");return}
  const d=+b.dataset.z;if(!d){ZM.z=1;ZM.x=0;ZM.y=0;applyZoom()}else zoomTo(ZM.z*(d>0?1.6:1/1.6))});
function setFull(on){const c=document.getElementById("mapbox"),cx=c.clientWidth/2,cy=c.clientHeight/2,S0=SZ();
  const fx=(cx-ZM.x)/(S0*ZM.z),fy=(cy-ZM.y)/(S0*ZM.z);   // Kartenmitte (0..1) bleibt in der Mitte
  document.body.classList.toggle("mapfull",on);if(on&&innerWidth<700)document.body.classList.add("sidehide");
  renderFsInfo();
  try{localStorage.setItem("fmsVollbild",on?"1":"0")}catch(e){}
  const W=c.clientWidth,H=c.clientHeight,S=SZ();ZM.x=W/2-fx*S*ZM.z;ZM.y=H/2-fy*S*ZM.z;applyZoom()}
addEventListener("keydown",ev=>{if(ev.key==="Escape"&&document.body.classList.contains("mapfull")&&!document.getElementById("pop").classList.contains("on"))setFull(false)});
document.getElementById("mapbox").addEventListener("wheel",ev=>{if(!mapInfo||!mapInfo.luftbild)return;ev.preventDefault();
  const r=document.getElementById("mapbox").getBoundingClientRect();zoomTo(ZM.z*Math.exp(-ev.deltaY*(ev.ctrlKey?.01:.0015)),ev.clientX-r.left,ev.clientY-r.top)},{passive:false});
// Gesten (Maus, Finger, Stift): ein Zeiger verschiebt, zwei Finger zoomen um ihre Mitte; Bewegung > 5 px ist kein Klick/Tippen
const PT=new Map();let gest=null;
function mid(){const a=[...PT.values()];return a.length<2?a[0]:{x:(a[0].x+a[1].x)/2,y:(a[0].y+a[1].y)/2,d:Math.hypot(a[0].x-a[1].x,a[0].y-a[1].y)}}
document.getElementById("mapbox").addEventListener("pointerdown",ev=>{
  if(!mapInfo||!mapInfo.luftbild||(ev.pointerType==="mouse"&&ev.button!==0)||ev.target.closest("#pop,#zc,.mk,#drawbar,.pt,.fz,.tt,.op"))return;
  const r=document.getElementById("mapbox").getBoundingClientRect();PT.set(ev.pointerId,{x:ev.clientX-r.left,y:ev.clientY-r.top});
  if(PT.size===1){dragged=false;gest={sx:ev.clientX,sy:ev.clientY,last:mid()}}else gest={sx:0,sy:0,last:mid(),pinch:true}});
window.addEventListener("pointermove",ev=>{if(!gest||!PT.has(ev.pointerId))return;
  const r=document.getElementById("mapbox").getBoundingClientRect();PT.set(ev.pointerId,{x:ev.clientX-r.left,y:ev.clientY-r.top});
  const m=mid(),l=gest.last;
  if(!dragged&&!gest.pinch&&Math.hypot(ev.clientX-gest.sx,ev.clientY-gest.sy)<5)return;
  dragged=true;document.getElementById("mapbox").classList.add("drag");
  if(PT.size>=2&&l.d&&m.d){ZM.x+=m.x-l.x;ZM.y+=m.y-l.y;zoomTo(ZM.z*m.d/l.d,m.x,m.y)}
  else if(PT.size===1&&ZM.z>1){ZM.x+=m.x-l.x;ZM.y+=m.y-l.y;applyZoom()}
  gest.last=m});
function ptEnd(ev){if(!PT.delete(ev.pointerId))return;if(PT.size)gest.last=mid();else{gest=null;document.getElementById("mapbox").classList.remove("drag")}}
window.addEventListener("pointerup",ptEnd);window.addEventListener("pointercancel",ptEnd);
window.addEventListener("resize",()=>{applyZoom();renderFsInfo()});
document.getElementById("mapbox").addEventListener("click",ev=>{
  if(dragged){dragged=false;return}   // Ziehen ist kein Klick
  if(!mapInfo||ev.target.closest("#pop,#zc,#drawbar"))return;
  const box=document.getElementById("mapbox"),r=box.getBoundingClientRect(),zr=document.getElementById("mapz").getBoundingClientRect();
  const px=(ev.clientX-r.left)/r.width,py=(ev.clientY-r.top)/r.height,mx=(ev.clientX-zr.left)/zr.width,my=(ev.clientY-zr.top)/zr.height;
  if(mx<0||mx>1||my<0||my>1){closePop();return}   // Rand neben der Karte (Vollbild)
  if(DRAW){if(DRAW.pts.length<200)DRAW.pts.push(p2w(mx,my));updDraw();return}
  let mo=ev.target.closest("[data-mo]");
  // daneben getippt: nächster Punkt im Fangradius (Finger 34 px, Maus 22 px); Einsätze zählen näher als Fahrzeuge
  if(!mo&&!ev.target.closest("g.sh,.mk")){const R=(ev.pointerType==="mouse"||matchMedia("(pointer:fine)").matches)?22:34;let best=null,bd=1e9;
    for(const d of document.querySelectorAll("#mapz [data-mo]")){const b=d.getBoundingClientRect(),dx=b.left+b.width/2-ev.clientX,dy=b.top+b.height/2-ev.clientY;
      const k=MO[+d.dataset.mo];let dist=Math.hypot(dx,dy)*(k&&k.kind==="ev"?0.6:k&&k.kind==="op"?0.8:1);if(dist<bd){bd=dist;best=d}}
    if(best&&bd<=R)mo=best}
  if(mo&&MO[+mo.dataset.mo]){showObj(MO[+mo.dataset.mo],px,py);return}
  const sh=ev.target.closest("g.sh");
  if(sh){const m=markers.find(x=>x.id===sh.dataset.id);if(!m)return;const s=SYM[m.symbol]||SYM.text,p=popAt(px,py),b=el("div","b"),del=el("button","","Löschen"),cl=el("button","","Schließen");
    del.onclick=()=>{closePop();delMarker(m.id)};cl.onclick=closePop;b.append(del,cl);
    p.replaceChildren(el("b","",s[0]+" "+s[1]+" · "+(FARBE[m.farbe]||FARBE.rot)[1]),el("span","",m.text||""),el("small","",m.punkte.length+" Punkte · gesetzt "+new Date(m.erstellt*1000).toLocaleString("de-DE")),b);return}
  const mk=ev.target.closest(".mk");
  if(mk){const m=markers.find(x=>x.id===mk.dataset.id);if(!m)return;const s=SYM[m.symbol]||SYM.text,p=popAt(px,py),b=el("div","b"),del=el("button","","Löschen"),cl=el("button","","Schließen");
    del.onclick=()=>{closePop();delMarker(m.id)};cl.onclick=closePop;b.append(del,cl);
    p.replaceChildren(el("b","",s[0]+" "+s[1]),el("span","",m.text||""),el("small","","gesetzt "+new Date(m.erstellt*1000).toLocaleString("de-DE")),b);return}
  const[x,y]=p2w(mx,my),p=popAt(px,py),sel=el("select"),inp=el("input"),e=el("div","e"),b=el("div","b"),ok=el("button","","Speichern"),cl=el("button","","Abbrechen");
  for(const k of (mapInfo.symbole||Object.keys(SYM)).filter(k=>k!=="linie"&&k!=="flaeche")){const o=el("option","",(SYM[k]||SYM.text)[0]+" "+(SYM[k]||SYM.text)[1]);o.value=k;sel.append(o)}
  inp.placeholder="Hinweis (optional)";inp.maxLength=120;
  ok.onclick=async()=>{try{const r=await fetch(mapApi("api/marker",{karte:mapInfo.karte}),{method:"POST",headers:{"Content-Type":"application/json"},body:JSON.stringify({x,y,symbol:sel.value,text:inp.value})});
    const j=await r.json();if(!r.ok){e.textContent=j.fehler||"Fehler";return}closePop();loadMap()}catch(_){e.textContent="Verbindung verloren"}};
  cl.onclick=closePop;inp.onkeydown=k=>{if(k.key==="Enter")ok.onclick();if(k.key==="Escape")closePop()};
  b.append(ok,cl);p.replaceChildren(el("b","","Marker setzen"),sel,inp,e,b);inp.focus();
});
// ---- Klick auf Einsatz/Fahrzeug/Opfer/Täter: Details, beim Einsatz die Opfer im Umkreis ----
let MO=[];const UMKREIS=1500;   // Spieleinheiten (Karte ~32768 breit): etwa ein Straßenzug
const ZST=["","verletzt","bewusstlos","tot"];
function near(x,y,list,r){return list.map(o=>({o,d:Math.hypot(o.x-x,o.y-y)})).filter(a=>a.d<=r).sort((a,b)=>(a.o.seit||0)-(b.o.seit||0))}
// Vollbild: rechts neben der quadratischen Karte die Lage (Opfer, Täter, Einsätze, aktive Fahrzeuge), wenn genug Platz ist
function renderFsInfo(){const b=document.body,box=document.getElementById("fsinfo");if(!box)return;
  const W=innerWidth,H=innerHeight,m=Math.floor((W-Math.min(W,H))/2);
  const on=b.classList.contains("mapfull")&&b.classList.contains("map")&&m>=170;b.classList.toggle("fsinfo",on);if(!on)return;
  b.style.setProperty("--fsw",Math.min(m,420)+"px");
  const out=[],n=last&&last.opferAnzahl,ops=(last&&last.opfer)||[],tts=(last&&last.taeter)||[],evs=((last&&last.events)||[]);
  if(n!=null){out.push(el("h4","","Opfer im Einsatzgebiet"));const big=el("div","big",String(n));
    big.append(el("small","",[1,2,3].map(z=>ops.filter(o=>o.zustand===z).length+" "+ZST[z]).join(" · ")));out.push(big)}
  if(tts.length)out.push(el("div","tt",tts.length+" Täter"+(tts.some(s=>s.flieht)?", "+tts.filter(s=>s.flieht).length+" flüchtig":"")));
  out.push(el("h4","","Offene Einsätze ("+evs.length+")"));
  if(!evs.length)out.push(el("div","sub","keine"));
  for(const e of evs){const r=el("div","r");r.style.setProperty("--kc",KC[e.kategorie]||KC.sonst);r.append(el("b","",e.keyword),el("span","",e.message||""));
    const k=e.x!=null?near(e.x,e.y,ops,UMKREIS).length:0;r.append(el("em","",dur(e.since)+(e.x==null?" · ohne Ort":k?" · "+k+" Opfer":"")));
    if(e.x!=null)r.onclick=()=>centerOn(e.x,e.y);out.push(r)}
  const fz=[];for(const g of ((last&&last.groups)||[]))if(!g.beds)for(const v of g.vehicles)if(isAct(v))fz.push(v);
  if(fz.length){out.push(el("h4","","Aktive Fahrzeuge ("+fz.length+")"));const names=(last&&last.states)||{},cnt={};for(const v of fz){const k=v.ruhe!=null&&![1,2,6].includes(+v.ruhe)?"BMA":v.status;cnt[k]=(cnt[k]||0)+1}
    const ch=el("div","chips");for(const s of Object.keys(cnt).sort()){const c=el("span","",(s==="BMA"?"BMA ausgelöst":s)+" · "+cnt[s]);c.style.setProperty("--sc",s==="BMA"?"#f85149":C[s]||"#3b4452");c.title=s==="BMA"?"Brandmeldeanlagen":names[s]||"";ch.append(c)}out.push(ch)}
  box.replaceChildren(...out)}
function opferListe(x,y){const ops=near(x,y,(last&&last.opfer)||[],UMKREIS),box=el("div","ol");
  for(const {o} of ops){const r=el("div","z"+o.zustand);r.append(el("span","",ZST[o.zustand]||"verletzt"),el("span","",o.seit?"liegt seit "+dur(o.seit):""));box.append(r)}
  return [el("small","",ops.length?"Opfer im Umkreis: "+ops.length+" ("+[1,2,3].map(z=>ops.filter(a=>a.o.zustand===z).length+" "+ZST[z]).join(", ")+")":"Keine Opfer im Umkreis"),...(ops.length?[box]:[])]}
function showObj(m,px,py){const p=popAt(px,py),o=m.o,cl=el("button","","Schließen"),b=el("div","b");cl.onclick=closePop;b.append(cl);
  if(m.kind==="ev"){const tt=near(o.x,o.y,(last&&last.taeter)||[],UMKREIS);
    p.replaceChildren(el("b","",o.keyword),el("span","",o.message||""),el("small","","seit "+dur(o.since)),...opferListe(o.x,o.y),
      ...(tt.length?[el("small","",tt.length+" Täter im Umkreis"+(tt.some(a=>a.o.flieht)?", flüchtig":""))]:[]),b);return}
  if(m.kind==="fz"){const n=(last&&last.states)||{};p.replaceChildren(el("b","",o.name),el("span","",o.status?"Status "+o.status+" – "+(n[o.status]||""):"noch keine Meldung"),b);return}
  const ev=((last&&last.events)||[]).filter(e=>e.x!=null).map(e=>({e,d:Math.hypot(e.x-o.x,e.y-o.y)})).sort((a,b)=>a.d-b.d)[0];
  const evTxt=ev&&ev.d<=UMKREIS*2?el("small","","Einsatz: "+ev.e.keyword+(ev.e.message?" – "+ev.e.message:"")):el("small","","kein Einsatz in der Nähe");
  if(m.kind==="op"){p.replaceChildren(el("b","","Opfer – "+(ZST[o.zustand]||"verletzt")),el("span","",o.seit?"liegt seit "+dur(o.seit):""),evTxt,b);return}
  p.replaceChildren(el("b","",o.flieht?"Flüchtige Person":"Täter"),el("span","",o.seit?"seit "+dur(o.seit):""),evTxt,b)}
async function delMarker(id){try{await fetch(mapApi("api/marker",{karte:mapInfo.karte,id}),{method:"DELETE"})}catch(e){}loadMap()}
loadMap();setInterval(()=>{if(document.body.classList.contains("map")&&!document.getElementById("pop").classList.contains("on"))loadMap()},10000);
try{if(localStorage.getItem("fmsKarte")==="1")setMode(true)}catch(e){}
try{if(localStorage.getItem("fmsVollbild")==="1"&&document.body.classList.contains("map"))setFull(true)}catch(e){}
</script></body></html>
"""#
}
