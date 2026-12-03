import AppKit

/// „Entpacken“: Archive ins Shelf auspacken. Die App öffnet das Archiv selbst und gibt es bsdtar bzw. gzip
/// auf stdin (in der Sandbox darf das Kind-Programm den Pfad nicht selbst öffnen). Ohne `-P` verweigert bsdtar
/// Einträge mit `..`, kürzt absolute Pfade und schreibt nicht durch Symlinks.
enum Unarchive {
    enum Failure: LocalizedError {
        case encrypted(String), unknownFormat(String), unsafe(String), broken(String, String)
        var errorDescription: String? {
            switch self {
            case .encrypted(let n): "„\(n)“ ist passwortgeschützt. Passwortgeschützte Archive kann DropShelf nicht entpacken."
            case .unknownFormat(let n): "„\(n)“ ist kein unterstütztes Archiv."
            case .unsafe(let n): "„\(n)“ enthält Pfade außerhalb des Zielordners und wurde nicht entpackt."
            case .broken(let n, let detail): "„\(n)“ ist beschädigt oder unvollständig.\(detail.isEmpty ? "" : " (\(detail))")"
            }
        }
    }

    private static let bsdtarExts: Set<String> = ["zip", "rar", "7z", "tar", "tgz", "tbz", "tbz2", "txz", "iso", "cab"]
    private static let gzipExts: Set<String> = ["gz", "bz2", "xz"]

    /// „x.tar.gz“ → ("x", true); „x.zip“ → ("x", true); „b.txt.gz“ → ("b.txt", false); kein Archiv → nil.
    static func kind(_ url: URL) -> (base: String, bsdtar: Bool)? {
        let ext = url.pathExtension.lowercased()
        let stem = url.deletingPathExtension()
        if stem.pathExtension.lowercased() == "tar" { return (stem.deletingPathExtension().lastPathComponent, true) }
        if bsdtarExts.contains(ext) { return (stem.lastPathComponent, true) }
        if gzipExts.contains(ext) { return (stem.lastPathComponent, false) }
        return nil
    }

    static func isArchive(_ url: URL) -> Bool { kind(url) != nil }

    /// Menüpunkt „Entpacken“, nur wenn unter `urls` Archive sind.
    @MainActor static func menuItem(for urls: [URL], shelf: Shelf) -> NSMenuItem? {
        guard urls.contains(where: isArchive) else { return nil }
        return ActionMenuItem("Entpacken") { unpack(urls, into: shelf) }
    }

    /// Einstieg „entpacke diese Archive ins Shelf“ (Menü; auch für Finder-Erweiterung oder URL-Aufruf gedacht):
    /// läuft im Hintergrund, Ergebnisse kommen in `shelf` (ohne: ins aktive, sonst in ein neues), Fehler als Meldung.
    /// false: kein Archiv dabei oder schon in Arbeit.
    @MainActor @discardableResult
    static func unpack(_ urls: [URL], into shelf: Shelf? = nil) -> Bool {
        let archives = urls.filter(isArchive)
        guard !archives.isEmpty else { return false }
        if shelf == nil && ShelfManager.shared.activeShelf == nil { ShelfManager.shared.newShelf() }
        guard let target = shelf ?? ShelfManager.shared.activeShelf else { return false }
        return ConvertJobs.shared.run(archives, shelf: target, failure: "Entpacken fehlgeschlagen") { job(archives) }
    }

    /// Nacheinander; ein kaputtes Archiv bricht die übrigen nicht ab.
    static func job(_ urls: [URL], cacheDir: URL = Shelf.cacheDir) -> EditMenu.Outcome {
        var out = EditMenu.Outcome(), failures: [String] = []
        for url in urls {
            do { out.add.append(try extract(url, cacheDir: cacheDir)) } catch { failures.append(error.localizedDescription) }
        }
        out.notice = failures.isEmpty ? nil : failures.joined(separator: "\n")
        return out
    }

