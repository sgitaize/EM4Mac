// OldApp.swift - Übergang von der alten App „Emergency 4 Bieberfelde (nativ).app“ (Bundle-ID de.simon.em4-recomp) zu EM4Mac.app.
// Die neue App sucht einmalig nach der alten und zeigt auf der Startseite einen Hinweis „alte App kann gelöscht werden“ mit
// „Im Finder zeigen“. Sie löscht NIE selbst. Daten (Application Support/em4-recomp, Spielstände, Mods, launcher.json) gehören
// beiden Apps gemeinsam und bleiben unberührt. Testhilfe: EM4_OLD_APP_DIRS="ordner:ordner" ersetzt die Suchordner
// (Standard: /Applications, ~/Applications, der Ordner dieser App).
import SwiftUI
import AppKit

enum OldApp {
    static let oldName = "Emergency 4 Bieberfelde"
    static let oldBundleID = "de.simon.em4-recomp"

    static var searchDirs: [String] {
        if let e = Paths.env["EM4_OLD_APP_DIRS"] { return e.split(separator: ":").map(String.init).filter { !$0.isEmpty } }
        let own = (Bundle.main.bundlePath as NSString).deletingLastPathComponent
        return ["/Applications", NSHomeDirectory() + "/Applications", own]
    }

    /// Läuft gerade selbst als die alte App? Dann kein Hinweis.
    static var runningAsOld: Bool { (Bundle.main.bundleIdentifier ?? "").hasPrefix(oldBundleID) }

    /// Alte Apps in den Suchordnern (ohne die eigene), ohne Doppelte.
    static func find(dirs: [String] = searchDirs, own: String = Bundle.main.bundlePath) -> [String] {
        let fm = FileManager.default
        var seen = Set<String>(), out: [String] = []
        let ownReal = URL(fileURLWithPath: own).resolvingSymlinksInPath().path
        for d in dirs {
            for n in ((try? fm.contentsOfDirectory(atPath: d)) ?? []).sorted() where n.hasSuffix(".app") && n.hasPrefix(oldName) {
                let p = URL(fileURLWithPath: d).appendingPathComponent(n).resolvingSymlinksInPath().path
                if p == ownReal || seen.contains(p) { continue }
                // Bundle-ID prüfen, sofern lesbar (Name allein reicht nicht für eine fremde App gleichen Präfix)
                let plist = NSDictionary(contentsOfFile: p + "/Contents/Info.plist")
                if let id = plist?["CFBundleIdentifier"] as? String, !id.hasPrefix(oldBundleID) { continue }
                seen.insert(p); out.append(p)
            }
        }
        return out
    }

    /// Läuft eine alte App noch (Prozess aus ihrem Bundle)? Dann sollte man sie erst beenden.
    static func isRunning(_ path: String) -> Bool {
        NSWorkspace.shared.runningApplications.contains { $0.bundleURL?.resolvingSymlinksInPath().path == URL(fileURLWithPath: path).resolvingSymlinksInPath().path }
    }

    static func reveal(_ paths: [String]) {
        NSWorkspace.shared.activateFileViewerSelecting(paths.map { URL(fileURLWithPath: $0) })
    }
}

struct OldAppCard: View {
    @ObservedObject var m: Model
    var body: some View {
        let running = m.oldApps.contains { OldApp.isRunning($0) }
        HStack(alignment: .top, spacing: 14) {
            Image(systemName: "shippingbox").font(.system(size: 20)).foregroundColor(Theme.amber).frame(width: 28)
            VStack(alignment: .leading, spacing: 6) {
                Text("Alte App kann gelöscht werden").font(.system(size: 14, weight: .semibold)).foregroundColor(Theme.text)
                Text("Dies ist die neue App „EM4Mac“. Die alte App „\(URL(fileURLWithPath: m.oldApps[0]).lastPathComponent)“ liegt noch auf diesem Mac\(m.oldApps.count > 1 ? " (\(m.oldApps.count) Stück)" : ""). Spielstände, Mods und Einstellungen bleiben erhalten: Sie liegen im gemeinsamen Benutzerordner und gehen mit dem Löschen nicht verloren. Bitte nur eine der beiden Apps benutzen, nicht beide gleichzeitig. Ein Dock-Symbol der alten App danach entfernen und das der neuen anlegen (Symbol ins Dock ziehen).")
                    .font(.system(size: 12)).foregroundColor(Theme.dim).fixedSize(horizontal: false, vertical: true)
                if running { Text("Die alte App läuft gerade – bitte zuerst beenden.").font(.system(size: 12)).foregroundColor(Theme.amber) }
                HStack(spacing: 10) {
                    Button("Im Finder zeigen") { OldApp.reveal(m.oldApps) }.buttonStyle(EMButtonStyle(kind: .primary))
                    Button("Hinweis ausblenden") { m.dismissOldAppHint() }.buttonStyle(EMButtonStyle(kind: .secondary))
                }
            }
            Spacer(minLength: 0)
        }
        .padding(16)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Theme.card))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Theme.amber.opacity(0.5)))
    }
}
