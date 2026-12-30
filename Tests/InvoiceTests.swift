import XCTest

/// Nur erfundene Rechnungen. Eine Zeile je Text, „|“ trennt Spalten.
final class InvoiceTests: XCTestCase {
    private let de = "DE71 1102 2033 0123 4567 89", de2 = "DE89 3704 0044 0532 0130 00"

    private func lines(_ text: String, confidence: Float = 1) -> [TextLine] {
        text.components(separatedBy: "\n").enumerated().flatMap { y, row in
            row.components(separatedBy: "|").enumerated().compactMap { x, s in
                let t = s.trimmingCharacters(in: .whitespaces)
                return t.isEmpty ? nil : TextLine(text: t, confidence: confidence, box: CGRect(x: x * 200, y: y * 16, width: min(190, t.count * 6), height: 12))
            }
        }
    }
    private func read(_ text: String, codes: [String] = [], confidence: Float = 1) -> Invoice { Invoice(lines: lines(text, confidence: confidence), codes: codes) }

    private func assert(_ f: Invoice.Field, _ value: String, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(f.value, value, file: file, line: line)
        XCTAssertEqual(f.state, .ok, file: file, line: line)
    }
    private func assertUncertain(_ f: Invoice.Field, _ value: String, _ candidates: [String]? = nil, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(f.value, value, file: file, line: line)
        guard case .uncertain(let why) = f.state else { return XCTFail("nicht unsicher: \(f)", file: file, line: line) }
        XCTAssertFalse(why.isEmpty, file: file, line: line)
        if let candidates { XCTAssertEqual(f.candidates, candidates, file: file, line: line) }
    }
    private func assertMissing(_ f: Invoice.Field, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(f, Invoice.Field(), file: file, line: line)
    }

    private let complete = """
        Musterwerk GmbH, Beispielweg 1, 12345 Musterstadt
        Rechnungsempfänger: Erika Beispiel
        Rechnungsnummer: RE-2026-001 | Datum: 14.01.2026
        Zwischensumme | 100,00 €
        MwSt 19 % | 19,00 €
        Gesamtbetrag | 119,00 €
        Zahlbar bis 28.01.2026
        Kontoinhaber: Musterwerk GmbH
        IBAN: DE71 1102 2033 0123 4567 89 BIC: BHBLDEHHXXX
        Verwendungszweck: RE-2026-001 Beispiel
        """

    func testCompleteInvoice() {
        let r = read(complete)
        assert(r.recipient, "Musterwerk GmbH")
        assert(r.iban, de)
        assert(r.bic, "BHBLDEHHXXX")
        assert(r.amount, "119,00")
        assert(r.purpose, "RE-2026-001 Beispiel")
        XCTAssertNil(r.warning)
        XCTAssertNil(r.note)
    }

    func testTwoColumnsAndHeaderRow() {
        let r = read("""
            Rechnungsnummer | Rechnungsdatum | Rechnungsbetrag
            4711 | 14.01.2026 | 1.234,56 €

            Zahlungsempfänger | IBAN | BIC
            Musterwerk GmbH | \(de) | BHBLDEHHXXX
            """)
        assert(r.recipient, "Musterwerk GmbH")
        assert(r.iban, de)
        assert(r.amount, "1.234,56")
        assertUncertain(r.purpose, "4711")
    }

    func testValueOnNextLine() {
        let r = read("Begünstigter:\nMusterwerk GmbH\nIBAN\n\(de)\nZu zahlen\n88,00 €\nVerwendungszweck\nKunde 5 Januar")
        assert(r.recipient, "Musterwerk GmbH")
        assert(r.iban, de)
        assert(r.amount, "88,00")
        assert(r.purpose, "Kunde 5 Januar")
    }

    // MARK: Empfänger

    func testLetterheadAndCustomerAreNeverTheRecipient() {
        assertMissing(read("Musterwerk GmbH\nIBAN \(de)\nRechnungsbetrag 5,00 €").recipient)
        for label in ["Rechnungsempfänger", "Lieferadresse", "Rechnungsadresse", "Leistungsempfänger", "Warenempfänger"] {
            assertMissing(read("\(label): Erika Beispiel\nIBAN \(de)").recipient)
            assertMissing(read("\(label)\nErika Beispiel\nIBAN \(de)").recipient)
        }
        assertMissing(read("Der Empfänger bezahlt die Rechnung sofort\nIBAN \(de)").recipient)
        assertMissing(read("Kontoinhaber:\nIBAN: \(de)").recipient)
    }

