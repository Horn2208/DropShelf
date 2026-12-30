import XCTest
import CoreImage
import Vision

/// IBANs: Beispiele aus EPC069-12 und der Wikipedia, sonst erfunden.
final class EPCCodeTests: XCTestCase {
    private let de = "DE71110220330123456789", fr = "FR1420041010050500013M02606"
    private let gb = "GB82WEST12345698765432", ch = "CH9300762011623852957"

    // MARK: IBAN

    func testIBANAcceptsSpacesAndLowercase() {
        for s in [de, "DE71 1102 2033 0123 4567 89", " de71\u{A0}1102\u{202F}2033\t0123 4567 89\n", fr, gb, ch,
                  "AT611904300234573201", "BE68539007547034", "NL91ABNA0417164300"] {
            XCTAssertNil(IBAN.check(s), s)
        }
        XCTAssertEqual(IBAN.normalize(" de71\u{A0}1102\u{202F}2033 "), "DE7111022033")
        XCTAssertEqual(IBAN.grouped(de), "DE71 1102 2033 0123 4567 89")
    }

    func testIBANProblems() {
        XCTAssertEqual(IBAN.check("  "), .empty)
        XCTAssertEqual(IBAN.check("DE72110220330123456789"), .checksum)
        XCTAssertEqual(IBAN.check("DE7111022033012345678"), .length(22))
        XCTAssertEqual(IBAN.check("DE711102203301234567890"), .length(22))
        XCTAssertEqual(IBAN.check("TR330006100519786457841326"), .country("TR"), "gültig, aber kein SEPA")
        XCTAssertEqual(IBAN.check("XX71110220330123456789"), .country("XX"))
        for s in ["1234", "D171110220330123456789", "DE7111022033012345678!", "ÄE71110220330123456789", "DE7１110220330123456789"] {
            XCTAssertEqual(IBAN.check(s), .format, s)
        }
    }

    /// Verwechslungen aus der Texterkennung werden nie still verbessert.
    func testIBANNeverRepairsConfusions() {
        for s in ["DE7111O220330123456789", "DE7I110220330123456789", "DE71110220330123456B89", "DE711102203301234S6789"] {
            XCTAssertNotNil(IBAN.check(s), s)
        }
        // Jede einzelne falsche oder vertauschte Ziffer fällt auf.
        let c = Array(de)
        for i in 2..<c.count {
            for d in "0123456789" where d != c[i] {
                var x = c; x[i] = d
                XCTAssertNotNil(IBAN.check(String(x)))
            }
            if i + 1 < c.count, c[i] != c[i + 1] {
                var x = c; x.swapAt(i, i + 1)
                XCTAssertNotNil(IBAN.check(String(x)))
            }
        }
    }

    /// 00, 01 und 99 ergeben teils auch Rest 1, werden aber nie vergeben.
    func testIBANCheckDigitRange() {
        for bban in 0..<200 {
            let b = String(format: "%018d", bban)
            for k in ["00", "01", "99"] { XCTAssertNotNil(IBAN.check("DE" + k + b)) }
        }
    }

    func testFindIBAN() {
        XCTAssertEqual(IBAN.find(in: "IBAN: DE71 1102 2033 0123 4567 89 BIC BHBLDEHHXXX"), [de])
        XCTAssertEqual(IBAN.find(in: "IBAN:DE71110220330123456789, \(gb)."), [de, gb])
        XCTAssertEqual(IBAN.find(in: "DE71 1102 2033\t0123 4567 89"), [de], "über Spalten zerteilt")
        for s in ["DE711102203301234567891", "XDE71110220330123456789", "DE72110220330123456789", "USt-IdNr. DE123456789 HRB 12345678", ""] {
            XCTAssertEqual(IBAN.find(in: s), [], s)
        }
    }

    func testBIC() {
        for s in ["BHBLDEHHXXX", "COBADEFF", "cobadeff"] { XCTAssertTrue(BIC.isValid(s), s) }
        for s in ["", "COBADEF", "COBADEFFX", "C0BADEFF", "COBADEFFXXXX", "COBA1EFF"] { XCTAssertFalse(BIC.isValid(s), s) }
        for s in [de, fr, "AT611904300234573201"] { XCTAssertFalse(IBAN.needsBIC(s), s) }
        for s in [gb, ch, "gb82 west 1234 5698 7654 32"] { XCTAssertTrue(IBAN.needsBIC(s), s) }
    }

