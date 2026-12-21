// Updater.swift - Update einspielen / zur vorherigen Version zurück (ruft das mitgelieferte apply_update.sh).
// Das Skript tauscht die App, in der der Launcher selbst läuft: Umbenennen eines Ordners lässt die offene, laufende Datei
// gültig (gleiche Inode); der Launcher läuft danach aus "<App>.prev" weiter, bis er neu gestartet wird.
import Foundation
import AppKit
import SwiftUI
import UniformTypeIdentifiers
import CryptoKit

final class OutputBuffer: @unchecked Sendable {
    private let lock = NSLock(); private var s = ""
    func add(_ t: String) { lock.lock(); s += t; lock.unlock() }
    var text: String { lock.lock(); defer { lock.unlock() }; return s }
}

enum Updater {
    static var appPath: String { Bundle.main.bundlePath }
    static var prevPath: String { appPath + ".prev" }
    static var hasPrev: Bool { FileManager.default.fileExists(atPath: prevPath + "/Contents") }
    static var script: String { Paths.scriptsDir + "/apply_update.sh" }

    /// Läuft irgendein Spielprozess aus dieser App (auch ein vom Terminal gestarteter)?
    static func gameRunning() -> Bool {
        let p = Process(); p.executableURL = URL(fileURLWithPath: "/usr/bin/pgrep")
        // /tmp und /var sind Verknüpfungen auf /private/…: Bundle.main.bundlePath kann die eine, die Befehlszeile des Spiels die
        // andere Schreibweise tragen (Test-App aus dem Scratchpad, per „open“ gestartet) – beide zulassen
        var path = appPath
        if path.hasPrefix("/private/") { path = String(path.dropFirst("/private".count)) }
        let pre = path.hasPrefix("/tmp/") || path.hasPrefix("/var/") || path.hasPrefix("/etc/") ? "(/private)?" : ""
        p.arguments = ["-f", pre + NSRegularExpression.escapedPattern(for: path) + "(\\.prev)?/Contents/MacOS/em4( .*)?$"]
        p.standardOutput = FileHandle.nullDevice; p.standardError = FileHandle.nullDevice
        do { try p.run() } catch { return false }
        p.waitUntilExit(); return p.terminationStatus == 0
    }

    /// Pfad der App nach dem Einspielen, falls apply_update.sh sie umbenannt hat (alte App → EM4Mac.app); nil = unverändert
    nonisolated(unsafe) static var newPath: String?
    /// Zeile "NEUER-PFAD: <App>" aus der Skriptausgabe lesen (Dateinamen im Pfad bleiben unverändert, nur Zeilenende abschneiden)
    static func parseNewPath(_ out: String) -> String? {
        out.split(whereSeparator: \.isNewline).last { $0.hasPrefix("NEUER-PFAD: ") }.map { String($0.dropFirst("NEUER-PFAD: ".count)) }
    }

    /// Skript starten (args vor dem App-Pfad); onLine bekommt Ausgabe (beliebiger Thread), done den Exit-Code.
    static func run(args: [String], app: String? = nil, onLine: @escaping (String) -> Void, done: @escaping (Int32) -> Void) {
        guard FileManager.default.fileExists(atPath: script) else { onLine("FEHLER: Skript fehlt: \(script)\n"); done(127); return }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/sh")
        p.arguments = [script] + args + [app ?? appPath]
        let pipe = Pipe()
        p.standardOutput = pipe; p.standardError = pipe; p.standardInput = FileHandle.nullDevice
        let seen = OutputBuffer()
        pipe.fileHandleForReading.readabilityHandler = { h in
            let d = h.availableData
            if !d.isEmpty, let s = String(data: d, encoding: .utf8) { seen.add(s); onLine(s) }
        }
        p.terminationHandler = { proc in
            pipe.fileHandleForReading.readabilityHandler = nil
            if let d = try? pipe.fileHandleForReading.readToEnd(), let s = String(data: d, encoding: .utf8), !s.isEmpty { seen.add(s); onLine(s) }
            if proc.terminationStatus == 0, let np = parseNewPath(seen.text) { newPath = np }
            done(proc.terminationStatus)
        }
        do { try p.run() } catch { onLine("FEHLER: \(error.localizedDescription)\n"); done(126) }
    }

