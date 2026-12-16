// Model.swift - Zustand und Ablauf des Assistenten
import SwiftUI
import AppKit

enum Page: Int, CaseIterable {
    case welcome, game, requirements, target, build, done
    var title: String {
        switch self {
        case .welcome: return "Willkommen"
        case .game: return "Spielordner"
        case .requirements: return "Voraussetzungen"
        case .target: return "Ziel"
        case .build: return "Bauen"
        case .done: return "Fertig"
        }
    }
}

enum BuildState: Equatable { case idle, running, failed(String), cancelled, done(String) }

@MainActor
final class Model: ObservableObject {
    @Published var page: Page = .welcome

    // Spielordner
    @Published var gameDir: URL?
    @Published var checks: [FileCheck] = []
    @Published var hasData = false
    @Published var hasMod = false
    @Published var checking = false
    @Published var steamFound = false
    /// Dialog „Em4.exe nicht als 1.3f erkannt“ (nach der Ordnerprüfung) und letzte Meldung des Datei-Austauschs
    @Published var exeHelp = false
    @Published var exeMessage: (ok: Bool, text: String)?
    let required: [HashEntry]
    // Data-Ordner im Originalzustand? Nur Hinweis, blockiert nichts
    let dataList: [DataEntry]
    @Published var dataReport: DataReport?
    @Published var dataChecking = false
    @Published var dataDone = 0
    let steamHashes: Set<String>
    /// Code-Hashes der Em4.exe (code-hashes.txt): gleiche Exe mit anderem Dateikopf/Ressourcen gilt als passend
    let codeHashes: Set<String>

    // Voraussetzungen
    @Published var reqs: [Req] = []
    @Published var waitingForCLT = false
    private var cltTimer: Timer?

    // Ziel
    @Published var useUserApps = false
    @Published var existingApp = false
    /// Alte App(s) „Emergency 4 Bieberfelde (nativ).app“ in /Applications bzw. ~/Applications; nach erfolgreichem Bau in den Papierkorb
    @Published var oldApps: [URL] = Paths.oldApps()
    @Published var trashOld = Paths.env["EM4_SETUP_TRASH_OLD"] != "0"   // Testhilfe: 0 = Häkchen aus
    @Published var oldAppNote: String?

    // Bauen
    @Published var state: BuildState = .idle
    @Published var stepText = "Vorbereitung"
    @Published var stepIndex = 0
    @Published var stepCount = 0
    @Published var percent: Double = 0
    @Published var elapsed: TimeInterval = 0
    @Published var logLines: [String] = []
    @Published var showLog = false
    private var proc: GroupProcess?
    private var startTime = Date()
    private var tick: Timer?
    private var activity: NSObjectProtocol?
    private var logHandle: FileHandle?
    private var pendingLines: [String] = []
    private var flushTimer: Timer?
    private var cancelRequested = false
    private var sawError: String?
    private var sawDone: String?

    init() {
        let kit = Paths.kit
        required = parseHashList(kit.appendingPathComponent("hashes.txt"))
        steamHashes = Set(parseHashList(kit.appendingPathComponent("steam-hashes.txt")).map { $0.sha })
        codeHashes = Set(parseHashList(kit.appendingPathComponent("code-hashes.txt")).filter { $0.file == "Em4.exe" }.map { $0.sha })
        dataList = parseDataList(Paths.dataList)
        let d = Paths.env["EM4_SETUP_GAME"].map { URL(fileURLWithPath: $0) } ?? Paths.defaultGame
        if FileManager.default.fileExists(atPath: d.path) { setGameDir(d) }
        useUserApps = !FileManager.default.isWritableFile(atPath: Paths.systemApplications.path)
    }

    var kitProblem: String? {
        if !FileManager.default.isExecutableFile(atPath: Paths.buildScript.path) && !FileManager.default.fileExists(atPath: Paths.buildScript.path) {
            return "Das Build-Kit fehlt (\(Paths.buildScript.path)). Bitte den Installer neu installieren."
        }
        if required.isEmpty { return "hashes.txt im Kit fehlt oder ist leer." }
        return nil
    }

    // MARK: Navigation
    var canGoNext: Bool {
        switch page {
        case .welcome: return kitProblem == nil
        case .game: return gameReady
        case .requirements: return !reqs.isEmpty && !reqs.contains { $0.level == .fail || $0.level == .pending }
        case .target: return true
        default: return false
        }
    }
    func next() {
        guard canGoNext, let n = Page(rawValue: page.rawValue + 1) else { return }
        goTo(n)
    }
    func goTo(_ n: Page) {
        page = n
        if n == .requirements { refreshRequirements() }
        if n == .target { refreshExisting() }
        if n == .build { startBuild() }
    }
    func back() {
        guard state != .running, page.rawValue > 0, let p = Page(rawValue: page.rawValue - 1) else { return }
        if page == .build { state = .idle }
        page = p
    }

