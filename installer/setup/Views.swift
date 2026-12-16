// Views.swift - Oberfläche des Assistenten (hell/dunkel nach Systemeinstellung)
import SwiftUI
import AppKit

enum Style {
    static let accent = Color(red: 0.18, green: 0.45, blue: 0.85)
    static let orange = Color(red: 0.96, green: 0.52, blue: 0.16)
    static let okColor = Color(red: 0.20, green: 0.65, blue: 0.35)
    static let warnColor = Color(red: 0.90, green: 0.60, blue: 0.10)
    static let failColor = Color(red: 0.85, green: 0.25, blue: 0.22)
}

struct ContentView: View {
    @ObservedObject var m: Model
    var body: some View {
        HStack(spacing: 0) {
            Sidebar(m: m)
            Divider()
            VStack(spacing: 0) {
                Group {
                    switch m.page {
                    case .welcome: WelcomeView(m: m)
                    case .game: GameView(m: m)
                    case .requirements: RequirementsView(m: m)
                    case .target: TargetView(m: m)
                    case .build: BuildView(m: m)
                    case .done: DoneView(m: m)
                    }
                }
                .padding(.horizontal, 28).padding(.top, 24)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                Divider()
                Footer(m: m)
            }
        }
        .frame(width: 800, height: 580)
        .background(Color(nsColor: .windowBackgroundColor))
    }
}

struct Sidebar: View {
    @ObservedObject var m: Model
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 2) {
                Image(systemName: "shippingbox.fill").font(.system(size: 30)).foregroundColor(Style.orange)
                Text("EM4Mac").font(.system(size: 20, weight: .bold)).padding(.top, 6)
                Text("Setup").font(.system(size: 13)).foregroundColor(.secondary)
            }.padding(.bottom, 26)
            ForEach(Page.allCases, id: \.rawValue) { p in
                HStack(spacing: 10) {
                    ZStack {
                        Circle().fill(p.rawValue < m.page.rawValue ? Style.okColor : p == m.page ? Style.accent : Color.secondary.opacity(0.25))
                            .frame(width: 22, height: 22)
                        if p.rawValue < m.page.rawValue {
                            Image(systemName: "checkmark").font(.system(size: 10, weight: .bold)).foregroundColor(.white)
                        } else {
                            Text("\(p.rawValue + 1)").font(.system(size: 11, weight: .semibold))
                                .foregroundColor(p == m.page ? .white : .secondary)
                        }
                    }
                    Text(p.title).font(.system(size: 13, weight: p == m.page ? .semibold : .regular))
                        .foregroundColor(p == m.page ? .primary : .secondary)
                }.padding(.vertical, 6)
            }
            Spacer()
        }
        .padding(22).frame(width: 190)
        .background(Color(nsColor: .underPageBackgroundColor).opacity(0.5))
    }
}

struct Footer: View {
    @ObservedObject var m: Model
    var body: some View {
        HStack {
            switch m.page {
            case .welcome:
                Spacer()
                Button("Fortfahren") { m.next() }.keyboardShortcut(.defaultAction).disabled(!m.canGoNext)
            case .game, .requirements, .target:
                Button("Zurück") { m.back() }
                Spacer()
                Button(m.page == .target ? "Bauen starten" : "Fortfahren") { m.next() }
                    .keyboardShortcut(.defaultAction).disabled(!m.canGoNext)
            case .build:
                switch m.state {
                case .running: Spacer(); Button("Abbrechen") { m.cancel() }
                case .failed:
                    Button("Zurück") { m.back() }
                    Spacer()
                    Button("Log anzeigen") { m.showLogFile() }
                    Button("Erneut versuchen") { m.retry() }.keyboardShortcut(.defaultAction)
                case .cancelled:
                    Button("Zurück") { m.back() }
                    Spacer()
                    Button("Log anzeigen") { m.showLogFile() }
                    Button("Erneut versuchen") { m.retry() }.keyboardShortcut(.defaultAction)
                default: Spacer()
                }
            case .done:
                Button("Setup beenden") { m.quit() }
                Spacer()
                Button("Spiel starten") { m.launchGame() }.keyboardShortcut(.defaultAction)
            }
        }
        .controlSize(.large)
        .padding(.horizontal, 28).padding(.vertical, 14)
    }
}

