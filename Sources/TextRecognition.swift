import Foundation
import PDFKit
import UniformTypeIdentifiers
import Vision

/// „Text kopieren“: QR-Code und Texterkennung, offline (`VN…`-Klassen, macOS 14). Läuft synchron, also nie auf dem Main-Actor aufrufen.
enum TextRecognition {
    enum Result: Equatable, Sendable { case text(String), link(URL), nothing }

    /// So viele Seiten eines PDFs ohne eigenen Text werden höchstens erkannt.
    static let maxPages = 20

    /// http(s) mit Host ist ein Link, alles andere Text.
    static func classify(payload: String) -> Result {
        let s = payload.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !s.isEmpty else { return .nothing }
        if !s.contains(where: \.isWhitespace), let u = URL(string: s), ["http", "https"].contains(u.scheme?.lowercased()),
           u.host?.isEmpty == false {
            return .link(u)
        }
        return .text(s)
    }

    static func joinLines(_ lines: [String]) -> String {
        lines.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }.joined(separator: "\n")
    }

    /// Bild: erst QR-Code (`qrCode: false`: nur Text), dann Text. PDF: eigener Text, sonst die ersten `maxPages` Seiten erkennen (`truncated`: es gab mehr).
    static func recognize(_ url: URL, qrCode: Bool = true) throws -> (result: Result, truncated: Bool) {
        let started = url.startAccessingSecurityScopedResource()
        defer { if started { url.stopAccessingSecurityScopedResource() } }
        func found(_ s: String) -> Result { s.isEmpty ? .nothing : .text(s) }

        if UTType(filenameExtension: url.pathExtension)?.conforms(to: .pdf) == true {
            guard let doc = PDFDocument(url: url), !doc.isLocked else { throw PDFToolsError.unreadable }
            let own = doc.string?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if !own.isEmpty { return (.text(own), false) }
            let pages = try (0..<min(doc.pageCount, maxPages)).map { i in
                try autoreleasepool {  // Obergrenze nur für Plakatgrößen (ab etwa 1,35 m), sonst mehrere GB je Seite
                    guard let page = doc.page(at: i) else { return "" }
                    return try text(in: VNImageRequestHandler(cgImage: PDFConverter.renderPage(page, options: .init(imageScale: .maxEdge(8000)))))
                }
            }
            return (found(joinLines(pages)), doc.pageCount > maxPages)
        }

        let (image, orientation) = try load(url)
        guard min(image.width, image.height) > 2 else { return (.nothing, false) }  // lehnt Vision mit Fehler ab
        let handler = VNImageRequestHandler(cgImage: image, orientation: orientation)

        if qrCode {
            let codes = VNDetectBarcodesRequest()
            codes.symbologies = [.qr]
            try handler.perform([codes])
            if let payload = codes.results?.lazy.compactMap(\.payloadStringValue).first {
                let r = classify(payload: payload)
                if r != .nothing { return (r, false) }
            }
        }
        return (found(try text(in: handler)), false)
    }

    private static func load(_ url: URL) throws -> (CGImage, CGImagePropertyOrientation) {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil), let image = CGImageSourceCreateImageAtIndex(src, 0, nil)
        else { throw ConvertError.unreadable }
        let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any]
        return (image, CGImagePropertyOrientation(rawValue: (props?[kCGImagePropertyOrientation] as? UInt32) ?? 1) ?? .up)
    }

    // MARK: Rechnungen

    /// So viele Seiten einer Rechnung werden höchstens gelesen.
    static let maxInvoicePages = 5

    /// Text mit Lage und Sicherheit, dazu die Inhalte aller QR-Codes. PDF-Seiten mit eigenem Text gelten als sicher gelesen, andere werden erkannt.
    static func layout(_ url: URL, maxPages: Int = maxInvoicePages, codes wantsCodes: Bool = true) throws -> (lines: [TextLine], codes: [String], truncated: Bool) {
        let started = url.startAccessingSecurityScopedResource()
        defer { if started { url.stopAccessingSecurityScopedResource() } }
        func codes(_ handler: VNImageRequestHandler) -> [String] {
            let request = VNDetectBarcodesRequest()
            request.symbologies = [.qr]
            try? handler.perform([request])
            return (request.results ?? []).compactMap(\.payloadStringValue)
        }
        if UTType(filenameExtension: url.pathExtension)?.conforms(to: .pdf) == true {
            guard let doc = PDFDocument(url: url), !doc.isLocked else { throw PDFToolsError.unreadable }
            var lines: [TextLine] = [], found: [String] = []
            for i in 0..<min(doc.pageCount, maxPages) {
                try autoreleasepool {
                    guard let page = doc.page(at: i) else { return }
                    let own = ownLines(page, i)
                    guard own.isEmpty || wantsCodes else { return lines += own }
                    let image = try PDFConverter.renderPage(page, options: .init(imageScale: .maxEdge(own.isEmpty ? 8000 : 3000)))
                    let handler = VNImageRequestHandler(cgImage: image)
                    lines += own.isEmpty ? try scannedLines(handler, CGSize(width: image.width, height: image.height), i) : own
                    if wantsCodes { found += codes(handler) }
                }
            }
            return (lines, found, doc.pageCount > maxPages)
        }
        let (image, orientation) = try load(url)
        guard min(image.width, image.height) > 2 else { return ([], [], false) }
        let handler = VNImageRequestHandler(cgImage: image, orientation: orientation)
        let turned = orientation.rawValue > 4  // um 90° gedreht
        let size = CGSize(width: turned ? image.height : image.width, height: turned ? image.width : image.height)
        return (try scannedLines(handler, size, 0), wantsCodes ? codes(handler) : [], false)
    }

    /// Eigener Text einer PDF-Seite, an Zeilenenden und breiten Lücken (Spalten) geteilt. Wortweise über `selection(for:)`:
    /// `characterBounds(at:)` zählt Zeilenumbrüche nicht mit und verrutscht dadurch gegen `string`.
    private static func ownLines(_ page: PDFPage, _ index: Int) -> [TextLine] {
        let s = page.string ?? "", toPage = page.transform(for: .cropBox)
        let crop = page.bounds(for: .cropBox), height = page.rotation % 180 == 0 ? crop.height : crop.width
        var lines: [TextLine] = []
        for row in s.split(whereSeparator: \.isNewline) {
            var open = false  // Wort gehört noch zum letzten Stück
            for word in row.split(whereSeparator: \.isWhitespace) {
                let found = page.selection(for: NSRange(word.startIndex..<word.endIndex, in: s))
                let b = (found?.bounds(for: page) ?? .zero).applying(toPage)
                let box = CGRect(x: b.minX, y: height - b.maxY, width: b.width, height: b.height)
                let sure: Float = found?.string == String(word) ? 1 : 0  // Lage passt nicht zum Text: nie als sicher ausgeben
                if open, let last = lines.last, box.minX >= last.box.minX, box.minX - last.box.maxX < 1.2 * last.box.height,
                   abs(box.midY - last.box.midY) < last.box.height / 2 {
                    lines[lines.count - 1].text += " " + word
                    lines[lines.count - 1].box = last.box.union(box)
                    lines[lines.count - 1].confidence = min(last.confidence, sure)
                } else { lines.append(TextLine(text: String(word), confidence: sure, box: box, page: index)) }
                open = true
            }
        }
        return lines
    }

    /// Ohne Sprachkorrektur (sie „verbessert“ Nummern). Eine leicht schiefe Aufnahme wird rechnerisch gerade gedreht, damit
    /// Beschriftung und Wert derselben Zeile zusammenfinden.
    private static func scannedLines(_ handler: VNImageRequestHandler, _ size: CGSize, _ page: Int) throws -> [TextLine] {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = false
        request.recognitionLanguages = ["de-DE", "en-US"]
        try handler.perform([request])
        func px(_ p: CGPoint) -> CGPoint { CGPoint(x: p.x * size.width, y: (1 - p.y) * size.height) }
        let found = (request.results ?? []).compactMap { o in o.topCandidates(1).first.map { ($0, px(o.topLeft), px(o.topRight), px(o.bottomLeft), px(o.bottomRight)) } }
        let angles = found.filter { $0.0.string.count >= 8 }.map { atan2($0.2.y - $0.1.y, $0.2.x - $0.1.x) }.sorted()
        let angle = angles.isEmpty ? 0 : angles[angles.count / 2]
        return found.map { text, tl, tr, bl, br in
            let mid = CGPoint(x: (tl.x + br.x) / 2, y: (tl.y + br.y) / 2).applying(CGAffineTransform(rotationAngle: -angle))
            let w = hypot(tr.x - tl.x, tr.y - tl.y), h = hypot(bl.x - tl.x, bl.y - tl.y)
            return TextLine(text: text.string, confidence: text.confidence, box: CGRect(x: mid.x - w / 2, y: mid.y - h / 2, width: w, height: h), page: page)
        }
    }

    /// Für die Vorschläge: Steckt lesbarer Text in dem Bild bzw. auf der ersten Seite einer PDF ohne eigenen Text,
    /// ist es eine Rechnung, und welcher Dateiname passt? Der erkannte Text verlässt die Funktion nicht. Genau gelesen wird ein
    /// Scan nur, wenn die schnelle Prüfung genug Ziffern für eine IBAN gesehen hat; Rechnung und Name teilen sich das.
    static func facts(_ url: URL) -> (hasText: Bool, isInvoice: Bool, name: String?) {
        let quick = quickLines(url), hasText = isMeaningful(quick)
        if hasText {
            guard quick.joined().filter(\.isNumber).count >= 12, let scan = try? layout(url, maxPages: 1, codes: false) else { return (true, false, nil) }
            return (true, Invoice.isInvoice(scan.lines.map(\.text).joined(separator: "\n")), NameSuggestion.suggest(scan.lines, partial: scan.truncated))
        }
        let started = url.startAccessingSecurityScopedResource()
        defer { if started { url.stopAccessingSecurityScopedResource() } }
        guard UTType(filenameExtension: url.pathExtension)?.conforms(to: .pdf) == true, let doc = PDFDocument(url: url), !doc.isLocked else { return (false, false, nil) }
        let own = (0..<min(doc.pageCount, maxInvoicePages)).compactMap { doc.page(at: $0)?.string }.joined(separator: "\n")
        // Nur mit eigenem Text auf Seite 1, sonst würde `layout` sie erkennen.
        var name: String?
        if doc.page(at: 0)?.string?.contains(where: { !$0.isWhitespace }) == true, let first = try? layout(url, maxPages: 1, codes: false) {
            name = NameSuggestion.suggest(first.lines, partial: first.truncated)
        }
        return (false, Invoice.isInvoice(own), name)
    }

    /// Grob und schnell (verkleinert, `.fast`); PDFs mit eigenem Text: leer.
    private static func quickLines(_ url: URL) -> [String] {
        let started = url.startAccessingSecurityScopedResource()
        defer { if started { url.stopAccessingSecurityScopedResource() } }
        let image: CGImage?
        if UTType(filenameExtension: url.pathExtension)?.conforms(to: .pdf) == true {
            guard let doc = PDFDocument(url: url), !doc.isLocked, let page = doc.page(at: 0),
                  (page.string ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return [] }
            image = try? PDFConverter.renderPage(page, options: .init(imageScale: .maxEdge(2048)))
        } else {
            image = CGImageSourceCreateWithURL(url as CFURL, nil).flatMap {
                CGImageSourceCreateThumbnailAtIndex($0, 0, [
                    kCGImageSourceCreateThumbnailFromImageAlways: true,
                    kCGImageSourceCreateThumbnailWithTransform: true,  // Ausrichtung aus EXIF
                    kCGImageSourceThumbnailMaxPixelSize: 2048,
                ] as CFDictionary)
            }
        }
        guard let image, min(image.width, image.height) > 2 else { return [] }
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .fast
        request.recognitionLanguages = ["de-DE", "en-US"]
        try? VNImageRequestHandler(cgImage: image).perform([request])
        return (request.results ?? []).compactMap { $0.topCandidates(1).first }.filter { $0.confidence >= 0.5 }.map(\.string)
    }

    /// Mindestens acht Zeichen in Wörtern ab drei Buchstaben/Ziffern; Muster in Fotos liefern sonst einzelne Zeichen.
    static func isMeaningful(_ lines: [String]) -> Bool {
        lines.flatMap { $0.split { !$0.isLetter && !$0.isNumber } }.filter { $0.count >= 3 }.reduce(0) { $0 + $1.count } >= 8
    }

    private static func text(in handler: VNImageRequestHandler) throws -> String {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.automaticallyDetectsLanguage = true
        request.recognitionLanguages = ["de-DE", "en-US"]
        try handler.perform([request])
        return joinLines((request.results ?? []).compactMap { $0.topCandidates(1).first?.string })
    }
}
