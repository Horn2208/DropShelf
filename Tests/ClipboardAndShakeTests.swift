import AppKit
import XCTest

/// ClipboardStore läuft hier auf eigenem Temp-Verzeichnis und eigenem Test-Pasteboard (nie `.general`, nie `.shared`).
@MainActor
final class ClipboardStoreTests: XCTestCase {
    private var tmp: URL!
    private var store: ClipboardStore!
    private var pb: NSPasteboard!

    override func setUp() async throws {
        tmp = FileManager.default.temporaryDirectory.appendingPathComponent("dropshelf-clip-test-" + UUID().uuidString)
        store = ClipboardStore(dir: tmp)
        pb = NSPasteboard(name: .init("DropShelf.unittest." + UUID().uuidString))
    }

    override func tearDown() async throws {
        pb.releaseGlobally()
        store.flush()  // storniert einen ausstehenden verzögerten Save
        store = nil
        try? FileManager.default.removeItem(at: tmp)
    }

    private func copy(_ t: String, _ extraTypes: [String] = []) {
        pb.clearContents(); pb.setString(t, forType: .string)
        extraTypes.forEach { pb.setData(Data([0]), forType: .init($0)) }
        store.ingest(pb, app: nil)
    }

    func testDedupeMovesToFront() {
        copy("a"); copy("b"); copy("a")
        XCTAssertEqual(store.entries.map(\.text), ["a", "b"])
    }

    func testDedupeKeepsPin() {
        copy("a"); copy("b")
        store.togglePin(store.entries[1].id)  // a
        copy("a")
        XCTAssertEqual(store.entries.count, 2)
        XCTAssertTrue(store.entries[0].pinned)
    }

    func testConcealedAndTransientAreSkipped() {
        copy("a")
        for t in ClipboardStore.skipTypes.sorted() { copy("geheim", [t]) }
        XCTAssertEqual(store.entries.map(\.text), ["a"])
    }

    func testEmptyAndWhitespaceIgnoredAndTrimmed() {
        copy(""); copy("   \n ")
        XCTAssertTrue(store.entries.isEmpty)
        copy("  x \n")
        XCTAssertEqual(store.entries.map(\.text), ["x"])
    }

    func testLinkDetection() {
        copy("https://example.com")
        XCTAssertEqual(store.entries.first?.kind, .url)
        copy("https://example.com mit text")
        XCTAssertEqual(store.entries.first?.kind, .text)
    }

    func testTrimKeepsPins() {
        copy("b")
        store.togglePin(store.entries[0].id)  // b
        store.limitOverride = 2
        copy("a")
        copy("c"); copy("d")
        XCTAssertEqual(store.entries.map(\.text), ["d", "b"])
    }

    func testTrimWithAllPinnedNeverRemovesAndTerminates() {
        copy("a"); copy("b"); copy("c")
        store.entries.forEach { store.togglePin($0.id) }
        store.limitOverride = 1
        store.trim()
        XCTAssertEqual(store.entries.count, 3)
    }

    func testClearKeepsPins() {
        copy("a"); copy("b"); copy("c")
        store.togglePin(store.entries[1].id)  // b
        store.clear(includingPinned: false)
        XCTAssertEqual(store.entries.map(\.text), ["b"])
        store.clear(includingPinned: true)
        XCTAssertTrue(store.entries.isEmpty)
    }

    // MARK: Passwortschutz

    private var indexFile: URL { tmp.appendingPathComponent("index.json") }

    private func captured(_ t: String) -> ClipboardStore.Captured {
        ClipboardStore.Captured(entry: ClipEntry(kind: .text, key: "t:" + t, text: t), png: nil)
    }

    func testLegacyMarkersAreSkipped() {
        for t in ["com.agilebits.onepassword", "de.petermaurer.TransientPasteboardType", "com.typeit4me.clipping", "Pasteboard generator type"] {
            copy("geheim", [t])
        }
        XCTAssertTrue(store.entries.isEmpty)
    }

    func testDenylistedSourceIsSkipped() {
        pb.clearContents()
        pb.setString("geheim", forType: .string)
        pb.setString("com.apple.Passwords", forType: ClipboardStore.sourceType)
        store.ingest(pb, app: nil)
        XCTAssertTrue(store.entries.isEmpty)
    }