// MARK: - Seiten

struct Heading: View {
    let title: String, sub: String?
    init(_ t: String, _ s: String? = nil) { title = t; sub = s }
    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(title).font(.system(size: 24, weight: .bold))
            if let s = sub { Text(s).font(.system(size: 13)).foregroundColor(.secondary).fixedSize(horizontal: false, vertical: true) }
        }.padding(.bottom, 14)
    }
}

struct Bullet: View {
    let icon: String, color: Color, text: String
    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: icon).foregroundColor(color).frame(width: 18).padding(.top, 1)
            Text(text).font(.system(size: 13)).fixedSize(horizontal: false, vertical: true)
        }
    }
}

struct WelcomeView: View {
    @ObservedObject var m: Model
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Heading("Willkommen", "Aus deiner eigenen Kopie von Emergency 4 Deluxe wird auf diesem Mac eine native App gebaut, die ohne Windows-Emulation läuft.")
            VStack(alignment: .leading, spacing: 11) {
                Bullet(icon: "opticaldisc", color: Style.accent, text: "Du brauchst deine eigene Kopie von Emergency 4 Deluxe mit der Em4.exe 1.3f. Hast du die Steam-Version, zeigt dir das Setup im nächsten Schritt, wie du zur 1.3f kommst.")
                Bullet(icon: "puzzlepiece.extension", color: Style.accent, text: "Mods sind optional: Im Launcher unter „Mods“ installierst du sie aus dem Katalog von EmergencyX oder fügst eine selbst geladene Mod hinzu.")
                Bullet(icon: "lock.shield", color: Style.okColor, text: "Dieser Installer enthält weder das Spiel noch Spielcode. Er bringt nur eigenen Code und freie Bibliotheken mit.")
                Bullet(icon: "hammer", color: Style.accent, text: "Die App wird erst jetzt auf deinem Mac aus deinen Spieldateien gebaut. Das dauert je nach Mac 10 bis 40 Minuten.")
                Bullet(icon: "person.fill", color: Style.warnColor, text: "Es entsteht nichts zur Weitergabe. Die gebaute App ist nur für deinen eigenen Gebrauch.")
            }
            if let p = m.kitProblem {
                Text(p).font(.system(size: 12)).foregroundColor(Style.failColor).padding(.top, 14)
            }
            Spacer()
        }
    }
}

struct GameView: View {
    @ObservedObject var m: Model
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Heading("Spielordner wählen", "Wähle den Ordner, in dem Emergency 4 Deluxe liegt (dort, wo Em4.exe steht).")
            HStack {
                Image(systemName: "folder").foregroundColor(.secondary)
                Text(m.gameDir?.path ?? "Noch kein Ordner gewählt")
                    .font(.system(size: 12, design: .monospaced)).lineLimit(1).truncationMode(.middle)
                    .foregroundColor(m.gameDir == nil ? .secondary : .primary)
                Spacer()
                Button("Ordner wählen …") { m.chooseGame() }
            }
            .padding(10).background(RoundedRectangle(cornerRadius: 8).fill(Color.secondary.opacity(0.1)))
            if !m.checks.isEmpty {
                VStack(alignment: .leading, spacing: 7) {
                    ForEach(m.checks) { c in FileRow(check: c) }
                    Divider().padding(.vertical, 2)
                    InfoRow(ok: m.hasData, title: "Ordner Data", okText: "vorhanden", badText: "fehlt – der Ordner sieht nicht nach einer Spielinstallation aus", level: m.hasData ? .ok : .fail)
                    if m.hasData && !m.dataList.isEmpty { DataRow(m: m) }
                    InfoRow(ok: m.hasMod, title: "Mods (optional, Ordner Mods/)", okText: "gefunden – Auswahl im Launcher", badText: "keine – das Grundspiel läuft ohne Mod; Mods später im Launcher", level: .ok)
                }.padding(.top, 14)
                if let msg = m.exeMessage {
                    Label(msg.text, systemImage: msg.ok ? "checkmark.circle.fill" : "xmark.octagon.fill")
                        .font(.system(size: 12)).foregroundColor(msg.ok ? Style.okColor : Style.failColor)
                        .fixedSize(horizontal: false, vertical: true).padding(.top, 10)
                }
                if m.steamFound { SteamNote(m: m) }
                else if let r = m.dataReport, !r.isOriginal { DataNote(m: m, r: r) }
                else if m.checks.contains(where: { $0.state == .wrong }) {
                    Text("Eine oder mehrere Dateien passen nicht zur Version 1.3f. Benötigt wird Emergency 4 Deluxe 1.3f mit der Em4.exe von 2007.")
                        .font(.system(size: 12)).foregroundColor(Style.failColor).padding(.top, 10).fixedSize(horizontal: false, vertical: true)
                    Button("Hilfe zur Em4.exe …") { m.exeHelp = true }.controlSize(.small).padding(.top, 4)
                }
            }
            Spacer()
        }
        .sheet(isPresented: $m.exeHelp) { ExeHelpSheet(m: m) }
    }
}

