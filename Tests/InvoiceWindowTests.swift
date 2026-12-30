import XCTest

/// Modell des Rechnungsfensters und Link-Dateien, ohne Fenster und ohne echte Zwischenablage.
@MainActor
final class InvoiceWindowTests: XCTestCase {
    private var tmp: URL!
    override func setUp() async throws {
        tmp = FileManager.default.temporaryDirectory.appendingPathComponent("dropshelf-paywindow-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
    }
    override func tearDown() async throws { try? FileManager.default.removeItem(at: tmp) }

    private func read(copy: @escaping (Data) -> Void = { _ in }) async -> InvoiceModel {
        let m = InvoiceModel(url: SampleInvoice.pdf(in: tmp), copy: copy)
        await m.read()
        return m
    }

    func testReadsAndBuildsCode() async throws {
        let m = await read()
        XCTAssertEqual(m.state, .done)
        XCTAssertEqual(try m.code.get(), "BCD\n002\n1\nSCT\n\nMusterwerk Übung GmbH\nDE71110220330123456789\nEUR1190.00\n\n\nRE-2026-0815")
        XCTAssertNotNil(m.image)
        XCTAssertFalse(m.isDoubtful)
        XCTAssertFalse(m.needsBIC)
    }

    /// Nie ein alter Code zu neuen Werten.
    func testCodeFollowsEveryEdit() async throws {
        let m = await read()
        let before = m.image
        m.edit(.amount, "5,00")
        XCTAssertTrue(try m.code.get().contains("\nEUR5.00\n"))
        XCTAssertNotNil(m.image)
        XCTAssertFalse(m.image === before)
        m.edit(.iban, "DE72 1102 2033 0123 4567 89")
        XCTAssertNil(m.image)
        XCTAssertEqual(m.mark(.iban).text, "Ungültige Prüfsumme")
        m.edit(.iban, "de71 1102 2033 0123 4567 89")
        XCTAssertNotNil(m.image)
        m.edit(.recipient, " ")
        XCTAssertNil(m.image)
        XCTAssertEqual(m.mark(.recipient).text, "Fehlt")
        m.edit(.recipient, "M")
        for bad in ["1.234", "abc", "-5,00", "0"] {
            m.edit(.amount, bad)
            XCTAssertNil(m.image, "\(bad): kein Code, auch keiner ohne Betrag")
            XCTAssertEqual(m.mark(.amount).level, .bad)
        }
        m.edit(.amount, "")
        XCTAssertEqual(try m.code.get().components(separatedBy: "\n")[7], "")
        XCTAssertTrue(m.withoutAmount)
    }

    func testBICOnlyOutsideEEA() async {
        let m = await read()
        m.edit(.iban, "GB82 WEST 1234 5698 7654 32")
        XCTAssertTrue(m.needsBIC)
        m.edit(.bic, "")
        XCTAssertNil(m.image)
        m.edit(.bic, "WESTGB22")
        XCTAssertNotNil(m.image)
    }

    func testEditingClearsDoubtButNotValidity() {
        let m = InvoiceModel(url: tmp.appendingPathComponent("a.pdf"))
        var r = Invoice(lines: [])
        r.recipient = .init(value: "A", state: .uncertain("schlecht lesbar"))
        r.iban = .init(state: .uncertain("mehrere IBANs gefunden"), candidates: ["DE71 1102 2033 0123 4567 89", "DE89 3704 0044 0532 0130 00"])
        m.finish(.success((r, false)))
        XCTAssertTrue(m.isDoubtful)
        XCTAssertEqual(m.mark(.recipient).text, "Bitte prüfen: schlecht lesbar")
        XCTAssertNil(m.image)
        m.edit(.recipient, "A")  // SwiftUI meldet beim Verlassen des Feldes denselben Text
        XCTAssertEqual(m.mark(.recipient).level, .check)
        m.edit(.recipient, "A", chosen: true)
        XCTAssertNotEqual(m.mark(.recipient).level, .check, "aus den Funden gewählt")
        m.edit(.recipient, "A GmbH")
        XCTAssertNotEqual(m.mark(.recipient).level, .check)
        m.edit(.iban, m.fields[.iban]!.candidates[1])
        XCTAssertNotNil(m.image)
        XCTAssertFalse(m.isDoubtful)
    }

    func testCopyOnlyValidCode() async {
        var copied: [Data] = []
        let m = await read { copied.append($0) }
        m.copyCode()
        XCTAssertEqual(copied.count, 1)
        XCTAssertTrue(m.copied)
        m.edit(.iban, "DE")
        XCTAssertFalse(m.copied)
        m.copyCode()
        XCTAssertEqual(copied.count, 1)
    }

    func testUnreadableFileLeavesFieldsForTyping() async throws {
        let url = tmp.appendingPathComponent("kaputt.pdf")
        try Data("x".utf8).write(to: url)
        let m = InvoiceModel(url: url)
        XCTAssertNil(m.image)
        await m.read()
        guard case .failed = m.state else { return XCTFail() }
        m.edit(.recipient, "M"); m.edit(.iban, SampleInvoice.iban)
        XCTAssertNotNil(m.image)
    }

    // MARK: Link

    private func webloc(_ link: Any, _ format: PropertyListSerialization.PropertyListFormat = .xml) throws -> URL {
        let url = tmp.appendingPathComponent(UUID().uuidString + ".webloc")
        try PropertyListSerialization.data(fromPropertyList: ["URL": link], format: format, options: 0).write(to: url)
        return url
    }

    func testReadsWebloc() throws {
        for f in [PropertyListSerialization.PropertyListFormat.xml, .binary] {
            XCTAssertEqual(WebLink.read(try webloc("https://example.com/a?b=1", f))?.absoluteString, "https://example.com/a?b=1")
        }
        for bad in ["mailto:a@example.com", "file:///etc/hosts", "javascript:alert(1)", "https://", "kein Link", ""] { XCTAssertNil(WebLink.read(try webloc(bad)), bad) }
        XCTAssertNil(WebLink.read(try webloc(5)))
        XCTAssertNil(WebLink.read(tmp.appendingPathComponent("fehlt.webloc")))
        let junk = tmp.appendingPathComponent("junk.webloc")
        try Data("x".utf8).write(to: junk)
        XCTAssertNil(WebLink.read(junk))
    }

    func testMenuOffersCodes() {
        func titles(_ names: String...) -> [String] {
            EditMenu.menuItem(for: names.map { URL(fileURLWithPath: "/nirgends/\($0)") }, shelf: Shelf())?.submenu?.items.map(\.title) ?? []
        }
        XCTAssertTrue(titles("a.webloc").contains("QR-Code …"))
        XCTAssertFalse(titles("a.webloc", "b.webloc").contains("QR-Code …"))
        XCTAssertTrue(titles("a.pdf").contains("Bezahl-QR …"))
        XCTAssertTrue(titles("a.jpg").contains("Bezahl-QR …"))
        XCTAssertFalse(titles("a.pdf", "b.pdf").contains("Bezahl-QR …"))
        XCTAssertTrue(ShelfAction.edit.canPerform([URL(fileURLWithPath: "/nirgends/a.webloc")]))
    }
}
