// Model.swift - Zustand und Aktionen des Launchers (Spielstart, FMS-Server, Einstellungen).
import Foundation
import Network
import AppKit
import SwiftUI
import UniformTypeIdentifiers

enum Page { case main, mods, einsaetze, multiplayer, spiel, fms, info }
enum LaunchKind { case normal, direct, multiplayer }

/// Austauschdatei fuer Einstellungen (Export/Import im Launcher): Einsatz-Regler und Spiel-Regler.
/// Bewusst ohne Spielername (muss im Multiplayer verschieden sein), Aufloesung und FMS-Passwort.
struct SettingsFile: Codable {
    struct Spiel: Codable { var music, ui, fx, video, voice: Double; var voiceDefault: Bool; var detail: Int }
    var format = "em4-launcher-settings"
    var version = 1
    var einsaetze: SpecsSettings?
    var spiel: Spiel?
}

struct GameSettings: Equatable {
    var music = 0.2, ui = 0.5, fx = 1.0, video = 1.0, voice = 1.0
    var voiceDefault = true       // e4_voicevolume = -1
    var name = ""
    var detail = 1                // e4_detaillevel / e4_particledetail
}

@MainActor
final class Model: ObservableObject {
    static let resolutions = ["1024x768", "1280x720", "1280x800", "1512x982", "1600x900", "1920x1080", "2560x1440"]

    @Published var cfg: LauncherConfig { didSet { cfg.save() } }
    @Published var page: Page = .main
    /// Alte App(s) neben/in den Programmordnern (OldApp.swift); leer = kein Hinweis
    @Published var oldApps: [String] = []
    func dismissOldAppHint() { cfg.oldAppHintDone = true; oldApps = [] }
    @Published var status = "Bereit."
    @Published var running = false
    /// AssetCheck: Mod-Ordner mit beschädigten Dateinamen (Ordner -> Beispiele) und fehlende Modelle im letzten Spiel
    @Published var mangledMods: [String: [String]] = [:]
    @Published var missingAssets: AssetCheck.Missing?
    @Published var missingAssetsMod = ""
    @Published var gamePid: Int32 = 0

    // FMS
    @Published var fmsRunning = false
    @Published var fmsError: String?
    @Published var fmsLAN: [String] = []
    var fmsPort: Int { Int(Paths.env["EM4_FMS_PORT"] ?? "") ?? cfg.fmsPort }
    private var fms: FMSServer?
    private var fmsModFolder: String?   // Mod, mit dessen Profil der laufende FMS-Server gestartet wurde
    @Published var haResult = ""

    // Mods
    @Published var mods: [ResolvedMod] = []
    @Published var activeMod = ResolvedMod(folder: "", name: nil, version: nil, profile: nil, specsRel: nil, fmsConfig: nil, dataLayer: nil)
    @Published var modMessage = ""
    /// EM4_MOD aus der Umgebung ueberschreibt die Auswahl (Testmodus)
    var modFromEnv: Bool { Paths.env["EM4_MOD"] != nil }

    // Einsaetze
    @Published var specsOriginal: SpecsOriginal?
    @Published var specs = SpecsSettings()
    /// gespeicherte Einsatzregler der aktiven Mod (nil = Original)
    var modSpecs: SpecsSettings? {
        get { activeMod.isBase ? nil : cfg.specsByMod[activeMod.folder.uppercased()] }
        set { guard !activeMod.isBase else { return }; cfg.specsByMod[activeMod.folder.uppercased()] = newValue }
    }
    @Published var specsMessage = ""
    /// Multiplayer: Kontext (Mod, Version, Einsatzliste, _mp-Datei); nil = Mod ohne Profil/_mp-Datei
    @Published var mpContext: MPContext?
    @Published var mpMessage = ""
    @Published var mpInput = ""
    @Published var game = GameSettings()
    @Published var gameMessage = ""
    @Published var screenInfo = ""
    @Published var updateLog = ""
    @Published var updateBusy = false
    @Published var updateOK = false
    @Published var updateTick = 0
    @Published var showInfo = false

    let music = MusicPlayer()
    private var process: Process?

    init() {
        cfg = LauncherConfig.load()
        music.volume = cfg.musicVolume
        music.muted = cfg.musicMuted
        reloadMods()
        loadGameSettings()
        if !cfg.oldAppHintDone && !OldApp.runningAsOld { oldApps = OldApp.find() }
        if let p = Paths.env["EM4_LAUNCHER_PAGE"] {
            page = p == "mods" ? .mods : p == "einsaetze" ? .einsaetze : p == "spiel" ? .spiel : p == "fms" ? .fms : p == "info" ? .info : p == "multiplayer" ? .multiplayer : .main
        }
        let me = self
        Task.detached(priority: .utility) {
            AssetFiles.prepare()
            await me.reloadAssets()
        }
        Task.detached(priority: .utility) {
            let hung = await HungGame.findStuck()
            guard !hung.isEmpty else { return }
            let text = HungGame.message(hung)
            FileHandle.standardError.write(Data("launcher: \(text)\n".utf8))
            await MainActor.run { if !me.running { me.status = text } }
        }
    }