/// Dialog nach der Ordnerprüfung, wenn die Em4.exe nicht als 1.3f erkannt wird. Zwei Wege: selbst patchen (Anleitung + Link)
/// oder eine schon vorhandene Datei übernehmen (Model.chooseExeFile → adoptEm4Exe). Der Installer lädt nichts herunter.
struct ExeHelpSheet: View {
    @ObservedObject var m: Model
    @State private var showGuide = false
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label("Em4.exe nicht als Version 1.3f erkannt", systemImage: "exclamationmark.triangle.fill")
                .font(.system(size: 15, weight: .semibold)).foregroundColor(Style.warnColor)
            Text(m.steamFound
                 ? "Im Spielordner liegt die Em4.exe der Steam-Version. EM4Mac braucht die Em4.exe 1.3f (Build 2007) als Grundlage für den Bau."
                 : "Die Em4.exe im Spielordner fehlt oder hat eine andere Version. EM4Mac braucht die Em4.exe 1.3f (Build 2007) als Grundlage für den Bau.")
                .font(.system(size: 12)).fixedSize(horizontal: false, vertical: true)

            GroupBox {
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text("1. Selbst patchen").font(.system(size: 13, weight: .semibold))
                        Spacer()
                        Button(showGuide ? "Anleitung ausblenden" : "Anleitung zeigen") { showGuide.toggle() }.controlSize(.small)
                    }
                    if showGuide {
                        Text("""
                        1. Auf einem eigenen Windows-PC den EM4 Memory Patcher laden (Link unten).
                        2. EM4P.exe als Administrator starten und die Em4.exe deines Spielordners auswählen.
                        3. Bei der Frage nach der Steam-Version „Ja“ wählen, die Deluxe-Edition auswählen und die Sicherung bestätigen.
                        4. Danach den ganzen Spielordner auf den Mac kopieren und hier erneut auswählen.
                        """).font(.system(size: 12)).fixedSize(horizontal: false, vertical: true)
                        Button("EM4 Memory Patcher auf GitHub öffnen") { m.openPatcherRepo() }
                    }
                }.frame(maxWidth: .infinity, alignment: .leading).padding(4)
            }
            GroupBox {
                VStack(alignment: .leading, spacing: 8) {
                    Text("2. Ich habe die Datei schon").font(.system(size: 13, weight: .semibold))
                    Text("Wähle die Datei mit der Em4.exe 1.3f, die du selbst bereitgestellt hast. Das Setup prüft sie und legt sie als Em4.exe in den Spielordner. Die bisherige Em4.exe wird als Em4-backup.exe gesichert (eine vorhandene Sicherung wird nie überschrieben).")
                        .font(.system(size: 12)).fixedSize(horizontal: false, vertical: true)
                    Button("Datei wählen …") { m.chooseExeFile() }
                    if let msg = m.exeMessage, !msg.ok {
                        Text(msg.text).font(.system(size: 12)).foregroundColor(Style.failColor).fixedSize(horizontal: false, vertical: true)
                    }
                }.frame(maxWidth: .infinity, alignment: .leading).padding(4)
            }
            Text("Der EM4 Memory Patcher ist ein eigenständiges Community-Werkzeug und nicht Teil von EM4Mac. Seine Nutzung erfolgt auf eigene Verantwortung. EM4Mac lädt keine Em4.exe herunter und liefert keine mit.")
                .font(.system(size: 11)).foregroundColor(.secondary).fixedSize(horizontal: false, vertical: true)
            HStack { Spacer(); Button("Schließen") { m.exeHelp = false }.keyboardShortcut(.cancelAction) }
        }
        .padding(20).frame(width: 560)
    }
}

