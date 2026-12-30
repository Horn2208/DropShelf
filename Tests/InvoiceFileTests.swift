import XCTest
import AppKit
import CoreImage
import PDFKit
import UniformTypeIdentifiers

/// Eine erfundene Rechnung als Text-PDF, als Scan-PDF und als leicht gedrehtes, schwaches JPG durch die ganze Kette.
@MainActor
final class InvoiceFileTests: XCTestCase {
    private var tmp: URL!
    override func setUp() async throws {
        tmp = FileManager.default.temporaryDirectory.appendingPathComponent("dropshelf-invoice-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
    }
    override func tearDown() async throws { try? FileManager.default.removeItem(at: tmp) }

    private func read(_ url: URL) throws -> Invoice {
        let r = try TextRecognition.layout(url)
        return Invoice(lines: r.lines, codes: r.codes)
    }

    private func check(_ r: Invoice, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(r.recipient.value, "Musterwerk Übung GmbH", file: file, line: line)
        XCTAssertEqual(r.iban.value, "DE71 1102 2033 0123 4567 89", file: file, line: line)
        XCTAssertEqual(r.amount.value, "1.190,00", file: file, line: line)
        XCTAssertEqual(r.purpose.value, "RE-2026-0815", file: file, line: line)
    }

    func testTextPDF() throws {
        let url = SampleInvoice.pdf(in: tmp)
        let r = try read(url)
        check(r)
        for f in [r.recipient, r.iban, r.amount, r.purpose] { XCTAssertEqual(f.state, .ok) }
        let f = TextRecognition.facts(url)
        XCTAssertTrue((f.hasText, f.isInvoice) == (false, true))
    }

    /// Quer gezeichnet und per Seitendrehung aufrecht gestellt.
    func testRotatedPage() throws {
        let doc = try XCTUnwrap(PDFDocument(url: SampleInvoice.pdf(in: tmp, sideways: true)))
        doc.page(at: 0)?.rotation = 90
        let url = tmp.appendingPathComponent("quer.pdf")
        XCTAssertTrue(doc.write(to: url))
        check(try read(url))
    }

    func testScannedPDFAndRotatedJPG() throws {
        let scan = SampleInvoice.scan(in: tmp)
        check(try read(scan))
        let f = TextRecognition.facts(scan)
        XCTAssertTrue((f.hasText, f.isInvoice) == (true, true))
        for degrees in [1.5, -2.5] { check(try read(SampleInvoice.jpg(in: tmp, degrees: degrees))) }
    }

    func testCodeOnTheInvoice() throws {
        let code = try Payment(recipient: "Musterwerk Übung GmbH", iban: SampleInvoice.iban, amount: 1190, purpose: "RE-2026-0815").payload()
        for url in [SampleInvoice.pdf(in: tmp, code: code), SampleInvoice.jpg(in: tmp, degrees: 0, code: code)] {
            let r = try read(url)
            check(r)
            for f in [r.recipient, r.iban, r.amount, r.purpose] {
                XCTAssertTrue(f.fromCode)
                XCTAssertEqual(f.state, .ok)
            }
        }
    }

    func testTextWithoutIBANIsNoInvoice() {
        XCTAssertFalse(TextRecognition.facts(SampleInvoice.pdf(in: tmp, bank: false)).isInvoice)
        XCTAssertFalse(TextRecognition.facts(tmp.appendingPathComponent("fehlt.pdf")).isInvoice)
    }
}

/// Zeichnet die erfundene Rechnung (A4, zwei Spalten).
@MainActor enum SampleInvoice {
    static let iban = "DE71110220330123456789"

