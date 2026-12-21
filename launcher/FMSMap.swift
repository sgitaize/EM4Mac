// FMSMap.swift - Karte im FMS: Minimap-Bild der Karte, Welt->Bild-Umrechnung, eigene Marker.
//
// Umrechnung (11.12.2026 am Grundspiel + Bieberfelde gemessen): Die Minimap <karte>.dds (256x256) zeigt das ganze Gelaende
// im Quadrat x 30..180, y 0..150 (Rest: Rand/Leerraum). Das Gelaende ist (N-1) Zellen zu 64 Einheiten, Mitte = Welt (0,0);
// N = Hoehenkarten-Groesse aus dem .e4m-Kopf (513 => +-16384). Bild oben = +y, rechts = +x. Geprueft: Hoehenkarte an
// den benannten Orten der Karte (z = h/16 - 2048, Fehler < 2 Einheiten) und Kanal/Kueste Hoehenkarte <-> Minimap.
import Foundation

struct FMSMapSource {
    let key: String        // "BFEMP/freeplay", "base/freeplay" (Schluessel fuer Marker)
    let title: String
    let dds: String
    let half: Double       // halbe Gelaendebreite in Welteinheiten
    var mission: String? = nil   // Name aus Specs/campaign.xml (Bieberfelde m01 = „BFE Tutorial“); Sprachschlüssel wie MISSION01 nicht
    var aliases: [String] = []   // weitere Kartennamen derselben Datei (Bieberfelde: multiplayer.e4m == freeplay.e4m)
    static let quad = (x: 30, y: 0, size: 150)   // Minimap-Quadrat in der 256er-Textur

    /// Anzeigename der Karte im FMS (freeplay -> Freeplay, multiplayer -> Mehrspieler, m07 -> Einsatz 7)
    var mapName: String { String(key.split(separator: "/").last ?? "") }
    var label: String {
        let n = mapName.lowercased()
        if n == "freeplay" { return aliases.contains("multiplayer") ? "Freeplay / Mehrspieler" : "Freeplay" }
        if n == "multiplayer" { return "Mehrspieler" }
        if let m = mission { return m }
        if n.hasPrefix("m"), let d = Int(n.dropFirst().prefix(while: \.isNumber)) {
            return "Einsatz \(d)" + String(n.dropFirst().drop(while: \.isNumber))
        }
        return mapName
    }

