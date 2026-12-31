import AppKit
import SwiftUI
import XCTest

/// Karten für Links und eigene Texte sowie die Typen beim Herausziehen. Nur Temp-Dateien, eigene Cache-Dateien und private Pasteboards.
@MainActor
final class ShelfCardTests: XCTestCase {
    private var tmp: URL!

    override func setUp() async throws {
        tmp = FileManager.default.temporaryDirectory.appendingPathComponent("dropshelf-test-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
    }

    override func tearDown() async throws { try? FileManager.default.removeItem(at: tmp) }

    private func file(_ name: String, _ data: Data) throws -> URL {
        let url = tmp.appendingPathComponent(name)
        try data.write(to: url)
        return url
    }

    private func webloc(_ link: String, _ format: PropertyListSerialization.PropertyListFormat = .xml) throws -> URL {
        try file(UUID().uuidString + ".webloc", PropertyListSerialization.data(fromPropertyList: ["URL": link], format: format, options: 0))
    }

    /// Text-Datei, wie sie die Ablage selbst anlegt.
    private func ownText(_ s: String) throws -> URL {
        let url = try XCTUnwrap(Shelf.cacheFile("Kartentest", "txt", Data(s.utf8)))
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url
    }

    // MARK: Link

    func testWeblocCard() throws {
        for f in [PropertyListSerialization.PropertyListFormat.xml, .binary] {
            XCTAssertEqual(ShelfCard.read(try webloc("https://www.example.com/a/b?c=1", f)), .link(host: "example.com", path: "/a/b"))
        }
        XCTAssertNil(ShelfCard.read(try webloc("mailto:a@example.com")))
        XCTAssertNil(ShelfCard.read(try webloc("file:///etc/hosts")))
        XCTAssertNil(ShelfCard.read(try file("kaputt.webloc", Data("x".utf8))))
        XCTAssertNil(ShelfCard.read(try file("leer.webloc", Data())))
        XCTAssertNil(ShelfCard.read(try webloc("https://example.com/" + String(repeating: "a", count: 1_100_000))), "riesige Datei")
    }

    func testLinkParts() throws {
        func parts(_ s: String) throws -> ShelfCard { ShelfCard.parts(try XCTUnwrap(URL(string: s))) }
        XCTAssertEqual(try parts("https://example.com"), .link(host: "example.com", path: nil))
        XCTAssertEqual(try parts("https://WWW.Example.com/"), .link(host: "example.com", path: nil))
        XCTAssertEqual(try parts("https://www.de/a"), .link(host: "www.de", path: "/a"), "www. gehört hier zum Namen")
        XCTAssertEqual(try parts("http://localhost:3000/x"), .link(host: "localhost:3000", path: "/x"))
        XCTAssertEqual(try parts("https://bank.example@boese.example/x"), .link(host: "boese.example", path: "/x"), "Anmeldename ist nicht der Host")
        // Kyrillisches а: Punycode bleibt sichtbar, ebenso Prozent-Kodierung im Pfad.
        XCTAssertEqual(try parts("https://\u{430}pple.com/"), .link(host: "xn--pple-43d.com", path: nil))
        XCTAssertEqual(try parts("https://example.com/%E2%80%AEa"), .link(host: "example.com", path: "/%E2%80%AEa"))
    }

    // MARK: Text

    func testSnippet() {
        XCTAssertEqual(ShelfCard.snippet("eins\r\n\r\n  \n\tzwei  \rdrei\nvier", lines: 3), "eins\nzwei\ndrei")
        XCTAssertEqual(ShelfCard.snippet(String(repeating: "👩‍👩‍👧", count: 500), lines: 2), String(repeating: "👩‍👩‍👧", count: 200))
        XCTAssertNil(ShelfCard.snippet(""))
        XCTAssertNil(ShelfCard.snippet(" \r\n\t\n"))
    }

    func testPrefixCutInsideCharacter() {
        let d = Data("ab👋".utf8)
        for n in 2...5 { XCTAssertEqual(ShelfCard.decode(prefix: d.prefix(n)), "ab", "\(n)") }
        XCTAssertEqual(ShelfCard.decode(prefix: d), "ab👋")
        XCTAssertNil(ShelfCard.decode(prefix: Data([0xFF, 0xFE, 0x61, 0x00, 0x62, 0x00])))
    }

    func testWhichFilesGetCards() throws {
        let own = try ownText("Hallo\nWelt")
        XCTAssertEqual(ShelfCard.read(own), .text("Hallo\nWelt"))
        XCTAssertNil(ShelfCard.read(try ownText("\n \n")), "leer: wie bisher Quick Look")
        XCTAssertEqual(ShelfCard.read(try ownText(String(repeating: "ä", count: 50_000))), .text(String(repeating: "ä", count: 200)))
        XCTAssertNil(ShelfCard.read(try file("eigene.txt", Data("Hallo".utf8))), "Textdateien des Nutzers behalten Quick Look")
        XCTAssertFalse(ShelfCard.fits(Shelf.cacheDir.appendingPathComponent("Archiv/a.txt")), "entpackter Ordner")
        XCTAssertFalse(ShelfCard.fits(Shelf.cacheDir.appendingPathComponent("a.png")))
    }

    func testLabels() {
        XCTAssertEqual(ShelfCard.link(host: "example.com", path: "/a").label, "Link: example.com/a")
        XCTAssertEqual(ShelfCard.text("Hallo\nWelt").label, "Text: Hallo\nWelt")
    }

    // MARK: Herausziehen

    private func item(_ url: URL) throws -> NSPasteboardItem {
        let pb = NSPasteboard(name: .init("DropShelf.unittest." + UUID().uuidString))
        addTeardownBlock { pb.releaseGlobally() }
        pb.clearContents()
        XCTAssertTrue(pb.writeObjects([DragOutView.writer(for: url)]))
        XCTAssertEqual(pb.pasteboardItems?.count, 1)
        XCTAssertEqual((pb.readObjects(forClasses: [NSURL.self]) as? [URL])?.map(\.lastPathComponent), [url.lastPathComponent], "Datei zuerst")
        return try XCTUnwrap(pb.pasteboardItems?.first)
    }

    func testDragTypes() throws {
        let web = try item(try webloc("https://example.com/a?b=1"))
        XCTAssertEqual(web.types, [.fileURL, .URL, .string])
        XCTAssertEqual(web.string(forType: .URL), "https://example.com/a?b=1")
        XCTAssertEqual(web.string(forType: .string), "https://example.com/a?b=1")

        let long = String(repeating: "Zeile 👋\n", count: 2_000)
        let text = try item(try ownText(long))
        XCTAssertEqual(text.types, [.fileURL, .string])
        XCTAssertEqual(text.string(forType: .string), long, "ganzer Inhalt, nicht nur der Anfang")

        for plain in [try file("eigene.txt", Data("Hallo".utf8)), try file("a.pdf", Data("x".utf8)), try file("kaputt.webloc", Data("x".utf8)),
                      try ownText(String(repeating: "a", count: 1_100_000))] {
            XCTAssertEqual(try item(plain).types, [.fileURL], plain.lastPathComponent)
            XCTAssertTrue(DragOutView.writer(for: plain) is NSURL)
        }
    }

    // MARK: Zurück auf eine Ablage

    /// Über die echte `ShelfView`: Die Anbieter, die SwiftUI aus dem Pasteboard baut, lassen sich nicht originalgetreu nachstellen.
    func testDropBackKeepsOneFile() async throws {
        let web = try webloc("https://example.com/a"), own = try ownText("Hallo")
        for url in [web, own] {
            let shelf = Shelf(), other = Shelf()
            shelf.add(url)
            for target in [shelf, other] {
                try drop(url, on: target)
                try await Task.sleep(for: .milliseconds(500))
                XCTAssertEqual(target.items.map { Shelf.canonical($0.url) }, [Shelf.canonical(url)], url.pathExtension)
                target.clearSuggestions()
            }
        }
    }

    private func drop(_ url: URL, on shelf: Shelf) throws {
        let pb = NSPasteboard(name: .init("DropShelf.unittest." + UUID().uuidString))
        addTeardownBlock { pb.releaseGlobally() }
        pb.clearContents()
        XCTAssertTrue(pb.writeObjects([DragOutView.writer(for: url)]))
        let size = NSSize(width: ShelfPanel.width, height: ShelfPanel.collapsedHeight)
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let host = NSHostingView(rootView: ShelfView(shelf: shelf, close: {}))
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        func target(_ v: NSView) -> NSView? { v.registeredDraggedTypes.isEmpty ? v.subviews.lazy.compactMap(target).first : v }
        let view = try XCTUnwrap(target(host)), drag = FakeDrag(pb, window)
        XCTAssertEqual(view.draggingEntered(drag), .copy)
        XCTAssertTrue(view.prepareForDragOperation(drag))
        XCTAssertTrue(view.performDragOperation(drag))
    }
}

/// Drag ohne Maus, mit privatem Pasteboard, mitten über dem Fenster.
@MainActor private final class FakeDrag: NSObject, @preconcurrency NSDraggingInfo {
    let draggingPasteboard: NSPasteboard
    let draggingDestinationWindow: NSWindow?
    init(_ pb: NSPasteboard, _ window: NSWindow) { draggingPasteboard = pb; draggingDestinationWindow = window }
    var draggingSourceOperationMask: NSDragOperation { .copy }
    var draggingLocation: NSPoint { NSPoint(x: ShelfPanel.width / 2, y: ShelfPanel.collapsedHeight / 2) }
    var draggedImageLocation: NSPoint { draggingLocation }
    var draggedImage: NSImage? { nil }
    var draggingSource: Any? { nil }
    var draggingSequenceNumber: Int { 1 }
    var draggingFormation = NSDraggingFormation.default
    var animatesToDestination = false
    var numberOfValidItemsForDrop = 1
    var springLoadingHighlight: NSSpringLoadingHighlight { .none }
    func slideDraggedImage(to screenPoint: NSPoint) {}
    func resetSpringLoading() {}
    func enumerateDraggingItems(options: NSDraggingItemEnumerationOptions, for view: NSView?, classes: [AnyClass],
                                searchOptions: [NSPasteboard.ReadingOptionKey: Any],
                                using block: (NSDraggingItem, Int, UnsafeMutablePointer<ObjCBool>) -> Void) {}
}
