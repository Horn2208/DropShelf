import XCTest

/// Vertrag Finder-Erweiterung → App: das odoc trägt die Dateien und die Aktion.
final class FinderActionTests: XCTestCase {
    func testEventCarriesFilesAndAction() throws {
        let urls = [URL(fileURLWithPath: "/tmp/Paket.zip"), URL(fileURLWithPath: "/tmp/Ordner mit Leerzeichen")]
        let e = FinderAction.unpack.event(urls)
        XCTAssertEqual(FinderAction.of(e), .unpack)
        XCTAssertEqual(FinderAction.of(FinderAction.newShelf.event(urls)), .newShelf)
        XCTAssertEqual(FinderAction.of(FinderAction.zip.event(urls)), .zip)
        XCTAssertNil(FinderAction.of(nil), "normales Öffnen ohne Aktion")
        XCTAssertEqual(e.eventID, AEEventID(kAEOpenDocuments))
        let list = try XCTUnwrap(e.paramDescriptor(forKeyword: keyDirectObject))
        XCTAssertEqual((1...list.numberOfItems).compactMap { list.atIndex($0)?.fileURLValue?.path }, urls.map(\.path))
    }

    /// „Als ZIP ins Shelf“: eigener Wert im odoc, alte Werte bleiben gültig (App und Erweiterung stammen aus einem Build).
    func testZipActionRawValue() {
        XCTAssertEqual(FinderAction.zip.event([URL(fileURLWithPath: "/tmp/a")]).paramDescriptor(forKeyword: FinderAction.keyword)?.stringValue, "zip")
        XCTAssertEqual(FinderAction(rawValue: "zip"), .zip)
        XCTAssertNil(FinderAction(rawValue: "zipp"))
    }

    func testHintOnlyOnceAndOnlyWhenDisabled() {
        XCTAssertTrue(FinderAction.shouldShowHint(enabled: false, shown: false))
        XCTAssertFalse(FinderAction.shouldShowHint(enabled: true, shown: false))
        XCTAssertFalse(FinderAction.shouldShowHint(enabled: false, shown: true))
        XCTAssertFalse(FinderAction.shouldShowHint(enabled: true, shown: true))
    }
}
