// Specs.swift - Einsatzarten der Mod (Profil: Specs-Datei, z. B. BFEMP fp_params_endless.xml) lesen und als Overlay schreiben.
import Foundation

struct SpecsSettings: Codable, Equatable {
    var enabled: [String: Bool] = [:]       // je Einsatzart (ohne Praefix EFPEvent)
    var freqFactor: [String: Double] = [:]  // Multiplikator auf AverageFrequency (0...3)
    var globalMul: Double = 1.0             // Multiplikator auf GlobalEventFrequencyFactor (0...4)
    var intensity: Double = 50              // 0...100, 50 = Standard
}

struct EventSpec: Identifiable {
    var id: String { name }
    let name: String
    let enabled: Bool
    let freq: Double
    let worth: Double
}

struct SpecsOriginal {
    let text: String
    let globalFreq: Double
    let minDuration: Double
    let maxIdle: Double
    let events: [EventSpec]
}

enum Specs {
    static let germanNames: [String: String] = [
        "Fall": "Sturz", "Shock": "Schock", "CirculatoryCollapse": "Kreislaufzusammenbruch",
        "FoodPoisoning": "Lebensmittelvergiftung", "HeartAttack": "Herzinfarkt", "Stroke": "Schlaganfall",
        "Earthquake": "Erdbeben", "RandomFire": "Zufallsbrand", "Cigarette": "Zigarettenbrand",
        "FlashStrike": "Blitzeinschlag", "CarAccident": "Verkehrsunfall", "CivilcarDefect": "Fahrzeugdefekt",
        "ShortCircuit": "Kurzschluss", "Arsonist": "Brandstifter", "GasExplosion": "Gasexplosion",
        "BankRobbery": "Banküberfall", "HostageTaking": "Geiselnahme", "CarTheft": "Autodiebstahl",
        "RunningAmok": "Amoklauf", "BecomingMurderer": "Mord (Täter)", "Bomber": "Bombenleger",
        "Pickpocketing": "Taschendiebstahl", "ShopLifting": "Ladendiebstahl", "Rowdy": "Randalierer",
        "RiotMob": "Krawall (Mob)", "PunchFest": "Schlägerei", "Demonstration": "Demonstration",
        "SuicideWindow": "Suizid (Fenster)",
    ]
    static func display(_ n: String) -> String { germanNames[n] ?? n }

    private static func num(_ ns: NSString, _ r: NSRange?) -> Double? {
        guard let r = r else { return nil }
        return Double(ns.substring(with: r).trimmingCharacters(in: .whitespaces))
    }

    /// Blockbereiche <EFPEventX> ... </EFPEventX> im maskierten Text.
    private static func eventBlocks(_ masked: NSString) -> [(name: String, body: NSRange)] {
        guard let re = try? NSRegularExpression(pattern: "<(EFP\\w+)>") else { return [] }
        var out: [(String, NSRange)] = []
        for m in re.matches(in: masked as String, range: NSRange(location: 0, length: masked.length)) {
            let tag = masked.substring(with: m.range(at: 1))
            let name = tag.hasPrefix("EFPEvent") ? String(tag.dropFirst(8)) : String(tag.dropFirst(3))
            let start = m.range.location + m.range.length
            let end = masked.range(of: "</\(tag)>", options: [], range: NSRange(location: start, length: masked.length - start))
            if end.location == NSNotFound { continue }
            out.append((name, NSRange(location: start, length: end.location - start)))
        }
        return out
    }

    static func loadOriginal(path: String = Paths.specsOriginal) -> SpecsOriginal? {
        guard let text = TextIO.readFile(path) else { return nil }
        let ns = text as NSString
        let masked = XMLPatch.maskComments(ns)
        let evStart = masked.range(of: "<events>")
        let head = NSRange(location: 0, length: evStart.location == NSNotFound ? masked.length : evStart.location)
        guard let g = num(ns, XMLPatch.valueRange(masked, element: "GlobalEventFrequencyFactor", in: head)) else { return nil }
        let minD = num(ns, XMLPatch.valueRange(masked, element: "MinDurationBetweenEvents", in: head)) ?? 70
        let maxI = num(ns, XMLPatch.valueRange(masked, element: "MaxIdleDuration", in: head)) ?? 120
        var events: [EventSpec] = []
        for b in eventBlocks(masked) {
            guard let f = num(ns, XMLPatch.valueRange(masked, element: "AverageFrequency", in: b.body)) else { continue }
            let en = num(ns, XMLPatch.valueRange(masked, element: "Enabled", in: b.body)) ?? 0
            let w = num(ns, XMLPatch.valueRange(masked, element: "Worth", in: b.body)) ?? 0
            events.append(EventSpec(name: b.name, enabled: en != 0, freq: f, worth: w))
        }
        return SpecsOriginal(text: text, globalFreq: g, minDuration: minD, maxIdle: maxI, events: events)
    }