    /// Bauausgabe eines Kit-Updates (installer/kit/build.sh) lesbar machen: "@@STEP i/n Text" → "Schritt i/n: Text",
    /// "@@PCT n" und "@@DONE" weg (Fortschritt steht in den Schritten), "@@ERROR Text" → "FEHLER: Text". Anderes unverändert.
    static func readable(_ chunk: String) -> String {
        guard chunk.contains("@@") else { return chunk }
        var out: [String] = []
        for l in chunk.components(separatedBy: "\n") {
            if l.hasPrefix("@@STEP ") {
                let r = l.dropFirst(7)
                if let sp = r.firstIndex(of: " ") { out.append("Schritt \(r[..<sp]): \(r[r.index(after: sp)...])") } else { out.append("Schritt \(r)") }
            } else if l.hasPrefix("@@PCT") || l.hasPrefix("@@DONE") {
                continue
            } else if l.hasPrefix("@@ERROR ") {
                out.append("FEHLER: " + l.dropFirst(8))
            } else { out.append(l) }
        }
        return out.joined(separator: "\n")
    }

    /// Versteckter CLI-Schalter (ohne Fenster): launcher --apply-update <zip> [--force] [--app <App>] | --rollback [--app <App>]
    static func cli(_ args: [String]) -> Never {
        var a = Array(args.dropFirst()); var app: String?
        if let i = a.firstIndex(of: "--app"), i + 1 < a.count { app = a[i + 1]; a.removeSubrange(i...i + 1) }
        var sa: [String]
        if let i = a.firstIndex(of: "--apply-update") {
            guard i + 1 < a.count else {
                FileHandle.standardError.write(Data("launcher --apply-update <zip> [--force] [--app <App>]\n".utf8)); exit(2)
            }
            sa = (a.contains("--force") ? ["--force"] : []) + [a[i + 1]]
        } else { sa = ["--rollback"] }
        if gameRunning() { FileHandle.standardError.write(Data("FEHLER: Das Spiel läuft noch.\n".utf8)); exit(3) }
        let sem = DispatchSemaphore(value: 0); var code: Int32 = 1
        run(args: sa, app: app, onLine: { FileHandle.standardOutput.write(Data($0.utf8)) }, done: { code = $0; sem.signal() })
        sem.wait(); exit(code)
    }

    /// Nach erfolgreichem Einspielen fragen, ob jetzt neu gestartet werden soll (sonst bleibt „Neu starten“ auf der Seite)
    @MainActor static func askRelaunch() {
        let a = NSAlert()
        a.messageText = "Update eingespielt"
        a.informativeText = "Die neue Version ist installiert. Sie ist aktiv, sobald der Launcher neu startet. Die bisherige Version bleibt als Rückfall erhalten."
        a.addButton(withTitle: "Jetzt neu starten"); a.addButton(withTitle: "Später")
        if a.runModal() == .alertFirstButtonReturn { relaunch() }
    }

    /// Nach Erfolg: Launcher beendet sich, die getauschte App wird kurz danach per open neu geöffnet.
    static func relaunch() {
        let p = Process(); p.executableURL = URL(fileURLWithPath: "/bin/sh")
        p.arguments = ["-c", "sleep 1; exec /usr/bin/open -n \"$1\"", "sh", newPath ?? appPath]
        p.standardOutput = FileHandle.nullDevice; p.standardError = FileHandle.nullDevice; p.standardInput = FileHandle.nullDevice
        try? p.run()
        NSApp.terminate(nil)
    }
}

extension Model {
    func chooseUpdate() {
        guard !updateBusy else { return }
        let panel = NSOpenPanel()
        panel.title = "Update-Paket wählen"; panel.message = "EM4-Update-….zip oder EM4Mac-Kit-….zip"
        panel.allowedContentTypes = [.zip]; panel.allowsMultipleSelection = false; panel.canChooseDirectories = false
        if panel.runModal() == .OK, let u = panel.url { runUpdater([u.path], title: "Update einspielen") }
    }
    func rollbackUpdate() { runUpdater(["--rollback"], title: "Vorherige Version") }