    /// Alle Karten der aktiven Mod (eigener Maps-Ordner), sonst des Grundspiels: Freeplay, Mehrspieler, dann Einsätze
    /// m01..m20; jeweils .dds (Minimap) + .e4m. Kampagnen-Übersicht, Tutorial und Demo-Karten nicht.
    /// Ergebnis je (Spiel, Mod) zwischengespeichert, bis sich ein Maps-Ordner ändert: die Liste wird aus SwiftUI-Ansichten bei jedem
    /// Neuzeichnen abgefragt, und der Abgleich byte-gleicher Karten liest die .e4m-Dateien ganz (machte Klicks im Launcher träge).
    nonisolated(unsafe) private static var cache: [String: (stamp: String, maps: [FMSMapSource])] = [:]
    private static let cacheLock = NSLock()
    static func locateAll(game: String, modFolder: String, modTitle: String?) -> [FMSMapSource] {
        let fm = FileManager.default
        var dirs = [game + "/Data/Maps"]; if !modFolder.isEmpty { dirs.insert(game + "/Mods/" + modFolder + "/Maps", at: 0) }
        let stamp = dirs.map { d -> String in
            let a = try? fm.attributesOfItem(atPath: d)
            return "\((a?[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0)"
        }.joined(separator: "|") + "|" + (modTitle ?? "")
        let ck = game + "|" + modFolder
        cacheLock.lock(); let hit = cache[ck]; cacheLock.unlock()
        if let hit, hit.stamp == stamp { return hit.maps }
        let maps = locateAllUncached(game: game, modFolder: modFolder, modTitle: modTitle)
        cacheLock.lock(); cache[ck] = (stamp, maps); cacheLock.unlock()
        return maps
    }
    private static func locateAllUncached(game: String, modFolder: String, modTitle: String?) -> [FMSMapSource] {
        let fm = FileManager.default
        var cands: [(String, String, String)] = []
        if !modFolder.isEmpty { cands.append((game + "/Mods/" + modFolder + "/Maps", modFolder, modTitle ?? modFolder)) }
        cands.append((game + "/Data/Maps", "base", "Grundspiel"))
        func rank(_ n: String) -> (Int, String) { n == "freeplay" ? (0, n) : n == "multiplayer" ? (1, n) : (2, n) }
        for (dir, pre, title) in cands {
            let files = (try? fm.contentsOfDirectory(atPath: dir)) ?? []
            let lower = Dictionary(files.map { ($0.lowercased(), $0) }, uniquingKeysWith: { a, _ in a })
            var names: [String] = []
            for (l, f) in lower where l.hasSuffix(".dds") {
                let n = String(l.dropLast(4))
                guard n == "freeplay" || n == "multiplayer" || (n.hasPrefix("m") && n.dropFirst().first?.isNumber == true) else { continue }
                guard lower[n + ".e4m"] != nil else { continue }
                names.append(String(f.dropLast(4)))
            }
            if names.isEmpty { continue }
            names.sort { rank($0.lowercased()) < rank($1.lowercased()) }
            let missions = campaignNames(dir + "/../Specs/campaign.xml")
            func path(_ n: String, _ ext: String) -> String { dir + "/" + (lower[n.lowercased() + ext] ?? n + ext) }
            var out: [FMSMapSource] = []
            for n in names {
                // byte-gleiche Karte (Gelände + Minimap) unter anderem Namen: keine zweite Karte im FMS, nur ein Alias
                if let i = out.firstIndex(where: { sameFile(path($0.mapName, ".e4m"), path(n, ".e4m")) && sameFile($0.dds, path(n, ".dds")) }) {
                    out[i].aliases.append(n.lowercased()); continue
                }
                out.append(FMSMapSource(key: pre + "/" + n, title: title, dds: path(n, ".dds"), half: Double((terrainSize(path(n, ".e4m")) ?? 513) - 1) * 32,
                                        mission: missions[n.lowercased()]))
            }
            return out
        }
        return []
    }

    /// Karte der aktiven Mod (sonst Grundspiel); nil, wenn kein Bild da ist
    static func locate(game: String, modFolder: String, modTitle: String?, map: String = "freeplay") -> FMSMapSource? {
        let fm = FileManager.default
        var cands: [(String, String, String)] = []   // (Ordner, Schluessel-Praefix, Titel)
        if !modFolder.isEmpty { cands.append((game + "/Mods/" + modFolder + "/Maps", modFolder, modTitle ?? modFolder)) }
        cands.append((game + "/Data/Maps", "base", "Grundspiel"))
        for (dir, pre, title) in cands {
            let dds = dir + "/" + map + ".dds", e4m = dir + "/" + map + ".e4m"
            guard fm.fileExists(atPath: dds) else { continue }
            let n = terrainSize(e4m) ?? 513
            return FMSMapSource(key: pre + "/" + map, title: title, dds: dds, half: Double(n - 1) * 32)
        }
        return nil
    }

