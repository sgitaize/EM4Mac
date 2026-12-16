// MPConfig.swift - Multiplayer: Konfig-Code (Einsatzregler als kurzer Code) und byte-gleiche MP-Einsatzdatei.
// Das Spiel trennt mit ID_MULTIPLAYER_CONTENTMISMATCH, wenn Mods/<Mod>/Specs/fp_params_endless_mp.xml bei Host und Mitspieler
// auch nur um ein Byte abweicht (docs/MP-KONFIG.md). Darum gilt: gleiche Mod-Dateien + gleicher Code => byte-gleiche Datei.
import Foundation
import CryptoKit

/// Alles, was Code und Datei bestimmt: Mod-Kennung, Mod-Version, Einsatzliste (Einzelspieler-Datei), MP-Original.
struct MPContext {
    var folder: String
    var version: String?
    var sp: SpecsOriginal            // fp_params_endless.xml: Einsatzliste der Regler (Index = sortierter Name)
    var mp: SpecsOriginal            // fp_params_endless_mp.xml (Text)
    var mpOriginalBytes: Data        // Original-Bytes der MP-Datei (fuer den Pruefwert bei Standard)

    /// Aus dem Spielordner-Layout: <game>/Mods/<folder>/{e4mod.info, Specs/...}
    static func load(modDir: String) -> MPContext? {
        let folder = (modDir as NSString).lastPathComponent
        guard let prof = Mods.profile(for: folder), let spRel = prof.specsRel, let mpRel = prof.specsMPRel,
              let sp = Specs.loadOriginal(path: modDir + "/" + spRel),
              let mp = Specs.loadOriginal(path: modDir + "/" + mpRel),
              let bytes = FileManager.default.contents(atPath: modDir + "/" + mpRel) else { return nil }
        return MPContext(folder: folder, version: Mods.readInfo(path: modDir).version, sp: sp, mp: mp, mpOriginalBytes: bytes)
    }
    /// Aus der aktiven Mod des Launchers (nil: Mod ohne Profil oder ohne _mp-Datei)
    static func active(_ m: ResolvedMod, sp: SpecsOriginal?) -> MPContext? {
        guard let sp = sp, let rel = m.specsMPRel,
              let mp = Specs.loadOriginal(path: Paths.game + "/" + rel),
              let bytes = FileManager.default.contents(atPath: Paths.game + "/" + rel) else { return nil }
        return MPContext(folder: m.folder, version: m.version, sp: sp, mp: mp, mpOriginalBytes: bytes)
    }
}

enum MPConfig {
    enum DecodeError: LocalizedError {
        case empty, typo, otherFormat, otherMod(String?), otherVersion
        var errorDescription: String? {
            switch self {
            case .empty: return "Bitte einen Code eingeben."
            case .typo: return "Der Code ist ungültig, vermutlich ein Tippfehler (Prüfsumme stimmt nicht)."
            case .otherFormat: return "Der Code stammt aus einer anderen Launcher-Version."
            case .otherMod(let n): return "Der Code gehört zu einer anderen Mod\(n.map { " (\($0))" } ?? "")."
            case .otherVersion: return "Der Code gehört zu einer anderen Version dieser Mod. Beide Spieler brauchen dieselbe Mod-Version."
            }
        }
    }

    // MARK: Raster (wie die Regler der Oberflaeche)
    static let formatVersion = 1
    static let globalSteps = 20.0, globalMax = 4.0     // Regler Haeufigkeit: 0...4 in 0,05
    static let freqSteps = 20.0, freqMax = 3.0         // Regler je Einsatzart: 0...3 in 0,05
    static let globalDefaultIdx = 20, freqDefaultIdx = 20, intensityDefault = 50

    static func globalIdx(_ v: Double) -> Int { Int((min(globalMax, max(0, v)) * globalSteps).rounded()) }
    static func freqIdx(_ v: Double) -> Int { Int((min(freqMax, max(0, v)) * freqSteps).rounded()) }
    static func intensityIdx(_ v: Double) -> Int { Int(min(100, max(0, v)).rounded()) }

    static func sortedEvents(_ sp: SpecsOriginal) -> [EventSpec] { sp.events.sorted { $0.name < $1.name } }

    /// Einstellungen auf das Raster bringen, nur Einsatzarten der Einzelspieler-Liste, alle gesetzt. Nur davon haengt Code und Datei ab.
    static func normalize(_ s: SpecsSettings, _ sp: SpecsOriginal) -> SpecsSettings {
        var r = SpecsSettings()
        for e in sortedEvents(sp) {
            r.enabled[e.name] = s.enabled[e.name] ?? e.enabled
            r.freqFactor[e.name] = Double(freqIdx(s.freqFactor[e.name] ?? 1)) / freqSteps
        }
        r.globalMul = Double(globalIdx(s.globalMul)) / globalSteps
        r.intensity = Double(intensityIdx(s.intensity))
        return r
    }

