// Support.swift - Pfade, Kit-Ort, Hash-Listen, Systemprüfungen, Prozessstart (eigene Prozessgruppe)
import Foundation
import CryptoKit
import Darwin

enum Paths {
    static let env = ProcessInfo.processInfo.environment
    static let home = FileManager.default.homeDirectoryForCurrentUser
    static let appName = "EM4Mac.app"
    static let defaultGame = home.appendingPathComponent("Games/Emergency4")
    static let logDir = env["EM4_SETUP_LOGDIR"].map { URL(fileURLWithPath: $0) } ?? home.appendingPathComponent("Library/Logs/em4-recomp")
    static let logFile = logDir.appendingPathComponent("setup.log")
    static let userData = home.appendingPathComponent("Library/Application Support/em4-recomp")

    /// Kit: Umgebungsvariable (Test) oder Contents/Resources/kit
    static var kit: URL {
        if let k = env["EM4_SETUP_KIT"], !k.isEmpty { return URL(fileURLWithPath: k) }
        return URL(fileURLWithPath: (Bundle.main.resourcePath ?? ".") + "/kit")
    }
    static var buildScript: URL { kit.appendingPathComponent("build.sh") }
    /// Prüfsummen des Original-Data-Ordners (Testhilfe EM4_SETUP_DATALIST, sonst kit/data-original.tsv)
    static var dataList: URL {
        if let d = env["EM4_SETUP_DATALIST"], !d.isEmpty { return URL(fileURLWithPath: d) }
        return kit.appendingPathComponent("data-original.tsv")
    }
    static var dataCheckFile: URL { logDir.appendingPathComponent("data-check.txt") }
    /// Testhilfe: anderes Zielverzeichnis erzwingen
    static var systemApplications: URL { URL(fileURLWithPath: env["EM4_SETUP_APPS"] ?? "/Applications") }
    static var userApplications: URL { URL(fileURLWithPath: env["EM4_SETUP_USER_APPS"] ?? home.appendingPathComponent("Applications").path) }
    /// Alte App (bis 12/2026): „Emergency 4 Bieberfelde (nativ).app“, Bundle-ID de.simon.em4-recomp. Daten im Benutzerordner gemeinsam.
    static let oldAppPrefix = "Emergency 4 Bieberfelde"
    static func oldApps() -> [URL] {
        var out: [URL] = []
        for d in [systemApplications, userApplications] {
            for n in ((try? FileManager.default.contentsOfDirectory(atPath: d.path)) ?? []).sorted() where n.hasSuffix(".app") && n.hasPrefix(oldAppPrefix) {
                let u = d.appendingPathComponent(n)
                let id = (NSDictionary(contentsOfFile: u.path + "/Contents/Info.plist")?["CFBundleIdentifier"] as? String) ?? "de.simon.em4-recomp"
                if id.hasPrefix("de.simon.em4-recomp") { out.append(u) }
            }
        }
        return out
    }
}

struct HashEntry: Identifiable, Hashable {
    let sha: String
    let file: String
    var id: String { file }
}

func parseHashList(_ url: URL) -> [HashEntry] {
    guard let s = try? String(contentsOf: url, encoding: .utf8) else { return [] }
    return s.split(separator: "\n").compactMap { line in
        let t = line.trimmingCharacters(in: .whitespaces)
        if t.isEmpty || t.hasPrefix("#") { return nil }
        let p = t.split(separator: " ", maxSplits: 1, omittingEmptySubsequences: true)
        guard p.count == 2 else { return nil }
        return HashEntry(sha: p[0].lowercased(), file: p[1].trimmingCharacters(in: .whitespaces))
    }
}

/// SHA256 gestreamt (1 MiB-Blöcke), nicht auf dem Hauptthread aufrufen
func sha256(of url: URL) -> String? {
    guard let h = try? FileHandle(forReadingFrom: url) else { return nil }
    defer { try? h.close() }
    var hasher = SHA256()
    while true {
        let chunk = autoreleasepool { (try? h.read(upToCount: 1 << 20)) ?? nil }
        guard let c = chunk, !c.isEmpty else { break }
        hasher.update(data: c)
    }
    return hasher.finalize().map { String(format: "%02x", $0) }.joined()
}

