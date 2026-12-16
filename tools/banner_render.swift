// tools/banner_render.swift <icon.png> <out.png> <breite> <höhe> - GitHub-Banner für EM4Mac zeichnen (AppKit, Systemschrift).
// Bewusst schlicht: flache Fläche in der Launcher-Farbe, App-Symbol, Typografie, eine FMS-Statuszeile in LCD-Bernstein.
// Keine Verläufe, kein Leuchten. Aufruf: swift tools/banner_render.swift launcher/assets/em4mac-icon-512.png banner.png 1280 640
import AppKit

let a = CommandLine.arguments
guard a.count == 5, let W = Double(a[3]), let H = Double(a[4]), let icon = NSImage(contentsOfFile: a[1]) else {
    FileHandle.standardError.write("Aufruf: banner_render.swift <icon.png> <out.png> <breite> <höhe>\n".data(using: .utf8)!); exit(2)
}
func rgb(_ h: UInt32, _ al: Double = 1) -> NSColor {
    NSColor(srgbRed: Double((h >> 16) & 255) / 255, green: Double((h >> 8) & 255) / 255, blue: Double(h & 255) / 255, alpha: al)
}
let bg = rgb(0x17181C), line = rgb(0x2A2C32), white = rgb(0xF2F2F0), grey = rgb(0x9A9EA6), amber = rgb(0xF2A93B), red = rgb(0xB3262B)

let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(W), pixelsHigh: Int(H), bitsPerSample: 8, samplesPerPixel: 4,
                           hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
NSGraphicsContext.saveGraphicsState()
NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
NSGraphicsContext.current?.imageInterpolation = .high

// Fläche, oben ein schmaler Streifen Feuerwehrrot (wie der Rand des Symbols), unten eine Haarlinie
bg.setFill(); NSRect(x: 0, y: 0, width: W, height: H).fill()
red.setFill(); NSRect(x: 0, y: H - H * 0.022, width: W, height: H * 0.022).fill()

let u = H / 640                       // Maßeinheit relativ zur Höhe 640
let pad = 88 * u
let iconSize = min(H * 0.56, 360 * u)
let iconRect = NSRect(x: pad - 18 * u, y: (H - iconSize) / 2 - 6 * u, width: iconSize, height: iconSize)
icon.draw(in: iconRect, from: .zero, operation: .sourceOver, fraction: 1)

func font(_ size: Double, _ w: NSFont.Weight, mono: Bool = false) -> NSFont {
    mono ? NSFont.monospacedSystemFont(ofSize: size, weight: w) : NSFont.systemFont(ofSize: size, weight: w)
}
func draw(_ s: String, _ f: NSFont, _ c: NSColor, x: Double, y: Double, kern: Double = 0) -> NSSize {
    let at = NSAttributedString(string: s, attributes: [.font: f, .foregroundColor: c, .kern: kern])
    at.draw(at: NSPoint(x: x, y: y)); return at.size()
}

let tx = iconRect.maxX + 54 * u
let titleF = font(132 * u, .heavy)
let subF = font(34 * u, .regular)
let monoF = font(21 * u, .medium, mono: true)
let featF = font(23 * u, .regular)

// Block vertikal mittig: Titel, Untertitel, Statuszeile
let titleH = titleF.ascender - titleF.descender
let blockH = titleH + 14 * u + subF.pointSize * 1.3 + 40 * u + monoF.pointSize * 1.4
var y = (H + blockH) / 2 - titleH
_ = draw("EM4Mac", titleF, white, x: tx - 6 * u, y: y, kern: -2.5 * u)
y -= 14 * u + subF.pointSize * 1.3
_ = draw("Emergency 4 Deluxe – nativ auf dem Mac", subF, grey, x: tx, y: y)
y -= 40 * u + monoF.pointSize * 1.4

// FMS-Statuszeile: kleines Bernstein-Feld wie das Melder-Display, daneben die Funktionen
let chip = "STATUS 2"
let chipAttr = NSAttributedString(string: chip, attributes: [.font: monoF, .kern: 1.5 * u])
let cw = chipAttr.size().width + 22 * u, ch = monoF.pointSize * 1.55
let chipRect = NSRect(x: tx, y: y - 4 * u, width: cw, height: ch)
amber.setFill(); NSBezierPath(roundedRect: chipRect, xRadius: 4 * u, yRadius: 4 * u).fill()
_ = draw(chip, monoF, rgb(0x2A1C05), x: tx + 11 * u, y: y - 4 * u + (ch - monoF.pointSize * 1.2) / 2, kern: 1.5 * u)
_ = draw("Apple Silicon  ·  Mods aus EmergencyX  ·  FMS  ·  Multiplayer", featF, grey,
         x: chipRect.maxX + 20 * u, y: y - 4 * u + (ch - featF.pointSize * 1.2) / 2)

// Haarlinie unten
line.setFill(); NSRect(x: pad, y: 52 * u, width: W - 2 * pad, height: max(1, 1.5 * u)).fill()

NSGraphicsContext.restoreGraphicsState()
try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: a[2]))
