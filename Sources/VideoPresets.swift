import Foundation
import CoreGraphics

/// „Video verkleinern“: Tabelle und reine Rechnung. Kodiert wird in `VideoConverter.encode`, der Ablauf steht in `EditMenu.shrinkVideoJob`.
struct VideoPreset: Sendable, Equatable {
    let menuTitle: String
    /// Dateizusatz und Name in Meldungen.
    let label: String
    /// Obergrenze der fertigen Datei; nil = feste Bitrate nach Bildgröße.
    let maxBytes: Int?
    /// Obergrenze der kurzen Seite in Anzeigelage (Hochformat 720p = 720 × 1280).
    var maxShortSide = 2160

    // 1 MB = 1.000.000 Bytes: hält die Grenze auch bei Diensten ein, die mit 1.048.576 rechnen.
    static let all = [VideoPreset(menuTitle: "Auf 10 MB", label: "10 MB", maxBytes: 10_000_000),
                      VideoPreset(menuTitle: "Auf 25 MB", label: "25 MB", maxBytes: 25_000_000),
                      VideoPreset(menuTitle: "720p klein", label: "720p klein", maxBytes: nil, maxShortSide: 720)]
}

/// Was die Rechnung vom Original wissen muss (Größe in Anzeigelage, also nach `preferredTransform`).
struct VideoInfo: Sendable, Equatable {
    var duration: Double
    var size: CGSize
    var fps: Double
    var hasAudio: Bool
}

struct VideoEncoding: Sendable, Equatable {
    var width: Int
    var height: Int
    var fps: Double
    var videoBitrate: Int
    /// 0 = ohne Ton.
    var audioBitrate: Int
    /// Bitrate als harte Grenze statt als Mittelwert: schlechter genutzt, daher nur im zweiten Durchlauf.
    var strict = false
}

extension VideoPreset {
    /// Darunter ist auch ein kleines Bild nur noch Matsch.
    static let minVideoBitrate = 150_000
    /// Bits je Pixel und Bild, ab denen H.264 bei Bewegung noch ordentlich aussieht; sonst lieber eine Stufe kleiner.
    static let minBitsPerPixel = 0.035
    static let shortSides = [2160, 1440, 1080, 720, 540, 480, 360, 240]

    /// nil: keine brauchbare Dauer/Größe, oder für das Ziel zu lang.
    func encoding(for v: VideoInfo) -> VideoEncoding? {
        guard v.duration.isFinite, v.duration > 0, v.size.width >= 1, v.size.height >= 1 else { return nil }
        // Bildrate bleibt; nur Zeitlupen-Material (120/240) sinkt auf 60, sonst fräße es das Budget für unsichtbare Bilder.
        let fps = v.fps > 0 ? min(v.fps, 60) : 30
        func pixels(_ side: Int) -> Double { let s = Self.size(v.size, shortSide: side); return Double(s.width * s.height) }

        var side = maxShortSide, video: Int, audio = v.hasAudio ? 128_000 : 0
        if let maxBytes {
            let total = Double(maxBytes) * 8 * 0.92 / v.duration  // 8 % Reserve: Container und Schwankung des Encoders
            if v.hasAudio, total < 1_000_000 { audio = 64_000 }
            // Deckel: mehr nützt nichts und überfordert den Encoder bei Sekunden-Clips.
            video = Int(min(total, 50_000_000)) - audio
            guard video >= Self.minVideoBitrate else { return nil }
            let sides = Self.shortSides.filter { $0 <= maxShortSide }
            side = sides.first { Double(video) >= Self.minBitsPerPixel * pixels($0) * fps } ?? sides.last!
        } else {
            // 2,5 Mbit/s bei 720p, kleinere Bilder anteilig, über 30 Bilder/s das Anderthalbfache.
            video = max(300_000, Int(2_500_000 * pixels(side) / (1280 * 720) * (fps > 31 ? 1.5 : 1)))
        }
        let s = Self.size(v.size, shortSide: side)
        return VideoEncoding(width: s.width, height: s.height, fps: fps, videoBitrate: video, audioBitrate: audio)
    }

    /// Seitenverhältnis bleibt, nie größer als das Original, gerade Kanten (H.264), höchstens 4096 lang (Hardware-Encoder).
    static func size(_ s: CGSize, shortSide: Int) -> (width: Int, height: Int) {
        let scale = min(1, Double(shortSide) / min(s.width, s.height), 4096 / max(s.width, s.height))
        func even(_ x: Double) -> Int { max(2, Int((x * scale / 2 + 0.001).rounded(.down)) * 2) }
        return (even(s.width), even(s.height))
    }

    /// Bitrate für den einen zweiten Durchlauf.
    static func retryBitrate(_ bitrate: Int, target: Int, actual: Int) -> Int {
        Int(Double(bitrate) * Double(target) / Double(actual) * 0.95)
    }

    /// „10,01 MB“, aufgerundet: Knapp über dem Ziel soll nicht wie das Ziel aussehen.
    static func megabytes(_ bytes: Int) -> String {
        ((Double(bytes) / 10_000).rounded(.up) / 100).formatted(.number.precision(.fractionLength(0...2)).locale(Locale(identifier: "de_DE"))) + " MB"
    }
}

enum VideoShrinkError: LocalizedError {
    case tooLong(String), protected
    var errorDescription: String? {
        switch self {
        case .tooLong(let label): "Das Video ist zu lang für \(label). Kürze es vorher oder nimm eine andere Stufe."
        case .protected: "Das Video ist kopiergeschützt."
        }
    }
}