    /// Kartenname -> Missionsname aus campaign.xml (<mission name="…" map="mod:Maps/m01.e4m" …/>); Namen, die wie ein
    /// Sprachschlüssel aussehen (nur Großbuchstaben/Ziffern, z. B. MISSION01 im Grundspiel), werden übergangen
    static func campaignNames(_ path: String) -> [String: String] {
        guard let t = TextIO.readFile(path) else { return [:] }
        var out: [String: String] = [:]
        let el = try! NSRegularExpression(pattern: "<mission\\b[^>]*>", options: [.caseInsensitive])
        func attr(_ s: String, _ a: String) -> String? {
            let r = try! NSRegularExpression(pattern: "\\b" + a + "\\s*=\\s*\"([^\"]*)\"", options: [.caseInsensitive])
            guard let m = r.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)), let g = Range(m.range(at: 1), in: s) else { return nil }
            return String(s[g])
        }
        for m in el.matches(in: t, range: NSRange(t.startIndex..., in: t)) {
            guard let r = Range(m.range, in: t) else { continue }
            let s = String(t[r])
            guard let name = attr(s, "name")?.trimmingCharacters(in: .whitespaces), !name.isEmpty,
                  name.range(of: "^[A-Z0-9_]+$", options: .regularExpression) == nil,
                  let map = attr(s, "map") else { continue }
            let file = (map.split(separator: "/").last.map(String.init) ?? map).lowercased()
            guard file.hasSuffix(".e4m") else { continue }
            out[String(file.dropLast(4))] = name
        }
        return out
    }

    /// true, wenn beide Dateien dieselbe Größe und denselben Inhalt haben (nur bei gleicher Größe wird gelesen)
    static func sameFile(_ a: String, _ b: String) -> Bool {
        let fm = FileManager.default
        guard a != b, let sa = (try? fm.attributesOfItem(atPath: a))?[.size] as? Int, let sb = (try? fm.attributesOfItem(atPath: b))?[.size] as? Int,
              sa == sb, sa > 0 else { return false }
        return fm.contentsEqual(atPath: a, andPath: b)
    }

    /// Hoehenkarten-Groesse aus dem .e4m-Kopf ("EM3M", Version, ..., N, N); Version 0x123: N bei 0x10, 0x124: bei 0x11
    static func terrainSize(_ path: String) -> Int? {
        guard let fh = FileHandle(forReadingAtPath: path) else { return nil }
        defer { try? fh.close() }
        let d = fh.readData(ofLength: 32)
        guard d.count == 32, d.prefix(4) == Data("EM3M".utf8) else { return nil }
        func u32(_ o: Int) -> Int { Int(d[o]) | Int(d[o + 1]) << 8 | Int(d[o + 2]) << 16 | Int(d[o + 3]) << 24 }
        for o in 0x0C...0x14 {
            let a = u32(o), b = u32(o + 4)
            if a == b, a >= 65, a <= 4097, (a - 1) & (a - 2) == 0 { return a }   // 2^k + 1
        }
        return nil
    }

    /// PNG des Minimap-Quadrats, 4x mit Lanczos hochskaliert und leicht nachgeschärft (600x600, die Webseite zeigt es
    /// höchstens so groß); Cache <dir>/<key>-hq.png; nil ohne ffmpeg
    func png(cacheDir: String, ffmpeg: String?) -> Data? {
        let fm = FileManager.default
        let out = cacheDir + "/" + key.replacingOccurrences(of: "/", with: "_") + "-hq.png"
        let srcM = (try? fm.attributesOfItem(atPath: dds)[.modificationDate] as? Date) ?? nil
        let outM = (try? fm.attributesOfItem(atPath: out)[.modificationDate] as? Date) ?? nil
        if let o = outM, let s = srcM, o >= s, let d = fm.contents(atPath: out) { return d }
        guard let ff = ffmpeg else { return nil }
        try? fm.createDirectory(atPath: cacheDir, withIntermediateDirectories: true)
        let tmp = out + ".tmp.png"
        try? fm.removeItem(atPath: tmp)
        let q = FMSMapSource.quad
        let p = Process()
        p.executableURL = URL(fileURLWithPath: ff)
        p.arguments = ["-v", "error", "-y", "-i", dds, "-vf", "crop=\(q.size):\(q.size):\(q.x):\(q.y),scale=\(q.size * 4):\(q.size * 4):flags=lanczos,unsharp=5:5:0.6", "-frames:v", "1", tmp]
        p.standardOutput = FileHandle.nullDevice; p.standardError = FileHandle.nullDevice; p.standardInput = FileHandle.nullDevice
        do { try p.run(); p.waitUntilExit() } catch { return nil }
        guard p.terminationStatus == 0 else { try? fm.removeItem(atPath: tmp); return nil }
        try? fm.removeItem(atPath: out)
        try? fm.moveItem(atPath: tmp, toPath: out)
        return fm.contents(atPath: out)
    }

    var infoJSON: [String: Any] {
        ["karte": key, "titel": title, "name": label, "bild": "karte.png", "welt": ["xmin": -half, "xmax": half, "ymin": -half, "ymax": half]]
    }
}