/// Code-Hash der Em4.exe wie installer/kit/em4_codehash.py: sha256 über ImageBase, Einsprung und Lage + Rohbytes von
/// .text/.rdata/.data. Dateikopf (4-GB-Flag, Prüfsumme) und Ressourcen zählen nicht – gleicher Code ⇒ gleicher Lift.
func codeHash(of url: URL) -> String? {
    guard let d = try? Data(contentsOf: url), d.count > 0x40, d[0] == 0x4D, d[1] == 0x5A else { return nil }
    let b = [UInt8](d)
    func u16(_ o: Int) -> Int? { o + 2 <= b.count ? Int(b[o]) | Int(b[o + 1]) << 8 : nil }
    func u32(_ o: Int) -> UInt32? { o + 4 <= b.count ? UInt32(b[o]) | UInt32(b[o + 1]) << 8 | UInt32(b[o + 2]) << 16 | UInt32(b[o + 3]) << 24 : nil }
    func le(_ v: UInt32) -> [UInt8] { [UInt8(v & 0xff), UInt8(v >> 8 & 0xff), UInt8(v >> 16 & 0xff), UInt8(v >> 24 & 0xff)] }
    guard let peU = u32(0x3C) else { return nil }
    let pe = Int(peU)
    guard pe + 24 < b.count, b[pe] == 0x50, b[pe + 1] == 0x45, b[pe + 2] == 0, b[pe + 3] == 0,
          let nsec = u16(pe + 6), let optSize = u16(pe + 20) else { return nil }
    let opt = pe + 24
    guard u16(opt) == 0x10B, let entry = u32(opt + 16), let base = u32(opt + 28) else { return nil }
    var secs: [String: (va: UInt32, vsize: UInt32, rsize: UInt32, raw: UInt32)] = [:]
    for i in 0..<nsec {
        let o = opt + optSize + 40 * i
        guard o + 40 <= b.count, let vs = u32(o + 8), let va = u32(o + 12), let rs = u32(o + 16), let raw = u32(o + 20) else { return nil }
        let name = String(decoding: b[o..<o + 8].prefix { $0 != 0 }, as: UTF8.self)
        secs[name] = (va, vs, rs, raw)
    }
    var h = SHA256()
    h.update(data: Data(le(base) + le(entry)))
    for n in [".text", ".rdata", ".data"] {
        guard let s = secs[n], Int(s.raw) + Int(s.rsize) <= b.count else { return nil }
        h.update(data: Data(Array(n.utf8) + [0] + le(s.va) + le(s.vsize) + le(s.rsize)))
        h.update(data: d.subdata(in: Int(s.raw)..<Int(s.raw) + Int(s.rsize)))
    }
    return h.finalize().map { String(format: "%02x", $0) }.joined()
}

/// Ergebnis von adoptEm4Exe (Setup-Dialog „Em4.exe nicht erkannt“ › „Ich habe die Datei schon“)
enum ExeAdoptResult: Equatable {
    case alreadyOK                  // Em4.exe im Spielordner ist schon 1.3f – nichts geändert
    case replaced(backup: String?)  // ausgetauscht; alte Em4.exe liegt unter diesem Namen (nil: es gab keine / identische Kopie existierte)
    case notPE                      // Datei ist kein Windows-Programm (MZ fehlt) – nichts angefasst
    case wrongCode                  // Windows-Programm, aber nicht die Em4.exe 1.3f – nichts angefasst
    case failed(String)             // Dateifehler; Spielordner so weit möglich wiederhergestellt
}