/// Zeile „Data im Originalzustand“: läuft im Hintergrund, nur Hinweis (blockiert „Weiter“ nicht)
struct DataRow: View {
    @ObservedObject var m: Model
    var body: some View {
        let total = m.dataList.count
        let level: Level = m.dataChecking ? .pending : (m.dataReport?.isOriginal == true ? .ok : .warn)
        let text: String = {
            if m.dataChecking { return "wird geprüft … \(m.dataDone.formatted()) von \(total.formatted())" }
            guard let r = m.dataReport else { return "" }
            return r.isOriginal ? "unverändert (\(total.formatted()) Dateien)" : r.summary
        }()
        HStack(alignment: .top, spacing: 8) {
            StatusIcon(level: level).frame(width: 18)
            Text("Data im Originalzustand").font(.system(size: 13))
            Spacer()
            Text(text).font(.system(size: 12)).foregroundColor(.secondary)
                .multilineTextAlignment(.trailing).fixedSize(horizontal: false, vertical: true).frame(maxWidth: 300, alignment: .trailing)
        }
    }
}

struct DataNote: View {
    @ObservedObject var m: Model
    let r: DataReport
    var body: some View {
        let mods = r.mods
        let who = mods.isEmpty ? "vermutlich vom Installer einer Mod"
            : "vermutlich vom Installer der Mod „\(mods.joined(separator: "“, „"))“"
        if r.isEnglishVersion { englishNote } else { modNote(who) }
    }
    /// SteamCMD ohne Sprachangabe lädt Englisch; EM4Mac ist mit der deutschen Version gebaut und getestet
    private var englishNote: some View {
        VStack(alignment: .leading, spacing: 5) {
            Label("Das ist die englische Sprachversion", systemImage: "exclamationmark.triangle.fill")
                .font(.system(size: 13, weight: .semibold)).foregroundColor(Style.warnColor)
            Text("Im Ordner fehlen die deutschen Sprachdateien (Data/Lang/de), dafür liegen englische da. EM4Mac ist mit der deutschen Version gebaut und getestet, und die deutschen Mods brauchen sie. So holst du die deutsche Version (danach diesen Ordner einfach noch einmal wählen):")
                .font(.system(size: 12)).fixedSize(horizontal: false, vertical: true)
            Text("• Steam (Windows/Mac): Emergency 4 → Eigenschaften → Sprache → Deutsch, dann den Ordner neu kopieren\n• SteamCMD: denselben Befehl mit „+app_set_config 757210 language german“ vor „+app_update“ noch einmal ausführen (siehe README)")
                .font(.system(size: 12)).fixedSize(horizontal: false, vertical: true)
            HStack {
                Text("Du kannst trotzdem weitermachen, aber dann ist das Spiel nicht vollständig.")
                    .font(.system(size: 11)).foregroundColor(.secondary).fixedSize(horizontal: false, vertical: true)
                Spacer()
                Button("Liste zeigen") { m.showDataList() }.controlSize(.small)
            }
        }
        .padding(10).frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 8).fill(Style.warnColor.opacity(0.12)))
        .padding(.top, 10)
    }
    private func modNote(_ who: String) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Label("Der Data-Ordner ist nicht im Originalzustand", systemImage: "exclamationmark.triangle.fill")
                .font(.system(size: 13, weight: .semibold)).foregroundColor(Style.warnColor)
            Text("Dateien in Data wurden geändert (\(who)). Dann sieht auch das Grundspiel ohne Mod diese Dateien. EM4Mac ändert den Data-Ordner nie selbst. So stellst du den Originalzustand wieder her:")
                .font(.system(size: 12)).fixedSize(horizontal: false, vertical: true)
            Text("• Steam (Windows): Emergency 4 → Eigenschaften → Installierte Dateien → „Spieldateien auf Fehler überprüfen“, danach den Ordner neu kopieren\n• den Deinstaller der Mod unter Windows ausführen\n• eine frische Kopie des Spielordners verwenden")
                .font(.system(size: 12)).fixedSize(horizontal: false, vertical: true)
            HStack {
                Text("Du kannst trotzdem weitermachen. Mods brauchen die Kopie in Data nicht: EM4Mac blendet ihre Dateien beim Start selbst ein.")
                    .font(.system(size: 11)).foregroundColor(.secondary).fixedSize(horizontal: false, vertical: true)
                Spacer()
                Button("Liste zeigen") { m.showDataList() }.controlSize(.small)
            }
        }
        .padding(10).frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 8).fill(Style.warnColor.opacity(0.12)))
        .padding(.top, 10)
    }
}

