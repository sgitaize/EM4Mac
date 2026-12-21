// Support.swift - Pfade, Einstellungsdatei, UTF-16-Textdateien, XML-Wertersetzung.
import Foundation

enum Paths {
    static let env = ProcessInfo.processInfo.environment
    static let home = NSHomeDirectory()
    /// Spielordner: EM4_GAME, sonst der vom Installer gewaehlte (<user>/game-path), sonst ~/Games/Emergency4
    static var game: String {
        if let g = env["EM4_GAME"], !g.isEmpty { return g }
        if let s = try? String(contentsOfFile: user + "/game-path", encoding: .utf8),
           let g = s.split(whereSeparator: \.isNewline).first, !g.isEmpty { return String(g) }
        return home + "/Games/Emergency4"
    }
    static var user: String { env["EM4_USER"].flatMap { $0.isEmpty ? nil : $0 } ?? home + "/Library/Application Support/em4-recomp" }
    static var logs: String { env["EM4_LOGDIR"].flatMap { $0.isEmpty ? nil : $0 } ?? home + "/Library/Logs/em4-recomp" }
    /// Name des Spiel-Logs ohne .log: Info.plist EM4LogName (Test-App: "em4-test"), sonst "em4"
    static var logName: String { (Bundle.main.object(forInfoDictionaryKey: "EM4LogName") as? String).flatMap { $0.isEmpty ? nil : $0 } ?? "em4" }
    /// Version der App (CFBundleShortVersionString): "0.3.0" bei Releases, sonst der Git-Kurzhash des Binarys (Entwicklerstand)
    static var appVersion: String { Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "dev" }
    /// Build (CFBundleVersion): "<hash> <datum>"
    static var buildInfo: (hash: String, date: String) {
        let full = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? ""
        let parts = full.split(separator: " ")
        return (parts.first.map(String.init) ?? "", parts.dropFirst().joined(separator: " "))
    }
    /// "EM4Mac 0.3.0 (9ce66dd) · 21.11.2026" bzw. "EM4Mac 9ce66dd · 21.11.2026" (tools/make_app.sh)
    static var versionText: String {
        let sv = appVersion, b = buildInfo
        let hash = b.hash.isEmpty || b.hash == sv ? "" : " (\(b.hash))"
        return "EM4Mac " + sv + hash + (b.date.isEmpty ? "" : " · " + b.date)
    }
    /// Cache des Launchers (Update-Downloads): ~/Library/Caches/em4-recomp
    static var cache: String { home + "/Library/Caches/em4-recomp" }
    static var logFile: String { logs + "/" + logName + ".log" }
    static var assets: String { user + "/launcher-assets" }
    static var launcherJSON: String { user + "/launcher.json" }
    /// Mod fuers Spiel: EM4_MOD aus der Umgebung (leer = Grundspiel), sonst Einstellung "mod" in launcher.json (leer = Grundspiel).
    static var mod: String { env["EM4_MOD"] ?? LauncherConfig.load().mod }
    /// Aufgeloeste aktive Mod (Profil, Rueckfaelle); fuer die Oberflaeche besser Model.activeMod
    static var activeMod: ResolvedMod { Mods.resolve(mod) }
    static var specsRel: String? { activeMod.specsRel }
    static var specsOriginal: String { specsRel.map { game + "/" + $0 } ?? "" }
    static var specsOverlay: String { specsRel.map { user + "/" + $0 } ?? "" }
    /// Multiplayer-Einsatzdatei der aktiven Mod (Original im Spielordner, Overlay im Benutzerordner)
    static var specsMPOriginal: String { activeMod.specsMPRel.map { game + "/" + $0 } ?? "" }
    static var specsMPOverlay: String { activeMod.specsMPRel.map { user + "/" + $0 } ?? "" }
    static var fmsConfig: String? { activeMod.fmsConfig }
    static var gameLogfile: String { user + "/logfile.txt" }
    /// offene Einsaetze, vom Spiel geschrieben (src/fix_fmsevents.c)
    static var fmsEvents: String { user + "/einsaetze.txt" }
    /// Fahrzeugpositionen, vom Spiel einmal pro Sekunde geschrieben (src/fix_fmsvehicles.c)
    static var fmsVehicles: String { user + "/fahrzeuge.txt" }
    static var fmsGameMap: String { user + "/karte.txt" }
    /// Sprachtabellen fuer Einsatztexte: Spiel, dann Mod (Mod gewinnt)
    static var langDirs: [String] {
        var d = [game + "/Data/Lang/de"]
        let m = mod
        if !m.isEmpty { d += [game + "/Mods/" + m + "/Lang/de", game + "/Mods/" + m + "/Strings"] }
        return d
    }
    static var userCfg: String { user + "/em4.cfg" }
    static var gameCfg: String { game + "/em4.cfg" }
    static var ffmpeg: String? {
        // zuerst das eingebettete (Installer-App, LGPL-Build), dann Homebrew
        [exeDir + "/ffmpeg", "/opt/homebrew/bin/ffmpeg", "/usr/local/bin/ffmpeg"].first { FileManager.default.isExecutableFile(atPath: $0) }
    }
    /// Contents/MacOS (Ordner der laufenden Datei)
    static var exeDir: String { (Bundle.main.executablePath.map { ($0 as NSString).deletingLastPathComponent }) ?? "." }
    static var em4Binary: String {
        if let e = env["EM4_LAUNCHER_EM4"], !e.isEmpty { return e }
        let b = exeDir + "/em4"
        if FileManager.default.isExecutableFile(atPath: b) { return b }
        return home + "/Dev/em4-recomp/build/em4"
    }
    /// EM4_BUILD des Spiels (enthaelt dlls/vBase71.dll) = Resources
    static var resources: String {
        if let e = env["EM4_LAUNCHER_RES"], !e.isEmpty { return e }
        let r = exeDir + "/../Resources"
        if FileManager.default.fileExists(atPath: r + "/dlls") { return r }
        return home + "/Dev/em4-recomp/build"
    }
    static var scriptsDir: String { resources + "/scripts" }
}

