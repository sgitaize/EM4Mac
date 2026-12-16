// Assets.swift - Titelmusik aus dem installierten Spiel konvertieren (ffmpeg) und abspielen. Bilder aus Spiel/Mod nutzt der Launcher nicht.
import Foundation
import AppKit
import AVFoundation

enum AssetFiles {
    static var music: String { Paths.assets + "/maintheme.m4a" }

    /// Konvertiert fehlende Dateien. Ohne ffmpeg oder Quelle wird still uebersprungen. Blockiert (Hintergrund-Thread).
    static func prepare() {
        let fm = FileManager.default
        try? fm.createDirectory(atPath: Paths.assets, withIntermediateDirectories: true)
        // fertige Kopien aus dem Bundle (portable App: make_app.sh mit EM4_PORTABLE=1), dann ffmpeg
        if let res = Bundle.main.resourcePath {
            for dst in [music] where !fm.fileExists(atPath: dst) {
                let src = res + "/launcher-assets/" + (dst as NSString).lastPathComponent
                if fm.fileExists(atPath: src) { try? fm.copyItem(atPath: src, toPath: dst) }
            }
        }
        guard let ff = Paths.ffmpeg else { return }
        let jobs: [(src: String, dst: String, args: [String])] = [
            (Paths.game + "/Data/Audio/Soundtracks/01_maintheme.ogg", music, ["-c:a", "aac", "-b:a", "160k", "-vn"]),
        ]
        for j in jobs where !fm.fileExists(atPath: j.dst) && fm.fileExists(atPath: j.src) {
            let ext = (j.dst as NSString).pathExtension
            let tmp = (j.dst as NSString).deletingPathExtension + ".tmp." + ext
            try? fm.removeItem(atPath: tmp)
            let p = Process()
            p.executableURL = URL(fileURLWithPath: ff)
            p.arguments = ["-v", "error", "-y", "-i", j.src] + j.args + [tmp]
            p.standardOutput = FileHandle.nullDevice; p.standardError = FileHandle.nullDevice; p.standardInput = FileHandle.nullDevice
            do { try p.run(); p.waitUntilExit() } catch { continue }
            if p.terminationStatus == 0 { try? fm.moveItem(atPath: tmp, toPath: j.dst) } else { try? fm.removeItem(atPath: tmp) }
        }
    }
}

/// Titelmusik. Mit EM4_LAUNCHER_MUTE=1 wird nie ein Player angelegt (kein Ton).
@MainActor
final class MusicPlayer {
    private var player: AVAudioPlayer?
    let forcedMute = mutedByEnv()
    var volume: Double = 0.6 { didSet { apply() } }
    var muted = false { didSet { apply() } }
    private var wanted = false

    func play() {
        wanted = true
        guard !forcedMute, player == nil, FileManager.default.fileExists(atPath: AssetFiles.music) else { return }
        guard let p = try? AVAudioPlayer(contentsOf: URL(fileURLWithPath: AssetFiles.music)) else { return }
        p.numberOfLoops = -1
        player = p
        apply()
    }
    func stop() { wanted = false; player?.stop(); player = nil }
    private func apply() {
        guard let p = player else { return }
        p.volume = muted ? 0 : Float(volume)
        if wanted && !p.isPlaying { p.play() }
    }
}
