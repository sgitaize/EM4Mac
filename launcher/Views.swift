// Views.swift - Oberfläche EM4Mac: eigenes, ruhiges macOS-Design passend zum Melder-Symbol (dunkles Anthrazit,
// Feuerwehrrot für Hauptaktionen, Bernstein-LCD als Statusfeld). Keine Bilder aus Spiel oder Mod.
// Aufbau: Seitenleiste (Navigation ⌘1–⌘6, Musik) + Inhaltsseite; Fenster skalierbar.
import SwiftUI
import CoreImage
import AppKit

extension Color {
    init(hex: UInt32, alpha: Double = 1) {
        self.init(.sRGB, red: Double((hex >> 16) & 0xFF) / 255, green: Double((hex >> 8) & 0xFF) / 255,
                  blue: Double(hex & 0xFF) / 255, opacity: alpha)
    }
}

enum Theme {
    static let bg = Color(hex: 0x111215)
    static let sidebar = Color(hex: 0x17181C)
    static let card = Color(hex: 0x1C1E23)
    static let cardHi = Color(hex: 0x25282E)
    static let field = Color(hex: 0x14161A)
    static let line = Color(hex: 0x2F3239)
    static let lineHi = Color(hex: 0x454A53)
    static let text = Color(hex: 0xEDEFF2)
    static let dim = Color(hex: 0xA6ACB6)       // Kontrast auf card ≈ 7:1
    static let faint = Color(hex: 0x80868F)     // nur für Nebensachen, ≈ 4,5:1
    static let red = Color(hex: 0xC62D32)
    static let redHi = Color(hex: 0xD83A3F)
    static let redDeep = Color(hex: 0x8E1C20)
    static let amber = Color(hex: 0xFFB534)
    static let amberHi = Color(hex: 0xFFC24A)
    static let amberLo = Color(hex: 0xF09A1E)
    static let ink = Color(hex: 0x3A1F00)       // LCD-Schrift
    static let green = Color(hex: 0x45C873)
    static let warn = Color(hex: 0xFF8A65)
    static let defaultSize = CGSize(width: 1040, height: 700)
    static let minSize = CGSize(width: 900, height: 620)
    static func mono(_ s: CGFloat, _ w: Font.Weight = .regular) -> Font { .system(size: s, weight: w, design: .monospaced) }
}

// MARK: - Bausteine

/// Knöpfe: primary = Feuerwehrrot (Hauptaktion), secondary = Anthrazit mit Rand, plain = nur Text in Bernstein.
struct EMButtonStyle: ButtonStyle {
    enum Kind { case primary, secondary, plain, danger }
    var kind: Kind = .secondary
    var height: CGFloat = 32
    func makeBody(configuration: Configuration) -> some View { EMButtonBody(kind: kind, height: height, configuration: configuration) }
}

struct EMButtonBody: View {
    let kind: EMButtonStyle.Kind
    let height: CGFloat
    let configuration: ButtonStyleConfiguration
    @Environment(\.isEnabled) private var enabled
    @State private var hover = false
    var body: some View {
        let pressed = configuration.isPressed
        let fill: Color, stroke: Color, fg: Color
        switch kind {
        case .primary: fill = pressed ? Theme.redDeep : hover ? Theme.redHi : Theme.red; stroke = .white.opacity(0.14); fg = .white
        case .danger: fill = pressed ? Theme.redDeep.opacity(0.5) : hover ? Theme.red.opacity(0.28) : Theme.red.opacity(0.18); stroke = Theme.red.opacity(0.7); fg = .white
        case .secondary: fill = pressed ? Theme.card : hover ? Color(hex: 0x2E3138) : Theme.cardHi; stroke = hover ? Theme.lineHi : Theme.line; fg = Theme.text
        case .plain: fill = hover ? Theme.amber.opacity(0.10) : .clear; stroke = .clear; fg = Theme.amber
        }
        return configuration.label
            .lineLimit(1).fixedSize()
            .font(.system(size: 13, weight: kind == .plain ? .medium : .semibold))
            .foregroundColor(fg)
            .padding(.horizontal, kind == .plain ? 8 : 13)
            .frame(minHeight: height)
            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(fill))
            .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(stroke, lineWidth: 1))
            .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            .opacity(enabled ? 1 : 0.4)
            .onHover { hover = $0 }
            .animation(.easeOut(duration: 0.12), value: hover)
    }
}

/// Karte: abgerundete Fläche mit feinem Rand
struct Card<C: View>: View {
    var title: String? = nil
    var icon: String? = nil
    var padding: CGFloat = 18
    @ViewBuilder var content: C
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if let t = title {
                HStack(spacing: 8) {
                    if let i = icon { Image(systemName: i).font(.system(size: 13, weight: .semibold)).foregroundColor(Theme.amber) }
                    Text(t).font(.system(size: 14, weight: .semibold)).foregroundColor(Theme.text)
                }
                .padding([.horizontal, .top], padding == 0 ? 18 : 0)
                .accessibilityAddTraits(.isHeader)
            }
            content
        }
        .padding(padding)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Theme.card))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Theme.line, lineWidth: 1))
    }
}

