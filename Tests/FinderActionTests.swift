import XCTest

/// Vertrag Finder-Erweiterung → App: das odoc trägt die Dateien und die Aktion.
final class FinderActionTests: XCTestCase {
    func testEventCarriesFilesAndAction() throws {
        let urls = [URL(fileURLWithPath: "/tmp/Paket.zip"), URL(fileURLWithPath: "/tmp/Ordner mit Leerzeichen")]
        let e = FinderAction.unpack.event(urls)
        XCTAssertEqual(FinderAction.of(e), .unpack)
        XCTAssertEqual(FinderAction.of(FinderAction.newShelf.event(urls)), .newShelf)
        XCTAssertNil(FinderAction.of(nil), "normales Öffnen ohne Aktion")
        XCTAssertEqual(e.eventID, AEEventID(kAEOpenDocuments))
        let list = try XCTUnwrap(e.paramDescriptor(forKeyword: keyDirectObject))
        XCTAssertEqual((1...list.numberOfItems).compactMap { list.atIndex($0)?.fileURLValue?.path }, urls.map(\.path))
    }
}