/// Eine vom Nutzer selbst bereitgestellte Datei als Em4.exe in den Spielordner legen. Lädt nichts herunter und liefert nichts
/// mit – arbeitet nur mit der lokal ausgewählten Datei. Reihenfolge: Ziel schon 1.3f ⇒ nichts tun; Quelle prüfen (MZ + Code-Hash
/// der 1.3f), sonst nichts anfassen; alte Em4.exe sichern: Em4-backup.exe, aber eine vorhandene Em4-backup.exe nie überschreiben
/// (dann Em4-backup-<Zeit>.exe; ist die alte mit Em4-backup.exe identisch, genügt die vorhandene Sicherung); Quelle kopieren.
func adoptEm4Exe(source: URL, gameDir: URL, fileHashes: Set<String>, codeHashes: Set<String>, now: Date = Date()) -> ExeAdoptResult {
    let fm = FileManager.default
    let exe = gameDir.appendingPathComponent("Em4.exe")
    func is13f(_ u: URL) -> Bool {
        if let h = sha256(of: u), fileHashes.contains(h) { return true }
        if let c = codeHash(of: u), codeHashes.contains(c) { return true }
        return false
    }
    if fm.fileExists(atPath: exe.path), is13f(exe) { return .alreadyOK }
    guard let fh = try? FileHandle(forReadingFrom: source) else { return .failed("Datei nicht lesbar: \(source.path)") }
    let head = (try? fh.read(upToCount: 2)) ?? nil
    try? fh.close()
    guard head == Data([0x4D, 0x5A]) else { return .notPE }
    guard is13f(source) else { return .wrongCode }

    var backupName: String?
    if fm.fileExists(atPath: exe.path) {
        let bak = gameDir.appendingPathComponent("Em4-backup.exe")
        do {
            if !fm.fileExists(atPath: bak.path) {
                try fm.moveItem(at: exe, to: bak); backupName = bak.lastPathComponent
            } else if sha256(of: exe) != nil, sha256(of: exe) == sha256(of: bak) {
                try fm.removeItem(at: exe)                       // identische Sicherung existiert schon
            } else {
                let f = DateFormatter(); f.dateFormat = "yyyyMMdd-HHmmss"; f.locale = Locale(identifier: "en_US_POSIX")
                var alt = gameDir.appendingPathComponent("Em4-backup-\(f.string(from: now)).exe"); var n = 2
                while fm.fileExists(atPath: alt.path) { alt = gameDir.appendingPathComponent("Em4-backup-\(f.string(from: now))-\(n).exe"); n += 1 }
                try fm.moveItem(at: exe, to: alt); backupName = alt.lastPathComponent
            }
        } catch { return .failed("Sicherung der alten Em4.exe fehlgeschlagen: \(error.localizedDescription)") }
    }
    // erst in eine Hilfsdatei im Spielordner kopieren, dann umbenennen – nie eine halbe Em4.exe
    let tmp = gameDir.appendingPathComponent(".Em4.exe.em4mac-neu")
    do {
        try? fm.removeItem(at: tmp)
        try fm.copyItem(at: source, to: tmp)
        try fm.moveItem(at: tmp, to: exe)
    } catch {
        try? fm.removeItem(at: tmp)
        if !fm.fileExists(atPath: exe.path) {
            if let b = backupName { try? fm.moveItem(at: gameDir.appendingPathComponent(b), to: exe) }
            else if fm.fileExists(atPath: gameDir.appendingPathComponent("Em4-backup.exe").path) {
                try? fm.copyItem(at: gameDir.appendingPathComponent("Em4-backup.exe"), to: exe)   // identische Sicherung zurück
            }
        }
        return .failed("Kopieren fehlgeschlagen: \(error.localizedDescription)")
    }
    return .replaced(backup: backupName)
}

// MARK: - Spielordner-Prüfung

enum FileState: Equatable { case pending, checking, ok, missing, wrong, steam }

struct FileCheck: Identifiable {
    let entry: HashEntry
    var state: FileState = .pending
    var id: String { entry.file }
}

// MARK: - Systemprüfung

enum Level { case ok, warn, fail, pending }

struct Req: Identifiable {
    let id: String
    let title: String
    var level: Level
    var detail: String
}

