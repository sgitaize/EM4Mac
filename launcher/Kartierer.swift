import Foundation
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers

/// Kartierer (docs/FMS-KARTE.md, Stufe 6): das Spiel fotografiert seine Freispiel-Karte senkrecht von oben in Kacheln
/// (src/fix_kartierer.c, EM4_KARTIERER=<ordner>), der Launcher setzt daraus das Luftbild zusammen:
///   <EM4_USER>/fms-karten/<mod>_<karte>-luftbild-2048.jpg   Übersicht (die FMS-Seite lädt sie zuerst)
///   <EM4_USER>/fms-karten/<mod>_<karte>-luftbild/           Kachel-Pyramide: info.json, <z>/<x>_<y>.jpg (512 px,
///                                                           Stufe z = 512·2^z px über die ganze Karte, x nach rechts, y nach unten)
/// Ausrichtung wie die Minimap: rechts = +x, oben = +y.
enum Kartierer {
    static let tile = 512
    static let overview = 2048

    /// Auflösungsstufen: Kamerahöhe im Spiel und Kantenlänge des Luftbilds
    enum Quality: String, CaseIterable, Identifiable {
        case standard, fein, sehrFein
        var id: String { rawValue }
        var height: Int { switch self { case .standard: 10000; case .fein: 5000; case .sehrFein: 2400 } }
        var size: Int { switch self { case .standard: 4096; case .fein: 8192; case .sehrFein: 16384 } }
        var label: String { switch self { case .standard: "Standard (4096 px)"; case .fein: "Fein (8192 px)"; case .sehrFein: "Sehr fein (16384 px)" } }
        var duration: String { switch self { case .standard: "etwa 1 Minute"; case .fein: "etwa 3 Minuten"; case .sehrFein: "etwa 10 Minuten" } }
    }

    /// Dateiname-Basis wie beim Minimap-Cache: "BFEMP/freeplay" -> "BFEMP_freeplay"
    static func base(_ key: String) -> String { key.replacingOccurrences(of: "/", with: "_") }
    static func tilesDir(cacheDir: String, key: String) -> String { cacheDir + "/" + base(key) + "-kacheln" }
    static func overviewPath(cacheDir: String, key: String) -> String { cacheDir + "/" + base(key) + "-luftbild-2048.jpg" }
    static func pyramidDir(cacheDir: String, key: String) -> String { cacheDir + "/" + base(key) + "-luftbild" }

    struct PyramidInfo: Codable { var groesse: Int; var kachel: Int; var stufen: Int; var qualitaet: String? }
    static func pyramidInfo(cacheDir: String, key: String) -> PyramidInfo? {
        guard let d = FileManager.default.contents(atPath: pyramidDir(cacheDir: cacheDir, key: key) + "/info.json") else { return nil }
        return try? JSONDecoder().decode(PyramidInfo.self, from: d)
    }

    /// Startskript: Videos überspringen, Hauptmenü (bei Mods das zweite „Loading gamma ramp“), Endlosspiel per Konsole.
    /// Kein Ladebildschirm (cover), der läge sonst auf den Kacheln; Eingabe gesperrt, das Spiel beendet sich selbst.
    /// map: Kartenname ohne .e4m ("freeplay", "multiplayer", "m07"); der Konsolenbefehl "freeplay <datei>.e4m" lädt jede Karte
    /// aus mod:Maps/ als Endlosspiel (Em4.exe 0x618900 -> 0x633980: Argument mit Punkt = Dateiname) – auch die Mehrspielerkarte.
    static func script(mod: Bool, map: String = "freeplay") -> String {
        let cmd = map == "freeplay" ? "console freeplay" : "console freeplay \(map).e4m"
        var s = """
        # Kartierer (Launcher „Luftbild erstellen“): Endlosspiel laden, src/fix_kartierer.c fliegt die Karte ab und beendet das Spiel
        lockinput on
        onfail abort
        keyuntil 01 1500 Loading gamma ramp 900000

        """
        if mod {
            s += """
            waitlog Loading gamma ramp 600000
            wait 1500
            try 3 60000 Loading parameters for event
            poke8 B89704 1
            \(cmd)
            end

            """
        } else {
            s += "wait 1500\n\(cmd)\n"
        }
        return s
    }

