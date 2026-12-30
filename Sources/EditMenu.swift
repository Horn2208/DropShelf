import AppKit
import AVFoundation
import UniformTypeIdentifiers

/// Rechtsklick-Untermenü „Bearbeiten“: reine Logik (testbar), Menü-Aufbau und Hintergrund-Aufträge.
enum EditMenu {
    /// Welche Dateien jeder Menüpunkt bearbeitet; leer = Punkt erscheint nicht.
    struct Plan: Equatable {
        var merge: [URL]
        var compress: [URL]
        /// Fenster-Werkzeuge: nur bei genau einer passenden Datei.
        var pages: URL? = nil
        var trim: URL? = nil
        /// „Video verkleinern“: genau eine Datei, ein Video.
        var shrinkVideo: URL? = nil
        var image: URL? = nil
        /// Hintergrund entfernen: alle Bilder.
        var cutout: [URL] = []
        /// „QR-Code …“: genau ein Link.
        var link: URL? = nil
        var isEmpty: Bool { merge.isEmpty && compress.isEmpty && pages == nil && trim == nil && shrinkVideo == nil && image == nil && cutout.isEmpty && link == nil }
    }

    /// Ergebnis eines Auftrags (`ConvertJobs.run`): neue Dateien für die Ablage und höchstens eine Meldung.
    struct Outcome: Sendable {
        var add: [URL] = []
        var notice: String? = nil
        /// Für „Ordner freigeben…“ im Banner (nur bei Cache-Rückfall).
        var folderFor: URL? = nil
        /// Namensfeld dieser Datei mit Vorschlag öffnen.
        var rename: RenameRequest? = nil
    }

    /// Endungen, bei denen „Kürzen …“ erscheint (jede per Test belegt).
    static let trimExtensions: Set<String> = ["mov", "mp4", "m4v", "mp3", "m4a", "wav", "aif", "aiff", "caf"]

    /// Große Ansicht: Ist die angeklickte Datei markiert, alle markierten in Anzeigereihenfolge, sonst nur sie.
    static func targetURLs(clicked: UUID, selection: Selection, items: [Shelf.Item]) -> [URL] {
        let ids = selection.ids.contains(clicked) ? selection.order.filter(selection.ids.contains) : [clicked]
        return ids.compactMap { id in items.first { $0.id == id }?.url }
    }

    static func plan(_ urls: [URL]) -> Plan {
        // Typ wie in `PDFTools.merge`: nach Endung.
        func isType(_ url: URL, _ t: UTType) -> Bool { UTType(filenameExtension: url.pathExtension)?.conforms(to: t) == true }
        let mergeable = urls.filter { isType($0, .pdf) || isType($0, .image) }
        let pdfs = urls.filter { isType($0, .pdf) }
        let media = urls.filter { trimExtensions.contains($0.pathExtension.lowercased()) }
        let images = urls.filter { isType($0, .image) || FileFormats.has($0, .image) }
        return Plan(merge: mergeable.count >= 2 ? mergeable : [], compress: pdfs,
                    pages: pdfs.count == 1 ? pdfs[0] : nil, trim: media.count == 1 ? media[0] : nil,
                    shrinkVideo: urls.count == 1 && Optimize.videoExtensions.contains(urls[0].pathExtension.lowercased()) ? urls[0] : nil,
                    image: urls.count == 1 && images.count == 1 ? images[0] : nil,
                    cutout: images, link: urls.count == 1 && WebLink.isFile(urls[0]) ? urls[0] : nil)
    }

    /// „Text kopieren“: genau eine Datei, Bild oder PDF.
    static func textSource(_ urls: [URL]) -> URL? {
        let p = plan(urls)
        return urls.count == 1 ? p.pages ?? p.cutout.first : nil
    }

    // MARK: Menü

