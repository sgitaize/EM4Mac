// ModCatalog.swift - Mods aus dem Katalog von EmergencyX (Emergency Explorer) installieren, aktualisieren, entfernen.
// docs/EMERGENCYX-INTEGRATION.md. Geladen wird erst nach Zustimmung (Einstellung modCatalogEnabled) und nur mit eingetragener
// Katalog-Adresse (defaultURL = API des Emergency Explorers, freigegeben von EmergencyX; leer = keine Anfrage).
// Katalogformat = projectsCache.json des Explorer: { "Items": [ { id, name, game: "EM4"/"EM5", releases: [ { version, hash,
// artifacts: [ { href, hash (SHA-512 hex), from } ] } ] } ] } (auch eine reine Liste der Items ist erlaubt).
// Nie Data/ anfassen: Die Data-Schicht (Mods.swift, 1_DATA_FILES) greift automatisch.
import Foundation
import CryptoKit

struct CatalogArtifact { var href: String; var hash: String; var from: String?; var size: Int64? = nil }
struct CatalogMod: Identifiable {
    var id: String
    var name: String
    var version: String             // neueste Version
    var artifacts: [CatalogArtifact]
    var author: String? = nil       // Autor/Team, sofern im Katalog
    var page: String? = nil         // Projektseite (http/https), sofern im Katalog
    /// Größe des Vollpakets in Bytes, sofern im Katalog
    var fullSize: Int64? { artifacts.first { $0.from == nil }?.size }
}

struct CatalogError: Error, CustomStringConvertible {
    var description: String
    init(_ s: String) { description = s }
}

/// Wo gespielt und gespeichert wird (Tests: Scratch-Ordner, nie ~/Games/Emergency4)
struct CatalogContext {
    var game: String = Paths.game
    var user: String = Paths.user
    var modsDir: String { game + "/Mods" }
    var cacheFile: String { user + "/modcatalog-cache.json" }
    var installedFile: String { user + "/modcatalog-installed.json" }
    var consentFile: String { user + "/modcatalog-consent.txt" }
}

/// Zuordnung Katalog-Eintrag -> installierter Ordner (modcatalog-installed.json)
struct InstalledRecord: Codable { var folder: String; var version: String }

/// Fortschritt einer Installation: Phase, erledigte und gesamte Bytes (total 0 = unbekannt)
struct CatalogProgress: Equatable {
    enum Phase: String { case download = "Download", verify = "Prüfen", unpack = "Entpacken", finish = "Übernehmen" }
    var phase: Phase = .download
    var done: Int64 = 0
    var total: Int64 = 0
    var fraction: Double { total > 0 ? min(1, Double(done) / Double(total)) : 0 }
}

enum ModCatalog {
    static let consentText = "Mods aus dieser Liste stammen von EmergencyX (emergencyx.de) bzw. von den dort verlinkten Seiten der Mod-Teams. Mit der Installation akzeptierst du die Nutzungsbestimmungen der jeweiligen Mod. EM4Mac ist ein unabhängiges Projekt und kein Angebot von EmergencyX."
    static let sourceText = "Katalog und Downloads stammen von EmergencyX (emergencyx.de). EM4Mac ist ein unabhängiges Projekt und kein Angebot von EmergencyX. Bei Problemen mit EM4Mac bitte nicht an EmergencyX wenden."
    static let loadText = "Die Liste der Mods kommt von EmergencyX. Zum Laden geht eine Anfrage an deren Server (höchstens einmal am Tag, dazu „Aktualisieren“)."
    static let homepage = "https://emergencyx.de"
    /// Katalog-Adresse wie im Emergency Explorer (gitlab.com/emergencyx/Client, ModStoreConnector): GET …/api/projects liefert
    /// nur id/name/game/latestVersion, die Releases mit Download-Links kommen je Projekt aus …/api/projects/<id>.
    /// Nutzung freigegeben (der Entwickler, 16.12.2026: EmergencyX hat zugestimmt, Bedingung klare Kennzeichnung).
    static let defaultURL = "https://europe-west3-emergencyx-prod.cloudfunctions.net/api/projects"
    static let userAgent = "EM4Mac/\(Paths.appVersion) (+https://github.com/sgitaize/EM4Mac)"
    static let maxAge: TimeInterval = 24 * 3600

    // MARK: Einwilligung
    static func hasConsent(_ c: CatalogContext = CatalogContext()) -> Bool { FileManager.default.fileExists(atPath: c.consentFile) }
    static func giveConsent(_ c: CatalogContext = CatalogContext()) {
        try? FileManager.default.createDirectory(atPath: c.user, withIntermediateDirectories: true)
        try? (ISO8601DateFormatter().string(from: Date()) + "\n" + consentText + "\n").write(toFile: c.consentFile, atomically: true, encoding: .utf8)
    }

