// Mods.swift - Mod-Liste (Mods/<Ordner>/e4mod.info), Mod-Profile und Rückfälle (Data-Schicht, FMS-Konfiguration).
import Foundation

/// Zusatzfunktionen des Launchers je Mod (Ordnername unter <Spiel>/Mods/). Ohne Profil startet eine Mod normal.
/// Alle Pfade relativ zu <Spiel>/Mods/<Ordner>/; nil = Funktion gibt es für diese Mod nicht.
struct ModProfile {
    var title: String?              // Anzeigename im Launcher (sonst Name aus e4mod.info, sonst Ordnername)
    var fmsConfigRel: String?       // FMSWebSync/config.json (Fahrzeuge für Statusanzeige im FMS)
    var specsRel: String?           // Einsatzregler: fp_params_endless.xml o. ä. (relativ zum Mod-Ordner)
    var directScript: String?       // Direktstart-Skript (launcher/scripts)
    var multiplayerScript: String?  // Skript bis ins Multiplayer-Menü
    var quickstartScript: String?   // Schnellstart (Karte + Fahrzeug), heute nicht im Launcher verdrahtet
    var dataLayerRel: String?       // Ordner mit Dateien, die der Mod-Installer in Data kopieren würde
    var logIncidents: LogIncidentProfile? = nil   // Einsätze aus dem Spiel-Log (Mod mit eigenem Einsatzskript), sonst einsaetze.txt
    var specsMPRel: String? = nil   // Multiplayer-Variante der Einsatzdatei (fp_params_endless_mp.xml), muss bei allen Spielern byte-gleich sein
    var scriptPatches: [ScriptPatch] = []   // lokale Skript-Patches als Overlay (ScriptPatch.swift), Schalter auf der Mods-Seite
    /// FMS-Fähigkeiten: Einsätze und Karte nur, wo sie verlässlich stimmen (Fuchsburg: Einsatzort/Alarmierung noch nicht
    /// erfasst – bis dahin keine Einsätze und keine Karte im FMS, nur Fahrzeugstatus)
    var fmsIncidents = true
    var fmsMap = true
    /// Aufteilung der Wachen im Multiplayer (MPSplit.swift), nil = keine
    var mpSplit: MPSplitProfile? = nil
}

/// Eine Mod, wie der Launcher sie für den Start auflöst (Profil plus Rückfälle).
struct ResolvedMod {
    var folder: String              // Ordnername ("" = Grundspiel)
    var name: String?               // Name aus e4mod.info
    var version: String?            // aus comment "Version x.y", sonst major.minor
    var profile: ModProfile?
    var specsRel: String?           // Pfad relativ zum Spielordner
    var specsMPRel: String? { profile?.specsMPRel.map { "Mods/" + folder + "/" + $0 } }   // Multiplayer-Einsatzdatei, relativ zum Spielordner
    var fmsConfig: String?          // absoluter Pfad
    var dataLayer: String?          // absoluter Pfad
    var logIncidents: LogIncidentProfile? { profile?.logIncidents }
    var directScript: String? { profile?.directScript }
    var multiplayerScript: String? { profile?.multiplayerScript }
    var isBase: Bool { folder.isEmpty }
    var title: String { isBase ? "Grundspiel" : (profile?.title ?? name ?? folder) }
    var hasSpecs: Bool { specsRel != nil && FileManager.default.fileExists(atPath: Paths.game + "/" + specsRel!) }
}

enum Mods {
    /// Profile je Ordnername (Groß-/Kleinschreibung egal)
    static let profiles: [String: ModProfile] = [
        "BFEMP": ModProfile(title: "Bieberfelde",
                            fmsConfigRel: "1_FMS_TOOL/FMSWebSync/config.json",
                            specsRel: "Specs/fp_params_endless.xml",
                            directScript: "direct_bieberfelde.txt", multiplayerScript: "to_multiplayer.txt",
                            quickstartScript: "quickstart_lst.txt",
                            dataLayerRel: "1_DATA_FILES", specsMPRel: "Specs/fp_params_endless_mp.xml",
                            mpSplit: MPSplit.bieberfelde),
        // Gerüst, bis der Aufbau von Fuchsburg 2.x bekannt ist
        "FUBMP": ModProfile(title: "Fuchsburg", fmsConfigRel: "1_FMS_TOOL/Emergency_X_FMS_Client/config.json",
                            specsRel: "Specs/fp_params_endless.xml", directScript: "direct_fuchsburg.txt",
                            multiplayerScript: nil, quickstartScript: nil, dataLayerRel: "1_DATA_FILES",
                            logIncidents: .fox, specsMPRel: "Specs/fp_params_endless_mp.xml",
                            scriptPatches: [ScriptPatches.fuchsburgLoop], fmsIncidents: false, fmsMap: false),
    ]

    static func profile(for folder: String) -> ModProfile? {
        profiles.first { $0.key.caseInsensitiveCompare(folder) == .orderedSame }?.value
    }