enum Sys {
    static var isAppleSilicon: Bool {
        var v: Int32 = 0; var n = MemoryLayout<Int32>.size
        return sysctlbyname("hw.optional.arm64", &v, &n, nil, 0) == 0 && v == 1
    }
    static var ramGB: Double { Double(ProcessInfo.processInfo.physicalMemory) / 1_073_741_824 }
    static func freeGB(at url: URL) -> Double {
        let keys: Set<URLResourceKey> = [.volumeAvailableCapacityForImportantUsageKey]
        if let v = try? url.resourceValues(forKeys: keys), let c = v.volumeAvailableCapacityForImportantUsage {
            return Double(c) / 1_073_741_824
        }
        return 0
    }
    @discardableResult
    static func run(_ path: String, _ args: [String]) -> (Int32, String) {
        let p = Process(); p.executableURL = URL(fileURLWithPath: path); p.arguments = args
        let out = Pipe(); p.standardOutput = out; p.standardError = Pipe()
        do { try p.run() } catch { return (-1, "") }
        let data = out.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return (p.terminationStatus, String(data: data, encoding: .utf8) ?? "")
    }
    static var commandLineToolsOK: Bool {
        let (s1, o1) = run("/usr/bin/xcode-select", ["-p"])
        guard s1 == 0, !o1.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
        let (s2, _) = run("/usr/bin/xcrun", ["--find", "clang"])
        return s2 == 0
    }
    static func ago(_ s: TimeInterval) -> String {
        let t = Int(s.rounded())
        if t >= 3600 { return String(format: "%d:%02d:%02d h", t / 3600, (t / 60) % 60, t % 60) }
        return String(format: "%d:%02d min", t / 60, t % 60)
    }
    static func rough(_ s: TimeInterval) -> String {
        let m = Int((s / 60).rounded(.up))
        if m < 1 { return "weniger als eine Minute" }
        if m == 1 { return "etwa 1 Minute" }
        return "etwa \(m) Minuten"
    }
}

// MARK: - Prozess in eigener Prozessgruppe (zum sauberen Abbrechen samt Kindern)

final class GroupProcess {
    private(set) var pid: pid_t = 0
    private var readFD: Int32 = -1
    var onOutput: ((String) -> Void)?
    var onExit: ((Int32) -> Void)?

    func start(_ exe: String, args: [String], env: [String: String]) throws {
        var fds: [Int32] = [0, 0]
        guard pipe(&fds) == 0 else { throw NSError(domain: "pipe", code: Int(errno)) }
        var fa: posix_spawn_file_actions_t? = nil
        posix_spawn_file_actions_init(&fa)
        posix_spawn_file_actions_adddup2(&fa, fds[1], 1)
        posix_spawn_file_actions_adddup2(&fa, fds[1], 2)
        posix_spawn_file_actions_addclose(&fa, fds[0])
        posix_spawn_file_actions_addclose(&fa, fds[1])
        posix_spawn_file_actions_addopen(&fa, 0, "/dev/null", O_RDONLY, 0)
        var at: posix_spawnattr_t? = nil
        posix_spawnattr_init(&at)
        posix_spawnattr_setflags(&at, Int16(POSIX_SPAWN_SETPGROUP))
        posix_spawnattr_setpgroup(&at, 0)
        let argv = ([exe] + args).map { strdup($0) } + [nil]
        let envp = env.map { strdup("\($0.key)=\($0.value)") } + [nil]
        defer { argv.forEach { free($0) }; envp.forEach { free($0) } }
        var p: pid_t = 0
        let rc = posix_spawn(&p, exe, &fa, &at, argv, envp)
        posix_spawn_file_actions_destroy(&fa); posix_spawnattr_destroy(&at)
        close(fds[1])
        guard rc == 0 else { close(fds[0]); throw NSError(domain: "spawn", code: Int(rc)) }
        pid = p; readFD = fds[0]
        let fd = readFD
        let drained = DispatchSemaphore(value: 0)
        // Warten auf das Prozessende unabhängig von der Pipe (Hintergrundkinder halten sie evtl. offen)
        Thread.detachNewThread { [weak self] in
            var status: Int32 = 0
            waitpid(p, &status, 0)
            _ = drained.wait(timeout: .now() + 1.5)
            killpg(p, SIGKILL)   // übrig gebliebene Kinder aufräumen
            let code: Int32 = (status & 0x7f) == 0 ? (status >> 8) & 0xff : 128 + (status & 0x7f)
            self?.onExit?(code)
        }
        Thread.detachNewThread { [weak self] in
            var buf = [UInt8](repeating: 0, count: 65536)
            var pending = Data()
            while true {
                let n = read(fd, &buf, buf.count)
                if n <= 0 { break }
                pending.append(buf, count: n)
                // nur vollständige UTF-8-Zeilen weitergeben
                while let nl = pending.firstIndex(of: 10) {
                    let line = pending[pending.startIndex..<nl]
                    pending.removeSubrange(pending.startIndex...nl)
                    self?.onOutput?(String(decoding: line, as: UTF8.self))
                }
            }
            if !pending.isEmpty { self?.onOutput?(String(decoding: pending, as: UTF8.self)) }
            close(fd)
            drained.signal()
        }
    }