    /// Rechnungsfenster vorn: Kopiertes bleibt draußen, auch wenn die Prüfung erst nach dem Wechsel kommt.
    func testPrivateWindowKeepsCopiesOut() {
        func put(_ s: String) { pb.clearContents(); pb.setString(s, forType: .string) }
        store.setPrivate(true, pb)
        put("DE71 1102 2033 0123 4567 89")
        store.poll(pb)
        put("119,00")
        store.setPrivate(false, pb)
        store.poll(pb)
        XCTAssertTrue(store.entries.isEmpty)
        pb.clearContents(); pb.setString("danach", forType: .string)
        store.ingest(pb, app: nil)
        XCTAssertEqual(store.entries.map(\.text), ["danach"])
    }

    func testCopiedPaymentCodeIsConcealed() throws {
        let png = try XCTUnwrap(QRCode.image("BCD").flatMap(QRCode.png))
        InvoiceModel.copyConcealed(png, to: pb)
        XCTAssertEqual(pb.data(forType: .png), png)
        store.ingest(pb, app: nil)
        XCTAssertTrue(store.entries.isEmpty)
    }

    func testChangeCountRaceDiscardsRead() {
        pb.clearContents(); pb.setString("alt", forType: .string)
        let seen = pb.changeCount
        pb.clearContents(); pb.setString("neu", forType: .string)
        XCTAssertNil(ClipboardStore.capture(pb, images: false, expectedCount: seen))
        XCTAssertNotNil(ClipboardStore.capture(pb, images: false, expectedCount: pb.changeCount))
    }

    func testExpiryRemovesOldUnpinnedTextFromDisk() async throws {
        store.load()
        for _ in 0..<200 where !store.loaded { try await Task.sleep(nanoseconds: 10_000_000) }
        XCTAssertTrue(store.loaded)
        let t0 = Date()
        store.add(captured("alt"), app: nil, now: t0)
        store.add(captured("pin"), app: nil, now: t0)
        store.togglePin(store.entries[0].id)
        store.add(captured("neu"), app: nil, now: t0.addingTimeInterval(23 * 3600))
        store.flush()
        store.expire(now: t0.addingTimeInterval(24 * 3600 + 1), lifetime: 24 * 3600)
        XCTAssertEqual(Set(store.entries.compactMap(\.text)), ["pin", "neu"])
        let disk: ([ClipEntry], Bool) = PersistedList.load(indexFile, keepBackup: false)
        XCTAssertEqual(Set(disk.0.compactMap(\.text)), ["pin", "neu"])
    }

    func testIsExpiredByKindLifetimeAndPin() {
        let now = Date()
        func e(_ k: ClipEntry.Kind, age: TimeInterval, pinned: Bool = false) -> ClipEntry {
            ClipEntry(kind: k, key: "x", date: now.addingTimeInterval(-age), pinned: pinned)
        }
        let hour: TimeInterval = 3600
        for (life, edge) in [(hour, hour), (24 * hour, 24 * hour), (7 * 24 * hour, 7 * 24 * hour)] {
            XCTAssertFalse(ClipboardStore.isExpired(e(.text, age: edge - 1), now: now, lifetime: life))
            XCTAssertTrue(ClipboardStore.isExpired(e(.text, age: edge), now: now, lifetime: life))
            XCTAssertTrue(ClipboardStore.isExpired(e(.url, age: edge), now: now, lifetime: life), "Links laufen jetzt auch ab")
        }
        XCTAssertFalse(ClipboardStore.isExpired(e(.text, age: 1000 * hour), now: now, lifetime: nil), "nie")
        XCTAssertFalse(ClipboardStore.isExpired(e(.text, age: 1000 * hour, pinned: true), now: now, lifetime: hour), "angepinnt")
        XCTAssertFalse(ClipboardStore.isExpired(e(.image, age: 1000 * hour), now: now, lifetime: hour))
        XCTAssertFalse(ClipboardStore.isExpired(e(.files, age: 1000 * hour), now: now, lifetime: hour))
    }

    func testCopyCleansLinkButNotStoredEntry() {
        let link = ClipEntry(kind: .url, key: "u", text: "https://example.com/a?utm_source=x&t=1")
        store.copy(link, to: pb)
        XCTAssertEqual(pb.string(forType: .string), "https://example.com/a?t=1")
        XCTAssertEqual(link.text, "https://example.com/a?utm_source=x&t=1")
    }

