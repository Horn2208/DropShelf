import XCTest
import AppKit
import SwiftUI
import PDFKit
import CoreText
import AVFoundation

private final class Log: @unchecked Sendable { var entries: [String] = [] }

private struct Probe: NSViewRepresentable {
    let log: Log
    func makeCoordinator() -> Log { log }
    func makeNSView(context: Context) -> NSView { context.coordinator.entries.append("make"); return NSView() }
    func updateNSView(_ v: NSView, context: Context) {}
    static func dismantleNSView(_ v: NSView, coordinator: Log) { coordinator.entries.append("dismantle") }
}

/// Hostless: Modell, Abläufe und View-Abbau ohne Fenster; nur eigener Temp-Ordner, `cacheDir` auf Temp.
@MainActor
final class EditWindowsTests: XCTestCase {
    private var tmp: URL!
    private var cache: URL!
    private let fm = FileManager.default

    override func setUp() async throws {
        tmp = fm.temporaryDirectory.appendingPathComponent("dropshelf-editwindows-" + UUID().uuidString)
        cache = tmp.appendingPathComponent("cache")
        try fm.createDirectory(at: tmp, withIntermediateDirectories: true)
    }

    override func tearDown() async throws { try? fm.removeItem(at: tmp) }

    private func file(_ name: String) -> URL { tmp.appendingPathComponent(name) }

    private func makePDF(_ name: String, pages: [String]) -> URL {
        let url = file(name)
        var box = CGRect(x: 0, y: 0, width: 300, height: 200)
        let ctx = CGContext(url as CFURL, mediaBox: &box, nil)!
        for text in pages {
            ctx.beginPDFPage(nil)
            ctx.textPosition = CGPoint(x: 20, y: 100)
            CTLineDraw(CTLineCreateWithAttributedString(
                NSAttributedString(string: text, attributes: [.font: NSFont.systemFont(ofSize: 24)])), ctx)
            ctx.endPDFPage()
        }
        ctx.closePDF()
        return url
    }

    private func text(_ p: PDFPage?) -> String { (p?.string ?? "").trimmingCharacters(in: .whitespacesAndNewlines) }
    private func texts(_ url: URL) throws -> [String] {
        let d = try XCTUnwrap(PDFDocument(url: url))
        return (0..<d.pageCount).map { text(d.page(at: $0)) }
    }

    // MARK: Menü

    func testWindowItemsNeedExactlyOneMatchingFile() {
        let pdf = file("a.pdf"), pdf2 = file("b.pdf"), mov = file("c.MOV"), mp3 = file("d.mp3"), txt = file("e.txt")
        XCTAssertEqual(EditMenu.plan([pdf]).pages, pdf)
        XCTAssertNil(EditMenu.plan([pdf]).trim)
        XCTAssertEqual(EditMenu.plan([txt, pdf]).pages, pdf)
        XCTAssertNil(EditMenu.plan([pdf, pdf2]).pages)
        XCTAssertEqual(EditMenu.plan([mov, pdf, txt]).trim, mov)
        XCTAssertNil(EditMenu.plan([mov, mp3]).trim)
        for ext in ["mov", "mp4", "m4v", "mp3", "m4a", "wav", "aif", "aiff", "caf"] {
            XCTAssertEqual(EditMenu.plan([file("x." + ext)]).trim, file("x." + ext), ext)
        }
        for ext in ["avi", "mkv", "flac", "ogg", "png", "pdf", ""] {
            XCTAssertNil(EditMenu.plan([file("x." + ext)]).trim, ext)
        }
    }

    func testWindowItemsInSubmenu() {
        let shelf = Shelf()
        func titles(_ urls: [URL]) -> [String] { EditMenu.menuItem(for: urls, shelf: shelf)?.submenu?.items.map(\.title) ?? [] }
        XCTAssertEqual(titles([file("a.pdf")]), ["Komprimieren", "Seiten verwalten …", "Text kopieren", "Text erkennen …", "Bezahl-QR …", "Namen vorschlagen …", "Optimieren"])
        XCTAssertEqual(titles([file("a.m4a")]), ["Kürzen …"])
        XCTAssertEqual(titles([file("a.pdf"), file("b.mp4")]), ["Komprimieren", "Seiten verwalten …", "Kürzen …", "Optimieren"])
        XCTAssertEqual(titles([file("a.mp4"), file("b.mp4")]), ["Optimieren"])
    }

    func testNoStrongWarningForBusyFiles() async throws {
        let jobs = ConvertJobs(target: { $0 }), shelf = Shelf(), a = file("a.pdf")
        var asked = 0
        jobs.run([a], shelf: shelf, failure: "x") { try await Task.sleep(for: .milliseconds(80)); return .init() }
        EditMenu.compress([a], level: .high, shelf: shelf, jobs: jobs) { _ in asked += 1; return false }
        XCTAssertEqual(asked, 0)
        for _ in 0..<200 where !jobs.busy.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
        EditMenu.compress([a], level: .high, shelf: shelf, jobs: jobs) { _ in asked += 1; return false }
        XCTAssertEqual(asked, 1)
        XCTAssertTrue(jobs.busy.isEmpty, "Abbrechen startet nichts")
    }