    // MARK: Spielordner
    func chooseGame() {
        let p = NSOpenPanel()
        p.canChooseDirectories = true; p.canChooseFiles = false; p.allowsMultipleSelection = false
        p.message = "Ordner mit Emergency 4 Deluxe (1.3f) wählen"
        p.prompt = "Wählen"
        if let g = gameDir { p.directoryURL = g } else { p.directoryURL = Paths.home }
        if p.runModal() == .OK, let u = p.url { setGameDir(u) }
    }

    var gameReady: Bool {
        !checks.isEmpty && !checking && checks.allSatisfy { $0.state == .ok } && hasData
    }

    func setGameDir(_ dir: URL) {
        gameDir = dir
        let fm = FileManager.default
        var isDir: ObjCBool = false
        hasData = fm.fileExists(atPath: dir.appendingPathComponent("Data").path, isDirectory: &isDir) && isDir.boolValue
        // irgendeine Mod (Ordner unter Mods/ mit e4mod.info); nur ein Hinweis, das Grundspiel läuft auch ohne
        let modsDir = dir.appendingPathComponent("Mods")
        hasMod = ((try? fm.contentsOfDirectory(atPath: modsDir.path)) ?? []).contains {
            fm.fileExists(atPath: modsDir.appendingPathComponent($0).appendingPathComponent("e4mod.info").path)
        }
        steamFound = false; exeHelp = false
        checks = required.map { FileCheck(entry: $0) }
        checking = true
        let req = required, steam = steamHashes, codes = codeHashes
        Task.detached(priority: .userInitiated) { [weak self] in
            for (i, e) in req.enumerated() {
                let url = dir.appendingPathComponent(e.file)
                await MainActor.run { self?.setState(i, .checking) }
                let st: FileState
                if !FileManager.default.fileExists(atPath: url.path) { st = .missing }
                else if let h = sha256(of: url) {
                    if h == e.sha { st = .ok }
                    else if e.file == "Em4.exe" && steam.contains(h) { st = .steam }
                    else if e.file == "Em4.exe", let c = codeHash(of: url), codes.contains(c) { st = .ok }
                    else { st = .wrong }
                } else { st = .wrong }
                await MainActor.run { self?.setState(i, st) }
            }
            await MainActor.run { self?.finishChecking(dir) }
        }
        startDataCheck(dir)
    }

    /// Data gegen die Original-Liste prüfen (im Hintergrund, ~2 GB); Ergebnis + Liste nach data-check.txt
    private func startDataCheck(_ dir: URL) {
        dataReport = nil; dataDone = 0
        guard hasData, !dataList.isEmpty else { dataChecking = false; return }
        dataChecking = true
        let list = dataList
        Task.detached(priority: .utility) { [weak self] in
            let r = checkDataFolder(game: dir, list: list) { d in
                Task { @MainActor in if self?.gameDir == dir { self?.dataDone = max(self?.dataDone ?? 0, d) } }
            }
            if !r.isOriginal {
                try? FileManager.default.createDirectory(at: Paths.logDir, withIntermediateDirectories: true)
                try? r.listing(game: dir).write(to: Paths.dataCheckFile, atomically: true, encoding: .utf8)
            }
            await MainActor.run {
                guard let self, self.gameDir == dir else { return }
                self.dataReport = r; self.dataChecking = false; self.dataDone = r.total
            }
        }
    }
    func showDataList() {
        if FileManager.default.fileExists(atPath: Paths.dataCheckFile.path) { NSWorkspace.shared.activateFileViewerSelecting([Paths.dataCheckFile]) }
    }
    private func setState(_ i: Int, _ s: FileState) {
        guard i < checks.count else { return }
        checks[i].state = s
        if s == .steam { steamFound = true }
    }
    private func finishChecking(_ dir: URL) {
        guard gameDir == dir else { return }
        checking = false
        if let e = checks.first(where: { $0.entry.file == "Em4.exe" }), [.steam, .wrong, .missing].contains(e.state) { exeHelp = true }
    }

    static let patcherRepo = URL(string: "https://github.com/annabelsandford/em4_mem_patch")!
    func openPatcherRepo() { NSWorkspace.shared.open(Model.patcherRepo) }

