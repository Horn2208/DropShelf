import AppKit
import XCTest

/// Reine Logik: Finder-Auswahl und Namensprüfung beim Inline-Umbenennen (ohne Dateien, ohne Shelf).
final class SelectionTests: XCTestCase {
    private let ids = (0..<5).map { _ in UUID() }
    private func sel() -> Selection { var s = Selection(); s.order = ids; return s }

    func testPlainClickSelectsOnlyOne() {
        var s = sel()
        s.click(ids[1]); s.click(ids[3])
        XCTAssertEqual(s.ids, [ids[3]])
    }

    func testCommandTogglesAndShiftSelectsRange() {
        var s = sel()
        s.click(ids[1])
        s.click(ids[3], command: true)
        XCTAssertEqual(s.ids, [ids[1], ids[3]])
        s.click(ids[1], command: true)
        XCTAssertEqual(s.ids, [ids[3]])
        s.click(ids[0], shift: true)  // Anker = 1 (zuletzt per Cmd geklickt) → 0…1
        XCTAssertEqual(s.ids, [ids[0], ids[1]])
        s.click(ids[4], shift: true)  // Anker bleibt: 1…4
        XCTAssertEqual(s.ids, Set(ids[1...4]))
        s.click(ids[3], command: true, shift: true)  // Cmd+Shift erweitert nur
        XCTAssertEqual(s.ids, Set(ids[1...4]))
    }

    func testShiftWithoutAnchorIsPlainClick() {
        var s = sel()
        s.click(ids[2], shift: true)
        XCTAssertEqual(s.ids, [ids[2]])
    }

    func testClearStepAndOrderChange() {
        var s = sel()
        s.step(1)
        XCTAssertEqual(s.ids, [ids[0]])
        s.step(-1)
        XCTAssertEqual(s.ids, [ids[0]])  // bleibt am Anfang
        s.click(ids[4]); s.step(1)
        XCTAssertEqual(s.ids, [ids[4]])
        s.click(ids[2], command: true)
        s.order = [ids[0], ids[2]]  // 4 entfernt → fällt aus Auswahl, Anker weg
        XCTAssertEqual(s.ids, [ids[2]])
        XCTAssertEqual(s.anchor, ids[2])
        s.clear()
        XCTAssertTrue(s.ids.isEmpty)
        XCTAssertNil(s.anchor)
    }

    /// Auswahlrahmen: Treffer = Rahmen schneidet; ⇧ fügt hinzu, ⌘ schaltet um (gegen die Auswahl beim Start).
    func testRubberBandHitsAndModifiers() {
        let s = sel()
        // Raster 5 nebeneinander, je 100 breit mit 10 Abstand.
        var frames = Dictionary(uniqueKeysWithValues: ids.enumerated().map { ($1, CGRect(x: Double($0) * 110, y: 0, width: 100, height: 100)) })
        let band = CGRect(x: 95, y: 50, width: 130, height: 10)  // streift 0, ganz 1, schneidet 2
        XCTAssertEqual(s.banded(band, frames: frames, base: []), Set(ids[0...2]))
        XCTAssertEqual(s.banded(CGRect(x: 102, y: 0, width: 6, height: 100), frames: frames, base: [ids[4]]), [], "nur Lücke: nichts, Basis fällt ohne Taste weg")
        XCTAssertEqual(s.banded(band, frames: frames, base: [ids[2], ids[4]], shift: true), Set(ids[0...2]).union([ids[4]]))
        XCTAssertEqual(s.banded(band, frames: frames, base: [ids[2], ids[4]], command: true), [ids[0], ids[1], ids[4]], "⌘: 2 war an, wird aus")
        frames[UUID()] = CGRect(x: 100, y: 0, width: 50, height: 50)  // veralteter Rahmen eines entfernten Eintrags
        XCTAssertEqual(s.banded(band, frames: frames, base: []), Set(ids[0...2]))
    }

    // MARK: Umbenennen

    private func step(_ old: String, _ base: String, taken: Set<String> = []) -> RenameStep {
        Organize.renameStep(old, newBase: base) { taken.contains($0) }
    }

    func testRenameKeepsExtension() {
        let s = step("Lebenslauf.pdf", "CV 2026")
        XCTAssertEqual(s.new, "CV 2026.pdf"); XCTAssertNil(s.problem)
        XCTAssertEqual(step("archiv.tar.gz", "neu").new, "neu.gz")  // nur die letzte Endung ist fest (wie die Anzeige)
        XCTAssertEqual(step("README", "Liesmich").new, "Liesmich")
        XCTAssertEqual(step("a.txt", "  b  ").new, "b.txt")
    }

    func testRenameRejectsInvalid() {
        for base in ["", "   ", "a/b", "a:b"] {
            let s = step("a.txt", base)
            XCTAssertNotNil(s.problem, base)
            XCTAssertEqual(s.new, "a.txt", base)
        }
    }