/// Eigene Marker je Karte in <EM4_USER>/fms-marker.json: {"BFEMP/freeplay": [{id,x,y,symbol,text,erstellt}]}
struct FMSMarkerStore {
    static let symbols = ["tuer", "radioaktiv", "gefahrgut", "zufahrt", "hydrant", "einsatzleitung", "bereitstellung", "sammelstelle",
                          "absperrung", "landeplatz", "wasser", "text", "linie", "flaeche"]
    /// Zeichnungen: Linie (2..200 Punkte) und Fläche (3..200), Farbe aus fester Liste; x/y = Mittelpunkt (Liste, Zentrieren)
    static let shapes: Set<String> = ["linie", "flaeche"]
    static let colors = ["rot", "gelb", "blau", "gruen", "weiss"]
    let path: String

    func loadAll() -> [String: [[String: Any]]] {
        guard let d = FileManager.default.contents(atPath: path),
              let o = try? JSONSerialization.jsonObject(with: d) as? [String: Any] else { return [:] }
        var r: [String: [[String: Any]]] = [:]
        for (k, v) in o { if let a = v as? [[String: Any]] { r[k] = a } }
        return r
    }
    func list(_ key: String) -> [[String: Any]] { key.hasPrefix("_") ? [] : loadAll()[key] ?? [] }
    /// Kartenschlüssel mit Markern (ohne die Verwaltungseinträge "_…")
    func keys() -> [String] { loadAll().keys.filter { !$0.hasPrefix("_") }.sorted() }
    /// gelöschte Marker je Karte (für den Abgleich: eine Löschung darf nicht von einem anderen FMS zurückkommen)
    static let deletedKey = "_geloescht"
    func deleted(_ key: String) -> [[String: Any]] { (loadAll()[FMSMarkerStore.deletedKey] ?? []).filter { ($0["karte"] as? String) == key } }