    /// „Ich habe die Datei schon“: Datei wählen, prüfen, als Em4.exe übernehmen (adoptEm4Exe). Lädt nichts herunter.
    func chooseExeFile() {
        guard let dir = gameDir else { return }
        let p = NSOpenPanel()
        p.canChooseFiles = true; p.canChooseDirectories = false; p.allowsMultipleSelection = false
        p.message = "Datei mit der Em4.exe 1.3f wählen (die Sie selbst bereitgestellt haben)"
        p.prompt = "Übernehmen"
        p.directoryURL = Paths.home.appendingPathComponent("Downloads")
        guard p.runModal() == .OK, let src = p.url else { return }
        let fileHashes = Set(required.filter { $0.file == "Em4.exe" }.map { $0.sha })
        let r = adoptEm4Exe(source: src, gameDir: dir, fileHashes: fileHashes, codeHashes: codeHashes)
        switch r {
        case .alreadyOK: exeMessage = (true, "Die Em4.exe im Spielordner ist schon die Version 1.3f – nichts geändert.")
        case .replaced(let b):
            exeMessage = (true, "Em4.exe übernommen." + (b.map { " Die bisherige Datei liegt als \($0) im Spielordner." } ?? " Eine Sicherung der bisherigen Datei lag schon als Em4-backup.exe vor."))
        case .notPE: exeMessage = (false, "Die gewählte Datei ist kein Windows-Programm. Am Spielordner wurde nichts geändert.")
        case .wrongCode: exeMessage = (false, "Die gewählte Datei ist nicht die Em4.exe 1.3f. Am Spielordner wurde nichts geändert.")
        case .failed(let t): exeMessage = (false, t)
        }
        NSLog("EM4Mac Setup: Em4.exe übernehmen aus %@: %@", src.path, String(describing: r))
        if case .replaced = r { exeHelp = false; setGameDir(dir) }
        if case .alreadyOK = r { exeHelp = false }
    }

    // MARK: Voraussetzungen
    func refreshRequirements() {
        reqs = [
            Req(id: "arch", title: "Apple Silicon und macOS 14 oder neuer", level: .pending, detail: "Wird geprüft …"),
            Req(id: "ram", title: "Arbeitsspeicher", level: .pending, detail: "Wird geprüft …"),
            Req(id: "disk", title: "Freier Speicherplatz (mind. 5 GB)", level: .pending, detail: "Wird geprüft …"),
            Req(id: "clt", title: "Xcode Command Line Tools", level: .pending, detail: "Wird geprüft …"),
        ]
        Task.detached { [weak self] in
            let v = ProcessInfo.processInfo.operatingSystemVersion
            let osOK = v.majorVersion >= 14
            let arch = Sys.isAppleSilicon
            let ram = Sys.ramGB
            let free = Sys.freeGB(at: Paths.home)
            let clt = Sys.commandLineToolsOK
            await MainActor.run {
                guard let self else { return }
                let osText = "macOS \(v.majorVersion).\(v.minorVersion)"
                self.setReq("arch", arch && osOK ? .ok : .fail,
                    arch ? (osOK ? "Apple Silicon, \(osText)" : "\(osText) ist zu alt – benötigt wird macOS 14 oder neuer.")
                         : "Dieser Mac hat keinen Apple-Silicon-Prozessor. Die App läuft nur auf M1 und neuer.")
                let r = String(format: "%.0f GB", ram.rounded())
                if ram >= 15.5 { self.setReq("ram", .ok, "\(r) – ausreichend") }
                else if ram >= 7.5 { self.setReq("ram", .warn, "\(r) – es geht, aber das Bauen braucht bis zu 7 GB und kann länger dauern. Andere Programme besser schließen.") }
                else { self.setReq("ram", .fail, "\(r) – zu wenig. Das Bauen benötigt mindestens 8 GB.") }
                let f = String(format: "%.1f GB frei", free)
                self.setReq("disk", free >= 5 ? .ok : .fail, free >= 5 ? f : "\(f) – bitte mindestens 5 GB freigeben.")
                self.applyCLT(clt)
            }
        }
    }
    private func setReq(_ id: String, _ l: Level, _ d: String) {
        if let i = reqs.firstIndex(where: { $0.id == id }) { reqs[i].level = l; reqs[i].detail = d }
    }
    private func applyCLT(_ ok: Bool) {
        if ok {
            setReq("clt", .ok, "Installiert")
            cltTimer?.invalidate(); cltTimer = nil; waitingForCLT = false
        } else {
            setReq("clt", .fail, waitingForCLT
                ? "Installation läuft – dieses Fenster prüft alle 5 Sekunden, ob sie fertig ist."
                : "Nicht installiert. Sie werden zum Übersetzen der App gebraucht (rund 1 GB, kostenlos von Apple).")
        }
    }
    var cltMissing: Bool { reqs.first(where: { $0.id == "clt" })?.level == .fail }

