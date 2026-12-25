import AVFoundation
import ImageIO
import PDFKit
import UniformTypeIdentifiers

/// „Optimieren“: verkleinern oder verlustfrei Metadaten entfernen. Immer eine neue Datei, das Original bleibt.
/// Jedes Bild-/Video-Ergebnis wird vor dem Ablegen zurückgelesen; bleiben Angaben übrig, gibt es keine Datei.
enum Optimize {
    enum Mode: Sendable { case shrink, strip }

    enum Failure: LocalizedError {
        case unsupported, lossless, multiImage, notSmaller, notClean, unreadable
        var errorDescription: String? {
            switch self {
            case .unsupported: "Dateityp wird nicht unterstützt."
            case .lossless: "Verlustfreies Format, lässt sich so nicht verkleinern."
            case .multiImage: "Animiert oder mehrere Bilder, übersprungen."
            case .notSmaller: "Nicht kleiner geworden, daher nichts hinzugefügt."
            case .notClean: "Metadaten ließen sich nicht vollständig entfernen, daher nichts hinzugefügt."
            case .unreadable: "Die Datei kann nicht gelesen werden."
            }
        }
    }

    static let videoExtensions: Set<String> = ["mov", "mp4", "m4v"]

    /// Dateien, für die der Modus überhaupt in Frage kommt (nach Endung, wie `EditMenu.plan`).
    static func candidates(_ urls: [URL], _ mode: Mode) -> [URL] {
        urls.filter { url in
            if mode == .strip, videoExtensions.contains(url.pathExtension.lowercased()) { return true }
            let t = UTType(filenameExtension: url.pathExtension)
            return t?.conforms(to: .pdf) == true || t?.conforms(to: .image) == true
        }
    }

    // MARK: Menü und Auftrag

    @MainActor static func menuItem(for urls: [URL], shelf: Shelf) -> NSMenuItem? {
        let sub = NSMenu()
        for (title, mode) in [("Verkleinern", Mode.shrink), ("Nur Metadaten entfernen", .strip)]
        where !candidates(urls, mode).isEmpty {
            sub.addItem(ActionMenuItem(title) {
                ConvertJobs.shared.run(urls, shelf: shelf, failure: "Optimieren fehlgeschlagen") { await job(urls, mode) }
            })
        }
        guard sub.numberOfItems > 0 else { return nil }
        let item = NSMenuItem(title: "Optimieren", action: nil, keyEquivalent: "")
        item.submenu = sub
        return item
    }

    /// Nacheinander; alles, was nicht klappt, steht gesammelt in einer Meldung.
    static func job(_ urls: [URL], _ mode: Mode, cacheDir: URL = Shelf.cacheDir) async -> EditMenu.Outcome {
        var out = EditMenu.Outcome()
        var problems: [String] = [], gpsRemoved: [String] = [], notices: [String] = []
        for url in urls {
            let name = "„\(url.lastPathComponent)“"
            let started = url.startAccessingSecurityScopedResource()
            defer { if started { url.stopAccessingSecurityScopedResource() } }
            let tmp = FileManager.default.temporaryDirectory
                .appendingPathComponent(UUID().uuidString + "." + url.pathExtension)
            defer { try? FileManager.default.removeItem(at: tmp) }  // nach `placeReporting` schon verschoben
            do {
                let removedGPS = try await write(url, to: tmp, mode)
                let p = try FileOutput.placeReporting(tmp, for: url, suffix: mode == .shrink ? "optimiert" : "ohne Metadaten",
                                                      ext: url.pathExtension, mode: .besideOriginal, cacheDir: cacheDir)
                out.add.append(p.url)
                if removedGPS { gpsRemoved.append(name) }
                if let n = p.notice {
                    if !notices.contains(n) { notices.append(n) }
                    out.folderFor = out.folderFor ?? url
                }
            } catch {
                problems.append("\(name): \(error.localizedDescription)")
            }
        }
        if !gpsRemoved.isEmpty { problems.append("GPS entfernt: \(gpsRemoved.joined(separator: ", ")).") }
        let lines = problems + notices
        out.notice = lines.isEmpty ? nil : lines.joined(separator: "\n")
        return out
    }

