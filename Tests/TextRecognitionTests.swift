import XCTest
import AppKit
import CoreImage.CIFilterBuiltins
import UniformTypeIdentifiers

/// Hostless: eigener Temp-Ordner; die Zwischenablage wird nie berührt (`copy` ist immer ersetzt).
@MainActor
final class TextRecognitionTests: XCTestCase {
    private var tmp: URL!

    override func setUp() async throws {
        tmp = FileManager.default.temporaryDirectory.appendingPathComponent("dropshelf-ocr-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
    }

    override func tearDown() async throws { try? FileManager.default.removeItem(at: tmp) }

    private func context(_ w: Int, _ h: Int) -> CGContext {
        let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        ctx.setFillColor(.white)
        ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
        return ctx
    }

    private func draw(_ text: String, in ctx: CGContext, size: CGFloat, at point: CGPoint) {
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: [
            .font: NSFont.systemFont(ofSize: size), .foregroundColor: NSColor.black]))
        ctx.textPosition = point
        CTLineDraw(line, ctx)
    }

    private func textImage(_ text: String) -> CGImage {
        let ctx = context(900, 240)
        draw(text, in: ctx, size: 80, at: CGPoint(x: 40, y: 90))
        return ctx.makeImage()!
    }

    private func png(_ image: CGImage, _ name: String, orientation: Int = 1) -> URL {
        let url = tmp.appendingPathComponent(name)
        let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(dest, image, [kCGImagePropertyOrientation: orientation] as CFDictionary)
        XCTAssertTrue(CGImageDestinationFinalize(dest))
        return url
    }

    private func qr(_ payload: String) -> URL {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(payload.utf8)
        let code = filter.outputImage!.transformed(by: CGAffineTransform(scaleX: 12, y: 12))
        let image = CIContext().createCGImage(code, from: code.extent)!
        let ctx = context(image.width + 100, image.height + 100)  // heller Rand (Ruhezone)
        ctx.draw(image, in: CGRect(x: 50, y: 50, width: image.width, height: image.height))
        return png(ctx.makeImage()!, "qr-\(UUID()).png")
    }

    private func pdf(_ name: String, pages: Int, page: (CGContext, Int) -> Void) -> URL {
        let url = tmp.appendingPathComponent(name)
        var box = CGRect(x: 0, y: 0, width: 450, height: 120)
        let ctx = CGContext(url as CFURL, mediaBox: &box, nil)!
        for i in 0..<pages {
            ctx.beginPDFPage(nil)
            page(ctx, i)
            ctx.endPDFPage()
        }
        ctx.closePDF()
        return url
    }

    private func recognizedText(_ url: URL, file: StaticString = #filePath, line: UInt = #line) throws -> String {
        guard case .text(let s) = try TextRecognition.recognize(url).result else {
            XCTFail("kein Text", file: file, line: line)
            return ""
        }
        return s
    }

    func testClassify() {
        XCTAssertEqual(TextRecognition.classify(payload: " https://example.com/a\n"), .link(URL(string: "https://example.com/a")!))
        XCTAssertEqual(TextRecognition.classify(payload: "HTTP://example.com"), .link(URL(string: "HTTP://example.com")!))
        for s in ["WIFI:S:Netz;;", "mailto:a@example.com", "https://", "https://example.com und mehr"] {
            XCTAssertEqual(TextRecognition.classify(payload: s), .text(s), s)
        }
        XCTAssertEqual(TextRecognition.classify(payload: " \n"), .nothing)
    }

    func testJoinLines() {
        XCTAssertEqual(TextRecognition.joinLines([" a ", "", "b\n"]), "a\nb")
        XCTAssertEqual(TextRecognition.joinLines([]), "")
    }

    func testRecognizesDrawnText() throws {
        XCTAssertTrue(try recognizedText(png(textImage("Hallo Welt 2026"), "t.png")).contains("Hallo Welt 2026"))
    }

    /// Pixel liegen auf der Seite, erst die EXIF-Ausrichtung (6) stellt sie gerade.
    func testRespectsImageOrientation() throws {
        let turned = CIImage(cgImage: textImage("Hallo Welt 2026")).oriented(.left)
        let image = try XCTUnwrap(CIContext().createCGImage(turned, from: turned.extent))
        XCTAssertTrue(try recognizedText(png(image, "r.png", orientation: 6)).contains("Hallo Welt 2026"))
    }

    func testRecognizesQRCode() throws {
        XCTAssertEqual(try TextRecognition.recognize(qr("https://example.com/x")).result, .link(URL(string: "https://example.com/x")!))
        XCTAssertEqual(try TextRecognition.recognize(qr("nur Text")).result, .text("nur Text"))
    }

    func testImageWithNothing() throws {
        XCTAssertEqual(try TextRecognition.recognize(png(context(400, 300).makeImage()!, "leer.png")).result, .nothing)
    }

    func testTextPDFUsesOwnTextOfAllPages() throws {
        let url = pdf("text.pdf", pages: 22) { ctx, i in draw("Seite \(i + 1)", in: ctx, size: 40, at: CGPoint(x: 20, y: 40)) }
        XCTAssertTrue(try recognizedText(url).contains("Seite 22"))
        XCTAssertFalse(try TextRecognition.recognize(url).truncated)
    }

    func testScannedPDFIsRecognizedAndReportsCutOffPages() throws {
        let scan = textImage("Hallo Welt 2026")
        let url = pdf("scan.pdf", pages: 21) { ctx, i in
            if i == 0 { ctx.draw(scan, in: CGRect(x: 0, y: 0, width: 450, height: 120)) }
        }
        let found = try TextRecognition.recognize(url)
        XCTAssertTrue(found.truncated)
        guard case .text(let s) = found.result else { return XCTFail("kein Text") }
        XCTAssertTrue(s.contains("Hallo Welt 2026"))
    }

    func testTinyImageIsNothingNotAnError() throws {
        XCTAssertEqual(try TextRecognition.recognize(png(context(1, 1).makeImage()!, "punkt.png")).result, .nothing)
    }

    func testPosterPDFIsRecognized() throws {
        let scan = textImage("Hallo Welt 2026"), url = tmp.appendingPathComponent("plakat.pdf")
        var box = CGRect(x: 0, y: 0, width: 14400, height: 14400)
        let ctx = CGContext(url as CFURL, mediaBox: &box, nil)!
        ctx.beginPDFPage(nil)
        ctx.draw(scan, in: CGRect(x: 1000, y: 5000, width: 9000, height: 2400))
        ctx.endPDFPage()
        ctx.closePDF()
        XCTAssertTrue(try recognizedText(url).contains("Hallo Welt 2026"))
    }

    // MARK: Auftrag

    func testLockedPDFKeepsClipboardAndNamesPassword() async throws {
        let url = tmp.appendingPathComponent("zu.pdf")
        var box = CGRect(x: 0, y: 0, width: 200, height: 200)
        let ctx = CGContext(url as CFURL, mediaBox: &box, [kCGPDFContextUserPassword: "test", kCGPDFContextOwnerPassword: "test"] as CFDictionary)!
        ctx.beginPDFPage(nil)
        draw("geheim", in: ctx, size: 20, at: CGPoint(x: 20, y: 40))
        ctx.endPDFPage()
        ctx.closePDF()
        let jobs = ConvertJobs(target: { $0 }), shelf = Shelf()
        EditMenu.copyText([url], shelf: shelf, jobs: jobs) { _ in XCTFail("nichts kopieren") }
        try await waitUntilIdle(jobs)
        XCTAssertTrue(jobs.banners[shelf.id]?.text.contains("Passwort") == true)
    }

    private func waitUntilIdle(_ jobs: ConvertJobs) async throws {
        for _ in 0..<3000 where !jobs.busy.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertTrue(jobs.busy.isEmpty)
    }

    func testCopiesTextAndKeepsClipboardWhenNothingIsFound() async throws {
        let jobs = ConvertJobs(target: { $0 }), shelf = Shelf()
        var copied: [String] = []
        EditMenu.copyText([qr("nur Text")], shelf: shelf, jobs: jobs) { copied.append($0) }
        try await waitUntilIdle(jobs)
        XCTAssertEqual(copied, ["nur Text"])
        XCTAssertNil(jobs.banners[shelf.id])

        let empty = png(context(400, 300).makeImage()!, "leer.png")
        EditMenu.copyText([empty], shelf: shelf, jobs: jobs) { copied.append($0) }
        try await waitUntilIdle(jobs)
        XCTAssertEqual(copied, ["nur Text"])
        XCTAssertEqual(jobs.banners[shelf.id]?.text, "Kein Text erkannt in „leer.png“.")
        XCTAssertTrue(shelf.items.isEmpty)
    }

    /// Ablage während der Erkennung zu: Der Link landet im Ziel, das erst bei der Zustellung gefragt wird.
    func testQRLinkLandsCleanedInCurrentShelf() async throws {
        let old = Shelf(), new = Shelf()
        let jobs = ConvertJobs(target: { _ in new })
        EditMenu.copyText([qr("https://example.com/a?utm_source=x&id=1")], shelf: old, jobs: jobs) { _ in XCTFail("Link wird nicht kopiert") }
        try await waitUntilIdle(jobs)
        XCTAssertTrue(old.items.isEmpty)
        let file = try XCTUnwrap(new.items.first?.url)
        defer { try? FileManager.default.removeItem(at: file) }
        XCTAssertEqual(file.pathExtension, "webloc")
        let plist = try PropertyListSerialization.propertyList(from: Data(contentsOf: file), format: nil) as? [String: String]
        let expected = LinkCleaner.enabled ? "https://example.com/a?id=1" : "https://example.com/a?utm_source=x&id=1"
        XCTAssertEqual(plist?["URL"], expected)
    }

    func testActionNeedsExactlyOneImageOrPDF() {
        let u = { (n: String) in URL(fileURLWithPath: "/tmp/\(n)") }
        XCTAssertTrue(ShelfAction.copyText.canPerform([u("a.pdf")]))
        XCTAssertTrue(ShelfAction.copyText.canPerform([u("a.jpg")]))
        XCTAssertFalse(ShelfAction.copyText.canPerform([u("a.txt")]))
        XCTAssertFalse(ShelfAction.copyText.canPerform([u("a.png"), u("b.png")]))
        XCTAssertFalse(ShelfAction.copyText.canPerform([u("a.pdf"), u("b.txt")]))
        XCTAssertTrue(ShelfAction.copyText.usesSelection)
    }

    // MARK: Fenster „Text erkennen“

    private func codeWithText() -> URL {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data("https://example.com/x".utf8)
        let code = filter.outputImage!.transformed(by: CGAffineTransform(scaleX: 8, y: 8))
        let image = CIContext().createCGImage(code, from: code.extent)!
        let ctx = context(900, image.height + 260)
        ctx.draw(image, in: CGRect(x: 50, y: 210, width: image.width, height: image.height))
        draw("Hallo Welt 2026", in: ctx, size: 80, at: CGPoint(x: 40, y: 60))
        return png(ctx.makeImage()!, "qr-text.png")
    }

    func testQRImageWithTextGivesTextOnlyWithoutQRCode() throws {
        let url = codeWithText()
        XCTAssertEqual(try TextRecognition.recognize(url).result, .link(URL(string: "https://example.com/x")!))
        guard case .text(let s) = try TextRecognition.recognize(url, qrCode: false).result else { return XCTFail("kein Text") }
        XCTAssertTrue(s.contains("Hallo Welt 2026"))
    }

    func testMenuOffersTextWindowForExactlyOneImageOrPDF() {
        let u = { (n: String) in URL(fileURLWithPath: "/tmp/\(n)") }
        let has = { (urls: [URL]) in
            EditMenu.menuItem(for: urls, shelf: Shelf())?.submenu?.items.contains { $0.title == "Text erkennen …" } == true
        }
        XCTAssertTrue(has([u("a.png")]))
        XCTAssertTrue(has([u("a.pdf")]))
        XCTAssertFalse(has([u("a.png"), u("b.png")]))
        XCTAssertFalse(has([u("a.pdf"), u("b.txt")]))
        XCTAssertFalse(has([u("a.txt")]))
        XCTAssertFalse(has([u("a.mov")]))
    }

    func testWindowRecognizesAndCopiesTheEditedText() async {
        var copied: [String] = []
        let model = TextWindowModel(url: png(textImage("Hallo Welt 2026"), "t.png"), copy: { copied.append($0) })
        XCTAssertEqual(model.state, .recognizing)
        XCTAssertFalse(model.canUse)
        await model.recognize()
        XCTAssertEqual(model.state, .done)
        XCTAssertTrue(model.text.contains("Hallo Welt 2026"))
        XCTAssertTrue(model.canUse)
        XCTAssertFalse(model.isDirty)
        model.text = "geändert"
        XCTAssertTrue(model.isDirty)
        model.copyText()
        XCTAssertEqual(copied, ["geändert"])
        XCTAssertTrue(model.copied)
        model.text = " \n "
        XCTAssertFalse(model.canUse)
        model.copyText()
        XCTAssertNil(model.save())
        XCTAssertEqual(copied, ["geändert"])
    }

    func testResultNeverOverwritesTypedText() async {
        let model = TextWindowModel(url: png(textImage("Hallo Welt 2026"), "t.png"))
        model.text = "selbst getippt"
        XCTAssertFalse(model.canUse)  // während der Erkennung
        await model.recognize()
        XCTAssertTrue(model.text.hasPrefix("selbst getippt\n\n"))
        XCTAssertTrue(model.text.contains("Hallo Welt 2026"))
        XCTAssertTrue(model.isDirty)
    }

    func testWindowNothingFoundKeepsFieldUsable() async {
        let model = TextWindowModel(url: png(context(400, 300).makeImage()!, "leer.png"))
        await model.recognize()
        XCTAssertEqual(model.state, .nothing)
        XCTAssertEqual(model.status, "Kein Text gefunden")
        XCTAssertFalse(model.canUse)
        model.text = "von Hand"
        XCTAssertTrue(model.canUse)
    }

    func testWindowReportsErrorAndCutOffPages() async {
        let broken = tmp.appendingPathComponent("kaputt.png")
        try? Data("x".utf8).write(to: broken)
        let failed = TextWindowModel(url: broken)
        await failed.recognize()
        XCTAssertTrue(failed.status.hasPrefix("Texterkennung fehlgeschlagen"))

        let long = TextWindowModel(url: pdf("lang.pdf", pages: 21) { _, _ in })
        await long.recognize()
        XCTAssertTrue(long.truncated)
        XCTAssertTrue(long.status.contains("ersten \(TextRecognition.maxPages) Seiten"))
    }

    func testCancelledRecognitionIsIgnored() async {
        let model = TextWindowModel(url: png(textImage("Hallo Welt 2026"), "t.png"))
        let task = Task { await model.recognize() }
        task.cancel()
        await task.value
        XCTAssertEqual(model.state, .recognizing)
        XCTAssertEqual(model.text, "")
    }

    /// Echter Cache (wie bei der Notiz): eigene Dateien danach löschen.
    func testSaveWritesNewUTF8FileNamedAfterSource() throws {
        let source = tmp.appendingPathComponent("Über Äpfel.png")
        let model = TextWindowModel(url: source)
        model.finish(.success((.text("Grüße ß €"), false)))
        let a = try XCTUnwrap(model.save()), b = try XCTUnwrap(model.save())
        defer { [a, b].forEach { try? FileManager.default.removeItem(at: $0) } }
        XCTAssertNotEqual(a, b)
        XCTAssertEqual(a.pathExtension, "txt")
        XCTAssertTrue(a.lastPathComponent.precomposedStringWithCanonicalMapping.hasPrefix("Über Äpfel "))
        XCTAssertEqual(try String(contentsOf: a, encoding: .utf8), "Grüße ß €")
        XCTAssertFalse(model.isDirty)
    }

    func testFailedSaveKeepsTextAndSaysSo() {
        let model = TextWindowModel(url: tmp.appendingPathComponent("a.png"), write: { _, _ in nil })
        model.finish(.success((.text("bleibt"), false)))
        model.text = "bleibt hier"
        XCTAssertNil(model.save())
        XCTAssertEqual(model.text, "bleibt hier")
        XCTAssertTrue(model.isDirty)
        XCTAssertFalse(model.message.isEmpty)
    }
}
