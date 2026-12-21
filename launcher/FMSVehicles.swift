// FMSVehicles.swift - Fahrzeugpositionen fuer die FMS-Karte.
// Das Spiel (src/fix_fmsvehicles.c) schreibt einmal pro Sekunde <EM4_USER>/fahrzeuge.txt:
//   # <unix-zeit>
//   <id> \t <x> \t <y> \t <z> \t <Name im Spiel>
//   # <anzahl>              (letzte Zeile: Datei vollstaendig)
// Die Mod baut ihre FMS-Logzeilen aus dem Namen im Spiel (BFEMP: "01-44-11" -> "Florian Bieberfelde 01.44.11 --2--",
// "PP_44_11" -> "Bieber 44.11"). Zuordnung daher ueber Gruppen aus Ziffern/Buchstaben (match).
import Foundation

struct FMSVehiclePos { var id: Int; var x: Double; var y: Double; var name: String }

/// Karte, die das Spiel gerade lädt (src/fix_fmskarte.c -> karte.txt, eine Zeile, z. B. "mod:Maps/freeplay.e4m")
struct FMSGameMapFile {
    let path: String
    private var lastMtime: Double = -1
    private(set) var name: String?              // "freeplay", "m07"; nil = keine Datei
    private(set) var changed = false
    init(path: String) { self.path = path }

    mutating func poll() {
        changed = false
        var st = stat()
        guard stat(path, &st) == 0 else {
            if name != nil { name = nil; changed = true }
            lastMtime = -1; return
        }
        let m = Double(st.st_mtimespec.tv_sec) + Double(st.st_mtimespec.tv_nsec) / 1e9
        guard m != lastMtime, let d = FileManager.default.contents(atPath: path) else { return }
        lastMtime = m
        let n = FMSGameMapFile.mapName(String(decoding: d, as: UTF8.self))
        if n != name { name = n; changed = true }
    }

    /// "mod:Maps/freeplay.e4m" -> "freeplay"; ohne .e4m nil
    static func mapName(_ s: String) -> String? {
        let line = s.split(whereSeparator: { $0 == "\n" || $0 == "\r" }).first.map(String.init) ?? ""
        let base = line.split(whereSeparator: { $0 == "/" || $0 == "\\" || $0 == ":" }).last.map(String.init) ?? ""
        guard base.lowercased().hasSuffix(".e4m"), base.count > 4 else { return nil }
        return String(base.dropLast(4)).lowercased()
    }
}

struct FMSVehicleFile {
    let path: String
    private var lastMtime: Double = -1
    private(set) var positions: [FMSVehiclePos] = []
    /// Täter (Spielzeile "!taeter <flieht 0/1>", src/fix_fmsvehicles.c), getrennt von den Fahrzeugen
    private(set) var suspects: [FMSVehiclePos] = []
    /// Opfer (Spielzeile "!opfer <1 verletzt | 2 bewusstlos | 3 tot>")
    private(set) var victims: [FMSVehiclePos] = []
    private(set) var stamp: Double = 0          // Zeit aus der ersten Zeile (vom Spiel)
    private(set) var changed = false
    init(path: String) { self.path = path }

    /// liest die Datei neu, wenn sie sich geaendert hat; unvollstaendige Datei = alter Stand bleibt
    mutating func poll() {
        changed = false
        var st = stat()
        guard stat(path, &st) == 0 else {
            if !positions.isEmpty || !suspects.isEmpty || !victims.isEmpty { positions = []; suspects = []; victims = []; changed = true }
            lastMtime = -1; return
        }
        let m = Double(st.st_mtimespec.tv_sec) + Double(st.st_mtimespec.tv_nsec) / 1e9
        guard m != lastMtime, let d = FileManager.default.contents(atPath: path) else { return }
        lastMtime = m
        if let p = FMSVehicleFile.parse(d) {
            positions = p.list.filter { !$0.name.hasPrefix("!") }; suspects = p.list.filter { $0.name.hasPrefix("!taeter") }
            victims = p.list.filter { $0.name.hasPrefix("!opfer") }
            stamp = p.stamp; changed = true
        }
    }