    /// Ganze Prozessgruppe beenden: erst SIGTERM, nach 4 s SIGKILL
    func terminateGroup() {
        guard pid > 0 else { return }
        let g = pid
        killpg(g, SIGTERM)
        DispatchQueue.global().asyncAfter(deadline: .now() + 4) { killpg(g, SIGKILL) }
    }
}

// MARK: - Data-Prüfung (Originalzustand des Data-Ordners, nur Hinweis, nie überschreiben)

/// Zeile aus data-original.tsv (Kit; Quelle tools/data/em4-original.tsv): Pfad<TAB>Bytes<TAB>sha256, nur Data/…
struct DataEntry { let path: String; let size: Int64; let sha: String }

func parseDataList(_ url: URL) -> [DataEntry] {
    guard let s = try? String(contentsOf: url, encoding: .utf8) else { return [] }
    // isNewline: die Liste vom Windows-PC hat CRLF, und "\r\n" ist in Swift *ein* Zeichen (split("\n") trennt dann nicht)
    return s.split(whereSeparator: \.isNewline).compactMap { line in
        if line.hasPrefix("#") { return nil }
        let p = line.split(separator: "\t", omittingEmptySubsequences: false)
        guard p.count == 3, p[0].hasPrefix("Data/"), let n = Int64(p[1]) else { return nil }
        return DataEntry(path: String(p[0]), size: n, sha: p[2].trimmingCharacters(in: .whitespacesAndNewlines).lowercased())
    }
}

struct DataReport {
    var total = 0
    var changed: [String] = []
    var missing: [String] = []
    var extra: [String] = []
    /// Mod-Ordner (Mods/<x>/1_DATA_FILES), deren Dateien inhaltsgleich in Data liegen → Anzahl
    var byMod: [String: Int] = [:]
    var seconds: Double = 0
    var isOriginal: Bool { changed.isEmpty && missing.isEmpty && extra.isEmpty }
    /// Englische Sprachversion (z. B. SteamCMD ohne „language german“): deutsche Sprachdateien fehlen, englische sind da
    var isEnglishVersion: Bool {
        missing.filter { $0.lowercased().hasPrefix("data/lang/de/") }.count > 500
            && extra.contains { $0.lowercased().hasPrefix("data/lang/en/") }
    }
    var mods: [String] { byMod.sorted { $0.value > $1.value || ($0.value == $1.value && $0.key < $1.key) }.map { $0.key } }
    var summary: String {
        if isEnglishVersion { return "englische Sprachversion" }
        var p: [String] = []
        if !changed.isEmpty { p.append("\(changed.count) verändert") }
        if !missing.isEmpty { p.append("\(missing.count) fehlen") }
        if !extra.isEmpty { p.append("\(extra.count) zusätzlich") }
        return p.joined(separator: ", ")
    }
    /// Ausführliche Liste (für data-check.txt und die Testhilfe)
    func listing(game: URL) -> String {
        var s = "Data-Prüfung \(game.path): \(total) Original-Dateien, \(isOriginal ? "Originalzustand" : summary)\n"
        if !byMod.isEmpty { s += "aus Mods: " + mods.map { "\($0) (\(byMod[$0]!))" }.joined(separator: ", ") + "\n" }
        for f in changed { s += "verändert\t\(f)\n" }
        for f in missing { s += "fehlt\t\(f)\n" }
        for f in extra { s += "zusätzlich\t\(f)\n" }
        return s
    }
}