/// Zeile im Formular: Beschriftung links (feste Breite), Bedienelement rechts
struct FormRow<C: View>: View {
    let label: String
    var width: CGFloat = 120
    var alignment: VerticalAlignment = .firstTextBaseline
    @ViewBuilder var content: C
    var body: some View {
        HStack(alignment: alignment, spacing: 12) {
            Text(label).font(.system(size: 13)).foregroundColor(Theme.dim).frame(width: width, alignment: .leading)
            content.frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

struct Hint: View {
    let text: String
    var color: Color = Theme.dim
    init(_ text: String, color: Color = Theme.dim) { self.text = text; self.color = color }
    var body: some View {
        Text(text).font(.system(size: 12)).foregroundColor(color).fixedSize(horizontal: false, vertical: true)
    }
}

/// Seitenkopf mit Titel, Untertitel und Aktionen rechts
struct PageHeader<Trailing: View>: View {
    let title: String
    let subtitle: String
    @ViewBuilder var trailing: Trailing
    var body: some View {
        HStack(alignment: .bottom, spacing: 16) {
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.system(size: 24, weight: .bold)).foregroundColor(Theme.text).accessibilityAddTraits(.isHeader)
                Text(subtitle).font(.system(size: 13)).foregroundColor(Theme.dim)
            }
            Spacer(minLength: 0)
            trailing
        }
    }
}
extension PageHeader where Trailing == EmptyView {
    init(title: String, subtitle: String) { self.init(title: title, subtitle: subtitle) { EmptyView() } }
}

/// Status-Punkt (grün = läuft)
struct StatusDot: View {
    let on: Bool
    var body: some View {
        Circle().fill(on ? Theme.green : Theme.faint.opacity(0.6)).frame(width: 8, height: 8)
            .shadow(color: on ? Theme.green.opacity(0.7) : .clear, radius: 4)
    }
}

/// Das App-Symbol als Vektor (gleiche Geometrie wie launcher/assets/em4mac-icon.svg, 100er-Raster)
struct PagerMark: View {
    var size: CGFloat = 40
    var body: some View {
        Canvas { ctx, sz in
            let s = sz.width / 100
            func rr(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat, _ r: CGFloat) -> Path {
                Path(roundedRect: CGRect(x: x * s, y: y * s, width: w * s, height: h * s), cornerRadius: r * s, style: .continuous)
            }
            func g(_ a: Color, _ b: Color, _ y0: CGFloat, _ y1: CGFloat) -> GraphicsContext.Shading {
                .linearGradient(Gradient(colors: [a, b]), startPoint: CGPoint(x: 0, y: y0 * s), endPoint: CGPoint(x: 0, y: y1 * s))
            }
            ctx.fill(rr(0, 0, 100, 100, 22.5), with: g(Color(hex: 0xB3262B), Color(hex: 0x7A1418), 0, 100))
            ctx.fill(rr(33, 11, 34, 11, 5.5), with: .color(Color(hex: 0x2E3035)))
            ctx.fill(rr(14, 18, 72, 66, 14), with: g(Color(hex: 0x53585F), Color(hex: 0x23252A), 18, 84))
            ctx.stroke(rr(14.6, 18.6, 70.8, 64.8, 13.4), with: .color(Color(hex: 0x6A7078)), lineWidth: 1.2 * s)
            ctx.fill(rr(21, 26, 58, 30, 4.5), with: .color(Color(hex: 0x121417)))
            ctx.fill(rr(24, 29, 52, 24, 2.5), with: g(Theme.amberHi, Theme.amberLo, 29, 53))
            // "em4" als Pixelschrift wie im Symbol
            let glyphs = [[".....", ".....", ".###.", "#...#", "#####", "#....", ".####"],
                          [".....", ".....", "##.#.", "#.#.#", "#.#.#", "#.#.#", "#.#.#"],
                          ["...#.", "..##.", ".#.#.", "#..#.", "#####", "...#.", "...#."]]
            let p: CGFloat = 1.72, x0: CGFloat = 50 - (17 * p - p * 0.14) / 2
            for (gi, gl) in glyphs.enumerated() {
                for (r, row) in gl.enumerated() {
                    for (c, ch) in row.enumerated() where ch == "#" {
                        ctx.fill(Path(CGRect(x: (x0 + CGFloat(gi * 6 + c) * p) * s, y: (31.6 + CGFloat(r) * p) * s, width: p * 0.86 * s, height: p * 0.86 * s)),
                                 with: .color(Theme.ink))
                    }
                }
            }
            ctx.fill(rr(27, 47.6, 20, 2.4, 0.9), with: .color(Theme.ink.opacity(0.72)))
            ctx.fill(rr(49, 47.6, 10, 2.4, 0.9), with: .color(Theme.ink.opacity(0.72)))
            for cx in [31.0, 50.0, 69.0] as [CGFloat] {
                let k = Path(ellipseIn: CGRect(x: (cx - 5) * s, y: 64 * s, width: 10 * s, height: 10 * s))
                ctx.fill(k, with: .color(Color(hex: 0x1C1E21)))
                ctx.stroke(k, with: .color(Color(hex: 0x6A7078)), lineWidth: 0.9 * s)
            }
            ctx.fill(Path(ellipseIn: CGRect(x: 75.5 * s, y: 22 * s, width: 5 * s, height: 5 * s)), with: .color(Color(hex: 0xFF3B30)))
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

/// Bernstein-LCD des Melders als Statusfeld. LED oben rechts leuchtet, solange das Spiel läuft.
struct LCDPanel: View {
    @ObservedObject var m: Model
    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Circle().fill(m.running ? Color(hex: 0xFF3B30) : Color(hex: 0x4A1A1C)).frame(width: 9, height: 9)
                    .shadow(color: m.running ? Color(hex: 0xFF3B30).opacity(0.9) : .clear, radius: 6)
                Text(m.running ? "ALARM" : "BEREITSCHAFT").font(Theme.mono(10, .semibold)).kerning(1.5).foregroundColor(Theme.faint)
                Spacer()
                Text("EM4MAC").font(Theme.mono(10, .semibold)).kerning(2).foregroundColor(Theme.faint)
            }
            .padding(.horizontal, 6).padding(.bottom, 8)
            screen
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 18, style: .continuous)
            .fill(LinearGradient(colors: [Color(hex: 0x2C2F35), Color(hex: 0x1D1F23)], startPoint: .top, endPoint: .bottom)))
        .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(Color(hex: 0x50555E).opacity(0.8), lineWidth: 1))
        .accessibilityElement(children: .combine)
    }

    var screen: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline) {
                Text(m.modLabel.map { "MOD " + $0.uppercased() } ?? "GRUNDSPIEL").font(Theme.mono(13, .bold)).kerning(1)
                Spacer()
                TimelineView(.everyMinute) { t in
                    Text(t.date, format: .dateTime.hour(.twoDigits(amPM: .omitted)).minute(.twoDigits)).font(Theme.mono(13, .bold))
                }
            }
            Text(m.running ? "SPIEL LÄUFT" : "EINSATZBEREIT").font(Theme.mono(34, .heavy)).kerning(1).lineLimit(1).minimumScaleFactor(0.6)
            Text(m.status).font(Theme.mono(12, .medium)).lineLimit(1).truncationMode(.middle).opacity(0.85)
            Rectangle().fill(Theme.ink.opacity(0.25)).frame(height: 1).padding(.vertical, 2)
            HStack(spacing: 14) {
                seg(m.cfg.resolution == "auto" ? "AUTO" : m.cfg.resolution.uppercased().replacingOccurrences(of: "X", with: "×"))
                seg(m.cfg.windowed ? "FENSTER" : "VOLLBILD")
                seg(m.cfg.fpsCap == 0 ? "FPS ∞" : "\(m.cfg.fpsCap) FPS")
                seg(m.fmsRunning ? "FMS :\(m.fmsPort)" : "FMS AUS")
                Spacer(minLength: 0)
            }
        }
        .foregroundColor(Theme.ink)
        .padding(.horizontal, 18).padding(.vertical, 14)
        .background(
            ZStack {
                LinearGradient(colors: [Theme.amberHi, Theme.amberLo], startPoint: .top, endPoint: .bottom)
                // feine Zeilenstruktur wie bei einem echten LCD
                Canvas { ctx, size in
                    var y: CGFloat = 0
                    while y < size.height { ctx.fill(Path(CGRect(x: 0, y: y, width: size.width, height: 1)), with: .color(.black.opacity(0.045))); y += 3 }
                }
                LinearGradient(colors: [.white.opacity(0.22), .clear], startPoint: .top, endPoint: UnitPoint(x: 0.5, y: 0.45))
            }
        )
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(.black.opacity(0.45), lineWidth: 1.5))
    }

    func seg(_ t: String) -> some View { Text(t).font(Theme.mono(11, .bold)).kerning(0.6) }
}

/// Große Startkachel (Button). primary = rote Hauptaktion.
struct StartTile: View {
    let title: String
    let subtitle: String
    let icon: String
    var primary = false
    var shortcut: String? = nil
    let action: () -> Void
    @Environment(\.isEnabled) private var enabled
    @State private var hover = false

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 0) {
                HStack {
                    ZStack {
                        Circle().fill(primary ? Color.white.opacity(0.16) : Theme.cardHi)
                        Image(systemName: icon).font(.system(size: 17, weight: .semibold))
                            .foregroundColor(primary ? .white : Theme.amber)
                    }
                    .frame(width: 40, height: 40)
                    Spacer()
                    if let k = shortcut {
                        Text(k).font(.system(size: 11, weight: .medium)).foregroundColor(primary ? .white.opacity(0.75) : Theme.faint)
                            .padding(.horizontal, 8).padding(.vertical, 4)
                            .background(RoundedRectangle(cornerRadius: 6, style: .continuous).strokeBorder(primary ? Color.white.opacity(0.35) : Theme.line))
                    }
                }
                Spacer(minLength: 14)
                Text(title).font(.system(size: primary ? 22 : 18, weight: .bold)).foregroundColor(primary ? .white : Theme.text).lineLimit(1)
                Text(subtitle).font(.system(size: 12.5)).foregroundColor(primary ? .white.opacity(0.85) : Theme.dim)
                    .lineLimit(2).fixedSize(horizontal: false, vertical: true).padding(.top, 3)
            }
            .padding(18)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(background)
            .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(primary ? Color.white.opacity(0.14) : hover && enabled ? Theme.lineHi : Theme.line, lineWidth: 1))
            .contentShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
            .opacity(enabled ? 1 : 0.45)
        }
        .buttonStyle(PressStyle())
        .onHover { hover = $0 }
        .animation(.easeOut(duration: 0.12), value: hover)
        .accessibilityLabel(title)
        .accessibilityHint(subtitle)
    }

    @ViewBuilder var background: some View {
        let shape = RoundedRectangle(cornerRadius: 16, style: .continuous)
        if primary {
            shape.fill(LinearGradient(colors: [hover && enabled ? Theme.redHi : Theme.red, Theme.redDeep], startPoint: .topLeading, endPoint: .bottomTrailing))
                .shadow(color: Theme.red.opacity(hover && enabled ? 0.35 : 0.2), radius: 14, y: 6)
        } else {
            shape.fill(hover && enabled ? Theme.cardHi : Theme.card)
        }
    }
}