    func runUpdater(_ args: [String], title: String, keepLog: Bool = false) {
        if running || Updater.gameRunning() {
            updateLog = "Das Spiel läuft noch. Bitte erst beenden, dann „\(title)“ erneut wählen.\n"; updateOK = false; return
        }
        updateBusy = true; updateOK = false
        if !keepLog { updateLog = "" }
        Updater.run(args: args, onLine: { [weak self] s in Task { @MainActor in self?.updateLog += Updater.readable(s) } }, done: { [weak self] code in
            Task { @MainActor in
                guard let self else { return }
                self.updateBusy = false; self.updateOK = code == 0
                self.updateLog += code == 0 ? "\nFertig. Zum Verwenden den Launcher neu starten.\n"
                                            : "\nFehlgeschlagen (Code \(code)). Es wurde nichts getauscht.\n"
                self.updateTick += 1
                ReleaseChecker.shared.finishInstall(ok: code == 0)
                if code == 0 { Updater.askRelaunch() }
            }
        })
    }
}

/// Seite „Info & Updates“: Version, Update-Quelle (GitHub-Releases), Suchen/Installieren, Paket aus Datei, Rückfall.
struct InfoView: View {
    @ObservedObject var m: Model
    @ObservedObject var rc = ReleaseChecker.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            PageHeader(title: "Info & Updates", subtitle: "Version, Update-Quelle und Rückfall")
            ScrollView {
                VStack(spacing: 16) {
                    about
                    BugReportCard(m: m)
                    updates
                    manual
                    if !m.updateLog.isEmpty || m.updateBusy { log }
                }
            }
        }
        .onAppear { if rc.state == .idle { rc.check(m.cfg.updateRepo) } }
    }

    var about: some View {
        Card {
            HStack(alignment: .center, spacing: 18) {
                PagerMark(size: 72).shadow(color: .black.opacity(0.45), radius: 10, y: 5)
                VStack(alignment: .leading, spacing: 4) {
                    Text("EM4Mac").font(.system(size: 22, weight: .bold)).foregroundColor(Theme.text)
                    Text("Emergency 4 nativ auf dem Mac").font(.system(size: 13)).foregroundColor(Theme.dim)
                    Text(Paths.versionText).font(Theme.mono(12)).foregroundColor(Theme.text).textSelection(.enabled).padding(.top, 4)
                    Text(Updater.appPath).font(.system(size: 11)).foregroundColor(Theme.faint).lineLimit(1).truncationMode(.middle).textSelection(.enabled)
                }
            }
            Hint("Nicht verbunden mit den Rechteinhabern von Emergency 4 oder den Mod-Teams. Spiel und Mods bringst du selbst mit.")
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Text("Danke an EmergencyX:").font(.system(size: 12, weight: .semibold)).foregroundColor(Theme.dim)
                    Link("emergencyx.de", destination: URL(string: ModCatalog.homepage)!).font(.system(size: 12))
                }
                Text("Die Mod-Liste und die Downloads unter Mods › „Mods aus EmergencyX“ kommen aus dem Katalog des Emergency Explorers von EmergencyX, mit deren Erlaubnis. Die Mods selbst sind Werke ihrer jeweiligen Teams.")
                    .font(.system(size: 11)).foregroundColor(Theme.faint).fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 6) {
                    Text("Kontakt zu EM4Mac:").font(.system(size: 11)).foregroundColor(Theme.faint)
                    Link("kontakt@simongutjahr.de", destination: URL(string: "mailto:kontakt@simongutjahr.de")!).font(.system(size: 11))
                }
            }
        }
    }

    var updates: some View {
        Card(title: "Updates", icon: "arrow.down.circle.fill") {
            FormRow(label: "Quelle", width: 70) {
                HStack(spacing: 8) {
                    TextField(LauncherConfig.defaultUpdateRepo, text: $m.cfg.updateRepo).textFieldStyle(.roundedBorder).frame(maxWidth: 320)
                        .onSubmit { rc.check(m.cfg.updateRepo) }
                        .accessibilityLabel("Update-Quelle")
                    if m.cfg.updateRepo != LauncherConfig.defaultUpdateRepo {
                        Button("Standard") { m.cfg.updateRepo = LauncherConfig.defaultUpdateRepo }.buttonStyle(EMButtonStyle(kind: .plain))
                    }
                }
            }
            Hint("GitHub-Repo „Besitzer/Name“ (eigene Forks hier eintragen) oder eine vollständige API-URL. Gesucht wird das neueste Release mit einem Paket EM4-Update-….zip (oder EM4Mac-Kit-….zip, Neubau aus dem Spiel).")
            HStack(spacing: 12) {
                Button { rc.check(m.cfg.updateRepo) } label: { Label("Nach Updates suchen", systemImage: "arrow.clockwise") }
                    .buttonStyle(EMButtonStyle(kind: .secondary)).disabled(rc.busy || m.updateBusy)
                    .keyboardShortcut("u", modifiers: [.command, .shift])
                if let d = rc.lastCheck {
                    Text("Zuletzt geprüft \(d.formatted(date: .omitted, time: .shortened))").font(.system(size: 11.5)).foregroundColor(Theme.faint)
                }
            }
            result
        }
    }

    @ViewBuilder var result: some View {
        switch rc.state {
        case .idle: EmptyView()
        case .checking: statusRow("hourglass", Theme.dim, "Suche …", spinner: true)
        case .none(let t): statusRow("tray", Theme.dim, t)
        case .failed(let t): statusRow("exclamationmark.triangle.fill", Theme.warn, t)
        case .upToDate(let r): statusRow("checkmark.seal.fill", Theme.green, "Aktuell. Neuestes Release: \(r.tag) (installiert: \(Paths.appVersion)).")
        case .downloading(let r, let p):
            VStack(alignment: .leading, spacing: 6) {
                statusRow("arrow.down.circle", Theme.amber, "Lade \(r.assetName ?? r.tag) …", spinner: true)
                ProgressView(value: p).progressViewStyle(.linear)
            }
        case .installing(let r):
            statusRow("hammer.fill", Theme.amber, r.assetIsKit
                      ? "\(r.tag) wird eingespielt: Die App wird aus deinem Spiel neu gebaut. Fortschritt im Protokoll unten."
                      : "\(r.tag) wird eingespielt … Fortschritt im Protokoll unten.", spinner: true)
        case .installed(let r):
            HStack(spacing: 10) {
                statusRow("checkmark.seal.fill", Theme.green, "\(r.tag) ist installiert. Aktiv nach dem Neustart des Launchers.")
                Spacer()
                Button { Updater.relaunch() } label: { Label("Jetzt neu starten", systemImage: "arrow.clockwise.circle.fill") }
                    .buttonStyle(EMButtonStyle(kind: .primary))
            }
        case .available(let r, let v):
            VStack(alignment: .leading, spacing: 10) {
                statusRow("sparkles", Theme.amber, v == .unknown
                          ? "Release \(r.tag) verfügbar. Installiert ist ein Entwicklerstand (\(Paths.appVersion)), Vergleich nicht möglich."
                          : "Neue Version \(r.version) verfügbar (installiert: \(Paths.appVersion)).")
                if !r.notes.isEmpty {
                    Text(r.notes).font(.system(size: 12)).foregroundColor(Theme.dim).lineLimit(6).textSelection(.enabled)
                        .padding(10).frame(maxWidth: .infinity, alignment: .leading)
                        .background(RoundedRectangle(cornerRadius: 8).fill(Theme.field))
                }
                HStack(spacing: 10) {
                    Button { rc.install(r, model: m) } label: { Label("Installieren", systemImage: "arrow.down.app.fill") }
                        .buttonStyle(EMButtonStyle(kind: .primary)).disabled(r.assetURL == nil || m.updateBusy)
                    if let u = URL(string: r.page), !r.page.isEmpty {
                        Button("Release-Seite") { NSWorkspace.shared.open(u) }.buttonStyle(EMButtonStyle(kind: .plain))
                    }
                    if r.assetURL == nil { Hint("Dieses Release enthält kein Update-Paket.", color: Theme.warn) }
                }
                if r.assetIsKit {
                    Hint("Dieses Update enthält keinen Spielcode: Die App wird beim Installieren auf deinem Mac aus deinem Spiel neu gebaut. Mit dem Zwischenspeicher vom letzten Bau dauert das wenige Minuten, sonst 10–40 Minuten. Die bisherige Version bleibt als Rückfall erhalten.")
                }
            }
        }
    }

    func statusRow(_ icon: String, _ c: Color, _ t: String, spinner: Bool = false) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            if spinner { ProgressView().controlSize(.small) } else { Image(systemName: icon).foregroundColor(c) }
            Text(t).font(.system(size: 12.5)).foregroundColor(Theme.text).fixedSize(horizontal: false, vertical: true)
        }
    }

    var manual: some View {
        Card(title: "Von Hand", icon: "shippingbox.fill") {
            HStack(spacing: 10) {
                Button("Update aus Datei …") { m.chooseUpdate() }.buttonStyle(EMButtonStyle(kind: .secondary)).disabled(m.updateBusy)
                    .help("Ein Update-Paket (EM4Mac-Kit-….zip) wählen und in diese App einspielen")
                if m.updateTick >= 0, Updater.hasPrev {
                    Button("Vorherige Version") { m.rollbackUpdate() }.buttonStyle(EMButtonStyle(kind: .secondary)).disabled(m.updateBusy)
                        .help("Tauscht diese App mit der vorherigen (\(Updater.prevPath))")
                }
                Spacer()
                if m.updateBusy { ProgressView().controlSize(.small) }
                if m.updateOK { Button("Neu starten") { Updater.relaunch() }.buttonStyle(EMButtonStyle(kind: .primary)) }
            }
            Hint("Vor dem Tausch prüft das Skript Prüfsummen, Spielversion und Signatur. Die bisherige App bleibt als „….app.prev“ erhalten.")
        }
    }

    var log: some View {
        Card(title: "Protokoll", icon: "text.alignleft") {
            ScrollView {
                Text(m.updateLog.isEmpty ? "…" : m.updateLog).font(Theme.mono(11))
                    .foregroundColor(m.updateOK ? Theme.green : Theme.text).textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading).padding(10)
            }
            .frame(height: 160).background(RoundedRectangle(cornerRadius: 8).fill(Theme.field))
        }
    }
}

