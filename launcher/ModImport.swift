// ModImport.swift - „Mod hinzufügen …“ auf der Mods-Seite: selbst heruntergeladene Mod (Zip-Datei oder Ordner) nach
// <Spiel>/Mods/<Ordner> übernehmen (docs/RELEASE-PLAN.md Abschnitt 2, Autopilot 5.4).
// - Nie Data/ des Spiels anfassen: Was ein Mod-Installer nach Data kopieren würde, liegt in Mods/<Ordner>/1_DATA_FILES und
//   wird beim Start als Data-Schicht eingeblendet (Mods.resolve). Pakete im Spielordner-Aufbau (Mods/<x>/ + Data/) werden so
//   umgelegt: Data/ -> Mods/<x>/1_DATA_FILES.
// - Zip-Prüfungen wie beim Katalog (ModCatalog.checkZip/checkTree/checkSpace): keine absoluten Pfade, kein „..“, keine Verknüpfungen.
// - Installer-EXE und .e4mod (eigenes Format des ModInstallers, zlib + e4mod.key) werden nur erkannt: Hinweis, nichts ausgeführt.
// - Vorhandener Ordner wird nur nach Rückfrage ersetzt; der alte kommt in den Papierkorb.
import Foundation

enum ModImport {
    enum Kind: String { case folder = "Ordner", zip = "Zip", e4mod = ".e4mod", installer = "Windows-Programm", unknown = "unbekannt" }

    /// Ergebnis der Vorbereitung: entpackt/kopiert in einen Arbeitsordner unter Mods/, noch nicht übernommen
    struct Prepared {
        var work: String            // Arbeitsordner (Mods/.em4mac-import-…), wird bei commit/discard entfernt
        var modDir: String          // fertiger Mod-Ordner im Arbeitsordner
        var folder: String          // Zielname unter Mods/
        var existing: String?       // vorhandener Ordner gleichen Namens (Groß-/Kleinschreibung egal)
        var notes: [String]         // Zusätze für die Meldung (Data-Schicht, Windows-Programme)
        var ctx: CatalogContext
    }

    struct Notice: Error, CustomStringConvertible { var description: String }   // Hinweis statt Fehler (EXE, .e4mod)

    static let exeText = "Das ist ein Windows-Installationsprogramm. EM4Mac führt keine Windows-Programme aus. Bitte die Mod unter Windows installieren und danach den Ordner „Mods/<Name>“ (mit e4mod.info) hierher kopieren bzw. als Ordner hinzufügen. Kopiert der Installer Dateien nach „Data“, diese in den Mod-Ordner unter „1_DATA_FILES“ legen – sie werden dann nur für diese Mod eingeblendet."
    static let e4modText = "Das ist ein Paket für den ModInstaller des Spiels (.e4mod). Dieses Format kann EM4Mac noch nicht lesen. Bitte die Mod unter Windows mit dem ModInstaller installieren und danach den Ordner „Mods/<Name>“ hierher kopieren bzw. als Ordner hinzufügen."
    static let helpText = "Zip-Datei oder Ordner einer selbst heruntergeladenen Mod. Sie wird nach „Mods/<Ordner>“ kopiert; der Data-Ordner des Spiels bleibt unverändert (Dateien aus „1_DATA_FILES“ werden nur bei dieser Mod eingeblendet). Installer (.exe) und .e4mod-Pakete werden erkannt, aber nicht ausgeführt."

