// ScriptPatch.swift - Lokale Skript-Patches für Mods (docs/FUCHSBURG-PATCH.md): gepatchte Kopie einer Mod-Skriptdatei als Overlay
// im Benutzerordner (<EM4_USER>/Mods/<Ordner>/<Datei>), erzeugt beim Spielstart aus dem Original durch Ersetzen genau benannter
// Textstellen. Nie eine mitgelieferte Kopie (kein Mod-Code im Launcher), nie eine Änderung im Mod-Ordner. Nur bei bekanntem Hash.
import Foundation
import CryptoKit

struct ScriptPatch {
    let id: String          // Schlüssel in launcher.json (scriptPatchesOff)
    let title: String       // Anzeige auf der Mods-Seite
    let file: String        // relativ zum Mod-Ordner
    let sha256: String      // Hash der Originaldatei, für die die Anker gelten
    let edits: [(old: String, new: String)]   // Bytes exakt (UTF-8), \n wird zu CRLF, wenn crlf
    var crlf = true
    /// Standard ohne Eintrag in launcher.json: an (scriptPatchesOff schaltet ab) bzw. aus (scriptPatchesOn schaltet ein)
    var defaultOn = true
    /// Erklärung unter dem Schalter auf der Mods-Seite
    var hint = ""
    /// Steht in jeder erzeugten Datei; nur Dateien mit dieser Marke werden beim Abschalten gelöscht.
    static let marker = "EM4Mac-Leistungs-Patch"
    static let markers = [marker, "EM4Mac-Skript-Patch"]

    func isOn(off: [String], on: [String]) -> Bool { defaultOn ? !off.contains(id) : on.contains(id) }
}

enum ScriptPatchState: Equatable {
    case ok                 // Original passt, Overlay wird erzeugt
    case missing            // Datei fehlt in der Mod
    case otherVersion       // Hash weicht ab (andere Mod-Version) → kein Patch
    case anchorMissing      // Hash passt, Anker nicht genau einmal gefunden (sollte nie vorkommen)
}

enum ScriptPatches {
    // MARK: Fuchsburg 2.1: TenSecondGameLoop (FOXBFE.script), Messung 10.12.: alle ~10 s ein Frame mit 70–110 ms

    static let fuchsburgLoop = ScriptPatch(
        id: "FUBMP.TenSecondGameLoop",
        title: "Leistungs-Patch (weniger Ruckler)",
        file: "Scripts/Game/Command/FOXBFE.script",
        sha256: "ed9b2bc4876fcff97fec2d0a5a3fef355f509eb6fe125943e7fec6e422ed2909",
        edits: [
            // 1. Alarmkreise auf Sekunden verteilen: Sek. 0–4 → Kreis 0–4, Sek. 6 → Kreis 5; Sek. 5 bleibt FOXCMLOOP.
            //    Erst ab Sekunde 10 wie bisher (Alarm[] wird vorher aufgebaut). Schleifenkörper bleibt unverändert.
            ("\t\tif (runningIndex % 10 == 0)\n\t\t{\n\t\t\tfor (int k = 0; k < AlarmCircles; k++)\n",
             "\t\t// \(ScriptPatch.marker): je Sekunde nur ein Alarmkreis (Sek. 0-4 -> Kreis 0-4, Sek. 6 -> Kreis 5)\n" +
             "\t\tint emmSlot = runningIndex % 10;\n" +
             "\t\tif (emmSlot == 5) emmSlot = 99;\n" +
             "\t\telse if (emmSlot == 6) emmSlot = 5;\n" +
             "\t\tif (runningIndex >= 10 && emmSlot < AlarmCircles)\n\t\t{\n\t\t\tfor (int k = emmSlot; k <= emmSlot; k++)\n"),
            // 2. Präfix am Namen prüfen, bevor VehicleList alle Actors durchsucht. Alle 85 Namen (<n>_int) haben die Form
            //    "NN_.." oder "XX_.." (geprüft 11.12.), Math::atoi("01_42_01") = 1 entspricht HasNamePrefix("01"); Buchstaben → 0.
            //    Sonderfall 10_65_01 gehört zu Kreis 1 (wie im Original). Die Original-Prüfung danach bleibt stehen.
            ("\t\t\t\t\tXmlutil::GetVehByInt(vehicle, i);\n\t\t\t\t\tVehicleList vL (vehicle);\n",
             "\t\t\t\t\tXmlutil::GetVehByInt(vehicle, i);\n" +
             "\t\t\t\t\tif (Math::atoi(vehicle) != AlarmNumbers[k] && !(AlarmNumbers[k] == 1 && StrCompare(vehicle, \"10_65_01\") == 0)) continue; // \(ScriptPatch.marker)\n" +
             "\t\t\t\t\tVehicleList vL (vehicle);\n"),
        ],
        hint: "Verteilt eine Prüfung der Mod, die alle 10 Sekunden einen Ruckler macht, auf mehrere Sekunden. Im Multiplayer mit Windows-Mitspielern vorsichtshalber ausschalten (Test mit Mac-Mitspieler ohne Patch: kein Problem).")

    /// Früher ausgelieferte, inzwischen entfernte Patches (Mod-Ordner, Datei): ein noch vorhandenes eigenes Overlay wird beim
    /// Spielstart gelöscht. FUBMP.AutoShift (Schichtwechsel automatisch) war nur eine Testhilfe, entfernt 16.12.2026.
    static let retired: [(folder: String, file: String)] = [("FUBMP", "Scripts/Game/Command/VCmdStart.script")]

    // MARK: Erzeugen

