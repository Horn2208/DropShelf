import XCTest
import AVFoundation
import CoreImage
import ImageIO
import PDFKit
import UniformTypeIdentifiers

/// Datenschutz-Versprechen: Ergebnis zurücklesen (ImageIO und rohe Bytes), nicht dem Schreiber glauben.
final class OptimizeTests: XCTestCase {
    private var tmp: URL!
    private var cache: URL!
    private let fm = FileManager.default

    override func setUpWithError() throws {
        tmp = fm.temporaryDirectory.appendingPathComponent("dropshelf-optimize-" + UUID().uuidString)
        cache = tmp.appendingPathComponent("cache")
        try fm.createDirectory(at: tmp, withIntermediateDirectories: true)
    }
    override func tearDownWithError() throws { try? fm.removeItem(at: tmp) }

    private func secrets(_ url: URL) throws -> [String] {
        let s = String(data: try Data(contentsOf: url), encoding: .isoLatin1)!
        return s.matches(of: /SECRET[A-Z]+/).map { String($0.output) }
    }

    /// Festes Bild (Verlauf mit feiner Struktur; Zufallsrauschen lag bei HEIC knapp an der Vergleichsgrenze) in Display P3, hochkant per Ausrichtung 6, mit GPS, Exif, TIFF, IPTC, PNG-Text und (wenn möglich) XMP.
    private func photo(_ name: String, _ type: UTType) throws -> URL {
        let ctx = CGContext(data: nil, width: 96, height: 48, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpace(name: CGColorSpace.displayP3)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        for x in 0..<96 {
            for y in 0..<48 {
                let red = CGFloat(y) / 48 * 0.7 + CGFloat((x * 7 + y * 13) % 16) / 16 * 0.3
                ctx.setFillColor(red: red, green: CGFloat(x) / 96, blue: 0.2, alpha: 1)
                ctx.fill(CGRect(x: x, y: y, width: 1, height: 1))
            }
        }
        let meta0: [CFString: Any] = [
            kCGImagePropertyOrientation: 6,
            kCGImageDestinationLossyCompressionQuality: 1,
            kCGImagePropertyGPSDictionary: [kCGImagePropertyGPSLatitude: 52.5, kCGImagePropertyGPSLatitudeRef: "N",
                                            kCGImagePropertyGPSLongitude: 13.4, kCGImagePropertyGPSLongitudeRef: "E"],
            kCGImagePropertyExifDictionary: [kCGImagePropertyExifBodySerialNumber: "SECRETSERIAL",
                                             kCGImagePropertyExifLensModel: "SECRETLENS",
                                             kCGImagePropertyExifUserComment: "SECRETCOMMENT",
                                             kCGImagePropertyExifCameraOwnerName: "SECRETOWNER",
                                             kCGImagePropertyExifDateTimeOriginal: "2020:01:02 03:04:05"],
            kCGImagePropertyTIFFDictionary: [kCGImagePropertyTIFFMake: "SECRETMAKE", kCGImagePropertyTIFFModel: "SECRETMODEL",
                                             kCGImagePropertyTIFFArtist: "SECRETARTIST"],
            kCGImagePropertyIPTCDictionary: [kCGImagePropertyIPTCByline: ["SECRETBYLINE"], kCGImagePropertyIPTCCity: "SECRETCITY"],
            kCGImagePropertyPNGDictionary: [kCGImagePropertyPNGAuthor: "SECRETPNGAUTHOR", kCGImagePropertyPNGComment: "SECRETPNGTEXT"],
        ]
        let url = tmp.appendingPathComponent(name)
        let d = CGImageDestinationCreateWithURL(url as CFURL, type.identifier as CFString, 1, nil)!
        if type == .heic {  // XMP gleich beim Schreiben: ImageIOs Nachtrag stürzt bei HEIC ab.
            let xmp = CGImageMetadataCreateMutable()
            CGImageMetadataSetValueWithPath(xmp, nil, "xmp:Label" as CFString, "SECRETXMP" as CFString)
            CGImageDestinationAddImageAndMetadata(d, ctx.makeImage()!, xmp, meta0 as CFDictionary)
        } else {
            CGImageDestinationAddImage(d, ctx.makeImage()!, meta0 as CFDictionary)
        }
        guard CGImageDestinationFinalize(d) else { throw XCTSkip("\(type.identifier) nicht schreibbar") }

        if type != .heic {
            let src = CGImageSourceCreateWithData(try Data(contentsOf: url) as CFData, nil)!
            let meta = CGImageSourceCopyMetadataAtIndex(src, 0, nil).flatMap(CGImageMetadataCreateMutableCopy) ?? CGImageMetadataCreateMutable()
            CGImageMetadataSetValueWithPath(meta, nil, "xmp:Label" as CFString, "SECRETXMP" as CFString)
            let out = CGImageDestinationCreateWithURL(url as CFURL, type.identifier as CFString, 1, nil)!
            let o = [kCGImageDestinationMetadata: meta, kCGImageDestinationMergeMetadata: true] as CFDictionary
            XCTAssertTrue(CGImageDestinationCopyImageSource(out, src, o, nil))
        }
        XCTAssertNotNil(props(url)[kCGImagePropertyGPSDictionary], "Testbild ohne GPS")
        XCTAssertTrue(try secrets(url).contains("SECRETXMP"), "Testbild ohne XMP")
        return url
    }

    private func props(_ url: URL) -> [CFString: Any] {
        CGImageSourceCopyPropertiesAtIndex(CGImageSourceCreateWithURL(url as CFURL, nil)!, 0, nil) as! [CFString: Any]
    }

    private func pixels(_ url: URL) -> Data {
        CGImageSourceCreateImageAtIndex(CGImageSourceCreateWithURL(url as CFURL, nil)!, 0, nil)!.dataProvider!.data! as Data
    }

    /// Sichtbare Größe: Ausrichtung angewandt.
    private func displayed(_ url: URL) -> CGSize {
        let src = CGImageSourceCreateWithURL(url as CFURL, nil)!
        let img = CGImageSourceCreateThumbnailAtIndex(src, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
        ] as CFDictionary)!
        return CGSize(width: img.width, height: img.height)
    }