func mutedByEnv() -> Bool { Paths.env["EM4_LAUNCHER_MUTE"] == "1" }

// MARK: - Einstellungen des Launchers (launcher.json im Benutzerordner)

struct LauncherConfig: Codable {
    var musicVolume = 0.6
    var musicMuted = false
    var resolution = "auto"          // "auto" oder "BxH"
    var windowed = false
    var fmsPort = 8480
    var fmsPassword = ""
    var fmsSyncPeer = ""             // Marker-Abgleich mit dem FMS eines Mitspielers (Adresse), leer = aus
    var mod = ""                     // Mod-Ordner unter Mods/ fuer den naechsten Start, leer = Grundspiel
    var haWebhookURL = ""            // Webhook (z. B. Home Assistant), leer = aus
    var haEvents = FMSEventKind.defaults
    var fpsCap = 60                  // HLE_FPS_CAP: 30/40/50/60, 0 = unbegrenzt
    var bgFps = 15                   // HLE_BG_FPS ohne Fokus/minimiert, 0 = aus
    var specs: SpecsSettings? = nil  // nur noch zum Einlesen alter launcher.json (bis 16.12.2026 galt EIN Satz für alle Mods)
    /// Einsatzregler je Mod (Schlüssel: Ordnername in Großbuchstaben); fehlt = Original der Mod
    var specsByMod: [String: SpecsSettings] = [:]
    /// Update-Quelle: GitHub-Repo "owner/name" (Releases) oder eine ganze API-URL (http/https, z. B. ein Spiegel
    /// oder ein lokaler Testserver), leer = Standard. Forks tragen hier ihr eigenes Repo ein.
    var updateRepo = LauncherConfig.defaultUpdateRepo
    static let defaultUpdateRepo = "sgitaize/EM4Mac"
    /// Mods aus EmergencyX (ModCatalog.swift): true = Nutzer hat dem Laden des Katalogs zugestimmt (Standard aus).
    /// URL (http/https) oder Dateipfad unter „Erweitert“, Standard ModCatalog.defaultURL (leer = keine Anfrage).
    var modCatalogEnabled = false
    var modCatalogURL = ModCatalog.defaultURL
    /// Hinweis „alte App kann gelöscht werden“ (OldApp.swift) einmalig; true = weggeklickt
    var oldAppHintDone = false
    /// Skript-Patches (ScriptPatch.swift), die ausgeschaltet sind (IDs) – für Patches mit Standard an
    var scriptPatchesOff: [String] = []
    /// Skript-Patches, die eingeschaltet sind (IDs) – für Patches mit Standard aus (z. B. Fuchsburg-Schichtwechsel)
    var scriptPatchesOn: [String] = []
    /// Aufteilung der Wachen im Multiplayer je Mod (Schlüssel: Ordnername in Großbuchstaben), MPSplit.swift
    var mpSplitByMod: [String: MPSplitSettings] = [:]
    /// Multiplayer mit Windows-Spielern: Einsatzregler gelten nur im Einzelspiel, die MP-Einsatzdatei bleibt das Original
    var mpWindowsCompat: Bool = false

