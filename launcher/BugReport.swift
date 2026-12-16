// BugReport.swift - „Fehler melden …“ (Info & Updates): Diagnose-Paket als Zip auf dem Schreibtisch, dann per Mail
// (Apple Mail mit Anhang, Nutzer schickt selbst ab) oder als vorausgefülltes GitHub-Issue. Nichts wird automatisch hochgeladen.
// Inhalt: Logs (Launcher, Spiel, Setup), Version, macOS, Mac-Modell, Mods, Asset-Prüfung. Keine Spieldateien;
// Benutzername in Pfaden -> „~“; Passwörter/Webhooks aus launcher.json entfernt.
import SwiftUI
import AppKit

enum BugReport {
    static let mail = "kontakt@simongutjahr.de"
    static let repo = "sgitaize/EM4Mac"

    static var macModel: String {
        var n = 0; sysctlbyname("hw.model", nil, &n, nil, 0)
        var b = [CChar](repeating: 0, count: max(n, 1)); sysctlbyname("hw.model", &b, &n, nil, 0)
        return String(cString: b)
    }

    static func anonymize(_ s: String) -> String {
        s.replacingOccurrences(of: Paths.home, with: "~").replacingOccurrences(of: NSUserName(), with: "<nutzer>")
    }

    @MainActor static func summary(_ m: Model, text: String) -> String {
        var t = "EM4Mac-Fehlerbericht \(ISO8601DateFormatter().string(from: Date()))\n\n"
        t += "Beschreibung:\n\(text.isEmpty ? "(keine)" : text)\n\n"
        t += "Version: \(Paths.versionText)\nmacOS: \(ProcessInfo.processInfo.operatingSystemVersionString)\nMac: \(macModel), "
        t += "\(ProcessInfo.processInfo.physicalMemory >> 30) GB RAM\n"
        t += "Aktive Mod: \(m.modLabel ?? "Grundspiel")\nSpielordner: \(anonymize(Paths.game))\n\nMods:\n"
        for r in m.mods { t += "- \(r.folder): \(r.title)\(r.version.map { " " + $0 } ?? "")\n" }
        if m.mods.isEmpty { t += "(keine)\n" }
        t += "\nAsset-Prüfung:\n"
        if m.mangledMods.isEmpty { t += "Dateinamen ok\n" }
        for (f, b) in m.mangledMods { t += "BESCHÄDIGTE NAMEN in \(f): \(b.prefix(5).joined(separator: ", "))\n" }
        if let a = AssetCheck.missingModels(log: Paths.gameLogfile) {
            t += "Letztes Spiel: \(a.count)x „Model not found“ (davon \(AssetCheck.installMissing(log: Paths.gameLogfile)?.count ?? 0) mit ß/Umlaut-Pfad), z. B. \(a.examples.joined(separator: ", "))\n"
        } else { t += "Letztes Spiel: keine fehlenden Modelle\n" }
        return anonymize(t)
    }

    /// Paket bauen; gibt den Zip-Pfad (Schreibtisch) zurück
    @MainActor static func makeBundle(_ m: Model, text: String) throws -> URL {
        let fm = FileManager.default
        let stamp = { let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd_HHmm"; return f.string(from: Date()) }()
        let name = "EM4Mac-Fehlerbericht-\(stamp)"
        let work = NSTemporaryDirectory() + "em4mac-bericht-" + UUID().uuidString, dir = work + "/" + name
        try fm.createDirectory(atPath: dir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(atPath: work) }
        try summary(m, text: text).write(toFile: dir + "/bericht.txt", atomically: true, encoding: .utf8)
        // Textdateien: höchstens die letzten 4 MB, anonymisiert
        func add(_ src: String, as dst: String) {
            guard let fh = FileHandle(forReadingAtPath: src) else { return }
            defer { try? fh.close() }
            let len = (try? fh.seekToEnd()) ?? 0, cap: UInt64 = 4 << 20
            try? fh.seek(toOffset: len > cap ? len - cap : 0)
            guard let d = try? fh.readToEnd() else { return }
            let s = String(data: d, encoding: .utf8) ?? String(data: d, encoding: .isoLatin1) ?? ""
            try? anonymize(s).write(toFile: dir + "/" + dst, atomically: true, encoding: .utf8)
        }
        for f in ["em4.log", "em4.log.1", "setup.log"] { add(Paths.logs + "/" + f, as: f) }
        let lf = (Paths.logFile as NSString).lastPathComponent
        if !["em4.log", "em4.log.1", "setup.log"].contains(lf) { add(Paths.logFile, as: lf) }
        add(Paths.gameLogfile, as: "spiel-logfile.txt")
        add(Paths.user + "/modcatalog-installed.json", as: "modcatalog-installed.json")
        add(Paths.user + "/em4.cfg", as: "em4.cfg")
        // Einstellungen ohne Geheimnisse
        if let d = fm.contents(atPath: Paths.user + "/launcher.json"),
           var o = (try? JSONSerialization.jsonObject(with: d)) as? [String: Any] {
            for k in o.keys where k.lowercased().contains("passw") || k.lowercased().contains("webhook") || k.lowercased().contains("token") { o[k] = "<entfernt>" }
            if let j = try? JSONSerialization.data(withJSONObject: o, options: [.prettyPrinted, .sortedKeys]),
               let s = String(data: j, encoding: .utf8) { try? anonymize(s).write(toFile: dir + "/launcher.json", atomically: true, encoding: .utf8) }
        }
        let zip = URL(fileURLWithPath: (Paths.env["EM4_BUGREPORT_DIR"] ?? Paths.home + "/Desktop") + "/" + name + ".zip")
        try? fm.removeItem(at: zip)
        try ModCatalog.run("/usr/bin/ditto", ["-c", "-k", "--norsrc", "--noextattr", "--keepParent", dir, zip.path])
        return zip
    }

    @MainActor static func issueURL(_ m: Model, text: String) -> URL? {
        let body = """
        **Was ist passiert?**
        \(text.isEmpty ? "(bitte beschreiben)" : text)

        **Umgebung**
        - EM4Mac: \(Paths.versionText)
        - macOS: \(ProcessInfo.processInfo.operatingSystemVersionString), \(macModel)
        - Mod: \(m.modLabel ?? "Grundspiel")

        **Diagnose-Paket:** bitte die Datei vom Schreibtisch (EM4Mac-Fehlerbericht-….zip) hier hineinziehen.
        """
        var c = URLComponents(string: "https://github.com/\(repo)/issues/new")!
        let title = text.split(separator: "\n").first.map { String($0.prefix(80)) } ?? ""
        c.queryItems = [URLQueryItem(name: "title", value: title.isEmpty ? "Fehler: " : title), URLQueryItem(name: "body", value: anonymize(body))]
        return c.url
    }
}

extension BugReport {
    /// Testhilfe ohne Fenster: launcher --bugreport-test (EM4_BUGREPORT_DIR = Zielordner)
    static func cli() -> Never {
        MainActor.assumeIsolated {
            let m = Model(); m.reloadMods()
            do { print(try makeBundle(m, text: "Testbericht\nZweite Zeile").path); print(issueURL(m, text: "Testbericht")?.absoluteString ?? ""); exit(0) }
            catch { print("FEHLER: \(error)"); exit(1) }
        }
    }
}

struct BugReportCard: View {
    @ObservedObject var m: Model
    @State private var text = ""
    @State private var message = ""
    @State private var lastZip: URL?