    static func defaults(_ o: SpecsOriginal) -> SpecsSettings {
        var s = SpecsSettings()
        for e in o.events { s.enabled[e.name] = e.enabled; s.freqFactor[e.name] = 1 }
        return s
    }

    /// Intensitaet 0...100 -> Tempofaktor k fuer Mindestabstand und Hoechstpause (50 = 1, 100 = 0.35, 0 = 2.83).
    static func pace(_ intensity: Double) -> Double { pow(2, -1.5 * (intensity - 50) / 50) }

    struct Derived { var globalFactor: Double; var minDuration: Double; var maxIdle: Double }
    static func derived(_ o: SpecsOriginal, _ s: SpecsSettings) -> Derived {
        let g = min(22, max(0, o.globalFreq * s.globalMul))
        var mn = o.minDuration, mx = o.maxIdle
        if abs(s.intensity - 50) > 1e-9 {
            let k = pace(s.intensity)
            mn = (min(600, max(5, o.minDuration * k)) * 10).rounded() / 10
            mx = (min(1200, max(10, o.maxIdle * k)) * 10).rounded() / 10
            mx = max(mx, mn)
        }
        return Derived(globalFactor: g, minDuration: mn, maxIdle: mx)
    }

    /// Originaltext mit geaenderten value=-Werten. Nur Werte, die vom Original abweichen, werden ersetzt.
    static func build(_ o: SpecsOriginal, _ s: SpecsSettings) -> String {
        let ns = o.text as NSString
        let masked = XMLPatch.maskComments(ns)
        let evStart = masked.range(of: "<events>")
        let head = NSRange(location: 0, length: evStart.location == NSNotFound ? masked.length : evStart.location)
        var edits: [(NSRange, String)] = []
        func set(_ el: String, _ range: NSRange, _ new: Double, _ old: Double, _ text: String? = nil) {
            guard abs(new - old) > 1e-9, let r = XMLPatch.valueRange(masked, element: el, in: range) else { return }
            edits.append((r, text ?? XMLPatch.fmt(new)))
        }
        let d = derived(o, s)
        set("GlobalEventFrequencyFactor", head, d.globalFactor, o.globalFreq)
        set("MinDurationBetweenEvents", head, d.minDuration, o.minDuration)
        set("MaxIdleDuration", head, d.maxIdle, o.maxIdle)
        let byName = Dictionary(uniqueKeysWithValues: o.events.map { ($0.name, $0) })
        for b in eventBlocks(masked) {
            guard let e = byName[b.name] else { continue }
            let en = s.enabled[e.name] ?? e.enabled
            set("Enabled", b.body, en ? 1 : 0, e.enabled ? 1 : 0, en ? "1" : "0")
            let f = min(20, max(0, e.freq * (s.freqFactor[e.name] ?? 1)))
            set("AverageFrequency", b.body, f, e.freq)
        }
        return XMLPatch.apply(o.text, edits)
    }

    static func writeOverlay(_ o: SpecsOriginal, _ s: SpecsSettings) throws -> Bool {
        let fm = FileManager.default
        let text = build(o, s)
        if text == o.text { try? fm.removeItem(atPath: Paths.specsOverlay); return false }
        try fm.createDirectory(atPath: (Paths.specsOverlay as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        try TextIO.encodeUTF16LE(text, crlf: true).write(to: URL(fileURLWithPath: Paths.specsOverlay), options: .atomic)
        return true
    }
    static func removeOverlay() { try? FileManager.default.removeItem(atPath: Paths.specsOverlay) }
}