    static func parse(_ d: Data) -> (stamp: Double, list: [FMSVehiclePos])? {
        let lines = FileTail.splitLines(d)
        guard let first = lines.first, first.hasPrefix("# "), let last = lines.last, last.hasPrefix("# "),
              lines.count >= 2, let n = Int(last.dropFirst(2).trimmingCharacters(in: .whitespaces)), n == lines.count - 2
        else { return nil }
        let stamp = Double(first.dropFirst(2).trimmingCharacters(in: .whitespaces)) ?? 0
        var out: [FMSVehiclePos] = []
        for l in lines.dropFirst().dropLast() {
            let f = l.split(separator: "\t", maxSplits: 4, omittingEmptySubsequences: false)
            guard f.count == 5, let id = Int(f[0]), let x = Double(f[1]), let y = Double(f[2]), x.isFinite, y.isFinite else { continue }
            out.append(FMSVehiclePos(id: id, x: x, y: y, name: String(f[4])))
        }
        return (stamp, out)
    }

    /// Gruppen aus Buchstaben/Ziffern, klein: "PP_10_01" -> ["pp","10","01"], "10.01" -> ["10","01"]
    static func groups<S: StringProtocol>(_ s: S) -> [String] {
        s.lowercased().split(whereSeparator: { !($0.isLetter || $0.isNumber) }).map(String.init)
    }

    /// Log-Name (Schluessel der FMS-Fahrzeugliste) je Spielname; nicht zuordenbare Fahrzeuge fehlen.
    /// Gleich, wenn die Gruppen des letzten Worts im Log-Namen den Gruppen des Spielnamens entsprechen; vorn duerfen
    /// beim Spielnamen nur reine Buchstabengruppen wegfallen ("PP_10_01" = "Bieber 10.01", aber "01_10_01" != "Bieber 10.01").
    static func match(logKeys: [String], positions: [FMSVehiclePos]) -> [String: FMSVehiclePos] {
        var byToken: [String: [String]] = [:]
        for k in logKeys {
            guard let w = k.split(separator: " ").last else { continue }
            let g = groups(w)
            if g.count >= 2 || (g.count == 1 && g[0].count >= 3) { byToken[g.joined(separator: "|"), default: []].append(k) }
        }
        // je Log-Name die Zuordnung mit den wenigsten weggelassenen Gruppen; Gleichstand = unklar, keine Position
        var best: [String: (rank: Int, pos: FMSVehiclePos?)] = [:]
        for p in positions {
            var g = groups(p.name), rank = 0
            while !g.isEmpty {
                if let ks = byToken[g.joined(separator: "|")] {
                    if ks.count == 1 {
                        let k = ks[0]
                        if let b = best[k] { if rank < b.rank { best[k] = (rank, p) } else if rank == b.rank { best[k] = (rank, nil) } }
                        else { best[k] = (rank, p) }
                    }
                    break
                }
                guard g.count > 1, g[0].allSatisfy({ $0.isLetter }) else { break }
                g.removeFirst(); rank += 1
            }
        }
        var out: [String: FMSVehiclePos] = [:]
        for (k, b) in best { if let p = b.pos { out[k] = p } }
        return out
    }

    /// launcher --fmsvehicles-test <config.json> <fahrzeuge.txt>: Zuordnung ausgeben (ohne Fenster)
    static func cli(_ args: [String]) -> Never {
        guard let i = args.firstIndex(of: "--fmsvehicles-test"), i + 2 < args.count,
              let c = FileManager.default.contents(atPath: args[i + 1]), let f = FileManager.default.contents(atPath: args[i + 2])
        else { print("Aufruf: launcher --fmsvehicles-test <config.json> <fahrzeuge.txt>"); exit(2) }
        let cfg = FMSServer.parseConfig(c)
        let keys = cfg.groups.flatMap { g in (cfg.items[g] ?? []).compactMap { $0["log"] } }
        guard let p = parse(f) else { print("fahrzeuge.txt unvollständig"); exit(1) }
        let m = match(logKeys: keys, positions: p.list)
        for k in keys where m[k] != nil { let v = m[k]!; print("\(k)\t<- \(v.name)\t\(Int(v.x))\t\(Int(v.y))") }
        print("\(m.count) von \(p.list.count) Fahrzeugen zugeordnet, \(keys.count) im FMS")
        exit(0)
    }
}