    private func checkClean(_ out: URL, from src: URL, file: StaticString = #filePath, line: UInt = #line) throws {
        XCTAssertEqual(try secrets(out), [], file: file, line: line)
        let p = props(out)
        XCTAssertNil(p[kCGImagePropertyGPSDictionary], file: file, line: line)
        XCTAssertNil(p[kCGImagePropertyIPTCDictionary], file: file, line: line)
        XCTAssertNil((p[kCGImagePropertyExifDictionary] as? [CFString: Any])?[kCGImagePropertyExifDateTimeOriginal], file: file, line: line)
        XCTAssertEqual(p[kCGImagePropertyOrientation] as? Int, 6, file: file, line: line)
        XCTAssertEqual(p[kCGImagePropertyPixelWidth] as? Int, 96, file: file, line: line)
        XCTAssertEqual(p[kCGImagePropertyProfileName] as? String, "Display P3", file: file, line: line)
        XCTAssertEqual(displayed(out), CGSize(width: 48, height: 96), file: file, line: line)
    }

    private func checkStrip(_ name: String, _ type: UTType) async throws {
        let src = try photo(name, type)
        let before = try Data(contentsOf: src)
        let r = await Optimize.job([src], .strip, cacheDir: cache)
        let out = try XCTUnwrap(r.add.first, r.notice ?? "kein Ergebnis")
        XCTAssertNotEqual(out, src)
        XCTAssertTrue(out.lastPathComponent.contains("(ohne Metadaten)"))
        XCTAssertEqual(try Data(contentsOf: src), before, "Original unverändert")
        try checkClean(out, from: src)
        XCTAssertEqual(pixels(out), pixels(src), "Pixel nicht neu kodiert")
        XCTAssertEqual(r.notice, "GPS entfernt: „\(name)“.")
    }

    func testStripJPEG() async throws { try await checkStrip("a.jpg", .jpeg) }
    func testStripHEIC() async throws { try await checkStrip("a.heic", .heic) }
    func testStripPNG() async throws { try await checkStrip("a.png", .png) }
    func testStripTIFF() async throws { try await checkStrip("a.tiff", .tiff) }