struct PressStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.scaleEffect(configuration.isPressed ? 0.985 : 1).brightness(configuration.isPressed ? -0.05 : 0)
    }
}

extension View {
    /// Zeigerhand über anklickbaren Elementen
    func onHoverCursor() -> some View {
        onHover { inside in if inside { NSCursor.pointingHand.push() } else { NSCursor.pop() } }
    }
}

// MARK: - Fenster

struct ContentView: View {
    @ObservedObject var m: Model
    var body: some View {
        HStack(spacing: 0) {
            Sidebar(m: m).frame(width: 232)
            Rectangle().fill(Theme.line).frame(width: 1)
            ZStack(alignment: .topLeading) {
                Theme.bg
                page.frame(maxWidth: 940, alignment: .topLeading)
                    .padding(.horizontal, 32).padding(.top, 34).padding(.bottom, 24)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            }
            .clipped()
        }
        .ignoresSafeArea()
        .frame(minWidth: Theme.minSize.width, idealWidth: Theme.defaultSize.width, maxWidth: .infinity,
               minHeight: Theme.minSize.height, idealHeight: Theme.defaultSize.height, maxHeight: .infinity)
        .preferredColorScheme(.dark)
        .tint(Theme.amber)
    }

    @ViewBuilder var page: some View {
        switch m.page {
        case .main: PlayView(m: m)
        case .mods: ModsView(m: m)
        case .einsaetze where m.hasSpecs: EinsaetzeView(m: m)
        case .einsaetze: ModsView(m: m)
        case .multiplayer: MPSplitView(m: m)
        case .spiel: GameSettingsView(m: m)
        case .fms: FMSSettingsView(m: m)
        case .info: InfoView(m: m)
        }
    }
}

struct Sidebar: View {
    @ObservedObject var m: Model
    @ObservedObject var rc = ReleaseChecker.shared
    @ObservedObject var catalog = ModCatalogStore.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 12) {
                PagerMark(size: 42).shadow(color: .black.opacity(0.4), radius: 6, y: 3)
                VStack(alignment: .leading, spacing: 2) {
                    Text("EM4Mac").font(.system(size: 17, weight: .bold)).foregroundColor(Theme.text)
                    Text("Emergency 4 nativ auf dem Mac").font(.system(size: 11)).foregroundColor(Theme.dim).lineLimit(2)
                }
            }
            .padding(.top, 52).padding(.horizontal, 18).padding(.bottom, 26)

            VStack(spacing: 3) {
                item("Spielen", "play.fill", .main, "1")
                item("Mods", "puzzlepiece.extension.fill", .mods, "2", detail: catalog.isBusy ? "↓ " + catalog.shortText : (m.modLabel ?? "Grundspiel"))
                if m.hasSpecs { item("Einsätze", "slider.horizontal.3", .einsaetze, "3") }
                if MPSplit.profile(for: m.activeMod) != nil { item("Multiplayer", "person.3.fill", .multiplayer, "7") }
                item("Spiel", "gearshape.fill", .spiel, "4")
                item("FMS", "dot.radiowaves.left.and.right", .fms, "5", dot: m.fmsRunning)
                item("Info & Updates", "info.circle.fill", .info, "6", badge: updateBadge)
            }
            .padding(.horizontal, 10)

            Spacer(minLength: 16)
            music.padding(.horizontal, 18)
            Text(Paths.versionText).font(Theme.mono(10)).foregroundColor(Theme.faint).lineLimit(1).truncationMode(.middle)
                .padding(.horizontal, 18).padding(.top, 12).padding(.bottom, 16)
                .textSelection(.enabled)
        }
        .frame(maxHeight: .infinity, alignment: .top)
        .background(Theme.sidebar)
    }

    var updateBadge: Bool { if case .available = rc.state { return true }; return false }

    func item(_ title: String, _ icon: String, _ page: Page, _ key: Character, detail: String? = nil, dot: Bool = false, badge: Bool = false) -> some View {
        let sel = m.page == page || (page == .mods && m.page == .einsaetze && !m.hasSpecs)
        return Button {
            if page == .spiel { m.updateScreenInfo() }
            m.page = page
        } label: {
            HStack(spacing: 10) {
                Image(systemName: icon).font(.system(size: 13, weight: .semibold)).frame(width: 20)
                    .foregroundColor(sel ? Theme.amber : Theme.dim)
                Text(title).font(.system(size: 13.5, weight: sel ? .semibold : .medium)).foregroundColor(sel ? Theme.text : Theme.dim)
                Spacer(minLength: 4)
                if let d = detail { Text(d).font(.system(size: 11)).foregroundColor(Theme.faint).lineLimit(1) }
                if dot { StatusDot(on: true) }
                if badge { Circle().fill(Theme.amber).frame(width: 8, height: 8).accessibilityLabel("Update verfügbar") }
            }
            .padding(.horizontal, 10).frame(height: 34)
            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(sel ? Theme.cardHi : .clear))
            .overlay(alignment: .leading) {
                if sel { RoundedRectangle(cornerRadius: 1.5).fill(Theme.amber).frame(width: 3, height: 16).offset(x: -1) }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .keyboardShortcut(KeyEquivalent(key), modifiers: .command)
        .help("\(title) (⌘\(String(key)))")
        .accessibilityAddTraits(sel ? .isSelected : [])
    }

    var music: some View {
        let off = m.music.forcedMute || m.cfg.musicMuted
        return VStack(alignment: .leading, spacing: 6) {
            Text("Titelmusik").font(.system(size: 11, weight: .medium)).foregroundColor(Theme.faint)
            HStack(spacing: 8) {
                Button { m.setMusicMuted(!m.music.muted) } label: {
                    Image(systemName: off ? "speaker.slash.fill" : "speaker.wave.2.fill").font(.system(size: 12)).frame(width: 22, height: 22)
                }
                .buttonStyle(.plain).foregroundColor(off ? Theme.faint : Theme.text)
                .help(m.music.forcedMute ? "Musik aus (Testmodus)" : off ? "Titelmusik einschalten" : "Titelmusik stummschalten")
                .accessibilityLabel(off ? "Titelmusik einschalten" : "Titelmusik stummschalten")
                Slider(value: Binding(get: { m.cfg.musicVolume }, set: { m.setMusicVolume($0) }), in: 0...1)
                    .controlSize(.small).disabled(off).accessibilityLabel("Lautstärke Titelmusik")
            }
        }
    }
}

// MARK: - Spielen