// MARK: - Updates aus GitHub-Releases
// Quelle: launcher.json "updateRepo" = "owner/name" (Standard sgitaize/EM4Mac) oder eine ganze API-URL; EM4_UPDATE_API (Umgebung)
// überschreibt beides (Tests gegen einen lokalen Server). Abfrage GET <api>/repos/<repo>/releases/latest, Asset "EM4-Update-*.zip"
// (tools/make_update.sh), Prüfung sha256 (Asset-"digest", falls GitHub ihn liefert) und danach wie bisher apply_update.sh
// (Manifest, Dateisummen, Version, Em4.exe, vBase71, Selbsttest, Tausch).

/// Fehlertext (für Result)
struct UpdateMessage: Error { let text: String }
extension Result where Failure == UpdateMessage {
    static func fail(_ t: String) -> Result { .failure(UpdateMessage(text: t)) }
}

struct ReleaseInfo: Equatable {
    var tag: String
    var name: String
    var notes: String
    var page: String
    var published: String
    var assetName: String?
    var assetURL: URL?
    var assetSize: Int
    var assetSHA256: String?
    /// Kit-Paket (EM4Mac-Kit-….zip): ohne Spielcode, die App wird beim Einspielen aus dem Spiel neu gebaut
    var assetIsKit = false
    var version: String { ReleaseVersion.strip(tag) }
}