    func testRenameCollision() {
        XCTAssertNotNil(step("a.txt", "b", taken: ["a.txt", "b.txt"]).problem)
        // Nur Groß-/Kleinschreibung oder unverändert: dieselbe Datei, keine Kollision.
        XCTAssertNil(step("a.txt", "A", taken: ["a.txt", "A.txt"]).problem)
        let same = step("a.txt", "a", taken: ["a.txt"])
        XCTAssertNil(same.problem); XCTAssertEqual(same.new, same.old)
    }
}

/// Aktionsleiste: teure Dienst-Prüfung nur bei neuer URL-Liste (sonst ruckelt jedes Neuzeichnen beim Hinzufügen).
@MainActor
final class ShelfActionCanPerformTests: XCTestCase {
    func testServiceCheckIsCachedPerURLList() {
        var calls = 0
        let check: (NSSharingService.Name, [URL]) -> Bool = { _, _ in calls += 1; return true }
        let a = [URL(fileURLWithPath: "/tmp/\(UUID()).txt")]
        let b = a + [URL(fileURLWithPath: "/tmp/\(UUID()).png")]
        XCTAssertTrue(ShelfAction.mail.canPerform(a, check: check))
        XCTAssertTrue(ShelfAction.mail.canPerform(a, check: check))
        XCTAssertEqual(calls, 1, "gleiche Liste: aus dem Speicher")
        XCTAssertTrue(ShelfAction.mail.canPerform(b, check: check))
        XCTAssertEqual(calls, 2, "neue Liste: neu prüfen")
        XCTAssertFalse(ShelfAction.mail.canPerform([], check: check))
        XCTAssertTrue(ShelfAction.zip.canPerform(a, check: check))
        XCTAssertEqual(calls, 2, "leere Liste und Aktionen ohne Dienst prüfen nie")
    }

    func testRemoveBackgroundNeedsAnImage() {
        let u = { (n: String) in URL(fileURLWithPath: "/tmp/\(n)") }
        XCTAssertTrue(ShelfAction.removeBackground.canPerform([u("a.png")]))
        XCTAssertTrue(ShelfAction.removeBackground.canPerform([u("a.pdf"), u("b.jpg")]))
        XCTAssertFalse(ShelfAction.removeBackground.canPerform([u("a.pdf"), u("b.txt")]))
        XCTAssertTrue(ShelfAction.removeBackground.usesSelection)
    }

    func testSavedActionsFromOlderVersionsStillLoad() {
        XCTAssertEqual(["airdrop", "edit", "copy"].compactMap(ShelfAction.init(rawValue:)), [.airdrop, .edit, .copy])
    }

    func testMergePDFNeedsTwoMergeableFiles() {
        let u = { (n: String) in URL(fileURLWithPath: "/tmp/\(n)") }
        XCTAssertTrue(ShelfAction.edit.canPerform([u("a.mov"), u("b.mov")]), "„Optimieren“ geht auch bei mehreren Videos")
        XCTAssertFalse(ShelfAction.mergePDF.canPerform([u("a.pdf")]))
        XCTAssertTrue(ShelfAction.mergePDF.canPerform([u("a.pdf"), u("b.pdf")]))
        XCTAssertTrue(ShelfAction.mergePDF.canPerform([u("a.pdf"), u("b.png")]))
        XCTAssertFalse(ShelfAction.mergePDF.canPerform([u("a.pdf"), u("b.txt")]))
        XCTAssertTrue(ShelfAction.mergePDF.usesSelection)
    }

    /// Zusammenfügen folgt der sichtbaren Sortierung, auch ohne Markierung.
    func testActionTargetsFollowDisplayOrder() {
        let u = { (n: String) in URL(fileURLWithPath: "/tmp/\(n)") }
        let shelf = Shelf()
        [u("c.pdf"), u("a.pdf"), u("b.pdf")].forEach(shelf.add)
        let id = shelf.items.map(\.id)
        shelf.selection.order = [id[1], id[2], id[0]]  // große Ansicht nach Name sortiert
        XCTAssertEqual(shelf.actionTargets, [u("c.pdf"), u("a.pdf"), u("b.pdf")], "zugeklappt: wie abgelegt")
        shelf.expanded = true
        XCTAssertEqual(shelf.actionTargets, [u("a.pdf"), u("b.pdf"), u("c.pdf")])
        shelf.selection.ids = [id[0], id[1]]
        XCTAssertEqual(shelf.actionTargets, [u("a.pdf"), u("c.pdf")])
        shelf.selection.clear()
        shelf.add(u("d.pdf"))  // Ansicht noch nicht nachgezogen
        XCTAssertEqual(shelf.actionTargets.count, 4, "keine Datei fällt heraus")
    }
}