    /// „Bearbeiten ▸“ für die Zielmenge (in Anzeigereihenfolge); passt nichts: nil.
    @MainActor static func menuItem(for urls: [URL], shelf: Shelf) -> NSMenuItem? {
        let p = plan(urls)
        let optimize = Optimize.menuItem(for: urls, shelf: shelf)
        guard !p.isEmpty || optimize != nil else { return nil }
        let sub = NSMenu()
        if !p.merge.isEmpty {
            sub.addItem(ActionMenuItem("Zu PDF zusammenfügen") {
                merge(urls, shelf: shelf)
            })
        }
        if !p.compress.isEmpty {
            let levels = NSMenu()
            for (title, level) in [("Gering", CompressionLevel.low), ("Mittel", .medium), ("Stark", .high)] {
                levels.addItem(ActionMenuItem(title) { compress(p.compress, level: level, shelf: shelf) })
            }
            let i = NSMenuItem(title: "Komprimieren", action: nil, keyEquivalent: "")
            i.submenu = levels
            sub.addItem(i)
        }
        if let url = p.pages { sub.addItem(ActionMenuItem("Seiten verwalten …") { EditWindow.openPages(url, shelf: shelf) }) }
        if let url = p.trim { sub.addItem(ActionMenuItem("Kürzen …") { EditWindow.openTrim(url, shelf: shelf) }) }
        if let url = p.shrinkVideo {
            let i = NSMenuItem(title: "Video verkleinern", action: nil, keyEquivalent: "")
            i.submenu = NSMenu()
            for preset in VideoPreset.all {
                i.submenu?.addItem(ActionMenuItem(preset.menuTitle) {
                    ConvertJobs.shared.run([url], shelf: shelf, failure: "Video verkleinern fehlgeschlagen") { try await shrinkVideoJob(url, preset) }
                })
            }
            sub.addItem(i)
        }
        if let url = p.image { sub.addItem(ActionMenuItem("Bild bearbeiten …") { EditWindow.openImage(url, shelf: shelf) }) }
        if !p.cutout.isEmpty { sub.addItem(ActionMenuItem("Hintergrund entfernen") { cutout(urls, shelf: shelf) }) }
        if textSource(urls) != nil { sub.addItem(ActionMenuItem("Text kopieren") { copyText(urls, shelf: shelf) }) }
        if let url = textSource(urls) { sub.addItem(ActionMenuItem("Text erkennen …") { EditWindow.openText(url, shelf: shelf) }) }
        if let url = textSource(urls) { sub.addItem(ActionMenuItem("Bezahl-QR …") { EditWindow.openInvoice(url, shelf: shelf) }) }
        if textSource(urls) != nil { sub.addItem(ActionMenuItem("Namen vorschlagen …") { suggestName(urls, shelf: shelf) }) }
        if let url = p.link { sub.addItem(ActionMenuItem("QR-Code …") { EditWindow.openLink(url, shelf: shelf) }) }
        if let optimize { sub.addItem(optimize) }
        let item = NSMenuItem(title: "Bearbeiten", action: nil, keyEquivalent: "")
        item.submenu = sub
        return item
    }

    /// Menüpunkt und Aktionsknopf; `urls` = ganze Zielmenge in Anzeigereihenfolge.
    @MainActor static func merge(_ urls: [URL], shelf: Shelf, jobs: ConvertJobs = .shared) {
        jobs.run(plan(urls).merge, shelf: shelf, failure: "Zusammenfügen fehlgeschlagen") { try mergeJob(urls) }
    }

    /// Menüpunkt und Aktionsknopf: je Bild der Zielmenge ein freigestelltes PNG.
    @MainActor static func cutout(_ urls: [URL], shelf: Shelf, jobs: ConvertJobs = .shared) {
        let images = plan(urls).cutout
        jobs.run(images, shelf: shelf, failure: "Hintergrund entfernen fehlgeschlagen") { await cutoutJob(images) }
    }

    /// Menüpunkt und Aktionsknopf. Text geht an `copy` (Tests: nie die echte Zwischenablage), ein QR-Link als `.webloc` in die Ablage.
    @MainActor static func copyText(_ urls: [URL], shelf: Shelf, jobs: ConvertJobs = .shared,
                                    copy: @escaping @MainActor @Sendable (String) -> Void = copyToClipboard) {
        guard let url = textSource(urls) else { return }
        jobs.run([url], shelf: shelf, failure: "Text kopieren fehlgeschlagen") {
            let found = try TextRecognition.recognize(url)
            var out = Outcome()
            switch found.result {
            case .text(let text):
                await copy(text)
                if found.truncated { out.notice = "Text kopiert. Nur die ersten \(TextRecognition.maxPages) Seiten von \(names([url])) gelesen." }
            case .link(let link):
                guard let file = Shelf.weblocFile(for: LinkCleaner.enabled ? LinkCleaner.clean(link) : link)
                else { throw CocoaError(.fileWriteUnknown) }
                out.add = [file]
            case .nothing:
                out.notice = found.truncated
                    ? "Kein Text erkannt auf den ersten \(TextRecognition.maxPages) Seiten von \(names([url]))."
                    : "Kein Text erkannt in \(names([url]))."
            }
            return out
        }
    }