    // MARK: Mods
    /// Mod-Liste neu einlesen, aktive Mod aufloesen, davon abhaengige Einsatz-Regler laden
    func reloadMods() {
        mods = Mods.discover()
        activeMod = Mods.resolve(Paths.mod)
        specsOriginal = activeMod.hasSpecs ? Specs.loadOriginal() : nil
        if let o = specsOriginal { specs = modSpecs ?? Specs.defaults(o) } else { specs = SpecsSettings() }
        specsMessage = ""
        mpContext = MPContext.active(activeMod, sp: specsOriginal)
        mpMessage = ""; mpInput = ""
        let folders = mods.map(\.folder), dir = Mods.modsDir
        DispatchQueue.global(qos: .utility).async {
            var r: [String: [String]] = [:]
            for f in folders { let b = AssetCheck.mangledNames(in: dir + "/" + f); if !b.isEmpty { r[f] = b } }
            DispatchQueue.main.async { self.mangledMods = r }
        }
    }
    /// Auswahl fuer den naechsten Start ("" = Grundspiel)
    func selectMod(_ folder: String) {
        guard !modFromEnv else { return }
        // Einsätze des letzten Spiels gehören zur alten Mod (IDs/Texte passen nicht): FMS soll sie nach dem Wechsel nicht zeigen
        if !running, folder.lowercased() != cfg.mod.lowercased() { try? Data().write(to: URL(fileURLWithPath: Paths.fmsEvents)) }
        cfg.mod = folder
        if fmsRunning { stopFMS(); modMessage = "Statusserver beendet (andere Mod, andere Fahrzeugliste). Bei Bedarf neu starten." }
        else { modMessage = "" }
        reloadMods()
    }
    var hasSpecs: Bool { specsOriginal != nil }
    var hasFMSVehicles: Bool { activeMod.fmsConfig != nil }
    /// Name fuer Beschriftungen, nur bei aktiver Mod
    var modLabel: String? { activeMod.isBase ? nil : activeMod.title }

    func reloadAssets() {
        if !running { music.play() }
    }

    // MARK: Musik
    func setMusicVolume(_ v: Double) { cfg.musicVolume = v; music.volume = v }
    func setMusicMuted(_ m: Bool) { cfg.musicMuted = m; music.muted = m }

    // MARK: Bildschirm
    func screenIndex() -> (Int, NSScreen?) {
        let w = NSApp.windows.first(where: { $0.isVisible && $0.canBecomeMain }) ?? NSApp.windows.first
        let s = w?.screen ?? NSScreen.main
        let i = s.flatMap { NSScreen.screens.firstIndex(of: $0) } ?? 0
        return (i, s)
    }
    func updateScreenInfo() {
        let (i, s) = screenIndex()
        if let f = s?.frame { screenInfo = "Bildschirm \(i + 1) von \(NSScreen.screens.count): \(Int(f.width))×\(Int(f.height)) Punkte" }
    }

    // MARK: Spielstart
    func scriptPath(_ name: String) -> String { Paths.scriptsDir + "/" + name }