    // MARK: Pruefsumme, Kennungen
    static func crc16(_ bytes: [UInt8]) -> UInt16 {
        var c: UInt16 = 0xFFFF
        for b in bytes {
            c ^= UInt16(b) << 8
            for _ in 0..<8 { c = (c & 0x8000) != 0 ? (c << 1) ^ 0x1021 : c << 1 }
        }
        return c
    }
    static func modHash(_ folder: String) -> Int { Int(crc16(Array(("mod:" + folder.lowercased()).utf8))) & 0x3FF }   // 10 Bit
    static func versionHash(_ v: String?) -> Int { Int(crc16(Array(("ver:" + (v ?? "")).utf8))) & 0xFF }              // 8 Bit

    // MARK: Bits
    private struct BitWriter {
        var bits: [UInt8] = []
        mutating func put(_ v: Int, _ n: Int) { for i in stride(from: n - 1, through: 0, by: -1) { bits.append(UInt8((v >> i) & 1)) } }
        var bytes: [UInt8] { stride(from: 0, to: bits.count, by: 8).map { i in
            var b: UInt8 = 0; for k in 0..<8 { b = b << 1 | (i + k < bits.count ? bits[i + k] : 0) }; return b } }
    }
    private struct BitReader {
        let bits: [UInt8]; var pos = 0
        mutating func get(_ n: Int) -> Int? {
            guard pos + n <= bits.count else { return nil }
            var v = 0; for _ in 0..<n { v = v << 1 | Int(bits[pos]); pos += 1 }; return v
        }
    }

    // MARK: Crockford-Base32
    static let alphabet = Array("0123456789ABCDEFGHJKMNPQRSTVWXYZ")

    static func base32(_ bits: [UInt8]) -> String {
        var out = ""
        for i in stride(from: 0, to: bits.count, by: 5) {
            var v = 0; for k in 0..<5 { v = v << 1 | Int(i + k < bits.count ? bits[i + k] : 0) }
            out.append(alphabet[v])
        }
        return out
    }
    static func group(_ s: String, _ n: Int = 4) -> String {
        stride(from: 0, to: s.count, by: n).map { i in String(s.dropFirst(i).prefix(n)) }.joined(separator: "-")
    }
    /// Tolerant: Gross/Klein, O->0, I/L->1, Leerzeichen und Striche egal. nil bei unbekanntem Zeichen.
    static func unbase32(_ s: String) -> [UInt8]? {
        var bits: [UInt8] = []
        for ch in s.uppercased() {
            if ch == "-" || ch == " " || ch == "_" || ch == "\t" || ch == "\n" || ch == "\r" { continue }
            let c: Character = ch == "O" ? "0" : (ch == "I" || ch == "L") ? "1" : ch
            guard let v = alphabet.firstIndex(of: c) else { return nil }
            for i in stride(from: 4, through: 0, by: -1) { bits.append(UInt8((v >> i) & 1)) }
        }
        return bits
    }

    // MARK: Code
    static func encode(_ ctx: MPContext, _ settings: SpecsSettings) -> String {
        let ev = sortedEvents(ctx.sp)
        let s = normalize(settings, ctx.sp)
        var w = BitWriter()
        w.put(formatVersion, 4); w.put(modHash(ctx.folder), 10); w.put(versionHash(ctx.version), 8)
        let g = globalIdx(s.globalMul), i = intensityIdx(s.intensity)
        w.put(g != globalDefaultIdx ? 1 : 0, 1); if g != globalDefaultIdx { w.put(g, 7) }
        w.put(i != intensityDefault ? 1 : 0, 1); if i != intensityDefault { w.put(i, 7) }
        let tog = ev.map { (s.enabled[$0.name] ?? $0.enabled) != $0.enabled }
        w.put(tog.contains(true) ? 1 : 0, 1); if tog.contains(true) { for t in tog { w.put(t ? 1 : 0, 1) } }
        let fr = ev.map { freqIdx(s.freqFactor[$0.name] ?? 1) }
        let fch = fr.map { $0 != freqDefaultIdx }
        w.put(fch.contains(true) ? 1 : 0, 1)
        if fch.contains(true) { for c in fch { w.put(c ? 1 : 0, 1) }; for (k, c) in fch.enumerated() where c { w.put(fr[k], 6) } }
        w.put(Int(crc16(w.bytes)), 16)
        return group(base32(w.bits))
    }