    func installCLT() {
        Task.detached { _ = Sys.run("/usr/bin/xcode-select", ["--install"]) }
        waitingForCLT = true
        applyCLT(false)
        cltTimer?.invalidate()
        cltTimer = Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { [weak self] _ in
            Task.detached {
                let ok = Sys.commandLineToolsOK
                await MainActor.run { self?.applyCLT(ok) }
            }
        }
    }

    // MARK: Ziel
    var targetDir: URL {
        useUserApps ? Paths.userApplications : Paths.systemApplications
    }
    var systemAppsWritable: Bool { FileManager.default.isWritableFile(atPath: Paths.systemApplications.path) }
    var targetApp: URL { targetDir.appendingPathComponent(Paths.appName) }
    func refreshExisting() { existingApp = FileManager.default.fileExists(atPath: targetApp.path) }

    /// Alte App in den Papierkorb (wiederherstellbar), nie löschen; nicht, solange sie läuft. Daten im Benutzerordner bleiben.
    func trashOldApps() {
        guard trashOld, !oldApps.isEmpty else { return }
        var notes: [String] = [], gone: [URL] = []
        for u in oldApps where FileManager.default.fileExists(atPath: u.path) {
            // Pfade aufgelöst vergleichen (/tmp ↔ /private/tmp, Verknüpfungen), sonst gilt eine laufende App als „nicht laufend“
            let me = u.resolvingSymlinksInPath().standardizedFileURL.path
            let running = NSWorkspace.shared.runningApplications.contains { $0.bundleURL?.resolvingSymlinksInPath().standardizedFileURL.path == me }
            if running {
                writeLog("alte App läuft noch, bleibt: \(u.path)")
                notes.append("„\(u.lastPathComponent)“ läuft noch – bitte beenden und selbst in den Papierkorb legen."); continue
            }
            var dest: NSURL?
            do {
                try FileManager.default.trashItem(at: u, resultingItemURL: &dest)
                writeLog("alte App in den Papierkorb: \(u.path) → \(dest?.path ?? "?")")
                gone.append(u)
            } catch {
                writeLog("alte App nicht in den Papierkorb: \(u.path) (\(error.localizedDescription))")
                notes.append("Die alte App „\(u.lastPathComponent)“ konnte nicht in den Papierkorb gelegt werden (\(error.localizedDescription)). Bitte selbst löschen.")
            }
        }
        if !gone.isEmpty {   // ein Satz, auch wenn die alte App in /Applications und ~/Applications lag
            let home = Paths.home.path
            let dirs = gone.map { d -> String in let p = d.deletingLastPathComponent().path; return p.hasPrefix(home + "/") ? "~" + p.dropFirst(home.count) : p }
            let names = Set(gone.map { $0.lastPathComponent })
            let what = names.count == 1 ? "„\(names.first!)“" : names.sorted().map { "„\($0)“" }.joined(separator: ", ")
            notes.insert(gone.count == 1 ? "Die alte App \(what) (\(dirs[0])) liegt jetzt im Papierkorb."
                                         : "Die alten Apps \(what) (\(dirs.joined(separator: " und "))) liegen jetzt im Papierkorb.", at: 0)
        }
        oldAppNote = notes.isEmpty ? nil : notes.joined(separator: " ")
        oldApps = Paths.oldApps()
    }

