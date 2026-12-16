// App.swift - Einstieg. Testhilfen: EM4_SETUP_KIT (Kit-Ordner), EM4_SETUP_APPS (statt /Applications),
// EM4_SETUP_SNAPSHOT=<png> (Fenster nach Verzögerung EM4_SETUP_SNAP_DELAY s speichern), EM4_SETUP_PAGE=<0..5>,
// EM4_SETUP_AUTO=1 (Seiten automatisch weiterschalten bis zum Bau), EM4_SETUP_USER_APPS (statt ~/Applications),
// EM4_SETUP_LOGDIR (statt ~/Library/Logs/em4-recomp), EM4_SETUP_TRASH_OLD=0 (Häkchen „alte App in den Papierkorb“ aus),
// EM4_SETUP_DATALIST (statt kit/data-original.tsv), EM4_SETUP_DATACHECK=<Spielordner> (nur Data-Prüfung auf der Konsole:
// Liste nach stdout, Exit 0 = Originalzustand, 1 = abweichend, 2 = Liste fehlt; ohne Fenster)
import SwiftUI
import AppKit

final class AppDelegate: NSObject, NSApplicationDelegate {
    var model: Model?
    func applicationDidFinishLaunching(_ n: Notification) {
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
        if let w = NSApp.windows.first { w.styleMask.remove(.resizable); w.center() }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak self] in self?.testDriver() }
    }
    func applicationWillTerminate(_ n: Notification) { MainActor.assumeIsolated { model?.killNow() } }
    func applicationShouldTerminateAfterLastWindowClosed(_ app: NSApplication) -> Bool { true }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard let m = model, m.needsConfirmQuit else { return .terminateNow }
        let a = NSAlert()
        a.messageText = "Das Bauen läuft noch"
        a.informativeText = "Wenn du das Setup jetzt beendest, wird das Bauen abgebrochen. Beim nächsten Mal beginnt es von vorn."
        a.addButton(withTitle: "Weiter bauen"); a.addButton(withTitle: "Abbrechen und beenden")
        if a.runModal() == .alertFirstButtonReturn { return .terminateCancel }
        m.cancel()
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { NSApp.reply(toApplicationShouldTerminate: true) }
        return .terminateLater
    }

    @MainActor func testDriver() {
        guard let m = model else { return }
        let env = Paths.env
        if let pg = env["EM4_SETUP_PAGE"], let i = Int(pg), let p = Page(rawValue: i) { m.goTo(p) }
        if env["EM4_SETUP_AUTO"] == "1" {
            func step() {
                guard m.page.rawValue < Page.build.rawValue else { return }
                DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) {
                    if m.canGoNext { m.next() }
                    step()
                }
            }
            step()
        }
        if env["EM4_SETUP_LOG"] == "1" { m.showLog = true }
        if let c = env["EM4_SETUP_CANCEL_AFTER"], let t = Double(c) {   // Testhilfe: Abbrechen per Zeitplan
            DispatchQueue.main.asyncAfter(deadline: .now() + t) { m.cancel() }
        }
        if let path = env["EM4_SETUP_SNAPSHOT"] {
            let delay = Double(env["EM4_SETUP_SNAP_DELAY"] ?? "3") ?? 3
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { Self.snapshot(path) }
        }
    }

    static func snapshot(_ path: String) {
        guard let v = NSApp.windows.first?.contentView,
              let rep = v.bitmapImageRepForCachingDisplay(in: v.bounds) else { exit(2) }
        v.cacheDisplay(in: v.bounds, to: rep)
        if let png = rep.representation(using: .png, properties: [:]) {
            try? png.write(to: URL(fileURLWithPath: path))
            FileHandle.standardError.write(Data("setup: Snapshot \(path)\n".utf8))
            if Paths.env["EM4_SETUP_SNAP_EXIT"] != "0" { MainActor.assumeIsolated { (NSApp.delegate as? AppDelegate)?.model?.killNow() }; exit(0) }
        }
    }
}

@main
struct EM4SetupApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var delegate
    @StateObject private var model = Model()
    init() {
        if let g = Paths.env["EM4_SETUP_DATACHECK"], !g.isEmpty {
            let list = parseDataList(Paths.dataList)
            guard !list.isEmpty else { FileHandle.standardError.write(Data("Data-Liste fehlt: \(Paths.dataList.path)\n".utf8)); exit(2) }
            let game = URL(fileURLWithPath: g)
            let r = checkDataFolder(game: game, list: list)
            print(r.listing(game: game), terminator: "")
            print(String(format: "Dauer %.1f s", r.seconds))
            exit(r.isOriginal ? 0 : 1)
        }
    }
    var body: some Scene {
        WindowGroup("EM4Mac Setup") {
            ContentView(m: model)
                .onAppear { delegate.model = model }
        }
        .windowResizability(.contentSize)
        .commands { CommandGroup(replacing: .newItem) {} }
    }
}