    func testRunReportsWhetherItStarted() async throws {
        let jobs = ConvertJobs(target: { $0 }), shelf = Shelf(), a = file("a.pdf")
        XCTAssertTrue(jobs.run([a], shelf: shelf, failure: "x") { .init() })
        XCTAssertFalse(jobs.run([a], shelf: shelf, failure: "x") { .init() })
        for _ in 0..<200 where !jobs.busy.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
    }

    func testMergeJobFolderButtonSkipsBrokenFirstFile() throws {
        let locked = file("gesperrt")
        try fm.createDirectory(at: locked, withIntermediateDirectories: true)
        let a = makePDF("gesperrt/a.pdf", pages: ["A"]), b = makePDF("gesperrt/b.pdf", pages: ["B"])
        let broken = file("0.pdf"); try Data("kein pdf".utf8).write(to: broken)
        try fm.setAttributes([.posixPermissions: 0o555], ofItemAtPath: locked.path)
        defer { try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: locked.path) }
        let o = try EditMenu.mergeJob([broken, a, b], cacheDir: cache)
        XCTAssertEqual(o.folderFor, a)
        XCTAssertEqual(o.add.first?.lastPathComponent, "a (zusammengefügt).pdf")
    }

    // MARK: Seiten-Modell

    private func model(_ pages: [String] = ["S1", "S2", "S3", "S4"]) throws -> PDFPagesModel {
        try PDFPagesModel(url: makePDF("m-\(UUID().uuidString).pdf", pages: pages))
    }

    private func order(_ m: PDFPagesModel) -> [String] { m.pages.indices.map { text(m.page(at: $0)) } }
    private func select(_ m: PDFPagesModel, _ indices: [Int]) {
        m.selection.clear()
        for i in indices { m.selection.click(m.pages[i].id, command: true) }
    }

    func testModelRejectsUnreadableAndLocked() throws {
        let broken = file("kaputt.pdf"); try Data("kein pdf".utf8).write(to: broken)
        let locked = file("zu.pdf")
        XCTAssertTrue(try XCTUnwrap(PDFDocument(url: makePDF("q.pdf", pages: ["A"])))
            .write(to: locked, withOptions: [.userPasswordOption: "geheim", .ownerPasswordOption: "chef"]))
        for url in [broken, locked, file("fehlt.pdf")] {
            XCTAssertThrowsError(try PDFPagesModel(url: url), url.lastPathComponent) {
                XCTAssertEqual(($0 as? PDFToolsError)?.errorDescription, PDFToolsError.unreadable.errorDescription)
            }
        }
    }

    func testModelSelection() throws {
        let m = try model()
        XCTAssertEqual(m.selected, [])
        m.selection.click(m.pages[2].id)
        m.selection.click(m.pages[0].id, command: true)
        XCTAssertEqual(m.selected, [0, 2])
        m.selection.click(m.pages[1].id)
        m.selection.click(m.pages[3].id, shift: true)
        XCTAssertEqual(m.selected, [1, 2, 3])
    }

    func testModelMoveKeepsRelativeOrderAndStopsAtEdges() throws {
        let m = try model()
        XCTAssertFalse(m.canMove(-1)); XCTAssertFalse(m.canMove(1))
        select(m, [1, 2])
        m.move(-1)
        XCTAssertEqual(order(m), ["S2", "S3", "S1", "S4"])
        XCTAssertEqual(m.selected, [0, 1])
        XCTAssertFalse(m.canMove(-1))
        m.move(-1)
        XCTAssertEqual(order(m), ["S2", "S3", "S1", "S4"])
        m.move(1); m.move(1)
        XCTAssertEqual(order(m), ["S1", "S4", "S2", "S3"])
        XCTAssertFalse(m.canMove(1))

        let g = try model()
        select(g, [0, 2])  // erste steht schon am Rand, die andere rückt nach
        g.move(-1)
        XCTAssertEqual(order(g), ["S1", "S3", "S2", "S4"])
        XCTAssertEqual(g.selected, [0, 1])
        // Auswahlbereich folgt der neuen Reihenfolge.
        g.selection.click(g.pages[0].id); g.selection.click(g.pages[2].id, shift: true)
        XCTAssertEqual(g.selected, [0, 1, 2])
    }

    func testModelDeleteNeverRemovesAllPages() throws {
        let m = try model(["A", "B", "C"])
        XCTAssertFalse(m.canDelete)
        select(m, [0, 1, 2])
        XCTAssertFalse(m.canDelete)
        m.delete()
        XCTAssertEqual(order(m), ["A", "B", "C"])
        select(m, [0, 2])
        XCTAssertTrue(m.canDelete)
        m.delete()
        XCTAssertEqual(order(m), ["B"])
        XCTAssertEqual(m.selected, [])
        XCTAssertTrue(m.isDirty)
        select(m, [0])
        XCTAssertFalse(m.canDelete)
    }

    /// Zuletzt angeklickte Seite, sonst die erste ausgewählte; ohne Auswahl bleibt die Vorschau stehen.
    func testPreviewPage() throws {
        let m = try model()
        XCTAssertEqual(m.preview, 0, "beim Öffnen die erste Seite")
        let ids = m.pages.map(\.id)
        m.click(ids[2])
        XCTAssertEqual(m.preview, 2)
        m.click(ids[3], shift: true)
        XCTAssertEqual(m.selected, [2, 3])
        XCTAssertEqual(m.preview, 3, "Ende des Bereichs")
        m.click(ids[3], command: true)
        XCTAssertEqual(m.preview, 2, "abgewählt: erste ausgewählte")
        m.click(ids[2], command: true)
        XCTAssertEqual(m.selected, [])
        XCTAssertEqual(m.preview, 2, "ohne Auswahl bleibt sie stehen")
        m.click(ids[2]); m.move(1)
        XCTAssertEqual(m.preview, 3, "wandert mit der Seite")
        m.delete()
        XCTAssertEqual(m.preview, 2, "letzte Seite gelöscht: Nachbarin")
        m.click(ids[1]); m.delete()
        XCTAssertEqual(m.preview, 1, "nachgerückte Seite")
        m.step(-1)
        XCTAssertEqual([m.selected, [m.preview]], [[1], [1]], "ohne Auswahl zuerst die gezeigte")
        m.step(-1); m.step(-1)
        XCTAssertEqual([m.selected, [m.preview]], [[0], [0]])
    }

    func testModelDirtyState() throws {
        let m = try model()
        XCTAssertFalse(m.isDirty)
        select(m, [1])
        XCTAssertFalse(m.isDirty, "Auswahl allein ändert nichts")
        m.rotate(by: 90)
        XCTAssertTrue(m.isDirty)
        XCTAssertEqual(m.page(at: 1)?.rotation, 90)
        XCTAssertEqual(m.pages[1].rotation, 90)
        m.rotate(by: -90)
        XCTAssertFalse(m.isDirty)
        m.move(1); XCTAssertTrue(m.isDirty)
        m.move(-1); XCTAssertFalse(m.isDirty)
    }

    func testModelSaveAndExtract() throws {
        let m = try model()
        let before = try Data(contentsOf: m.source)
        select(m, [3, 1])
        m.rotate(by: 90)
        let x = try m.extract(cacheDir: cache)
        XCTAssertTrue(x.url.lastPathComponent.hasSuffix("(Auszug).pdf"))
        XCTAssertEqual(try texts(x.url).count, 2)
        XCTAssertEqual(PDFDocument(url: x.url)?.page(at: 0)?.rotation, 90)
        XCTAssertTrue(m.isDirty, "Extrahieren speichert die Änderungen nicht")
        XCTAssertEqual(order(m), ["S1", "S2", "S3", "S4"])

        let s = try m.save(cacheDir: cache)
        XCTAssertTrue(s.url.lastPathComponent.hasSuffix("(bearbeitet).pdf"))
        XCTAssertFalse(m.isDirty)
        XCTAssertEqual(PDFDocument(url: s.url)?.page(at: 1)?.rotation, 90)
        XCTAssertEqual(try Data(contentsOf: m.source), before, "Original bleibt unverändert")

        m.selection.clear()
        XCTAssertThrowsError(try m.extract(cacheDir: cache), "ohne Auswahl")
    }

    // MARK: Interne Links

    /// S1 → S3, S1 → S4 (Aktion), S1 → Web, S4 → S1; frisch von der Platte, Anmerkungen noch nicht geladen.
    private func makeLinkedPDF() throws -> URL {
        let base = try XCTUnwrap(PDFDocument(url: makePDF("basis-\(UUID().uuidString).pdf", pages: ["S1", "S2", "S3", "S4"])))
        let d = PDFDocument()
        for i in 0..<base.pageCount { d.insert(try XCTUnwrap(base.page(at: i)), at: d.pageCount) }
        func link(_ from: Int, _ x: CGFloat) throws -> PDFAnnotation {
            let l = PDFAnnotation(bounds: CGRect(x: x, y: 10, width: 40, height: 20), forType: .link, withProperties: nil)
            try XCTUnwrap(d.page(at: from)).addAnnotation(l)
            return l
        }
        func dest(_ i: Int) throws -> PDFDestination { PDFDestination(page: try XCTUnwrap(d.page(at: i)), at: .zero) }
        try link(0, 10).destination = dest(2)
        try link(0, 60).action = PDFActionGoTo(destination: dest(3))
        try link(0, 110).action = PDFActionURL(url: URL(string: "https://example.com")!)
        try link(3, 10).destination = dest(0)
        let url = file("links-\(UUID().uuidString).pdf")
        XCTAssertTrue(d.write(to: url))
        return url
    }

    /// Je Seite (am Text erkannt) die Texte der Zielseiten ihrer internen Links.
    private func links(_ url: URL) throws -> [String: [String]] {
        let d = try XCTUnwrap(PDFDocument(url: url))
        var r: [String: [String]] = [:]
        for i in 0..<d.pageCount {
            let p = try XCTUnwrap(d.page(at: i))
            r[text(p)] = p.annotations.filter { $0.type == "Link" }
                .compactMap { (($0.action as? PDFActionGoTo)?.destination ?? $0.destination)?.page }
                .map { text($0) }.sorted()
        }
        return r
    }

    private func webLinks(_ url: URL) throws -> Int {
        let d = try XCTUnwrap(PDFDocument(url: url))
        return (0..<d.pageCount).flatMap { d.page(at: $0)!.annotations }.filter { $0.action is PDFActionURL }.count
    }

    func testLinkFixture() throws {
        let src = try makeLinkedPDF()
        XCTAssertEqual(try links(src), ["S1": ["S3", "S4"], "S2": [], "S3": [], "S4": ["S1"]])
        XCTAssertEqual(try webLinks(src), 1)
    }

    func testLinksSurviveMoveAndRotate() throws {
        let m = try PDFPagesModel(url: makeLinkedPDF())
        select(m, [2, 3])
        m.move(-1); m.move(-1)
        m.rotate(by: 90)
        let out = try m.save(cacheDir: cache).url
        XCTAssertEqual(try texts(out), ["S3", "S4", "S1", "S2"])
        XCTAssertEqual(try links(out), ["S1": ["S3", "S4"], "S2": [], "S3": [], "S4": ["S1"]])
        XCTAssertEqual(try webLinks(out), 1)
    }

    func testLinksAfterDeletingPages() throws {
        let m = try PDFPagesModel(url: makeLinkedPDF())
        select(m, [1])
        m.delete()
        XCTAssertEqual(try links(m.save(cacheDir: cache).url), ["S1": ["S3", "S4"], "S3": [], "S4": ["S1"]])
        // Gelöschtes Linkziel: der Link darf nicht auf eine andere Seite zeigen.
        select(m, [1])
        m.delete()
        let out = try m.save(cacheDir: cache).url
        XCTAssertEqual(try links(out), ["S1": ["S4"], "S4": ["S1"]])
        XCTAssertEqual(try webLinks(out), 1)
    }

    func testLinksInExtract() throws {
        let m = try PDFPagesModel(url: makeLinkedPDF())
        select(m, [1]); m.move(1); m.move(1)  // S1, S3, S4, S2
        select(m, [0, 2])                      // Auszug S1, S4
        let out = try m.extract(cacheDir: cache).url
        XCTAssertEqual(try texts(out), ["S1", "S4"])
        XCTAssertEqual(try links(out), ["S1": ["S4"], "S4": ["S1"]])
        XCTAssertEqual(try webLinks(out), 1)
        // Das Dokument im Fenster bleibt dabei unversehrt.
        XCTAssertEqual(try links(m.save(cacheDir: cache).url), ["S1": ["S3", "S4"], "S2": [], "S3": [], "S4": ["S1"]])
    }

    // MARK: Kürzen

    private func session(_ log: Log) -> TrimSession {
        TrimSession(start: { log.entries.append("start \($0.duration.seconds)") },
                    report: { log.entries.append("report " + $0) }, close: { log.entries.append("close") })
    }

    func testTrimSessionClosesOnce() {
        let r = CMTimeRange(start: .zero, duration: CMTime(seconds: 1, preferredTimescale: 600))
        let a = Log(), s = session(a)
        s.trim(r); s.cancel(); s.fail("zu spät"); s.trim(r)
        XCTAssertEqual(a.entries, ["start 1.0", "close"])
        let b = Log(), c = session(b)
        c.cancel(); c.cancel(); c.trim(r)
        XCTAssertEqual(b.entries, ["close"])
        let d = Log(), e = session(d)
        e.fail("kaputt"); e.cancel()
        XCTAssertEqual(d.entries, ["report kaputt", "close"])
    }

    /// WAV/AIFF/CAF (PCM) oder M4A (AAC), 3 s.
    private func tone(_ ext: String) throws -> URL {
        let url = file("Ton." + ext)
        let fmt = AVAudioFormat(standardFormatWithSampleRate: 44100, channels: 2)!
        let n = AVAudioFrameCount(44100 * 3)
        let buf = AVAudioPCMBuffer(pcmFormat: fmt, frameCapacity: n)!
        buf.frameLength = n
        for c in 0..<2 { for i in 0..<Int(n) { buf.floatChannelData![c][i] = 0.25 * Float(sin(2 * .pi * 440 * Double(i) / 44100)) } }
        var settings: [String: Any] = [AVSampleRateKey: 44100, AVNumberOfChannelsKey: 2]
        if ext == "m4a" {
            settings[AVFormatIDKey] = kAudioFormatMPEG4AAC
        } else {
            settings[AVFormatIDKey] = kAudioFormatLinearPCM
            settings[AVLinearPCMBitDepthKey] = 16
            settings[AVLinearPCMIsFloatKey] = false
            settings[AVLinearPCMIsBigEndianKey] = ext.hasPrefix("aif")
        }
        try autoreleasepool {  // Datei wird beim Freigeben abgeschlossen
            try AVAudioFile(forWriting: url, settings: settings).write(from: buf)
        }
        return url
    }

    /// 2-s-Clip, 64x64, 10 fps.
    private func clip(_ ext: String, _ type: AVFileType) async throws -> URL {
        let url = file("Clip." + ext)
        let w = try AVAssetWriter(outputURL: url, fileType: type)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: 64, AVVideoHeightKey: 64,
            AVVideoCompressionPropertiesKey: [AVVideoMaxKeyFrameIntervalKey: 1]])
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: 64, kCVPixelBufferHeightKey as String: 64])
        w.add(input)
        XCTAssertTrue(w.startWriting())
        w.startSession(atSourceTime: .zero)
        for i in 0..<20 {
            var pb: CVPixelBuffer?
            CVPixelBufferCreate(nil, 64, 64, kCVPixelFormatType_32BGRA, nil, &pb)
            let b = try XCTUnwrap(pb)
            CVPixelBufferLockBaseAddress(b, [])
            memset(CVPixelBufferGetBaseAddress(b), 0x80, CVPixelBufferGetBytesPerRow(b) * 64)
            CVPixelBufferUnlockBaseAddress(b, [])
            for _ in 0..<1000 where !input.isReadyForMoreMediaData { try await Task.sleep(for: .milliseconds(10)) }
            XCTAssertTrue(adaptor.append(b, withPresentationTime: CMTime(value: Int64(i), timescale: 10)))
        }
        input.markAsFinished()
        await w.finishWriting()
        XCTAssertEqual(w.status, .completed, "\(String(describing: w.error))")
        return url
    }

    /// Beleg für jede Endung, bei der „Kürzen …“ erscheint: abspielbar und über den Auftrag wirklich schneidbar.
    func testEveryOfferedExtensionCanBeTrimmed() async throws {
        let mp3Source = try tone("caf")
        var sources = [mp3Source, try tone("wav"), try tone("aif"), try tone("aiff"), try tone("m4a")]
        sources.append(try await ConverterRegistry.convert(mp3Source, to: .mp3, mode: .cache, cacheDir: file("quellen")))
        sources.append(try await clip("mov", .mov))
        sources.append(try await clip("mp4", .mp4))
        sources.append(try await clip("m4v", .m4v))
        XCTAssertEqual(Set(sources.map(\.pathExtension)), EditMenu.trimExtensions)
        let range = CMTimeRange(start: CMTime(seconds: 0.5, preferredTimescale: 600),
                                end: CMTime(seconds: 1.5, preferredTimescale: 600))
        let c = cache!
        for src in sources {
            let ext = src.pathExtension
            let playable = try await AVURLAsset(url: src).load(.isPlayable)
            XCTAssertTrue(playable, ext)
            let before = try Data(contentsOf: src)
            let o = try await withTimeout { try await EditMenu.trimJob(src, range: range, cacheDir: c) }
            let out = try XCTUnwrap(o.add.first, ext)
            XCTAssertNotEqual(out, src, ext)
            XCTAssertTrue(out.lastPathComponent.contains("gekürzt"), ext)
            XCTAssertNil(o.notice, ext)
            XCTAssertNil(o.folderFor, ext)
            let seconds = try await AVURLAsset(url: out).load(.duration).seconds
            XCTAssertEqual(seconds, 1.0, accuracy: 0.15, ext)
            XCTAssertEqual(try Data(contentsOf: src), before, "\(ext): Original verändert")
        }
    }

    func testEmptyTrimRangeShowsBanner() async throws {
        let jobs = ConvertJobs(target: { $0 }), shelf = Shelf(), src = try tone("wav"), c = cache!
        let empty = CMTimeRange(start: CMTime(seconds: 2, preferredTimescale: 600), duration: .zero)
        jobs.run([src], shelf: shelf, failure: "Kürzen fehlgeschlagen") { try await EditMenu.trimJob(src, range: empty, cacheDir: c) }
        for _ in 0..<500 where !jobs.busy.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(jobs.banners[shelf.id]?.text, "Kürzen fehlgeschlagen: Der gewählte Bereich ist leer.")
        XCTAssertTrue(shelf.items.isEmpty)
    }

    // MARK: View-Abbau und Kürzen-Modell (ohne Fenster)

    private func host<V: View>(_ v: V) -> NSHostingController<AnyView> {
        let h = NSHostingController(rootView: AnyView(v))
        h.view.frame = NSRect(x: 0, y: 0, width: 400, height: 300)
        h.view.layoutSubtreeIfNeeded()
        return h
    }

    func testDismantleReallyRemovesViews() async throws {
        let log = Log(), h = host(Probe(log: log))
        for _ in 0..<100 where log.entries.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(log.entries, ["make"])
        EditWindow.dismantle(h)
        for _ in 0..<100 where log.entries.count < 2 { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(log.entries, ["make", "dismantle"])
    }

    func testTrimViewReportsUnplayableFile() async throws {
        let broken = file("kaputt.mp4"); try Data("kein video".utf8).write(to: broken)
        let log = Log(), h = host(TrimView(model: TrimModel(url: broken), session: session(log)))
        for _ in 0..<500 where log.entries.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(log.entries, ["report „kaputt.mp4“ kann nicht abgespielt werden. Die Datei ist beschädigt oder das Format wird nicht unterstützt.", "close"])
        EditWindow.dismantle(h)
    }

    private func wait(_ what: String, until ok: () -> Bool) async throws {
        for _ in 0..<500 where !ok() { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertTrue(ok(), what)
    }

    /// Fenster zu: kein Ton, keine Meldung, und nichts hält Modell und Player fest.
    func testTrimViewLetsGoWhenDismantled() async throws {
        let log = Log()
        weak var model: TrimModel?
        weak var player: AVPlayer?
        let h: NSHostingController<AnyView>
        do {
            let m = TrimModel(url: try tone("wav"))
            m.player.volume = 0
            model = m; player = m.player
            h = host(TrimView(model: m, session: session(log)))
            try await wait("geladen") { m.selection != nil && !m.peaks.isEmpty }
            m.toggle()
            try await wait("spielt") { m.player.timeControlStatus == .playing }
        }
        EditWindow.dismantle(h)
        try await wait("Modell frei") { model == nil }
        try await wait("Player frei") { player == nil }
        XCTAssertEqual(log.entries, [])
    }

    func testTrimViewSilentWhenDismantledWhileLoading() async throws {
        let broken = file("kaputt.mp4"); try Data("kein video".utf8).write(to: broken)
        let log = Log()
        EditWindow.dismantle(host(TrimView(model: TrimModel(url: broken), session: session(log))))
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(log.entries, [])
    }

    func testTrimModelPlaysOnlySelection() async throws {
        let m = TrimModel(url: try tone("wav"))
        m.player.volume = 0
        try await m.load()
        defer { m.close() }
        XCTAssertEqual(m.peaks.count, 400)
        m.move(.start, to: 1); m.move(.end, to: 1.5)
        XCTAssertEqual(m.time, 1.5, "Vorschau zeigt die bewegte Grenze")
        m.toggle()
        XCTAssertEqual(m.time, 1, "am Ende: wieder von vorn")
        try await wait("spielt") { m.time > 1.1 }
        try await wait("hält am Ende des Ausschnitts") { !m.playing }
        XCTAssertEqual(m.time, 1.5)
        XCTAssertEqual(m.player.currentTime().seconds, 1.5, accuracy: 0.1)
        m.toggle()
        try await wait("spielt erneut") { m.time > 1.05 && m.playing }
        m.move(.playhead, to: 2.5)
        XCTAssertFalse(m.playing, "außerhalb des Ausschnitts läuft nichts")
        XCTAssertEqual(m.time, 2.5)
        m.move(.playhead, to: 99)
        XCTAssertEqual(m.time, m.selection?.duration)
        let log = Log(), r = try XCTUnwrap(m.selection).range
        session(log).trim(r)
        XCTAssertEqual(log.entries, ["start 0.5", "close"])
    }

    /// Echte Tastenereignisse im unsichtbaren Fenster: Pfeile, Leertaste, Enter.
    func testTrimViewKeyboard() async throws {
        _ = NSApplication.shared
        let log = Log(), m = TrimModel(url: try tone("wav"))
        m.player.volume = 0
        let (win, h) = EditWindow.makeWindow(AnyView(TrimView(model: m, session: session(log))), title: "",
                                             size: NSSize(width: 860, height: 580), min: .zero)
        win.alphaValue = 0
        win.setFrameOrigin(NSPoint(x: -20_000, y: -20_000))
        win.makeKeyAndOrderFront(nil)  // sonst kommen keine Tasten an; die App bleibt inaktiv
        defer { EditWindow.dismantle(h); win.close() }
        func press(_ code: UInt16, _ c: String, _ flags: NSEvent.ModifierFlags = []) async throws {
            NSApp.sendEvent(try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: win.windowNumber,
                                                           context: nil, characters: c, charactersIgnoringModifiers: c, isARepeat: false, keyCode: code)))
            try await Task.sleep(for: .milliseconds(100))
        }
        let right = String(try XCTUnwrap(UnicodeScalar(NSRightArrowFunctionKey)))
        try await wait("geladen") { !m.peaks.isEmpty }
        try await Task.sleep(for: .milliseconds(300))  // Fokus auf der Marke
        try await press(124, right, [.numericPad, .function])
        XCTAssertEqual(m.time, 0.1, accuracy: 0.001)
        try await press(124, right, [.numericPad, .function, .shift])
        XCTAssertEqual(m.time, 1.1, accuracy: 0.001)
        try await press(49, " ")
        XCTAssertTrue(m.playing)
        try await press(36, "\r")
        XCTAssertEqual(log.entries, [], "ganze Datei: nichts zu speichern")
        m.move(.start, to: 2)
        try await Task.sleep(for: .milliseconds(300))
        try await press(36, "\r")
        XCTAssertEqual(log.entries.count, 2)
        XCTAssertEqual(log.entries.last, "close")
    }

    func testTrimModelLoadsFilmStrip() async throws {
        let m = TrimModel(url: try await clip("mov", .mov))
        try await m.load()
        defer { m.close() }
        XCTAssertEqual(m.videoSize, CGSize(width: 64, height: 64))
        XCTAssertEqual(m.frames.compactMap { $0 }.count, FilmStrip.count)
        XCTAssertTrue(m.peaks.isEmpty)
    }
}