/// Versionsschema: Tag "v0.x.y" = CFBundleShortVersionString "0.x.y". Entwicklerstände tragen den Git-Kurzhash (nicht vergleichbar).
enum ReleaseVersion {
    static func strip(_ s: String) -> String { s.hasPrefix("v") || s.hasPrefix("V") ? String(s.dropFirst()) : s }
    /// "0.3.1" -> [0,3,1]; nil, wenn keine Versionsnummer (z. B. Hash)
    static func parse(_ s: String) -> [Int]? {
        let core = strip(s).split(separator: "-").first.map(String.init) ?? ""
        let parts = core.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count >= 2, parts.count <= 4 else { return nil }
        var out: [Int] = []
        for p in parts { guard let n = Int(p), n >= 0 else { return nil }; out.append(n) }
        return out
    }
    enum Verdict: Equatable { case newer, same, older, unknown }
    /// Vergleicht die Release-Version mit der installierten
    static func compare(release: String, installed: String) -> Verdict {
        if strip(release) == strip(installed) { return .same }
        guard let r = parse(release), let i = parse(installed) else { return .unknown }
        let n = max(r.count, i.count)
        let a = r + Array(repeating: 0, count: n - r.count), b = i + Array(repeating: 0, count: n - i.count)
        if a == b { return .same }
        return a.lexicographicallyPrecedes(b) ? .older : .newer
    }
}

