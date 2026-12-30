import XCTest
import AppKit
import PDFKit

/// Erfundene Daten. Zeilen als (Text, y) auf einer A4-Seite (595 × 842, Ursprung oben links).
final class NameSuggestionTests: XCTestCase {
    private let now = DateComponents(calendar: Calendar(identifier: .gregorian), year: 2026, month: 12, day: 30).date!

    private func line(_ text: String, _ y: CGFloat, x: CGFloat = 60, page: Int = 0) -> TextLine {
        TextLine(text: text, box: CGRect(x: x, y: y, width: min(CGFloat(text.count) * 6, 500), height: 12), page: page)
    }
    /// Fester Rand unten, damit die Seitenhöhe bekannt ist.
    private func name(_ lines: [TextLine], partial: Bool = false) -> String? {
        NameSuggestion.suggest(lines + [line("Seite 1 von 1", 820)], partial: partial, now: now)
    }
    /// Datum allein gibt nichts: mit „Quittung“ als Titel.
    private func date(_ lines: String...) -> String? {
        name([line("Quittung", 60)] + lines.enumerated().map { line($1, 200 + CGFloat($0) * 40) })
    }
    private func sender(_ lines: TextLine...) -> String? { name(lines + [line("Quittung", 400)]) }
    private func kind(_ lines: String...) -> String? {
        name([line("Datum: 01.02.2026", 300)] + lines.enumerated().map { line($1, 60 + CGFloat($0) * 30) })
    }

    func testExample() {
        XCTAssertEqual(name([line("Telekom Deutschland GmbH", 40), line("Rechnung", 210), line("Rechnungsdatum: 30.12.2026", 240),
                             line("Fällig am 15.01.2027", 500)]), "2026-12-30 Telekom Rechnung")
    }

    // MARK: Datum

    func testDateFormats() {
        for s in ["30.12.2026", "30.12.26", "30. Dezember 2026", "30. Dez. 2026", "2026-12-30", "30. 12. 2026"] {
            XCTAssertEqual(date("Datum: \(s)"), "2026-12-30 Quittung", s)
        }
        XCTAssertEqual(date("Datum: 3. März 2026"), "2026-03-03 Quittung")
        XCTAssertEqual(date("Datum: 05.01.98"), "1998-01-05 Quittung")
    }

    func testInvalidDates() {
        for s in ["31.02.2026", "29.02.2025", "12.13.2026", "01.01.1980", "01.01.2030", "1.2.3", "14.99 2026"] {
            XCTAssertNil(date("Datum: \(s)"), s)
        }
        XCTAssertEqual(date("Datum: 29.02.2024"), "2024-02-29 Quittung")
    }

    func testDatePriority() {
        XCTAssertEqual(date("Datum: 01.03.2026", "Rechnungsdatum: 02.03.2026"), "2026-03-02 Quittung")
        XCTAssertEqual(date("Belegdatum 04.03.2026", "Datum: 01.03.2026"), "2026-03-04 Quittung")
        XCTAssertEqual(date("Ausstellungsdatum: 05.03.2026"), "2026-03-05 Quittung")
        XCTAssertEqual(name([line("Rechnung", 60), line("Musterstadt, den 6. März 2026", 150, x: 350), line("Treffen am 09.03.2026", 500)]), "2026-03-06 Rechnung")
        XCTAssertEqual(name([line("Rechnung", 60), line("Rechnungsdatum", 150), line("07.03.2026", 164)]), "2026-03-07 Rechnung", "Wert darunter")
        XCTAssertEqual(date("Kauf am 08.03.2026 um 12 Uhr", "Beleg 08.03.2026"), "2026-03-08 Quittung", "genau ein Datum")
        XCTAssertNil(date("Kauf am 08.03.2026", "Beleg 09.03.2026"), "mehrere: keins")
        XCTAssertNil(date("Rechnungsdatum: 01.03.2026", "Rechnungsdatum: 02.03.2026"))
        XCTAssertNil(name([line("Quittung", 60), line("am 08.03.2026", 200)], partial: true), "weitere Seiten ungelesen")
    }

