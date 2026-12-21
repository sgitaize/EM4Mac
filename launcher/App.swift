// App.swift - Einstieg, Fenster, Testhilfen (EM4_LAUNCHER_MUTE / _SNAPSHOT / _SIZE / _ACTION / _FMS)
import SwiftUI
import AppKit

final class AppDelegate: NSObject, NSApplicationDelegate {
    var model: Model?
    func applicationDidFinishLaunching(_ n: Notification) {
        let snapshot = Paths.env["EM4_LAUNCHER_SNAPSHOT"]
        NSApp.setActivationPolicy(snapshot != nil ? .accessory : .regular)
        if snapshot == nil { NSApp.activate(ignoringOtherApps: true) }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak self] in self?.afterLaunch() }
        if let path = snapshot {
            // EM4_LAUNCHER_SIZE=BxH: Fenstergröße für den Snapshot (prüft das Verhalten beim Skalieren)
            if let sz = Paths.env["EM4_LAUNCHER_SIZE"]?.split(separator: "x").compactMap({ Double($0) }), sz.count == 2 {
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) { NSApp.windows.first?.setContentSize(NSSize(width: sz[0], height: sz[1])) }
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 2.2) { Self.snapshot(path) }
        }
    }
    func applicationShouldTerminateAfterLastWindowClosed(_ app: NSApplication) -> Bool { true }
    /// Laufender Mod-Download: vor dem Beenden fragen (sonst bricht er ab)
    func applicationShouldTerminate(_ app: NSApplication) -> NSApplication.TerminateReply {
        MainActor.assumeIsolated {
            let st = ModCatalogStore.shared
            guard st.isBusy else { return .terminateNow }
            let a = NSAlert()
            a.messageText = "Mod-Download läuft noch"
            a.informativeText = "„\(st.busyName ?? "Mod")“ wird gerade installiert (\(st.statusText)). Beim Beenden wird die Installation abgebrochen; der Spielordner bleibt unverändert."
            a.addButton(withTitle: "Weiterladen"); a.addButton(withTitle: "Abbrechen und beenden")
            if a.runModal() == .alertFirstButtonReturn { return .terminateCancel }
            st.cancel(); return .terminateNow
        }
    }
    func applicationWillTerminate(_ n: Notification) { MainActor.assumeIsolated { model?.stopFMS() } }

    @MainActor func afterLaunch() {
        guard let m = model else { return }
        DispatchQueue.global(qos: .utility).async { ModCatalog.cleanupStaleWork() }
        m.updateScreenInfo()
        if Paths.env["EM4_LAUNCHER_FMS"] == "1" { m.startFMS() }
        switch Paths.env["EM4_LAUNCHER_ACTION"] ?? "" {
        case "start": m.launch(.normal)
        case "quick", "direct": m.launch(.direct)
        case "mp": m.launch(.multiplayer)
        case "kartierer":   // Testhilfe (tools/test_kartierer.sh): Luftbild der aktiven Mod erstellen wie der Knopf, Ergebnis auf stderr, exit
            m.createAerialMap()
            Task { @MainActor in
                let t0 = Date()
                FileHandle.standardError.write(Data("launcher: kartierer start busy=\(m.kartiererBusy) \(m.kartiererState)\n".utf8))
                while m.kartiererBusy, Date().timeIntervalSince(t0) < 1800 { try? await Task.sleep(nanoseconds: 1_000_000_000) }
                let ok = m.aerialMapSource.flatMap { m.aerialMapDate($0) }.map { $0 >= t0 } ?? false
                FileHandle.standardError.write(Data("launcher: kartierer \(ok ? "OK" : "FEHLER") \(m.kartiererState)\n".utf8))
                exit(ok ? 0 : 1)
            }
        case "flow": Task { await m.runFlow(Paths.env["EM4_LAUNCHER_FLOW"] ?? "", fms: Paths.env["EM4_LAUNCHER_FLOW_FMS"] != "0") }
        case "savespecs":   // Testhilfe: Preset/Schalter anwenden, speichern, beenden
            m.specsPreset(Paths.env["EM4_LAUNCHER_SPECS_PRESET"] ?? "standard")
            for n in (Paths.env["EM4_LAUNCHER_SPECS_OFF"] ?? "").split(separator: ",") { m.specs.enabled[String(n)] = false }
            for n in (Paths.env["EM4_LAUNCHER_SPECS_ON"] ?? "").split(separator: ",") { m.specs.enabled[String(n)] = true }
            for kv in (Paths.env["EM4_LAUNCHER_SPECS_FREQ"] ?? "").split(separator: ",") {
                let p = kv.split(separator: "="); if p.count == 2, let v = Double(p[1]) { m.specs.freqFactor[String(p[0])] = v }
            }
            print("Einsatzarten: \(m.specsOriginal?.events.count ?? 0)")
            m.saveSpecs(); print(m.specsMessage); exit(0)
        case "exportsettings":   // Testhilfe: EM4_LAUNCHER_FILE schreiben (ohne Dialog), beenden
            m.exportSettings(to: URL(fileURLWithPath: Paths.env["EM4_LAUNCHER_FILE"] ?? "settings.json")); print(m.transferMessage); exit(0)
        case "importsettings":   // Testhilfe: EM4_LAUNCHER_FILE einlesen und speichern, beenden
            m.importSettings(from: URL(fileURLWithPath: Paths.env["EM4_LAUNCHER_FILE"] ?? "settings.json")); print(m.transferMessage); exit(0)
        case "resetspecs": m.resetSpecs(); print(m.specsMessage); exit(0)
        case "savegame":    // Testhilfe: Lautstaerke/Name/Aufloesung schreiben, beenden
            m.game.music = 0.35; m.game.name = "Test & \"Co\""; m.game.detail = 2
            if let r = Paths.env["EM4_LAUNCHER_RESOLUTION"], r != "" { m.cfg.resolution = r }
            m.saveGameSettings(); print(m.gameMessage); exit(0)
        default: break
        }
    }

    /// View als PNG speichern und beenden (ohne Bildschirmzugriff)
    static func snapshot(_ path: String) {
        guard let v = NSApp.windows.first?.contentView,
              let rep = v.bitmapImageRepForCachingDisplay(in: v.bounds) else { exit(2) }
        v.cacheDisplay(in: v.bounds, to: rep)
        if let png = rep.representation(using: .png, properties: [:]) {
            try? png.write(to: URL(fileURLWithPath: path))
            FileHandle.standardError.write(Data("launcher: Snapshot \(path)\n".utf8))
            exit(0)
        }
        exit(3)
    }
}