// MARK: - Notiz

@MainActor
final class NoteTests: XCTestCase {
    func testFileName() {
        XCTAssertEqual(Note.fileName(for: ""), "Notiz")
        XCTAssertEqual(Note.fileName(for: "\n  \n\t\n"), "Notiz", "nur Leerzeilen")
        XCTAssertEqual(Note.fileName(for: "\n\n  Einkauf  \nMilch"), "Einkauf", "erste nicht leere Zeile")
        XCTAssertEqual(Note.fileName(for: "Zeile\r\nzwei"), "Zeile")
        XCTAssertEqual(Note.fileName(for: String(repeating: "a", count: 90)), String(repeating: "a", count: 40))
        XCTAssertEqual(Note.fileName(for: "a/b: c\td"), "a-b- c d")
        XCTAssertEqual(Note.fileName(for: ".geheim"), "geheim", "keine unsichtbare Datei")
        XCTAssertEqual(Note.fileName(for: "..."), "Notiz")
        XCTAssertEqual(Note.fileName(for: ". .geheim"), "geheim")
        XCTAssertEqual(Note.fileName(for: "Party 🎉"), "Party 🎉")
        let family = Note.fileName(for: String(repeating: "👨‍👩‍👧‍👦", count: 40))  // je 25 Bytes
        XCTAssertLessThanOrEqual(family.utf8.count, 200)
        XCTAssertTrue(family.allSatisfy { $0 == "👨‍👩‍👧‍👦" }, "keine zerschnittenen Zeichen")
    }