    func testStripProgressiveJPEG() async throws {
        let src = tmp.appendingPathComponent("prog.jpg")
        let img = CGImageSourceCreateImageAtIndex(CGImageSourceCreateWithURL(try photo("b.jpg", .jpeg) as CFURL, nil)!, 0, nil)!
        let d = CGImageDestinationCreateWithURL(src as CFURL, UTType.jpeg.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(d, img, [kCGImagePropertyJFIFDictionary: [kCGImagePropertyJFIFIsProgressive: true]] as CFDictionary)
        XCTAssertTrue(CGImageDestinationFinalize(d))
        XCTAssertNotNil(try Data(contentsOf: src).range(of: Data([0xFF, 0xC2])))
        let r = await Optimize.job([src], .strip, cacheDir: cache)
        XCTAssertEqual(pixels(try XCTUnwrap(r.add.first, r.notice ?? "")), pixels(src))
    }

    func testStripJPEGKeepsCompressedDataAndDropsAppendedData() async throws {
        let src = try photo("m.jpg", .jpeg)
        let h = try FileHandle(forWritingTo: src)  // wie Motion Photo: Anhang hinter dem Bildende
        try h.seekToEnd()
        try h.write(contentsOf: Data("SECRETTRAILER".utf8))
        try h.close()
        let r = await Optimize.job([src], .strip, cacheDir: cache)
        let out = try Data(contentsOf: try XCTUnwrap(r.add.first, r.notice ?? ""))
        XCTAssertEqual(try secrets(r.add[0]), [])
        let sos = Data([0xFF, 0xDA])
        let original = try Data(contentsOf: src)
        let scan = original[original.range(of: sos, options: .backwards)!.lowerBound...].dropLast("SECRETTRAILER".utf8.count)
        XCTAssertEqual(out.suffix(scan.count), Data(scan))
    }

    func testShrinkJPEGAndHEIC() async throws {
        for (name, type) in [("s.jpg", UTType.jpeg), ("s.heic", .heic)] {
            let src = try photo(name, type)
            let before = try Data(contentsOf: src)
            let r = await Optimize.job([src], .shrink, cacheDir: cache)
            let out = try XCTUnwrap(r.add.first, r.notice ?? "kein Ergebnis")
            XCTAssertLessThan(try Data(contentsOf: out).count, before.count)
            XCTAssertEqual(try Data(contentsOf: src), before)
            XCTAssertTrue(out.lastPathComponent.contains("(optimiert)"))
            try checkClean(out, from: src)
            XCTAssertEqual(r.notice, "GPS entfernt: „\(name)“.")
        }
    }

    /// Verlustfreie und animierte Dateien: Hinweis statt Ergebnis, alles in einer Meldung; ohne GPS kein „GPS entfernt“.
    func testSkippedFilesAreNamed() async throws {
        let png = try photo("p.png", .png)
        let gif = tmp.appendingPathComponent("anim.gif")
        let d = CGImageDestinationCreateWithURL(gif as CFURL, UTType.gif.identifier as CFString, 2, nil)!
        let img = CGImageSourceCreateImageAtIndex(CGImageSourceCreateWithURL(png as CFURL, nil)!, 0, nil)!
        CGImageDestinationAddImage(d, img, nil)
        CGImageDestinationAddImage(d, img, nil)
        XCTAssertTrue(CGImageDestinationFinalize(d))
        let txt = tmp.appendingPathComponent("x.txt")
        try Data("x".utf8).write(to: txt)

        let r = await Optimize.job([png, gif, txt], .shrink, cacheDir: cache)
        XCTAssertEqual(r.add, [])
        let n = try XCTUnwrap(r.notice)
        XCTAssertTrue(n.contains("„p.png“: Verlustfreies Format"), n)
        XCTAssertTrue(n.contains("„anim.gif“: Animiert"), n)
        XCTAssertTrue(n.contains("„x.txt“: Dateityp"), n)
        XCTAssertFalse(n.contains("GPS"), n)

        let s = await Optimize.job([gif], .strip, cacheDir: cache)
        XCTAssertEqual(s.add, [])

        let clean = await Optimize.job([png], .strip, cacheDir: cache)
        let again = await Optimize.job(clean.add, .strip, cacheDir: cache)
        XCTAssertEqual(again.add.count, 1)
        XCTAssertNil(again.notice, "ohne GPS vorher keine GPS-Meldung")
    }

    // MARK: Kaputte und gebastelte Dateien

    private func box(_ type: String, _ body: [UInt8]) -> [UInt8] {
        withUnsafeBytes(of: UInt32(body.count + 8).bigEndian, Array.init) + Array(type.utf8) + body
    }

    /// Früher Absturz (leere Boxen, 64-Bit-Überlauf) oder minutenlanges Zählen: muss sofort ein Fehler sein.
    func testCraftedHEIFIsRejectedQuickly() {
        let infe = { (body: [UInt8]) in self.box("iinf", [0, 0, 0, 0, 0, 1] + self.box("infe", body)) }
        let exif = infe([2, 0, 0, 0, 0, 1, 0, 0] + Array("Exif".utf8))
        let max = [0x7F] + [UInt8](repeating: 0xFF, count: 7)
        let overflow: [UInt8] = [0, 0, 0, 0, 0x88, 0x80, 0, 1, 0, 1, 0, 0] + max + [0, 1] + max + [0, 0, 0, 0, 0, 0, 0, 1]
        let cases: [(String, [UInt8])] = [
            ("leeres iinf", box("iinf", []) + box("iloc", [])),
            ("kurzes infe", infe([2, 0, 0, 0, 0, 1]) + box("iloc", [])),
            ("leeres iloc", exif + box("iloc", [])),
            ("4 Milliarden Einträge", exif + box("iloc", [2, 0, 0, 0, 0x44, 0, 0xFF, 0xFF, 0xFF, 0xFF])),
            ("Überlauf", exif + box("iloc", overflow)),
        ]
        for (name, inner) in cases {
            let data = Data(box("ftyp", Array("heic".utf8)) + box("meta", [0, 0, 0, 0] + inner))
            let start = Date()
            XCTAssertThrowsError(try Optimize.stripHEIF(data, 1), name)
            XCTAssertLessThan(Date().timeIntervalSince(start), 1, name)
        }
    }

    /// Unlesbare Bilddaten bei heiler Hülle: keine Datei abliefern.
    func testDamagedPixelsDeliverNothing() async throws {
        for (name, type) in [("d.png", UTType.png), ("d.heic", .heic)] {
            let src = try photo(name, type)
            var d = try Data(contentsOf: src)
            let at = try XCTUnwrap(d.range(of: Data((type == .png ? "IDAT" : "mdat").utf8)))
            d.resetBytes(in: at.upperBound..<(type == .png ? at.upperBound + 400 : d.count))
            try d.write(to: src)
            for mode in [Optimize.Mode.strip, .shrink] {
                let r = await Optimize.job([src], mode, cacheDir: cache)
                XCTAssertEqual(r.add, [], name)
                XCTAssertFalse(r.notice?.contains("GPS") ?? true, r.notice ?? "keine Meldung")
            }
        }
    }

    func testStripJPEGDropsThumbnailInsideJFIF() async throws {
        let src = try photo("j.jpg", .jpeg)
        var d = try Data(contentsOf: src)
        d.insert(contentsOf: [0xFF, 0xE0, 0, 28] + Array("JFIF\0".utf8) + [1, 2, 1, 0, 72, 0, 72, 4, 1] + Array("SECRETTHUMBS".utf8), at: 2)
        try d.write(to: src)
        let r = await Optimize.job([src], .strip, cacheDir: cache)
        let out = try XCTUnwrap(r.add.first, r.notice ?? "")
        XCTAssertEqual(try secrets(out), [])
        XCTAssertNotNil(try Data(contentsOf: out).range(of: Data("JFIF\0".utf8)), "Kopf selbst bleibt")
    }

    func testShrinkKeepsPrintSize() async throws {
        let src = tmp.appendingPathComponent("scan.jpg")
        let img = CGImageSourceCreateImageAtIndex(CGImageSourceCreateWithURL(try photo("q.jpg", .jpeg) as CFURL, nil)!, 0, nil)!
        let d = CGImageDestinationCreateWithURL(src as CFURL, UTType.jpeg.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(d, img, [kCGImagePropertyDPIWidth: 300, kCGImagePropertyDPIHeight: 300,
                                            kCGImageDestinationLossyCompressionQuality: 1] as CFDictionary)
        XCTAssertTrue(CGImageDestinationFinalize(d))
        let r = await Optimize.job([src], .shrink, cacheDir: cache)
        XCTAssertEqual(props(try XCTUnwrap(r.add.first, r.notice ?? ""))[kCGImagePropertyDPIWidth] as? Int, 300)
    }

    /// Das HDR-Zusatzbild hängt als zweites Bild am JPEG und fällt weg: sagen, nicht verschweigen.
    func testHDRLossIsReported() async throws {
        guard #available(macOS 15, *) else { throw XCTSkip("ISO-Gain-Map erst ab macOS 15") }
        let src = tmp.appendingPathComponent("hdr.jpg")
        let sdr = CIImage(cgImage: CGImageSourceCreateImageAtIndex(CGImageSourceCreateWithURL(try photo("h.png", .png) as CFURL, nil)!, 0, nil)!)
        let hdr = sdr.applyingFilter("CIExposureAdjust", parameters: ["inputEV": 2])
        try CIContext().writeJPEGRepresentation(of: sdr, to: src, colorSpace: CGColorSpace(name: CGColorSpace.displayP3)!, options: [.hdrImage: hdr])
        let r = await Optimize.job([src], .strip, cacheDir: cache)
        XCTAssertEqual(r.add.count, 1, r.notice ?? "")
        XCTAssertEqual(r.notice, "HDR-Wirkung entfällt: „hdr.jpg“.")
    }

    func testCandidates() {
        let u = ["a.jpg", "b.pdf", "c.mov", "d.txt"].map { URL(fileURLWithPath: "/tmp/\($0)") }
        XCTAssertEqual(Optimize.candidates(u, .shrink), Array(u[0...1]))
        XCTAssertEqual(Optimize.candidates(u, .strip), Array(u[0...2]))
    }

    @MainActor func testMenuAndButton() {
        let u = { (n: String) in URL(fileURLWithPath: "/tmp/\(n)") }
        let titles = { (urls: [URL]) in Optimize.menuItem(for: urls, shelf: Shelf())?.submenu?.items.map(\.title) }
        XCTAssertEqual(titles([u("a.jpg")]), ["Verkleinern", "Nur Metadaten entfernen"])
        XCTAssertEqual(titles([u("a.mov"), u("b.mov")]), ["Nur Metadaten entfernen"])
        XCTAssertNil(titles([u("a.txt")]))
        XCTAssertEqual(EditMenu.menuItem(for: [u("a.mov"), u("b.mov")], shelf: Shelf())?.submenu?.items.map(\.title), ["Optimieren"])
        XCTAssertTrue(ShelfAction.optimize.canPerform([u("a.jpg")]))
        XCTAssertFalse(ShelfAction.optimize.canPerform([u("a.txt")]))
        XCTAssertTrue(ShelfAction.optimize.usesSelection)
    }

    // MARK: PDF

    private func pdf(_ name: String) throws -> URL {
        let url = tmp.appendingPathComponent(name)
        var box = CGRect(x: 0, y: 0, width: 200, height: 200)
        let info = [kCGPDFContextAuthor: "SECRETAUTHOR", kCGPDFContextTitle: "SECRETTITLE",
                    kCGPDFContextCreator: "SECRETCREATOR", kCGPDFContextSubject: "SECRETSUBJECT",
                    kCGPDFContextKeywords: "SECRETKEYWORD"] as CFDictionary
        let ctx = try XCTUnwrap(CGContext(url as CFURL, mediaBox: &box, info))
        let xmp = """
        <?xpacket begin="" id="W5M0MpCehiHzreSzNTczkc9d"?><x:xmpmeta xmlns:x="adobe:ns:meta/">\
        <rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#"><rdf:Description rdf:about="" \
        xmlns:dc="http://purl.org/dc/elements/1.1/"><dc:creator>SECRETXMP</dc:creator></rdf:Description>\
        </rdf:RDF></x:xmpmeta><?xpacket end="w"?>
        """
        ctx.addDocumentMetadata(Data(xmp.utf8) as CFData)
        ctx.beginPDFPage(nil)
        ctx.fill(CGRect(x: 20, y: 20, width: 50, height: 50))
        ctx.endPDFPage()
        ctx.closePDF()
        let doc = try XCTUnwrap(PDFDocument(url: url))
        let note = PDFAnnotation(bounds: CGRect(x: 80, y: 80, width: 40, height: 40), forType: .text, withProperties: nil)
        note.userName = "SECRETNOTEAUTHOR"
        note.contents = "Notiz"
        doc.page(at: 0)!.addAnnotation(note)
        let annotated = tmp.appendingPathComponent("annotated-" + name)
        XCTAssertTrue(doc.write(to: annotated))
        try fm.removeItem(at: url)
        try fm.moveItem(at: annotated, to: url)
        return url
    }

    func testStripPDF() async throws {
        let src = try pdf("d.pdf")
        let before = try Data(contentsOf: src)
        XCTAssertFalse(try secrets(src).isEmpty)
        let r = await Optimize.job([src], .strip, cacheDir: cache)
        let out = try XCTUnwrap(r.add.first, r.notice ?? "kein Ergebnis")
        XCTAssertEqual(try Data(contentsOf: src), before)
        XCTAssertEqual(try secrets(out), [])
        let raw = String(data: try Data(contentsOf: out), encoding: .isoLatin1)!
        XCTAssertFalse(raw.contains("/Metadata"), "kein XMP-Verweis")
        let doc = try XCTUnwrap(PDFDocument(url: out))
        XCTAssertEqual(doc.pageCount, 1)
        for key in [PDFDocumentAttribute.authorAttribute, .titleAttribute, .subjectAttribute, .keywordsAttribute, .creatorAttribute] {
            XCTAssertNil(doc.documentAttributes?[key], key.rawValue)
        }
        XCTAssertNil(r.notice)
    }

    func testShrinkPDF() async throws {
        let small = tmp.appendingPathComponent("schon klein.pdf")
        let doc = PDFDocument()
        doc.insert(PDFPage(), at: 0)
        XCTAssertTrue(doc.write(to: small, withOptions: [.optimizeImagesForScreenOption: true]))
        let r = await Optimize.job([small], .shrink, cacheDir: cache)
        XCTAssertEqual(r.add, [])
        XCTAssertTrue(r.notice?.contains("Nicht kleiner") == true, r.notice ?? "")
        XCTAssertTrue(r.notice?.contains("„Nur Metadaten entfernen“") == true, r.notice ?? "")
    }

    /// Verkleinern entfernt auch Autor, Titel und XMP; „Komprimieren“ behält Autor und Titel wie bisher.
    func testShrinkPDFDropsMetadataAndCompressKeepsIt() async throws {
        let src = tmp.appendingPathComponent("gross.pdf")
        let doc = try XCTUnwrap(PDFDocument(url: try pdf("klein.pdf")))
        let rep = try XCTUnwrap(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 600, pixelsHigh: 600, bitsPerSample: 8, samplesPerPixel: 3,
                                                 hasAlpha: false, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 1800, bitsPerPixel: 24))
        var seed: UInt32 = 1  // festes Rauschen: bei jedem Lauf dasselbe, kaum komprimierbar
        for i in 0..<(600 * 1800) {
            seed = seed &* 1_664_525 &+ 1_013_904_223
            rep.bitmapData![i] = UInt8(seed >> 24)
        }
        let image = NSImage(size: NSSize(width: 600, height: 600))
        image.addRepresentation(rep)
        doc.insert(try XCTUnwrap(PDFPage(image: image)), at: 1)
        XCTAssertTrue(doc.write(to: src))
        XCTAssertTrue(try secrets(src).contains("SECRETAUTHOR"))

        let r = await Optimize.job([src], .shrink, cacheDir: cache)
        let out = try XCTUnwrap(r.add.first, r.notice ?? "")
        XCTAssertTrue(out.lastPathComponent.contains("(optimiert)"))
        XCTAssertLessThan(try Data(contentsOf: out).count, try Data(contentsOf: src).count)
        XCTAssertEqual(try secrets(out), [])
        XCTAssertFalse(String(data: try Data(contentsOf: out), encoding: .isoLatin1)!.contains("/Metadata"))
        XCTAssertEqual(PDFDocument(url: out)?.pageCount, 2)

        let c = try PDFTools.compress(src, level: .medium, mode: .cache, cacheDir: cache)
        XCTAssertEqual(PDFDocument(url: c.url)?.documentAttributes?[PDFDocumentAttribute.authorAttribute] as? String, "SECRETAUTHOR")
    }

    /// Von Quartz eingebettete JPEGs behalten ihr Exif: auch das muss weg, das Bild bleibt.
    func testStripPDFBlanksMetadataInsideEmbeddedJPEG() async throws {
        let jpg = try photo("e.jpg", .jpeg)
        let url = tmp.appendingPathComponent("scan.pdf")
        var box = CGRect(x: 0, y: 0, width: 96, height: 48)
        let ctx = try XCTUnwrap(CGContext(url as CFURL, mediaBox: &box, nil))
        ctx.beginPDFPage(nil)
        let provider = try XCTUnwrap(CGDataProvider(url: jpg as CFURL))
        ctx.draw(try XCTUnwrap(CGImage(jpegDataProviderSource: provider, decode: nil, shouldInterpolate: false,
                                       intent: .defaultIntent)), in: box)
        ctx.endPDFPage()
        ctx.closePDF()
        XCTAssertTrue(try secrets(url).contains("SECRETSERIAL"), "Exif nicht durchgereicht")
        let r = await Optimize.job([url], .strip, cacheDir: cache)
        let out = try XCTUnwrap(r.add.first, r.notice ?? "")
        XCTAssertEqual(try secrets(out), [])
        let render = { (u: URL) in
            PDFDocument(url: u)!.page(at: 0)!.thumbnail(of: CGSize(width: 96, height: 96), for: .mediaBox).tiffRepresentation
        }
        XCTAssertEqual(render(out), render(url), "Bild unverändert")
    }

    // MARK: Video

    /// 1 s, 64×64 mit Ton, mit Ort und Autor in den Datei-Metadaten.
    private func clip(_ name: String, _ type: AVFileType, subtitles: Bool = false) async throws -> URL {
        let url = tmp.appendingPathComponent(name)
        let w = try AVAssetWriter(outputURL: url, fileType: type)
        func item(_ id: AVMetadataIdentifier, _ value: String) -> AVMetadataItem {
            let i = AVMutableMetadataItem()
            i.identifier = id
            i.value = value as NSString
            return i
        }
        w.metadata = type == .mov
            ? [item(.quickTimeMetadataLocationISO6709, "+52.5200+013.4050/SECRETPLACE"),
               item(.quickTimeUserDataLocationISO6709, "+52.5200+013.4050/SECRETUSERDATA"),
               item(.quickTimeMetadataAuthor, "SECRETAUTHOR")]
            : [item(.quickTimeMetadataLocationISO6709, "+52.5200+013.4050/SECRETPLACE"), item(.iTunesMetadataArtist, "SECRETAUTHOR")]
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: 64, AVVideoHeightKey: 64])
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: 64, kCVPixelBufferHeightKey as String: 64])
        input.transform = CGAffineTransform(rotationAngle: .pi / 2)
        w.add(input)
        // Zeitgesteuerte Ortsspur (wie Drohnen/Actioncams): nur im QuickTime-Container.
        var timed: AVAssetWriterInputMetadataAdaptor?
        if type == .mov {
            let spec = [kCMMetadataFormatDescriptionMetadataSpecificationKey_Identifier as String:
                            AVMetadataIdentifier.quickTimeMetadataLocationISO6709.rawValue,
                        kCMMetadataFormatDescriptionMetadataSpecificationKey_DataType as String:
                            kCMMetadataDataType_QuickTimeMetadataLocation_ISO6709 as String]
            var format: CMFormatDescription?
            CMMetadataFormatDescriptionCreateWithMetadataSpecifications(
                allocator: nil, metadataType: kCMMetadataFormatType_Boxed,
                metadataSpecifications: [spec] as CFArray, formatDescriptionOut: &format)
            let m = AVAssetWriterInput(mediaType: .metadata, outputSettings: nil, sourceFormatHint: format)
            timed = AVAssetWriterInputMetadataAdaptor(assetWriterInput: m)
            w.add(m)
        }
        let sound = AVAssetWriterInput(mediaType: .audio, outputSettings: [
            AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 44100, AVNumberOfChannelsKey: 1])
        w.add(sound)
        let text = subtitles ? AVAssetWriterInput(mediaType: .subtitle, outputSettings: nil, sourceFormatHint: try tx3g()) : nil
        if let text { w.add(text) }
        XCTAssertTrue(w.startWriting())
        w.startSession(atSourceTime: .zero)
        // Ton zuerst und abgeschlossen, sonst wartet der Writer beim Bild auf ihn (siehe `VideoConverterTests`).
        while !sound.isReadyForMoreMediaData { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertTrue(sound.append(try silence()))
        sound.markAsFinished()
        if let text {
            while !text.isReadyForMoreMediaData { try await Task.sleep(for: .milliseconds(5)) }
            XCTAssertTrue(text.append(try subtitle("Hallo")))
            text.markAsFinished()
        }
        for i in 0..<5 {
            while !input.isReadyForMoreMediaData { try await Task.sleep(for: .milliseconds(5)) }
            var pb: CVPixelBuffer?
            CVPixelBufferPoolCreatePixelBuffer(nil, adaptor.pixelBufferPool!, &pb)
            XCTAssertTrue(adaptor.append(pb!, withPresentationTime: CMTime(value: Int64(i), timescale: 5)))
        }
        input.markAsFinished()
        if let timed {
            let i = AVMutableMetadataItem()
            i.identifier = .quickTimeMetadataLocationISO6709
            i.dataType = kCMMetadataDataType_QuickTimeMetadataLocation_ISO6709 as String
            i.value = "+52.5200+013.4050/SECRETTIMED" as NSString
            XCTAssertTrue(timed.append(AVTimedMetadataGroup(items: [i], timeRange: CMTimeRange(
                start: .zero, duration: CMTime(value: 1, timescale: 1)))))
            timed.assetWriterInput.markAsFinished()
        }
        w.endSession(atSourceTime: CMTime(value: 1, timescale: 1))
        await w.finishWriting()
        XCTAssertEqual(w.status, .completed, "\(String(describing: w.error))")
        return url
    }

    /// Sample-Beschreibung einer 3GPP-Untertitelspur (weiße Schrift, eine Schriftart).
    private func tx3g() throws -> CMFormatDescription {
        var d: [UInt8] = [0, 0, 0, 64] + Array("tx3g".utf8) + [0, 0, 0, 0, 0, 0, 0, 1]
        d += [0, 0, 0, 0, 1, 0xFF, 0, 0, 0, 0]  // Anzeige, Ausrichtung, Hintergrund
        d += [0, 0, 0, 0, 0, 0, 0, 0]  // Textfeld
        d += [0, 0, 0, 0, 0, 1, 0, 12, 0xFF, 0xFF, 0xFF, 0xFF]  // Stil
        d += [0, 0, 0, 18] + Array("ftab".utf8) + [0, 1, 0, 1, 5] + Array("Serif".utf8)
        var format: CMFormatDescription?
        let status = d.withUnsafeBufferPointer {
            CMTextFormatDescriptionCreateFromBigEndianTextDescriptionData(
                allocator: nil, bigEndianTextDescriptionData: $0.baseAddress!, size: d.count, flavor: nil,
                mediaType: kCMMediaType_Subtitle, formatDescriptionOut: &format)
        }
        XCTAssertEqual(status, noErr)
        return try XCTUnwrap(format)
    }

    /// Ein Untertitel über 1 s: Länge (2 Byte), dann der Text.
    private func subtitle(_ string: String) throws -> CMSampleBuffer {
        let bytes = [0, UInt8(string.utf8.count)] + Array(string.utf8)
        var block: CMBlockBuffer?
        CMBlockBufferCreateWithMemoryBlock(allocator: nil, memoryBlock: nil, blockLength: bytes.count, blockAllocator: nil,
            customBlockSource: nil, offsetToData: 0, dataLength: bytes.count, flags: kCMBlockBufferAssureMemoryNowFlag,
            blockBufferOut: &block)
        CMBlockBufferReplaceDataBytes(with: bytes, blockBuffer: block!, offsetIntoDestination: 0, dataLength: bytes.count)
        var timing = CMSampleTimingInfo(duration: CMTime(value: 1, timescale: 1), presentationTimeStamp: .zero,
                                        decodeTimeStamp: .invalid)
        var size = bytes.count
        var sample: CMSampleBuffer?
        CMSampleBufferCreateReady(allocator: nil, dataBuffer: block!, formatDescription: try tx3g(), sampleCount: 1,
            sampleTimingEntryCount: 1, sampleTimingArray: &timing, sampleSizeEntryCount: 1, sampleSizeArray: &size,
            sampleBufferOut: &sample)
        return try XCTUnwrap(sample)
    }

    func testStripVideoReportsDroppedSubtitles() async throws {
        let with = try await clip("u.mov", .mov, subtitles: true)
        let types = try await AVURLAsset(url: with).load(.tracks).map(\.mediaType)
        XCTAssertTrue(types.contains(.subtitle), "Testvideo ohne Untertitel")
        let r = await Optimize.job([with], .strip, cacheDir: cache)
        XCTAssertEqual(r.add.count, 1, r.notice ?? "")
        XCTAssertEqual(r.notice, "GPS entfernt: „u.mov“.\nUntertitel entfallen: „u.mov“.")

        let without = await Optimize.job([try await clip("o.mov", .mov)], .strip, cacheDir: cache)
        XCTAssertEqual(without.notice, "GPS entfernt: „o.mov“.")
    }

    /// 1 s Stille als LPCM-Puffer.
    private func silence() throws -> CMSampleBuffer {
        var asbd = AudioStreamBasicDescription(mSampleRate: 44100, mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: kAudioFormatFlagIsSignedInteger | kAudioFormatFlagIsPacked, mBytesPerPacket: 2,
            mFramesPerPacket: 1, mBytesPerFrame: 2, mChannelsPerFrame: 1, mBitsPerChannel: 16, mReserved: 0)
        var format: CMAudioFormatDescription?
        CMAudioFormatDescriptionCreate(allocator: nil, asbd: &asbd, layoutSize: 0, layout: nil, magicCookieSize: 0,
                                       magicCookie: nil, extensions: nil, formatDescriptionOut: &format)
        var block: CMBlockBuffer?
        CMBlockBufferCreateWithMemoryBlock(allocator: nil, memoryBlock: nil, blockLength: 88200, blockAllocator: nil,
            customBlockSource: nil, offsetToData: 0, dataLength: 88200, flags: kCMBlockBufferAssureMemoryNowFlag,
            blockBufferOut: &block)
        CMBlockBufferFillDataBytes(with: 0, blockBuffer: block!, offsetIntoDestination: 0, dataLength: 88200)
        var sample: CMSampleBuffer?
        CMAudioSampleBufferCreateReadyWithPacketDescriptions(allocator: nil, dataBuffer: block!,
            formatDescription: format!, sampleCount: 44100, presentationTimeStamp: .zero, packetDescriptions: nil,
            sampleBufferOut: &sample)
        return try XCTUnwrap(sample)
    }

    func testStripVideoDropsLocationAndKeepsDuration() async throws {
        for (name, type) in [("v.mov", AVFileType.mov), ("v.mp4", .mp4), ("v.m4v", .m4v)] {
            let src = try await clip(name, type)
            let had = try await Optimize.hasLocation(src)
            XCTAssertTrue(had, "Testvideo ohne Ort: \(name)")
            let boxes = ["loci", "\u{a9}xyz", "com.apple.quicktime.location", "+52.5200"]
            let found = { (u: URL) in
                let raw = String(data: try Data(contentsOf: u), encoding: .isoLatin1)!
                return boxes.filter(raw.contains)
            }
            XCTAssertFalse(try found(src).isEmpty, name)
            if type == .mov { XCTAssertTrue(try secrets(src).contains("SECRETTIMED"), name) }
            let r = await Optimize.job([src], .strip, cacheDir: cache)
            let out = try XCTUnwrap(r.add.first, r.notice ?? "kein Ergebnis")
            let has = try await Optimize.hasLocation(out)
            XCTAssertFalse(has, name)
            XCTAssertEqual(try secrets(out), [], name)
            XCTAssertEqual(try found(out), [], name)
            let tracks = try await AVURLAsset(url: out).load(.tracks)
            XCTAssertEqual(Set(tracks.map(\.mediaType)), [.video, .audio], name)
            XCTAssertEqual(tracks.count, 2, name)
            let video = try XCTUnwrap(tracks.first { $0.mediaType == .video })
            let transform = try await video.load(.preferredTransform)
            XCTAssertEqual(transform.b, 1, accuracy: 0.001, "Drehung bleibt: \(name)")
            let a = try await AVURLAsset(url: src).load(.duration).seconds
            let b = try await AVURLAsset(url: out).load(.duration).seconds
            XCTAssertEqual(a, b, accuracy: 0.05)
            XCTAssertEqual(r.notice, "GPS entfernt: „\(name)“.")
        }
    }
}
