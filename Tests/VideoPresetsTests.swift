import XCTest
import AVFoundation

private final class Log: @unchecked Sendable { var bitrates: [Int] = [], strict: [Bool] = [] }

final class VideoPresetsTests: XCTestCase {
    private var tmp: URL!
    private var cache: URL!
    private let fm = FileManager.default
    private let mb10 = VideoPreset.all[0], mb25 = VideoPreset.all[1], small = VideoPreset.all[2]

    override func setUpWithError() throws {
        tmp = fm.temporaryDirectory.appendingPathComponent("dropshelf-vidtest-" + UUID().uuidString)
        cache = tmp.appendingPathComponent("cache")
        try fm.createDirectory(at: tmp, withIntermediateDirectories: true)
    }
    override func tearDownWithError() throws { try? fm.removeItem(at: tmp) }

    // MARK: Rechnung

    private func info(_ seconds: Double, _ w: Double = 1920, _ h: Double = 1080, fps: Double = 30, audio: Bool = true) -> VideoInfo {
        VideoInfo(duration: seconds, size: CGSize(width: w, height: h), fps: fps, hasAudio: audio)
    }

    func testBudgetStaysBelowTarget() throws {
        for (p, bytes) in [(mb10, 10_000_000), (mb25, 25_000_000)] {
            for s in [5.0, 60, 200, 330] {
                let e = try XCTUnwrap(p.encoding(for: info(s)), "\(s)")
                let used = Double(e.videoBitrate + e.audioBitrate) * s / 8
                XCTAssertLessThanOrEqual(used, Double(bytes) * 0.921, "8 % für den Container, \(s) s")
            }
        }
    }

    func testAudioBitrate() {
        XCTAssertEqual(mb10.encoding(for: info(60))?.audioBitrate, 128_000)
        XCTAssertEqual(mb10.encoding(for: info(200))?.audioBitrate, 64_000, "knapp")
        XCTAssertEqual(mb10.encoding(for: info(60, audio: false))?.audioBitrate, 0)
        XCTAssertEqual(small.encoding(for: info(9000))?.audioBitrate, 128_000)
    }

    func testTooLongOrInvalidIsNil() {
        XCTAssertNil(mb10.encoding(for: info(3600)))
        XCTAssertNotNil(mb10.encoding(for: info(340)))   // 216 kbit/s − 64
        XCTAssertNil(mb10.encoding(for: info(350)), "Bild unter 150 kbit/s")
        XCTAssertNotNil(small.encoding(for: info(36000)), "feste Bitrate kennt kein zu lang")
        for d in [0, -1, .nan, .infinity] { for p in VideoPreset.all { XCTAssertNil(p.encoding(for: info(d))) } }
        XCTAssertNil(small.encoding(for: info(1, 0, 0)))
    }

    func testResolutionFollowsBudget() throws {
        func side(_ p: VideoPreset, _ i: VideoInfo) throws -> Int { let e = try XCTUnwrap(p.encoding(for: i)); return min(e.width, e.height) }
        XCTAssertEqual(try side(mb25, info(60)), 1080)
        XCTAssertEqual(try side(mb10, info(60)), 720)
        XCTAssertLessThan(try side(mb10, info(300)), 480)
        XCTAssertEqual(try side(mb10, info(60, 640, 360)), 360, "nie hochskalieren")
        XCTAssertEqual(try side(small, info(60, 3840, 2160)), 720)
        XCTAssertEqual(try side(small, info(60, 640, 360)), 360)
    }

    func testSizes() {
        func size(_ w: Double, _ h: Double, _ side: Int) -> [Int] { let s = VideoPreset.size(CGSize(width: w, height: h), shortSide: side); return [s.width, s.height] }
        XCTAssertEqual(size(1920, 1080, 720), [1280, 720])
        XCTAssertEqual(size(1080, 1920, 720), [720, 1280])
        XCTAssertEqual(size(1080, 1080, 720), [720, 720])
        XCTAssertEqual(size(641, 361, 720), [640, 360], "gerade, nicht größer")
        XCTAssertEqual(size(1, 1, 720), [2, 2])
        XCTAssertEqual(size(7680, 2160, 2160), [4096, 1152], "breiter als 4096 kann H.264 nicht")
        for w in stride(from: 100.0, through: 3000, by: 37) {
            let s = size(w, 555, 480)
            XCTAssertTrue(s.allSatisfy { $0 % 2 == 0 && $0 > 0 }, "\(w)")
            XCTAssertLessThanOrEqual(Double(s[0]), w)
        }
    }