    // MARK: Katalog lesen
    /// Items aus JSON (Wurzel = Liste oder Objekt mit "Items"/"items"), nur game == "EM4", neueste Version je Eintrag
    static func parse(_ data: Data) throws -> [CatalogMod] {
        let root = try JSONSerialization.jsonObject(with: data)
        var items: [[String: Any]] = []
        if let a = root as? [[String: Any]] { items = a }
        else if let o = root as? [String: Any], let a = (o["Items"] ?? o["items"]) as? [[String: Any]] { items = a }
        else { throw CatalogError("Katalog nicht lesbar (weder Liste noch Items).") }
        var out: [CatalogMod] = []
        for it in items {
            guard (it["game"] as? String)?.uppercased() == "EM4", let name = it["name"] as? String else { continue }
            let id = (it["id"] as? String) ?? (it["id"] as? Int).map(String.init) ?? name
            let rels = (it["releases"] as? [[String: Any]] ?? []).compactMap { r -> (String, [CatalogArtifact])? in
                guard let v = r["version"] as? String else { return nil }
                let arts = (r["artifacts"] as? [[String: Any]] ?? []).compactMap { a -> CatalogArtifact? in
                    guard let h = a["href"] as? String, !h.isEmpty else { return nil }
                    let from = (a["from"] as? String).flatMap { $0.isEmpty ? nil : $0 }
                    let size = (a["size"] as? NSNumber)?.int64Value
                    return CatalogArtifact(href: h, hash: ((a["hash"] as? String) ?? "").lowercased(), from: from, size: size.flatMap { $0 > 0 ? $0 : nil })
                }
                return (v, arts)
            }
            guard let best = rels.max(by: { compare($0.0, $1.0) < 0 }) else { continue }
            func str(_ keys: [String]) -> String? {
                for k in keys {
                    if let v = it[k] as? String, !v.trimmingCharacters(in: .whitespaces).isEmpty { return v.trimmingCharacters(in: .whitespaces) }
                    if let a = it[k] as? [String], !a.isEmpty { return a.joined(separator: ", ") }
                }
                return nil
            }
            let page = str(["url", "website", "homepage", "page", "projectUrl"]).flatMap { u -> String? in
                guard let s = URL(string: u)?.scheme?.lowercased(), ["http", "https"].contains(s) else { return nil }; return u }
            out.append(CatalogMod(id: id, name: name, version: best.0, artifacts: best.1,
                                  author: str(["author", "authors", "team", "creator"]), page: page))
        }
        return out.sorted { $0.name.lowercased() < $1.name.lowercased() }
    }

    static func request(_ url: URL) -> URLRequest {
        var r = URLRequest(url: url, timeoutInterval: 30)
        r.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        return r
    }