    func testRecipientOnOneLineWithBankData() {
        assert(read("Kontoinhaber: Bank Muster AG, IBAN: \(de)").recipient, "Bank Muster AG")
        assert(read("Empfänger: Musterwerk GmbH\nIBAN: \(de)").recipient, "Musterwerk GmbH")
        assertUncertain(read("Empfänger: Erika Beispiel\n\n\n\n\n\n\n\nIBAN: \(de)").recipient, "Erika Beispiel")
        assertUncertain(read("Kontoinhaber: A GmbH\nZahlungsempfänger: B GmbH\nIBAN: \(de)").recipient, "", ["A GmbH", "B GmbH"])
    }

    // MARK: IBAN

    func testSeveralIBANs() {
        assertUncertain(read("IBAN \(de)\nIBAN \(de2)").iban, "", [de, de2])
        assert(read("IBAN \(de)\nBank A | \(de)").iban, de)
        assertUncertain(read("Ihre IBAN: \(de)").iban, de)
    }

    func testInvalidIBANIsShownAsRead() {
        for s in ["DE72 1102 2033 0123 4567 89", "DE71 11O2 2033 0123 4567 89", "DEB1 1102 2033 0123 4567 89", "TR33 0006 1005 1978 6457 8413 26"] {
            assertUncertain(read("IBAN: \(s)").iban, s)
            assertUncertain(read("IBAN | \(s)\nBank: X").iban, s)
            assertUncertain(read("IBAN: \(s) BIC: BHBLDEHHXXX").iban, s)
        }
        assertUncertain(read("IBAN: \(de)\nIBAN: DE72 1102 2033 0123 4567 89").iban, de)
        assertMissing(read("IBAN und BIC finden Sie auf unserer Seite").iban)
        assertMissing(read("Rechnung ohne Bankdaten").iban)
    }

    // MARK: Betrag

    func testNetVATGross() {
        assert(read("Netto 100,00 €\nMwSt. 19 % 19,00 €\nBrutto 119,00 €").amount, "119,00")
        assert(read("Gesamtbetrag netto 100,00 €\nGesamtbetrag brutto 119,00 €").amount, "119,00")
        assert(read("Gesamtbetrag inkl. 19 % MwSt. 119,00 €").amount, "119,00")
        assertMissing(read("Nettobetrag 100,00 €\nzzgl. MwSt 19,00 €\nZwischensumme 119,00 €\nSumme USt 19,00 €").amount)
        assertMissing(read("Enthaltene MwSt im Rechnungsbetrag: 19,00 €").amount)
        assertMissing(read("Rechnungsbetrag enthält 19,00 € MwSt").amount)
        assertUncertain(read("Gesamtbetrag | 100,00 € | 19,00 € | 119,00 €").amount, "", ["100,00", "19,00", "119,00"])
    }

    func testAmountRanksAndConflicts() {
        assertUncertain(read("Rechnungsbetrag 100,00 €\nGesamtbetrag 119,00 €").amount, "", ["100,00", "119,00"])
        assert(read("Rechnungsbetrag 119,00 €\nGesamtbetrag 119,00 €").amount, "119,00")
        assertUncertain(read("Gesamtbetrag 119,00 €\nAnzahlung 19,00 €\nZu zahlen 100,00 €").amount, "100,00", ["100,00", "119,00"])
        assertUncertain(read("Gesamtbetrag 119,00 €\nAnzahlung 50,00 €").amount, "119,00")
        assertUncertain(read("Rechnungsbetrag 119,00 €\nBereits gezahlt 50,00 €\nRestbetrag 69,00 €").amount, "69,00")
        assertMissing(read("Zahlbetrag bei 2 % Skonto: 98,00 €").amount)
    }

    func testAmountBesideADeadline() {
        assert(read("Musterstadt, Zu zahlen bis 14.01.2026 | 119,00 €").amount, "119,00")
        assert(read("Zu zahlen bis 14.01.2026 ohne Abzug: 119,00 €").amount, "119,00")
    }

    func testDoubtfulAmounts() {
        assertUncertain(read("Rechnungsbetrag: 1.234").amount, "")
        assertUncertain(read("Rechnungsbetrag: 119").amount, "119,00")
        assertUncertain(read("Rechnungsbetrag: 119,00").amount, "119,00")  // nirgends Euro
        assertUncertain(read("Rechnungsbetrag: CHF 119,00").amount, "")
        assertUncertain(read("Rechnungsbetrag (CHF): 119,00").amount, "")
        assertUncertain(read("Rechnungsbetrag: -119,00 €").amount, "")
        assertMissing(read("Zu zahlen bis 14.01.2026").amount)
        assertMissing(read("Zu zahlen innerhalb von 14 Tagen").amount)
    }

