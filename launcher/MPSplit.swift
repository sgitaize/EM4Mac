// MPSplit.swift - Aufteilung der Wachen im Multiplayer (docs/MP-AUFTEILUNG.md).
// Je Mod ein Profil mit den Wachen (Leitstand-Prototypen) und der Empfehlung der Mod je Spielerzahl; der Host kann sie
// anpassen (launcher.json, mpSplitByMod). Beim Start schreibt der Launcher <EM4_USER>/mp-aufteilung.txt, das Spiel
// (src/fix_mpaufteilung.c) gibt beim Initialisieren einer Wache deren Fahrzeuge dem eingetragenen Spieler.
import SwiftUI

struct MPStation: Hashable {
    let proto: String       // Prototypname des Leitstands im Spiel (GetPrototypeName), z. B. "Feuerwehr_BF01"
    let label: String       // Anzeige, wie im Handbuch der Mod ("BF 1")
    let group: String       // Feuerwehr, Rettungsdienst, Polizei
}

struct MPSplitProfile {
    let stations: [MPStation]
    /// Empfehlung der Mod: Spielerzahl -> Prototyp -> Spieler (1 ...)
    let presets: [Int: [String: Int]]
    let source: String      // Herkunft der Empfehlung (Anzeige)
    var notes: [Int: String] = [:]   // Abweichungen/Wahlmöglichkeiten im Original, je Spielerzahl
    var counts: [Int] { presets.keys.sorted() }
}

/// Einstellungen des Hosts je Mod: an/aus und eigene Zuordnung je Spielerzahl ("2" -> Prototyp -> Spieler, 0 = wer kauft)
struct MPSplitSettings: Codable, Equatable {
    var enabled = false
    var byCount: [String: [String: Int]] = [:]
}

enum MPSplit {
    // Bieberfelde 1.2, Handbuch S. 30 „Aufteilung der Wachen im Multiplayer“. In Klammern bzw. „FF 5 / FF 6“ stehen dort
    // Wachen, die sich zwei Spieler teilen können; hier je einem fest zugeordnet (im Launcher änderbar).
    static let bieberfelde: MPSplitProfile = {
        let s: [MPStation] = [
            MPStation(proto: "Feuerwehr_BF01", label: "BF 1", group: "Feuerwehr"),
            MPStation(proto: "Feuerwehr_BF02", label: "BF 2", group: "Feuerwehr"),
            MPStation(proto: "Feuerwehr_FF03", label: "FF 3", group: "Feuerwehr"),
            MPStation(proto: "Feuerwehr_FF04", label: "FF 4", group: "Feuerwehr"),
            MPStation(proto: "Feuerwehr_FF05", label: "FF 5", group: "Feuerwehr"),
            MPStation(proto: "Feuerwehr_FF06", label: "FF 6", group: "Feuerwehr"),
            MPStation(proto: "Rettung_RD01", label: "RD 1", group: "Rettungsdienst"),
            MPStation(proto: "Rettung_RD02", label: "RD 2", group: "Rettungsdienst"),
            MPStation(proto: "Rettung_RD03", label: "RD 3", group: "Rettungsdienst"),
            MPStation(proto: "Rettung_RD05", label: "RD 5", group: "Rettungsdienst"),
            MPStation(proto: "Pol_POL01", label: "POL 1", group: "Polizei"),
            MPStation(proto: "Pol_POL02", label: "POL 2", group: "Polizei"),
            MPStation(proto: "Pol_POL03", label: "POL 3", group: "Polizei"),
        ]
        func m(_ p: [Int: [String]]) -> [String: Int] {
            var r: [String: Int] = [:]
            for (player, labels) in p { for l in labels { if let st = s.first(where: { $0.label == l }) { r[st.proto] = player } } }
            return r
        }
        return MPSplitProfile(stations: s, presets: [
            2: m([1: ["BF 1", "FF 4", "RD 1", "RD 3", "POL 1", "POL 3", "FF 5"],
                  2: ["BF 2", "FF 3", "RD 2", "RD 5", "POL 2", "FF 6"]]),
            3: m([1: ["BF 1", "FF 4", "POL 1", "POL 3"],
                  2: ["BF 2", "FF 3", "POL 2"],
                  3: ["RD 1", "RD 2", "RD 3", "RD 5", "FF 5", "FF 6"]]),
            4: m([1: ["BF 1", "FF 4"],
                  2: ["BF 2", "FF 3"],
                  3: ["RD 1", "RD 2", "RD 3", "RD 5", "FF 5"],
                  4: ["POL 1", "POL 2", "POL 3", "FF 6"]]),
        ], source: "Handbuch Bieberfelde, S. 30", notes: [
            2: "Im Handbuch teilen sich beide Spieler POL 3 und FF 5 / FF 6.",
            3: "Im Handbuch teilen sich Spieler 1 und 2 POL 3.",
            4: "Im Handbuch teilen sich Spieler 3 und 4 FF 5 / FF 6.",
        ])
    }()