struct PlayView: View {
    @ObservedObject var m: Model

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            LCDPanel(m: m)
            // Ein Startweg: Grundspiel oder Mod wählen, Start -> Hauptmenü des Spiels.
            // Direkt-/Schnell-/Multiplayer-Skripte aus den Mod-Profilen bietet der Launcher nicht mehr an.
            HStack(spacing: 14) {
                StartTile(title: "Spielen", subtitle: m.modLabel.map { "Mod \($0) · Hauptmenü des Spiels" } ?? "Grundspiel · Hauptmenü des Spiels",
                          icon: "play.fill", primary: true, shortcut: "Return ↩") { m.launch(.normal) }
                    .keyboardShortcut(.defaultAction)
                StartTile(title: m.modLabel ?? "Grundspiel", subtitle: m.activeMod.isBase ? "Ohne Mod. Mod wählen …" : "Mod aktiv. Wechseln …",
                          icon: "puzzlepiece.extension.fill") { m.page = .mods }
                    .frame(width: 280)
                    .help("Mods: was beim nächsten Start geladen wird")
            }
            .frame(height: 168)
            .disabled(m.running)

            if let a = m.missingAssets, !m.running {
                VStack(alignment: .leading, spacing: 4) {
                    Label("Im letzten Spiel (\(m.missingAssetsMod)) fehlten \(a.count) Modell-Dateien", systemImage: "exclamationmark.triangle.fill")
                        .font(.system(size: 13, weight: .semibold)).foregroundColor(Theme.warn)
                    Hint("Zum Beispiel: " + a.examples.prefix(3).joined(separator: " · ") + ". Die Mod ist unvollständig oder beschädigt installiert – bitte auf der Seite „Mods“ entfernen und neu installieren.", color: Theme.warn)
                }
                .padding(12).frame(maxWidth: .infinity, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: 8).stroke(Theme.warn.opacity(0.6)))
            }

            if m.running {
                HStack(spacing: 12) {
                    StatusDot(on: true)
                    Text("Spiel läuft (PID \(String(m.gamePid))). Musik pausiert.").font(.system(size: 13)).foregroundColor(Theme.text)
                    Spacer()
                    Button("Spiel beenden") { m.terminateGame() }.buttonStyle(EMButtonStyle(kind: .danger))
                }
                .padding(.horizontal, 16).frame(height: 48)
                .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Theme.card))
                .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Theme.line))
            }

            if !m.oldApps.isEmpty { OldAppCard(m: m) }
            CatalogUpdateCard(m: m)
            FMSQuickCard(m: m)
            Spacer(minLength: 0)
        }
    }
}

/// FMS auf der Startseite: Server starten/beenden, Adresse
struct FMSQuickCard: View {
    @ObservedObject var m: Model
    var body: some View {
        HStack(alignment: .center, spacing: 16) {
            ZStack {
                Circle().fill(Theme.cardHi)
                Image(systemName: "dot.radiowaves.left.and.right").font(.system(size: 15, weight: .semibold))
                    .foregroundColor(m.fmsRunning ? Theme.green : Theme.amber)
            }
            .frame(width: 38, height: 38)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 8) {
                    Text("FMS").font(.system(size: 14, weight: .semibold)).foregroundColor(Theme.text)
                    StatusDot(on: m.fmsRunning)
                }
                Text(m.fmsRunning ? (m.hasFMSVehicles ? "Statusseite läuft – im Browser oder auf dem Handy öffnen" : "Einsatzliste läuft – im Browser oder auf dem Handy öffnen")
                                  : (m.hasFMSVehicles ? "Fahrzeugstatus und Einsätze fürs Handy" : "Einsatzliste fürs Handy (Fahrzeugstatus nur mit Mod-Profil)"))
                    .font(.system(size: 12)).foregroundColor(Theme.dim).lineLimit(1)
            }
            Spacer(minLength: 8)
            if m.fmsRunning {
                let u = m.lanURLs.first ?? m.localURL(withToken: false)
                Text(u).font(Theme.mono(12)).foregroundColor(Theme.text).textSelection(.enabled).lineLimit(1)
                Button { m.copy(u + (m.cfg.fmsPassword.isEmpty ? "" : "?k=" + m.cfg.fmsPassword)) } label: { Image(systemName: "doc.on.doc") }
                    .buttonStyle(EMButtonStyle(kind: .secondary)).help("Adresse kopieren").accessibilityLabel("Adresse kopieren")
            }
            if let e = m.fmsError { Text(e).font(.system(size: 11.5)).foregroundColor(Theme.warn).lineLimit(2).frame(maxWidth: 180) }
            Button(m.fmsRunning ? "Beenden" : "Starten") { m.toggleFMS() }
                .buttonStyle(EMButtonStyle(kind: m.fmsRunning ? .danger : .secondary))
                .keyboardShortcut("e", modifiers: [.command, .shift])
                .help(m.fmsRunning ? "Statusserver beenden (⇧⌘E)" : "Statusserver auf Port \(String(m.fmsPort)) starten (⇧⌘E)")
        }
        .padding(.horizontal, 18).padding(.vertical, 14)
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Theme.card))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Theme.line))
    }
}

// MARK: - Einstellungen: Import/Export

struct TransferButtons: View {
    @ObservedObject var m: Model
    var body: some View {
        HStack(spacing: 6) {
            Button { m.importSettings() } label: { Label("Importieren", systemImage: "square.and.arrow.down") }
            Button { m.exportSettings() } label: { Label("Exportieren", systemImage: "square.and.arrow.up") }
        }
        .buttonStyle(EMButtonStyle(kind: .plain))
        .help("Einsatz- und Spiel-Regler als Datei austauschen (z. B. für gleiche Einstellungen im Multiplayer)")
    }
}

// MARK: - Einsätze

