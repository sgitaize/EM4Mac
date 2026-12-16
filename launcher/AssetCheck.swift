// AssetCheck.swift - Schutz gegen fehlende Spiel-Assets (der Entwickler 16.12.2026: „darf auf keinen Fall passieren“).
// Anlass: Windows-Zips speichern Namen im OEM-Zeichensatz (ß = 0xE1); ditto las sie als MacRoman („straßenlaterne“ ->
// „stra·enlaterne“), das Spiel fand 316 Modelle nicht (Laternen, Garagen, …). Drei Sicherungen:
//   1. ModCatalog.verifyExtracted: nach jedem Entpacken muss jede Zip-Datei unter ihrem richtigen Namen da sein, sonst Abbruch.
//   2. mangledNames: installierte Mods auf typische Reste falscher Dekodierung prüfen (Warnung auf der Mods-Seite).
//   3. installMissing: nach jedem Spiel das Spiel-Log auf „Model not found“ mit ß/Umlaut-Pfaden prüfen (sauberes Bieberfelde: 0) –
//      Warnung auf der Startseite; alle fehlenden Modelle stehen im Fehlerbericht.
import Foundation

enum AssetCheck {
    /// Zeichen, die bei MacRoman-Lesart von CP437-Namen entstehen und in echten Mod-Namen nicht vorkommen
    /// (ß->·, °->¯, ä->Ñ, ö->î, ü->Å, Ä->é? nicht eindeutig, daher weggelassen)
    static let mangled: Set<Character> = ["·", "¯", "Ñ", "î", "Å", "ƒ"]

    /// Pfade (relativ) mit verdächtigen Namen, höchstens `limit`
    static func mangledNames(in dir: String, limit: Int = 20) -> [String] {
        guard let en = FileManager.default.enumerator(atPath: dir) else { return [] }
        var out: [String] = []
        while let rel = en.nextObject() as? String {
            if (rel as NSString).lastPathComponent.contains(where: { mangled.contains($0) }) {
                out.append(rel); if out.count >= limit { break }
            }
        }
        return out
    }

    struct Missing: Equatable { var count: Int; var examples: [String] }
    /// Nur Fälle, die nach Installationsfehler aussehen: Pfad mit Nicht-ASCII-Zeichen (ß, Umlaute, °). Was der Mod selbst
    /// fehlt (z. B. Fuchsburgs ICE3_Mittelwagen1e.v3o, auch im Original nicht enthalten, unter Windows genauso), ist kein Alarm.
    static func installMissing(log: String) -> Missing? {
        guard let all = missingModels(log: log, filter: { $0.unicodeScalars.contains { $0.value > 127 } }) else { return nil }
        return all
    }
    /// „!Model not found: mod:…“ im Spiel-Log (Latin-1). nil = keine.
    static func missingModels(log: String, filter: (String) -> Bool = { _ in true }) -> Missing? {
        guard let d = FileManager.default.contents(atPath: log), let s = String(data: d, encoding: .isoLatin1) else { return nil }
        var n = 0; var ex: [String] = []
        for line in s.split(whereSeparator: \.isNewline) where line.contains("Model not found:") {
            n += 1
            let p = String(line[line.range(of: "Model not found:")!.upperBound...]).trimmingCharacters(in: .whitespaces)
            guard filter(p) else { n -= 1; continue }
            if ex.count < 5, !ex.contains(p) { ex.append(p) }
        }
        return n == 0 ? nil : Missing(count: n, examples: ex)
    }
}

extension ModCatalog {
    /// Nach Entpacken + fixLegacyNames: jede Datei der Zip muss unter ihrem richtigen Namen vorhanden sein.
    static func verifyExtracted(zip: String, root: String) throws {
        let fm = FileManager.default
        var missing: [String] = []
        for e in try zipEntries(zip) where !e.name.hasSuffix("/") && !e.isLink {
            let name = legacyName(e)?.right ?? e.name
            if name.hasPrefix("__MACOSX/") { continue }
            if !fm.fileExists(atPath: root + "/" + name) { missing.append(name) }
        }
        if !missing.isEmpty {
            throw CatalogError("Entpacken unvollständig: \(missing.count) Datei(en) fehlen, z. B. „\(missing[0])“. Es wurde nichts geändert.")
        }
    }
}
