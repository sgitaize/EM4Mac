// ModCatalogView.swift - Bereich „Mods aus EmergencyX“ auf der Mods-Seite (docs/EMERGENCYX-INTEGRATION.md):
// Kennzeichnung, Zustimmung vor der ersten Anfrage, Liste mit Installieren/Aktualisieren/Abbrechen/Entfernen, Adresse unter „Erweitert“.
// Dazu CatalogUpdateCard (Startseite, nur aus dem Zwischenspeicher).
import SwiftUI
import AppKit

/// App-weit EIN Store (nicht an die Mods-Seite gebunden): Ein laufender Download übersteht den Wechsel auf andere Seiten.
@MainActor
final class ModCatalogStore: ObservableObject {
    static let shared = ModCatalogStore()
    @Published var mods: [CatalogMod] = []
    @Published var info = CatalogProgress()
    @Published var busyName: String?
    private var started = Date()
    private var rateSamples: [(t: Date, done: Int64)] = []
    @Published var loading = false
    @Published var loadError: String?
    @Published var busyID: String?
    @Published var progress = 0.0
    @Published var errors: [String: String] = [:]
    @Published var messages: [String: String] = [:]
    @Published var consent = ModCatalog.hasConsent()
    @Published var askConsent = false
    @Published var confirmRemove: CatalogMod?
    var pending: CatalogMod?
    private var task: Task<Void, Never>?

    func load(source: String, force: Bool = false) {
        guard !loading, !source.trimmingCharacters(in: .whitespaces).isEmpty else { return }
        loading = true; loadError = nil
        Task {
            do { mods = try await ModCatalog.load(source: source, force: force) }
            catch { loadError = "\(error)"; mods = [] }
            loading = false
        }
    }

    func install(_ mod: CatalogMod, reload: @escaping () -> Void) {
        guard busyID == nil else { return }
        if !consent { pending = mod; askConsent = true; return }
        busyID = mod.id; busyName = mod.name; progress = 0; info = CatalogProgress(); errors[mod.id] = nil; messages[mod.id] = nil
        started = Date(); rateSamples = []
        task = Task {
            do {
                let r = try await ModCatalog.install(mod, progress: { p in Task { @MainActor in self.update(p) } })
                messages[mod.id] = r.message
            } catch { errors[mod.id] = "\(error)" }
            busyID = nil; busyName = nil; task = nil
            reload()
            objectWillChange.send()
        }
    }

    func cancel() { task?.cancel() }
    var isBusy: Bool { busyID != nil }

    private func update(_ p: CatalogProgress) {
        guard busyID != nil else { return }
        info = p; progress = p.fraction
        if p.phase == .download {
            let now = Date()
            rateSamples.append((now, p.done))
            rateSamples.removeAll { now.timeIntervalSince($0.t) > 20 }   // gleitendes Fenster 20 s
        }
    }
    /// Bytes pro Sekunde über die letzten 20 s (nil in den ersten 2 s)
    var rate: Double? {
        guard let a = rateSamples.first, let b = rateSamples.last else { return nil }
        let dt = b.t.timeIntervalSince(a.t)
        guard dt >= 2, b.done > a.done else { return nil }
        return Double(b.done - a.done) / dt
    }
    /// „37 % · 312 MB von 918 MB · noch 2:41“ (Download) bzw. Phasentext danach
    var statusText: String {
        switch info.phase {
        case .download:
            // ganze Zahlen, feste Breite (Mono-Schrift): nichts springt beim Hochzählen
            let mb = { (b: Int64) in Int((Double(b) / 1_000_000).rounded()) }
            guard info.total > 0 else { return "Download … \(mb(info.done)) MB" }
            let tot = String(mb(info.total))
            let pct = String(Int(info.fraction * 100))
            var t = String(repeating: " ", count: max(0, 3 - pct.count)) + pct + " % · "
                + String(repeating: " ", count: max(0, tot.count - String(mb(info.done)).count)) + "\(mb(info.done)) von \(tot) MB · "
            if let r = rate, r > 0 {
                let secs = Int((Double(info.total - info.done) / r).rounded())
                t += String(format: "ca. %2d:%02d", min(secs / 60, 99), secs % 60)
            } else { t += "ca. --:--" }
            return t
        case .verify: return "Prüfe Paket …"
        case .unpack: return "Entpacke … (kann eine Minute dauern)"
        case .finish: return "Übernehme nach Mods/ …"
        }
    }
    /// Kurzform für die Seitenleiste
    var shortText: String { info.phase == .download ? "\(Int(info.fraction * 100)) %" : info.phase.rawValue + " …" }