/// Prüft <game>/Data gegen die Liste: Größe, dann sha256 (parallel). Zusätzliche Dateien in Data zählen mit (ohne
/// .DS_Store/Thumbs.db/desktop.ini/._* und Data/Save/). Veränderte/zusätzliche Dateien, die inhaltsgleich in Mods/<x>/1_DATA_FILES liegen,
/// werden der Mod zugeordnet (Hinweis „vermutlich vom Installer von <x>“). Nicht auf dem Hauptthread aufrufen.
func checkDataFolder(game: URL, list: [DataEntry], progress: ((Int) -> Void)? = nil) -> DataReport {
    let t0 = Date()
    let fm = FileManager.default
    let lock = NSLock()
    var changed: [String] = [], missing: [String] = [], done = 0
    var actual: [String: String] = [:]   // Pfad → sha256 der veränderten Dateien (für die Mod-Zuordnung)
    let n = list.count
    let chunks = max(1, min(n, ProcessInfo.processInfo.activeProcessorCount * 4))
    DispatchQueue.concurrentPerform(iterations: chunks) { c in
        var i = c
        while i < n {
            let e = list[i]
            let url = game.appendingPathComponent(e.path)
            var miss = false, bad = false, h: String?
            if let a = try? fm.attributesOfItem(atPath: url.path), (a[.type] as? FileAttributeType) == .typeRegular {
                let size = (a[.size] as? NSNumber)?.int64Value ?? -1
                h = sha256(of: url)
                bad = size != e.size || h != e.sha
            } else { miss = true }
            lock.lock()
            if miss { missing.append(e.path) } else if bad { changed.append(e.path); actual[e.path] = h }
            done += 1
            let d = done
            lock.unlock()
            if d % 400 == 0 { progress?(d) }
            i += chunks
        }
    }
    var r = DataReport()
    r.total = n
    r.changed = changed.sorted(); r.missing = missing.sorted()
    // zusätzliche Dateien (Vergleich ohne Groß-/Kleinschreibung wie unter Windows)
    let known = Set(list.map { $0.path.lowercased() })
    let dataDir = game.appendingPathComponent("Data")
    if let en = fm.enumerator(at: dataDir, includingPropertiesForKeys: [.isRegularFileKey], options: []) {
        let base = dataDir.resolvingSymlinksInPath().path
        for case let u as URL in en {
            guard (try? u.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true else { continue }
            let name = u.lastPathComponent
            if name == ".DS_Store" || name == "Thumbs.db" || name.lowercased() == "desktop.ini" || name.hasPrefix("._") { continue }
            let full = u.resolvingSymlinksInPath().path
            guard full.hasPrefix(base + "/") else { continue }
            let rel = "Data/" + full.dropFirst(base.count + 1)
            let low = rel.lowercased()
            if low.hasPrefix("data/save/") { continue }   // Spielstände/Highscores des Nutzers, nicht in der Liste
            if !known.contains(low) { r.extra.append(rel) }
        }
    }
    r.extra.sort()
    // Zuordnung zu Mods mit 1_DATA_FILES (BFEMP-Installer-Konvention)
    let modsDir = game.appendingPathComponent("Mods")
    let mods = ((try? fm.contentsOfDirectory(atPath: modsDir.path)) ?? []).sorted().filter {
        var d: ObjCBool = false
        return fm.fileExists(atPath: modsDir.appendingPathComponent($0).appendingPathComponent("1_DATA_FILES").path, isDirectory: &d) && d.boolValue
    }
    if !mods.isEmpty {
        for f in r.changed + r.extra {
            guard let mine = actual[f] ?? sha256(of: game.appendingPathComponent(f)) else { continue }
            let sub = String(f.dropFirst("Data/".count))
            for m in mods {
                let u = modsDir.appendingPathComponent(m).appendingPathComponent("1_DATA_FILES").appendingPathComponent(sub)
                if fm.fileExists(atPath: u.path), sha256(of: u) == mine { r.byMod[m, default: 0] += 1; break }
            }
        }
    }
    r.seconds = Date().timeIntervalSince(t0)
    return r
}