    static func decode(_ ctx: MPContext, _ code: String) throws -> SpecsSettings {
        guard code.contains(where: { !$0.isWhitespace && $0 != "-" }) else { throw DecodeError.empty }
        guard let bits = unbase32(code) else { throw DecodeError.typo }
        var r = BitReader(bits: bits)
        let ev = sortedEvents(ctx.sp)
        guard let fv = r.get(4), let mh = r.get(10), let vh = r.get(8) else { throw DecodeError.typo }
        var g = globalDefaultIdx, i = intensityDefault
        var tog = [Bool](repeating: false, count: ev.count)
        var fr = [Int](repeating: freqDefaultIdx, count: ev.count)
        guard let hg = r.get(1) else { throw DecodeError.typo }
        if hg == 1 { guard let v = r.get(7) else { throw DecodeError.typo }; g = v }
        guard let hi = r.get(1) else { throw DecodeError.typo }
        if hi == 1 { guard let v = r.get(7) else { throw DecodeError.typo }; i = v }
        guard let ht = r.get(1) else { throw DecodeError.typo }
        if ht == 1 { for k in 0..<ev.count { guard let b = r.get(1) else { throw DecodeError.typo }; tog[k] = b == 1 } }
        guard let hf = r.get(1) else { throw DecodeError.typo }
        if hf == 1 {
            var ch = [Bool](); for _ in 0..<ev.count { guard let b = r.get(1) else { throw DecodeError.typo }; ch.append(b == 1) }
            for k in 0..<ev.count where ch[k] { guard let v = r.get(6) else { throw DecodeError.typo }; fr[k] = v }
        }
        let used = r.pos
        guard let crc = r.get(16) else { throw DecodeError.typo }
        var w = BitWriter(); w.bits = Array(bits.prefix(used))
        let rest = bits.count - r.pos
        guard Int(crc16(w.bytes)) == crc, rest >= 0, rest < 5, !bits.suffix(rest).contains(1) else { throw DecodeError.typo }
        guard fv == formatVersion else { throw DecodeError.otherFormat }
        guard mh == modHash(ctx.folder) else {
            let known = Mods.profiles.first { modHash($0.key) == mh }?.value.title
            throw DecodeError.otherMod(known)
        }
        guard vh == versionHash(ctx.version) else { throw DecodeError.otherVersion }
        guard g <= 80, i <= 100, !fr.contains(where: { $0 > 60 }) else { throw DecodeError.typo }
        var s = Specs.defaults(ctx.sp)
        for (k, e) in ev.enumerated() {
            s.enabled[e.name] = tog[k] ? !e.enabled : e.enabled
            s.freqFactor[e.name] = Double(fr[k]) / freqSteps
        }
        s.globalMul = Double(g) / globalSteps
        s.intensity = Double(i)
        return s
    }

    // MARK: MP-Datei
    struct MPFile {
        var overlay: Data?       // nil = Original unveraendert verwenden (kein Overlay)
        var fingerprint: String  // "ABCD-EFGH", SHA-256 der Bytes, die das Spiel tatsaechlich liest
    }
    static func fingerprint(_ d: Data) -> String {
        let h = Array(SHA256.hash(data: d).prefix(5))
        var w = BitWriter(); for b in h { w.put(Int(b), 8) }
        return group(base32(w.bits))
    }
    /// Nur von (Original-Bytes, normalisierten Einstellungen) abhaengig: kein Zeitstempel, Zahlen mit festem Format (XMLPatch.fmt, "%.3f" ohne Locale).
    static func mpFile(_ ctx: MPContext, _ settings: SpecsSettings) -> MPFile {
        var s = normalize(settings, ctx.sp)
        // Ein/Aus nur anfassen, wenn der Regler vom Standard der Einzelspieler-Datei abweicht; sonst gilt der Standard der MP-Datei
        // (die beiden Dateien haben unterschiedliche Standardwerte und Einsatzlisten).
        for e in ctx.sp.events where s.enabled[e.name] == e.enabled { s.enabled[e.name] = nil }
        let text = Specs.build(ctx.mp, s)
        if text == ctx.mp.text { return MPFile(overlay: nil, fingerprint: fingerprint(ctx.mpOriginalBytes)) }
        let d = TextIO.encodeUTF16LE(text, crlf: true)
        return MPFile(overlay: d, fingerprint: fingerprint(d))
    }

