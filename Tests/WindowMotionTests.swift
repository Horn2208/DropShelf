import XCTest
import SwiftUI

/// Reine Rechnung ohne Fenster: Feder, Ausgleiten, Randabfedern, Wurf-Erkennung.
final class WindowMotionTests: XCTestCase {
    private let small = NSRect(x: 400, y: 400, width: 198, height: 206)
    private let big = NSRect(x: 289, y: 246, width: 420, height: 360)
    private let area = NSRect(x: 0, y: 46, width: 1440, height: 830)

    /// Läuft bis zur Ruhe; schlägt fehl, wenn das nach 5 s (Animationszeit) nicht passiert.
    @discardableResult
    private func run(_ m: inout WindowMotion, hz: Double = 120, file: StaticString = #filePath, line: UInt = #line) -> Double {
        for i in 1...Int(5 * hz) where !m.step(1 / hz, animated: true) { return Double(i) / hz }
        XCTFail("kommt nicht zur Ruhe", file: file, line: line)
        return .infinity
    }

    private func resizing(to f: NSRect, _ spring: Spring = Motion.Window.expand) -> WindowMotion {
        var m = WindowMotion(small)
        m.aim(at: f, with: spring)
        return m
    }

    private func gliding(_ f: NSRect?, _ v: CGVector) -> WindowMotion {
        var m = WindowMotion(f ?? small)
        m.glide(v, in: area)
        return m
    }

    // MARK: Auf-/Zuklappen

    func testSpringConvergesWithoutOvershoot() {
        var m = resizing(to: big), widest: CGFloat = 0
        XCTAssertEqual(m.restingFrame, big)
        var t = 0.0
        while m.step(1 / 120, animated: true) {
            t += 1 / 120
            let f = m.frame
            widest = max(widest, f.width)
            XCTAssertEqual(f.maxY, small.maxY)  // Oberkante und Mitte bleiben in jedem Bild stehen
            XCTAssertEqual(f.midX, small.midX)
            guard t < 5 else { return XCTFail("kommt nicht zur Ruhe") }
        }
        XCTAssertEqual(m.frame, big)
        XCTAssertLessThanOrEqual(widest, big.width)
        XCTAssertLessThan(t, 0.6)
        var c = resizing(to: big, Motion.Window.collapse)
        XCTAssertLessThan(run(&c), t)  // Zuklappen ist schneller
    }

    func testReversingKeepsPositionAndVelocity() {
        var m = resizing(to: big)
        for _ in 0..<10 { _ = m.step(1 / 120, animated: true) }
        let x = m.width.x, v = m.width.v
        XCTAssertGreaterThan(v, 0)
        m.aim(at: small, with: Motion.Window.collapse)
        XCTAssertEqual(m.width.x, x)
        XCTAssertEqual(m.width.v, v)
        _ = m.step(1 / 1000, animated: true)
        XCTAssertGreaterThan(m.width.x, x)  // Schwung trägt erst noch weiter
        XCTAssertEqual(m.width.v, v, accuracy: v * 0.2)
        run(&m)
        XCTAssertEqual(m.frame, small)
    }

    func testFrameRateIndependent() {
        var a = resizing(to: big), b = a
        for _ in 0..<6 { _ = a.step(1 / 60, animated: true) }
        for _ in 0..<12 { _ = b.step(1 / 120, animated: true) }
        XCTAssertEqual(a.width.x, b.width.x, accuracy: 0.5)
        var c = gliding(nil, CGVector(dx: 2400, dy: 900)), d = c  // trifft den rechten Rand nicht im selben Teilschritt
        for _ in 0..<30 { _ = c.step(1 / 60, animated: true) }
        for _ in 0..<60 { _ = d.step(1 / 120, animated: true) }
        XCTAssertEqual(c.mid.x, d.mid.x, accuracy: 1)
        XCTAssertEqual(c.top.x, d.top.x, accuracy: 1)
    }

    /// AppKit rundet Fensterrahmen auf ganze Punkte; krumme Breiten ließen die Mitte wackeln.
    func testWholePointsAndEvenWidth() {
        var m = resizing(to: big)
        while m.step(1 / 120, animated: true) {
            let f = m.frame
            for v in [f.minX, f.minY, f.width / 2, f.height] { XCTAssertEqual(v.rounded(), v) }
        }
    }

    // MARK: Wurf-Erkennung

    /// Lauf mit `speed` pt/s nach rechts, danach `pause` s Stillstand; Abtastung mit 120 Hz.
    private func samples(speed: CGFloat, pause: Double = 0) -> (list: [WindowMotion.Sample], end: Double) {
        let move = (0...24).map { WindowMotion.Sample(time: Double($0) / 120, origin: CGPoint(x: speed * CGFloat($0) / 120, y: 0)) }
        let still = (0..<Int(pause * 120)).map { WindowMotion.Sample(time: 0.2 + Double($0 + 1) / 120, origin: move.last!.origin) }
        return (move + still, 0.2 + pause + 1 / 120)
    }

    func testSlowReleaseIsNoThrow() {
        let s = samples(speed: Motion.Window.throwMin * 0.8)
        XCTAssertEqual(WindowMotion.throwVelocity(s.list, at: s.end), .zero)
        XCTAssertEqual(WindowMotion.throwVelocity([], at: 0), .zero)
        XCTAssertEqual(WindowMotion.throwVelocity(Array(s.list.prefix(1)), at: 0), .zero)
    }