    struct Tile { let file: String; let x, y, z, ground: Double }
    struct Plan { var half = 16384.0; var nx = 0, ny = 0; var spanX = 0.679, spanY = 0.912; var tiles: [Tile] = []; var done = false }

    /// kacheln.txt lesen (Kopf: half, raster nx ny; je Kachel: datei x y kamera_z boden; Ende: fertig)
    static func readPlan(_ dir: String) -> Plan? {
        guard let t = try? String(contentsOfFile: dir + "/kacheln.txt", encoding: .utf8) else { return nil }
        var p = Plan()
        for line in t.split(whereSeparator: \.isNewline) {
            let f = line.split(separator: " ").map(String.init)
            guard let k = f.first, !k.hasPrefix("#") else { continue }
            switch k {
            case "half": p.half = Double(f[safe: 1] ?? "") ?? p.half
            case "raster": p.nx = Int(f[safe: 1] ?? "") ?? 0; p.ny = Int(f[safe: 2] ?? "") ?? 0
            case "fertig": p.done = true
            default:
                if f.count >= 5, let x = Double(f[1]), let y = Double(f[2]), let z = Double(f[3]), let g = Double(f[4]) {
                    p.tiles.append(Tile(file: k, x: x, y: y, z: z, ground: g))
                }
            }
        }
        return p
    }

    /// PPM (P6, 8 bit) als CGImage
    static func loadPPM(_ path: String) -> CGImage? {
        guard let d = FileManager.default.contents(atPath: path), d.count > 16 else { return nil }
        var fields: [String] = [], i = 0, cur = ""
        while fields.count < 4, i < d.count {
            let c = d[i]; i += 1
            if c == 35 { while i < d.count, d[i] != 10 { i += 1 }; continue }        // Kommentar
            if c == 32 || c == 10 || c == 13 || c == 9 { if !cur.isEmpty { fields.append(cur); cur = "" } } else { cur.append(Character(UnicodeScalar(c))) }
        }
        guard fields.count == 4, fields[0] == "P6", let w = Int(fields[1]), let h = Int(fields[2]), fields[3] == "255",
              d.count - i >= w * h * 3, let prov = CGDataProvider(data: d.subdata(in: i..<(i + w * h * 3)) as CFData) else { return nil }
        return CGImage(width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 24, bytesPerRow: w * 3,
                       space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue),
                       provider: prov, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    }

    static func loadJPEG(_ path: String) -> CGImage? {
        guard let src = CGImageSourceCreateWithURL(URL(fileURLWithPath: path) as CFURL, nil) else { return nil }
        return CGImageSourceCreateImageAtIndex(src, 0, nil)
    }

    /// Aufnahme einer Kachel: schon umgewandelt (.jpg) oder noch das PPM des Spiels
    static func loadShot(_ dir: String, _ file: String) -> CGImage? {
        let jpg = dir + "/" + (file as NSString).deletingPathExtension + ".jpg"
        return loadJPEG(jpg) ?? loadPPM(dir + "/" + file)
    }

    /// Fertige Aufnahmen (PPM, 4–17 MB je Stück) in JPEG umwandeln und das PPM löschen – während des Abflugs, damit die
    /// feinste Stufe (~700 Aufnahmen) nicht Gigabytes belegt. Die zuletzt gelistete Kachel schreibt das Spiel evtl. noch
    /// (Aufnahme beim nächsten Bild), außer die Liste ist fertig. Gibt die Zahl der umgewandelten zurück.
    @discardableResult
    static func convertShots(_ dir: String) -> Int {
        guard let p = readPlan(dir) else { return 0 }
        let fm = FileManager.default
        var n = 0
        for (i, t) in p.tiles.enumerated() where p.done || i < p.tiles.count - 1 {
            let ppm = dir + "/" + t.file, jpg = dir + "/" + (t.file as NSString).deletingPathExtension + ".jpg"
            guard fm.fileExists(atPath: ppm), let img = loadPPM(ppm) else { continue }
            if writeJPEG(img, jpg, quality: 0.93) { try? fm.removeItem(atPath: ppm); n += 1 }
        }
        return n
    }