    /// Overlay der aktiven Mod schreiben bzw. entfernen (Standard => entfernen). Rueckgabe: true = Overlay geschrieben.
    @discardableResult
    static func writeOverlay(_ ctx: MPContext, _ settings: SpecsSettings?) -> Bool {
        let path = Paths.specsMPOverlay
        guard !path.isEmpty else { return false }
        let fm = FileManager.default
        guard let settings = settings, let d = mpFile(ctx, settings).overlay else { try? fm.removeItem(atPath: path); return false }
        do {
            try fm.createDirectory(atPath: (path as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
            try d.write(to: URL(fileURLWithPath: path), options: .atomic)
            return true
        } catch { return false }
    }
    static func removeOverlay() { let p = Paths.specsMPOverlay; if !p.isEmpty { try? FileManager.default.removeItem(atPath: p) } }

    // MARK: CLI (--mpcode-test <modordner> encode <settings.json> | decode <code> | apply <code> <out> | mpfile <settings.json> <out>)
    static func settingsFromJSON(_ path: String, _ sp: SpecsOriginal) -> SpecsSettings? {
        guard let d = FileManager.default.contents(atPath: path), var j = try? JSONSerialization.jsonObject(with: d) as? [String: Any] else { return nil }
        if let e = j["einsaetze"] as? [String: Any] { j = e }
        var s = Specs.defaults(sp)
        for (k, v) in (j["enabled"] as? [String: Any]) ?? [:] { if let b = v as? Bool { s.enabled[k] = b } }
        for (k, v) in (j["freqFactor"] as? [String: Any]) ?? [:] { if let n = v as? Double { s.freqFactor[k] = n } }
        if let n = j["globalMul"] as? Double { s.globalMul = n }
        if let n = j["intensity"] as? Double { s.intensity = n }
        return s
    }
    static func cli(_ args: [String]) -> Never {
        let out = { (s: String) in FileHandle.standardOutput.write(Data((s + "\n").utf8)) }
        guard let i = args.firstIndex(of: "--mpcode-test"), i + 3 < args.count else {
            out("launcher --mpcode-test <modordner> encode <settings.json> | decode <code> | apply <code> <out> | mpfile <settings.json> <out>"); exit(2)
        }
        let dir = args[i + 1], cmd = args[i + 2], arg = args[i + 3]
        guard let ctx = MPContext.load(modDir: dir) else { out("FEHLER: Mod ohne Profil oder ohne Einsatz-/_mp-Datei: \(dir)"); exit(2) }
        switch cmd {
        case "encode":
            guard let s = settingsFromJSON(arg, ctx.sp) else { out("FEHLER: Einstellungen nicht lesbar: \(arg)"); exit(2) }
            out(encode(ctx, s)); exit(0)
        case "decode":
            do {
                let s = try decode(ctx, arg), n = normalize(s, ctx.sp), d = Specs.defaults(ctx.sp)
                out("Mod \(ctx.folder) Version \(ctx.version ?? "?")")
                out("globalMul \(n.globalMul) intensity \(Int(n.intensity))")
                for e in sortedEvents(ctx.sp) {
                    let en = n.enabled[e.name] ?? e.enabled, f = n.freqFactor[e.name] ?? 1
                    if en != (d.enabled[e.name] ?? e.enabled) || abs(f - 1) > 1e-9 { out("  \(e.name): aktiv \(en) faktor \(f)") }
                }
                out("Code neu: \(encode(ctx, s))"); exit(0)
            } catch { out("FEHLER: \(error.localizedDescription)"); exit(1) }
        case "apply":   // wie "Code eingeben" beim Mitspieler: Code -> Einstellungen -> MP-Datei (Overlay oder keins)
            guard i + 4 < args.count else { out("FEHLER: apply <code> <out>"); exit(2) }
            do {
                let f = mpFile(ctx, try decode(ctx, arg))
                if let d = f.overlay { try? d.write(to: URL(fileURLWithPath: args[i + 4])); out("Overlay geschrieben, Prüfwert \(f.fingerprint)") }
                else { try? FileManager.default.removeItem(atPath: args[i + 4]); out("Standard: kein Overlay, Prüfwert \(f.fingerprint)") }
                exit(0)
            } catch { out("FEHLER: \(error.localizedDescription)"); exit(1) }
        case "mpfile":
            guard i + 4 < args.count, let s = settingsFromJSON(arg, ctx.sp) else { out("FEHLER: mpfile <settings.json> <out>"); exit(2) }
            let f = mpFile(ctx, s)
            if let d = f.overlay { try? d.write(to: URL(fileURLWithPath: args[i + 4])); out("Overlay geschrieben, Prüfwert \(f.fingerprint)") }
            else { try? FileManager.default.removeItem(atPath: args[i + 4]); out("Standard: kein Overlay, Prüfwert \(f.fingerprint)") }
            exit(0)
        default: out("FEHLER: unbekannter Befehl \(cmd)"); exit(2)
        }
    }
}
