import XCTest
import AVFoundation

/// Reine Rechnung der Zeitleiste und Wellenform aus einer erzeugten Tondatei.
final class TrimTimelineTests: XCTestCase {
    private func selection(_ d: Double) throws -> TrimSelection { try XCTUnwrap(TrimSelection(duration: d)) }

    func testUnusableDurations() {
        for d in [0, -1, .nan, .infinity, CMTime.indefinite.seconds, CMTime.invalid.seconds] { XCTAssertNil(TrimSelection(duration: d), "\(d)") }
    }

    func testHandlesStayInsideAndKeepMinimumLength() throws {
        var s = try selection(10)
        XCTAssertTrue(s.isFull)
        s.moveStart(to: 4); s.moveEnd(to: 6)
        XCTAssertEqual([s.start, s.end, s.length], [4, 6, 2])
        XCTAssertFalse(s.isFull)
        s.moveStart(to: 99)
        XCTAssertEqual(s.start, 5.9, accuracy: 1e-9)
        s.moveStart(to: 4); s.moveEnd(to: -5)
        XCTAssertEqual(s.end, 4.1, accuracy: 1e-9)
        s.moveStart(to: -3); s.moveEnd(to: 99)
        XCTAssertTrue(s.isFull)
        s.moveStart(to: .nan)
        XCTAssertTrue(s.isFull, "unbrauchbare Zeit ändert nichts")
    }

    func testVeryShortFileCannotBeShortened() throws {
        var s = try selection(0.05)
        s.moveStart(to: 0.04); s.moveEnd(to: 0.01)
        XCTAssertTrue(s.isFull)
        var t = try selection(0.5)
        t.moveStart(to: 0.45)
        XCTAssertEqual(t.length, 0.1, accuracy: 1e-9)
    }

    func testRangeForExport() throws {
        var s = try selection(10)
        s.moveStart(to: 1.25); s.moveEnd(to: 3.5)
        XCTAssertEqual(s.range.start.seconds, 1.25, accuracy: 0.0001)
        XCTAssertEqual(s.range.end.seconds, 3.5, accuracy: 0.0001)
    }

    func testPlaybackStaysInSelection() throws {
        var s = try selection(10)
        s.moveStart(to: 2); s.moveEnd(to: 5)
        XCTAssertEqual([0, 2, 4, 4.99, 5, 9].map(s.playStart), [2, 2, 4, 2, 2, 2])
        XCTAssertEqual([1.9, 2, 4.9, 5].map(s.plays), [false, true, true, false])
    }

    func testTimeToXAndBack() {
        let s = TimeScale(width: 200, duration: 10)
        XCTAssertEqual([-1, 0, 2.5, 10, 11].map(s.x), [0, 0, 50, 200, 200])
        XCTAssertEqual([-5, 0, 50, 200, 900].map(s.time), [0, 0, 2.5, 10, 10])
        XCTAssertEqual(TimeScale(width: 0, duration: 10).time(5), 0, "noch ohne Breite")
        XCTAssertEqual(TimeScale(width: -8, duration: 10).x(5), 0)
    }

    func testGrabbingHandles() {
        // Griffe liegen außen am Ausschnitt; so trifft man auch bei sehr kurzer Auswahl beide.
        func at(_ x: Double) -> TrimTarget { .at(x, start: 100, end: 101) }
        XCTAssertEqual([80, 90, 99, 100.5, 102, 112, 125].map(at), [.playhead, .start, .start, .playhead, .end, .end, .playhead])
    }

    func testRulerStep() {
        func step(_ d: Double, _ w: Double = 700) -> Double { TimeScale(width: w, duration: d).step() }
        XCTAssertEqual(step(0.5), 0.1)
        XCTAssertEqual(step(10), 1)
        XCTAssertEqual(step(60), 10)
        XCTAssertEqual(step(600), 60)
        XCTAssertEqual(step(3 * 3600), 1800)
        for d in [0.01, 1, 59, 4000, 1e6, 1e9] {
            for w in [1.0, 300, 1500] { XCTAssertLessThanOrEqual(d / step(d, w), max(w, 64) / 64 + 0.001, "\(d) s auf \(w) pt: Beschriftungen überlappen") }
        }
        XCTAssertGreaterThan(step(10, 0), 0)
    }

    func testTimeText() {
        XCTAssertEqual([0, 4.24, 59.96, 65.5, 3599.99, 3723.4].map { TimeScale.text($0) }, ["0:00,0", "0:04,2", "1:00,0", "1:05,5", "1:00:00,0", "1:02:03,4"])
        XCTAssertEqual([0, 90, 3600].map { TimeScale.text($0, tenths: false) }, ["0:00", "1:30", "1:00:00"])
        XCTAssertEqual(TimeScale.text(.nan), "–")
        XCTAssertEqual(TimeScale.spoken(65.2), "1 Minute und 5,2 Sekunden")
        XCTAssertEqual(TimeScale.spoken(3600 + 120 + 3), "1 Stunde, 2 Minuten und 3,0 Sekunden")
    }

    func testPeaksKeepLoudestSamplePerBin() {
        var p = Peaks(count: 4, samples: 8)
        [Int16](arrayLiteral: 0, 100, -32768, 5).withUnsafeBufferPointer { p.add($0) }
        [Int16](arrayLiteral: 0, 0, 16384, 1, 32767, 32767).withUnsafeBufferPointer { p.add($0) }  // zwei mehr als angekündigt
        XCTAssertEqual(p.values.count, 4)
        for (v, want) in zip(p.values, [100 / 32768.0, 1, 0, 1]) { XCTAssertEqual(Double(v), want, accuracy: 0.001) }
    }

    /// 4 s Ton: 2 s still, 2 s laut; Ergebnis hat feste Länge, egal wie lang die Datei ist.
    func testWaveformFromFile() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("welle-\(UUID().uuidString).wav")
        defer { try? FileManager.default.removeItem(at: url) }
        let fmt = AVAudioFormat(standardFormatWithSampleRate: 44100, channels: 2)!
        let buf = AVAudioPCMBuffer(pcmFormat: fmt, frameCapacity: 44100 * 4)!
        buf.frameLength = 44100 * 4
        for c in 0..<2 { for i in 0..<44100 * 4 { buf.floatChannelData![c][i] = i < 88200 ? 0 : 0.5 * Float(sin(2 * .pi * 440 * Double(i) / 44100)) } }
        try autoreleasepool { try AVAudioFile(forWriting: url, settings: fmt.settings).write(from: buf) }

        let peaks = try await Peaks.load(url, count: 100)
        XCTAssertEqual(peaks.count, 100)
        guard peaks.count == 100 else { return }
        XCTAssertLessThan(peaks[0..<48].max()!, 0.02)
        XCTAssertEqual(peaks[52..<98].min()!, 0.5, accuracy: 0.05)

        let load = Task { withUnsafeCurrentTask { $0?.cancel() }; return try await Peaks.load(url, count: 100) }
        do { _ = try await load.value; XCTFail("abgebrochen: kein Ergebnis") } catch is CancellationError {}
    }

    func testWaveformOfBrokenFileThrows() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("kaputt-\(UUID().uuidString).wav")
        defer { try? FileManager.default.removeItem(at: url) }
        try Data("kein ton".utf8).write(to: url)
        do { _ = try await Peaks.load(url); XCTFail("sollte werfen") } catch {}
    }
}