    func testPlainStringForAllKinds() {
        XCTAssertEqual(ClipboardStore.plainString(for: ClipEntry(kind: .text, key: "t", text: "Hallo\nWelt")), "Hallo\nWelt")
        let link = ClipEntry(kind: .url, key: "u", text: "https://example.com/a?utm_source=x&t=1")
        XCTAssertEqual(ClipboardStore.plainString(for: link), "https://example.com/a?t=1")
        let files = ClipEntry(kind: .files, key: "f", paths: ["/tmp/Über uns.pdf", "/tmp/Grüße an alle.txt"])
        XCTAssertEqual(ClipboardStore.plainString(for: files), "/tmp/Über uns.pdf\n/tmp/Grüße an alle.txt")
        XCTAssertNil(ClipboardStore.plainString(for: ClipEntry(kind: .image, key: "i", image: "x.png")))
    }

    func testPlainCopyWritesOnlyString() {
        let link = ClipEntry(kind: .url, key: "u", text: "https://example.com/a?utm_source=x&t=1")
        let files = ClipEntry(kind: .files, key: "f", paths: ["/tmp/Über uns.pdf", "/tmp/b c.txt"])
        for e in [link, files] {
            store.copy(e, to: pb)
            let normal = pb.types ?? []
            XCTAssertTrue(normal.contains(e.kind == .url ? .URL : .fileURL), "ohne plain unverändert")
            store.copy(e, to: pb, plain: true)
            let plain = NSPasteboard(name: .init(pb.name.rawValue + ".ref"))
            plain.clearContents(); plain.setString("x", forType: .string)
            XCTAssertEqual(pb.types, plain.types, "nur Text, keine URL oder Datei-URL")
            XCTAssertEqual(pb.string(forType: .string), ClipboardStore.plainString(for: e))
            plain.releaseGlobally()
        }
    }

    func testPlainCopyIsNotRecordedAgainAndMovesEntryToFront() {
        copy("a"); copy("b")
        store.copy(store.entries[1], to: pb, plain: true)
        store.poll(pb)
        XCTAssertEqual(store.entries.map(\.text), ["a", "b"])
    }

