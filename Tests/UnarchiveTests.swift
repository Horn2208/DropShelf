import XCTest

/// Hostless: Archive werden im eigenen Temp-Ordner gebaut; `cacheDir` zeigt nie auf den echten Cache.
final class UnarchiveTests: XCTestCase {
    private var tmp: URL!
    private var cache: URL!
    private let fm = FileManager.default

    override func setUpWithError() throws {
        tmp = fm.temporaryDirectory.appendingPathComponent("unarchive-" + UUID().uuidString)
        cache = tmp.appendingPathComponent("cache")
        try fm.createDirectory(at: tmp.appendingPathComponent("src/Ordner"), withIntermediateDirectories: true)
        try fm.createDirectory(at: cache, withIntermediateDirectories: true)
        try "hallo".write(to: tmp.appendingPathComponent("src/Ordner/a.txt"), atomically: true, encoding: .utf8)
        try "welt".write(to: tmp.appendingPathComponent("src/b.txt"), atomically: true, encoding: .utf8)
    }

    override func tearDownWithError() throws { try? fm.removeItem(at: tmp) }

    private func run(_ tool: String, _ args: [String]) throws {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: tool)
        p.currentDirectoryURL = tmp.appendingPathComponent("src")
        p.arguments = args
        try p.run()
        p.waitUntilExit()
        XCTAssertEqual(p.terminationStatus, 0)
    }

    func testZipExtractsIntoFolderNamedAfterArchive() throws {
        let zip = tmp.appendingPathComponent("Paket.zip")
        try run("/usr/bin/bsdtar", ["-cf", zip.path, "--format", "zip", "Ordner", "b.txt"])
        let out = try Unarchive.extract(zip, cacheDir: cache)
        XCTAssertEqual(out.lastPathComponent, "Paket")
        XCTAssertEqual(try String(contentsOf: out.appendingPathComponent("Ordner/a.txt"), encoding: .utf8), "hallo")
        XCTAssertEqual(try String(contentsOf: out.appendingPathComponent("b.txt"), encoding: .utf8), "welt")
        // Zweites Mal: freier Name, nichts überschrieben; kein Temp-Rest im Cache.
        XCTAssertEqual(try Unarchive.extract(zip, cacheDir: cache).lastPathComponent, "Paket 2")
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: cache.path).sorted(), ["Paket", "Paket 2"])
    }

    func testSingleTopFolderIsNotNested() throws {
        let tgz = tmp.appendingPathComponent("Export.tar.gz")
        try run("/usr/bin/bsdtar", ["-czf", tgz.path, "Ordner"])
        let out = try Unarchive.extract(tgz, cacheDir: cache)
        XCTAssertEqual(out.lastPathComponent, "Ordner", "kein „Export/Ordner/…“")
        XCTAssertEqual(try String(contentsOf: out.appendingPathComponent("a.txt"), encoding: .utf8), "hallo")
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: cache.path), ["Ordner"])
    }

    func testSingleGzipFile() throws {
        try run("/usr/bin/gzip", ["-k", "b.txt"])
        let out = try Unarchive.extract(tmp.appendingPathComponent("src/b.txt.gz"), cacheDir: cache)
        XCTAssertEqual(out.lastPathComponent, "b.txt")
        XCTAssertEqual(try String(contentsOf: out, encoding: .utf8), "welt")
    }

    func testTraversalEntryStaysInsideAndFails() throws {
        let zip = tmp.appendingPathComponent("Boese.zip")
        try run("/usr/bin/bsdtar", ["-cf", zip.path, "--format", "zip", "-P", "-s", "|^b|../b|", "b.txt"])  // Eintrag „../b.txt“
        XCTAssertThrowsError(try Unarchive.extract(zip, cacheDir: cache)) {
            XCTAssertTrue($0.localizedDescription.contains("außerhalb"), $0.localizedDescription)
        }
        XCTAssertFalse(fm.fileExists(atPath: tmp.appendingPathComponent("b.txt").path))
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: cache.path), [])
    }

    func testNotAnArchiveFailsVisibly() throws {
        let fake = tmp.appendingPathComponent("Kaputt.zip")
        try "kein zip".write(to: fake, atomically: true, encoding: .utf8)
        let o = Unarchive.job([fake], cacheDir: cache)
        XCTAssertTrue(o.add.isEmpty)
        XCTAssertEqual(o.notice, "„Kaputt.zip“ ist kein unterstütztes Archiv.")
    }

    func testKind() {
        XCTAssertEqual(Unarchive.kind(URL(fileURLWithPath: "/x/Daten.tar.gz"))?.base, "Daten")
        XCTAssertEqual(Unarchive.kind(URL(fileURLWithPath: "/x/b.txt.gz"))?.bsdtar, false)
        XCTAssertEqual(Unarchive.kind(URL(fileURLWithPath: "/x/Paket.ZIP"))?.base, "Paket")
        XCTAssertNil(Unarchive.kind(URL(fileURLWithPath: "/x/Bild.png")))
    }
}