    // MARK: Bauen
    func startBuild() {
        guard let game = gameDir else { return }
        state = .running; cancelRequested = false; sawError = nil; sawDone = nil
        logLines = []; pendingLines = []; percent = 0; stepIndex = 0; stepCount = 0
        stepText = "Vorbereitung"; elapsed = 0; startTime = Date()
        try? FileManager.default.createDirectory(at: Paths.logDir, withIntermediateDirectories: true)
        if !FileManager.default.fileExists(atPath: Paths.logFile.path) {
            FileManager.default.createFile(atPath: Paths.logFile.path, contents: nil)
        }
        logHandle = try? FileHandle(forWritingTo: Paths.logFile)
        _ = try? logHandle?.seekToEnd()
        writeLog("=== Setup gestartet \(Date()) – Spiel: \(game.path) → \(targetApp.path)")
        try? FileManager.default.createDirectory(at: targetDir, withIntermediateDirectories: true)

        activity = ProcessInfo.processInfo.beginActivity(
            options: [.idleSystemSleepDisabled, .suddenTerminationDisabled, .userInitiated],
            reason: "EM4Mac wird gebaut")
        tick = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            Task { @MainActor in guard let s = self else { return }; s.elapsed = Date().timeIntervalSince(s.startTime) }
        }
        flushTimer = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.flushLines() }
        }
        let p = GroupProcess()
        p.onOutput = { [weak self] line in DispatchQueue.main.async { MainActor.assumeIsolated { self?.handle(line) } } }
        p.onExit = { [weak self] code in DispatchQueue.main.async { MainActor.assumeIsolated { self?.finished(code) } } }
        proc = p
        var env = ProcessInfo.processInfo.environment
        env["PATH"] = "/usr/bin:/bin:/usr/sbin:/sbin:" + (env["PATH"] ?? "")
        do {
            try p.start("/bin/sh", args: [Paths.buildScript.path, game.path, targetApp.path], env: env)
        } catch {
            sawError = "Das Build-Skript konnte nicht gestartet werden (\(error.localizedDescription))."
            finished(-1)
        }
    }

    private func writeLog(_ s: String) {
        logHandle?.write(Data((s + "\n").utf8))
    }

    private func handle(_ raw: String) {
        let line = raw.trimmingCharacters(in: CharacterSet(charactersIn: "\r"))
        writeLog(line)
        if !line.hasPrefix("@@PCT") { pendingLines.append(line) }
        if line.hasPrefix("@@STEP ") {
            let rest = line.dropFirst(7)
            let parts = rest.split(separator: " ", maxSplits: 1)
            if parts.count == 2 {
                let ij = parts[0].split(separator: "/")
                if ij.count == 2 { stepIndex = Int(ij[0]) ?? stepIndex; stepCount = Int(ij[1]) ?? stepCount }
                stepText = String(parts[1])
            }
        } else if line.hasPrefix("@@PCT ") {
            if let v = Double(line.dropFirst(6).trimmingCharacters(in: .whitespaces)) { percent = max(percent, min(100, v)) }
        } else if line.hasPrefix("@@ERROR") {
            sawError = String(line.dropFirst(7)).trimmingCharacters(in: .whitespaces)
        } else if line.hasPrefix("@@DONE") {
            sawDone = String(line.dropFirst(6)).trimmingCharacters(in: .whitespaces)
        }
    }

    private func flushLines() {
        guard !pendingLines.isEmpty else { return }
        logLines.append(contentsOf: pendingLines.map { $0.hasPrefix("@@") ? "▸ " + $0.dropFirst(2) : $0 })
        pendingLines.removeAll()
        if logLines.count > 500 { logLines.removeFirst(logLines.count - 500) }
    }

    private func finished(_ code: Int32) {
        flushLines()
        tick?.invalidate(); tick = nil; flushTimer?.invalidate(); flushTimer = nil
        if let a = activity { ProcessInfo.processInfo.endActivity(a); activity = nil }
        elapsed = Date().timeIntervalSince(startTime)
        writeLog("=== Ende, Exit-Code \(code), \(Sys.ago(elapsed))")
        // alte App vor dem Schließen des Logs in den Papierkorb, sonst fehlt die Zeile „alte App in den Papierkorb“ im setup.log
        let ok = !cancelRequested && code == 0 && sawDone != nil
        if ok { trashOldApps() }
        try? logHandle?.close(); logHandle = nil
        proc = nil
        if cancelRequested { state = .cancelled }
        else if ok, let d = sawDone { percent = 100; state = .done(d); page = .done }
        else if let e = sawError { state = .failed(e) }
        else if code == 0 { state = .failed("Das Bauen endete ohne Erfolgsmeldung.") }
        else { state = .failed("Das Bauen wurde unerwartet beendet (Code \(code)).") }
    }

    /// Beim Beenden der App: Prozessgruppe sofort beenden
    func killNow() { if let g = proc?.pid, g > 0 { killpg(g, SIGKILL) } }

    func cancel() {
        cancelRequested = true
        stepText = "Wird abgebrochen …"
        proc?.terminateGroup()
    }

    var remaining: TimeInterval? {
        guard state == .running, percent >= 4, elapsed > 20 else { return nil }
        return elapsed / percent * (100 - percent)
    }

    func retry() { state = .idle; startBuild() }
    func showLogFile() {
        if FileManager.default.fileExists(atPath: Paths.logFile.path) {
            NSWorkspace.shared.activateFileViewerSelecting([Paths.logFile])
        } else {
            NSWorkspace.shared.open(Paths.logDir)
        }
    }
    func launchGame() {
        if case .done(let p) = state { NSWorkspace.shared.open(URL(fileURLWithPath: p.isEmpty ? targetApp.path : p)) }
    }
    func quit() { NSApp.terminate(nil) }

    var needsConfirmQuit: Bool { state == .running }
}
