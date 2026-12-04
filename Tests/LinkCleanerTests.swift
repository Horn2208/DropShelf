import XCTest

final class LinkCleanerTests: XCTestCase {
    private func clean(_ s: String) -> String { LinkCleaner.clean(URL(string: s)!).absoluteString }

    func testRemovesSeveralUtmParameters() {
        XCTAssertEqual(clean("https://example.com/a?utm_source=x&utm_medium=y&utm_campaign=z"), "https://example.com/a")
    }

    func testKeepsRealParametersAndOrder() {
        XCTAssertEqual(clean("https://example.com/s?q=a%20b&utm_source=x&page=2&fbclid=abc&id=7&list=PL1"),
                       "https://example.com/s?q=a%20b&page=2&id=7&list=PL1")
    }

    func testYouTubeKeepsVAndTDropsSi() {
        XCTAssertEqual(clean("https://www.youtube.com/watch?v=abc&t=42&si=XYZ&list=PL1"), "https://www.youtube.com/watch?v=abc&t=42&list=PL1")
        XCTAssertEqual(clean("https://youtu.be/abc?si=XYZ&t=42"), "https://youtu.be/abc?t=42")
        XCTAssertEqual(clean("https://open.spotify.com/track/1?si=abc"), "https://open.spotify.com/track/1")
    }

    func testSiStaysOnOtherHosts() {
        XCTAssertEqual(clean("https://example.com/?si=1&utm_source=x"), "https://example.com/?si=1")
        XCTAssertEqual(clean("https://notyoutube.com/?si=1"), "https://notyoutube.com/?si=1")
    }

    func testFragmentIsKept() {
        XCTAssertEqual(clean("https://example.com/a?utm_source=x#abschnitt"), "https://example.com/a#abschnitt")
        XCTAssertEqual(clean("https://example.com/a?x=1&gclid=2#t=5"), "https://example.com/a?x=1#t=5")
    }

    func testOnlyTrackingLeavesNoQuestionMark() {
        XCTAssertEqual(clean("https://example.com/?gclid=1&msclkid=2&dclid=3&gbraid=4&wbraid=5"), "https://example.com/")
    }

    func testNoQueryOrNothingToRemoveIsUntouched() {
        XCTAssertEqual(clean("https://example.com/a/b"), "https://example.com/a/b")
        XCTAssertEqual(clean("https://example.com/a?t=1&v=2&x=%C3%A4"), "https://example.com/a?t=1&v=2&x=%C3%A4")
    }

    func testCaseInsensitiveNames() {
        XCTAssertEqual(clean("https://example.com/?UTM_Source=x&FbClid=1&Keep=1"), "https://example.com/?Keep=1")
    }

    func testRestOfTheList() {
        for n in ["mc_eid", "mc_cid", "igshid", "ref_src", "_hsenc", "_hsmi", "yclid"] {
            XCTAssertEqual(clean("https://example.com/?\(n)=1&a=b"), "https://example.com/?a=b", n)
        }
    }

    func testOnlyHttpIsTouched() {
        XCTAssertEqual(clean("mailto:a@b.de?utm_source=x"), "mailto:a@b.de?utm_source=x")
        XCTAssertEqual(clean("ftp://example.com/?utm_source=x"), "ftp://example.com/?utm_source=x")
    }

    func testWeblocFileIsReadablePlistWithURLKey() throws {
        let f = try XCTUnwrap(Shelf.weblocFile(for: URL(string: "https://example.com/a?x=1")!))
        defer { try? FileManager.default.removeItem(at: f) }
        XCTAssertEqual(f.pathExtension, "webloc")
        let plist = try PropertyListSerialization.propertyList(from: Data(contentsOf: f), format: nil) as? [String: String]
        XCTAssertEqual(plist?["URL"], "https://example.com/a?x=1")
    }
}