    // MARK: Betrag

    func testAmounts() {
        let ok: [(String, String)] = [
            ("1.234,56 €", "1234.56"), ("1234,56 EUR", "1234.56"), ("EUR 1,234.56", "1234.56"), ("€ 12,5", "12.5"), ("1 234,56", "1234.56"),
            ("1\u{A0}234,56\u{A0}€", "1234.56"), ("1.234 €", "1234"), ("1'234.56 EUR", "1234.56"), ("1.234.567,89", "1234567.89"),
            ("1,234,567.89 €", "1234567.89"), ("1.234.567", "1234567"), ("119", "119"), ("0,01", "0.01"), ("999.999.999,99 €", "999999999.99"),
            ("119,00Euro", "119"), ("EUR119,00", "119"), ("12.50", "12.5"),
        ]
        for (s, v) in ok { XCTAssertEqual(Amount.parse(s), .value(Decimal(string: v, locale: Locale(identifier: "en_US_POSIX"))!), s) }
        for s in ["1,234", "1.234", "1,234 €", "1 234"] { XCTAssertEqual(Amount.parse(s), .ambiguous, s) }
        for s in ["", "€", "abc", "12,00-", "-12,00", "−12,00 €", "- 12,00", "0", "0,00 €", "0.234 €", "1000000000,00", "12,345,6", "1.23.456", "1.234.56,00",
                  "1234.567", "1.234.567.8", "12,00 $", "CHF 12,00", "12,00 13,00", "14.01.2026", "19 %", "١٢", "1e5", "12,00 x"] {
            XCTAssertEqual(Amount.parse(s), .invalid, s)
        }
    }

    func testAmountFormats() {
        func d(_ s: String) -> Decimal { Decimal(string: s, locale: Locale(identifier: "en_US_POSIX"))! }
        for (v, e, g) in [("1234.56", "EUR1234.56", "1.234,56"), ("12.3", "EUR12.30", "12,30"), ("0.01", "EUR0.01", "0,01"), ("5", "EUR5.00", "5,00"),
                          ("999999999.99", "EUR999999999.99", "999.999.999,99"), ("1000", "EUR1000.00", "1.000,00")] {
            XCTAssertEqual(Amount.epc(d(v)), e)
            XCTAssertEqual(Amount.display(d(v)), g)
            XCTAssertEqual(Amount.parse(g), .value(d(v)), "Anzeige muss wieder lesbar sein")
        }
        for v in ["0", "0.001", "12.345", "-1", "1000000000"] { XCTAssertNil(Amount.epc(d(v)), v) }
    }

    /// Alle Centbeträge einer Spanne gehen verlustfrei hin und zurück.
    func testEveryCentSurvives() {
        for c in stride(from: 1, through: 300_000, by: 7) {
            let d = Decimal(c) / 100
            XCTAssertEqual(Amount.epc(d), String(format: "EUR%d.%02d", c / 100, c % 100))
        }
    }

    // MARK: Payload (EPC069-12 v3.1, Abschnitt 2.2)

    private func error(_ p: Payment) -> EPCError? {
        do { _ = try p.payload(); return nil } catch { return error }
    }

    func testCompletePayload() throws {
        let p = Payment(recipient: "Müller & Söhne GmbH", iban: "DE71 1102 2033 0123 4567 89", bic: "BHBLDEHHXXX", amount: Decimal(string: "1234.56"), purpose: "Rechnung 2026-001")
        XCTAssertEqual(try p.payload(), "BCD\n002\n1\nSCT\n\nMüller & Söhne GmbH\nDE71110220330123456789\nEUR1234.56\n\n\nRechnung 2026-001", "BIC im EWR leer")
    }

    /// Beispiel V2 der Spezifikation, mit UTF-8 statt ISO 8859-1 und zwei Nachkommastellen.
    func testSpecExample() throws {
        let p = Payment(recipient: "François D'Alsace S.A.", iban: fr, amount: Decimal(string: "12.3"), purpose: "Client:Marie Louise La Lune")
        XCTAssertEqual(try p.payload(), "BCD\n002\n1\nSCT\n\nFrançois D'Alsace S.A.\nFR1420041010050500013M02606\nEUR12.30\n\n\nClient:Marie Louise La Lune")
    }