    static func sha256Hex(_ d: Data) -> String { SHA256.hash(data: d).map { String(format: "%02x", $0) }.joined() }

    private static func bytes(_ s: String, crlf: Bool) -> Data {
        Data((crlf ? s.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\n", with: "\r\n") : s).utf8)
    }

    /// Gepatchter Inhalt aus dem Original, oder der Grund, warum nicht.
    static func build(_ p: ScriptPatch, original d: Data) -> (data: Data?, state: ScriptPatchState) {
        guard sha256Hex(d) == p.sha256 else { return (nil, .otherVersion) }
        var out = d
        for e in p.edits {
            let old = bytes(e.old, crlf: p.crlf), new = bytes(e.new, crlf: p.crlf)
            guard let r = out.range(of: old), out.range(of: old, in: r.upperBound..<out.endIndex) == nil else { return (nil, .anchorMissing) }
            out.replaceSubrange(r, with: new)
        }
        return (out, .ok)
    }

    static func state(_ p: ScriptPatch, modDir: String) -> ScriptPatchState {
        guard let d = FileManager.default.contents(atPath: modDir + "/" + p.file) else { return .missing }
        return build(p, original: d).state
    }

    /// Overlay schreiben (an + passt) bzw. entfernen (aus/passt nicht). Gibt den Zustand zurück; Overlay-Pfad = userModDir/<Datei>.
    @discardableResult
    static func sync(_ p: ScriptPatch, modDir: String, userModDir: String, enabled: Bool) -> ScriptPatchState {
        let fm = FileManager.default, ov = userModDir + "/" + p.file
        let st: ScriptPatchState
        var data: Data?
        if let d = fm.contents(atPath: modDir + "/" + p.file) { (data, st) = build(p, original: d) } else { st = .missing }
        if enabled, let out = data {
            do {
                try fm.createDirectory(atPath: (ov as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
                if fm.contents(atPath: ov) != out { try out.write(to: URL(fileURLWithPath: ov), options: .atomic) }
            } catch { NSLog("ScriptPatch \(p.id): \(error)") }
        } else {
            removeOverlay(ov)
        }
        return st
    }

    /// Nur eigene Dateien löschen (Marke im Inhalt) – eine Datei, die jemand selbst ins Overlay gelegt hat, bleibt.
    static func removeOverlay(_ path: String) {
        guard let d = FileManager.default.contents(atPath: path),
              ScriptPatch.markers.contains(where: { d.range(of: Data($0.utf8)) != nil }) else { return }
        try? FileManager.default.removeItem(atPath: path)
    }

    // MARK: Launcher

    /// Beim Spielstart: alle Patches der aktiven Mod abgleichen. Rückgabe: Hinweis für die Statuszeile (leer = alles gut/aus).
    static func syncActive(_ mod: ResolvedMod, off: [String], on onIDs: [String]) -> String {
        for r in retired { removeOverlay(Paths.user + "/Mods/" + r.folder + "/" + r.file) }
        guard !mod.isBase, let ps = mod.profile?.scriptPatches, !ps.isEmpty else { return "" }
        var notes: [String] = []
        for p in ps {
            let on = p.isOn(off: off, on: onIDs)
            let st = sync(p, modDir: Mods.modsDir + "/" + mod.folder, userModDir: Paths.user + "/Mods/" + mod.folder, enabled: on)
            if on, st != .ok { notes.append(message(st, p)) }
        }
        return notes.joined(separator: " ")
    }

    static func message(_ st: ScriptPatchState, _ p: ScriptPatch) -> String {
        switch st {
        case .ok: return ""
        case .missing: return "\(p.title): Skriptdatei fehlt in der Mod – nicht angewendet."
        case .otherVersion, .anchorMissing: return "\(p.title) passt nicht zu dieser Mod-Version – nicht angewendet."
        }
    }

    // MARK: CLI (Testhilfe, ohne Fenster)

    /// launcher --scriptpatch-test <modordner> <benutzer-modordner> [on|off|all|<id>,<id>…]
    /// on = Standard je Patch (wie ein Launcher ohne Einstellungen), off = alle aus, all = alle an, IDs = genau diese an
    static func cli(_ args: [String]) -> Never {
        let out = { (s: String) in FileHandle.standardOutput.write(Data((s + "\n").utf8)) }
        guard let i = args.firstIndex(of: "--scriptpatch-test"), i + 2 < args.count else {
            out("launcher --scriptpatch-test <modordner> <benutzer-modordner> [on|off|all|<id>,<id>…]"); exit(2)
        }
        let modDir = args[i + 1], userDir = args[i + 2]
        let mode = i + 3 < args.count ? args[i + 3] : "on"
        let ids = mode.split(separator: ",").map(String.init)
        let folder = (modDir as NSString).lastPathComponent
        guard let ps = Mods.profile(for: folder)?.scriptPatches, !ps.isEmpty else { out("Keine Skript-Patches für \(folder)"); exit(2) }
        var rc: Int32 = 0
        for p in ps {
            let on: Bool
            switch mode {
            case "on": on = p.defaultOn
            case "off": on = false
            case "all": on = true
            default: on = ids.contains(p.id)
            }
            let st = sync(p, modDir: modDir, userModDir: userDir, enabled: on)
            let ov = userDir + "/" + p.file
            let has = FileManager.default.fileExists(atPath: ov)
            out("\(p.id): \(st) overlay=\(has ? sha256Hex(FileManager.default.contents(atPath: ov) ?? Data()) : "-")")
            if on && st != .ok { rc = 1 }
        }
        exit(rc)
    }
}
