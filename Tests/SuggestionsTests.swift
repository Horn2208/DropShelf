import XCTest
import AppKit
import PDFKit
import UniformTypeIdentifiers

/// Hostless: eigener Temp-Ordner; Zwischenablage und gespeicherte Einstellungen bleiben unberührt
/// (`register(defaults:)` gilt nur für diesen Prozess).
@MainActor
final class SuggestionsTests: XCTestCase {
    private var tmp: URL!

    override func setUp() async throws {
        tmp = FileManager.default.temporaryDirectory.appendingPathComponent("dropshelf-suggest-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        UserDefaults.standard.register(defaults: [Suggestion.key: true])
    }

    override func tearDown() async throws {
        UserDefaults.standard.register(defaults: [Suggestion.key: true])
        try? FileManager.default.removeItem(at: tmp)
    }

    private func u(_ name: String) -> URL { URL(fileURLWithPath: "/nirgends/\(name)") }  // reine Funktion: Dateien gibt es nicht

    // MARK: Zuordnung

    func testMapping() {
        XCTAssertEqual(Suggestion.all(for: [u("a.heic")]), [.jpg([u("a.heic")])])
        XCTAssertEqual(Suggestion.all(for: [u("a.HEIC"), u("b.heic")]), [.jpg([u("a.HEIC"), u("b.heic")])])
        XCTAssertEqual(Suggestion.all(for: [u("a.pdf"), u("b.pdf")]), [.merge([u("a.pdf"), u("b.pdf")])])
        XCTAssertEqual(Suggestion.all(for: [u("a.tar.gz")]), [.unpack([u("a.tar.gz")])])
        XCTAssertEqual(Suggestion.all(for: [u("a.png")], facts: .init(withText: [u("a.png")])), [.copyText(u("a.png"))])
        XCTAssertEqual(Suggestion.all(for: [u("scan.pdf")], facts: .init(withText: [u("scan.pdf")])), [.copyText(u("scan.pdf"))])
    }

    func testNothingForUnknownSingleOrUnreadContent() {
        XCTAssertEqual(Suggestion.all(for: []), [])
        for n in ["a.txt", "a.xyz", "ohne", "a.pdf", "a.jpg", "a.png", "link.webloc", "film.mov"] {
            XCTAssertEqual(Suggestion.all(for: [u(n)]), [], n)
        }
        XCTAssertEqual(Suggestion.all(for: [u("a.png"), u("b.png")]), [], "Bilder allein sind kein Zusammenfügen")
        XCTAssertEqual(Suggestion.all(for: [u("a.txt")], facts: .init(withText: [u("a.txt")])), [], "nur Bild oder PDF")
        XCTAssertEqual(Suggestion.all(for: [u("a.png")], facts: .init(withText: [u("alt.png")])), [], "Befund einer anderen Datei zählt nicht")
    }

    func testMixedContentsTakeOnlyFittingFiles() {
        let urls = [u("x.txt"), u("1.pdf"), u("foto.heic"), u("2.pdf"), u("bild.png")]
        XCTAssertEqual(Suggestion.all(for: urls), [.jpg([u("foto.heic")]), .merge([u("1.pdf"), u("2.pdf")])])
    }

    func testOrderAndLimit() {
        let urls = [u("t.png"), u("z.zip"), u("1.pdf"), u("2.pdf"), u("f.heic")]
        let three: [Suggestion] = [.jpg([u("f.heic")]), .merge([u("1.pdf"), u("2.pdf")]), .unpack([u("z.zip")])]
        XCTAssertEqual(Suggestion.all(for: urls), three)
        XCTAssertEqual(Suggestion.all(for: urls, facts: .init(withText: [u("t.png")])), three, "höchstens drei")
        // Der späte Befund hängt sich hinten an, vorhandene Knöpfe behalten ihre Nummer.
        XCTAssertEqual(Suggestion.all(for: [u("t.png"), u("z.zip")], facts: .init(withText: [u("t.png")])), [.unpack([u("z.zip")]), .copyText(u("t.png"))])
    }

    /// „Text kopieren“ liest genau eine Datei; bei zweien wäre unklar, welche gemeint ist.
    func testTextNeedsExactlyOneFile() {
        XCTAssertEqual(Suggestion.all(for: [u("a.png"), u("b.png")], facts: .init(withText: [u("a.png")])), [.copyText(u("a.png"))])
        XCTAssertEqual(Suggestion.all(for: [u("a.png"), u("b.png")], facts: .init(withText: [u("a.png"), u("b.png")])), [])
    }

    func testInvoiceAndLink() {
        let pdf = u("r.pdf"), png = u("r.png"), web = u("l.webloc")
        XCTAssertEqual(Suggestion.all(for: [pdf], facts: .init(invoices: [pdf])), [.payQR(pdf)])
        XCTAssertEqual(Suggestion.all(for: [png], facts: .init(withText: [png], invoices: [png])), [.payQR(png), .copyText(png)], "vor „Text kopieren“")
        XCTAssertEqual(Suggestion.all(for: [pdf, png], facts: .init(invoices: [pdf, png])), [], "nur bei genau einer Rechnung")
        XCTAssertEqual(Suggestion.all(for: [web], facts: .init(links: [web])), [.linkQR(web)])
        XCTAssertEqual(Suggestion.all(for: [web, u("m.webloc")], facts: .init(links: [web, u("m.webloc")])), [])
        XCTAssertEqual(Suggestion.all(for: [web, u("t.txt")], facts: .init(links: [web])), [.linkQR(web)])
        XCTAssertEqual(Suggestion.all(for: [u("h.heic"), png, web], facts: .init(withText: [png], invoices: [png], links: [web])),
                       [.jpg([u("h.heic")]), .payQR(png), .linkQR(web)], "höchstens drei")
    }

    func testFactsFromFiles() async throws {
        let web = tmp.appendingPathComponent("l.webloc"), mail = tmp.appendingPathComponent("m.webloc")
        try PropertyListSerialization.data(fromPropertyList: ["URL": "https://example.com/a"], format: .binary, options: 0).write(to: web)
        try PropertyListSerialization.data(fromPropertyList: ["URL": "mailto:a@example.com"], format: .xml, options: 0).write(to: mail)
        let pdf = SampleInvoice.pdf(in: tmp), photo = SampleInvoice.jpg(in: tmp, degrees: 0)
        let facts = await Suggestion.facts(for: [web, mail, pdf, photo])
        let name = "2026-01-14 Musterwerk Übung Rechnung"
        XCTAssertEqual(facts, .init(withText: [photo], invoices: [pdf, photo], links: [web], names: [pdf: name, photo: name]))
    }

    func testTextCandidates() {
        XCTAssertEqual(Suggestion.textCandidates([u("a.png"), u("b.txt"), u("c.pdf"), u("d.zip")]), [u("a.png"), u("c.pdf")])
        XCTAssertEqual(Suggestion.textCandidates((0..<50).map { u("\($0).png") }), [], "viele Fotos: gar nicht erst lesen")
    }

    func testSettingDefaultsToOn() throws {
        let name = "dropshelf-suggest-\(UUID())"
        let d = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { d.removePersistentDomain(forName: name) }
        XCTAssertTrue(Suggestion.enabled(d))
        d.set(false, forKey: Suggestion.key)
        XCTAssertFalse(Suggestion.enabled(d))
    }

    // MARK: Texterkennung

    private func image(_ text: String) -> CGImage {
        let ctx = CGContext(data: nil, width: 900, height: 240, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        ctx.setFillColor(.white)
        ctx.fill(CGRect(x: 0, y: 0, width: 900, height: 240))
        ctx.textPosition = CGPoint(x: 40, y: 90)
        CTLineDraw(CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: [
            .font: NSFont.systemFont(ofSize: 80), .foregroundColor: NSColor.black])), ctx)
        return ctx.makeImage()!
    }