    func testMinimalPayloadHasNoTrailingSeparators() throws {
        XCTAssertEqual(try Payment(recipient: "Muster", iban: de).payload(), "BCD\n002\n1\nSCT\n\nMuster\nDE71110220330123456789")
        XCTAssertEqual(try Payment(recipient: "Muster", iban: de, amount: 5).payload(), "BCD\n002\n1\nSCT\n\nMuster\nDE71110220330123456789\nEUR5.00")
        XCTAssertEqual(try Payment(recipient: "Muster", iban: de, purpose: "R1").payload(), "BCD\n002\n1\nSCT\n\nMuster\nDE71110220330123456789\n\n\n\nR1")
    }

    func testBICOutsideEEA() throws {
        XCTAssertEqual(error(Payment(recipient: "M", iban: gb)), .bicMissing)
        XCTAssertEqual(error(Payment(recipient: "M", iban: gb, bic: "NOPE")), .bicInvalid)
        XCTAssertEqual(try Payment(recipient: "M", iban: gb, bic: "west gb22", amount: 1).payload(), "BCD\n002\n1\nSCT\nWESTGB22\nM\n\(gb)\nEUR1.00")
    }

    func testRequiredFieldsAndLimits() throws {
        XCTAssertEqual(error(Payment(recipient: " \n", iban: de)), .recipientMissing)
        XCTAssertEqual(error(Payment(recipient: "M", iban: "")), .iban(.empty))
        XCTAssertEqual(error(Payment(recipient: "M", iban: "DE72110220330123456789")), .iban(.checksum))
        XCTAssertEqual(error(Payment(recipient: "M", iban: de, amount: 0)), .amount)
        XCTAssertNil(error(Payment(recipient: String(repeating: "ä", count: 70), iban: de, purpose: String(repeating: "x", count: 100))))
        XCTAssertEqual(error(Payment(recipient: String(repeating: "x", count: 71), iban: de)), .recipientTooLong(71))
        XCTAssertNil(error(Payment(recipient: "M", iban: de, purpose: String(repeating: "x", count: 140))))
        XCTAssertEqual(error(Payment(recipient: "M", iban: de, purpose: String(repeating: "x", count: 141))), .purposeTooLong(141))
        // 331 Byte genau passen, 332 nicht.
        func p(_ extra: Int) -> Payment {
            Payment(recipient: "M", iban: de, amount: 1, purpose: String(repeating: "€", count: 92) + String(repeating: "x", count: extra))
        }
        let base = try p(0).payload().utf8.count
        XCTAssertEqual(try p(331 - base).payload().utf8.count, 331)
        XCTAssertEqual(error(p(332 - base)), .tooLarge(332))
        for e in [EPCError.recipientTooLong(71), .purposeTooLong(141), .tooLarge(332), .bicMissing, .iban(.country("TR"))] {
            XCTAssertFalse((e.errorDescription ?? "").isEmpty)
        }
        XCTAssertTrue(EPCError.purposeTooLong(141).localizedDescription.contains("Verwendungszweck"))
        XCTAssertTrue(EPCError.recipientTooLong(71).localizedDescription.contains("Empfänger"))
    }

    func testNoFieldCanInjectLines() throws {
        let evil = "A\nEUR9.99\r\nB\u{2028}C\u{2029}D\u{85}E\u{0}F\u{B}G\u{202E}H\u{200B}I"
        let s = try Payment(recipient: evil, iban: de, amount: 1, purpose: evil).payload()
        let clean = "A EUR9.99 B C D E F GHI"
        XCTAssertEqual(s, "BCD\n002\n1\nSCT\n\n\(clean)\n\(de)\nEUR1.00\n\n\n\(clean)")
        XCTAssertEqual(s.unicodeScalars.filter { $0.value < 32 }.count, 10)
    }

    // MARK: Vorhandenen Code lesen