struct EinsaetzeView: View {
    @ObservedObject var m: Model
    @State private var gameRunning = false
    private var locked: Bool { m.running || gameRunning }
    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            PageHeader(title: "Einsätze", subtitle: "Häufigkeit und Arten der Einsätze im Endlosspiel\(m.modLabel.map { " · " + $0 } ?? "")") { TransferButtons(m: m) }
            if !m.transferMessage.isEmpty { Hint(m.transferMessage) }
            if locked { Hint("Das Spiel läuft. Regler, Import und Code sind gesperrt, bis es beendet ist (das Spiel liest die Dateien nur beim Start).", color: Theme.amber) }
            if let o = m.specsOriginal {
                let d = Specs.derived(o, m.specs)
                HStack(alignment: .top, spacing: 16) {
                    ScrollView(showsIndicators: false) {
                    VStack(spacing: 12) {
                    Card(title: "Gesamt", icon: "dial.medium") {
                        labeled("Häufigkeit", "\(String(format: "%.2g", m.specs.globalMul))× Standard") {
                            Slider(value: Binding(get: { m.specs.globalMul }, set: { m.specs.globalMul = ($0 * 20).rounded() / 20 }), in: 0...4)
                                .accessibilityLabel("Häufigkeit")
                        }
                        labeled("Intensität", "\(Int(m.specs.intensity)) %") {
                            Slider(value: Binding(get: { m.specs.intensity }, set: { m.specs.intensity = $0.rounded() }), in: 0...100)
                                .accessibilityLabel("Intensität")
                        }
                        Text("Mindestabstand \(Int(d.minDuration)) s · längste Pause \(Int(d.maxIdle)) s\nGlobalEventFrequencyFactor \(XMLPatch.fmt(d.globalFactor))")
                            .font(Theme.mono(11)).foregroundColor(Theme.dim)
                        HStack(spacing: 8) {
                            Button("Ruhig") { m.specsPreset("ruhig") }
                            Button("Standard") { m.specsPreset("standard") }
                            Button("Daueralarm") { m.specsPreset("daueralarm") }
                        }
                        .buttonStyle(EMButtonStyle(kind: .secondary, height: 28))
                        if !m.specsMessage.isEmpty { Hint(m.specsMessage) }
                        HStack(spacing: 8) {
                            Button("Speichern") { m.saveSpecs() }.buttonStyle(EMButtonStyle(kind: .primary)).keyboardShortcut("s", modifiers: .command)
                            Button("Zurücksetzen") { m.resetSpecs() }.buttonStyle(EMButtonStyle(kind: .secondary))
                        }
                    }
                    .disabled(locked)
                    if m.cfg.mpWindowsCompat { Hint("„Mit Windows-Spielern“ ist an (Karte „Multiplayer“): Die Einsatzregler sind gerade aus, es laufen die Original-Einsätze.", color: Theme.amber) }
                    if m.mpContext != nil { multiplayerCard }
                    }
                    }
                    .frame(width: 320).frame(maxHeight: .infinity)
                    Card(title: "Einsatzarten", icon: "list.bullet.rectangle", padding: 0) {
                        ScrollView {
                            LazyVStack(spacing: 0) { ForEach(o.events) { e in row(e) } }
                        }
                    }
                    .frame(maxHeight: .infinity)
                    .disabled(locked)
                }
            } else {
                Card { Hint("Einsatzdatei nicht gefunden:\n\(Paths.specsOriginal)") }
            }
        }
        .onAppear { gameRunning = Updater.gameRunning() }
        .onReceive(Timer.publish(every: 3, on: .main, in: .common).autoconnect()) { _ in gameRunning = Updater.gameRunning() }
    }

    /// Anzeige in Zeilen zu drei Vierergruppen (kopiert wird der ganze Code in einer Zeile); ein kurzer Rest
    /// (z. B. ein einzelnes Zeichen) hängt an der vorigen Zeile statt allein in einer eigenen
    func codeLines(_ c: String) -> String {
        let g = c.split(separator: "-").map(String.init)
        var lines = stride(from: 0, to: g.count, by: 3).map { Array(g[$0..<min($0 + 3, g.count)]) }
        if lines.count > 1, let last = lines.last, last.count == 1, last[0].count < 4 {
            lines.removeLast(); lines[lines.count - 1].append(last[0])
        }
        return lines.map { $0.joined(separator: "-") }.joined(separator: "\n")
    }

    /// Multiplayer: Code, Eingabe, Pruefwert
    var multiplayerCard: some View {
        Card(title: "Multiplayer", icon: "person.2") {
            Toggle(isOn: Binding(get: { m.cfg.mpWindowsCompat }, set: { m.setWindowsCompat($0) })) {
                VStack(alignment: .leading, spacing: 1) {
                    Text("Mit Windows-Spielern").font(.system(size: 13, weight: .semibold))
                    Text("Die Einsatzregler sind dann aus, es laufen die Original-Einsätze der Mod – auch im Einzelspiel. Das Spiel prüft beim Beitritt beide Einsatzdateien. Deine Einstellungen bleiben gespeichert und gelten wieder, sobald der Schalter aus ist.").font(.system(size: 12)).foregroundColor(Theme.dim)
                }
            }
            .toggleStyle(.switch).disabled(locked)
            if m.mpIsOriginal {
                Hint("Multiplayer-Einsätze: Original – Windows-Spieler mit unveränderter Mod können beitreten.", color: Theme.green)
            } else {
                Hint("Multiplayer-Einsätze angepasst: nur Mac-Spieler mit demselben Code können beitreten. Für Windows-Mitspieler „Mit Windows-Spielern“ einschalten.", color: Theme.amber)
            }
            if !m.cfg.mpWindowsCompat {
            VStack(alignment: .leading, spacing: 4) {
                Text("Dein Code").font(.system(size: 11.5)).foregroundColor(Theme.dim)
                Text(codeLines(m.mpCode ?? "–")).font(Theme.mono(18, .bold)).foregroundColor(Theme.amber).textSelection(.enabled)
                Button { if let c = m.mpCode { m.copy(c); m.mpMessage = "Code kopiert." } } label: { Label("Code kopieren", systemImage: "doc.on.doc") }
                    .buttonStyle(EMButtonStyle(kind: .secondary, height: 26))
            }
            HStack(spacing: 8) {
                TextField("Code eingeben", text: $m.mpInput).textFieldStyle(.roundedBorder).font(Theme.mono(13))
                    .onSubmit { m.applyMPCode() }.disabled(locked)
                Button("Übernehmen") { m.applyMPCode() }.buttonStyle(EMButtonStyle(kind: .secondary, height: 28))
                    .disabled(locked || m.mpInput.trimmingCharacters(in: .whitespaces).isEmpty)
            }
            }
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 6) {
                    Text("Multiplayer-Prüfwert").font(.system(size: 12)).foregroundColor(Theme.dim)
                    Text(m.mpFingerprint ?? "–").font(Theme.mono(13, .bold)).foregroundColor(Theme.text).textSelection(.enabled)
                }
                Text("Muss beim Mitspieler gleich sein.").font(.system(size: 12)).foregroundColor(Theme.dim)
            }
            if m.specsUnsaved { Hint("Ungespeicherte Änderungen: Code und Prüfwert gelten erst nach „Speichern“.", color: Theme.amber) }
            if !m.mpMessage.isEmpty { Hint(m.mpMessage) }
            Hint("Im Multiplayer müssen Host und Mitspieler denselben Code haben, sonst lehnt das Spiel den Beitritt ab („Inhalt stimmt nicht überein“). Änderungen gelten ab dem nächsten Spielstart.")
        }
    }

    func row(_ e: EventSpec) -> some View {
        let en = Binding(get: { m.specs.enabled[e.name] ?? e.enabled }, set: { m.specs.enabled[e.name] = $0 })
        let f = Binding(get: { m.specs.freqFactor[e.name] ?? 1 }, set: { m.specs.freqFactor[e.name] = ($0 * 20).rounded() / 20 })
        return HStack(spacing: 12) {
            Toggle("", isOn: en).labelsHidden().toggleStyle(.switch).controlSize(.mini).accessibilityLabel(Specs.display(e.name))
            Text(Specs.display(e.name)).font(.system(size: 13)).lineLimit(1).minimumScaleFactor(0.75)
                .frame(minWidth: 150, maxWidth: 200, alignment: .leading).foregroundColor(en.wrappedValue ? Theme.text : Theme.faint)
            Slider(value: f, in: 0...3).controlSize(.small).disabled(!en.wrappedValue || e.freq == 0)
                .accessibilityLabel("Häufigkeit \(Specs.display(e.name))")
            Text("\(String(format: "%.2g", f.wrappedValue))× (\(XMLPatch.fmt(e.freq * f.wrappedValue)))")
                .font(Theme.mono(11)).foregroundColor(Theme.dim).frame(width: 86, alignment: .trailing)
        }
        .padding(.horizontal, 14).padding(.vertical, 5)
        .overlay(alignment: .bottom) { Rectangle().fill(Theme.line.opacity(0.7)).frame(height: 1) }
        .opacity(en.wrappedValue ? 1 : 0.6)
    }

    func labeled<C: View>(_ t: String, _ v: String, @ViewBuilder _ c: () -> C) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack { Text(t).foregroundColor(Theme.text); Spacer(); Text(v).font(Theme.mono(12)).foregroundColor(Theme.amber) }.font(.system(size: 13))
            c()
        }
    }
}

// MARK: - Spiel