enum ReleaseSource {
    static let apiBase = "https://api.github.com"
    /// Abfrage-URL aus der Einstellung; Fehlertext bei ungültiger Eingabe
    static func latestURL(_ setting: String) -> Result<URL, UpdateMessage> {
        if let e = Paths.env["EM4_UPDATE_API"], !e.isEmpty, let u = URL(string: e) { return .success(u) }
        let s = setting.trimmingCharacters(in: .whitespacesAndNewlines)
        let v = s.isEmpty ? LauncherConfig.defaultUpdateRepo : s
        if v.hasPrefix("http://") || v.hasPrefix("https://") {
            guard let u = URL(string: v), u.host != nil else { return .fail("Ungültige URL: \(v)") }
            return .success(u)
        }
        let parts = v.split(separator: "/", omittingEmptySubsequences: false)
        let ok = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_."))
        guard parts.count == 2, parts.allSatisfy({ !$0.isEmpty && $0.unicodeScalars.allSatisfy(ok.contains) }) else {
            return .fail("Update-Quelle „\(v)“ ist weder „Besitzer/Repo“ noch eine URL.")
        }
        return .success(URL(string: "\(apiBase)/repos/\(parts[0])/\(parts[1])/releases/latest")!)
    }

    static func request(_ url: URL) -> URLRequest {
        var r = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15)
        r.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        r.setValue("2022-11-28", forHTTPHeaderField: "X-GitHub-Api-Version")
        r.setValue("EM4Mac-Launcher", forHTTPHeaderField: "User-Agent")
        return r
    }

    enum CheckError: Error { case notFound, http(Int, String), network(String), format(String) }

    static func message(_ e: CheckError) -> String {
        switch e {
        case .notFound: return "Keine Updates gefunden: Die Quelle hat kein veröffentlichtes Release oder ist nicht öffentlich erreichbar."
        case .http(let c, let m): return c == 403 || c == 429 ? "Update-Server lehnt gerade ab (Abfragelimit, \(c)). Später noch einmal versuchen."
                                                               : "Update-Server antwortet mit Fehler \(c)\(m.isEmpty ? "" : ": " + m)."
        case .network(let m): return "Update-Server nicht erreichbar (\(m))."
        case .format(let m): return "Antwort des Update-Servers nicht lesbar (\(m))."
        }
    }

    /// Antwort im Format der GitHub-API (releases/latest) lesen
    static func parse(_ d: Data) -> Result<ReleaseInfo, CheckError> {
        guard let o = try? JSONSerialization.jsonObject(with: d) as? [String: Any] else { return .failure(.format("kein JSON-Objekt")) }
        guard let tag = o["tag_name"] as? String, !tag.isEmpty else { return .failure(.format("tag_name fehlt")) }
        var r = ReleaseInfo(tag: tag, name: o["name"] as? String ?? tag, notes: o["body"] as? String ?? "",
                            page: o["html_url"] as? String ?? "", published: o["published_at"] as? String ?? "",
                            assetName: nil, assetURL: nil, assetSize: 0, assetSHA256: nil)
        let assets = o["assets"] as? [[String: Any]] ?? []
        // fertiges Paket (nur private Repos, schnell) vor Kit-Paket (öffentlich, Neubau beim Nutzer)
        func named(_ prefix: String) -> [String: Any]? {
            assets.first(where: { ($0["name"] as? String).map { $0.hasPrefix(prefix) && $0.hasSuffix(".zip") } ?? false })
        }
        if let a = named("EM4-Update-") ?? named("EM4Mac-Kit-") {
            r.assetName = a["name"] as? String
            r.assetIsKit = r.assetName?.hasPrefix("EM4Mac-Kit-") ?? false
            r.assetURL = (a["browser_download_url"] as? String).flatMap(URL.init(string:))
            r.assetSize = a["size"] as? Int ?? 0
            if let dg = a["digest"] as? String, dg.hasPrefix("sha256:") { r.assetSHA256 = String(dg.dropFirst(7)).lowercased() }
        }
        return .success(r)
    }

    static func fetchLatest(_ url: URL) async -> Result<ReleaseInfo, CheckError> {
        do {
            let (d, resp) = try await URLSession.shared.data(for: request(url))
            let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
            if code == 404 { return .failure(.notFound) }
            guard code == 200 else {
                let m = (try? JSONSerialization.jsonObject(with: d) as? [String: Any])?["message"] as? String ?? ""
                return .failure(.http(code, m))
            }
            return parse(d)
        } catch {
            return .failure(.network((error as NSError).localizedDescription))
        }
    }

    static func sha256(_ path: String) -> String? {
        guard let h = FileHandle(forReadingAtPath: path) else { return nil }
        defer { try? h.close() }
        var ctx = SHA256()
        while let d = try? h.read(upToCount: 1 << 20), !d.isEmpty { ctx.update(data: d) }
        return ctx.finalize().map { String(format: "%02x", $0) }.joined()
    }

    /// Asset nach ~/Library/Caches/em4-recomp/updates/<name> laden und prüfen (Größe, sha256 falls bekannt)
    static func download(_ r: ReleaseInfo, progress: @escaping @Sendable (Double) -> Void) async -> Result<String, UpdateMessage> {
        guard let url = r.assetURL, let name = r.assetName, !name.contains("/") else { return .fail("Das Release enthält kein Update-Paket (EM4-Update-….zip oder EM4Mac-Kit-….zip).") }
        let dir = Paths.cache + "/updates"
        try? FileManager.default.removeItem(atPath: dir)   // alte Downloads weg (je ~50 MB)
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        let dst = dir + "/" + name
        var req = request(url); req.setValue("application/octet-stream", forHTTPHeaderField: "Accept"); req.timeoutInterval = 60
        let tmp: URL
        do {
            let obs = ProgressBox(progress)
            let (t, resp) = try await URLSession.shared.download(for: req, delegate: obs)
            let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
            guard code == 200 else { try? FileManager.default.removeItem(at: t); return .fail("Download fehlgeschlagen (HTTP \(code)).") }
            tmp = t
        } catch { return .fail("Download fehlgeschlagen: \((error as NSError).localizedDescription)") }
        try? FileManager.default.removeItem(atPath: dst)
        do { try FileManager.default.moveItem(at: tmp, to: URL(fileURLWithPath: dst)) } catch { return .fail("Ablegen fehlgeschlagen: \(error.localizedDescription)") }
        let size = (try? FileManager.default.attributesOfItem(atPath: dst)[.size] as? Int) ?? -1
        if r.assetSize > 0 && size != r.assetSize {
            try? FileManager.default.removeItem(atPath: dst); return .fail("Download unvollständig (\(size) statt \(r.assetSize) Bytes).")
        }
        if let want = r.assetSHA256 {
            guard sha256(dst) == want else { try? FileManager.default.removeItem(atPath: dst); return .fail("Prüfsumme des Downloads falsch, Paket verworfen.") }
        }
        return .success(dst)
    }
}