    func testParsePayload() throws {
        let p = Payment(recipient: "Müller", iban: de, amount: Decimal(string: "12.3"), purpose: "R 1")
        let back = try XCTUnwrap(Payment.parse(p.payload()))
        XCTAssertEqual(back.payment, p)
        XCTAssertNil(back.doubt)
        let v1 = try XCTUnwrap(Payment.parse("BCD\r\n001\r\n1\r\nSCT\r\nBHBLDEHHXXX\r\nFranz Mustermänn\r\nDE71110220330123456789\r\nEUR12.3\r\nGDDS\r\nRF18539007547034"))
        XCTAssertEqual(v1.payment, Payment(recipient: "Franz Mustermänn", iban: de, bic: "BHBLDEHHXXX", amount: Decimal(string: "12.3"), purpose: "RF18539007547034"))
        XCTAssertNotNil(v1.doubt, "strukturierte Referenz")
        XCTAssertNotNil(Payment.parse("BCD\n002\n2\nSCT\n\nFranþois\n\(de)")?.doubt, "anderer Zeichensatz mit Sonderzeichen")
        for s in ["https://example.com", "", "BCD", "BCD\n003\n1\nSCT\n\nM\n\(de)", "BCD\n002\n9\nSCT\n\nM\n\(de)", "BCD\n002\n1\nXXX\n\nM\n\(de)",
                  "BCD\n002\n1\nSCT\n\nM\nDE72110220330123456789", "BCD\n002\n1\nSCT\n\n\n\(de)", "BCD\n002\n1\nSCT\n\nM\n\(de)\nUSD5.00",
                  "BCD\n002\n1\nSCT\n\nM\n\(de)\nEUR5,00", "BCD\n002\n1\nSCT\n\nM\n\(gb)", "BCD\n002\n1\nSCT\n\nM\n\(de)\nEUR1\n\n\na\nb\nc"] {
            XCTAssertNil(Payment.parse(s), s)
        }
    }

    // MARK: QR-Bild

    private func decode(_ image: CGImage) throws -> [String] {
        let r = VNDetectBarcodesRequest()
        r.symbologies = [.qr]
        try VNImageRequestHandler(cgImage: image).perform([r])
        return (r.results ?? []).compactMap(\.payloadStringValue)
    }

    func testRoundTripIsByteExact() throws {
        for p in [Payment(recipient: "Müller & Söhne GmbH", iban: de, amount: Decimal(string: "1234.56"), purpose: "Grüße ß € 2026"),
                  Payment(recipient: "M", iban: de),
                  Payment(recipient: "M", iban: gb, bic: "WESTGB22", purpose: String(repeating: "€", count: 80))] {
            let s = try p.payload(), image = try XCTUnwrap(QRCode.image(s, maxModules: QRCode.maxEPCModules))
            XCTAssertEqual(try decode(image).map { Array($0.utf8) }, [Array(s.utf8)])
            let ci = CIDetector(ofType: CIDetectorTypeQRCode, context: nil)?.features(in: CIImage(cgImage: image)).first as? CIQRCodeFeature
            XCTAssertEqual(ci?.messageString, s)
            XCTAssertEqual(ci?.symbolDescriptor?.errorCorrectionLevel, .levelM)
        }
    }

    func testImageGeometry() throws {
        let full = String(repeating: "x", count: 331)
        let image = try XCTUnwrap(QRCode.image(full, maxModules: QRCode.maxEPCModules), "331 Byte passen in Version 13")
        XCTAssertNil(QRCode.image(full + "x", maxModules: QRCode.maxEPCModules))
        XCTAssertNil(QRCode.image(String(repeating: "x", count: 5000)))
        XCTAssertEqual(image.width, image.height)
        XCTAssertEqual(image.width % 77, 0, "69 Module + 2 × 4 Rand, ganze Pixel je Modul")
        XCTAssertTrue((900...1024).contains(image.width))
        // Nur Schwarz und Weiß, vier Module Rand.
        var px = [UInt8](repeating: 0, count: image.width * image.height)
        let ctx = try XCTUnwrap(CGContext(data: &px, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: image.width,
                                          space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue))
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        XCTAssertEqual(Set(px), [0, 255])
        let m = image.width / 77, dark = px.indices.filter { px[$0] == 0 }
        XCTAssertEqual(dark.map { $0 % image.width }.min(), 4 * m)
        XCTAssertEqual(dark.map { $0 / image.width }.min(), 4 * m)
        XCTAssertEqual(dark.map { $0 % image.width }.max(), image.width - 4 * m - 1)
    }

    func testPNG() throws {
        let data = try XCTUnwrap(QRCode.png(try XCTUnwrap(QRCode.image("https://example.com/ü"))))
        let src = try XCTUnwrap(CGImageSourceCreateWithData(data as CFData, nil))
        XCTAssertEqual(try decode(try XCTUnwrap(CGImageSourceCreateImageAtIndex(src, 0, nil))), ["https://example.com/ü"])
    }
}