struct GameSettingsView: View {
    @ObservedObject var m: Model
    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            PageHeader(title: "Spiel", subtitle: "Anzeige, Leistung und Lautstärke (em4.cfg) – gilt ab dem nächsten Start") { TransferButtons(m: m) }
            if !m.transferMessage.isEmpty { Hint(m.transferMessage) }
            ScrollView {
                VStack(spacing: 16) {
                    Group {
                        Card(title: "Anzeige", icon: "display") {
                            FormRow(label: "Auflösung") {
                                Picker("Auflösung", selection: $m.cfg.resolution) {
                                    Text("Automatisch (Bildschirm)").tag("auto")
                                    ForEach(Model.resolutions, id: \.self) { Text($0.replacingOccurrences(of: "x", with: "×")).tag($0) }
                                }.labelsHidden().frame(maxWidth: 240)
                            }
                            Hint(m.cfg.resolution == "auto"
                                 ? "Passt sich beim Start dem Bildschirm an, auf dem dieses Fenster steht. \(m.screenInfo)"
                                 : "Feste Auflösung, wird in em4.cfg geschrieben.")
                            FormRow(label: "Vollbild") {
                                Toggle("Vollbild", isOn: Binding(get: { !m.cfg.windowed }, set: { m.cfg.windowed = !$0 })).labelsHidden().toggleStyle(.switch)
                            }
                            FormRow(label: "Detailstufe") {
                                Picker("Detailstufe", selection: $m.game.detail) { Text("Niedrig").tag(0); Text("Mittel").tag(1); Text("Hoch").tag(2) }
                                    .pickerStyle(.segmented).labelsHidden().fixedSize()
                            }
                            FormRow(label: "Spielername") {
                                TextField("Name im Multiplayer", text: $m.game.name).textFieldStyle(.roundedBorder).frame(maxWidth: 240)
                            }
                        }
                        Card(title: "Leistung", icon: "gauge.with.dots.needle.33percent") {
                            FormRow(label: "Bildrate") {
                                Picker("Bildrate", selection: $m.cfg.fpsCap) {
                                    Text("30").tag(30); Text("40").tag(40); Text("50").tag(50); Text("60").tag(60); Text("unbegrenzt").tag(0)
                                }.pickerStyle(.segmented).labelsHidden().fixedSize()
                            }
                            FormRow(label: "Im Hintergrund") {
                                Picker("Im Hintergrund", selection: $m.cfg.bgFps) { Text("15 fps").tag(15); Text("aus").tag(0) }
                                    .pickerStyle(.segmented).labelsHidden().fixedSize()
                            }
                            Hint(fpsHelp)
                        }
                    }
                    Group {
                        Card(title: "Lautstärke", icon: "speaker.wave.2.fill") {
                            vol("Musik", $m.game.music)
                            vol("Oberfläche", $m.game.ui)
                            vol("Effekte", $m.game.fx)
                            vol("Videos", $m.game.video)
                            HStack(spacing: 10) {
                                vol("Sprache", $m.game.voice).disabled(m.game.voiceDefault)
                                Toggle("Standard", isOn: $m.game.voiceDefault).toggleStyle(.checkbox)
                            }
                        }
                        Card(title: "Leistungsprotokoll", icon: "waveform.path.ecg") {
                            Hint("Das Spiel schreibt Bildrate und Ruckler in \(Paths.logName).log. Nach einer Runde die Datei schicken.")
                            Button("Protokoll im Finder zeigen") { m.revealLog() }.buttonStyle(EMButtonStyle(kind: .secondary))
                        }
                    }
                }
            }
            HStack(spacing: 12) {
                if !m.gameMessage.isEmpty { Hint(m.gameMessage) }
                if m.running { Hint("Während das Spiel läuft, ist Speichern gesperrt.", color: Theme.amber) }
                Spacer()
                Button("Speichern") { m.saveGameSettings() }.buttonStyle(EMButtonStyle(kind: .primary)).disabled(m.running)
                    .keyboardShortcut("s", modifiers: .command)
            }
        }
    }

    var fpsHelp: String {
        let a: String
        switch m.cfg.fpsCap {
        case 30: a = "30 = maximal sparen (rund ein Drittel der CPU-Last von „unbegrenzt“), Mauszeiger und Kamera wirken träger."
        case 0: a = "Unbegrenzt = so schnell wie möglich, fast ein ganzer CPU-Kern, Lüfter und Akku leiden."
        case 60: a = "60 = flüssig, etwa 40 % weniger CPU-Last als unbegrenzt."
        default: a = "\(m.cfg.fpsCap) = Mittelweg zwischen Sparen (30) und flüssig (60)."
        }
        return a + " 40 und 60 laufen auf 120-Hz-Displays gleichmäßig. Im Hintergrund: Bildrate ohne Fokus oder minimiert."
    }

    func vol(_ t: String, _ b: Binding<Double>) -> some View {
        HStack(spacing: 10) {
            Text(t).font(.system(size: 13)).foregroundColor(Theme.dim).frame(width: 84, alignment: .leading)
            Slider(value: b, in: 0...1).controlSize(.small).accessibilityLabel("Lautstärke \(t)")
            Text("\(Int(b.wrappedValue * 100)) %").font(Theme.mono(11)).foregroundColor(Theme.dim).frame(width: 40, alignment: .trailing)
        }
    }
}

// MARK: - FMS / Webhook