    var body: some View {
        Card(title: "Fehler melden", icon: "ladybug.fill") {
            Hint("Beschreib kurz, was passiert ist (Mod, Karte, was du gemacht hast). EM4Mac legt ein Diagnose-Paket mit Logs und Systemangaben auf den Schreibtisch – ohne Spieldateien, ohne Passwörter, Benutzername entfernt. Hochgeladen wird nichts automatisch.")
            TextEditor(text: $text).font(.system(size: 12.5)).frame(height: 70)
                .overlay(RoundedRectangle(cornerRadius: 6).stroke(Theme.line))
                .accessibilityLabel("Fehlerbeschreibung")
            HStack(spacing: 10) {
                Button { send(mail: true) } label: { Label("Per Mail senden …", systemImage: "envelope.fill") }
                    .buttonStyle(EMButtonStyle(kind: .secondary))
                Button { send(mail: false) } label: { Label("Auf GitHub melden …", systemImage: "arrow.up.right.square") }
                    .buttonStyle(EMButtonStyle(kind: .plain))
                if let z = lastZip {
                    Button("Paket im Finder zeigen") { NSWorkspace.shared.activateFileViewerSelecting([z]) }.buttonStyle(EMButtonStyle(kind: .plain))
                }
            }
            if !message.isEmpty { Hint(message) }
            Hint("Mail geht an \(BugReport.mail) (du siehst sie vor dem Absenden). GitHub braucht ein Konto; das Paket dort ins Issue ziehen.")
        }
    }

    private func send(mail: Bool) {
        do {
            let zip = try BugReport.makeBundle(m, text: text); lastZip = zip
            if mail {
                let body = "Hallo,\n\n\(text.isEmpty ? "(bitte beschreiben, was passiert ist)" : text)\n\nDas Diagnose-Paket hängt an.\n"
                if let svc = NSSharingService(named: .composeEmail) {
                    svc.recipients = [BugReport.mail]; svc.subject = "EM4Mac-Fehlerbericht \(Paths.appVersion)"
                    if svc.canPerform(withItems: [body, zip]) {
                        svc.perform(withItems: [body, zip]); message = "Mail vorbereitet – bitte prüfen und absenden. Paket: Schreibtisch/\(zip.lastPathComponent)"; return
                    }
                }
                // kein Mail-Programm: mailto ohne Anhang + Paket zeigen
                var c = URLComponents(string: "mailto:" + BugReport.mail)!
                c.queryItems = [URLQueryItem(name: "subject", value: "EM4Mac-Fehlerbericht \(Paths.appVersion)"), URLQueryItem(name: "body", value: body)]
                if let u = c.url { NSWorkspace.shared.open(u) }
                NSWorkspace.shared.activateFileViewerSelecting([zip])
                message = "Bitte das Paket \(zip.lastPathComponent) (im Finder markiert) an die Mail anhängen."
            } else {
                if let u = BugReport.issueURL(m, text: text) { NSWorkspace.shared.open(u) }
                NSWorkspace.shared.activateFileViewerSelecting([zip])
                message = "GitHub geöffnet – bitte das Paket \(zip.lastPathComponent) (im Finder markiert) ins Issue ziehen."
            }
        } catch { message = "Paket konnte nicht erstellt werden: \(error)" }
    }
}