@main
struct EM4LauncherApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var delegate
    @StateObject private var model = Model()

    init() {
        // Direkt starten ohne Launcher: --direct oder EM4_DIRECT=1, Rest der Argumente geht an das Spiel
        let args = CommandLine.arguments
        if args.contains("--apply-update") || args.contains("--rollback") { Updater.cli(args) }   // versteckt, ohne Fenster
        if args.contains("--check-update") { Updater.cliCheck(args) }                             // versteckt, ohne Fenster
        if args.contains("--mpcode-test") { MPConfig.cli(args) }                                  // Testhilfe MP-Konfig-Code, ohne Fenster
        if args.contains("--modcatalog-test") { ModCatalog.cli(args) }
        if args.contains("--fmsvehicles-test") { FMSVehicleFile.cli(args) }
        if args.contains("--mpsplit-test") { MPSplit.cli(args) }                                  // Testhilfe Wachen-Aufteilung, ohne Fenster
        if args.contains("--modimport-test") { ModImport.cli(args) }                              // Testhilfe „Mod hinzufügen“, ohne Fenster
        if args.contains("--bugreport-test") { BugReport.cli() }                                   // Testhilfe Fehlerbericht, ohne Fenster
        if args.contains("--hung-test") { HungGame.cli(args) }                                    // Testhilfe hängendes Spiel, ohne Fenster
        if args.contains("--scriptpatch-test") { ScriptPatches.cli(args) }                            // Testhilfe Mod-Katalog, ohne Fenster
        if args.contains("--direct") || Paths.env["EM4_DIRECT"] == "1" {
            let run = Paths.exeDir + "/em4-run"
            let rest = args.dropFirst().filter { $0 != "--direct" }
            var argv: [UnsafeMutablePointer<CChar>?] = ([run] + rest).map { strdup($0) } + [nil]
            execv(run, &argv)
            FileHandle.standardError.write(Data("launcher: em4-run nicht startbar: \(run)\n".utf8))
            exit(1)
        }
    }

    var body: some Scene {
        WindowGroup("EM4Mac") {
            ContentView(m: model)
                .onAppear { delegate.model = model }
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: Theme.defaultSize.width, height: Theme.defaultSize.height)
        .windowResizability(.contentMinSize)
    }
}