struct FMSSettingsView: View {
    @ObservedObject var m: Model
    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            PageHeader(title: "FMS", subtitle: m.hasFMSVehicles ? "FMS-Statusseite und Einsatzliste im lokalen Netz" : "Einsatzliste im lokalen Netz")
            ScrollView {
                VStack(spacing: 16) {
                    Card(title: "Statusserver", icon: "dot.radiowaves.left.and.right") {
                        if !m.hasFMSVehicles {
                            Hint(m.activeMod.isBase ? "Im Grundspiel zeigt die Seite die offenen Einsätze. Fahrzeugstatus gibt es nur mit einer Mod, die das FMS unterstützt."
                                 : "Für die Mod \(m.modLabel ?? "") ist keine FMS-Konfiguration bekannt: nur Einsatzliste, keine Fahrzeugstatus.")
                        }
                        FormRow(label: "Port") {
                            TextField("8480", value: $m.cfg.fmsPort, format: .number.grouping(.never)).textFieldStyle(.roundedBorder).frame(width: 100)
                        }
                        FormRow(label: "Passwort") {
                            TextField("leer = offen im LAN", text: $m.cfg.fmsPassword).textFieldStyle(.roundedBorder).frame(maxWidth: 260)
                        }
                        Hint("Basic Auth oder ?k=<Passwort> in der URL. Gilt ab dem nächsten Start des Servers.")
                        FormRow(label: "Marker abgleichen") {
                            TextField("leer = aus", text: $m.cfg.fmsSyncPeer, prompt: Text(verbatim: "Adresse eines Mitspielers, z. B. 192.168.1.20 oder 192.168.1.20:8480/?k=passwort"))
                                .textFieldStyle(.roundedBorder).frame(maxWidth: 420)
                        }
                        if !m.fmsPeers.isEmpty {
                            FormRow(label: "Im Netz") {
                                VStack(alignment: .leading, spacing: 6) {
                                    ForEach(m.fmsPeers) { p in
                                        HStack(spacing: 8) {
                                            Text(p.name).font(.system(size: 12.5)).foregroundColor(Theme.text)
                                            Text(p.address).font(Theme.mono(11.5)).foregroundColor(Theme.dim)
                                            if m.cfg.fmsSyncPeer == p.address {
                                                Text("wird abgeglichen").font(.system(size: 12)).foregroundColor(Theme.green)
                                            } else {
                                                Button("Abgleichen") { m.applySyncPeer(p.address) }.buttonStyle(EMButtonStyle(kind: .secondary))
                                            }
                                        }
                                    }
                                }
                            }
                        }
                        Hint("Multiplayer: Eigene Marker auf der Karte werden alle 5 Sekunden mit dem FMS des Mitspielers abgeglichen (neu und gelöscht). Es reicht, wenn einer die Adresse des anderen einträgt – andere Launcher mit laufendem FMS im selben Netz erscheinen hier von selbst.")
                        HStack(spacing: 12) {
                            Button(m.fmsRunning ? "Server beenden" : "Server starten") { m.toggleFMS() }
                                .buttonStyle(EMButtonStyle(kind: m.fmsRunning ? .danger : .primary))
                            StatusDot(on: m.fmsRunning)
                            Text(m.fmsRunning ? "läuft" : "aus").font(.system(size: 12)).foregroundColor(Theme.dim)
                            if let e = m.fmsError { Hint(e, color: Theme.warn) }
                        }
                        if m.fmsRunning {
                            ForEach(m.lanURLs.isEmpty ? [m.localURL(withToken: false)] : m.lanURLs, id: \.self) { u in
                                HStack(spacing: 8) {
                                    Text(u).font(Theme.mono(12)).foregroundColor(Theme.text).textSelection(.enabled)
                                    Button { m.copy(u + (m.cfg.fmsPassword.isEmpty ? "" : "?k=" + m.cfg.fmsPassword)) } label: { Image(systemName: "doc.on.doc") }
                                        .buttonStyle(EMButtonStyle(kind: .plain)).help("Adresse kopieren").accessibilityLabel("Adresse kopieren")
                                }
                            }
                            if let u = m.lanURLs.first {
                                let full = u + (m.cfg.fmsPassword.isEmpty ? "" : "?k=" + (m.cfg.fmsPassword.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? ""))
                                HStack(alignment: .center, spacing: 14) {
                                    if let qr = QRCode.image(full) {
                                        Image(nsImage: qr).interpolation(.none).resizable().frame(width: 132, height: 132)
                                            .padding(6).background(Color.white).cornerRadius(6)
                                            .accessibilityLabel("QR-Code der FMS-Adresse")
                                    }
                                    Hint("Mit der Kamera von iPad oder Handy scannen (gleiches WLAN). Tipp fürs iPad: in Safari „Teilen → Zum Home-Bildschirm“ – dann öffnet sich das FMS ohne Browserleisten im Vollbild.")
                                }
                            }
                            Hint("Server läuft: Änderungen erst nach Beenden und erneutem Start.", color: Theme.amber)
                        }
                    }
                    AerialMapCard(m: m)
                    Card(title: "Webhook", icon: "paperplane.fill") {
                        FormRow(label: "URL") {
                            TextField("Webhook-URL", text: $m.cfg.haWebhookURL, prompt: Text(verbatim: "leer = aus, z. B. http://homeassistant.local:8123/api/webhook/<id>"))
                                .textFieldStyle(.roundedBorder)
                        }
                        FormRow(label: "Ereignisse", alignment: .top) {
                            LazyVGrid(columns: [GridItem(.adaptive(minimum: 190), alignment: .leading)], alignment: .leading, spacing: 6) {
                                ForEach(FMSEventKind.all, id: \.self) { k in
                                    Toggle(FMSEventKind.labels[k] ?? k, isOn: Binding(
                                        get: { m.cfg.haEvents.contains(k) },
                                        set: { on in m.cfg.haEvents.removeAll { $0 == k }; if on { m.cfg.haEvents.append(k) } }))
                                    .toggleStyle(.checkbox).font(.system(size: 12.5))
                                }
                            }
                        }
                        HStack(spacing: 12) {
                            Button("Test senden") { m.testWebhook() }.buttonStyle(EMButtonStyle(kind: .secondary)).disabled(m.cfg.haWebhookURL.isEmpty)
                            if !m.haResult.isEmpty { Hint(m.haResult) }
                        }
                        Hint("Schickt neue Einsätze (mit FMS-Mod auch Statuswechsel) als JSON-POST, nur Live-Änderungen. Fehler werden nicht wiederholt. Gilt ab dem nächsten Start des Servers.")
                    }
                }
            }
        }
    }
}

/// QR-Code (CoreImage) für die FMS-Adresse
enum QRCode {
    static func image(_ text: String) -> NSImage? {
        guard let f = CIFilter(name: "CIQRCodeGenerator") else { return nil }
        f.setValue(Data(text.utf8), forKey: "inputMessage"); f.setValue("M", forKey: "inputCorrectionLevel")
        guard let ci = f.outputImage else { return nil }
        let rep = NSCIImageRep(ciImage: ci.transformed(by: CGAffineTransform(scaleX: 8, y: 8)))
        let img = NSImage(size: rep.size); img.addRepresentation(rep)
        return img
    }
}

/// Kartierer: Luftbild der Freispiel-Karte für die FMS-Karte (launcher/Kartierer.swift)
struct AerialMapCard: View {
    @ObservedObject var m: Model
    var body: some View {
        Card(title: "Luftbild der Karte", icon: "map") {
            if let src = m.aerialMapSource {
                let date = m.aerialMapDate(src)
                Hint("Das Spiel fotografiert die Karte \(src.title) von oben und setzt daraus ein Luftbild zusammen. Die FMS-Karte zeigt es dann statt der Minimap, mit Zoom und Verschieben (auch auf dem iPad). Bleibt auf diesem Mac, es wird nichts hochgeladen.")
                if m.aerialMaps.count > 1 {
                    FormRow(label: "Karte") {
                        Picker("", selection: Binding(get: { src.key }, set: { m.aerialMapKey = $0 })) {
                            ForEach(m.aerialMaps, id: \.key) { k in
                                Text(k.title + (m.aerialMapDate(k) != nil ? "  ✓" : "")).tag(k.key)
                            }
                        }.labelsHidden().frame(maxWidth: 260).disabled(m.kartiererBusy)
                    }
                }
                FormRow(label: "Auflösung") {
                    Picker("", selection: $m.aerialQuality) {
                        ForEach(Kartierer.Quality.allCases) { q in Text(q.label).tag(q) }
                    }.labelsHidden().frame(maxWidth: 240).disabled(m.kartiererBusy)
                    Text(m.aerialQuality.duration).font(.system(size: 12)).foregroundColor(Theme.dim)
                }
                HStack(spacing: 12) {
                    Button(date == nil ? "Luftbild erstellen" : "Neu erstellen") { m.createAerialMap() }
                        .buttonStyle(EMButtonStyle(kind: date == nil ? .primary : .secondary))
                        .disabled(m.running || m.kartiererBusy)
                    if m.kartiererBusy { ProgressView().controlSize(.small) }
                    if let d = date, !m.kartiererBusy {
                        let px = m.aerialMapInfo(src).map { " · \($0.groesse) px" } ?? ""
                        Text("vorhanden, Stand \(d.formatted(date: .abbreviated, time: .shortened))\(px)").font(.system(size: 12)).foregroundColor(Theme.dim)
                    }
                }
                if !m.kartiererState.isEmpty { Hint(m.kartiererState, color: m.kartiererBusy ? Theme.amber : Theme.dim) }
                if m.running && !m.kartiererBusy { Hint("Erst das laufende Spiel beenden.", color: Theme.amber) }
                Hint("Das Spiel startet dafür selbst, lädt das Endlosspiel und beendet sich danach. Währenddessen nicht ins Spielfenster klicken.")
            } else {
                Hint("Für \(m.activeMod.title) wurde keine Karte gefunden.")
            }
        }
    }
}

// MARK: - Mods