    static func kind(_ path: String) -> Kind {
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: path, isDirectory: &isDir) else { return .unknown }
        if isDir.boolValue { return .folder }
        let head = (FileHandle(forReadingAtPath: path).flatMap { fh -> Data? in defer { try? fh.close() }; return try? fh.read(upToCount: 4) }) ?? Data()
        let b = [UInt8](head)
        if b.count >= 4, b[0] == 0x50, b[1] == 0x4b, (b[2] == 3 && b[3] == 4) || (b[2] == 5 && b[3] == 6) { return .zip }
        let ext = (path as NSString).pathExtension.lowercased()
        if ext == "e4mod" { return .e4mod }
        if ext == "exe" || ext == "msi" || (b.count >= 2 && b[0] == 0x4d && b[1] == 0x5a) { return .installer }
        return .unknown
    }

    // MARK: Vorbereiten
    static func prepare(_ src: String, ctx c: CatalogContext = CatalogContext()) throws -> Prepared {
        let fm = FileManager.default
        let path = (src as NSString).standardizingPath
        let k = kind(path)
        switch k {
        case .installer: throw Notice(description: exeText)
        case .e4mod: throw Notice(description: e4modText)
        case .unknown:
            if !fm.fileExists(atPath: path) { throw CatalogError("Nicht gefunden: \(path)") }
            throw CatalogError("Unbekanntes Format (erwartet: Zip-Datei oder Ordner mit e4mod.info).")
        case .folder, .zip: break
        }
        let mods = (c.modsDir as NSString).standardizingPath
        let real = { (p: String) in (p as NSString).resolvingSymlinksInPath }
        if k == .folder {
            let rp = real(path), rm = real(mods)
            if rp == rm || rp.lowercased().hasPrefix(rm.lowercased() + "/") { throw CatalogError("Dieser Ordner liegt schon unter Mods/.") }
            if rm.lowercased().hasPrefix(rp.lowercased() + "/") { throw CatalogError("Das ist der Spielordner selbst (oder ein Ordner darüber), keine Mod.") }
        }
        try fm.createDirectory(atPath: mods, withIntermediateDirectories: true)
        let work = mods + "/.em4mac-import-" + UUID().uuidString
        try fm.createDirectory(atPath: work, withIntermediateDirectories: true)
        do {
            let x = work + "/x"
            if k == .zip {
                let total = try ModCatalog.checkZip(path)
                try ModCatalog.checkSpace(total, at: mods)
                try fm.createDirectory(atPath: x, withIntermediateDirectories: true)
                try ModCatalog.run("/usr/bin/ditto", ["-x", "-k", path, x])
                try ModCatalog.fixLegacyNames(zip: path, extractedTo: x)
                try ModCatalog.verifyExtracted(zip: path, root: x)
            } else {
                try ModCatalog.checkTree(path)   // Verknüpfungen im Quellordner ablehnen
                try ModCatalog.checkSpace(treeSize(path), at: mods)
                try ModCatalog.run("/usr/bin/ditto", [path, x + "/" + (path as NSString).lastPathComponent])
            }
            try ModCatalog.checkTree(x)
            try? fm.removeItem(atPath: x + "/__MACOSX")

            let found = findInfoDirs(x)
            if found.isEmpty {
                let exes = findExes(x, limit: 3)
                if !exes.isEmpty { throw Notice(description: "Keine e4mod.info gefunden, aber Windows-Programm(e): " + exes.joined(separator: ", ") + ". " + exeText) }
                throw CatalogError("Keine Mod gefunden: Es fehlt eine e4mod.info (höchstens 4 Ordner tief).")
            }
            if found.count > 1 {
                let names = found.map { ($0 as NSString).lastPathComponent }.joined(separator: ", ")
                throw CatalogError("Das Paket enthält mehrere Mods (\(names)). Bitte einzeln hinzufügen.")
            }
            let modDir = found[0]
            var name = (modDir as NSString).lastPathComponent
            if modDir == x {   // Zip mit e4mod.info direkt in der Wurzel: Name aus dem Dateinamen
                let base = ((path as NSString).lastPathComponent as NSString).deletingPathExtension
                name = base.filter { $0.isLetter || $0.isNumber || $0 == "_" || $0 == "-" || $0 == " " || $0 == "." }.trimmingCharacters(in: .whitespaces)
                if name.isEmpty { name = "Mod" }
            }
            let folder = try ModCatalog.safeName(name)
            var notes: [String] = []
            // Spielordner-Aufbau: <wurzel>/Mods/<x>/ + <wurzel>/Data/  ⇒ Data als Data-Schicht in den Mod-Ordner
            let parent = (modDir as NSString).deletingLastPathComponent
            if (parent as NSString).lastPathComponent.lowercased() == "mods" {
                let root = (parent as NSString).deletingLastPathComponent
                if let d = ((try? fm.contentsOfDirectory(atPath: root)) ?? []).first(where: { $0.lowercased() == "data" }) {
                    let n = fileCount(root + "/" + d)
                    if n > 0 {
                        let layer = modDir + "/1_DATA_FILES"
                        if fm.fileExists(atPath: layer) { notes.append("„1_DATA_FILES“ und „Data“ zusammengeführt (Data hat Vorrang)") }
                        try ModCatalog.run("/usr/bin/ditto", [root + "/" + d, layer])
                        notes.append("\(n) Datei(en) aus „Data“ als Data-Schicht übernommen")
                    }
                }
            }
            if notes.isEmpty, fm.fileExists(atPath: modDir + "/1_DATA_FILES") {
                notes.append("Data-Schicht „1_DATA_FILES“ (\(fileCount(modDir + "/1_DATA_FILES")) Dateien)")
            }
            let exes = findExes(modDir, limit: 3)
            if !exes.isEmpty, !fm.fileExists(atPath: modDir + "/1_DATA_FILES") {
                notes.append("enthält Windows-Programm(e) (\(exes.joined(separator: ", "))) – nicht ausgeführt; kopiert eines davon Dateien nach Data, fehlen diese")
            }
            let existing = ((try? fm.contentsOfDirectory(atPath: mods)) ?? []).first { $0.caseInsensitiveCompare(folder) == .orderedSame }
            return Prepared(work: work, modDir: modDir, folder: folder, existing: existing, notes: notes, ctx: c)
        } catch {
            try? fm.removeItem(atPath: work)
            throw error
        }
    }

    static func discard(_ p: Prepared) { try? FileManager.default.removeItem(atPath: p.work) }

    // MARK: Übernehmen
    /// Mod-Ordner nach Mods/<folder> verschieben. Vorhandener Ordner nur mit replace: alter Stand in den Papierkorb.
    static func commit(_ p: Prepared, replace: Bool) throws -> (folder: String, message: String) {
        let fm = FileManager.default
        defer { discard(p) }
        let mods = (p.ctx.modsDir as NSString).standardizingPath
        let target = mods + "/" + p.folder
        var oldInTrash: String?
        if let ex = p.existing {
            guard replace else { throw CatalogError("Mods/\(ex) gibt es schon. Nichts geändert.") }
            let alt = mods + "/" + ex + ".em4mac-alt-" + UUID().uuidString.prefix(8)
            try fm.moveItem(atPath: mods + "/" + ex, toPath: alt)
            do { try fm.moveItem(atPath: p.modDir, toPath: target) }
            catch { try? fm.moveItem(atPath: alt, toPath: mods + "/" + ex); throw error }
            var out: NSURL?
            do {
                try fm.trashItem(at: URL(fileURLWithPath: alt), resultingItemURL: &out)
                oldInTrash = "der alte Ordner liegt im Papierkorb"
            } catch {
                oldInTrash = "der alte Ordner liegt noch als „\((alt as NSString).lastPathComponent)“ unter Mods/ (Papierkorb nicht möglich)"
            }
            // Katalog-Zuordnung passt nicht mehr (Ordner stammt jetzt aus eigener Datei)
            var rec = ModCatalog.loadInstalled(p.ctx)
            for (k, v) in rec where v.folder.caseInsensitiveCompare(ex) == .orderedSame { rec[k] = nil }
            ModCatalog.saveInstalled(rec, p.ctx)
        } else {
            try fm.moveItem(atPath: p.modDir, toPath: target)
        }
        guard fm.fileExists(atPath: target + "/e4mod.info") else { throw CatalogError("Nach dem Kopieren fehlt e4mod.info.") }
        let info = Mods.readInfo(path: target)
        var msg = (p.existing != nil ? "Ersetzt: " : "Hinzugefügt: ") + (info.name ?? p.folder)
        if let v = info.version, info.name?.contains(v) != true { msg += " " + v }
        msg += " -> Mods/" + p.folder
        let extra = p.notes + (oldInTrash.map { [$0] } ?? [])
        if !extra.isEmpty { msg += " (" + extra.joined(separator: "; ") + ")" }
        return (p.folder, msg + ". Auswahl in der Liste oben.")
    }

    // MARK: Hilfen
    /// Ordner mit e4mod.info, breitensuche bis Tiefe 4; unter einem Fund wird nicht weitergesucht
    static func findInfoDirs(_ root: String, depth: Int = 4) -> [String] {
        let fm = FileManager.default
        var out: [String] = [], level = [root]
        for _ in 0...depth {
            var next: [String] = []
            for d in level {
                if fm.fileExists(atPath: d + "/e4mod.info") { out.append(d); continue }
                for n in ((try? fm.contentsOfDirectory(atPath: d)) ?? []).sorted() where !n.hasPrefix(".") && n != "__MACOSX" {
                    var isDir: ObjCBool = false
                    if fm.fileExists(atPath: d + "/" + n, isDirectory: &isDir), isDir.boolValue { next.append(d + "/" + n) }
                }
            }
            if !out.isEmpty || next.isEmpty { break }
            level = next
        }
        return out
    }
    static func findExes(_ root: String, limit: Int) -> [String] {
        var out: [String] = []
        guard let en = FileManager.default.enumerator(atPath: root) else { return out }
        for case let rel as String in en where ["exe", "msi"].contains((rel as NSString).pathExtension.lowercased()) {
            out.append(rel); if out.count >= limit { break }
        }
        return out
    }
    static func fileCount(_ dir: String) -> Int {
        let fm = FileManager.default
        guard let en = fm.enumerator(atPath: dir) else { return 0 }
        var n = 0
        for case let rel as String in en {
            var isDir: ObjCBool = false
            if fm.fileExists(atPath: dir + "/" + rel, isDirectory: &isDir), !isDir.boolValue { n += 1 }
        }
        return n
    }
    static func treeSize(_ dir: String) -> Int64 {
        guard let en = FileManager.default.enumerator(at: URL(fileURLWithPath: dir), includingPropertiesForKeys: [.fileSizeKey]) else { return 0 }
        var t: Int64 = 0
        for case let u as URL in en { t += Int64((try? u.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0) }
        return t
    }

    /// Ein Schritt für Oberfläche und Test: vorbereiten, bei vorhandenem Ordner `confirmReplace` fragen, übernehmen
    static func run(_ src: String, ctx: CatalogContext = CatalogContext(), confirmReplace: (String) -> Bool) -> (ok: Bool, notice: Bool, message: String, folder: String?) {
        do {
            let p = try prepare(src, ctx: ctx)
            if let ex = p.existing, !confirmReplace(ex) { discard(p); return (false, false, "Mods/\(ex) gibt es schon. Nichts geändert.", nil) }
            let r = try commit(p, replace: true)
            return (true, false, r.message, r.folder)
        } catch let n as Notice {
            return (false, true, n.description, nil)
        } catch {
            return (false, false, "\(error)", nil)
        }
    }

    // MARK: CLI-Testhilfe
    /// launcher --modimport-test <datei|ordner> <spielordner> [--replace]   (ohne Fenster; Exit 0 ok, 3 Hinweis, 4 Fehler, 5 vorhanden)
    static func cli(_ args: [String]) -> Never {
        let out = { (s: String) in FileHandle.standardOutput.write(Data((s + "\n").utf8)) }
        guard let i = args.firstIndex(of: "--modimport-test"), i + 2 < args.count else {
            out("launcher --modimport-test <datei|ordner> <spielordner> [--replace]"); exit(2)
        }
        let src = args[i + 1], ctx = CatalogContext(game: args[i + 2], user: Paths.user)
        var existed = false
        out("ART: " + kind(src).rawValue)
        let r = run(src, ctx: ctx) { ex in existed = true; out("VORHANDEN: Mods/" + ex); return args.contains("--replace") }
        out((r.ok ? "OK: " : r.notice ? "HINWEIS: " : "FEHLER: ") + r.message)
        exit(r.ok ? 0 : r.notice ? 3 : existed ? 5 : 4)
    }
}