    /// einen Marker aus fremden Daten prüfen (Import, Abgleich): gleiche Regeln wie add, id bleibt erhalten
    static func sanitize(_ o: [String: Any], half: Double) -> [String: Any]? {
        let sym = (o["symbol"] as? String) ?? "text"
        guard symbols.contains(sym) else { return nil }
        var extra: [String: Any] = [:]
        var x = 0.0, y = 0.0
        if shapes.contains(sym) {
            guard let raw = o["punkte"] as? [Any], raw.count >= (sym == "linie" ? 2 : 3), raw.count <= 200 else { return nil }
            var pts: [[Int]] = []
            for p in raw {
                guard let a = p as? [Any], a.count == 2, let px = (a[0] as? NSNumber)?.doubleValue, let py = (a[1] as? NSNumber)?.doubleValue,
                      px.isFinite, py.isFinite, abs(px) <= half * 1.01, abs(py) <= half * 1.01 else { return nil }
                pts.append([Int(px.rounded()), Int(py.rounded())])
            }
            x = Double(pts.map { $0[0] }.reduce(0, +)) / Double(pts.count); y = Double(pts.map { $0[1] }.reduce(0, +)) / Double(pts.count)
            let f = (o["farbe"] as? String) ?? "rot"
            extra = ["punkte": pts, "farbe": colors.contains(f) ? f : "rot"]
        } else {
            guard let ox = (o["x"] as? NSNumber)?.doubleValue, let oy = (o["y"] as? NSNumber)?.doubleValue,
                  ox.isFinite, oy.isFinite, abs(ox) <= half * 1.01, abs(oy) <= half * 1.01 else { return nil }
            x = ox; y = oy
        }
        let text = String(((o["text"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines).prefix(120))
        if sym == "text" && text.isEmpty { return nil }
        let rawId = (o["id"] as? String) ?? ""
        let id = rawId.count >= 4 && rawId.count <= 36 && rawId.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") })
            ? rawId.lowercased() : String(UUID().uuidString.prefix(8).lowercased())
        let t = (o["erstellt"] as? NSNumber)?.intValue ?? Int(Date().timeIntervalSince1970)
        return ["id": id, "x": Int(x.rounded()), "y": Int(y.rounded()), "symbol": sym, "text": text, "erstellt": t].merging(extra) { a, _ in a }
    }

    /// Import einer Exportdatei (oder einer bloßen Liste): neue Marker anfügen, gleiche id = schon vorhanden; ersetzen = vorher alle weg
    func importMarkers(_ key: String, body: Data, half: Double, replace: Bool) -> Result<[String: Any], FMSMarkerError> {
        guard let o = try? JSONSerialization.jsonObject(with: body) else { return .failure(.init("keine gültige JSON-Datei")) }
        let arr: [[String: Any]]
        if let a = o as? [[String: Any]] { arr = a }
        else if let d = o as? [String: Any], let a = d["marker"] as? [[String: Any]] { arr = a }
        else { return .failure(.init("keine Marker in der Datei")) }
        var all = loadAll()
        var cur = replace ? [] : (all[key] ?? [])
        var ids = Set(cur.compactMap { $0["id"] as? String })
        var neu = 0, da = 0, bad = 0
        for m in arr {
            guard let v = FMSMarkerStore.sanitize(m, half: half) else { bad += 1; continue }
            let id = v["id"] as! String
            if ids.contains(id) { da += 1; continue }
            guard cur.count < 500 else { bad += 1; continue }
            cur.append(v); ids.insert(id); neu += 1
        }
        if replace, let old = all[key] {   // ersetzte Marker gelten als gelöscht (Abgleich)
            let now = Int(Date().timeIntervalSince1970)
            for m in old { if let id = m["id"] as? String, !ids.contains(id) { all[FMSMarkerStore.deletedKey, default: []].append(["karte": key, "id": id, "zeit": now]) } }
        }
        all[key] = cur.isEmpty ? nil : cur
        guard save(all) else { return .failure(.init("Marker-Datei nicht schreibbar")) }
        var r: [String: Any] = ["neu": neu, "vorhanden": da, "ungueltig": bad, "gesamt": cur.count]
        if let d = o as? [String: Any], let k = d["karte"] as? String, k != key { r["andere_karte"] = k }
        return .success(r)
    }

    /// Abgleich mit einem anderen FMS (Multiplayer): fremde Marker und Löschungen übernehmen; Ergebnis = eigener Stand danach.
    /// Marker werden nie geändert, nur angelegt/gelöscht – daher reicht Vereinigung minus Grabsteine.
    func merge(_ remote: [String: Any], halfFor: (String) -> Double?) -> [String: Any] {
        var all = loadAll()
        var changed = false
        var tomb = all[FMSMarkerStore.deletedKey] ?? []
        var dead = Set(tomb.compactMap { t -> String? in guard let k = t["karte"] as? String, let i = t["id"] as? String else { return nil }; return k + "|" + i })
        if let karten = remote["karten"] as? [String: Any] {
            for (key, v) in karten where !key.hasPrefix("_") {
                guard let half = halfFor(key), let d = v as? [String: Any] else { continue }
                for t in (d["geloescht"] as? [[String: Any]]) ?? [] {
                    guard let id = t["id"] as? String, !dead.contains(key + "|" + id) else { continue }
                    tomb.append(["karte": key, "id": id, "zeit": (t["zeit"] as? NSNumber)?.intValue ?? Int(Date().timeIntervalSince1970)])
                    dead.insert(key + "|" + id); changed = true
                    if let a = all[key], a.contains(where: { ($0["id"] as? String) == id }) { all[key] = a.filter { ($0["id"] as? String) != id } }
                }
                var cur = all[key] ?? []
                var ids = Set(cur.compactMap { $0["id"] as? String })
                for m in (d["marker"] as? [[String: Any]]) ?? [] {
                    guard let v = FMSMarkerStore.sanitize(m, half: half), let id = v["id"] as? String,
                          !ids.contains(id), !dead.contains(key + "|" + id), cur.count < 500 else { continue }
                    cur.append(v); ids.insert(id); changed = true
                }
                all[key] = cur.isEmpty ? nil : cur
            }
        }
        if tomb.count > 2000 { tomb = Array(tomb.suffix(2000)) }
        all[FMSMarkerStore.deletedKey] = tomb.isEmpty ? nil : tomb
        if changed { _ = save(all) }
        return syncState()
    }
    /// eigener Stand für den Abgleich: {"karten": {key: {"marker": [...], "geloescht": [...]}}}
    func syncState() -> [String: Any] {
        let all = loadAll()
        var k: [String: Any] = [:]
        for key in Set(all.keys.filter { !$0.hasPrefix("_") } + (all[FMSMarkerStore.deletedKey] ?? []).compactMap { $0["karte"] as? String }) {
            k[key] = ["marker": all[key] ?? [], "geloescht": (all[FMSMarkerStore.deletedKey] ?? []).filter { ($0["karte"] as? String) == key }]
        }
        return ["karten": k]
    }

    private func save(_ all: [String: [[String: Any]]]) -> Bool {
        guard let d = try? JSONSerialization.data(withJSONObject: all, options: [.prettyPrinted, .sortedKeys]) else { return false }
        let tmp = path + ".tmp"
        guard FileManager.default.createFile(atPath: tmp, contents: d) else { return false }
        return rename(tmp, path) == 0   // atomar
    }

    /// neuer Marker aus JSON {x, y, symbol, text}; Rueckgabe: der gespeicherte Marker oder Fehlertext
    func add(_ key: String, body: Data, half: Double) -> Result<[String: Any], FMSMarkerError> {
        guard var o = try? JSONSerialization.jsonObject(with: body) as? [String: Any] else { return .failure(.init("kein JSON")) }
        let sym = (o["symbol"] as? String) ?? "text"
        guard FMSMarkerStore.symbols.contains(sym) else { return .failure(.init("unbekanntes Symbol")) }
        let text = ((o["text"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if sym == "text" && text.isEmpty { return .failure(.init("Freitext-Marker braucht einen Text")) }
        o["id"] = nil; o["erstellt"] = nil   // neu: eigene id und Zeit
        guard let m = FMSMarkerStore.sanitize(o, half: half) else {
            return .failure(.init(FMSMarkerStore.shapes.contains(sym) ? "Zeichnung braucht 2 (Linie) bzw. 3 (Fläche) bis 200 Punkte auf der Karte"
                                                                      : "x/y fehlen oder liegen außerhalb der Karte"))
        }
        var all = loadAll()
        guard (all[key]?.count ?? 0) < 500 else { return .failure(.init("zu viele Marker auf dieser Karte (500)")) }
        all[key, default: []].append(m)
        return save(all) ? .success(m) : .failure(.init("Marker-Datei nicht schreibbar"))
    }
    func remove(_ key: String, id: String) -> Bool {
        var all = loadAll()
        guard let a = all[key], a.contains(where: { ($0["id"] as? String) == id }) else { return false }
        all[key] = a.filter { ($0["id"] as? String) != id }
        if all[key]?.isEmpty == true { all[key] = nil }
        all[FMSMarkerStore.deletedKey, default: []].append(["karte": key, "id": id, "zeit": Int(Date().timeIntervalSince1970)])
        return save(all)
    }
}
struct FMSMarkerError: Error { let text: String; init(_ t: String) { text = t } }