    /// Entpackt `archive` nach `cacheDir/<Archivname ohne Endung>` (belegt: „… 2“ usw.), liefert Ordner bzw. Datei.
    /// Genau ein oberster Ordner im Archiv: dieser Ordner ist das Ergebnis (keine doppelte Ebene, wie das Archivprogramm).
    static func extract(_ archive: URL, cacheDir: URL = Shelf.cacheDir) throws -> URL {
        let name = archive.lastPathComponent
        guard let k = kind(archive) else { throw Failure.unknownFormat(name) }
        var base = k.base.isEmpty ? "Archiv" : k.base
        let fm = FileManager.default
        let started = archive.startAccessingSecurityScopedResource()
        defer { if started { archive.stopAccessingSecurityScopedResource() } }
        let input = try FileHandle(forReadingFrom: archive)
        defer { try? input.close() }

        let tmp = cacheDir.appendingPathComponent(".entpacken-\(UUID().uuidString)")  // versteckt; Reste räumt cleanCache
        try fm.createDirectory(at: tmp, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: tmp) }

        let p = Process()
        let err = Pipe()
        p.standardInput = input
        p.standardError = err
        var result = tmp
        var output: FileHandle?
        defer { try? output?.close() }
        if k.bsdtar {
            p.executableURL = URL(fileURLWithPath: "/usr/bin/bsdtar")
            // Zufalls-Passwort: bsdtar fragt sonst ohne Terminal endlos auf stdin nach; so kommt „Incorrect passphrase“.
            p.arguments = ["-xf", "-", "-C", tmp.path, "--passphrase", UUID().uuidString]
        } else {
            result = tmp.appendingPathComponent("out")
            guard fm.createFile(atPath: result.path, contents: nil) else { throw CocoaError(.fileWriteUnknown) }
            p.executableURL = URL(fileURLWithPath: "/usr/bin/gzip")  // FreeBSD-gzip: entpackt gz, bz2 und xz
            p.arguments = ["-dc"]
            output = try FileHandle(forWritingTo: result)
            p.standardOutput = output
        }
        try p.run()
        let message = String(decoding: err.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        p.waitUntilExit()
        guard p.terminationStatus == 0 else {
            let m = message.lowercased()
            if m.contains("passphrase") || m.contains("encrypt") { throw Failure.encrypted(name) }
            if m.contains("unrecognized archive format") || m.contains("unknown compression format")
                || m.contains("not in gzip format") { throw Failure.unknownFormat(name) }
            if m.contains("path contains '..'") || m.contains("through symlink") { throw Failure.unsafe(name) }
            let detail = message.split(separator: "\n").first { !$0.contains("Error exit delayed") } ?? ""
            throw Failure.broken(name, String(detail))
        }

        if k.bsdtar, let top = try? fm.contentsOfDirectory(at: tmp, includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey]),
           top.count == 1, let v = try? top[0].resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey]),
           v.isDirectory == true, v.isSymbolicLink != true {
            result = top[0]
            base = top[0].lastPathComponent
        }

        // Freien Namen wählen; moveItem überschreibt nie (wie `FileOutput.moveFree`).
        let split = k.bsdtar ? (base, "") : (URL(fileURLWithPath: base).deletingPathExtension().lastPathComponent,
                                              URL(fileURLWithPath: base).pathExtension)
        for n in 1...999 {
            let dest = cacheDir.appendingPathComponent(FileOutput.candidateName(base: split.0, suffix: "", ext: split.1, n: n))
            do { try fm.moveItem(at: result, to: dest) } catch CocoaError.fileWriteFileExists { continue }
            // bsdtar übernimmt die Daten aus dem Archiv; fürs tägliche Aufräumen zählt die Zeit im Cache ab jetzt.
            try? fm.setAttributes([.modificationDate: Date()], ofItemAtPath: dest.path)
            return dest
        }
        throw CocoaError(.fileWriteFileExists)
    }
}