/// Fortschritt eines Downloads (URLSession-Delegate)
final class ProgressBox: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    let cb: @Sendable (Double) -> Void
    var obs: NSKeyValueObservation?
    init(_ cb: @escaping @Sendable (Double) -> Void) { self.cb = cb }
    func urlSession(_ session: URLSession, didCreateTask task: URLSessionTask) {
        obs = task.progress.observe(\.fractionCompleted) { [cb] p, _ in cb(p.fractionCompleted) }
    }
}

/// Zustand „Nach Updates suchen“ für die Info-Seite
@MainActor
final class ReleaseChecker: ObservableObject {
    static let shared = ReleaseChecker()
    enum State: Equatable {
        case idle, checking
        case upToDate(ReleaseInfo)
        case available(ReleaseInfo, ReleaseVersion.Verdict)
        case none(String)          // nichts gefunden / nicht erreichbar (kein Fehler des Launchers)
        case failed(String)        // Eingabe ungültig o. ä.
        case downloading(ReleaseInfo, Double)
        case installing(ReleaseInfo)   // geladen, apply_update.sh läuft (Kit: Neubau aus dem Spiel)
        case installed(ReleaseInfo)    // eingespielt, wartet auf Neustart – kein zweites „Installieren“
    }
    @Published var state: State = .idle
    @Published var lastCheck: Date?
    @Published var source = ""

    var busy: Bool {
        switch state { case .checking, .downloading, .installing, .installed: return true; default: return false }
    }
    /// Ende von apply_update.sh (aus Model.runUpdater): nur wirksam, wenn das Einspielen von hier aus gestartet wurde
    func finishInstall(ok: Bool) {
        guard case .installing(let info) = state else { return }
        state = ok ? .installed(info) : .available(info, ReleaseVersion.compare(release: info.version, installed: Paths.appVersion))
    }