    func testForbiddenDates() {
        for s in ["Fällig am 15.01.2027", "Zahlbar bis zum 15.01.2027", "Lieferdatum: 15.01.2026", "Leistungsdatum: 15.01.2026",
                  "Leistungszeitraum 01.01.2026 - 31.01.2026", "Geburtsdatum: 15.01.1995", "geb. 15.01.1995", "Gültig bis 15.01.2027",
                  "Betrag bis zum 15.01.2027 überweisen", "Fälligkeitsdatum 15.01.2027", "Datum der Lieferung: 15.01.2026"] {
            XCTAssertNil(date(s), s)
        }
        XCTAssertNil(name([line("Quittung", 60), line("Bitte zahlen Sie bis zum", 200), line("15.01.2027", 214)]), "Umbruch")
        XCTAssertNil(name([line("Kontoauszug", 60), line("Datum", 200), line("Buchungstext", 200, x: 200), line("Betrag", 200, x: 450),
                           line("03.11.2026", 214), line("07.11.2026", 228)]), "Buchungsliste, kein Belegdatum")
        XCTAssertEqual(date("Fällig: 15.01.2027", "Datum: 01.12.2026"), "2026-12-01 Quittung")
    }

    // MARK: Absender

    func testLegalForms() {
        for form in ["GmbH", "GmbH & Co. KG", "AG", "KG", "OHG", "UG (haftungsbeschränkt)", "SE", "eG", "e.V.", "e.K.", "Ltd", "Inc.", "GbR", "mbH"] {
            XCTAssertEqual(sender(line("Nordwind \(form)", 40)), "Nordwind Quittung", form)
        }
        XCTAssertEqual(sender(line("Müller & Söhne Bäckerei GmbH · Weg 1 · 12345 Ort", 40)), "Müller & Söhne Bäckerei Quittung")
        XCTAssertEqual(sender(line("Nordwind AG, Hafenstraße 1, 20095 Hamburg", 800)), "Nordwind Quittung", "Fußzeile")
        XCTAssertNil(sender(line("Nordwind AG", 600)), "mitten im Text zählt nicht")
        XCTAssertNil(sender(line("Wir sind seit vielen Jahren ein Partner der Nordwind AG", 40)), "Fließtext")
    }

    func testLongNameCutAtWord() {
        let got = sender(line("Allgemeine Versorgungsgesellschaft Mittlere Nordseeküste GmbH", 40))
        XCTAssertEqual(got, "Allgemeine Versorgungsgesellschaft Quittung")
    }

    func testCustomerIsNeverSender() {
        for marker in ["An", "Herrn", "Frau", "Rechnungsempfänger:", "Lieferadresse", "Kunde:"] {
            XCTAssertNil(sender(line(marker, 100), line("Kundschaft GmbH", 116), line("Weg 1", 132)), marker)
        }
        XCTAssertEqual(sender(line("Nordwind GmbH", 30), line("Rechnungsempfänger", 100), line("Kundschaft AG", 116)), "Nordwind Quittung")
        XCTAssertNil(sender(line("Kundschaft GmbH", 160), line("Hafenweg 3", 174), line("20095 Hamburg", 188)), "Anschriftfeld ohne Anrede")
    }

    func testSeveralCompanies() {
        XCTAssertNil(sender(line("Nordwind GmbH", 30), line("Südstern AG", 800)))
        XCTAssertEqual(sender(line("Nordwind GmbH", 30), line("Nordwind GmbH · Sitz Kiel", 800)), "Nordwind Quittung")
        XCTAssertEqual(sender(line("Nordwind GmbH", 30), line("Musterbank AG", 800)), "Nordwind Quittung", "Hausbank in der Fußzeile")
        XCTAssertEqual(sender(line("Nordwind GmbH", 30), line("Südstern AG", 800), line("Kontoinhaber: Südstern AG", 600),
                              line("IBAN DE71 1102 2033 0123 4567 89", 616)), "Südstern Quittung", "Zahlungsempfänger entscheidet")
    }

    // MARK: Art