    init() {}
    init(from d: Decoder) throws {
        let c = try d.container(keyedBy: Keys.self)
        let def = LauncherConfig()
        musicVolume = try c.decodeIfPresent(Double.self, forKey: .musicVolume) ?? def.musicVolume
        musicMuted = try c.decodeIfPresent(Bool.self, forKey: .musicMuted) ?? def.musicMuted
        resolution = try c.decodeIfPresent(String.self, forKey: .resolution) ?? def.resolution
        windowed = try c.decodeIfPresent(Bool.self, forKey: .windowed) ?? def.windowed
        mod = try c.decodeIfPresent(String.self, forKey: .mod) ?? def.mod
        fmsPort = try c.decodeIfPresent(Int.self, forKey: .fmsPort) ?? def.fmsPort
        fmsPassword = try c.decodeIfPresent(String.self, forKey: .fmsPassword) ?? def.fmsPassword
        fmsSyncPeer = try c.decodeIfPresent(String.self, forKey: .fmsSyncPeer) ?? def.fmsSyncPeer
        haWebhookURL = try c.decodeIfPresent(String.self, forKey: .haWebhookURL) ?? def.haWebhookURL
        haEvents = try c.decodeIfPresent([String].self, forKey: .haEvents) ?? def.haEvents
        fpsCap = try c.decodeIfPresent(Int.self, forKey: .fpsCap) ?? def.fpsCap
        bgFps = try c.decodeIfPresent(Int.self, forKey: .bgFps) ?? def.bgFps
        specs = try c.decodeIfPresent(SpecsSettings.self, forKey: .specs)
        specsByMod = try c.decodeIfPresent([String: SpecsSettings].self, forKey: .specsByMod) ?? [:]
        // Übernahme: der alte gemeinsame Satz stammte von Bieberfelde (einzige Mod mit Einsatzreglern bis 1.0) –
        // er hatte fälschlich auch Fuchsburg verändert (Basis-Einsätze alle ~39 s statt ≥ 70 s)
        if let old = specs { if specsByMod.isEmpty { specsByMod["BFEMP"] = old }; specs = nil }
        updateRepo = try c.decodeIfPresent(String.self, forKey: .updateRepo) ?? def.updateRepo
        modCatalogEnabled = try c.decodeIfPresent(Bool.self, forKey: .modCatalogEnabled) ?? def.modCatalogEnabled
        modCatalogURL = try c.decodeIfPresent(String.self, forKey: .modCatalogURL) ?? def.modCatalogURL
        // Bis 1.0 war die Standard-Adresse leer und wurde so gespeichert – leer heißt jetzt: offizielle Adresse
        if modCatalogURL.trimmingCharacters(in: .whitespaces).isEmpty { modCatalogURL = def.modCatalogURL }
        oldAppHintDone = try c.decodeIfPresent(Bool.self, forKey: .oldAppHintDone) ?? def.oldAppHintDone
        scriptPatchesOff = try c.decodeIfPresent([String].self, forKey: .scriptPatchesOff) ?? def.scriptPatchesOff
        scriptPatchesOn = try c.decodeIfPresent([String].self, forKey: .scriptPatchesOn) ?? def.scriptPatchesOn
        mpSplitByMod = try c.decodeIfPresent([String: MPSplitSettings].self, forKey: .mpSplitByMod) ?? [:]
        mpWindowsCompat = try c.decodeIfPresent(Bool.self, forKey: .mpWindowsCompat) ?? false
    }
    enum Keys: String, CodingKey { case musicVolume, musicMuted, resolution, windowed, mod, fmsPort, fmsPassword, fmsSyncPeer, haWebhookURL, haEvents, fpsCap, bgFps, specs, specsByMod, updateRepo, modCatalogEnabled, modCatalogURL, oldAppHintDone, scriptPatchesOff, scriptPatchesOn, mpSplitByMod, mpWindowsCompat }

    static func load() -> LauncherConfig {
        guard let d = FileManager.default.contents(atPath: Paths.launcherJSON),
              let c = try? JSONDecoder().decode(LauncherConfig.self, from: d) else { return LauncherConfig() }
        return c
    }
    func save() {
        try? FileManager.default.createDirectory(atPath: Paths.user, withIntermediateDirectories: true)
        let e = JSONEncoder(); e.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let d = try? e.encode(self) {
            FileManager.default.createFile(atPath: Paths.launcherJSON, contents: d, attributes: [.posixPermissions: 0o600])
        }
    }
}

// MARK: - UTF-16-Textdateien