    /// Liest im Hintergrund und öffnet nur das Namensfeld; umbenannt wird erst mit Enter.
    @MainActor static func suggestName(_ urls: [URL], shelf: Shelf, jobs: ConvertJobs = .shared) {
        guard let url = textSource(urls) else { return }
        jobs.run([url], shelf: shelf, failure: "Namen vorschlagen fehlgeschlagen") {
            guard let name = try NameSuggestion.read(url) else { return Outcome(notice: "Kein passender Name gefunden") }
            return Outcome(rename: RenameRequest(url: url, suggestion: name))
        }
    }

    /// Normale Kopie: Der Zwischenablage-Verlauf erfasst sie von selbst.
    @MainActor static func copyToClipboard(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        ClipboardHUD.show("Text kopiert", at: NSEvent.mouseLocation)
    }

    /// Bei „Stark“ fragt `confirm` vorher nach; sind Dateien schon beschäftigt, passiert nichts (auch keine Frage).
    @MainActor static func compress(_ urls: [URL], level: CompressionLevel, shelf: Shelf, jobs: ConvertJobs = .shared,
                                    confirm: @MainActor (String) -> Bool = confirmStrong) {
        guard jobs.busy.isDisjoint(with: urls) else { return }
        if let warning = level.warning, !confirm(warning) { return }
        jobs.run(urls, shelf: shelf, failure: "Komprimieren fehlgeschlagen") { compressJob(urls, level: level) }
    }

    @MainActor static func confirmStrong(_ warning: String) -> Bool {
        NSApp.activate()
        let a = NSAlert()
        a.messageText = "Stark komprimieren?"
        a.informativeText = warning
        a.addButton(withTitle: "OK")
        a.addButton(withTitle: "Abbrechen")
        return a.runModal() == .alertFirstButtonReturn
    }

    // MARK: Aufträge (laufen im Hintergrund)

    static func trimJob(_ url: URL, range: CMTimeRange, cacheDir: URL = Shelf.cacheDir) async throws -> Outcome {
        Outcome(try await MediaTrim.trim(url, range: range, mode: .besideOriginal, cacheDir: cacheDir), for: url)
    }