    func remove(_ mod: CatalogMod, reload: @escaping () -> Void) {
        errors[mod.id] = nil; messages[mod.id] = nil
        do { messages[mod.id] = try ModCatalog.remove(mod) } catch { errors[mod.id] = "\(error)" }
        reload()
        objectWillChange.send()
    }
}

struct ModCatalogSection: View {
    @ObservedObject var m: Model
    @ObservedObject private var store = ModCatalogStore.shared
    @State private var advanced = false

    private var source: String { m.cfg.modCatalogURL.trimmingCharacters(in: .whitespaces) }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Text("Mods aus EmergencyX").font(.headline).foregroundColor(Theme.text)
                Link("emergencyx.de", destination: URL(string: ModCatalog.homepage)!).font(.system(size: 12))
                Spacer()
                if m.cfg.modCatalogEnabled, !source.isEmpty {
                    if store.loading { ProgressView().controlSize(.small) }
                    Button("Aktualisieren") { store.load(source: source, force: true) }
                        .buttonStyle(EMButtonStyle(kind: .plain)).disabled(store.loading)
                }
            }
            Hint(ModCatalog.sourceText, color: Theme.faint)

            if !m.cfg.modCatalogEnabled {
                Hint(ModCatalog.loadText)
                Button("Katalog von EmergencyX laden") { m.cfg.modCatalogEnabled = true }
                    .buttonStyle(EMButtonStyle(kind: .secondary))
            } else if source.isEmpty {
                Hint("Keine Katalog-Adresse eingetragen – unter „Erweitert“ auf „Standard“ setzen. Bis dahin wird nichts abgefragt.", color: Theme.dim)
            } else {
                if let e = store.loadError { Hint(e, color: Theme.warn) }
                if !store.loading, store.loadError == nil, store.mods.isEmpty { Hint("Der Katalog enthält keine Mods für Emergency 4.") }
                ForEach(store.mods) { mod in row(mod) }
            }

            DisclosureGroup("Erweitert", isExpanded: $advanced) {
                VStack(alignment: .leading, spacing: 8) {
                    TextField("Katalog-Adresse (http/https) oder Datei", text: $m.cfg.modCatalogURL)
                        .textFieldStyle(.roundedBorder)
                        .onSubmit { if m.cfg.modCatalogEnabled { store.load(source: source, force: true) } }
                        .accessibilityLabel("Katalog-Adresse")
                    HStack(spacing: 10) {
                        if m.cfg.modCatalogURL != ModCatalog.defaultURL {
                            Button("Standard") { m.cfg.modCatalogURL = ModCatalog.defaultURL }.buttonStyle(EMButtonStyle(kind: .plain))
                        }
                        if m.cfg.modCatalogEnabled {
                            Button("Katalog nicht mehr laden") { m.cfg.modCatalogEnabled = false }.buttonStyle(EMButtonStyle(kind: .plain))
                        }
                    }
                    Hint("Nur für Tests und eigene Spiegel. Abgerufen wird höchstens einmal am Tag (Zwischenspeicher), dazu „Aktualisieren“.", color: Theme.faint)
                }
                .padding(.top, 6)
            }
            .foregroundColor(Theme.dim).font(.system(size: 12))
        }
        .padding(14)
        .background(Theme.card).cornerRadius(10)
        .onAppear { if m.cfg.modCatalogEnabled, store.mods.isEmpty { store.load(source: source) } }
        .onChange(of: m.cfg.modCatalogEnabled) { _, on in if on { store.load(source: source) } else { store.mods = [] } }
        .alert("Mods aus EmergencyX installieren", isPresented: $store.askConsent) {
            Button("Akzeptieren") {
                ModCatalog.giveConsent(); store.consent = true
                if let p = store.pending { store.pending = nil; store.install(p) { m.reloadMods() } }
            }
            Button("Abbrechen", role: .cancel) { store.pending = nil }
        } message: { Text(ModCatalog.consentText) }
        .alert("Mod entfernen?", isPresented: Binding(get: { store.confirmRemove != nil }, set: { if !$0 { store.confirmRemove = nil } })) {
            Button("In den Papierkorb", role: .destructive) {
                if let mod = store.confirmRemove { store.confirmRemove = nil; store.remove(mod) { m.reloadMods() } }
            }
            Button("Abbrechen", role: .cancel) { store.confirmRemove = nil }
        } message: {
            let f = store.confirmRemove.flatMap { ModCatalog.installed(for: $0, CatalogContext())?.folder } ?? "?"
            Text("Der Ordner Mods/\(f) wird in den Papierkorb gelegt. Spielstände und Einstellungen bleiben erhalten.")
        }
    }

    @ViewBuilder private func row(_ mod: CatalogMod) -> some View {
        let st = ModCatalog.status(mod)
        let inst = ModCatalog.installed(for: mod, CatalogContext())
        let busy = store.busyID == mod.id
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .center, spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(mod.name).foregroundColor(Theme.text)
                    Text(subtitle(mod)).font(.caption).foregroundColor(Theme.dim)
                    Text(versionText(st, mod)).font(.caption).foregroundColor(isUpdate(st) ? Theme.amber : Theme.dim)
                    if let f = inst?.folder, Mods.profile(for: f) == nil {
                        Text("Auf dem Mac noch ungetestet").font(.caption).foregroundColor(Theme.faint)
                    }
                }
                Spacer()
                if let p = mod.page, let u = URL(string: p) {
                    Button("Projektseite") { NSWorkspace.shared.open(u) }.buttonStyle(EMButtonStyle(kind: .plain))
                        .help(p)
                }
                if busy {
                    VStack(alignment: .trailing, spacing: 3) {
                        if store.info.phase == .download { ProgressView(value: store.progress).frame(width: 220) }
                        else { ProgressView().controlSize(.small) }
                        Text(store.statusText).font(Theme.mono(11)).foregroundColor(Theme.dim).monospacedDigit()
                    }
                    if store.info.phase != .finish {
                        Button("Abbrechen") { store.cancel() }.buttonStyle(EMButtonStyle(kind: .plain))
                    }
                } else {
                    if case .current = st { Text("Aktuell").font(.caption).foregroundColor(Theme.green) }
                    else {
                        Button(isUpdate(st) ? "Aktualisieren" : "Installieren") { store.install(mod) { m.reloadMods() } }
                            .buttonStyle(EMButtonStyle(kind: isUpdate(st) ? .primary : .secondary))
                            .disabled(store.busyID != nil || m.running)
                    }
                    if inst != nil {
                        Button("Entfernen") { store.confirmRemove = mod }
                            .buttonStyle(EMButtonStyle(kind: .plain))
                            .disabled(store.busyID != nil || m.running)
                    }
                }
            }
            if let e = store.errors[mod.id] { Text(e).font(.caption).foregroundColor(Theme.warn) }
            if let s = store.messages[mod.id] { Text(s).font(.caption).foregroundColor(Theme.green) }
        }
        .padding(.vertical, 4)
        .overlay(alignment: .bottom) { Rectangle().fill(Theme.line.opacity(0.6)).frame(height: 1) }
    }

    private func isUpdate(_ st: ModCatalog.Status) -> Bool { if case .update = st { return true }; return false }

    private func subtitle(_ mod: CatalogMod) -> String {
        var t = "Version \(mod.version)"
        if let a = mod.author { t += " · von \(a)" }
        if let z = mod.fullSize { t += " · " + ByteCountFormatter.string(fromByteCount: z, countStyle: .file) }
        return t + " · via EmergencyX"
    }

    private func versionText(_ st: ModCatalog.Status, _ mod: CatalogMod) -> String {
        switch st {
        case .notInstalled: return "Nicht installiert"
        case .current(let v): return "Installiert \(v)"
        case .update(let f, let t): return "Update \(f) → \(t)"
        case .unknown: return "Installiert (Version unbekannt)"
        }
    }
}