    func testFrameRateIsKeptUpTo60() {
        XCTAssertEqual(mb10.encoding(for: info(60, fps: 23.976))?.fps, 23.976)
        XCTAssertEqual(mb10.encoding(for: info(60, fps: 60))?.fps, 60)
        XCTAssertEqual(mb10.encoding(for: info(60, fps: 240))?.fps, 60)
        XCTAssertEqual(mb10.encoding(for: info(60, fps: 0))?.fps, 30, "unbekannt")
    }

    func testRetryBitrate() {
        XCTAssertEqual(VideoPreset.retryBitrate(1_000_000, target: 10_000_000, actual: 12_500_000), 760_000)
    }

    // MARK: Menü und Meldungen

    func testPlanNeedsExactlyOneVideo() {
        let u = { (n: String) in URL(fileURLWithPath: "/tmp/\(n)") }
        for n in ["a.mov", "a.MP4", "a.m4v"] { XCTAssertEqual(EditMenu.plan([u(n)]).shrinkVideo, u(n)) }
        for l in [["a.mp3"], ["a.m4a"], ["a.png"], ["a.pdf"], ["a.mov", "b.mov"], ["a.mov", "b.txt"], []] {
            XCTAssertNil(EditMenu.plan(l.map(u)).shrinkVideo, "\(l)")
        }
    }

    func testErrorTexts() {
        XCTAssertEqual(VideoShrinkError.tooLong("10 MB").localizedDescription, "Das Video ist zu lang für 10 MB. Kürze es vorher oder nimm eine andere Stufe.")
        XCTAssertEqual(VideoShrinkError.protected.localizedDescription, "Das Video ist kopiergeschützt.")
    }

    // MARK: Ablauf mit falschem Encoder

    /// Quelle 2 s; jeder Durchlauf schreibt eine Datei der nächsten Größe.
    private func fakeRun(_ sizes: [Int], preset: VideoPreset, source: URL) async throws -> (EditMenu.Outcome, [Int]) {
        let log = Log()
        let o = try await EditMenu.shrinkVideoJob(source, preset, cacheDir: cache) { _, dst, e in
            log.bitrates.append(e.videoBitrate); log.strict.append(e.strict)
            try Data(count: sizes[log.bitrates.count - 1]).write(to: dst)
        }
        XCTAssertEqual(log.strict, Array([false, true].prefix(log.strict.count)), "harte Grenze erst im zweiten Durchlauf")
        return (o, log.bitrates)
    }

    func testSecondPassOnlyWhenTooBig() async throws {
        let src = try await clip("a.mov")
        let p = VideoPreset(menuTitle: "", label: "0,1 MB", maxBytes: 100_000)
        XCTAssertGreaterThan(try size(src), 130_000)

        let (ok, one) = try await fakeRun([100_000], preset: p, source: src)
        XCTAssertEqual(one.count, 1); XCTAssertNil(ok.notice)
        XCTAssertEqual(ok.add.map(\.lastPathComponent), ["a (0,1 MB).mp4"])

        let (second, two) = try await fakeRun([125_000, 90_000], preset: p, source: src)
        XCTAssertEqual(two.count, 2); XCTAssertNil(second.notice)
        XCTAssertEqual(two[1], VideoPreset.retryBitrate(two[0], target: 100_000, actual: 125_000))
        XCTAssertEqual(second.add.map(\.lastPathComponent), ["a (0,1 MB 2).mp4"], "nichts überschrieben")

        let (over, three) = try await fakeRun([125_000, 110_001], preset: p, source: src)
        XCTAssertEqual(three.count, 2, "genau ein zweiter Durchlauf")
        XCTAssertEqual(over.add.count, 1)
        XCTAssertEqual(over.notice, "Kleiner ging es nicht: „a.mov“ hat jetzt 0,12 MB statt höchstens 0,1 MB.")
    }

