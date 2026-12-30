import AVFoundation

/// Gewählter Ausschnitt in Sekunden, immer innerhalb der Datei und nie kürzer als `minimum`.
struct TrimSelection: Equatable {
    let duration: Double
    private(set) var start = 0.0
    private(set) var end: Double

    /// nil: Dauer unbekannt, unendlich oder 0.
    init?(duration: Double) {
        guard duration.isFinite, duration > 0 else { return nil }
        self.duration = duration
        end = duration
    }

    /// Dateien unter 0,1 s lassen sich nicht weiter kürzen.
    var minimum: Double { min(0.1, duration) }
    var length: Double { end - start }
    var isFull: Bool { start == 0 && end == duration }

    mutating func moveStart(to t: Double) { if t.isFinite { start = max(0, min(t, end - minimum)) } }
    mutating func moveEnd(to t: Double) { if t.isFinite { end = min(duration, max(t, start + minimum)) } }

    /// Darf hier weiter abgespielt werden?
    func plays(at t: Double) -> Bool { t >= start && t < end }
    /// Wo „Abspielen“ beginnt: an der Marke, außerhalb des Ausschnitts und an seinem Ende von vorn.
    func playStart(from t: Double) -> Double { t >= start && t < end - 0.05 ? t : start }

    var range: CMTimeRange { CMTimeRange(start: Self.time(start), end: Self.time(end)) }
    static func time(_ s: Double) -> CMTime { CMTime(seconds: s, preferredTimescale: 90_000) }
}

/// Zeit ↔ Punkte auf der Zeitleiste, dazu Einteilung und Schreibweise der Zeiten.
struct TimeScale {
    let width: Double, duration: Double

    func x(_ t: Double) -> Double { max(0, width) * min(max(t / duration, 0), 1) }
    func time(_ x: Double) -> Double { width > 0 ? duration * min(max(x / width, 0), 1) : 0 }

    /// Kleinster runder Abstand, bei dem Beschriftungen mindestens `spacing` Punkte auseinanderstehen.
    func step(spacing: Double = 64) -> Double {
        let least = duration * spacing / max(width, spacing)
        return [0.1, 0.2, 0.5, 1, 2, 5, 10, 15, 30, 60, 120, 300, 600, 900, 1800, 3600].first { $0 >= least }
            ?? (least / 3600).rounded(.up) * 3600
    }

    /// „0:04,2“, ab einer Stunde „1:02:03,4“.
    static func text(_ seconds: Double, tenths: Bool = true) -> String {
        guard seconds.isFinite else { return "–" }
        let n = Int((min(max(seconds, 0), 1e9) * (tenths ? 10 : 1)).rounded()), s = tenths ? n / 10 : n
        let clock = s >= 3600 ? String(format: "%d:%02d:%02d", s / 3600, s / 60 % 60, s % 60) : String(format: "%d:%02d", s / 60, s % 60)
        return tenths ? clock + ",\(n % 10)" : clock
    }

    /// Für VoiceOver: „1 Minute und 5,2 Sekunden“.
    static func spoken(_ seconds: Double) -> String {
        guard seconds.isFinite else { return "unbekannt" }
        return Duration.seconds(min(max(seconds, 0), 1e9)).formatted(
            .units(allowed: [.hours, .minutes, .seconds], width: .wide, fractionalPart: .show(length: 1)).locale(Locale(identifier: "de_DE")))
    }
}

/// Was ein Klick auf die Zeitleiste greift.
enum TrimTarget {
    case start, end, playhead
    /// Griffe liegen außen am Ausschnitt: Auch bei sehr kurzer Auswahl verdeckt keiner den anderen.
    static let handle = 12.0

    /// `start`/`end`: Punkte der Ausschnittgrenzen.
    static func at(_ x: Double, start: Double, end: Double) -> TrimTarget {
        if x < start, x >= start - handle - 4 { return .start }
        if x > end, x <= end + handle + 4 { return .end }
        return .playhead
    }
}

/// Lautstärke-Spitzen (0…1) in fester Anzahl; gelesen wird häppchenweise, gemerkt nur die Spitzen.
struct Peaks {
    private(set) var values: [Float]
    private let samples: Int
    private var seen = 0

    /// `samples`: erwartete Anzahl; kommen mehr, zählen sie zum letzten Balken.
    init(count: Int, samples: Int) {
        values = Array(repeating: 0, count: count)
        self.samples = max(samples, 1)
    }

    mutating func add(_ s: UnsafeBufferPointer<Int16>) {
        for v in s {
            let i = min(seen * values.count / samples, values.count - 1)
            values[i] = max(values[i], Float(v.magnitude) / 32768)
            seen += 1
        }
    }

    /// Ganze Tonspur auf 8 kHz heruntergerechnet (Kanäle getrennt: Mischen würde übersteuern), abseits des Main-Actors; Abbruch wirft.
    static func load(_ url: URL, count: Int = 400) async throws -> [Float] {
        let asset = AVURLAsset(url: url), rate = 8000.0
        guard let track = try await asset.loadTracks(withMediaType: .audio).first else { throw CocoaError(.fileReadCorruptFile) }
        let seconds = try await asset.load(.duration).seconds
        guard seconds.isFinite, seconds > 0 else { throw CocoaError(.fileReadCorruptFile) }
        let channels = try await track.load(.formatDescriptions).first?.audioStreamBasicDescription?.mChannelsPerFrame ?? 1
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
            AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: rate,
            AVLinearPCMBitDepthKey: 16, AVLinearPCMIsFloatKey: false, AVLinearPCMIsBigEndianKey: false, AVLinearPCMIsNonInterleaved: false])
        output.alwaysCopiesSampleData = false
        guard reader.canAdd(output) else { throw CocoaError(.fileReadCorruptFile) }
        reader.add(output)
        guard reader.startReading() else { throw reader.error ?? CocoaError(.fileReadCorruptFile) }
        defer { reader.cancelReading() }
        var peaks = Peaks(count: count, samples: Int(min(seconds, 1e9) * rate) * Int(channels))
        var more = true
        while more {
            try Task.checkCancellation()
            try autoreleasepool {
                guard let buffer = output.copyNextSampleBuffer() else { more = false; return }
                try CMSampleBufferGetDataBuffer(buffer)?.withContiguousStorage { raw in raw.withMemoryRebound(to: Int16.self) { peaks.add($0) } }
            }
        }
        if reader.status == .failed { throw reader.error ?? CocoaError(.fileReadCorruptFile) }
        return peaks.values
    }
}

/// Standbilder für den Filmstreifen: feste Anzahl, klein gerechnet, nacheinander; Abbruch endet nach dem laufenden Bild.
enum FilmStrip {
    static let count = 16

    static func load(_ url: URL, duration: Double, deliver: @MainActor @Sendable (Int, CGImage) -> Void) async {
        let generator = AVAssetImageGenerator(asset: AVURLAsset(url: url))
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 240, height: 240)
        let cell = duration / Double(count)
        // Nächstes Schlüsselbild genügt: genaue Bilder wären bei langen Filmen um ein Vielfaches langsamer.
        generator.requestedTimeToleranceBefore = TrimSelection.time(cell / 2)
        generator.requestedTimeToleranceAfter = TrimSelection.time(cell / 2)
        for i in 0..<count {
            let image = try? await generator.image(at: TrimSelection.time((Double(i) + 0.5) * cell)).image
            if Task.isCancelled { return }
            if let image { await deliver(i, image) }
        }
    }
}