    func check(_ setting: String) {
        guard !busy else { return }
        let url: URL
        switch ReleaseSource.latestURL(setting) {
        case .failure(let m): state = .failed(m.text); return
        case .success(let u): url = u
        }
        source = url.absoluteString
        state = .checking
        Task {
            let r = await ReleaseSource.fetchLatest(url)
            lastCheck = Date()
            switch r {
            case .failure(let e): state = .none(ReleaseSource.message(e))
            case .success(let info):
                let v = ReleaseVersion.compare(release: info.version, installed: Paths.appVersion)
                state = v == .same || v == .older ? .upToDate(info) : .available(info, v)
            }
        }
    }

    /// Laden und mit apply_update.sh einspielen (Ausgabe im Update-Protokoll des Models)
    func install(_ info: ReleaseInfo, model m: Model) {
        guard !busy else { return }
        if m.running || Updater.gameRunning() {
            m.updateLog = "Das Spiel läuft noch. Bitte erst beenden, dann erneut „Installieren“ wählen.\n"; m.updateOK = false; return
        }
        state = .downloading(info, 0)
        m.updateLog = "Lade \(info.assetName ?? "Paket") (\(info.tag)) …\n"; m.updateOK = false
        Task {
            let r = await ReleaseSource.download(info) { p in Task { @MainActor in
                if case .downloading(let i, _) = ReleaseChecker.shared.state { ReleaseChecker.shared.state = .downloading(i, p) } } }
            switch r {
            case .failure(let msg):
                m.updateLog += msg.text + "\n"; state = .available(info, ReleaseVersion.compare(release: info.version, installed: Paths.appVersion))
            case .success(let path):
                m.updateLog += "Geladen: \(path)\n"
                state = .installing(info)
                // unbekannte Vorversion (Entwicklerstand): gleiche Version im Paket ist dann kein Fehler
                m.runUpdater([path], title: "Installieren", keepLog: true)
            }
        }
    }
}

extension Updater {
    /// Versteckter CLI-Schalter für Tests ohne Fenster: launcher --check-update [--install] [--app <App>]
    /// (Quelle aus launcher.json bzw. EM4_UPDATE_API). Exit 0 = aktuell, 10 = Update verfügbar, 20 = nichts gefunden/nicht
    /// erreichbar, 2 = Eingabe ungültig; mit --install der Exit-Code von apply_update.sh.
    static func cliCheck(_ args: [String]) -> Never {
        var app: String?
        if let i = args.firstIndex(of: "--app"), i + 1 < args.count { app = args[i + 1] }
        let out = { (s: String) in FileHandle.standardOutput.write(Data(s.utf8)) }
        let sem = DispatchSemaphore(value: 0); var code: Int32 = 0
        Task.detached {
            let url: URL
            switch ReleaseSource.latestURL(LauncherConfig.load().updateRepo) {
            case .failure(let m): out("FEHLER: \(m.text)\n"); code = 2; sem.signal(); return
            case .success(let u): url = u
            }
            out("Quelle: \(url.absoluteString)\nInstalliert: \(Paths.appVersion)\n")
            switch await ReleaseSource.fetchLatest(url) {
            case .failure(let e): out(ReleaseSource.message(e) + "\n"); code = 20
            case .success(let info):
                let v = ReleaseVersion.compare(release: info.version, installed: Paths.appVersion)
                out("Release: \(info.tag) (\(info.name)), Paket: \(info.assetName ?? "–"), sha256: \(info.assetSHA256 ?? "–"), Vergleich: \(v)\n")
                if v == .same || v == .older { out("Aktuell.\n"); code = 0; break }
                code = 10
                guard args.contains("--install") else { break }
                if gameRunning() { out("FEHLER: Das Spiel läuft noch.\n"); code = 3; break }
                switch await ReleaseSource.download(info, progress: { _ in }) {
                case .failure(let m): out("FEHLER: \(m.text)\n"); code = 4
                case .success(let p):
                    out("Geladen: \(p)\n")
                    code = await withCheckedContinuation { c in run(args: [p], app: app, onLine: out, done: { c.resume(returning: $0) }) }
                }
            }
            sem.signal()
        }
        sem.wait(); exit(code)
    }
}