struct SteamNote: View {
    @ObservedObject var m: Model
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Label("Das ist die Steam-Version", systemImage: "info.circle.fill").font(.system(size: 13, weight: .semibold)).foregroundColor(Style.warnColor)
            Text("Die Em4.exe aus Steam (2010) hat einen Kopierschutz (SteamStub) und wird nicht unterstützt. Benötigt wird die Em4.exe der Version 1.3f von 2007, zum Beispiel aus der DVD-Ausgabe von Emergency 4 Deluxe. Steam allein reicht für EM4Mac leider nicht.")
                .font(.system(size: 12)).fixedSize(horizontal: false, vertical: true)
            Button("Wege zur Em4.exe 1.3f …") { m.exeHelp = true }.controlSize(.small)
        }
        .padding(10).frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 8).fill(Style.warnColor.opacity(0.12)))
        .padding(.top, 10)
    }
}

struct StatusIcon: View {
    let level: Level
    var body: some View {
        switch level {
        case .ok: Image(systemName: "checkmark.circle.fill").foregroundColor(Style.okColor)
        case .warn: Image(systemName: "exclamationmark.triangle.fill").foregroundColor(Style.warnColor)
        case .fail: Image(systemName: "xmark.octagon.fill").foregroundColor(Style.failColor)
        case .pending: ProgressView().controlSize(.small).scaleEffect(0.7)
        }
    }
}

struct FileRow: View {
    let check: FileCheck
    var level: Level {
        switch check.state { case .ok: return .ok; case .pending, .checking: return .pending; default: return .fail }
    }
    var text: String {
        switch check.state {
        case .pending: return "wartet"
        case .checking: return "wird geprüft …"
        case .ok: return "passt (1.3f)"
        case .missing: return "fehlt"
        case .wrong: return "andere Version"
        case .steam: return "Steam-Version"
        }
    }
    var body: some View {
        HStack(spacing: 8) {
            StatusIcon(level: level).frame(width: 18)
            Text(check.entry.file).font(.system(size: 13, design: .monospaced))
            Spacer()
            Text(text).font(.system(size: 12)).foregroundColor(.secondary)
        }
    }
}

struct InfoRow: View {
    let ok: Bool, title: String, okText: String, badText: String, level: Level
    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            StatusIcon(level: level).frame(width: 18)
            Text(title).font(.system(size: 13))
            Spacer()
            Text(ok ? okText : badText).font(.system(size: 12)).foregroundColor(.secondary)
                .multilineTextAlignment(.trailing).fixedSize(horizontal: false, vertical: true).frame(maxWidth: 300, alignment: .trailing)
        }
    }
}