    /// Eine Datei, höchstens zwei Durchläufe. `encode` ist nur für Tests austauschbar.
    static func shrinkVideoJob(_ url: URL, _ preset: VideoPreset, cacheDir: URL = Shelf.cacheDir,
                               encode: @Sendable (URL, URL, VideoEncoding) async throws -> Void = { try await VideoConverter.encode($0, to: $1, $2) }
    ) async throws -> Outcome {
        let started = url.startAccessingSecurityScopedResource()
        defer { if started { url.stopAccessingSecurityScopedResource() } }
        let info = try await VideoConverter.info(url)
        let sourceBytes = try fileSize(url), name = names([url])
        if let max = preset.maxBytes, sourceBytes <= max {
            return Outcome(notice: "\(name) ist schon kleiner als \(preset.label), daher keine neue Datei.")
        }
        guard var e = preset.encoding(for: info) else { throw VideoShrinkError.tooLong(preset.label) }

        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("dropshelf-video-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let tmp = dir.appendingPathComponent("out.mp4")
        try await encode(url, tmp, e)
        var bytes = try fileSize(tmp)
        if let max = preset.maxBytes, bytes > max {
            e.videoBitrate = VideoPreset.retryBitrate(e.videoBitrate, target: max, actual: bytes)
            e.strict = true
            try FileManager.default.removeItem(at: tmp)
            try await encode(url, tmp, e)
            bytes = try fileSize(tmp)
        }
        try Task.checkCancellation()
        guard bytes < sourceBytes else { return Outcome(notice: "\(name) ist nicht kleiner geworden, daher keine neue Datei.") }

        var out = Outcome(try FileOutput.placeReporting(tmp, for: url, suffix: preset.label, ext: "mp4", mode: .besideOriginal, cacheDir: cacheDir), for: url)
        if let max = preset.maxBytes, bytes > max {
            let over = "Kleiner ging es nicht: \(name) hat jetzt \(VideoPreset.megabytes(bytes)) statt höchstens \(preset.label)."
            out.notice = [over, out.notice].compactMap { $0 }.joined(separator: "\n")
        }
        return out
    }

    private static func fileSize(_ url: URL) throws -> Int {
        (try FileManager.default.attributesOfItem(atPath: url.resolvingSymlinksInPath().path)[.size] as? Int) ?? 0
    }

    /// `urls` = ganze Zielmenge, damit auch nicht passende Dateien in der Meldung stehen.
    /// Name und Ort bestimmt die erste PDF-/Bild-Datei.
    static func mergeJob(_ urls: [URL], cacheDir: URL = Shelf.cacheDir) throws -> Outcome {
        let inputs = plan(urls).merge
        let r = try PDFTools.merge(inputs, mode: .besideOriginal, cacheDir: cacheDir)
        let skipped = urls.filter { !inputs.contains($0) || r.skipped.contains($0) }
        return Outcome(add: [r.url], notice: mergeNotice(skipped: skipped, notice: r.placement.notice),
                       folderFor: r.placement.inCache ? inputs.first { !r.skipped.contains($0) } : nil)
    }

    /// Nacheinander; eine kaputte oder gesperrte PDF bricht die übrigen nicht ab.
    static func compressJob(_ urls: [URL], level: CompressionLevel, cacheDir: URL = Shelf.cacheDir) -> Outcome {
        var out = Outcome()
        var notSmaller: [URL] = [], failures: [String] = [], notices: [String] = []
        for url in urls {
            do {
                let r = try PDFTools.compress(url, level: level, mode: .besideOriginal, cacheDir: cacheDir)
                guard let p = r.placement else { notSmaller.append(url); continue }
                out.add.append(p.url)
                if let n = p.notice {
                    notices.append(n)
                    out.folderFor = out.folderFor ?? url  // ponytail: ein Knopf; weitere Ordner beim nächsten Mal
                }
            } catch {
                failures.append("Komprimieren von „\(url.lastPathComponent)“ fehlgeschlagen: \(error.localizedDescription)")
            }
        }
        out.notice = compressNotice(notSmaller: notSmaller, failures: failures, notices: notices)
        return out
    }

    /// Nacheinander; Bilder ohne Motiv oder mit Fehler brechen die übrigen nicht ab.
    static func cutoutJob(_ urls: [URL], cacheDir: URL = Shelf.cacheDir) async -> Outcome {
        var out = Outcome()
        var noSubject: [URL] = [], failures: [String] = [], notices: [String] = []
        for url in urls {
            do {
                let p = try await ImageTools.removeBackgroundReporting(url, cacheDir: cacheDir)
                out.add.append(p.url)
                if let n = p.notice {
                    notices.append(n)
                    out.folderFor = out.folderFor ?? url
                }
            } catch ImageToolsError.noSubject {
                noSubject.append(url)
            } catch {
                failures.append("Hintergrund von „\(url.lastPathComponent)“ nicht entfernt: \(error.localizedDescription)")
            }
        }
        out.notice = cutoutNotice(noSubject: noSubject, failures: failures, notices: notices)
        return out
    }

    // MARK: Meldungen

    private static func names(_ urls: [URL]) -> String { urls.map { "„\($0.lastPathComponent)“" }.joined(separator: ", ") }

    static func mergeNotice(skipped: [URL], notice: String?) -> String? {
        let lines = [skipped.isEmpty ? nil : "Nicht ins PDF übernommen: \(names(skipped)).", notice].compactMap { $0 }
        return lines.isEmpty ? nil : lines.joined(separator: "\n")
    }

    static func cutoutNotice(noSubject: [URL], failures: [String], notices: [String]) -> String? {
        var lines = failures
        if !noSubject.isEmpty { lines.append("Kein Motiv erkannt: \(names(noSubject)).") }
        for n in notices where !lines.contains(n) { lines.append(n) }
        return lines.isEmpty ? nil : lines.joined(separator: "\n")
    }

    static func compressNotice(notSmaller: [URL], failures: [String], notices: [String]) -> String? {
        var lines = failures
        if !notSmaller.isEmpty { lines.append("Nicht kleiner geworden, daher nichts hinzugefügt: \(names(notSmaller)).") }
        for n in notices where !lines.contains(n) { lines.append(n) }
        return lines.isEmpty ? nil : lines.joined(separator: "\n")
    }
}

extension EditMenu.Outcome {
    /// Eine abgelegte Datei; bei Cache-Rückfall mit Hinweis und Ordnerknopf für `source`.
    init(_ p: FileOutput.Placement, for source: URL) {
        self.init(add: [p.url], notice: p.notice, folderFor: p.inCache ? source : nil)
    }
}