    func testPlainCopyOfImageFallsBackToNormalCopy() throws {
        let rep = try XCTUnwrap(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 2, pixelsHigh: 2, bitsPerSample: 8, samplesPerPixel: 4,
                                                 hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        try XCTUnwrap(rep.representation(using: .png, properties: [:])).write(to: tmp.appendingPathComponent("images/x.png"))
        let e = ClipEntry(kind: .image, key: "i", image: "x.png")
        store.copy(e, to: pb)
        let normal = pb.types
        XCTAssertFalse((normal ?? []).isEmpty)
        store.copy(e, to: pb, plain: true)
        XCTAssertEqual(pb.types, normal)
    }

    func testOptionReturnIsPlainPaste() {
        for code: UInt16 in [36, 76] {
            XCTAssertTrue(ClipboardPanel.isPlainPaste(keyCode: code, flags: .option))
            XCTAssertTrue(ClipboardPanel.isPlainPaste(keyCode: code, flags: [.option, .numericPad]))
            XCTAssertFalse(ClipboardPanel.isPlainPaste(keyCode: code, flags: []))
        }
        XCTAssertFalse(ClipboardPanel.isPlainPaste(keyCode: 125, flags: .option))
    }

    func testShorterLifetimeAppliesToExistingEntries() {
        let t0 = Date()
        store.add(captured("alt"), app: nil, now: t0)
        store.expire(now: t0.addingTimeInterval(2 * 3600), lifetime: 24 * 3600)
        XCTAssertEqual(store.entries.count, 1)
        store.expire(now: t0.addingTimeInterval(2 * 3600), lifetime: 3600)
        XCTAssertTrue(store.entries.isEmpty)
    }

    func testPauseBlocksCaptureAndContentStaysOutAfterwards() {
        let t0 = Date()
        store.poll(pb, now: t0)
        store.pause(now: t0)
        pb.clearContents(); pb.setString("geheim", forType: .string)
        store.poll(pb, now: t0.addingTimeInterval(10))
        pb.clearContents(); pb.setString("geheim2", forType: .string)  // direkt vor Pausenende, ohne Poll dazwischen
        store.poll(pb, now: t0.addingTimeInterval(ClipboardStore.pauseDuration))
        XCTAssertNil(store.pausedUntil)
        store.poll(pb, now: t0.addingTimeInterval(ClipboardStore.pauseDuration + 1))
        XCTAssertTrue(store.entries.isEmpty)
        pb.clearContents(); pb.setString("danach", forType: .string)
        store.poll(pb, now: t0.addingTimeInterval(ClipboardStore.pauseDuration + 2))
        XCTAssertEqual(store.entries.map(\.text), ["danach"])
    }

    func testEndPauseDoesNotCaptureContentCopiedDuringPause() {
        store.poll(pb)
        store.pause()
        pb.clearContents(); pb.setString("geheim", forType: .string)
        store.endPause(pb)
        store.poll(pb)
        XCTAssertNil(store.pausedUntil)
        XCTAssertTrue(store.entries.isEmpty)
    }

    func testClearWhileBlockedDeletesFileAndRestoresSaving() async throws {
        try Data("geheim, kein JSON".utf8).write(to: indexFile)
        let orphan = tmp.appendingPathComponent("images/alt.png")
        try Data([1]).write(to: orphan)
        store.load()
        for _ in 0..<200 where !store.unreadable { try await Task.sleep(nanoseconds: 10_000_000) }
        XCTAssertTrue(store.unreadable)
        store.flush()
        XCTAssertEqual(try Data(contentsOf: indexFile), Data("geheim, kein JSON".utf8), "blockiert: nicht überschreiben")

        store.clear(includingPinned: false)
        XCTAssertFalse(store.unreadable)
        XCTAssertFalse(FileManager.default.fileExists(atPath: orphan.path))
        XCTAssertFalse(String(decoding: try Data(contentsOf: indexFile), as: UTF8.self).contains("geheim"))

        copy("neu")
        store.flush()
        let disk: ([ClipEntry], Bool) = PersistedList.load(indexFile, keepBackup: false)
        XCTAssertEqual(disk.0.map(\.text), ["neu"])
    }

    func testStorageIsExcludedFromBackup() throws {
        XCTAssertEqual(try tmp.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup, true)
    }
}

@MainActor
final class ShakeDetectorTests: XCTestCase {
    func testReversalsPortedAsserts() {
        XCTAssertEqual(ShakeDetector.reversals([0, 50, 0, 50, 0, 50], minSegment: 40), 4)
        XCTAssertEqual(ShakeDetector.reversals([0, 10, 0, 10, 0, 10], minSegment: 40), 0)
        XCTAssertEqual(ShakeDetector.reversals([0, 20, 60, 100, 200], minSegment: 40), 0)
        XCTAssertEqual(ShakeDetector.reversals([0, 50, 100, 40, 90, 20], minSegment: 40), 3)
        XCTAssertEqual(ShakeDetector.minSegment(sensitivity: 0.5), 40)
    }

    func testReversalsEdgeCases() {
        XCTAssertEqual(ShakeDetector.reversals([], minSegment: 40), 0)
        XCTAssertEqual(ShakeDetector.reversals([5], minSegment: 40), 0)
        XCTAssertEqual(ShakeDetector.reversals([0, 0, 0, 0], minSegment: 40), 0)
        XCTAssertEqual(ShakeDetector.reversals([0, 40, 0], minSegment: 40), 1, "genau minSegment zählt")
        XCTAssertEqual(ShakeDetector.reversals([0, 39, 0], minSegment: 40), 0)
        XCTAssertEqual(ShakeDetector.reversals([100, 50, 100, 50], minSegment: 40), 2, "Start nach links")
    }

    func testMinSegmentClamps() {
        XCTAssertEqual(ShakeDetector.minSegment(sensitivity: 0), 60)
        XCTAssertEqual(ShakeDetector.minSegment(sensitivity: 1), 20)
        XCTAssertEqual(ShakeDetector.minSegment(sensitivity: -5), 60)
        XCTAssertEqual(ShakeDetector.minSegment(sensitivity: 9), 20)
    }
}