struct ModsView: View {
    @ObservedObject var m: Model
    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            PageHeader(title: "Mods", subtitle: "Was beim nächsten Start geladen wird")
            Card(padding: 0) {
                ScrollView { list }.scrollBounceBehavior(.basedOnSize)
                    .frame(height: min(420, CGFloat(m.mods.count + 1) * 57))
            }
            VStack(alignment: .leading, spacing: 8) {
                if m.mods.isEmpty { Hint("Keine Mods unter \(Mods.modsDir) gefunden (Ordner mit e4mod.info).") }
                if m.modFromEnv { Hint("EM4_MOD ist in der Umgebung gesetzt und überschreibt die Auswahl.", color: Theme.amber) }
                if !m.modMessage.isEmpty { Hint(m.modMessage, color: Theme.amber) }
                Hint("Die Auswahl gilt ab dem nächsten Spielstart und wird in launcher.json gespeichert. Einsatzregler und FMS-Fahrzeugstatus gibt es nur für Mods mit Profil; jede Mod startet ins Hauptmenü des Spiels.")
            }
            // Selbst heruntergeladene Mod hinzufügen (ModImport.swift)
            ModImportSection(m: m)
            // Skript-Patches der gewählten Mod (Fuchsburg: Leistungs-Patch), Standard an
            ScriptPatchSection(m: m)
            // Mods aus EmergencyX: installieren, aktualisieren, entfernen (lädt erst nach Zustimmung)
            ModCatalogSection(m: m)
            Spacer(minLength: 0)
        }
    }

    var list: some View {
        let viaX = ModCatalog.catalogFolders()
        return VStack(spacing: 0) {
            row(folder: "", title: "Grundspiel", detail: "Emergency 4 ohne Mod", features: [])
            ForEach(m.mods, id: \.folder) { r in
                row(folder: r.folder, title: r.title, detail: detail(r),
                    features: features(r) + (ModCatalog.isCatalogFolder(r.folder, viaX) ? ["über EmergencyX"] : []))
            }
        }
    }

    func detail(_ r: ResolvedMod) -> String {
        var t = "Ordner " + r.folder
        if let n = r.name, n != r.title { t += " · " + n }
        if let v = r.version, r.name?.contains(v) != true { t += " · Version " + v }
        return t
    }
    func features(_ r: ResolvedMod) -> [String] {
        var f: [String] = []
        if r.profile?.specsRel != nil { f.append("Einsatzregler") }
        if r.fmsConfig != nil { f.append("FMS") }
        if r.dataLayer != nil { f.append("Data-Schicht") }
        return r.profile == nil && f.isEmpty ? ["ohne Profil"] : f
    }

    func row(folder: String, title: String, detail: String, features: [String]) -> some View {
        let sel = Paths.mod.caseInsensitiveCompare(folder) == .orderedSame
        return Button { m.selectMod(folder) } label: {
            HStack(spacing: 14) {
                ZStack {
                    Circle().strokeBorder(sel ? Theme.amber : Theme.lineHi, lineWidth: 1.5).frame(width: 18, height: 18)
                    if sel { Circle().fill(Theme.amber).frame(width: 9, height: 9) }
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.system(size: 14, weight: .semibold)).foregroundColor(Theme.text)
                    Text(detail).font(.system(size: 11.5)).foregroundColor(Theme.dim).lineLimit(1)
                    if let bad = m.mangledMods[folder] {
                        Text("⚠ \(bad.count >= 20 ? "Viele" : "\(bad.count)") beschädigte Dateinamen (z. B. \((bad[0] as NSString).lastPathComponent)) – Dateien fehlen im Spiel. Bitte neu installieren.")
                            .font(.system(size: 11.5, weight: .semibold)).foregroundColor(Theme.warn).fixedSize(horizontal: false, vertical: true)
                    }
                }
                Spacer()
                HStack(spacing: 6) {
                    ForEach(features, id: \.self) { f in
                        Text(f).font(.system(size: 11, weight: .medium)).foregroundColor(Theme.dim)
                            .padding(.horizontal, 8).padding(.vertical, 3)
                            .background(Capsule().fill(Theme.cardHi))
                    }
                }
            }
            .padding(.horizontal, 18).padding(.vertical, 12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(sel ? Theme.amber.opacity(0.07) : .clear)
            .overlay(alignment: .bottom) { Rectangle().fill(Theme.line.opacity(0.7)).frame(height: 1) }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain).disabled(m.modFromEnv)
        .accessibilityLabel(title)
        .accessibilityAddTraits(sel ? .isSelected : [])
    }
}

// MARK: - Mod hinzufügen (ModImport.swift)

struct ModImportSection: View {
    @ObservedObject var m: Model
    @State private var busy = false
    @State private var message = ""
    @State private var color = Theme.dim
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                Button("Mod hinzufügen …") { choose() }
                    .buttonStyle(EMButtonStyle(kind: .plain)).disabled(busy || m.running)
                if busy { ProgressView().controlSize(.small); Hint("wird geprüft und kopiert …") }
            }
            Hint(ModImport.helpText, color: Theme.faint)
            if !message.isEmpty { Hint(message, color: color) }
        }
        .task {   // Testhilfe für Bilder: EM4_LAUNCHER_IMPORT=<pfad> beim Öffnen hinzufügen (ohne Ersetzen)
            if let p = Paths.env["EM4_LAUNCHER_IMPORT"], !p.isEmpty, message.isEmpty { start(p, ask: false) }
        }
    }

    func choose() {
        let panel = NSOpenPanel()
        panel.title = "Mod hinzufügen"
        panel.message = "Zip-Datei oder Ordner der Mod wählen (Ordner mit e4mod.info oder darüber)"
        panel.prompt = "Hinzufügen"
        panel.canChooseFiles = true; panel.canChooseDirectories = true; panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let u = panel.url else { return }
        start(u.path, ask: true)
    }

    func start(_ path: String, ask: Bool) {
        busy = true; message = ""
        Task.detached {
            let r = ModImport.run(path) { ex in
                guard ask else { return false }
                return DispatchQueue.main.sync {
                    let a = NSAlert()
                    a.messageText = "„Mods/\(ex)“ gibt es schon"
                    a.informativeText = "Ersetzen? Der vorhandene Ordner kommt in den Papierkorb. Einstellungen im Launcher bleiben."
                    a.addButton(withTitle: "Ersetzen"); a.addButton(withTitle: "Abbrechen")
                    return a.runModal() == .alertFirstButtonReturn
                }
            }
            await MainActor.run {
                busy = false
                message = r.message
                color = r.ok ? Theme.green : r.notice ? Theme.amber : Theme.warn
                if r.ok { m.reloadMods() }
            }
        }
    }
}

// MARK: - Skript-Patches (ScriptPatch.swift)

struct ScriptPatchSection: View {
    @ObservedObject var m: Model
    var body: some View {
        let mod = m.activeMod
        if !mod.isBase, let ps = mod.profile?.scriptPatches, !ps.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                Text("\(mod.title): Anpassungen").font(.headline).foregroundColor(Theme.text)
                ForEach(ps, id: \.id) { p in
                    let st = ScriptPatches.state(p, modDir: Mods.modsDir + "/" + mod.folder)
                    Toggle(p.title, isOn: Binding(
                        get: { p.isOn(off: m.cfg.scriptPatchesOff, on: m.cfg.scriptPatchesOn) },
                        set: { on in
                            m.cfg.scriptPatchesOff.removeAll { $0 == p.id }
                            m.cfg.scriptPatchesOn.removeAll { $0 == p.id }
                            if on != p.defaultOn { if on { m.cfg.scriptPatchesOn.append(p.id) } else { m.cfg.scriptPatchesOff.append(p.id) } }
                        }))
                        .toggleStyle(.switch).foregroundColor(Theme.dim).disabled(m.running || st != .ok)
                    if st != .ok { Hint(ScriptPatches.message(st, p), color: Theme.amber) }
                    else if !p.hint.isEmpty { Hint(p.hint) }
                }
                Hint("Die Mod-Dateien bleiben unverändert; die angepasste Datei entsteht beim Spielstart im Benutzerordner.")
            }
            .padding(14)
            .background(Theme.card).cornerRadius(10)
        }
    }
}