    /// Schreibt das Ergebnis nach `tmp`. true: vorher war GPS drin und ist im Ergebnis nachweislich weg.
    private static func write(_ url: URL, to tmp: URL, _ mode: Mode) async throws -> Bool {
        guard !candidates([url], mode).isEmpty else { throw Failure.unsupported }
        if videoExtensions.contains(url.pathExtension.lowercased()) { return try await stripVideo(url, to: tmp) }
        if UTType(filenameExtension: url.pathExtension)?.conforms(to: .pdf) == true {
            if mode == .strip { try stripPDF(url, to: tmp) } else {
                // `compress` legt selbst ab; dessen Ergebnis hier nur weiterreichen.
                let cache = tmp.deletingPathExtension()
                defer { try? FileManager.default.removeItem(at: cache) }
                let r = try PDFTools.compress(url, level: .medium, mode: .cache, cacheDir: cache)
                guard r.placement != nil else { throw Failure.notSmaller }
                try FileManager.default.moveItem(at: r.url, to: tmp)
            }
            return false
        }
        return try writeImage(url, to: tmp, mode)
    }

    // MARK: Bilder

    private static func writeImage(_ url: URL, to tmp: URL, _ mode: Mode) throws -> Bool {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil), let id = CGImageSourceGetType(src),
              let type = UTType(id as String),
              let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any]
        else { throw Failure.unreadable }
        let orientation = props[kCGImagePropertyOrientation] as? UInt32 ?? 1
        let single = CGImageSourceGetCount(src) == 1
        let heif = type == .heic || type == .heif

        /// Erstes Bild ohne jede Metadaten neu schreiben; Pixel, Farbraum und Ausrichtung bleiben.
        func reencode(_ options: [CFString: Any]) throws {
            guard single else { throw Failure.multiImage }
            guard let img = CGImageSourceCreateImageAtIndex(src, 0, nil),
                  let dest = CGImageDestinationCreateWithURL(tmp as CFURL, id, 1, nil)
            else { throw Failure.unreadable }
            var o = options
            o[kCGImagePropertyOrientation] = orientation
            CGImageDestinationAddImage(dest, img, o as CFDictionary)
            guard CGImageDestinationFinalize(dest) else { throw ConvertError.writeFailed }
        }

        switch mode {
        case .shrink:
            if type == .png || type == .tiff || type == .bmp {
                guard single else { throw Failure.multiImage }
                throw Failure.lossless
            }
            guard type == .jpeg || heif else { throw single ? Failure.unsupported : Failure.multiImage }
            try reencode([kCGImageDestinationLossyCompressionQuality: 0.8])
            guard fileSize(tmp) < fileSize(url) else { throw Failure.notSmaller }
        case .strip:
            // ImageIOs verlustfreies Kopieren lässt bei HEIC, PNG und TIFF Angaben stehen (getestet),
            // darum je Format selbst. TIFF ist verlustfrei: neu schreiben ändert keine Pixel.
            if type == .jpeg {
                guard single else { throw Failure.multiImage }  // Anhänge hinter dem ersten Bild fallen weg
                try stripJPEG(Data(contentsOf: url), orientation).write(to: tmp)
            } else if type == .png {
                try stripPNG(Data(contentsOf: url), orientation).write(to: tmp)
            } else if heif {
                try stripHEIF(Data(contentsOf: url), orientation).write(to: tmp)
            } else if type == .tiff {
                try reencode([kCGImagePropertyTIFFDictionary: [kCGImagePropertyTIFFCompression: 5]])  // LZW
            } else {
                throw Failure.unsupported
            }
        }
        guard isClean(tmp) else { throw Failure.notClean }
        return props[kCGImagePropertyGPSDictionary] != nil
    }

    /// Liest das Ergebnis zurück: kein GPS, IPTC, Hersteller-Block, keine Personen-/Kameraangaben, kein XMP dazu.
    static func isClean(_ url: URL) -> Bool {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil), CGImageSourceGetCount(src) > 0 else { return false }
        let exifOK: Set<String> = [kCGImagePropertyExifPixelXDimension as String, kCGImagePropertyExifPixelYDimension as String,
                                   kCGImagePropertyExifColorSpace as String]
        let tiffBad = ["Artist", "Copyright", "DateTime", "HostComputer", "ImageDescription", "Make", "Model", "Software"]
        let pngBad = ["Author", "Comment", "Copyright", "Creation Time", "Description", "Software", "Title"]
        for i in 0..<CGImageSourceGetCount(src) {
            let p = CGImageSourceCopyPropertiesAtIndex(src, i, nil) as? [String: Any] ?? [:]
            func keys(_ k: CFString) -> [String] { Array((p[k as String] as? [String: Any] ?? [:]).keys) }
            if p[kCGImagePropertyGPSDictionary as String] != nil || p[kCGImagePropertyIPTCDictionary as String] != nil
                || p.keys.contains(where: { $0.hasPrefix("{Maker") })
                || !Set(keys(kCGImagePropertyExifDictionary)).isSubset(of: exifOK)
                || keys(kCGImagePropertyTIFFDictionary).contains(where: tiffBad.contains)
                || keys(kCGImagePropertyPNGDictionary).contains(where: pngBad.contains) { return false }
            let tags = CGImageSourceCopyMetadataAtIndex(src, i, nil).flatMap { CGImageMetadataCopyTags($0) as? [CGImageMetadataTag] } ?? []
            for t in tags {
                let prefix = CGImageMetadataTagCopyPrefix(t) as String? ?? ""
                let name = CGImageMetadataTagCopyName(t) as String? ?? ""
                if ["dc", "photoshop", "Iptc4xmpCore", "Iptc4xmpExt", "xmpRights", "aux", "exifEX"].contains(prefix)
                    || name.hasPrefix("GPS") || ["CreatorTool", "Artist", "Make", "Model"].contains(name) { return false }
            }
        }
        return true
    }

    /// Exif-Block, der nur die Ausrichtung enthält (TIFF, big-endian).
    private static func orientationTIFF(_ o: UInt32) -> [UInt8] {
        [0x4D, 0x4D, 0, 42, 0, 0, 0, 8, 0, 1, 0x01, 0x12, 0, 3, 0, 0, 0, 1, 0, UInt8(o & 0xFF), 0, 0, 0, 0, 0, 0]
    }

    /// Nur die zum Anzeigen nötigen Segmente behalten (JFIF, ICC-Profil, Adobe, Bilddaten); alles andere samt
    /// Anhängen hinter dem Bildende (Zweitbilder, Motion-Photo-Video) fällt weg. Pixel bleiben Byte für Byte.
    static func stripJPEG(_ data: Data, _ orientation: UInt32) throws -> Data {
        let b = [UInt8](data)
        guard b.count > 4, b[0] == 0xFF, b[1] == 0xD8 else { throw Failure.unreadable }
        var out: [UInt8] = [0xFF, 0xD8]
        if orientation != 1 {
            let body = Array("Exif\0\0".utf8) + orientationTIFF(orientation)
            out += [0xFF, 0xE1, 0, UInt8(body.count + 2)] + body
        }
        var i = 2
        while i + 1 < b.count {
            guard b[i] == 0xFF else { throw Failure.unreadable }
            let m = b[i + 1]
            if m == 0xFF { i += 1; continue }  // Füllbyte
            if m == 0xD9 { return Data(out + [0xFF, 0xD9]) }
            guard i + 3 < b.count else { break }
            let end = i + 2 + Int(b[i + 2]) << 8 + Int(b[i + 3])
            guard end <= b.count, end >= i + 4 else { throw Failure.unreadable }
            func starts(_ s: String) -> Bool { b[(i + 4)..<end].starts(with: s.utf8) }
            let keep = switch m {
            case 0xE0: starts("JFIF\0")  // „JFXX“ trägt ein Vorschaubild
            case 0xE2: starts("ICC_PROFILE\0")
            case 0xEE: starts("Adobe")
            case 0xE1...0xEF, 0xFE: false
            default: true
            }
            if keep { out += b[i..<end] }
            i = end
            if m == 0xDA {  // Bilddaten bis zum nächsten echten Marker
                var j = i
                while j + 1 < b.count, !(b[j] == 0xFF && b[j + 1] != 0 && !(0xD0...0xD7).contains(b[j + 1])) { j += 1 }
                out += b[i..<j]
                i = j
            }
        }
        throw Failure.unreadable
    }

    /// Nur Bild-, Farb- und Animations-Blöcke behalten (Text, Exif, Zeitstempel und Anhänge fallen weg).
    static func stripPNG(_ data: Data, _ orientation: UInt32) throws -> Data {
        let b = [UInt8](data)
        let keep: Set<String> = ["IHDR", "PLTE", "IDAT", "IEND", "tRNS", "cHRM", "gAMA", "iCCP", "sRGB", "sBIT", "cICP",
                                 "bKGD", "pHYs", "acTL", "fcTL", "fdAT"]
        guard b.count > 8, b.starts(with: [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]) else { throw Failure.unreadable }
        var out = Array(b[0..<8])
        var i = 8
        while i + 12 <= b.count {
            let end = i + 12 + be(b, i, 4)
            guard end <= b.count else { break }
            let type = String(decoding: b[(i + 4)..<(i + 8)], as: UTF8.self)
            if keep.contains(type) { out += b[i..<end] }
            if type == "IHDR", orientation != 1 {
                let chunk = Array("eXIf".utf8) + orientationTIFF(orientation)
                out += bytes(chunk.count - 4) + chunk + bytes(Int(crc32(chunk)))
            }
            if type == "IEND" { return Data(out) }
            i = end
        }
        throw Failure.unreadable
    }

    private static func bytes(_ v: Int) -> [UInt8] { [24, 16, 8, 0].map { UInt8((v >> $0) & 0xFF) } }

    private static func crc32(_ b: [UInt8]) -> UInt32 {
        ~b.reduce(~UInt32(0)) { c, byte in
            (0..<8).reduce(c ^ UInt32(byte)) { c, _ in c & 1 == 1 ? (c >> 1) ^ 0xEDB88320 : c >> 1 }
        }
    }

    /// Big-endian-Zahl aus `n` Bytes; außerhalb der Datei: 0 (die Aufrufer prüfen ihre Grenzen).
    private static func be(_ b: [UInt8], _ at: Int, _ n: Int) -> Int {
        guard at >= 0, n <= 8, at + n <= b.count else { return 0 }
        return b[at..<(at + n)].reduce(0) { $0 << 8 | Int($1) }
    }

    private static func boxes(_ b: [UInt8], _ range: Range<Int>) throws -> [(type: String, start: Int, body: Range<Int>)] {
        var out: [(String, Int, Range<Int>)] = []
        var i = range.lowerBound
        while i + 8 <= range.upperBound {
            var size = be(b, i, 4), head = 8
            if size == 1 { size = be(b, i + 8, 8); head = 16 }
            if size == 0 { size = range.upperBound - i }
            guard size >= head, size <= range.upperBound - i else { throw Failure.unreadable }
            out.append((String(decoding: b[(i + 4)..<(i + 8)], as: UTF8.self), i, (i + head)..<(i + size)))
            i += size
        }
        return out
    }

    /// HEIC: Exif- und XMP-Einträge an Ort und Stelle überschreiben (Längen und Verweise bleiben gültig, die
    /// Bilddaten unberührt). Die Ausrichtung steht ohnehin im Container (`irot`), zusätzlich im leeren Exif.
    static func stripHEIF(_ data: Data, _ orientation: UInt32) throws -> Data {
        var b = [UInt8](data)
        let top = try boxes(b, 0..<b.count)
        // Bildfolgen (`moov`) tragen eigene Metadaten: nicht anfassen.
        guard !top.contains(where: { $0.type == "moov" }),
              let meta = top.first(where: { $0.type == "meta" }), meta.body.count > 4 else { throw Failure.unsupported }
        let inner = try boxes(b, (meta.body.lowerBound + 4)..<meta.body.upperBound)
        guard let iinf = inner.first(where: { $0.type == "iinf" }), let iloc = inner.first(where: { $0.type == "iloc" })
        else { throw Failure.unsupported }

        var secret: [Int: String] = [:]  // Eintrag-ID → Typ
        let entries = iinf.body.lowerBound + (be(b, iinf.body.lowerBound, 1) == 0 ? 6 : 8)
        for e in try boxes(b, entries..<iinf.body.upperBound) where e.type == "infe" {
            let v = be(b, e.body.lowerBound, 1), idSize = v == 3 ? 4 : 2
            guard v >= 2 else { throw Failure.unsupported }
            let at = e.body.lowerBound + 4 + idSize + 2
            let type = String(decoding: b[at..<min(at + 4, e.body.upperBound)], as: UTF8.self)
            if ["Exif", "mime", "uri "].contains(type) { secret[be(b, e.body.lowerBound + 4, idSize)] = type }
        }

        var p = iloc.body.lowerBound
        func read(_ n: Int) -> Int { defer { p += n }; return be(b, p, n) }
        let version = read(1)
        p += 3
        let sizes = read(2)
        let offsetSize = sizes >> 12, lengthSize = sizes >> 8 & 0xF, baseSize = sizes >> 4 & 0xF
        let indexSize = version > 0 ? sizes & 0xF : 0
        let idat = inner.first { $0.type == "idat" }?.body.lowerBound
        var blanked = Set<Int>()
        for _ in 0..<read(version < 2 ? 2 : 4) {
            let id = read(version < 2 ? 2 : 4)
            let method = version > 0 ? read(2) & 0xF : 0
            p += 2
            let base = read(baseSize)
            for n in 0..<read(2) {
                p += indexSize
                let offset = read(offsetSize), length = read(lengthSize)
                guard let type = secret[id] else { continue }
                guard method == 0 || (method == 1 && idat != nil) else { throw Failure.unsupported }
                let start = (method == 1 ? idat! : 0) + base + offset
                guard length > 0, start >= 0, length <= b.count - start else { throw Failure.unsupported }
                var fill = [UInt8](repeating: type == "mime" ? 0x20 : 0, count: length)
                let exif = [0, 0, 0, 0] + orientationTIFF(orientation)
                if type == "Exif", n == 0, length >= exif.count { fill.replaceSubrange(0..<exif.count, with: exif) }
                b.replaceSubrange(start..<(start + length), with: fill)
                blanked.insert(id)
            }
        }
        guard blanked.count == secret.count else { throw Failure.unsupported }
        // Fremde Blöcke auf oberster Ebene (z. B. `uuid` mit XMP) leeren.
        for box in top where !["ftyp", "meta", "mdat"].contains(box.type) {
            b.replaceSubrange((box.start + 4)..<(box.start + 8), with: Array("free".utf8))
            b.replaceSubrange(box.body, with: repeatElement(0, count: box.body.count))
        }
        return Data(b)
    }

    // MARK: PDF und Video

    /// Seiten in ein neues Dokument: Autor, Titel, Stichwörter und XMP bleiben zurück, Autorennamen an
    /// Anmerkungen ebenfalls.
    static func stripPDF(_ url: URL, to tmp: URL) throws {
        guard let src = PDFDocument(url: url), !src.isLocked, src.pageCount > 0 else { throw PDFToolsError.unreadable }
        let doc = PDFDocument()
        for i in 0..<src.pageCount {
            guard let page = src.page(at: i) else { continue }
            for a in page.annotations {  // zugleich: Anmerkungen noch im Quelldokument laden (Link-Ziele)
                a.userName = nil
                a.modificationDate = nil
            }
            doc.insert(page, at: doc.pageCount)
        }
        doc.outlineRoot = src.outlineRoot
        guard withExtendedLifetime(src, { doc.write(to: tmp) }) else { throw PDFToolsError.writeFailed }
        try blankImageMetadata(Data(contentsOf: tmp)).write(to: tmp)
    }

    /// Eingebettete JPEGs übernimmt Quartz oft unverändert, samt Exif/GPS. Deren Exif-, XMP- und IPTC-Segmente an
    /// Ort und Stelle leeren: Längen und Verweise bleiben gültig, ein PDF wertet sie nicht aus.
    /// ponytail: nur unverpackte JPEG-Ströme; zusätzlich Flate-gepackte oder andere Formate bleiben unberührt.
    static func blankImageMetadata(_ data: Data) -> Data {
        var out = data
        for (marker, tag) in [(UInt8(0xE1), "Exif\0\0"), (0xE1, "http://ns.adobe.com/"), (0xED, "Photoshop 3.0\0")] {
            var from = out.startIndex
            while let hit = out.range(of: Data(tag.utf8), in: from..<out.endIndex) {
                from = hit.upperBound
                let i = hit.lowerBound - 4
                guard i >= out.startIndex, out[i] == 0xFF, out[i + 1] == marker else { continue }
                let end = i + 2 + Int(out[i + 2]) << 8 + Int(out[i + 3])
                guard end >= hit.upperBound, end <= out.endIndex else { continue }
                out.resetBytes(in: hit.lowerBound..<end)
            }
        }
        return out
    }

    /// Passthrough (kein Neukodieren) mit Apples „zum Teilen“-Filter. Übernommen werden nur Bild- und Tonspuren:
    /// zeitgesteuerte Spuren (Metadaten, Untertitel, Daten) können den Ort enthalten, den der Filter nicht sieht.
    private static func stripVideo(_ url: URL, to tmp: URL) async throws -> Bool {
        let type: AVFileType = switch url.pathExtension.lowercased() {
        case "mov": .mov
        case "m4v": .m4v
        default: .mp4
        }
        let hadLocation = try await hasLocation(url)
        let source = AVURLAsset(url: url)  // muss leben: Spuren halten ihr Asset nur schwach
        let clean = AVMutableComposition()
        for track in try await source.load(.tracks) where [.video, .audio].contains(track.mediaType) {
            let (range, transform, enabled) = try await track.load(.timeRange, .preferredTransform, .isEnabled)
            guard let copy = clean.addMutableTrack(withMediaType: track.mediaType,
                                                   preferredTrackID: kCMPersistentTrackID_Invalid)
            else { throw ConvertError.writeFailed }
            try copy.insertTimeRange(range, of: track, at: range.start)
            copy.preferredTransform = transform
            copy.isEnabled = enabled
        }
        withExtendedLifetime(source) {}
        guard !clean.tracks.isEmpty else { throw Failure.unreadable }
        try await VideoConverter.export(clean, AVAssetExportPresetPassthrough, type, tmp, filter: .forSharing())
        guard try await !hasLocation(tmp) else { throw Failure.notClean }
        return hadLocation
    }

    /// Ortsangaben in Datei- und Spur-Metadaten.
    static func hasLocation(_ url: URL) async throws -> Bool {
        let asset = AVURLAsset(url: url)
        var items = try await asset.load(.metadata)
        for format in try await asset.load(.availableMetadataFormats) { items += try await asset.loadMetadata(for: format) }
        for track in try await asset.load(.tracks) { items += try await track.load(.metadata) }
        return items.contains {
            let id = ($0.identifier?.rawValue ?? "").lowercased()
            return $0.commonKey == .commonKeyLocation || id.contains("location") || id.contains("%a9xyz") || id.contains("gps")
        }
    }

    private static func fileSize(_ url: URL) -> Int {
        (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int) ?? 0
    }
}