    /// Katalog laden: Quelle = http(s)-URL (Zwischenspeicher, höchstens 1x/Tag neu; force umgeht) oder lokale Datei (immer frisch).
    static func load(source: String, force: Bool = false, ctx: CatalogContext = CatalogContext()) async throws -> [CatalogMod] {
        let src = source.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !src.isEmpty else { throw CatalogError("Keine Katalog-Quelle eingestellt (modCatalogURL).") }
        if !(src.hasPrefix("http://") || src.hasPrefix("https://")) {
            let path = src.hasPrefix("file://") ? (URL(string: src)?.path ?? src) : src
            guard let d = FileManager.default.contents(atPath: path) else { throw CatalogError("Katalog-Datei nicht lesbar: \(path)") }
            return try parse(d)
        }
        guard let url = URL(string: src) else { throw CatalogError("Katalog-URL ungültig.") }
        // Zwischenspeicher: { source, fetched, body }
        if let d = FileManager.default.contents(atPath: ctx.cacheFile),
           let o = try? JSONSerialization.jsonObject(with: d) as? [String: Any],
           (o["source"] as? String) == src, let t = o["fetched"] as? Double, let body = o["body"] as? String,
           let bd = body.data(using: .utf8) {
            if !force, Date().timeIntervalSince1970 - t < maxAge, let r = try? parse(bd) { return r }
        }
        var (data, resp) = try await URLSession.shared.data(for: request(url))
        if let h = resp as? HTTPURLResponse, h.statusCode != 200 {
            if let cached = cachedBody(ctx, src), let r = try? parse(cached) { return r }
            throw CatalogError("Katalog: HTTP \(h.statusCode)")
        }
        do { data = try await expandProjectList(data, listURL: url) }
        catch { if let cached = cachedBody(ctx, src), let r = try? parse(cached) { return r }; throw error }
        let r = try parse(data)
        if let body = String(data: data, encoding: .utf8),
           let out = try? JSONSerialization.data(withJSONObject: ["source": src, "fetched": Date().timeIntervalSince1970, "body": body]) {
            try? FileManager.default.createDirectory(atPath: ctx.user, withIntermediateDirectories: true)
            try? out.write(to: URL(fileURLWithPath: ctx.cacheFile))
        }
        return r
    }
    /// EmergencyX-API: Die Projektliste enthält keine Releases (nur id, name, game, enabled, latestVersion). Für jedes aktive
    /// EM4-Projekt ohne "releases" die Einzelansicht <liste>/<id> holen (4 Anfragen bei 4 EM4-Mods) und alles als {"Items": […]}
    /// zurückgeben – dasselbe Format wie projectsCache.json des Explorers, damit parse() und der Zwischenspeicher gleich bleiben.
    /// Listen, die schon Releases enthalten (Fake-Server, Datei), bleiben unverändert.
    static func expandProjectList(_ data: Data, listURL: URL) async throws -> Data {
        guard let list = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]],
              list.contains(where: { $0["releases"] == nil && $0["id"] != nil }) else { return data }
        var items: [[String: Any]] = []
        for it in list {
            guard (it["game"] as? String)?.uppercased() == "EM4", (it["enabled"] as? Bool) ?? true else { continue }
            if it["releases"] != nil { items.append(it); continue }
            guard let id = it["id"] as? String, id.range(of: "^[A-Za-z0-9_-]+$", options: .regularExpression) != nil else { continue }
            let (d, resp) = try await URLSession.shared.data(for: request(listURL.appendingPathComponent(id)))
            guard (resp as? HTTPURLResponse)?.statusCode ?? 200 == 200,
                  var p = try JSONSerialization.jsonObject(with: d) as? [String: Any] else {
                throw CatalogError("Katalog: Projekt \(it["name"] as? String ?? id) nicht lesbar.")
            }
            if p["game"] == nil { p["game"] = it["game"] }
            if p["name"] == nil { p["name"] = it["name"] }
            items.append(p)
        }
        return try JSONSerialization.data(withJSONObject: ["Items": items])
    }

    /// Katalog nur aus dem Zwischenspeicher (keine Anfrage), z. B. für den Update-Hinweis auf der Startseite
    static func cached(source: String, ctx: CatalogContext = CatalogContext()) -> [CatalogMod]? {
        let src = source.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !src.isEmpty, let d = cachedBody(ctx, src) else { return nil }
        return try? parse(d)
    }
    /// Mods mit Update laut Zwischenspeicher: (Name, installiert, neu)
    static func cachedUpdates(source: String, ctx: CatalogContext = CatalogContext()) -> [(name: String, from: String, to: String)] {
        (cached(source: source, ctx: ctx) ?? []).compactMap { m in
            if case .update(let f, let t) = status(m, ctx) { return (m.name, f, t) }
            return nil
        }
    }
    private static func cachedBody(_ c: CatalogContext, _ src: String) -> Data? {
        guard let d = FileManager.default.contents(atPath: c.cacheFile),
              let o = try? JSONSerialization.jsonObject(with: d) as? [String: Any], (o["source"] as? String) == src,
              let b = o["body"] as? String else { return nil }
        return b.data(using: .utf8)
    }

    // MARK: Versionen
    static func parts(_ v: String) -> [Int] {
        v.trimmingCharacters(in: CharacterSet(charactersIn: "vV ")).split(whereSeparator: { !$0.isNumber }).compactMap { Int($0) }
    }
    /// <0: a älter als b; 0 gleich ("2.1" == "2.1.0"); >0 neuer
    static func compare(_ a: String, _ b: String) -> Int {
        let x = parts(a), y = parts(b)
        for i in 0..<max(x.count, y.count) {
            let p = i < x.count ? x[i] : 0, q = i < y.count ? y[i] : 0
            if p != q { return p < q ? -1 : 1 }
        }
        return 0
    }

    // MARK: Installiert
    static func loadInstalled(_ c: CatalogContext) -> [String: InstalledRecord] {
        guard let d = FileManager.default.contents(atPath: c.installedFile),
              let r = try? JSONDecoder().decode([String: InstalledRecord].self, from: d) else { return [:] }
        return r
    }
    static func saveInstalled(_ r: [String: InstalledRecord], _ c: CatalogContext) {
        try? FileManager.default.createDirectory(atPath: c.user, withIntermediateDirectories: true)
        let e = JSONEncoder(); e.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let d = try? e.encode(r) { try? d.write(to: URL(fileURLWithPath: c.installedFile)) }
    }

    /// Ordner, die über den Katalog installiert wurden (Kennzeichen „über EmergencyX“ in der Mod-Liste)
    static func catalogFolders(_ c: CatalogContext = CatalogContext()) -> Set<String> {
        Set(loadInstalled(c).values.map { $0.folder.lowercased() }.filter { !$0.isEmpty })
    }
    static func isCatalogFolder(_ folder: String, _ set: Set<String>) -> Bool { set.contains(folder.lowercased()) }

    /// Mod entfernen: Ordner in den Papierkorb (nie endgültig löschen), Eintrag aus modcatalog-installed.json
    static func remove(_ mod: CatalogMod, ctx c: CatalogContext = CatalogContext()) throws -> String {
        guard let i = installed(for: mod, c) else { throw CatalogError("\(mod.name) ist nicht installiert.") }
        let folder = try safeName(i.folder)
        let path = c.modsDir + "/" + folder
        var out: NSURL?
        do { try FileManager.default.trashItem(at: URL(fileURLWithPath: path), resultingItemURL: &out) }
        catch { throw CatalogError("Konnte Mods/\(folder) nicht in den Papierkorb legen: \(error.localizedDescription)") }
        var rec = loadInstalled(c)
        for (k, v) in rec where v.folder.caseInsensitiveCompare(folder) == .orderedSame { rec[k] = nil }
        saveInstalled(rec, c)
        return "Mods/\(folder) liegt im Papierkorb."
    }

    /// Text und Name aus e4mod.info eines Ordners unter Mods/
    static func infoText(_ folder: String, _ c: CatalogContext) -> String? { TextIO.readFile(c.modsDir + "/" + folder + "/e4mod.info") }
    static func attr(_ t: String, _ n: String) -> String? {
        guard let re = try? NSRegularExpression(pattern: "\\b" + n + "\\s*=\\s*\"([^\"]*)\""),
              let m = re.firstMatch(in: t, range: NSRange(location: 0, length: (t as NSString).length)) else { return nil }
        let s = (t as NSString).substring(with: m.range(at: 1)).trimmingCharacters(in: .whitespaces)
        return s.isEmpty ? nil : s
    }
    /// Version aus e4mod.info: Kommentar „Version x.y(.z)“ (genauer), sonst major.minor
    static func infoVersion(_ t: String) -> String? {
        if let re = try? NSRegularExpression(pattern: "Version\\s*v?(\\d+(?:\\.\\d+)*)", options: .caseInsensitive),
           let m = re.firstMatch(in: t, range: NSRange(location: 0, length: (t as NSString).length)) {
            return (t as NSString).substring(with: m.range(at: 1))
        }
        // sonst Versionsnummer am Ende des Namens („Bieberfelde Modifikation 1.2“), zuletzt major.minor
        if let n = attr(t, "name"), let re = try? NSRegularExpression(pattern: "\\s(\\d+(?:\\.\\d+)+)\\s*$"),
           let m = re.firstMatch(in: n, range: NSRange(location: 0, length: (n as NSString).length)) {
            return (n as NSString).substring(with: m.range(at: 1))
        }
        guard let a = attr(t, "major") else { return nil }
        return a + (attr(t, "minor").map { "." + $0 } ?? "")
    }

    /// Installierter Ordner und Version zu einem Katalogeintrag: gemerkter Ordner, sonst Name aus e4mod.info == Katalogname
    static func installed(for mod: CatalogMod, _ c: CatalogContext) -> (folder: String, version: String?)? {
        let fm = FileManager.default
        func has(_ f: String) -> Bool { fm.fileExists(atPath: c.modsDir + "/" + f + "/e4mod.info") }
        func norm(_ s: String) -> String { s.lowercased().filter { $0.isLetter || $0.isNumber } }
        if let rec = loadInstalled(c)[mod.id], has(rec.folder) {
            return (rec.folder, infoText(rec.folder, c).flatMap(infoVersion).map { compare($0, rec.version) > 0 ? $0 : rec.version } ?? rec.version)
        }
        for f in ((try? fm.contentsOfDirectory(atPath: c.modsDir)) ?? []).sorted() where has(f) && !f.hasSuffix(".em4mac-alt") {
            guard let t = infoText(f, c) else { continue }
            if let n = attr(t, "name"), norm(n) == norm(mod.name) { return (f, infoVersion(t)) }
        }
        // toleranter: Kern des Namens ohne „Multiplayer/Modifikation/Mod“ und Versionsnummern
        // (Katalog „Bieberfelde Multiplayer Modifikation“ ↔ e4mod.info „Bieberfelde Modifikation 1.2“)
        let key = nameKey(mod.name)
        guard !key.isEmpty else { return nil }
        for f in ((try? fm.contentsOfDirectory(atPath: c.modsDir)) ?? []).sorted() where has(f) && !f.hasSuffix(".em4mac-alt") {
            guard let t = infoText(f, c), let n = attr(t, "name"), nameKey(n) == key else { continue }
            return (f, infoVersion(t))
        }
        return nil
    }

    static func nameKey(_ s: String) -> String {
        let drop: Set<String> = ["modifikation", "modification", "mod", "multiplayer", "mp", "edition", "version"]
        return s.lowercased().split(whereSeparator: { !$0.isLetter && !$0.isNumber && $0 != "." })
            .map(String.init)
            .filter { w in !drop.contains(w) && !w.allSatisfy({ $0.isNumber || $0 == "." }) && !(w.hasPrefix("v") && w.dropFirst().allSatisfy({ $0.isNumber || $0 == "." }) && w.count > 1) }
            .joined(separator: " ")
    }

    enum Status: Equatable { case notInstalled, current(String), update(from: String, to: String), unknown }
    static func status(_ mod: CatalogMod, _ c: CatalogContext = CatalogContext()) -> Status {
        guard let i = installed(for: mod, c) else { return .notInstalled }
        guard let v = i.version else { return .unknown }
        return compare(v, mod.version) < 0 ? .update(from: v, to: mod.version) : .current(v)
    }

    // MARK: Installation
    /// Mod laden, prüfen, entpacken und nach <Spiel>/Mods/<Ordner> übernehmen. Gibt (Ordner, Meldung) zurück.
    static func install(_ mod: CatalogMod, ctx c: CatalogContext = CatalogContext(), progress: @escaping (CatalogProgress) -> Void = { _ in }) async throws -> (folder: String, message: String) {
        guard hasConsent(c) else { throw CatalogError("Hinweis zu den Nutzungsbestimmungen noch nicht bestätigt.") }
        let fm = FileManager.default
        let inst = installed(for: mod, c)
        // Patch nur, wenn die installierte Version genau `from` ist; sonst Vollpaket
        let patches = mod.artifacts.filter { a in a.from != nil && inst?.version.map { compare($0, a.from!) == 0 } == true }
        let fulls = mod.artifacts.filter { $0.from == nil }
        let candidates = patches + fulls
        guard !candidates.isEmpty else { throw CatalogError("Kein passendes Paket im Katalog (Vollpaket fehlt).") }

        let work = NSTemporaryDirectory() + "em4mac-modcatalog-" + UUID().uuidString
        try fm.createDirectory(atPath: work, withIntermediateDirectories: true)
        fm.createFile(atPath: work + "/owner.pid", contents: Data("\(getpid())".utf8))   // cleanupStaleWork lässt laufende in Ruhe
        defer { try? fm.removeItem(atPath: work) }
        let zip = work + "/pkg.zip"
        var used: CatalogArtifact?
        var lastErr = "Keine erreichbare Adresse."
        for a in candidates {
            guard let url = URL(string: a.href), ["http", "https"].contains(url.scheme?.lowercased() ?? "") else { lastErr = "Adresse ungültig: \(a.href)"; continue }
            do {
                let got = try await download(url, to: zip, progress: progress)
                guard !a.hash.isEmpty else { throw CatalogError("Katalog nennt keine Prüfsumme (SHA-512), Installation abgebrochen.") }
                guard got == a.hash else { throw CatalogError("Prüfsumme (SHA-512) stimmt nicht, Paket verworfen.") }
                used = a; break
            } catch let e as CatalogError where e.description.hasPrefix("Prüfsumme") || e.description.hasPrefix("Katalog nennt") {
                throw e   // keine Ausweichadresse bei falscher Prüfsumme
            } catch where error is CancellationError || Task.isCancelled || (error as? URLError)?.code == .cancelled {
                throw CatalogError(cancelledText)   // Teildownload räumt defer weg
            } catch { lastErr = "\(url.host ?? "?"): \(error.localizedDescription)"; try? fm.removeItem(atPath: zip) }
        }
        guard let art = used else { throw CatalogError("Download fehlgeschlagen (\(lastErr)).") }

        if Task.isCancelled { throw CatalogError(cancelledText) }
        progress(CatalogProgress(phase: .verify))
        // Inhalt vor dem Entpacken prüfen: keine absoluten Pfade, kein „..“, keine Verknüpfungen; Platz reicht
        let total = try checkZip(zip)
        try checkSpace(total, at: work)
        try checkSpace(total, at: c.modsDir)
        let ex = work + "/x"
        try fm.createDirectory(atPath: ex, withIntermediateDirectories: true)
        progress(CatalogProgress(phase: .unpack))
        try run("/usr/bin/ditto", ["-x", "-k", zip, ex])
        try fixLegacyNames(zip: zip, extractedTo: ex)
        try verifyExtracted(zip: zip, root: ex)
        try checkTree(ex)
        if Task.isCancelled { throw CatalogError(cancelledText) }   // ab hier nicht mehr abbrechen (Ordnertausch)
        progress(CatalogProgress(phase: .finish))

        let isPatch = art.from != nil
        var srcDir: String, folder: String
        do { (srcDir, folder) = try findMod(in: ex, fallbackName: mod.name) }
        catch where isPatch && inst != nil {   // Patch ohne e4mod.info: Inhalt direkt über den installierten Ordner legen
            srcDir = ex; folder = inst!.folder
        }
        let target = c.modsDir + "/" + folder
        try fm.createDirectory(atPath: c.modsDir, withIntermediateDirectories: true)

        let alt = target + ".em4mac-alt"
        let existed = fm.fileExists(atPath: target)
        if existed {
            try? fm.removeItem(atPath: alt)
            try fm.moveItem(atPath: target, toPath: alt)
        }
        do {
            if isPatch && existed {
                // Patch: alter Stand als Grundlage, Dateien des Patches darüber
                try run("/usr/bin/ditto", [alt, target])
                try run("/usr/bin/ditto", [srcDir, target])
            } else {
                try fm.moveItem(atPath: srcDir, toPath: target)
            }
            guard fm.fileExists(atPath: target + "/e4mod.info") else { throw CatalogError("Nach der Installation fehlt e4mod.info.") }
        } catch {
            try? fm.removeItem(atPath: target)
            if existed { try? fm.moveItem(atPath: alt, toPath: target) }
            throw error
        }
        if existed { try? fm.removeItem(atPath: alt) }
        folder = (target as NSString).lastPathComponent
        var rec = loadInstalled(c); rec[mod.id] = InstalledRecord(folder: folder, version: mod.version); saveInstalled(rec, c)
        return (folder, (existed ? "Aktualisiert auf " : "Installiert: ") + mod.version + (isPatch ? " (Patch von \(art.from!))" : "") + " -> Mods/" + folder)
    }

    /// Mod-Ordner im entpackten Baum: genau ein oberster Ordner mit e4mod.info, sonst Wurzel selbst (Ordnername = Katalogname)
    static func findMod(in dir: String, fallbackName: String) throws -> (dir: String, folder: String) {
        let fm = FileManager.default
        let top = ((try? fm.contentsOfDirectory(atPath: dir)) ?? []).filter { $0 != "__MACOSX" && !$0.hasPrefix(".") }
        let withInfo = top.filter { fm.fileExists(atPath: dir + "/" + $0 + "/e4mod.info") }
        if withInfo.count == 1 { return (dir + "/" + withInfo[0], try safeName(withInfo[0])) }
        if withInfo.count > 1 { throw CatalogError("Paket enthält mehrere Mod-Ordner.") }
        if fm.fileExists(atPath: dir + "/e4mod.info") {
            let n = fallbackName.filter { $0.isLetter || $0.isNumber || $0 == "_" || $0 == "-" }
            return (dir, try safeName(n.isEmpty ? "Mod" : n))
        }
        throw CatalogError("Paket enthält keine e4mod.info im obersten Mod-Ordner, keine Mod.")
    }
    static func safeName(_ n: String) throws -> String {
        if n.isEmpty || n.contains("/") || n.contains("..") || n.hasPrefix(".") { throw CatalogError("Ungültiger Ordnername im Paket: \(n)") }
        return n
    }
    static let cancelledText = "Abgebrochen, nichts geändert."

    /// Nach dem Entpacken: keine Verknüpfungen im Baum (Mods brauchen keine; zweite Prüfung nach checkZip)
    static func checkTree(_ dir: String) throws {
        let fm = FileManager.default
        guard let en = fm.enumerator(atPath: dir) else { return }
        for case let rel as String in en {
            if (try? fm.destinationOfSymbolicLink(atPath: dir + "/" + rel)) != nil {
                throw CatalogError("Paket enthält eine Verknüpfung (\(rel)), Installation abgebrochen.")
            }
        }
    }

    /// Freier Platz am Ort `path` reicht für `bytes` (+ 10 % und 200 MB Reserve)?
    static func checkSpace(_ bytes: Int64, at path: String) throws {
        var p = path
        while !FileManager.default.fileExists(atPath: p), p != "/" { p = (p as NSString).deletingLastPathComponent }
        guard let v = try? URL(fileURLWithPath: p).resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey, .volumeAvailableCapacityKey]) else { return }
        let free = v.volumeAvailableCapacityForImportantUsage ?? v.volumeAvailableCapacity.map(Int64.init) ?? Int64.max
        let need = bytes + bytes / 10 + 200 << 20
        if free < need {
            let f = ByteCountFormatter.string(fromByteCount: need, countStyle: .file), g = ByteCountFormatter.string(fromByteCount: free, countStyle: .file)
            throw CatalogError("Zu wenig Speicherplatz: gebraucht etwa \(f), frei \(g).")
        }
    }

    struct ZipEntry { var name: String; var size: Int64; var isLink: Bool; var raw: [UInt8] = []; var utf8Flag = false }

    static let cp437 = String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(CFStringEncoding(CFStringEncodings.dosLatinUS.rawValue)))
    /// Namen ohne UTF-8-Kennzeichen, die kein gültiges UTF-8 sind: so meint es ein Windows-Packer (OEM-Zeichensatz CP437/850,
    /// ß = 0xE1, ä = 0x84) – und so legt ditto sie an (liest sie als MacRoman: ß -> „·“). nil = Name unverändert.
    static func legacyName(_ e: ZipEntry) -> (ditto: String, right: String)? {
        guard !e.utf8Flag, e.raw.contains(where: { $0 >= 0x80 }), String(bytes: e.raw, encoding: .utf8) == nil,
              let d = String(bytes: e.raw, encoding: .macOSRoman), let r = String(bytes: e.raw, encoding: cp437), d != r else { return nil }
        return (d, r)
    }

    /// Nach `ditto -x -k`: falsch dekodierte Namen (s. legacyName) richtig stellen, tiefste zuerst. Ohne das findet das Spiel
    /// z. B. Bieberfeldes „straßenlaterne01a.v3o“ nicht (heißt sonst „stra·enlaterne01a.v3o“ – Laternen fehlen). Gibt die Anzahl zurück.
    @discardableResult
    static func fixLegacyNames(zip: String, extractedTo root: String) throws -> Int {
        let fm = FileManager.default
        var moves: [String: String] = [:]   // falscher Pfad (relativ) -> richtiger letzter Bestandteil
        for e in try zipEntries(zip) {
            guard let (d, r) = legacyName(e) else { continue }
            let dc = d.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
            let rc = r.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
            guard dc.count == rc.count else { continue }
            for i in dc.indices where dc[i] != rc[i] { moves[dc[0...i].joined(separator: "/")] = rc[i] }
        }
        var n = 0
        for (wrong, name) in moves.sorted(by: { $0.key.split(separator: "/").count > $1.key.split(separator: "/").count }) {
            let src = root + "/" + wrong, dst = (src as NSString).deletingLastPathComponent + "/" + name
            guard fm.fileExists(atPath: src), !fm.fileExists(atPath: dst) else { continue }
            try fm.moveItem(atPath: src, toPath: dst); n += 1
        }
        return n
    }
    /// Zentralverzeichnis einer Zip-Datei lesen (auch Zip64), ohne zu entpacken
    static func zipEntries(_ path: String) throws -> [ZipEntry] {
        guard let fh = FileHandle(forReadingAtPath: path) else {
            let why = FileManager.default.fileExists(atPath: path) ? String(cString: strerror(errno)) : "Datei fehlt"
            throw CatalogError("Paket nicht lesbar (\(why)). Bitte noch einmal versuchen.")
        }
        defer { try? fh.close() }
        let len = Int64(try fh.seekToEnd())
        func read(_ off: Int64, _ n: Int) throws -> [UInt8] {
            try fh.seek(toOffset: UInt64(off)); return [UInt8](try fh.read(upToCount: n) ?? Data())
        }
        func u16(_ b: [UInt8], _ o: Int) -> Int { Int(b[o]) | Int(b[o + 1]) << 8 }
        func u32(_ b: [UInt8], _ o: Int) -> Int64 { Int64(u16(b, o)) | Int64(u16(b, o + 2)) << 16 }
        func u64(_ b: [UInt8], _ o: Int) -> Int64 { u32(b, o) | u32(b, o + 4) << 32 }
        let bad = CatalogError("Paket ist keine gültige Zip-Datei.")
        let tailLen = Int(min(len, 65557)), tailOff = len - Int64(tailLen)
        let tail = try read(tailOff, tailLen)
        guard tail.count >= 22, let e = stride(from: tail.count - 22, through: 0, by: -1).first(where: {
            tail[$0] == 0x50 && tail[$0 + 1] == 0x4b && tail[$0 + 2] == 5 && tail[$0 + 3] == 6 }) else { throw bad }
        var count = Int64(u16(tail, e + 10)), cdSize = u32(tail, e + 12), cdOff = u32(tail, e + 16)
        if (count == 0xFFFF || cdSize == 0xFFFFFFFF || cdOff == 0xFFFFFFFF), e >= 20,
           tail[e - 20] == 0x50, tail[e - 19] == 0x4b, tail[e - 18] == 6, tail[e - 17] == 7 {
            let z = try read(u64(tail, e - 12), 56)
            guard z.count == 56, z[0] == 0x50, z[1] == 0x4b, z[2] == 6, z[3] == 6 else { throw bad }
            count = u64(z, 32); cdSize = u64(z, 40); cdOff = u64(z, 48)
        }
        guard cdOff >= 0, cdSize >= 0, cdOff + cdSize <= len, cdSize < 1 << 30 else { throw bad }
        let cd = try read(cdOff, Int(cdSize))
        var out: [ZipEntry] = [], p = 0
        while out.count < count {
            guard p + 46 <= cd.count, cd[p] == 0x50, cd[p + 1] == 0x4b, cd[p + 2] == 1, cd[p + 3] == 2 else { throw bad }
            let made = cd[p + 5], flags = u16(cd, p + 8)
            var usize = u32(cd, p + 24)
            let nl = u16(cd, p + 28), xl = u16(cd, p + 30), cl = u16(cd, p + 32)
            let ext = u32(cd, p + 38)
            guard p + 46 + nl + xl + cl <= cd.count else { throw bad }
            let nb = Array(cd[(p + 46)..<(p + 46 + nl)])
            let name = (flags & 0x800 != 0 ? String(bytes: nb, encoding: .utf8) : nil)
                ?? String(bytes: nb, encoding: .utf8) ?? String(bytes: nb, encoding: .isoLatin1) ?? ""
            if usize == 0xFFFFFFFF {   // Zip64-Extrafeld: erstes Feld = unkomprimierte Größe
                var q = p + 46 + nl
                while q + 4 <= p + 46 + nl + xl {
                    let id = u16(cd, q), sz = u16(cd, q + 2)
                    if id == 1, sz >= 8, q + 12 <= cd.count { usize = u64(cd, q + 4); break }
                    q += 4 + sz
                }
            }
            // Unix-Rechte im oberen Wort (made by 3 = Unix, 19 = macOS): Typ 0o120000 = Verknüpfung
            let isLink = (made == 3 || made == 19) && ((ext >> 16) & 0o170000) == 0o120000
            out.append(ZipEntry(name: name, size: usize, isLink: isLink, raw: nb, utf8Flag: flags & 0x800 != 0))
            p += 46 + nl + xl + cl
        }
        return out
    }

    /// Zip-Inhalt prüfen; gibt die entpackte Gesamtgröße zurück
    static func checkZip(_ path: String) throws -> Int64 {
        var total: Int64 = 0
        for e in try zipEntries(path) {
            let n = e.name.replacingOccurrences(of: "\\", with: "/")
            if n.hasPrefix("/") || n.hasPrefix("~") || (n.count >= 2 && n.dropFirst().first == ":") {
                throw CatalogError("Paket enthält einen absoluten Pfad (\(e.name)), Installation abgebrochen.")
            }
            if n.split(separator: "/").contains("..") { throw CatalogError("Paket enthält einen Pfad mit „..“ (\(e.name)), Installation abgebrochen.") }
            if e.isLink { throw CatalogError("Paket enthält eine Verknüpfung (\(e.name)), Installation abgebrochen.") }
            total += max(0, e.size)
        }
        return total
    }
    static func run(_ exe: String, _ args: [String]) throws {
        let p = Process(); p.executableURL = URL(fileURLWithPath: exe); p.arguments = args
        let err = Pipe(); p.standardError = err; p.standardOutput = FileHandle.nullDevice
        try p.run(); p.waitUntilExit()
        if p.terminationStatus != 0 {
            let s = String(data: err.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
            throw CatalogError("\((exe as NSString).lastPathComponent) fehlgeschlagen: \(s.trimmingCharacters(in: .whitespacesAndNewlines))")
        }
    }

    /// Reste abgebrochener Installationen (Launcher hart beendet) entfernen: nur Ordner, deren Prozess (owner.pid)
    /// nicht mehr läuft und die seit 10 Minuten unverändert sind.
    static func cleanupStaleWork() {
        let tmp = NSTemporaryDirectory(), fm = FileManager.default
        for n in (try? fm.contentsOfDirectory(atPath: tmp)) ?? [] where n.hasPrefix("em4mac-modcatalog-") {
            let d = tmp + n
            if let s = fm.contents(atPath: d + "/owner.pid").flatMap({ String(data: $0, encoding: .utf8) }), let pid = Int32(s),
               kill(pid, 0) == 0 || errno == EPERM { continue }
            let newest = ((try? fm.contentsOfDirectory(atPath: d)) ?? []).compactMap {
                (try? fm.attributesOfItem(atPath: d + "/" + $0))?[.modificationDate] as? Date } .max()
            if let t = newest, Date().timeIntervalSince(t) < 600 { continue }
            try? fm.removeItem(atPath: d)
        }
    }

    /// Datei laden, dabei SHA-512 (hex) bilden

    static func download(_ url: URL, to path: String, progress: @escaping (CatalogProgress) -> Void) async throws -> String {
        let (bytes, resp) = try await URLSession.shared.bytes(for: request(url))
        if let h = resp as? HTTPURLResponse, h.statusCode != 200 { throw CatalogError("HTTP \(h.statusCode)") }
        let total = resp.expectedContentLength
        FileManager.default.createFile(atPath: path, contents: nil)
        let fh = try FileHandle(forWritingTo: URL(fileURLWithPath: path))
        defer { try? fh.close() }
        var hasher = SHA512(); var buf = Data(); var done: Int64 = 0
        buf.reserveCapacity(1 << 17)
        for try await b in bytes {
            buf.append(b)
            if buf.count >= 1 << 17 {
                try Task.checkCancellation()
                hasher.update(data: buf); try fh.write(contentsOf: buf); done += Int64(buf.count); buf.removeAll(keepingCapacity: true)
                progress(CatalogProgress(phase: .download, done: done, total: max(total, 0)))
            }
        }
        if !buf.isEmpty { hasher.update(data: buf); try fh.write(contentsOf: buf); done += Int64(buf.count) }
        progress(CatalogProgress(phase: .download, done: done, total: max(total, done)))
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    // MARK: CLI-Testhilfe
    /// launcher --modcatalog-test <katalog> <spielordner> [--yes] [list | install <Name|id> | remove <Name|id> | cancel <Name|id> <Sek.> ...]
    /// launcher --modcatalog-test zipcheck <datei.zip>   (nur Zip-Prüfung, kein Netz)
    /// Katalog: Datei, http://127.0.0.1/localhost-URL oder die offizielle Adresse (defaultURL); andere Hosts werden abgelehnt.
    /// Benutzerordner (Zwischenspeicher, Zuordnung): EM4_USER aus der Umgebung.
    static func cli(_ args: [String]) -> Never {
        let out = { (s: String) in FileHandle.standardOutput.write(Data((s + "\n").utf8)) }
        guard let i = args.firstIndex(of: "--modcatalog-test"), i + 2 < args.count else {
            out("launcher --modcatalog-test <katalog> <spielordner> [--yes] [list | install|remove <Name> | cancel <Name> <Sek.> ...]"); exit(2)
        }
        if args[i + 1] == "zipcheck" {
            do { out("OK: \(try zipEntries(args[i + 2]).count) Einträge, entpackt \(try checkZip(args[i + 2])) Bytes"); exit(0) }
            catch { out("FEHLER: \(error)"); exit(4) }
        }
        let src = args[i + 1], game = args[i + 2]
        var rest = Array(args.dropFirst(i + 3)); let yes = rest.contains("--yes"); rest.removeAll { $0 == "--yes" }
        if src.hasPrefix("http"), let h = URL(string: src)?.host, !["127.0.0.1", "localhost"].contains(h), src != defaultURL { out("FEHLER: Test nur gegen 127.0.0.1/localhost oder die offizielle Adresse."); exit(2) }
        let ctx = CatalogContext(game: game, user: Paths.user)
        let sem = DispatchSemaphore(value: 0); var code: Int32 = 0
        Task.detached {
            do {
                let cat = try await load(source: src, force: true, ctx: ctx)
                if yes { giveConsent(ctx) }
                func show() {
                    for m in cat {
                        let st: String
                        switch status(m, ctx) {
                        case .notInstalled: st = "nicht installiert"
                        case .current(let v): st = "aktuell (\(v))"
                        case .update(let f, let t): st = "UPDATE \(f) -> \(t)"
                        case .unknown: st = "installiert, Version unbekannt"
                        }
                        var extra = ""
                        if let a = m.author { extra += " · von \(a)" }
                        if let p = m.page { extra += " · \(p)" }
                        if let z = m.fullSize { extra += " · \(z) Bytes" }
                        out("\(m.name) [\(m.id)] neueste \(m.version)\(extra): \(st)")
                    }
                }
                if rest.isEmpty || rest[0] == "list" { show() }
                var k = 0
                while k < rest.count {
                    if rest[k] == "install", k + 1 < rest.count {
                        let n = rest[k + 1]; k += 2
                        guard let m = cat.first(where: { $0.id == n || $0.name.lowercased() == n.lowercased() }) else { out("FEHLER: \(n) nicht im Katalog"); code = 3; continue }
                        do { out("OK: " + (try await install(m, ctx: ctx)).message) }
                        catch { out("FEHLER: \(error)"); code = 4 }
                    } else if rest[k] == "remove", k + 1 < rest.count {
                        let n = rest[k + 1]; k += 2
                        guard let m = cat.first(where: { $0.id == n || $0.name.lowercased() == n.lowercased() }) else { out("FEHLER: \(n) nicht im Katalog"); code = 3; continue }
                        do { out("OK: " + (try remove(m, ctx: ctx))) } catch { out("FEHLER: \(error)"); code = 4 }
                    } else if rest[k] == "cancel", k + 2 < rest.count {
                        // Installation starten und nach <Sek.> abbrechen (Test für „Abbrechen“)
                        let n = rest[k + 1], secs = Double(rest[k + 2]) ?? 1; k += 3
                        guard let m = cat.first(where: { $0.id == n || $0.name.lowercased() == n.lowercased() }) else { out("FEHLER: \(n) nicht im Katalog"); code = 3; continue }
                        var last = 0.0
                        let t = Task { try await install(m, ctx: ctx, progress: { if $0.phase == .download { last = $0.fraction } }) }
                        try? await Task.sleep(nanoseconds: UInt64(secs * 1e9))
                        t.cancel()
                        switch await t.result {
                        case .success(let r): out("FERTIG vor Abbruch: " + r.message)
                        case .failure(let e): out("ABBRUCH bei \(Int(last * 100)) %: \(e)")
                        }
                    } else { k += 1 }
                }
                if rest.contains(where: { ["install", "remove", "cancel"].contains($0) }) { show() }
            } catch { out("FEHLER: \(error)"); code = 1 }
            sem.signal()
        }
        sem.wait(); exit(code)
    }
}