    func testPauseBeforeReleaseIsNoThrow() {
        let s = samples(speed: 2000, pause: 0.12)
        XCTAssertEqual(WindowMotion.throwVelocity(s.list, at: s.end), .zero)
        // Auch wenn während der Pause gar nichts abgetastet wurde.
        let gap = samples(speed: 2000)
        XCTAssertEqual(WindowMotion.throwVelocity(gap.list, at: gap.end + 0.12), .zero)
    }

    func testFastReleaseGlidesBounded() {
        let s = samples(speed: 1500), v = WindowMotion.throwVelocity(s.list, at: s.end)
        XCTAssertEqual(v.dx, 1500, accuracy: 1)
        XCTAssertEqual(v.dy, 0)
        var m = gliding(nil, v)
        let end = m.restingFrame
        run(&m)
        XCTAssertEqual(m.frame, end)  // gespeichertes Ziel = wirkliches Ende
        XCTAssertGreaterThan(end.minX, small.minX + 50)
        XCTAssertEqual(end.minY, small.minY)
        XCTAssertEqual(end.size, small.size)
        // Ein noch so wilder Wurf bleibt gedeckelt.
        let wild = samples(speed: 50_000), w = WindowMotion.throwVelocity(wild.list, at: wild.end)
        XCTAssertEqual(w.dx, Motion.Window.throwMax, accuracy: 1)
        XCTAssertLessThan(w.dx / Motion.Window.friction, 400)
    }

    // MARK: Bildschirmrand

    func testBounceEndsInside() {
        for (dx, dy) in [(1, 0), (-1, 0), (0, 1), (0, -1), (1, 1), (-1, -1), (1, -1), (-1, 1)] as [(CGFloat, CGFloat)] {
            // Dicht an der jeweiligen Kante bzw. Ecke.
            let start = NSRect(x: dx > 0 ? 1200 : dx < 0 ? 40 : 600, y: dy > 0 ? 640 : dy < 0 ? 80 : 400, width: 198, height: 206)
            var m = gliding(start, CGVector(dx: 1700 * dx, dy: 1700 * dy)), over: CGFloat = 0
            var steps = 0
            while m.step(1 / 120, animated: true), steps < 600 {
                steps += 1
                let f = m.frame
                over = max(over, f.maxX - area.maxX, area.minX - f.minX, f.maxY - area.maxY, area.minY - f.minY)
            }
            XCTAssertLessThan(steps, 600)
            let f = m.frame
            XCTAssertTrue(area.contains(f), "\(dx) \(dy): \(f)")
            XCTAssertGreaterThan(over, 3)  // federt sichtbar über den Rand …
            XCTAssertLessThan(over, 60)    // … aber sanft
            if dx != 0 { XCTAssertEqual(dx > 0 ? f.maxX : f.minX, dx > 0 ? area.maxX : area.minX) }
            if dy != 0 { XCTAssertEqual(dy > 0 ? f.maxY : f.minY, dy > 0 ? area.maxY : area.minY) }
        }
    }

    func testReleasedOutsideSpringsBack() {
        let out = NSRect(x: -80, y: 400, width: 198, height: 206)
        var m = gliding(out, .zero)
        _ = m.step(1 / 120, animated: true)
        XCTAssertEqual(m.frame.minX, out.minX, accuracy: 10)  // kein Sprung
        run(&m)
        XCTAssertEqual(m.frame, WindowMotion.clamp(out, in: area))
        // Von draußen hereingeworfen: gleitet weiter hinein statt am Rand zu kleben.
        var back = gliding(out, CGVector(dx: 2000, dy: 0))
        run(&back)
        XCTAssertGreaterThan(back.frame.minX, 100)
    }

    func testLargerThanAreaEndsLikeClamp() {
        let huge = NSRect(x: 100, y: 100, width: 1600, height: 900)
        for v in [CGVector.zero, CGVector(dx: 2000, dy: 1000), CGVector(dx: -2000, dy: -1000)] {
            var m = gliding(huge, v)
            run(&m)
            XCTAssertEqual(m.frame, WindowMotion.clamp(huge, in: area))
        }
    }

    // MARK: Ausreißer

    func testHugeAndZeroDt() {
        var m = gliding(NSRect(x: 1200, y: 400, width: 198, height: 206), CGVector(dx: 2500, dy: 0))
        _ = m.step(3600, animated: true)  // Ruhezustand des Macs
        XCTAssertLessThan(m.frame.maxX - area.maxX, 100)
        let x = m.mid.x
        _ = m.step(0, animated: true)
        _ = m.step(-1, animated: true)
        XCTAssertEqual(m.mid.x, x)
        run(&m)
        XCTAssertTrue(area.contains(m.frame))
    }

    func testDisabledJumpsToTarget() {
        var m = resizing(to: big)
        _ = m.step(1 / 120, animated: true)
        XCTAssertFalse(m.step(1 / 120, animated: false))
        XCTAssertEqual(m.frame, big)
        var g = gliding(nil, CGVector(dx: 5000, dy: 0))
        let end = g.restingFrame
        XCTAssertFalse(g.step(1 / 120, animated: false))
        XCTAssertEqual(g.frame, end)
        XCTAssertTrue(area.contains(end))
    }
}