    /// Spaltenüberschrift einer Postenliste ist kein Rechnungsbetrag.
    func testItemTableIsNotTheTotal() {
        assertMissing(read("Pos | Artikel | Gesamtbetrag\n1 | Stift | 10,00 €\n2 | Heft | 20,00 €").amount)
        assert(read("Pos | Artikel | Brutto\n1 | Stift | 10,00 €\n2 | Heft | 20,00 €\nGesamtbetrag | | 30,00 €").amount, "30,00")
        assertMissing(read("Menge | Beschreibung | Brutto\n1 | Stift | 10,00 €").amount)
    }

    // MARK: Verwendungszweck

    func testPurpose() {
        assertUncertain(read("Rechnung Nr. 2026/17").purpose, "2026/17")
        assertUncertain(read("Rechnungs-Nr.: A-5\nRechnungsnummer: A-6").purpose, "", ["A-5", "A-6"])
        assertUncertain(read("Verwendungszweck: bitte Rechnungsnummer angeben\nRechnungsnummer: A-5").purpose, "A-5")
        assert(read("Verwendungszweck: Rechnung A-5, Kunde 7\nRechnungsnummer: A-5").purpose, "Rechnung A-5, Kunde 7")
        assertMissing(read("Rechnung vom 14.01.2026").purpose)
    }

    // MARK: Hinweise

    func testWarnings() {
        let debit = read(complete + "\nDer Betrag wird von Ihrem Konto\nabgebucht.")
        XCTAssertEqual(debit.warning, .directDebit)
        assertUncertain(debit.iban, de)
        assertUncertain(debit.recipient, "Musterwerk GmbH")
        XCTAssertEqual(read("Zahlung per SEPA-Lastschrift").warning, .directDebit)
        XCTAssertEqual(read("Zahlungsart: Lastschriftverfahren").warning, .directDebit)
        XCTAssertEqual(read("Betrag dankend\nerhalten").warning, .paid)
        XCTAssertEqual(read("Diese Rechnung wurde bereits bezahlt.").warning, .paid)
        XCTAssertNil(read("Falls Sie bereits bezahlt haben, ist alles gut.").warning)
        XCTAssertEqual(read("Gutschrift Nr. 5\nGesamtbetrag 119,00 €").warning, .creditNote)
    }

    func testLowConfidenceIsUncertain() {
        let r = read(complete, confidence: 0.5)
        assertUncertain(r.recipient, "Musterwerk GmbH")
        assertUncertain(r.iban, de)
        assertUncertain(r.amount, "119,00")
        assertUncertain(r.purpose, "RE-2026-001 Beispiel")
    }

    // MARK: Bezahl-Code auf der Rechnung

    func testExistingCode() throws {
        let code = try Payment(recipient: "Musterwerk GmbH", iban: de, amount: 119, purpose: "RE-2026-001 Beispiel").payload()
        let same = read(complete, codes: ["https://example.com", code, code])
        for f in [same.recipient, same.iban, same.amount, same.purpose] {
            XCTAssertEqual(f.state, .ok)
            XCTAssertTrue(f.fromCode)
        }
        let onlyCode = read("Vielen Dank", codes: [code])
        assert(onlyCode.recipient, "Musterwerk GmbH")
        assert(onlyCode.iban, de)
        assert(onlyCode.amount, "119,00")

        let other = try Payment(recipient: "Fremd AG", iban: de2, amount: 120, purpose: "X").payload()
        let clash = read(complete, codes: [other])
        assertUncertain(clash.iban, de2, [de2, de])
        assertUncertain(clash.amount, "120,00", ["120,00", "119,00"])
        assertUncertain(clash.recipient, "Fremd AG", ["Fremd AG", "Musterwerk GmbH"])
        assertUncertain(clash.purpose, "X", ["X", "RE-2026-001 Beispiel"])

        let two = read(complete, codes: [code, other])
        XCTAssertNotNil(two.note)
        assertUncertain(two.iban, de)
        let broken = read(complete, codes: ["BCD\n002\n1\nSCT\n\nM\nDE72110220330123456789"])
        XCTAssertNotNil(broken.note)
        XCTAssertFalse(broken.iban.fromCode)
        assert(broken.iban, de)
    }

    func testIsInvoice() {
        XCTAssertTrue(Invoice.isInvoice(complete))
        XCTAssertFalse(Invoice.isInvoice("Rechnung ohne IBAN"))
        XCTAssertFalse(Invoice.isInvoice("Meine Bankverbindung \(de)"))
        XCTAssertFalse(Invoice.isInvoice("Rechnung IBAN DE72 1102 2033 0123 4567 89"))
    }

    func testNothing() {
        let r = Invoice(lines: [])
        for f in [r.recipient, r.iban, r.bic, r.amount, r.purpose] { assertMissing(f) }
    }
}