    func testSkipsWithoutNewFile() async throws {
        let src = try await clip("b.mov")
        let (small10, none) = try await fakeRun([], preset: mb10, source: src)
        XCTAssertEqual(none.count, 0)
        XCTAssertTrue(small10.add.isEmpty)
        XCTAssertEqual(small10.notice, "„b.mov“ ist schon kleiner als 10 MB, daher keine neue Datei.")

        let (bigger, _) = try await fakeRun([try size(src)], preset: small, source: src)
        XCTAssertTrue(bigger.add.isEmpty)
        XCTAssertEqual(bigger.notice, "„b.mov“ ist nicht kleiner geworden, daher keine neue Datei.")
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: tmp.path), ["b.mov"])
    }

    func testErrorsLeaveNothingBehind() async throws {
        let broken = tmp.appendingPathComponent("kaputt.mp4")
        try Data("kein Video".utf8).write(to: broken)
        let src = try await clip("c.mov")
        let tiny = VideoPreset(menuTitle: "", label: "winzig", maxBytes: 20_000)
        let before = temps()
        for (u, p, text) in [(broken, small, "Die Datei konnte nicht gelesen werden."),
                             (src, tiny, "Das Video ist zu lang für winzig. Kürze es vorher oder nimm eine andere Stufe.")] {
            do { _ = try await EditMenu.shrinkVideoJob(u, p, cacheDir: cache); XCTFail("sollte werfen") }
            catch { XCTAssertEqual(error.localizedDescription, text) }
        }
        XCTAssertEqual(temps(), before)
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: tmp.path).sorted(), ["c.mov", "kaputt.mp4"])
    }

    // MARK: Echte Kodierung

    func testNoisyClipStaysUnderTarget() async throws {
        let src = try await clip("laut.mov", seconds: 3, audioTracks: 1)
        let bytes = try Data(contentsOf: src), before = temps()
        let p = VideoPreset(menuTitle: "", label: "klein", maxBytes: 300_000)
        try Data("alt".utf8).write(to: tmp.appendingPathComponent("laut (klein).mp4"))
        let out = try await shrink(src, p)
        XCTAssertEqual(out.lastPathComponent, "laut (klein 2).mp4")
        XCTAssertLessThanOrEqual(try size(out), 300_000)
        XCTAssertGreaterThan(try size(out), 100_000, "Budget genutzt")
        XCTAssertEqual(try Data(contentsOf: src), bytes, "Original unverändert")
        XCTAssertEqual(try Data(contentsOf: tmp.appendingPathComponent("laut (klein).mp4")), Data("alt".utf8))
        XCTAssertEqual(temps(), before)
        try await assertPlayable(out, like: src, seconds: 3, size: CGSize(width: 320, height: 240), audio: 1)
        let data = try Data(contentsOf: out)
        XCTAssertLessThan(try XCTUnwrap(data.range(of: Data("moov".utf8))).lowerBound,
                          try XCTUnwrap(data.range(of: Data("mdat".utf8))).lowerBound, "moov vorn")
    }

    /// Spätes erstes Bild: Der Encoder verteilt die Bits der Lücke auf den Rest und überzieht, erst der zweite Durchlauf passt.
    func testRealSecondPassFits() async throws {
        let src = try await clip("spät.mov", seconds: 6, times: (0..<90).map { 3 + Double($0) / 30 })
        let log = Log(), p = VideoPreset(menuTitle: "", label: "klein", maxBytes: 700_000)
        let o = try await EditMenu.shrinkVideoJob(src, p, cacheDir: cache) { s, d, e in
            log.bitrates.append(e.videoBitrate)
            try await VideoConverter.encode(s, to: d, e)
        }
        XCTAssertEqual(log.bitrates.count, 2)
        XCTAssertNil(o.notice)
        XCTAssertLessThanOrEqual(try size(try XCTUnwrap(o.add.first)), 700_000)
    }

    func testPortraitWithoutAudio() async throws {
        let src = try await clip("hoch.mov", transform: CGAffineTransform(a: 0, b: 1, c: -1, d: 0, tx: 240, ty: 0))
        try await assertPlayable(try await shrink(src, small), like: src, seconds: 2, size: CGSize(width: 240, height: 320), audio: 0)
    }

    func testSeveralAudioTracksVariableRateAndLateStart() async throws {
        let times = [0.5, 0.6, 0.65, 0.9, 1.0, 1.4, 1.45, 1.8]
        let src = try await clip("spuren.mov", audioTracks: 2, times: times)
        let out = tmp.appendingPathComponent("out.mp4")
        try await VideoConverter.encode(src, to: out, VideoEncoding(width: 160, height: 120, fps: 30, videoBitrate: 300_000, audioBitrate: 64_000))
        try await assertPlayable(out, like: src, seconds: 2, size: CGSize(width: 160, height: 120), audio: 1)
        let pts = try await frameTimes(out).drop { $0 == 0 }  // vor dem ersten Bild steht Schwarz
        XCTAssertEqual(pts.count, times.count, "\(pts)")
        for (a, b) in zip(pts, times) { XCTAssertEqual(a, b, accuracy: 0.01) }
    }

    func testCancelCleansUp() async throws {
        let src = try await clip("lang.mov", seconds: 8, audioTracks: 1)
        let before = temps(), files = try fm.contentsOfDirectory(atPath: tmp.path), c = cache!, p = small
        let job = Task { try await EditMenu.shrinkVideoJob(src, p, cacheDir: c) }
        let limit = Date(timeIntervalSinceNow: 10)
        while temps() == before, Date() < limit { try await Task.sleep(for: .milliseconds(1)) }
        XCTAssertNotEqual(temps(), before, "Kodierung läuft")
        try await Task.sleep(for: .milliseconds(30))
        job.cancel()
        do { _ = try await job.value; XCTFail("sollte werfen") } catch { XCTAssertTrue(error is CancellationError, "\(error)") }
        XCTAssertEqual(temps(), before)
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: tmp.path), files)
    }

    // MARK: Hilfen

    private func temps() -> Set<String> {
        Set((try? fm.contentsOfDirectory(atPath: fm.temporaryDirectory.path))?.filter { $0.hasPrefix("dropshelf-video-") } ?? [])
    }
    private func size(_ u: URL) throws -> Int { try Data(contentsOf: u).count }

    private func shrink(_ src: URL, _ p: VideoPreset) async throws -> URL {
        let c = cache!
        let o = try await withTimeout { try await EditMenu.shrinkVideoJob(src, p, cacheDir: c) }
        XCTAssertNil(o.notice)
        return try XCTUnwrap(o.add.first)
    }

    private func frameTimes(_ u: URL) async throws -> [Double] {
        let asset = AVURLAsset(url: u)
        let track = try await asset.loadTracks(withMediaType: .video)[0]
        let reader = try AVAssetReader(asset: asset)
        let out = AVAssetReaderTrackOutput(track: track, outputSettings: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA])
        reader.add(out)
        XCTAssertTrue(reader.startReading())
        var r: [Double] = []
        while let b = out.copyNextSampleBuffer() { if CMSampleBufferGetImageBuffer(b) != nil { r.append(b.presentationTimeStamp.seconds) } }
        XCTAssertEqual(reader.status, .completed)
        return r
    }

    /// Dekodierbar, gleiche Länge, erwartete Größe ohne Restdrehung und gleiches Bild wie das (gedrehte) Original.
    private func assertPlayable(_ out: URL, like src: URL, seconds: Double, size: CGSize, audio: Int) async throws {
        let asset = AVURLAsset(url: out)
        let d = try await asset.load(.duration).seconds
        XCTAssertEqual(d, seconds, accuracy: 0.1)
        let video = try await asset.loadTracks(withMediaType: .video), sound = try await asset.loadTracks(withMediaType: .audio)
        XCTAssertEqual(video.count, 1); XCTAssertEqual(sound.count, audio)
        let (natural, t) = try await video[0].load(.naturalSize, .preferredTransform)
        XCTAssertEqual(natural, size); XCTAssertTrue(t.isIdentity)
        let codec = try await video[0].load(.formatDescriptions)[0].mediaSubType
        XCTAssertEqual(codec, .h264)
        let a = try await thumbnail(src), b = try await thumbnail(out)
        for (x, y) in zip(a, b) { XCTAssertEqual(Double(x), Double(y), accuracy: 20) }
    }

    /// 4 × 4 Pixel in Anzeigelage: grob genug für Rauschen, erkennt Drehung, Spiegelung und Farbfehler.
    private func thumbnail(_ u: URL) async throws -> [UInt8] {
        let gen = AVAssetImageGenerator(asset: AVURLAsset(url: u))
        gen.appliesPreferredTrackTransform = true
        gen.requestedTimeToleranceBefore = .zero
        let img = try await gen.image(at: CMTime(value: 1, timescale: 1)).image
        var px = [UInt8](repeating: 0, count: 64)
        let ctx = CGContext(data: &px, width: 4, height: 4, bitsPerComponent: 8, bytesPerRow: 16,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        ctx.interpolationQuality = .high
        ctx.draw(img, in: CGRect(x: 0, y: 0, width: 4, height: 4))
        return px
    }

    /// 320 × 240 BGRA: vier verschiedene Farbviertel mit Rauschen (kaum komprimierbar), jedes Bild anders.
    private static let frames: [[UInt8]] = (0..<6).map { _ in
        let colors: [[UInt8]] = [[40, 40, 200], [40, 180, 40], [200, 60, 40], [180, 180, 180]]  // rot, grün, blau, grau
        return (0..<320 * 240).flatMap { i in
            let c = colors[(i / 320 < 120 ? 0 : 2) + (i % 320 < 160 ? 0 : 1)], r = Int.random(in: -32..<32)
            return c.map { UInt8(Int($0) + r) } + [255]
        }
    }

    /// Clip aus `frames`, Ton: 440 Hz.
    private func clip(_ name: String, seconds: Double = 2, audioTracks: Int = 0, transform: CGAffineTransform = .identity,
                      times: [Double]? = nil) async throws -> URL {
        let u = tmp.appendingPathComponent(name), w = 320, h = 240
        let writer = try AVAssetWriter(outputURL: u, fileType: .mov)
        let vin = AVAssetWriterInput(mediaType: .video, outputSettings: [AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: w, AVVideoHeightKey: h,
            AVVideoColorPropertiesKey: [AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2, AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2,
                                        AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2],
            AVVideoCompressionPropertiesKey: [AVVideoAverageBitRateKey: 8_000_000]])
        vin.transform = transform
        let ad = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: vin, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA, kCVPixelBufferWidthKey as String: w, kCVPixelBufferHeightKey as String: h])
        writer.add(vin)
        let ains = (0..<audioTracks).map { _ in
            AVAssetWriterInput(mediaType: .audio, outputSettings: [AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 44100, AVNumberOfChannelsKey: 1])
        }
        ains.forEach(writer.add)
        XCTAssertTrue(writer.startWriting())
        writer.startSession(atSourceTime: .zero)
        let n = Int(44100 * seconds)
        let samples = (0..<n).map { Int16(8000 * sin(2 * .pi * 440 * Double($0) / 44100)) }
        let fd = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 44100, channels: 1, interleaved: true)!.formatDescription
        for a in ains {   // Ton zuerst: siehe VideoConverterTests.clip
            var bb: CMBlockBuffer?, sb: CMSampleBuffer?
            CMBlockBufferCreateWithMemoryBlock(allocator: nil, memoryBlock: nil, blockLength: n * 2, blockAllocator: nil, customBlockSource: nil,
                                               offsetToData: 0, dataLength: n * 2, flags: kCMBlockBufferAssureMemoryNowFlag, blockBufferOut: &bb)
            CMBlockBufferReplaceDataBytes(with: samples, blockBuffer: bb!, offsetIntoDestination: 0, dataLength: n * 2)
            CMAudioSampleBufferCreateReadyWithPacketDescriptions(allocator: nil, dataBuffer: bb!, formatDescription: fd, sampleCount: n,
                                                                 presentationTimeStamp: .zero, packetDescriptions: nil, sampleBufferOut: &sb)
            try await waitReady(a)
            XCTAssertTrue(a.append(sb!))
            a.markAsFinished()
        }
        for (i, t) in (times ?? (0..<Int(seconds * 30)).map { Double($0) / 30 }).enumerated() {
            try await waitReady(vin)
            var pb: CVPixelBuffer?
            CVPixelBufferPoolCreatePixelBuffer(nil, ad.pixelBufferPool!, &pb)
            CVPixelBufferLockBaseAddress(pb!, [])
            let p = CVPixelBufferGetBaseAddress(pb!)!, row = CVPixelBufferGetBytesPerRow(pb!)
            Self.frames[i % Self.frames.count].withUnsafeBytes { f in for y in 0..<h { memcpy(p + y * row, f.baseAddress! + y * w * 4, w * 4) } }
            CVPixelBufferUnlockBaseAddress(pb!, [])
            XCTAssertTrue(ad.append(pb!, withPresentationTime: CMTime(seconds: t, preferredTimescale: 600)))
        }
        vin.markAsFinished()
        writer.endSession(atSourceTime: CMTime(seconds: seconds, preferredTimescale: 600))
        await writer.finishWriting()
        XCTAssertEqual(writer.status, .completed, "\(String(describing: writer.error))")
        return u
    }
}