    func launch(_ kind: LaunchKind, scriptOverride: String? = nil, extraEnv: [String: String] = [:]) {
        guard !running else { return }
        let fm = FileManager.default
        let exe = Paths.em4Binary
        guard fm.isExecutableFile(atPath: exe) else { status = "Spiel-Programm nicht gefunden: \(exe)"; return }
        var script: String?
        switch kind {
        case .direct: script = activeMod.directScript.map(scriptPath)
        case .multiplayer: script = activeMod.multiplayerScript.map(scriptPath)   // ohne Skript: normaler Start
        case .normal: script = nil
        }
        if let o = scriptOverride { script = o }
        if let s = script, !fm.fileExists(atPath: s) { status = "Startskript fehlt: \(s)"; return }

        // Einsatz-Overlay aus dem Original neu ableiten (greift bei Mod-Updates)
        activeMod = Mods.resolve(Paths.mod)
        // ohne eigene Einstellungen dieser Mod: Overlay weg (vorher blieb ein altes liegen – z. B. Bieberfelde-Werte bei Fuchsburg)
        // „Mit Windows-Spielern“: auch die Einzelspieler-Datei bleibt Original - sie geht in die MP-Prüfsumme ein (Test 21.12.2026)
        if let o = specsOriginal, hasSpecs, let sp = modSpecs, !cfg.mpWindowsCompat { _ = try? Specs.writeOverlay(o, sp) } else { Specs.removeOverlay() }
        // MP-Overlay (fp_params_endless_mp.xml) aus denselben Einstellungen: bei Host und Mitspieler byte-gleich, sonst CONTENTMISMATCH
        mpContext = MPContext.active(activeMod, sp: specsOriginal)
        if let c = mpContext, !cfg.mpWindowsCompat { MPConfig.writeOverlay(c, modSpecs) } else { MPConfig.removeOverlay() }
        // Skript-Patches (Fuchsburg-Leistungs-Patch): Overlay aus dem Original neu erzeugen bzw. entfernen
        let patchNote = ScriptPatches.syncActive(activeMod, off: cfg.scriptPatchesOff, on: cfg.scriptPatchesOn)
        // Aufteilung der Wachen (nur Host, src/fix_mpaufteilung.c): Datei schreiben bzw. entfernen
        MPSplit.sync(activeMod, cfg.mpSplitByMod[activeMod.folder.uppercased()])

        var env = Paths.env
        env["EM4_BUILD"] = Paths.resources
        // Leer = Grundspiel: em4-run setzt EM4_MOD dann nicht auf einen Standard (${EM4_MOD-...} unterscheidet leer/ungesetzt)
        env["EM4_MOD"] = activeMod.folder
        if let d = activeMod.dataLayer { env["EM4_DATA_LAYER"] = d } else { env.removeValue(forKey: "EM4_DATA_LAYER") }
        for k in ["EM4_SCRIPT", "EM4_AUTORES", "EM4_DISPLAY", "EM4_WINDOW"] { env.removeValue(forKey: k) }
        if let s = script { env["EM4_SCRIPT"] = s }
        for k in ["EM4_KARTIERER", "EM4_KARTIERER_HALF", "EM4_KARTIERER_HOEHE", "EM4_KARTIERER_WARTE"] where Paths.env[k] == nil { env.removeValue(forKey: k) }
        for (k, v) in extraEnv { env[k] = v }
        // Leistungsprotokoll: fps/Ruckler alle 5 s und Zusammenfassung beim Beenden in em4.log
        if env["HLE_GLFPS"] == nil { env["HLE_GLFPS"] = "1" }
        // Bildrate (opengl32.c pace_frame): im Vordergrund und ohne Fokus; aus der Umgebung des Launchers gesetzt hat Vorrang
        if Paths.env["HLE_FPS_CAP"] == nil { env["HLE_FPS_CAP"] = String(max(0, cfg.fpsCap)) }
        if Paths.env["HLE_BG_FPS"] == nil { env["HLE_BG_FPS"] = String(max(0, cfg.bgFps)) }
        if cfg.windowed { env["EM4_WINDOW"] = "1" }
        if cfg.resolution == "auto" {
            env["EM4_AUTORES"] = "1"
            env["EM4_DISPLAY"] = String(screenIndex().0)
        } else {
            let p = cfg.resolution.split(separator: "x").compactMap { Int($0) }
            if p.count == 2 { _ = try? GameCfg.write(["r_xres": "\(p[0])", "r_yres": "\(p[1])"]) }
        }
        _ = try? GameCfg.write(["r_fullscreen": cfg.windowed ? "0" : "1"])

        // Log: <logName>.log (em4.log, Test-App em4-test.log), das vorherige als .log.1
        let logs = Paths.logs
        try? fm.createDirectory(atPath: logs, withIntermediateDirectories: true)
        let log = Paths.logFile
        if fm.fileExists(atPath: log) { try? fm.removeItem(atPath: log + ".1"); try? fm.moveItem(atPath: log, toPath: log + ".1") }
        fm.createFile(atPath: log, contents: nil)
        guard let fh = FileHandle(forWritingAtPath: log) else { status = "Log nicht beschreibbar: \(log)"; return }

        let p = Process()
        p.executableURL = URL(fileURLWithPath: exe)
        p.environment = env
        p.standardOutput = fh; p.standardError = fh; p.standardInput = FileHandle.nullDevice
        p.terminationHandler = { [weak self] proc in
            let code = proc.terminationStatus
            Task { @MainActor in self?.gameEnded(code) }
        }
        // FMS: alte Einsaetze (frueherer Programmstart, anderes Spiel/Mod) duerfen nie stehen bleiben
        try? Data().write(to: URL(fileURLWithPath: Paths.fmsEvents))
        for f in [Paths.fmsVehicles, Paths.fmsGameMap] { try? FileManager.default.removeItem(atPath: f) }   // das Spiel legt sie neu an
        if fmsRunning, fmsModFolder != activeMod.folder { stopFMS(); startFMS(openBrowser: false) } else { fms?.newGame() }
        do { try p.run() } catch { status = "Start fehlgeschlagen: \(error.localizedDescription)"; return }
        process = p; gamePid = p.processIdentifier; running = true
        FileHandle.standardError.write(Data("launcher: Spiel gestartet, pid \(p.processIdentifier)\n".utf8))
        music.stop()
        let modPart = modLabel.map { " (Mod \($0))" } ?? ""
        switch kind {
        case .direct: status = "Spiel läuft\(modPart), Direktstart."
        case .multiplayer: status = script == nil ? "Spiel läuft\(modPart). Multiplayer im Hauptmenü wählen." : "Spiel läuft\(modPart), Multiplayer-Menü."
        case .normal: status = "Spiel läuft\(modPart)."
        }
        if !patchNote.isEmpty { status += " " + patchNote }
    }