struct RequirementsView: View {
    @ObservedObject var m: Model
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Heading("Voraussetzungen", "Beim Bauen werden mehrere Gigabyte Speicher und die Entwicklerwerkzeuge von Apple gebraucht.")
            VStack(alignment: .leading, spacing: 12) {
                ForEach(m.reqs) { r in
                    HStack(alignment: .top, spacing: 10) {
                        StatusIcon(level: r.level).frame(width: 18).padding(.top, 1)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(r.title).font(.system(size: 13, weight: .semibold))
                            Text(r.detail).font(.system(size: 12)).foregroundColor(.secondary).fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
            }
            if m.cltMissing {
                HStack(spacing: 10) {
                    Button(m.waitingForCLT ? "Installation läuft …" : "Command Line Tools installieren") { m.installCLT() }
                        .disabled(m.waitingForCLT)
                    if m.waitingForCLT { ProgressView().controlSize(.small) }
                }.padding(.top, 16)
                Text("Es öffnet sich ein Fenster von macOS, in dem du die Installation bestätigst. Danach geht es hier automatisch weiter.")
                    .font(.system(size: 11)).foregroundColor(.secondary).padding(.top, 6)
            }
            Button("Erneut prüfen") { m.refreshRequirements() }.padding(.top, 16)
            Spacer()
        }
    }
}

struct TargetView: View {
    @ObservedObject var m: Model
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Heading("Ziel", "Die fertige App erhält den Namen „\(Paths.appName)“.")
            Picker("Installieren in", selection: $m.useUserApps) {
                Text("/Applications").tag(false).disabled(!m.systemAppsWritable)
                Text("~/Applications (nur für mich)").tag(true)
            }
            .pickerStyle(.radioGroup).onChange(of: m.useUserApps) { _ in m.refreshExisting() }
            if !m.systemAppsWritable {
                Text("In /Applications darf mit deinem Benutzerkonto nicht geschrieben werden. Die App kommt deshalb nach ~/Applications.")
                    .font(.system(size: 12)).foregroundColor(.secondary).padding(.top, 6)
            }
            HStack(spacing: 8) {
                Image(systemName: "app.badge.checkmark").foregroundColor(Style.accent)
                Text(m.targetApp.path).font(.system(size: 12, design: .monospaced)).lineLimit(2).truncationMode(.middle)
            }
            .padding(10).frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 8).fill(Color.secondary.opacity(0.1))).padding(.top, 14)
            if m.existingApp {
                Label("Dort liegt schon eine App mit diesem Namen. Sie wird ersetzt, sobald das Bauen erfolgreich war.", systemImage: "arrow.triangle.2.circlepath")
                    .font(.system(size: 12)).foregroundColor(Style.warnColor).padding(.top, 10)
            }
            if !m.oldApps.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    Label("Die alte App „\(m.oldApps[0].lastPathComponent)“ ist noch da (\(m.oldApps[0].deletingLastPathComponent().path)).", systemImage: "shippingbox")
                        .font(.system(size: 12)).foregroundColor(Style.warnColor)
                    Toggle("Nach erfolgreichem Bauen in den Papierkorb legen (Spielstände, Mods und Einstellungen bleiben)", isOn: $m.trashOld)
                        .font(.system(size: 12))
                    Text("Danach das alte Dock-Symbol entfernen und EM4Mac ins Dock ziehen. Beide Apps nicht gleichzeitig benutzen.")
                        .font(.system(size: 12)).foregroundColor(.secondary)
                }.padding(.top, 10)
            }
            Text("Beim Bauen merkt sich das Setup deinen Spielordner. Spielstände und Einstellungen liegen in ~/Library/Application Support/em4-recomp.")
                .font(.system(size: 12)).foregroundColor(.secondary).padding(.top, 14)
            Spacer()
        }
    }
}