/// Startseite: „Update für <Mod> verfügbar“ aus dem zwischengespeicherten EmergencyX-Katalog (keine eigene Anfrage)
struct CatalogUpdateCard: View {
    @ObservedObject var m: Model
    // Direkt im body berechnet (kleine Datei): .onAppear an einer leeren Group feuert nie, der Hinweis blieb so immer leer.
    var body: some View {
        let updates = m.cfg.modCatalogEnabled ? ModCatalog.cachedUpdates(source: m.cfg.modCatalogURL) : []
        if !updates.isEmpty {
            HStack(spacing: 12) {
                Image(systemName: "arrow.down.circle.fill").foregroundColor(Theme.amber)
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(updates, id: \.name) { u in
                        Text("Update für \(u.name) verfügbar (\(u.from) → \(u.to))").font(.system(size: 13)).foregroundColor(Theme.text)
                    }
                    Text("Quelle: EmergencyX (emergencyx.de)").font(.system(size: 11)).foregroundColor(Theme.faint)
                }
                Spacer()
                Button("Zu den Mods") { m.page = .mods }.buttonStyle(EMButtonStyle(kind: .secondary))
            }
            .padding(.horizontal, 16).padding(.vertical, 10)
            .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Theme.card))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Theme.line))
        }
    }
}