enum TextIO {
    static func decode(_ d: Data) -> String? {
        if d.count >= 2, d[d.startIndex] == 0xFF, d[d.startIndex + 1] == 0xFE { return String(data: d.dropFirst(2), encoding: .utf16LittleEndian) }
        if d.count >= 2, d[d.startIndex] == 0xFE, d[d.startIndex + 1] == 0xFF { return String(data: d.dropFirst(2), encoding: .utf16BigEndian) }
        if d.starts(with: [0xEF, 0xBB, 0xBF]) { return String(data: d.dropFirst(3), encoding: .utf8) }
        return String(data: d, encoding: .utf8) ?? String(data: d, encoding: .isoLatin1)
    }
    static func readFile(_ path: String) -> String? { FileManager.default.contents(atPath: path).flatMap(decode) }
    /// UTF-16LE mit BOM. crlf: alle Zeilenenden auf CRLF normalisieren, sonst unveraendert.
    static func encodeUTF16LE(_ s: String, crlf: Bool) -> Data {
        var t = s
        if crlf { t = t.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\n", with: "\r\n") }
        var d = Data([0xFF, 0xFE]); d.append(t.data(using: .utf16LittleEndian) ?? Data()); return d
    }
}

// MARK: - XML-Werte ersetzen, ohne die Datei sonst anzufassen

enum XMLPatch {
    /// Kommentare <!-- --> durch Leerzeichen gleicher Laenge ersetzen (Offsets bleiben gueltig).
    static func maskComments(_ s: NSString) -> NSString {
        guard let re = try? NSRegularExpression(pattern: "<!--.*?-->", options: [.dotMatchesLineSeparators]) else { return s }
        let m = NSMutableString(string: s)
        for r in re.matches(in: s as String, range: NSRange(location: 0, length: s.length)) {
            m.replaceCharacters(in: r.range, with: String(repeating: " ", count: r.range.length))
        }
        return m
    }
    /// Bereich des value-Attributinhalts von <Element value = "..." /> im Suchbereich.
    static func valueRange(_ masked: NSString, element: String, in range: NSRange) -> NSRange? {
        let pat = "<" + NSRegularExpression.escapedPattern(for: element) + "\\s+value\\s*=\\s*\"([^\"]*)\""
        guard let re = try? NSRegularExpression(pattern: pat),
              let m = re.firstMatch(in: masked as String, range: range) else { return nil }
        return m.range(at: 1)
    }
    static func apply(_ text: String, _ edits: [(NSRange, String)]) -> String {
        let m = NSMutableString(string: text)
        for (r, v) in edits.sorted(by: { $0.0.location > $1.0.location }) { m.replaceCharacters(in: r, with: v) }
        return m as String
    }
    static func fmt(_ v: Double) -> String {
        var s = String(format: "%.3f", v)
        while s.hasSuffix("0") && !s.hasSuffix(".0") { s.removeLast() }
        return s
    }
}

// MARK: - em4.cfg

enum GameCfg {
    static func sourceText() -> String? { TextIO.readFile(Paths.userCfg) ?? TextIO.readFile(Paths.gameCfg) }

    static func value(_ name: String, in text: String) -> String? {
        let ns = text as NSString
        let pat = "<var\\s+name\\s*=\\s*\"" + NSRegularExpression.escapedPattern(for: name) + "\"\\s+value\\s*=\\s*\"([^\"]*)\""
        guard let re = try? NSRegularExpression(pattern: pat),
              let m = re.firstMatch(in: text, range: NSRange(location: 0, length: ns.length)) else { return nil }
        return ns.substring(with: m.range(at: 1))
    }
    static func xmlEscape(_ s: String) -> String {
        s.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "\"", with: "&quot;")
            .replacingOccurrences(of: "<", with: "&lt;").replacingOccurrences(of: ">", with: "&gt;")
    }
    /// Setzt nur value= vorhandener Variablen. Sicherung em4.cfg.bak vor dem Schreiben. Liefert Zahl geaenderter Variablen.
    @discardableResult
    static func write(_ changes: [String: String]) throws -> Int {
        guard let text = sourceText() else { throw NSError(domain: "em4", code: 1, userInfo: [NSLocalizedDescriptionKey: "em4.cfg nicht gefunden"]) }
        let ns = text as NSString
        var edits: [(NSRange, String)] = []
        for (k, v) in changes {
            let pat = "<var\\s+name\\s*=\\s*\"" + NSRegularExpression.escapedPattern(for: k) + "\"\\s+value\\s*=\\s*\"([^\"]*)\""
            guard let re = try? NSRegularExpression(pattern: pat),
                  let m = re.firstMatch(in: text, range: NSRange(location: 0, length: ns.length)) else { continue }
            let r = m.range(at: 1)
            let old = ns.substring(with: r)
            if old == v { continue }
            if let a = Double(old), let b = Double(v), abs(a - b) < 1e-6 { continue }
            edits.append((r, v))
        }
        if edits.isEmpty { return 0 }
        let out = XMLPatch.apply(text, edits)
        let fm = FileManager.default
        try fm.createDirectory(atPath: Paths.user, withIntermediateDirectories: true)
        let bak = Paths.userCfg + ".bak"
        if let old = fm.contents(atPath: Paths.userCfg) ?? fm.contents(atPath: Paths.gameCfg) {
            try old.write(to: URL(fileURLWithPath: bak))
        }
        try TextIO.encodeUTF16LE(out, crlf: false).write(to: URL(fileURLWithPath: Paths.userCfg), options: .atomic)
        return edits.count
    }
}