struct BuildView: View {
    @ObservedObject var m: Model
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            switch m.state {
            case .failed(let msg):
                Heading("Das hat nicht geklappt")
                HStack(alignment: .top, spacing: 10) {
                    Image(systemName: "xmark.octagon.fill").foregroundColor(Style.failColor).font(.system(size: 20))
                    Text(msg).font(.system(size: 14)).fixedSize(horizontal: false, vertical: true)
                }.padding(12).frame(maxWidth: .infinity, alignment: .leading)
                    .background(RoundedRectangle(cornerRadius: 8).fill(Style.failColor.opacity(0.1)))
                Text("Mit „Log anzeigen“ öffnest du die vollständige Protokolldatei. „Erneut versuchen“ startet den Bau noch einmal.")
                    .font(.system(size: 12)).foregroundColor(.secondary).padding(.top, 10)
            case .cancelled:
                Heading("Abgebrochen", "Das Bauen wurde beendet. Die bisherige App am Zielort blieb unverändert.")
            default:
                Heading("App wird gebaut", "Bitte den Mac währenddessen eingeschaltet lassen. Der Ruhezustand ist bis zum Ende gesperrt.")
                ProgressView(value: m.percent, total: 100).progressViewStyle(.linear)
                HStack {
                    Text(m.stepCount > 0 ? "Schritt \(m.stepIndex) von \(m.stepCount): \(m.stepText)" : m.stepText)
                        .font(.system(size: 13, weight: .semibold))
                    Spacer()
                    Text("\(Int(m.percent)) %").font(.system(size: 13, design: .monospaced)).foregroundColor(.secondary)
                }.padding(.top, 8)
                HStack {
                    Text("Verstrichen: \(Sys.ago(m.elapsed))")
                    Spacer()
                    Text(m.remaining.map { "Noch \(Sys.rough($0))" } ?? "Restzeit wird geschätzt …")
                }.font(.system(size: 12)).foregroundColor(.secondary).padding(.top, 2)
            }
            DisclosureGroup(isExpanded: $m.showLog) {
                LogView(lines: m.logLines)
            } label: {
                Text("Log (letzte \(min(m.logLines.count, 500)) Zeilen)").font(.system(size: 12, weight: .medium))
            }.padding(.top, 16)
            Spacer(minLength: 8)
        }
        .padding(.bottom, 8)
    }
}

struct LogView: View {
    let lines: [String]
    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(lines.enumerated()), id: \.offset) { i, l in
                        Text(l.isEmpty ? " " : l).font(.system(size: 11, design: .monospaced))
                            .foregroundColor(l.hasPrefix("▸") ? Style.accent : .primary)
                            .frame(maxWidth: .infinity, alignment: .leading).textSelection(.enabled)
                    }
                    Color.clear.frame(height: 1).id("end")
                }.padding(8)
            }
            .frame(height: 230)
            .background(RoundedRectangle(cornerRadius: 6).fill(Color(nsColor: .textBackgroundColor)))
            .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color.secondary.opacity(0.3)))
            .onChange(of: lines.count) { n in if n > 0 { proxy.scrollTo("end", anchor: .bottom) } }
        }
    }
}

struct DoneView: View {
    @ObservedObject var m: Model
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 12) {
                Image(systemName: "checkmark.seal.fill").font(.system(size: 34)).foregroundColor(Style.okColor)
                VStack(alignment: .leading) {
                    Text("Fertig").font(.system(size: 24, weight: .bold))
                    Text("Gebaut in \(Sys.ago(m.elapsed)): \(Paths.appName)").font(.system(size: 13)).foregroundColor(.secondary)
                }
            }.padding(.bottom, 16)
            VStack(alignment: .leading, spacing: 11) {
                Bullet(icon: "shield.lefthalf.filled", color: Style.warnColor,
                       text: "Gatekeeper: Die App ist auf deinem Mac gebaut und ad hoc signiert. Falls macOS beim ersten Start trotzdem meldet, sie könne nicht geprüft werden: Systemeinstellungen → Datenschutz & Sicherheit → „Dennoch öffnen“.")
                Bullet(icon: "network", color: Style.accent,
                       text: "Lokales Netzwerk: Für Mehrspieler fragt macOS beim ersten Start nach dem Zugriff auf das lokale Netzwerk. Erlaube es, sonst findet das Spiel keine Mitspieler.")
                Bullet(icon: "folder", color: Style.accent,
                       text: "Spielstände und Einstellungen: ~/Library/Application Support/em4-recomp. Logs: ~/Library/Logs/em4-recomp.")
                Bullet(icon: "hand.raised", color: Style.okColor,
                       text: "Bitte die App nicht weitergeben. Sie enthält Teile deiner Spieldateien in übersetzter Form.")
                if let n = m.oldAppNote {
                    Bullet(icon: "shippingbox", color: Style.accent,
                           text: n + " Dock-Symbol der alten App entfernen und EM4Mac neu ins Dock ziehen; macOS fragt für die neue App einmal neu nach dem lokalen Netzwerk.")
                }
            }
            Spacer()
        }
    }
}
