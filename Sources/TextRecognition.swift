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

        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil), let image = CGImageSourceCreateImageAtIndex(src, 0, nil)
        else { throw ConvertError.unreadable }
        guard min(image.width, image.height) > 2 else { return (.nothing, false) }  // lehnt Vision mit Fehler ab
        let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any]
        let orientation = CGImagePropertyOrientation(rawValue: (props?[kCGImagePropertyOrientation] as? UInt32) ?? 1) ?? .up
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

    /// Für die Vorschläge: Steckt lesbarer Text in dem Bild bzw. auf der ersten Seite einer PDF ohne eigenen Text?
    /// Grob und schnell (verkleinert, `.fast`), nur Ja/Nein; der erkannte Text verlässt die Funktion nicht.
    static func hasScannedText(_ url: URL) -> Bool {
        let started = url.startAccessingSecurityScopedResource()
        defer { if started { url.stopAccessingSecurityScopedResource() } }
        let image: CGImage?
        if UTType(filenameExtension: url.pathExtension)?.conforms(to: .pdf) == true {
            guard let doc = PDFDocument(url: url), !doc.isLocked, let page = doc.page(at: 0),
                  (page.string ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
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
        guard let image, min(image.width, image.height) > 2 else { return false }
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .fast
        request.recognitionLanguages = ["de-DE", "en-US"]
        try? VNImageRequestHandler(cgImage: image).perform([request])
        return isMeaningful((request.results ?? []).compactMap { $0.topCandidates(1).first }.filter { $0.confidence >= 0.5 }.map(\.string))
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