    static func profile(for mod: ResolvedMod) -> MPSplitProfile? { mod.isBase ? nil : mod.profile?.mpSplit }

    /// wirksame Zuordnung für eine Spielerzahl: eigene Einstellung, sonst Empfehlung
    static func assignment(_ p: MPSplitProfile, _ s: MPSplitSettings?, players n: Int) -> [String: Int] {
        if let own = s?.byCount[String(n)] { return own }
        return p.presets[n] ?? [:]
    }

    static func isPreset(_ p: MPSplitProfile, _ s: MPSplitSettings?, players n: Int) -> Bool {
        assignment(p, s, players: n) == (p.presets[n] ?? [:])
    }

    static var filePath: String { Paths.user + "/mp-aufteilung.txt" }

    /// Datei für das Spiel; ohne Profil oder ausgeschaltet: entfernen
    static func sync(_ mod: ResolvedMod, _ s: MPSplitSettings?) {
        guard let p = profile(for: mod), let s, s.enabled else { try? FileManager.default.removeItem(atPath: filePath); return }
        try? FileManager.default.createDirectory(atPath: Paths.user, withIntermediateDirectories: true)
        try? fileText(p, s).write(toFile: filePath, atomically: true, encoding: .utf8)
    }

    static func fileText(_ p: MPSplitProfile, _ s: MPSplitSettings) -> String {
        var t = "# EM4Mac: Aufteilung der Wachen (Spielerzahl Leitstand Spieler), src/fix_mpaufteilung.c\n"
        for n in p.counts {
            let a = assignment(p, s, players: n)
            for st in p.stations { if let pl = a[st.proto], pl >= 1, pl <= n { t += "\(n) \(st.proto) \(pl)\n" } }
        }
        return t
    }

    /// launcher --mpsplit-test <Mod-Ordner> [<Spielerzahl>]: Datei fürs Spiel (Empfehlung) und Übersicht ausgeben, ohne Fenster
    static func cli(_ args: [String]) -> Never {
        guard let i = args.firstIndex(of: "--mpsplit-test"), i + 1 < args.count,
              let prof = Mods.profile(for: args[i + 1])?.mpSplit
        else { print("Aufruf: launcher --mpsplit-test <Mod-Ordner> [<Spielerzahl>] (Mod mit Aufteilung, z. B. BFEMP)"); exit(2) }
        var s = MPSplitSettings(); s.enabled = true
        print(fileText(prof, s), terminator: "")
        let counts = i + 2 < args.count ? [Int(args[i + 2]) ?? 2] : prof.counts
        for n in counts { print(""); print(shareText(prof, s, players: n, modTitle: args[i + 1])) }
        exit(0)
    }

    /// Übersicht zum Teilen (Chat): „Spieler 1: BF 1, FF 4 …“
    static func shareText(_ p: MPSplitProfile, _ s: MPSplitSettings?, players n: Int, modTitle: String) -> String {
        let a = assignment(p, s, players: n)
        var lines = ["\(modTitle) – Aufteilung der Wachen bei \(n) Spielern:"]
        for pl in 1...n {
            let l = p.stations.filter { a[$0.proto] == pl }.map(\.label)
            lines.append("Spieler \(pl)\(pl == 1 ? " (Host)" : ""): " + (l.isEmpty ? "–" : l.joined(separator: ", ")))
        }
        let free = p.stations.filter { (a[$0.proto] ?? 0) == 0 }.map(\.label)
        if !free.isEmpty { lines.append("Frei (wer sie kauft): " + free.joined(separator: ", ")) }
        return lines.joined(separator: "\n")
    }
}