    static var modsDir: String { Paths.game + "/Mods" }

    /// Name und Version aus e4mod.info: <mod name="…" author="…" major="1" minor="3" />, UTF-16 mit BOM
    static func readInfo(folder: String) -> (name: String?, version: String?) { readInfo(path: modsDir + "/" + folder) }
    static func readInfo(path: String) -> (name: String?, version: String?) {
        guard let t = TextIO.readFile(path + "/e4mod.info") else { return (nil, nil) }
        func attr(_ n: String) -> String? {
            guard let re = try? NSRegularExpression(pattern: "\\b" + n + "\\s*=\\s*\"([^\"]*)\""),
                  let m = re.firstMatch(in: t, range: NSRange(location: 0, length: (t as NSString).length)) else { return nil }
            let s = FMSServer.unescapeXML((t as NSString).substring(with: m.range(at: 1))).trimmingCharacters(in: .whitespaces)
            return s.isEmpty ? nil : s
        }
        var v: String?
        // Bevorzugt die Version aus dem Kommentar ("Version 2.1"), major/minor ist bei vielen Mods das Format, nicht die Mod-Version
        if let c = attr("comment"), let re = try? NSRegularExpression(pattern: "(?i)version\\s*([0-9]+(?:\\.[0-9]+)*)"),
           let m = re.firstMatch(in: c, range: NSRange(location: 0, length: (c as NSString).length)) {
            v = (c as NSString).substring(with: m.range(at: 1))
        } else if let n = attr("name"), let re = try? NSRegularExpression(pattern: "\\s([0-9]+(?:\\.[0-9]+)+)\\s*$"),
                  let m = re.firstMatch(in: n, range: NSRange(location: 0, length: (n as NSString).length)) {
            v = (n as NSString).substring(with: m.range(at: 1))   // "Bieberfelde Modifikation 1.2"
        } else if let a = attr("major") { v = a + (attr("minor").map { "." + $0 } ?? "") }
        return (attr("name"), v)
    }

    /// Ordner unter Mods/ mit e4mod.info, alphabetisch
    static func discover() -> [ResolvedMod] {
        let fm = FileManager.default
        let names = ((try? fm.contentsOfDirectory(atPath: modsDir)) ?? []).sorted { $0.lowercased() < $1.lowercased() }
        return names.compactMap { f in
            var isDir: ObjCBool = false
            guard fm.fileExists(atPath: modsDir + "/" + f + "/e4mod.info", isDirectory: &isDir), !isDir.boolValue else { return nil }
            return resolve(f)
        }
    }

    /// Profil plus Rückfälle: 1_DATA_FILES als Data-Schicht, FMSWebSync/config.json irgendwo im Mod-Ordner als FMS.
    static func resolve(_ folder: String) -> ResolvedMod {
        if folder.isEmpty { return ResolvedMod(folder: "", name: nil, version: nil, profile: nil, specsRel: nil, fmsConfig: nil, dataLayer: nil) }
        let fm = FileManager.default
        let base = modsDir + "/" + folder
        let (name, version) = readInfo(folder: folder)
        let p = profile(for: folder)
        var r = ResolvedMod(folder: folder, name: name, version: version, profile: p, specsRel: nil, fmsConfig: nil, dataLayer: nil)
        if let s = p?.specsRel { r.specsRel = "Mods/" + folder + "/" + s }
        // FMS: Profil, sonst Fund im Mod-Ordner
        if let f = p?.fmsConfigRel, fm.fileExists(atPath: base + "/" + f) { r.fmsConfig = base + "/" + f }
        else if p?.fmsConfigRel == nil { r.fmsConfig = findFMSConfig(in: base) }
        // Data-Schicht: Profil, sonst 1_DATA_FILES
        var isDir: ObjCBool = false
        if let d = p?.dataLayerRel, fm.fileExists(atPath: base + "/" + d, isDirectory: &isDir), isDir.boolValue { r.dataLayer = base + "/" + d }
        else if p?.dataLayerRel == nil, fm.fileExists(atPath: base + "/1_DATA_FILES", isDirectory: &isDir), isDir.boolValue { r.dataLayer = base + "/1_DATA_FILES" }
        return r
    }

    /// <dir>/**/FMSWebSync/config.json, höchstens 5 Ebenen tief
    static func findFMSConfig(in dir: String, depth: Int = 5) -> String? {
        let fm = FileManager.default
        guard depth > 0, let items = try? fm.contentsOfDirectory(atPath: dir) else { return nil }
        for i in items.sorted() {
            var isDir: ObjCBool = false
            guard fm.fileExists(atPath: dir + "/" + i, isDirectory: &isDir), isDir.boolValue else { continue }
            if i.lowercased() == "fmswebsync", fm.fileExists(atPath: dir + "/" + i + "/config.json") { return dir + "/" + i + "/config.json" }
            if let f = findFMSConfig(in: dir + "/" + i, depth: depth - 1) { return f }
        }
        return nil
    }
}
