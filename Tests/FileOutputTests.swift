import XCTest

/// Hostless: nur eigener Temp-Ordner; `cacheDir` zeigt nie auf den echten Cache (`Shelf.cacheDir`).
final class FileOutputTests: XCTestCase {
    private var tmp: URL!
    private var dir: URL!
    private var cache: URL!
    private let fm = FileManager.default

    override func setUpWithError() throws {
        tmp = fm.temporaryDirectory.appendingPathComponent("dropshelf-fileoutput-" + UUID().uuidString)
        dir = tmp.appendingPathComponent("Downloads")
        cache = tmp.appendingPathComponent("cache")
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: dir.path)
        try? fm.removeItem(at: tmp)
    }

    private func file(_ name: String, in folder: URL? = nil, _ text: String) throws -> URL {
        let url = (folder ?? tmp).appendingPathComponent(name)
        try Data(text.utf8).write(to: url)
        return url
    }

    private func text(_ url: URL) throws -> String { String(decoding: try Data(contentsOf: url), as: UTF8.self) }

    func testFreeNameOnCollision() throws {
        let src = try file("Foto.png", in: dir, "original")
        let a = try FileOutput.place(try file("t1", "eins"), for: src, suffix: "bearbeitet", ext: "png",
                                     mode: .besideOriginal, cacheDir: cache)
        let b = try FileOutput.place(try file("t2", "zwei"), for: src, suffix: "bearbeitet", ext: "png",
                                     mode: .besideOriginal, cacheDir: cache)
        XCTAssertEqual(a, dir.appendingPathComponent("Foto (bearbeitet).png"))
        XCTAssertEqual(b, dir.appendingPathComponent("Foto (bearbeitet 2).png"))
        XCTAssertEqual(try text(a), "eins")
        XCTAssertEqual(try text(b), "zwei")
        XCTAssertEqual(FileOutput.candidateName(base: "Foto", suffix: "", ext: "jpg", n: 2), "Foto 2.jpg")
    }

    func testNeverOverwritesWithoutReplace() throws {
        let src = try file("Foto.png", in: dir, "original")
        // Ohne Suffix und mit gleicher Endung wäre der Wunschname das Original selbst.
        let out = try FileOutput.place(try file("t", "neu"), for: src, suffix: "", ext: "png",
                                       mode: .besideOriginal, cacheDir: cache)
        XCTAssertEqual(out, dir.appendingPathComponent("Foto 2.png"))
        XCTAssertEqual(try text(src), "original")

        let c = try FileOutput.placeReporting(try file("t", "cache"), for: src, suffix: "x", ext: "png",
                                              mode: .cache, cacheDir: cache)
        XCTAssertEqual(c.url.deletingLastPathComponent().standardizedFileURL, cache.standardizedFileURL)
        XCTAssertFalse(c.inCache, "Cache war gewünscht, kein Rückfall")
        XCTAssertEqual(try text(src), "original")
    }

    func testFallsBackToCacheWhenFolderReadOnly() throws {
        let src = try file("Foto.png", in: dir, "original")
        try fm.setAttributes([.posixPermissions: 0o555], ofItemAtPath: dir.path)
        defer { try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: dir.path) }

        let r = try FileOutput.placeReporting(try file("t", "neu"), for: src, suffix: "bearbeitet", ext: "png",
                                              mode: .besideOriginal, cacheDir: cache)
        XCTAssertEqual(r.url, cache.appendingPathComponent("Foto (bearbeitet).png"))
        XCTAssertTrue(r.inCache)
        XCTAssertEqual(r.notice, "Kein Schreibzugriff auf „Downloads“ – das Ergebnis liegt in der Ablage. Ordner freigeben, um neben das Original zu speichern.")
        XCTAssertEqual(try text(r.url), "neu")
        XCTAssertEqual(try text(src), "original")
    }

    func testReplaceOriginalKeepsNameWithNewContent() throws {
        let src = try file("Foto.png", in: dir, "original")
        let r = try FileOutput.placeReporting(try file("t", "ersetzt"), for: src, suffix: "bearbeitet", ext: "png",
                                              mode: .replaceOriginal, cacheDir: cache)
        XCTAssertFalse(r.inCache)
        XCTAssertEqual(r.url.standardizedFileURL.path, src.standardizedFileURL.path)
        XCTAssertEqual(try text(src), "ersetzt")
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: dir.path), ["Foto.png"])
    }

    func testCopyFreeKeepsOriginalAndNeverOverwrites() throws {
        let src = try file("Foto.png", "neu")
        _ = try file("Foto.png", in: dir, "alt")
        let out = try FileOutput.copyFree(src, into: dir)
        XCTAssertEqual(out.lastPathComponent, "Foto 2.png")
        XCTAssertEqual(try text(dir.appendingPathComponent("Foto.png")), "alt")
        XCTAssertEqual(try text(out), "neu")
        XCTAssertEqual(try text(src), "neu")

        let folder = tmp.appendingPathComponent("v1.2 Stand")
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        _ = try file("a.txt", in: folder, "a")
        XCTAssertEqual(try FileOutput.copyFree(folder, into: dir).lastPathComponent, "v1.2 Stand")
        let second = try FileOutput.copyFree(folder, into: dir)
        XCTAssertEqual(second.lastPathComponent, "v1.2 Stand 2")
        XCTAssertEqual(try text(second.appendingPathComponent("a.txt")), "a")
    }

    /// Abbruch mitten im Ordner: kein halber Ordner und kein versteckter Rest im Ziel.
    func testCopyFreeLeavesNothingBehindOnFailure() throws {
        let folder = tmp.appendingPathComponent("Projekt")
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        _ = try file("a.txt", in: folder, "a")
        let closed = try file("b.txt", in: folder, "b")
        try fm.setAttributes([.posixPermissions: 0], ofItemAtPath: closed.path)
        XCTAssertThrowsError(try FileOutput.copyFree(folder, into: dir))
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: dir.path), [])
    }

    func testCopyFreeHandlesFinderLockedFilesTwice() throws {
        let src = try file("Vertrag.pdf", "x")
        try fm.setAttributes([.immutable: true], ofItemAtPath: src.path)
        let made = try [FileOutput.copyFree(src, into: dir), FileOutput.copyFree(src, into: dir)]
        for u in made + [src] {
            XCTAssertEqual(try fm.attributesOfItem(atPath: u.path)[.immutable] as? Bool, true)
            try fm.setAttributes([.immutable: false], ofItemAtPath: u.path)  // sonst scheitert das Aufräumen
        }
        XCTAssertEqual(made.map(\.lastPathComponent), ["Vertrag.pdf", "Vertrag 2.pdf"])
    }

    func testSaveJobReportsAndSkipsFolderIntoItself() throws {
        let a = try file("a.txt", "a")
        let out = SaveTarget.job([a, dir], into: dir)
        XCTAssertEqual(out.notice, "„a.txt“ in „Downloads“ gespeichert. Nicht gespeichert: „Downloads“.")
        XCTAssertTrue(out.add.isEmpty)
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: dir.path), ["a.txt"])
    }
}
