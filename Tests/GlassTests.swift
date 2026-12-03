import AppKit
import XCTest

@MainActor
final class GlassTests: XCTestCase {
    private var runs = 0

    /// 50 Anfragen im selben Durchlauf (50 abgelegte Dateien) → ein Durchgang plus genau einer für die Nachzügler.
    func testRetintSoonCoalescesBurst() async {
        let view = NSView()
        for _ in 0..<50 { GlassKit.retintSoon(view) { _ in self.runs += 1 } }
        await nextTurn(); await nextTurn()
        XCTAssertEqual(runs, 2)
        GlassKit.retintSoon(view) { _ in self.runs += 1 }
        await nextTurn(); await nextTurn()
        XCTAssertEqual(runs, 3)
    }

    private func nextTurn() async { await withCheckedContinuation { c in DispatchQueue.main.async { c.resume() } } }
}