    func testSaveKeepsTextOnFailureAndDiscardsEmpty() {
        var written: [(String, String)] = [], delivered: [URL] = [], fail = true
        let url = URL(fileURLWithPath: "/tmp/x.txt")
        let model = NoteModel(write: { name, data in
            guard !fail else { return nil }
            written.append((name, String(decoding: data, as: UTF8.self))); return url
        }, deliver: { delivered.append($0) })

        model.text = " \n "
        XCTAssertTrue(model.save(), "leer: Fenster darf zu")
        model.text = "Titel\nText"
        XCTAssertFalse(model.save(), "Schreiben fehlgeschlagen: Fenster bleibt")
        XCTAssertEqual(model.text, "Titel\nText")
        XCTAssertTrue(delivered.isEmpty)
        fail = false
        XCTAssertTrue(model.save())
        XCTAssertEqual(written.map(\.0), ["Titel"])
        XCTAssertEqual(written.map(\.1), ["Titel\nText"])
        XCTAssertEqual(delivered, [url])
    }
}

// MARK: - Ablage benennen (Views in einem unsichtbaren Fenster, kein Panel)

@MainActor
final class ShelfRenameTests: XCTestCase {
    private var window: NSWindow!

    override func tearDown() async throws { window?.close(); window = nil }

    private func show(_ view: some View) {
        _ = NSApplication.shared
        window = NSWindow(contentRect: NSRect(origin: CGPoint(x: -20_000, y: -20_000), size: ShelfPanel.detailSize),
                          styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.alphaValue = 0
        window.contentView = NSHostingView(rootView: view)
        window.orderFrontRegardless()
    }

    private func wait(_ what: String, until ok: () -> Bool) async throws {
        for _ in 0..<300 where !ok() { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertTrue(ok(), what)
    }

    /// Eine liegen gebliebene Anfrage klappte die benannte Ablage nach jedem Zuklappen wieder auf.
    func testRenameRequestIsConsumedAndNamedShelfStaysCollapsed() async throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("umbenennen-\(UUID().uuidString).txt")
        try Data("x".utf8).write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        let shelf = Shelf(name: "Belege")
        shelf.add(file)
        shelf.appeared = true
        show(ShelfView(shelf: shelf) {})
        try await Task.sleep(for: .milliseconds(200))

        shelf.renameRequest = RenameRequest(url: file)  // Knopf „Umbenennen“, zugeklappt
        XCTAssertTrue(shelf.expanded, "das Namensfeld der Datei gibt es nur in der großen Ansicht")
        try await wait("Anfrage aus der kleinen Ansicht verbraucht") { shelf.renameRequest == nil }
        shelf.renameRequest = RenameRequest(url: file)  // und noch einmal bei offener großer Ansicht
        try await wait("Anfrage aus der großen Ansicht verbraucht") { shelf.renameRequest == nil }
        shelf.expanded = false
        try await Task.sleep(for: .milliseconds(600))
        XCTAssertFalse(shelf.expanded)
    }

    func testNameCountsWhileTypingAndEscRestoresIt() async throws {
        let shelf = Shelf(name: "Alt")
        var closed = 0
        show(ShelfNameField(shelf: shelf) { closed += 1 })
        try await wait("Feld hat den Fokus") { (self.window.firstResponder as? NSTextView)?.string == "Alt" }
        let editor = try XCTUnwrap(window.firstResponder as? NSTextView)
        editor.selectAll(nil)
        editor.insertText("Neu", replacementRange: NSRange(location: NSNotFound, length: 0))
        try await wait("ohne Enter gespeichert") { shelf.name == "Neu" }
        XCTAssertEqual(closed, 0)
        editor.doCommand(by: #selector(NSResponder.cancelOperation(_:)))
        try await wait("Esc schließt das Feld") { closed > 0 }
        XCTAssertEqual(shelf.name, "Alt")
    }

    /// Das echte Namensfeld mit Vorschlag bzw. ohne: Was tun Fokusverlust, Esc und Enter?
    private func nameEditor(_ suggestion: String?) async throws -> (Shelf, URL, NSTextView) {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("vorschlag-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("scan.txt")
        try Data("x".utf8).write(to: file)
        let shelf = Shelf()
        shelf.add(file)
        window?.close()
        show(NameField(url: file, shelf: shelf))
        try await Task.sleep(for: .milliseconds(100))
        shelf.renameRequest = RenameRequest(url: file, suggestion: suggestion)
        let want = suggestion ?? "scan"
        try await wait("Feld hat den Fokus") { (self.window.firstResponder as? NSTextView)?.string == want }
        return (shelf, file, try XCTUnwrap(window.firstResponder as? NSTextView))
    }

    private func names(_ shelf: Shelf) -> [String] { shelf.items.map(\.url.lastPathComponent) }

    func testSuggestionIsSelectedAndOnlyEnterRenames() async throws {
        var (shelf, file, editor) = try await nameEditor("2026-12-30 Telekom Rechnung")
        XCTAssertEqual(editor.selectedRange().length, (editor.string as NSString).length, "alles markiert")
        window.makeFirstResponder(nil)  // Klick woandershin
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(names(shelf), ["scan.txt"])
        XCTAssertTrue(FileManager.default.fileExists(atPath: file.path))

        (shelf, file, editor) = try await nameEditor("2026-12-30 Telekom Rechnung")
        editor.doCommand(by: #selector(NSResponder.cancelOperation(_:)))
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(names(shelf), ["scan.txt"])

        (shelf, file, editor) = try await nameEditor("2026-12-30 Telekom Rechnung")
        editor.doCommand(by: #selector(NSResponder.insertNewline(_:)))
        try await wait("Enter benennt um") { self.names(shelf) == ["2026-12-30 Telekom Rechnung.txt"] }
    }

    func testNormalRenameStillConfirmsOnFocusLoss() async throws {
        let (shelf, _, editor) = try await nameEditor(nil)
        editor.selectAll(nil)
        editor.insertText("neu", replacementRange: NSRange(location: NSNotFound, length: 0))
        try await Task.sleep(for: .milliseconds(100))
        window.makeFirstResponder(nil)
        try await wait("Fokusverlust benennt um") { self.names(shelf) == ["neu.txt"] }
    }

    /// Mehrere Dateien, zugeklappt: Das Feld gibt es erst in der großen Ansicht.
    func testSuggestionExpandsShelfWithSeveralFiles() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("vorschlag-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let shelf = Shelf()
        let files = (0..<40).map { dir.appendingPathComponent("datei-\($0).txt") }
        for f in files { try Data("x".utf8).write(to: f); shelf.add(f) }
        shelf.appeared = true
        show(ShelfView(shelf: shelf) {})
        try await Task.sleep(for: .milliseconds(200))
        shelf.renameRequest = RenameRequest(url: files[39], suggestion: "Vorschlag")  // weit unten
        XCTAssertTrue(shelf.expanded)
        try await wait("Feld der Datei außer Sicht offen") { (self.window.firstResponder as? NSTextView)?.string == "Vorschlag" }
        XCTAssertNil(shelf.renameRequest)
        XCTAssertTrue(FileManager.default.fileExists(atPath: files[39].path))
    }

}