// MARK: - Seite „Multiplayer“

struct MPSplitView: View {
    @ObservedObject var m: Model
    @State private var players = 2
    @State private var message = ""
    @State private var gameRunning = false

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            PageHeader(title: "Multiplayer", subtitle: "Aufteilung der Wachen\(m.modLabel.map { " · " + $0 } ?? "")")
            if let p = MPSplit.profile(for: m.activeMod) { content(p) }
            else { Card { Hint("Für diese Mod gibt es keine Wachen-Aufteilung.") } }
        }
        .onAppear {
            gameRunning = Updater.gameRunning()
            if let p = MPSplit.profile(for: m.activeMod), !p.counts.contains(players) { players = p.counts.first ?? 2 }
        }
        .onReceive(Timer.publish(every: 3, on: .main, in: .common).autoconnect()) { _ in gameRunning = Updater.gameRunning() }
    }

    private var key: String { m.activeMod.folder.uppercased() }
    private var settings: MPSplitSettings? { m.cfg.mpSplitByMod[key] }
    private var locked: Bool { m.running || gameRunning }

    private func update(_ f: (inout MPSplitSettings) -> Void) {
        var s = m.cfg.mpSplitByMod[key] ?? MPSplitSettings()
        f(&s)
        m.cfg.mpSplitByMod[key] = s
    }

    @ViewBuilder func content(_ p: MPSplitProfile) -> some View {
        let a = MPSplit.assignment(p, settings, players: players)
        let preset = MPSplit.isPreset(p, settings, players: players)
        ScrollView {
            // nebeneinander nur, wenn es passt – sonst untereinander (feste Breiten schoben sonst die Seitenleiste weg)
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .top, spacing: 16) {
                    left(p, a, preset).frame(width: 320)
                    stationsCard(p, a).frame(minWidth: 420, maxWidth: .infinity, alignment: .topLeading)
                }
                VStack(alignment: .leading, spacing: 12) {
                    left(p, a, preset)
                    stationsCard(p, a)
                }
            }
            .padding(.bottom, 12)
        }
    }

    @ViewBuilder func left(_ p: MPSplitProfile, _ a: [String: Int], _ preset: Bool) -> some View {
                VStack(alignment: .leading, spacing: 12) {
                    Card(title: "Als Host", icon: "person.3.fill") {
                        Toggle(isOn: Binding(get: { settings?.enabled ?? false }, set: { v in update { $0.enabled = v } })) {
                            Text("Wachen automatisch verteilen").font(.system(size: 13, weight: .semibold)).foregroundColor(Theme.text)
                        }
                        .toggleStyle(.switch).controlSize(.small)
                        Hint("Beim Start einer Mehrspielerpartie initialisiert der Host alle zugeteilten Wachen selbst, und jeder Spieler bekommt seine Fahrzeuge. Das Spiel erkennt die Spielerzahl der Partie und nimmt die passende Aufteilung. Mitspieler (auch unter Windows) brauchen nichts.")
                        if locked { Hint("Das Spiel läuft: Änderungen gelten ab dem nächsten Start.", color: Theme.amber) }
                    }
                    Card(title: "Aufteilung bearbeiten für", icon: "slider.horizontal.3") {
                        Picker("Spieler", selection: $players) { ForEach(p.counts, id: \.self) { Text("\($0) Spieler").tag($0) } }
                            .pickerStyle(.segmented).labelsHidden().frame(maxWidth: .infinity)
                        HStack(spacing: 6) {
                            Image(systemName: preset ? "checkmark.seal.fill" : "pencil").foregroundColor(preset ? Theme.green : Theme.amber)
                            Text(preset ? "Empfehlung: \(p.source)" : "Eigene Aufteilung").font(.system(size: 12)).foregroundColor(preset ? Theme.dim : Theme.amber)
                        }
                        if let n = p.notes[players] { Hint(n) }
                        HStack(spacing: 8) {
                            if !preset {
                                Button { update { $0.byCount[String(players)] = nil }; message = "Empfehlung für \(players) Spieler geladen." }
                                    label: { Label("Empfehlung laden", systemImage: "arrow.uturn.backward") }
                            }
                            Button { m.copy(MPSplit.shareText(p, settings, players: players, modTitle: m.modLabel ?? "")); message = "Übersicht kopiert – z. B. in den Chat einfügen." }
                                label: { Label("Übersicht kopieren", systemImage: "doc.on.doc") }
                        }
                        .buttonStyle(EMButtonStyle(kind: .secondary, height: 28))
                        if !message.isEmpty { Hint(message) }
                    }
                    Card(title: "Übersicht · \(players) Spieler", icon: "list.bullet.rectangle") { columns(p, a) }
                }
    }

    func stationsCard(_ p: MPSplitProfile, _ a: [String: Int]) -> some View {
                Card(title: "Wachen · \(players) Spieler", icon: "building.2.fill", padding: 0) {
                    HStack(spacing: 12) {
                        Text("Wache").frame(width: 56, alignment: .leading)
                        Text("Bereich").frame(width: 120, alignment: .leading)
                        Text("Spieler (1 = Host, – = frei)").frame(width: 200, alignment: .leading)
                        Spacer(minLength: 0)
                    }
                    .font(.system(size: 11.5)).foregroundColor(Theme.dim).padding(.horizontal, 14).padding(.bottom, 2)
                    VStack(spacing: 0) {
                        ForEach(p.stations, id: \.self) { st in row(p, st, a) }
                    }
                    .padding(.bottom, 8)
                }
    }

    func row(_ p: MPSplitProfile, _ st: MPStation, _ a: [String: Int]) -> some View {
        let sel = Binding<Int>(get: { a[st.proto] ?? 0 }, set: { v in
            var cur = MPSplit.assignment(p, settings, players: players)
            cur[st.proto] = v
            update { $0.byCount[String(players)] = cur == (p.presets[players] ?? [:]) ? nil : cur }
            message = ""
        })
        return HStack(spacing: 12) {
            Text(st.label).font(Theme.mono(13, .bold)).foregroundColor(Theme.text).frame(width: 56, alignment: .leading)
            Text(st.group).font(.system(size: 12)).foregroundColor(Theme.dim).frame(width: 120, alignment: .leading).lineLimit(1)
            Picker(st.label, selection: sel) {
                ForEach(1...players, id: \.self) { Text("\($0)").tag($0) }
                Text("–").tag(0)
            }
            .pickerStyle(.segmented).labelsHidden().frame(width: 200, alignment: .leading)
            .help("Spieler 1 = Host, – = frei (wer die Leitstelle kauft)")
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 14).padding(.vertical, 5)
        .overlay(alignment: .bottom) { Rectangle().fill(Theme.line.opacity(0.7)).frame(height: 1) }
    }

    /// kompakte Übersicht wie im Handbuch: je Spieler eine Spalte
    func columns(_ p: MPSplitProfile, _ a: [String: Int]) -> some View {
        HStack(alignment: .top, spacing: 8) {
            ForEach(1...players, id: \.self) { pl in
                VStack(alignment: .leading, spacing: 3) {
                    Text("Spieler \(pl)\(pl == 1 ? " · Host" : "")").font(.system(size: 11.5, weight: .semibold)).foregroundColor(Theme.amber).lineLimit(1).minimumScaleFactor(0.8)
                    ForEach(p.stations.filter { a[$0.proto] == pl }, id: \.self) { Text($0.label).font(Theme.mono(12)).foregroundColor(Theme.text) }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(8)
                .background(RoundedRectangle(cornerRadius: 8).fill(Theme.cardHi))
            }
        }
    }
}
