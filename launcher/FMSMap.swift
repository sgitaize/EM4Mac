// FMSMap.swift - Karte im FMS (docs/FMS-KARTE.md): Minimap-Bild der Karte, Welt->Bild-Umrechnung, eigene Marker.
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
    static let quad = (x: 30, y: 0, size: 150)   // Minimap-Quadrat in der 256er-Textur

    /// Anzeigename der Karte im FMS (freeplay -> Freeplay, multiplayer -> Mehrspieler, m07 -> Einsatz 7)
    var mapName: String { String(key.split(separator: "/").last ?? "") }
    var label: String {
        let n = mapName.lowercased()
        if n == "freeplay" { return "Freeplay" }
        if n == "multiplayer" { return "Mehrspieler" }
        if n.hasPrefix("m"), let d = Int(n.dropFirst().prefix(while: \.isNumber)) {
            return "Einsatz \(d)" + String(n.dropFirst().drop(while: \.isNumber))
        }
        return mapName
    }

    /// Alle Karten der aktiven Mod (eigener Maps-Ordner), sonst des Grundspiels: Freeplay, Mehrspieler, dann Einsätze
    /// m01..m20; jeweils .dds (Minimap) + .e4m. Kampagnen-Übersicht, Tutorial und Demo-Karten nicht.
    static func locateAll(game: String, modFolder: String, modTitle: String?) -> [FMSMapSource] {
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
            return names.map { n in
                let e4m = dir + "/" + (lower[n.lowercased() + ".e4m"] ?? n + ".e4m")
                return FMSMapSource(key: pre + "/" + n, title: title, dds: dir + "/" + n + ".dds", half: Double((terrainSize(e4m) ?? 513) - 1) * 32)
            }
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
    static let symbols = ["tuer", "radioaktiv", "gefahrgut", "zufahrt", "hydrant", "text"]
    let path: String

    func loadAll() -> [String: [[String: Any]]] {
        guard let d = FileManager.default.contents(atPath: path),
              let o = try? JSONSerialization.jsonObject(with: d) as? [String: Any] else { return [:] }
        var r: [String: [[String: Any]]] = [:]
        for (k, v) in o { if let a = v as? [[String: Any]] { r[k] = a } }
        return r
    }
    func list(_ key: String) -> [[String: Any]] { loadAll()[key] ?? [] }

    private func save(_ all: [String: [[String: Any]]]) -> Bool {
        guard let d = try? JSONSerialization.data(withJSONObject: all, options: [.prettyPrinted, .sortedKeys]) else { return false }
        let tmp = path + ".tmp"
        guard FileManager.default.createFile(atPath: tmp, contents: d) else { return false }
        return rename(tmp, path) == 0   // atomar
    }

    /// neuer Marker aus JSON {x, y, symbol, text}; Rueckgabe: der gespeicherte Marker oder Fehlertext
    func add(_ key: String, body: Data, half: Double) -> Result<[String: Any], FMSMarkerError> {
        guard let o = try? JSONSerialization.jsonObject(with: body) as? [String: Any],
              let x = (o["x"] as? NSNumber)?.doubleValue, let y = (o["y"] as? NSNumber)?.doubleValue,
              x.isFinite, y.isFinite, abs(x) <= half * 1.01, abs(y) <= half * 1.01
        else { return .failure(.init("x/y fehlen oder liegen außerhalb der Karte")) }
        let sym = (o["symbol"] as? String) ?? "text"
        guard FMSMarkerStore.symbols.contains(sym) else { return .failure(.init("unbekanntes Symbol")) }
        let text = String(((o["text"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines).prefix(120))
        if sym == "text" && text.isEmpty { return .failure(.init("Freitext-Marker braucht einen Text")) }
        var all = loadAll()
        guard (all[key]?.count ?? 0) < 500 else { return .failure(.init("zu viele Marker auf dieser Karte (500)")) }
        let m: [String: Any] = ["id": UUID().uuidString.prefix(8).lowercased(), "x": Int(x.rounded()), "y": Int(y.rounded()),
                                "symbol": sym, "text": text, "erstellt": Int(Date().timeIntervalSince1970)]
        all[key, default: []].append(m)
        return save(all) ? .success(m) : .failure(.init("Marker-Datei nicht schreibbar"))
    }
    func remove(_ key: String, id: String) -> Bool {
        var all = loadAll()
        guard let a = all[key], a.contains(where: { ($0["id"] as? String) == id }) else { return false }
        all[key] = a.filter { ($0["id"] as? String) != id }
        if all[key]?.isEmpty == true { all[key] = nil }
        return save(all)
    }
}
struct FMSMarkerError: Error { let text: String; init(_ t: String) { text = t } }