    func testKinds() {
        for (title, want) in [("Mahnung", "Mahnung"), ("2. Mahnung", "Mahnung"), ("Zahlungserinnerung", "Mahnung"), ("Gutschrift", "Gutschrift"),
                              ("Stornorechnung", "Stornorechnung"), ("Rechnung Nr. 4711", "Rechnung"), ("Ihre Rechnung", "Rechnung"),
                              ("Mobilfunk-Rechnung", "Rechnung"), ("Angebot", "Angebot"), ("Auftragsbestätigung", "Auftragsbestätigung"),
                              ("Lieferschein", "Lieferschein"), ("Quittung", "Quittung"), ("Kassenbon", "Quittung"), ("Kontoauszug 3/2026", "Kontoauszug"),
                              ("Mietvertrag", "Vertrag"), ("Kündigung", "Kündigung"), ("Steuerbescheid", "Bescheid")] {
            XCTAssertEqual(kind(title), "2026-02-01 \(want)", title)
        }
        XCTAssertEqual(kind("Rechnung 1", "Mahnung"), "2026-02-01 Mahnung", "Vorrang")
        XCTAssertEqual(kind("Rechnungsnummer: 4711"), "2026-02-01 Rechnung")
        XCTAssertEqual(kind("Lieferschein", "Rechnungsnummer: 4711"), "2026-02-01 Lieferschein")
    }

    func testMissingParts() {
        XCTAssertNil(name([]))
        XCTAssertNil(name([line("Rechnung", 60)]), "nur die Art")
        XCTAssertNil(name([line("Nordwind GmbH", 40)]), "nur der Absender")
        XCTAssertNil(name([line("Datum: 01.02.2026", 60)]), "nur das Datum")
        XCTAssertEqual(name([line("Nordwind GmbH", 40), line("Datum: 01.02.2026", 300)]), "2026-02-01 Nordwind")
        XCTAssertEqual(name([line("Nordwind GmbH", 40), line("Angebot", 200)]), "Nordwind Angebot")
    }

    func testCleaning() {
        XCTAssertEqual(NameSuggestion.clean("  ..a/b:c\u{0}\u{200B}\t\n d  "), "a b c d")
        XCTAssertEqual(NameSuggestion.clean("U\u{308}bung").unicodeScalars.count, 5, "NFC")
        XCTAssertLessThanOrEqual(NameSuggestion.clean(String(repeating: "Wort ", count: 40)).count, 80)
        XCTAssertTrue(NameSuggestion.clean(String(repeating: "Wort ", count: 40)).hasSuffix("Wort"))
        XCTAssertEqual(sender(line("AC/DC: Verleih GmbH", 40)).map { $0.contains("/") || $0.contains(":") }, false)
    }
}