    private func write(_ name: String, _ type: UTType, _ text: String) -> URL {
        let url = tmp.appendingPathComponent(name)
        let dest = CGImageDestinationCreateWithURL(url as CFURL, type.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(dest, image(text), nil)
        XCTAssertTrue(CGImageDestinationFinalize(dest))
        return url
    }

    private func pdf(_ name: String, _ draw: (CGContext) -> Void) -> URL {
        let url = tmp.appendingPathComponent(name)
        var box = CGRect(x: 0, y: 0, width: 450, height: 120)
        let ctx = CGContext(url as CFURL, mediaBox: &box, nil)!
        ctx.beginPDFPage(nil); draw(ctx); ctx.endPDFPage(); ctx.closePDF()
        return url
    }

    func testMeaningfulText() {
        XCTAssertTrue(TextRecognition.isMeaningful(["Hallo", "Welt"]))
        XCTAssertFalse(TextRecognition.isMeaningful([]))
        XCTAssertFalse(TextRecognition.isMeaningful(["| - .", "a", "1l"]), "Bildrauschen")
    }

    func testHasScannedText() {
        XCTAssertTrue(TextRecognition.facts(write("t.png", .png, "Hallo Welt 2026")).hasText)
        XCTAssertFalse(TextRecognition.facts(write("leer.png", .png, "")).hasText)
        XCTAssertFalse(TextRecognition.facts(tmp.appendingPathComponent("fehlt.png")).hasText)
        let scan = image("Hallo Welt 2026")
        XCTAssertTrue(TextRecognition.facts(pdf("scan.pdf") { $0.draw(scan, in: CGRect(x: 0, y: 0, width: 450, height: 120)) }).hasText)
        XCTAssertFalse(TextRecognition.facts(pdf("text.pdf") {
            $0.textPosition = CGPoint(x: 20, y: 40)
            CTLineDraw(CTLineCreateWithAttributedString(NSAttributedString(string: "Hallo Welt 2026", attributes: [.font: NSFont.systemFont(ofSize: 30)])), $0)
        }).hasText, "PDF mit eigenem Text ist kein Scan")
    }

    // MARK: Ablage

    private func drop(_ urls: [URL], on shelf: Shelf) async throws {
        XCTAssertTrue(shelf.drop(urls.map { NSItemProvider(object: $0 as NSURL) }))
        try await wait { urls.allSatisfy { u in shelf.items.contains { $0.url.lastPathComponent == u.lastPathComponent } } }
    }

    private func wait(_ done: @MainActor () -> Bool) async throws {
        for _ in 0..<500 where !done() { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertTrue(done(), "Zeit abgelaufen")
    }

    private func zip(_ name: String) throws -> URL {
        let url = tmp.appendingPathComponent(name)
        try Data("PK".utf8).write(to: url)
        return url
    }

    func testDropSuggestsAndChangeClears() async throws {
        let shelf = Shelf()
        try await drop([try zip("a.zip")], on: shelf)
        try await wait { !shelf.suggestions.isEmpty }
        XCTAssertEqual(shelf.suggestions.map(\.title), ["Entpacken"])
        shelf.add(try zip("b.zip"))  // z. B. Ergebnis eines eigenen Auftrags
        XCTAssertEqual(shelf.suggestions, [])
        try await Task.sleep(for: .milliseconds(600))
        XCTAssertEqual(shelf.suggestions, [], "nur echtes Ablegen schlägt vor")
        try await drop([try zip("c.zip")], on: shelf)
        try await wait { !shelf.suggestions.isEmpty }
        guard case .unpack(let all)? = shelf.suggestions.first else { return XCTFail("kein Entpacken") }
        XCTAssertEqual(all.map(\.lastPathComponent), ["a.zip", "b.zip", "c.zip"], "ganzer Inhalt der Ablage")
        shelf.clearSuggestions()
        XCTAssertEqual(shelf.suggestions, [])
    }

    func testDropFindsTextInBackground() async throws {
        let shelf = Shelf()
        try await drop([write("t.png", .png, "Hallo Welt 2026")], on: shelf)
        try await wait { !shelf.suggestions.isEmpty }
        XCTAssertEqual(shelf.suggestions.map(\.title), ["Text kopieren"])
    }

    func testDropSuggestsPaymentCode() async throws {
        let shelf = Shelf()
        try await drop([SampleInvoice.pdf(in: tmp)], on: shelf)
        try await wait { !shelf.suggestions.isEmpty }
        XCTAssertEqual(shelf.suggestions.map(\.title), ["Bezahl-QR", "Benennen"])
    }

    /// ✕ oder Änderung während der Wartezeit bzw. Erkennung: das alte Ergebnis taucht nicht mehr auf.
    func testStaleResultIsDropped() async throws {
        let shelf = Shelf()
        try await drop([write("t.png", .png, "Hallo Welt 2026")], on: shelf)
        shelf.clearSuggestions()
        try await Task.sleep(for: .milliseconds(1500))
        XCTAssertEqual(shelf.suggestions, [])
    }

    func testDisabledSuggestsNothing() async throws {
        UserDefaults.standard.register(defaults: [Suggestion.key: false])
        let shelf = Shelf()
        try await drop([try zip("a.zip")], on: shelf)
        try await Task.sleep(for: .milliseconds(600))
        XCTAssertEqual(shelf.suggestions, [])
    }

    /// „In JPG“ legt immer eine neue Datei dazu, ohne Nachfrage und ohne die gespeicherte Wahl zu ändern.
    func testJPGAddsAndKeepsOriginal() async throws {
        let d = UserDefaults.standard
        let before = [d.object(forKey: ConvertPrefs.askKey) as? Bool, d.object(forKey: ConvertPrefs.replaceKey) as? Bool]
        let url = write("foto.heic", .heic, "Foto"), original = try Data(contentsOf: url)
        let shelf = Shelf()
        shelf.add(url)
        Suggestion.jpg([url]).run(shelf: shelf, jobs: ConvertJobs(target: { $0 }))
        try await wait { shelf.items.count == 2 }
        XCTAssertEqual(shelf.items.first?.url, url)
        let new = try XCTUnwrap(shelf.items.last?.url)
        XCTAssertEqual(UTType(filenameExtension: new.pathExtension), .jpeg)
        XCTAssertEqual(try Data(contentsOf: url), original)
        XCTAssertEqual([d.object(forKey: ConvertPrefs.askKey) as? Bool, d.object(forKey: ConvertPrefs.replaceKey) as? Bool], before)
    }

    // MARK: Lage unter der Ablage

    func testActionsFrame() {
        let vf = NSRect(x: 0, y: 0, width: 1000, height: 800), bar = ActionsPanel.size
        let edge = NSRect(x: 802, y: 300, width: 198, height: 206)
        // Ohne Vorschläge genau wie bisher: mittig, auch wenn das Fenster rechts übersteht.
        XCTAssertEqual(ShelfPanel.actionsFrame(for: edge, area: bar, chips: nil, in: vf), NSRect(x: 781, y: 254, width: 240, height: 44))
        // Mit Vorschlägen: Knöpfe bleiben links wie rechts auf dem Bildschirm, Oberkante bleibt an der Ablage.
        let wide = CGSize(width: 360, height: 80)
        XCTAssertEqual(ShelfPanel.actionsFrame(for: edge, area: wide, chips: 360, in: vf), NSRect(x: 640, y: 218, width: 360, height: 80))
        let left = NSRect(x: 0, y: 300, width: 198, height: 206)
        XCTAssertEqual(ShelfPanel.actionsFrame(for: left, area: wide, chips: 360, in: vf).minX, 0)
        // Schmale Vorschläge: Einblenden der Leiste verschiebt sie nicht seitlich.
        let row = ShelfPanel.actionsFrame(for: edge, area: CGSize(width: 120, height: 36), chips: 120, in: vf)
        XCTAssertEqual(row.midX, ShelfPanel.actionsFrame(for: edge, area: CGSize(width: 240, height: 80), chips: 120, in: vf).midX)
    }

    /// Fenster nur so groß wie das Sichtbare und nur dann klickbar, wenn es etwas zeigt (nie auf dem Bildschirm).
    func testPanelAreaFollowsContent() async throws {
        let shelf = Shelf(), panel = ActionsPanel(shelf: shelf)
        panel.onResize = { [weak panel] in if let panel { panel.setContentSize(panel.area) } }
        XCTAssertEqual(panel.area, ActionsPanel.size)
        try await drop([try zip("a.zip"), write("a.heic", .heic, "")], on: shelf)
        try await wait {
            panel.contentView?.layoutSubtreeIfNeeded()
            return panel.area.height == ActionsPanel.rowHeight && panel.chipsWidth == panel.area.width && panel.area.width != ActionsPanel.size.width
        }
        XCTAssertFalse(panel.ignoresMouseEvents)
        shelf.setHover("main", true)
        try await wait { panel.area.height == ActionsPanel.rowHeight + ActionsPanel.size.height }
        shelf.setHover("main", false)
        try await wait { panel.area.height == ActionsPanel.rowHeight }
        shelf.clearSuggestions()
        try await wait { panel.area == ActionsPanel.size && panel.frame.size == ActionsPanel.size }
        XCTAssertTrue(panel.ignoresMouseEvents)
    }
}