    /// Luftbild zusammensetzen (Größe size, Zweierpotenz ≥ 2048): je Kachel nur ihre Rasterzelle (die Mitte des Fotos,
    /// wenig Schräglage), umgerechnet über Kamerahöhe über Boden. Streifenweise (2048 Zeilen), so bleibt der Speicher auch
    /// bei 16384 px klein; daraus die Pyramide und die Übersicht. Fehler -> Text, sonst nil.
    static func stitch(dir: String, cacheDir: String, key: String, size S: Int, quality: String? = nil,
                       progress: ((String) -> Void)? = nil) -> String? {
        guard let p = readPlan(dir) else { return "keine Kachelliste in \(dir)" }
        guard p.done, p.nx > 0, p.ny > 0, p.tiles.count == p.nx * p.ny else { return "Kacheln unvollständig (\(p.tiles.count) von \(p.nx * p.ny))" }
        guard S >= overview, S & (S - 1) == 0 else { return "ungültige Größe \(S)" }
        convertShots(dir)
        let fm = FileManager.default
        let out = pyramidDir(cacheDir: cacheDir, key: key), tmp = out + ".neu"
        try? fm.removeItem(atPath: tmp)
        let zmax = Int(log2(Double(S / tile)).rounded())
        do { for z in 0...zmax { try fm.createDirectory(atPath: tmp + "/\(z)", withIntermediateDirectories: true) } }
        catch { return "Ordner nicht anlegbar: \(error.localizedDescription)" }

        let s = Double(S) / (2 * p.half)
        let cw = 2 * p.half / Double(p.nx), ch = 2 * p.half / Double(p.ny)
        let stripH = min(S, 2048), n = S / tile
        for strip in 0..<(S / stripH) {
            progress?("Luftbild wird zusammengesetzt (\(strip * 100 / (S / stripH)) %) …")
            let r0 = strip * stripH, r1 = r0 + stripH                     // Bildzeilen von oben
            let yLo = Double(S - r1), yHi = Double(S - r0)                // dieselben in CG-Koordinaten (oben = +y) des Ganzen
            guard let ctx = CGContext(data: nil, width: S, height: stripH, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return "kein Speicher für \(S)×\(stripH)" }
            ctx.setFillColor(CGColor(red: 0.04, green: 0.06, blue: 0.09, alpha: 1)); ctx.fill(CGRect(x: 0, y: 0, width: S, height: stripH))
            ctx.interpolationQuality = .high
            ctx.translateBy(x: 0, y: -yLo)
            for t in p.tiles {
                let c = ((t.y + p.half) / ch).rounded(.down)
                let cy0 = c * ch * s, cy1 = (c + 1) * ch * s
                guard cy1 > yLo - 2, cy0 < yHi + 2 else { continue }       // Zelle liegt nicht in diesem Streifen
                guard let img = loadShot(dir, t.file) else { return "Kachel \(t.file) unlesbar" }
                let w = Double(img.width), h = Double(img.height), above = max(100, t.z - t.ground)
                let vx = p.spanX * above, vy = p.spanY * above           // Weltstrecke über die Bildhöhe (x) bzw. -breite (y)
                let r = ((t.x + p.half) / cw).rounded(.down)
                let cell = CGRect(x: (r * cw) * s, y: cy0, width: cw * s, height: cy1 - cy0).insetBy(dx: -1, dy: -1)
                // Bild (u nach rechts, v nach oben) -> Welt: oben = +x, links = +y
                let tf = CGAffineTransform(a: 0, b: -vy * s / w, c: vx * s / h, d: 0,
                                           tx: (t.x + p.half - vx / 2) * s, ty: (t.y + p.half + vy / 2) * s)
                ctx.saveGState(); ctx.clip(to: cell); ctx.concatenate(tf)
                ctx.draw(img, in: CGRect(x: 0, y: 0, width: w, height: h))
                ctx.restoreGState()
            }
            guard let img = ctx.makeImage() else { return "Bild nicht erzeugt" }
            // in 512er Kacheln der feinsten Stufe schneiden (makeImage: Zeile 0 = oben)
            for ty in 0..<(stripH / tile) {
                for tx in 0..<n {
                    guard let part = img.cropping(to: CGRect(x: tx * tile, y: ty * tile, width: tile, height: tile)),
                          writeJPEG(part, tmp + "/\(zmax)/\(tx)_\(r0 / tile + ty).jpg", quality: 0.85) else { return "Kachel nicht schreibbar" }
                }
            }
        }
        // gröbere Stufen aus je 4 Kacheln der feineren
        progress?("Zoomstufen werden berechnet …")
        for z in stride(from: zmax - 1, through: 0, by: -1) {
            let m = 1 << z
            for ty in 0..<m {
                for tx in 0..<m {
                    guard let ctx = CGContext(data: nil, width: tile, height: tile, bitsPerComponent: 8, bytesPerRow: 0,
                                              space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return "kein Speicher" }
                    ctx.interpolationQuality = .high
                    for dy in 0..<2 { for dx in 0..<2 {
                        guard let ch = loadJPEG(tmp + "/\(z + 1)/\(2 * tx + dx)_\(2 * ty + dy).jpg") else { continue }
                        ctx.draw(ch, in: CGRect(x: dx * tile / 2, y: (1 - dy) * tile / 2, width: tile / 2, height: tile / 2))
                    } }
                    guard let img = ctx.makeImage(), writeJPEG(img, tmp + "/\(z)/\(tx)_\(ty).jpg", quality: 0.85) else { return "Kachel nicht schreibbar" }
                }
            }
        }
        // Übersicht 2048 aus Stufe 2 (4×4 Kacheln)
        let zo = Int(log2(Double(overview / tile)).rounded()), mo = 1 << zo
        guard let oc = CGContext(data: nil, width: overview, height: overview, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                 bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return "kein Speicher" }
        for ty in 0..<mo { for tx in 0..<mo {
            if let t = loadJPEG(tmp + "/\(zo)/\(tx)_\(ty).jpg") { oc.draw(t, in: CGRect(x: tx * tile, y: (mo - 1 - ty) * tile, width: tile, height: tile)) }
        } }
        let info = PyramidInfo(groesse: S, kachel: tile, stufen: zmax + 1, qualitaet: quality)
        guard let ji = try? JSONEncoder().encode(info), (try? ji.write(to: URL(fileURLWithPath: tmp + "/info.json"))) != nil else { return "info.json nicht schreibbar" }
        // austauschen: erst die Pyramide, dann die Übersicht (ihr Zeitstempel ist der Stand, den die Seite sieht)
        try? fm.removeItem(atPath: out)
        do { try fm.moveItem(atPath: tmp, toPath: out) } catch { return "Luftbild nicht ablegbar: \(error.localizedDescription)" }
        guard let ov = oc.makeImage(), writeJPEG(ov, overviewPath(cacheDir: cacheDir, key: key), quality: 0.85) else { return "Übersicht nicht schreibbar" }
        try? fm.removeItem(atPath: cacheDir + "/" + base(key) + "-luftbild.jpg")   // alte Einzeldatei (bis 20.12.)
        return nil
    }

    static func writeJPEG(_ img: CGImage, _ path: String, quality: Double = 0.85) -> Bool {
        let tmp = path + ".tmp"
        guard let dst = CGImageDestinationCreateWithURL(URL(fileURLWithPath: tmp) as CFURL, UTType.jpeg.identifier as CFString, 1, nil) else { return false }
        CGImageDestinationAddImage(dst, img, [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
        guard CGImageDestinationFinalize(dst) else { return false }
        try? FileManager.default.removeItem(atPath: path)
        return (try? FileManager.default.moveItem(atPath: tmp, toPath: path)) != nil
    }
}

private extension Array {
    subscript(safe i: Int) -> Element? { indices.contains(i) ? self[i] : nil }
}