/// Mit Dateien: Umbenennen, Menü, Vorschlag nach dem Ablegen. Nur eigener Temp-Ordner.
@MainActor final class NameSuggestionFileTests: XCTestCase {
    private var tmp: URL!
    override func setUp() async throws {
        tmp = FileManager.default.temporaryDirectory.appendingPathComponent("dropshelf-name-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        UserDefaults.standard.register(defaults: [Suggestion.key: true])
    }
    override func tearDown() async throws { try? FileManager.default.removeItem(at: tmp) }

    private let expected = "2026-01-14 Musterwerk Übung Rechnung"

    private func wait(_ done: @MainActor () -> Bool) async throws {
        for _ in 0..<1000 where !done() { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertTrue(done(), "Zeit abgelaufen")
    }

    func testReadTextPDFScanAndImage() throws {
        for url in [SampleInvoice.pdf(in: tmp), SampleInvoice.scan(in: tmp), SampleInvoice.jpg(in: tmp, degrees: 1.5)] {
            XCTAssertEqual(try NameSuggestion.read(url), expected, url.lastPathComponent)
            XCTAssertEqual(TextRecognition.facts(url).name, expected, url.lastPathComponent)
        }
    }

    func testRenameWithSuggestion() throws {
        let url = SampleInvoice.pdf(in: tmp), shelf = Shelf()
        shelf.add(url)
        ConvertJobs(target: { $0 }).rename(url, to: expected, shelf: shelf)
        XCTAssertEqual(shelf.items.map(\.url.lastPathComponent), [expected + ".pdf"])
        XCTAssertTrue(FileManager.default.fileExists(atPath: tmp.appendingPathComponent(expected + ".pdf").path))
    }

    func testTakenNameIsRefused() throws {
        let url = SampleInvoice.pdf(in: tmp), other = tmp.appendingPathComponent(expected + ".pdf")
        try Data("fremd".utf8).write(to: other)
        let original = try Data(contentsOf: url), shelf = Shelf(), jobs = ConvertJobs(target: { $0 })
        shelf.add(url)
        jobs.rename(url, to: expected, shelf: shelf)
        XCTAssertEqual(try Data(contentsOf: other), Data("fremd".utf8))
        XCTAssertEqual(try Data(contentsOf: url), original)
        XCTAssertEqual(shelf.items.map(\.url), [url])
        XCTAssertNotNil(jobs.banners[shelf.id])
    }

    func testFocusLossNeverConfirmsSuggestion() {
        XCTAssertTrue(NameField.commitsOnFocusLoss(suggestion: nil), "normales Umbenennen wie bisher")
        XCTAssertFalse(NameField.commitsOnFocusLoss(suggestion: expected))
    }

    func testMenuRequestsFieldAndRenamesNothing() async throws {
        let url = SampleInvoice.pdf(in: tmp), shelf = Shelf(), jobs = ConvertJobs(target: { $0 })
        shelf.add(url)
        EditMenu.suggestName([url], shelf: shelf, jobs: jobs)
        try await wait { jobs.busy.isEmpty }
        XCTAssertEqual(shelf.renameRequest, RenameRequest(url: url, suggestion: expected))
        XCTAssertTrue(FileManager.default.fileExists(atPath: url.path))
        XCTAssertNil(jobs.banners[shelf.id])
    }

    func testMenuWithoutNameShowsBannerAndRemovedFileIsIgnored() async throws {
        let empty = SampleInvoice.pdf(in: tmp, bank: false), url = tmp.appendingPathComponent("leer.pdf")
        var box = CGRect(x: 0, y: 0, width: 200, height: 200)
        let ctx = CGContext(url as CFURL, mediaBox: &box, nil)!
        ctx.beginPDFPage(nil); ctx.endPDFPage(); ctx.closePDF()
        let shelf = Shelf(), jobs = ConvertJobs(target: { $0 })
        shelf.add(url)
        EditMenu.suggestName([url], shelf: shelf, jobs: jobs)
        try await wait { jobs.busy.isEmpty }
        XCTAssertNil(shelf.renameRequest)
        XCTAssertEqual(jobs.banners[shelf.id]?.text, "Kein passender Name gefunden")
        jobs.deliver(.init(rename: .init(url: empty, suggestion: expected)), to: shelf)
        XCTAssertNil(shelf.renameRequest, "Datei ist nicht (mehr) auf der Ablage")
    }

    func testChipRules() {
        func u(_ n: String) -> URL { URL(fileURLWithPath: "/nirgends/\(n)") }
        let a = u("a.pdf"), b = u("b.pdf"), png = u("c.png")
        XCTAssertEqual(Suggestion.all(for: [a], facts: .init(names: [a: "N"])), [.rename(a, "N")])
        XCTAssertEqual(Suggestion.all(for: [a, b], facts: .init(names: [a: "N", b: "M"])), [.merge([a, b])])
        XCTAssertEqual(Suggestion.all(for: [u("N.pdf")], facts: .init(names: [u("N.pdf"): "N"])), [], "heißt schon so")
        XCTAssertEqual(Suggestion.all(for: [a], facts: .init(names: [b: "N"])), [])
        XCTAssertEqual(Suggestion.all(for: [png], facts: .init(withText: [png], invoices: [png], names: [png: "N"])),
                       [.payQR(png), .copyText(png), .rename(png, "N")])
        XCTAssertEqual(Suggestion.all(for: [png, u("z.zip")], facts: .init(withText: [png], invoices: [png], names: [png: "N"])),
                       [.unpack([u("z.zip")]), .payQR(png), .copyText(png)], "höchstens drei")
    }

    func testChipOpensFieldWithoutRenaming() {
        let url = SampleInvoice.pdf(in: tmp), shelf = Shelf()
        shelf.add(url)
        shelf.accept(.rename(url, expected))
        XCTAssertEqual(shelf.renameRequest, RenameRequest(url: url, suggestion: expected))
        XCTAssertTrue(FileManager.default.fileExists(atPath: url.path))
    }
}