    private static func draw(in ctx: CGContext, bank: Bool, code: String?) {
        func text(_ s: String, _ x: CGFloat, _ y: CGFloat, _ size: CGFloat = 11) {
            ctx.textPosition = CGPoint(x: x, y: 842 - y)
            CTLineDraw(CTLineCreateWithAttributedString(NSAttributedString(string: s, attributes: [
                .font: NSFont(name: "Helvetica", size: size)!, .foregroundColor: NSColor.black])), ctx)
        }
        text("Musterwerk Übung GmbH", 60, 70, 18)
        text("Rechnungsempfänger:", 60, 120); text("Erika Beispiel", 60, 136); text("Beispielweg 1, 12345 Musterstadt", 60, 152)
        text("Rechnungsnummer:", 360, 120); text("RE-2026-0815", 470, 120)
        text("Rechnungsdatum:", 360, 136); text("14.01.2026", 470, 136)
        text("Rechnung", 60, 210, 16)
        text("Pos", 60, 240); text("Beschreibung", 100, 240); text("Gesamtbetrag", 450, 240)
        text("1", 60, 258); text("Erfundene Beratung", 100, 258); text("800,00 €", 470, 258)
        text("2", 60, 276); text("Erfundene Schulung", 100, 276); text("200,00 €", 470, 276)
        text("Nettobetrag", 330, 310); text("1.000,00 €", 465, 310)
        text("zzgl. 19 % MwSt.", 330, 328); text("190,00 €", 470, 328)
        text("Rechnungsbetrag", 330, 346); text("1.190,00 €", 465, 346)
        text("Bitte überweisen Sie den Betrag bis zum 28.01.2026.", 60, 400)
        if bank {
            text("Kontoinhaber:", 60, 430); text("Musterwerk Übung GmbH", 180, 430)
            text("IBAN:", 60, 448); text("DE71 1102 2033 0123 4567 89", 180, 448)
            text("BIC:", 60, 466); text("BHBLDEHHXXX", 180, 466)
            text("Verwendungszweck:", 60, 484); text("RE-2026-0815", 180, 484)
        }
        if let code, let image = QRCode.image(code) { ctx.interpolationQuality = .none; ctx.draw(image, in: CGRect(x: 400, y: 340, width: 110, height: 110)) }
    }

    private static func write(_ dir: URL, _ size: CGSize = CGSize(width: 595, height: 842), _ draw: (CGContext) -> Void) -> URL {
        let url = dir.appendingPathComponent("Rechnung-\(UUID().uuidString.prefix(6)).pdf")
        var box = CGRect(origin: .zero, size: size)
        let ctx = CGContext(url as CFURL, mediaBox: &box, nil)!
        ctx.beginPDFPage(nil); draw(ctx); ctx.endPDFPage(); ctx.closePDF()
        return url
    }

    static func pdf(in dir: URL, bank: Bool = true, code: String? = nil, sideways: Bool = false) -> URL {
        write(dir, sideways ? CGSize(width: 842, height: 595) : CGSize(width: 595, height: 842)) {
            if sideways { $0.translateBy(x: 842, y: 0); $0.rotate(by: .pi / 2) }
            draw(in: $0, bank: bank, code: code)
        }
    }

    static func scan(in dir: URL) -> URL {
        let image = photo(degrees: 0, code: nil)
        return write(dir) { $0.draw(image, in: CGRect(x: 0, y: 0, width: 595, height: 842)) }
    }

    /// Rund 200 dpi, gedreht, leicht unscharf und grau.
    private static func photo(degrees: Double, code: String?) -> CGImage {
        let ctx = CGContext(data: nil, width: 1650, height: 2340, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        ctx.setFillColor(CGColor(gray: 0.93, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: 1650, height: 2340))
        ctx.translateBy(x: 825, y: 1170); ctx.rotate(by: degrees * .pi / 180); ctx.scaleBy(x: 2.7, y: 2.7); ctx.translateBy(x: -297.5, y: -421)
        draw(in: ctx, bank: true, code: code)
        let sharp = CIImage(cgImage: ctx.makeImage()!)
        return CIContext().createCGImage(sharp.applyingGaussianBlur(sigma: 0.8).cropped(to: sharp.extent), from: sharp.extent)!
    }

    static func jpg(in dir: URL, degrees: Double, code: String? = nil) -> URL {
        let url = dir.appendingPathComponent("Foto-\(UUID().uuidString.prefix(6)).jpg")
        let d = CGImageDestinationCreateWithURL(url as CFURL, UTType.jpeg.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(d, photo(degrees: degrees, code: code), [kCGImageDestinationLossyCompressionQuality: 0.5] as CFDictionary)
        CGImageDestinationFinalize(d)
        return url
    }
}