    func revealLog() {
        let log = Paths.logFile
        if FileManager.default.fileExists(atPath: log) { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: log)]) }
        else { NSWorkspace.shared.open(URL(fileURLWithPath: Paths.logs, isDirectory: true)) }
    }

    private func gameEnded(_ code: Int32) {
        // „Spiel beenden“ im Launcher = SIGTERM: das Spiel endet dann mit 143 (128 + 15, geordnet) oder 15 (ältere Spiele)
        let byUs = terminating && (code == 143 || code == SIGTERM)
        running = false; process = nil; gamePid = 0; terminating = false
        missingAssets = AssetCheck.installMissing(log: Paths.gameLogfile); missingAssetsMod = modLabel ?? "Grundspiel"
        status = code == 0 || byUs ? "Spiel beendet." : "Spiel beendet (Code \(code)). Log: \(Paths.logFile)"
        loadGameSettings()
        music.play()
        if let job = kartiererJob { kartiererFinish(job, cancelled: byUs) }
    }

    // MARK: Kartierer (Luftbild der Freispiel-Karte, launcher/Kartierer.swift + src/fix_kartierer.c)
    @Published var kartiererState = ""          // Fortschritt/Ergebnis für die FMS-Seite des Launchers
    @Published var kartiererBusy = false
    @Published var aerialQuality: Kartierer.Quality = Kartierer.Quality(rawValue: Paths.env["EM4_LAUNCHER_KARTIERER_Q"] ?? "") ?? .fein
    private var kartiererJob: (key: String, dir: String, quality: Kartierer.Quality)?
    private var kartiererTimer: Timer?
    private var kartiererConverting = false
    var aerialMapCacheDir: String { Paths.user + "/fms-karten" }

    /// Freispiel-Karte der aktiven Mod (bzw. des Grundspiels), für die ein Luftbild erstellt werden kann
    /// Karten der aktiven Mod, die der Kartierer fotografieren kann (Freispiel, Mehrspieler, Einsätze); Auswahl per aerialMapKey
    var aerialMaps: [FMSMapSource] { FMSMapSource.locateAll(game: Paths.game, modFolder: activeMod.folder, modTitle: activeMod.title) }
    @Published var aerialMapKey: String = Paths.env["EM4_LAUNCHER_KARTIERER_KARTE"] ?? ""
    var aerialMapSource: FMSMapSource? {
        let all = aerialMaps
        return all.first(where: { $0.key == aerialMapKey || $0.mapName == aerialMapKey }) ?? all.first
    }
    func aerialMapDate(_ src: FMSMapSource) -> Date? {
        (try? FileManager.default.attributesOfItem(atPath: Kartierer.overviewPath(cacheDir: aerialMapCacheDir, key: src.key))[.modificationDate]) as? Date
    }
    func aerialMapInfo(_ src: FMSMapSource) -> Kartierer.PyramidInfo? { Kartierer.pyramidInfo(cacheDir: aerialMapCacheDir, key: src.key) }

    func createAerialMap() {
        guard !running, !kartiererBusy else { return }
        guard let src = aerialMapSource else { kartiererState = "Keine Freispiel-Karte gefunden."; return }
        let q = aerialQuality
        let fm = FileManager.default, dir = Kartierer.tilesDir(cacheDir: aerialMapCacheDir, key: src.key)
        try? fm.removeItem(atPath: dir)
        do {
            try fm.createDirectory(atPath: dir, withIntermediateDirectories: true)
            try Kartierer.script(mod: !activeMod.isBase, map: src.mapName).write(toFile: dir + "/kartierer.txt", atomically: true, encoding: .utf8)
        } catch { kartiererState = "Ordner nicht anlegbar: \(error.localizedDescription)"; return }
        kartiererJob = (src.key, dir, q)
        launch(.normal, scriptOverride: dir + "/kartierer.txt",
               extraEnv: ["EM4_KARTIERER": dir, "EM4_KARTIERER_HALF": String(format: "%.0f", src.half), "EM4_KARTIERER_HOEHE": String(q.height)])
        guard running else { kartiererJob = nil; return }
        kartiererBusy = true
        kartiererState = "Spiel startet und lädt die Karte \(src.title) …"
        status = "Luftbild wird erstellt – bitte nicht ins Spielfenster klicken."
        kartiererTimer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self, let p = Kartierer.readPlan(dir), p.nx > 0 else { return }
                self.kartiererState = "Kachel \(p.tiles.count) von \(p.nx * p.ny) aufgenommen …"
                // Aufnahmen schon jetzt in JPEG umwandeln (PPM = 4–17 MB je Stück), im Hintergrund, nie doppelt
                guard !self.kartiererConverting else { return }
                self.kartiererConverting = true
                Task.detached { Kartierer.convertShots(dir); await MainActor.run { self.kartiererConverting = false } }
            }
        }
    }

    private func kartiererFinish(_ job: (key: String, dir: String, quality: Kartierer.Quality), cancelled: Bool) {
        kartiererTimer?.invalidate(); kartiererTimer = nil
        kartiererJob = nil
        let cache = aerialMapCacheDir
        kartiererState = "Luftbild wird zusammengesetzt …"
        Task.detached {
            while await MainActor.run(body: { self.kartiererConverting }) { try? await Task.sleep(nanoseconds: 200_000_000) }
            let err = Kartierer.stitch(dir: job.dir, cacheDir: cache, key: job.key, size: job.quality.size, quality: job.quality.rawValue) { t in
                Task { @MainActor in self.kartiererState = t }
            }
            if err == nil || cancelled { try? FileManager.default.removeItem(atPath: job.dir) }
            await MainActor.run {
                self.kartiererBusy = false
                if let e = err {
                    self.kartiererState = cancelled ? "Abgebrochen." : "Luftbild nicht erstellt: \(e)"
                } else {
                    self.kartiererState = "Luftbild fertig (\(job.quality.size) px) – die FMS-Karte zeigt es ab sofort."
                    self.status = "Luftbild erstellt."
                }
            }
        }
    }

    private var terminating = false
    func terminateGame() { guard let p = process else { return }; terminating = true; p.terminate() }

    /// Testhilfe EM4_LAUNCHER_ACTION=flow (tools/test_fms_flow.sh): Ablauf wie ein Spieler, Schritt für Schritt –
    /// Mod wählen (wie Klick in der Mod-Liste), FMS starten (wie der FMS-Knopf), Spiel mit Skript starten, Spielende abwarten.
    /// spec = "<mod|base>=<skript>;…" ; Marken "launcher: flow …" mit Unix-Zeit auf stderr, am Ende exit(0).
    func runFlow(_ spec: String, fms: Bool) async {
        func say(_ t: String) { FileHandle.standardError.write(Data("launcher: flow \(Int(Date().timeIntervalSince1970)) \(t)\n".utf8)) }
        for (i, step) in spec.split(separator: ";").enumerated() {
            let kv = step.split(separator: "=", maxSplits: 1).map(String.init)
            guard kv.count == 2 else { say("FEHLER Schritt \(step)"); exit(2) }
            let folder = kv[0] == "base" ? "" : kv[0]
            selectMod(folder)
            say("schritt \(i + 1) mod=\(kv[0]) gewaehlt fms=\(fmsRunning)")
            if fms && !fmsRunning {
                startFMS(openBrowser: false)
                for _ in 0..<100 where !fmsRunning { try? await Task.sleep(nanoseconds: 100_000_000) }
                say("schritt \(i + 1) fms=\(fmsRunning)")
                try? await Task.sleep(nanoseconds: 3_000_000_000)   // Zeit für einen Blick auf die Liste vor dem Start
            }
            launch(.direct, scriptOverride: kv[1])
            guard running else { say("FEHLER Start: \(status)"); exit(3) }
            say("schritt \(i + 1) spiel gestartet")
            while running { try? await Task.sleep(nanoseconds: 500_000_000) }
            say("schritt \(i + 1) spiel beendet: \(status)")
            try? await Task.sleep(nanoseconds: 3_000_000_000)
        }
        say("ende"); stopFMS(); exit(0)
    }

    // MARK: FMS
    func toggleFMS() { fmsRunning ? stopFMS() : startFMS() }

    func startFMS(openBrowser: Bool = true) {
        guard !fmsRunning else { return }
        fmsError = nil
        let port = UInt16(clamping: fmsPort)
        activeMod = Mods.resolve(Paths.mod)
        let s = FMSServer(port: port, password: cfg.fmsPassword, configPath: activeMod.fmsConfig, logPath: Paths.gameLogfile,
                          eventsPath: Paths.fmsEvents, langDirs: Paths.langDirs,
                          logIncidents: activeMod.logIncidents.flatMap { LogIncidentParser(profile: $0, modDir: Mods.modsDir + "/" + activeMod.folder) })
        // EM4_FMS_FORCE=1 (Tests): Einsätze und Karte auch für Profile, die sie (noch) abschalten (Fuchsburg)
        let force = Paths.env["EM4_FMS_FORCE"] == "1"
        s.maps = activeMod.profile?.fmsMap == false && !force ? [] : FMSMapSource.locateAll(game: Paths.game, modFolder: activeMod.folder, modTitle: activeMod.title)
        s.showIncidents = force || (activeMod.profile?.fmsIncidents ?? true)
        s.markers = FMSMarkerStore(path: Paths.user + "/fms-marker.json")
        s.vehiclesPath = Paths.fmsVehicles
        s.gameMapPath = Paths.fmsGameMap
        s.mapCacheDir = Paths.user + "/fms-karten"
        s.syncPeer = cfg.fmsSyncPeer.trimmingCharacters(in: .whitespaces).isEmpty ? nil : cfg.fmsSyncPeer
        s.ffmpeg = Paths.ffmpeg
        let hook = FMSNotifier(urlString: Paths.env["EM4_HA_WEBHOOK"] ?? cfg.haWebhookURL, events: Set(cfg.haEvents))
        hook.onResult = { [weak self] r in Task { @MainActor in self?.haResult = r } }
        if hook.active { s.emitter = { [hook] o in hook.emit(o) } }
        if let t = Paths.env["EM4_FMS_LAGE_S"], let v = Double(t) { s.lageInterval = max(1, v) }
        let lageTest = Paths.env["EM4_FMS_LAGE_TEST"] == "1"
        s.gameActive = { lageTest || Updater.gameRunning() }
        s.onReady = { [weak self] err in
            Task { @MainActor in
                guard let self = self else { return }
                if let e = err { self.fmsError = e; self.fmsRunning = false; self.fms?.stop(); self.fms = nil }
                else {
                    self.fmsLAN = FMSServer.lanAddresses()
                    self.fmsRunning = true
                    FileHandle.standardError.write(Data("launcher: FMS-Server bereit auf Port \(port)\n".utf8))
                    if openBrowser, Paths.env["EM4_LAUNCHER_NOOPEN"] != "1", let u = URL(string: self.localURL(withToken: true)) { NSWorkspace.shared.open(u) }
                }
            }
        }
        fms = s
        fmsModFolder = activeMod.folder
        s.advertise = Paths.env["EM4_FMS_BONJOUR"] != "0"
        s.start()
        s.startSync()
        if s.advertise { browseFMS() }
    }
    func testWebhook() {
        let h = FMSNotifier(urlString: cfg.haWebhookURL, events: Set(FMSEventKind.all))
        guard h.active else { haResult = "Keine gültige URL (http://… oder https://…)"; return }
        haResult = "wird gesendet …"
        h.onResult = { [weak self] r in Task { @MainActor in self?.haResult = r } }
        h.emit(FMSNotifier.testPayload(), force: true)
        webhookKeep = h
    }
    private var webhookKeep: FMSNotifier?
    func stopFMS() { fms?.stop(); fms = nil; fmsRunning = false; fmsBrowser?.cancel(); fmsBrowser = nil; fmsPeers = [] }

    // MARK: andere FMS im Netz (Bonjour, für den Marker-Abgleich im Multiplayer)
    struct FMSPeer: Hashable, Identifiable { let name: String; let address: String; var id: String { address } }
    @Published var fmsPeers: [FMSPeer] = []
    private var fmsBrowser: NWBrowser?
    func browseFMS() {
        guard fmsBrowser == nil else { return }
        let b = NWBrowser(for: .bonjourWithTXTRecord(type: FMSServer.bonjourType, domain: nil), using: .tcp)
        let own = Set(FMSServer.lanAddresses())
        let myPort = String(fmsPort)
        b.browseResultsChangedHandler = { [weak self] results, _ in
            var list: [FMSPeer] = []
            for r in results {
                guard case .bonjour(let txt) = r.metadata, let port = txt["port"] else { continue }
                let ips = (txt["ips"] ?? "").split(separator: ",").map(String.init)
                if port == myPort, ips.contains(where: { own.contains($0) }) || ips.isEmpty { continue }   // das eigene
                guard let ip = ips.first(where: { !own.contains($0) }) ?? ips.first else { continue }
                list.append(FMSPeer(name: txt["name"] ?? ip, address: "\(ip):\(port)"))
            }
            Task { @MainActor in
                guard let self else { return }
                let sorted = Array(Set(list)).sorted { $0.name < $1.name }
                if sorted != self.fmsPeers {
                    for p in sorted where !self.fmsPeers.contains(p) {
                        FileHandle.standardError.write(Data("launcher: FMS im Netz gefunden: \(p.name) \(p.address)\n".utf8))
                    }
                    self.fmsPeers = sorted
                }
            }
        }
        b.start(queue: .main)
        fmsBrowser = b
    }
    /// Abgleich-Partner setzen (Einstellung + sofort im laufenden Server)
    func applySyncPeer(_ address: String) {
        cfg.fmsSyncPeer = address
        fms?.syncPeer = address.trimmingCharacters(in: .whitespaces).isEmpty ? nil : address
        fms?.startSync()
    }

    func localURL(withToken: Bool) -> String {
        var u = "http://localhost:\(fmsPort)/"
        if withToken, !cfg.fmsPassword.isEmpty {
            let q = cfg.fmsPassword.addingPercentEncoding(withAllowedCharacters: CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-._~"))) ?? ""
            u += "?k=" + q
        }
        return u
    }
    var lanURLs: [String] { fmsLAN.map { "http://\($0):\(fmsPort)/" } }
    func copy(_ s: String) { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(s, forType: .string) }

    // MARK: Einsaetze
    func specsDefaults() { if let o = specsOriginal { specs = Specs.defaults(o) } }
    func specsPreset(_ name: String) {
        guard let o = specsOriginal else { return }
        var s = Specs.defaults(o)
        switch name {
        case "ruhig": s.globalMul = 0.5; s.intensity = 25
        case "daueralarm": s.globalMul = 3; s.intensity = 90
        default: break
        }
        specs = s
    }
    func saveSpecs() {
        guard let o = specsOriginal else { specsMessage = "Keine Einsatzdatei für diese Mod."; return }
        if !specs.enabled.values.contains(true) { specsMessage = "Mindestens eine Einsatzart muss aktiv sein."; return }
        do {
            modSpecs = specs
            if cfg.mpWindowsCompat {
                Specs.removeOverlay(); MPConfig.removeOverlay()
                specsMessage = "Gespeichert. Gilt erst, wenn „Mit Windows-Spielern“ aus ist."
                return
            }
            let wrote = try Specs.writeOverlay(o, specs)
            if let c = mpContext, !cfg.mpWindowsCompat { MPConfig.writeOverlay(c, specs) }
            specsMessage = wrote ? "Gespeichert (Overlay geschrieben)." : "Entspricht dem Original, Overlay entfernt."
        } catch { specsMessage = "Fehler: \(error.localizedDescription)" }
    }
    // MARK: Multiplayer-Code
    /// Einstellungen, die beim naechsten Spielstart gelten (gespeichert), sonst Standard
    var savedSpecs: SpecsSettings? { modSpecs ?? specsOriginal.map { Specs.defaults($0) } }
    var mpCode: String? { mpContext.flatMap { c in savedSpecs.map { MPConfig.encode(c, $0) } } }
    var mpFingerprint: String? {
        guard let c = mpContext else { return nil }
        if cfg.mpWindowsCompat { return MPConfig.fingerprint(c.mpOriginalBytes) }
        return savedSpecs.map { MPConfig.mpFile(c, $0).fingerprint }
    }
    /// true: die MP-Einsatzdatei ist das Original der Mod, Windows-Spieler mit unveränderter Mod können beitreten
    var mpIsOriginal: Bool {
        guard let c = mpContext else { return true }
        return cfg.mpWindowsCompat || savedSpecs.map { MPConfig.mpFile(c, $0).overlay == nil } ?? true
    }
    func setWindowsCompat(_ on: Bool) {
        cfg.mpWindowsCompat = on
        if !on, let o = specsOriginal, hasSpecs, let sp = modSpecs { _ = try? Specs.writeOverlay(o, sp) } else { Specs.removeOverlay() }
        if let c = mpContext, !on { MPConfig.writeOverlay(c, modSpecs) } else { MPConfig.removeOverlay() }
    }
    var specsUnsaved: Bool {
        guard let c = mpContext else { return false }
        return MPConfig.encode(c, specs) != mpCode
    }
    func applyMPCode() {
        guard let c = mpContext else { return }
        if running || Updater.gameRunning() { mpMessage = "Das Spiel läuft. Erst beenden, dann Code übernehmen."; return }
        do {
            let s = try MPConfig.decode(c, mpInput)
            if !s.enabled.values.contains(true) { mpMessage = "Der Code schaltet alle Einsatzarten aus, das geht nicht."; return }
            specs = s
            saveSpecs()
            mpInput = ""
            mpMessage = "Code übernommen und gespeichert. Gilt ab dem nächsten Spielstart."
        } catch { mpMessage = error.localizedDescription }
    }
    func resetSpecs() {
        Specs.removeOverlay()
        MPConfig.removeOverlay()
        specsDefaults()
        modSpecs = nil
        specsMessage = "Zurückgesetzt, Overlay gelöscht."
    }

    // MARK: Spieleinstellungen (em4.cfg)
    private func d(_ t: String, _ k: String) -> Double? { GameCfg.value(k, in: t).flatMap { Double($0) } }
    func loadGameSettings() {
        guard let t = GameCfg.sourceText() else { return }
        var g = GameSettings()
        g.music = d(t, "a_musicvolume") ?? g.music
        g.ui = d(t, "a_2dvolume") ?? g.ui
        g.fx = d(t, "a_3dvolume") ?? g.fx
        g.video = d(t, "a_videovolume") ?? g.video
        if let v = d(t, "e4_voicevolume"), v >= 0 { g.voice = v; g.voiceDefault = false }
        g.name = (GameCfg.value("e4_playername", in: t) ?? "")
            .replacingOccurrences(of: "&quot;", with: "\"").replacingOccurrences(of: "&lt;", with: "<")
            .replacingOccurrences(of: "&gt;", with: ">").replacingOccurrences(of: "&amp;", with: "&")
        g.detail = Int(GameCfg.value("e4_detaillevel", in: t) ?? "") ?? g.detail
        game = g
    }
    func saveGameSettings() {
        guard !running else { gameMessage = "Während das Spiel läuft, nicht möglich (es schreibt die Datei beim Beenden)."; return }
        var ch: [String: String] = [
            "a_musicvolume": XMLPatch.fmt(game.music), "a_2dvolume": XMLPatch.fmt(game.ui),
            "a_3dvolume": XMLPatch.fmt(game.fx), "a_videovolume": XMLPatch.fmt(game.video),
            "e4_voicevolume": game.voiceDefault ? "-1." : XMLPatch.fmt(game.voice),
            "e4_playername": GameCfg.xmlEscape(game.name),
            "e4_detaillevel": "\(game.detail)", "e4_particledetail": "\(game.detail)",
            "r_fullscreen": cfg.windowed ? "0" : "1",
        ]
        let p = cfg.resolution.split(separator: "x").compactMap { Int($0) }
        if cfg.resolution != "auto", p.count == 2 { ch["r_xres"] = "\(p[0])"; ch["r_yres"] = "\(p[1])" }
        do {
            let n = try GameCfg.write(ch)
            gameMessage = n == 0 ? "Keine Änderung." : "Gespeichert (\(n) Werte, Sicherung em4.cfg.bak)."
        } catch { gameMessage = "Fehler: \(error.localizedDescription)" }
    }

    // MARK: Einstellungen exportieren/importieren (JSON)
    @Published var transferMessage = ""

    func exportSettings() {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.json]
        panel.nameFieldStringValue = "EM4-Einstellungen.json"
        panel.message = "Einsatz- und Spiel-Regler exportieren (ohne Spielername und Auflösung)"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        exportSettings(to: url)
    }
    func exportSettings(to url: URL) {
        let g = game
        let f = SettingsFile(einsaetze: specsOriginal == nil ? nil : specs,
                             spiel: .init(music: g.music, ui: g.ui, fx: g.fx, video: g.video, voice: g.voice,
                                          voiceDefault: g.voiceDefault, detail: g.detail))
        do {
            let enc = JSONEncoder(); enc.outputFormatting = [.prettyPrinted, .sortedKeys]
            try enc.encode(f).write(to: url, options: .atomic)
            transferMessage = "Exportiert: \(url.lastPathComponent)"
        } catch { transferMessage = "Export fehlgeschlagen: \(error.localizedDescription)" }
    }

    func importSettings() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json]
        panel.allowsMultipleSelection = false
        panel.message = "Einstellungsdatei (EM4-Einstellungen.json) wählen"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        importSettings(from: url)
    }
    func importSettings(from url: URL) {
        guard let data = try? Data(contentsOf: url),
              let f = try? JSONDecoder().decode(SettingsFile.self, from: data), f.format == "em4-launcher-settings" else {
            transferMessage = "Keine gültige Einstellungsdatei: \(url.lastPathComponent)"; return
        }
        var parts: [String] = []
        if let e = f.einsaetze, let o = specsOriginal {
            // nur bekannte Einsatzarten, Werte in den Reglerbereichen
            var s = Specs.defaults(o)
            for ev in o.events {
                if let v = e.enabled[ev.name] { s.enabled[ev.name] = v }
                if let v = e.freqFactor[ev.name] { s.freqFactor[ev.name] = min(3, max(0, v)) }
            }
            s.globalMul = min(4, max(0, e.globalMul))
            s.intensity = min(100, max(0, e.intensity))
            specs = s
            saveSpecs()
            parts.append("Einsätze")
        }
        if let g = f.spiel {
            func c(_ v: Double) -> Double { min(1, max(0, v)) }
            game.music = c(g.music); game.ui = c(g.ui); game.fx = c(g.fx); game.video = c(g.video); game.voice = c(g.voice)
            game.voiceDefault = g.voiceDefault
            game.detail = min(2, max(0, g.detail))
            if running { parts.append("Spiel (nur übernommen: Spiel läuft, nach dem Beenden unter Spiel speichern)") } else { saveGameSettings(); parts.append("Spiel") }
        }
        transferMessage = parts.isEmpty ? "Datei enthält keine passenden Einstellungen." : "Importiert und gespeichert: " + parts.joined(separator: ", ")
    }
}
