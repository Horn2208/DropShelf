import AppKit
import FinderSync

/// Finder-Rechtsklick überall (`/`): „Entpacken“ (nur wenn Archive markiert sind), „Neues Shelf“ und „Als ZIP ins Shelf“
/// (die App darf nur lesen, also landet das ZIP in einem neuen Shelf statt neben dem Original).
/// Arbeitet nicht selbst, sondern reicht die Auswahl per `FinderAction` an die DropShelf-App weiter, in der sie steckt.
final class FinderSync: FIFinderSync {
    override init() {
        super.init()
        FIFinderSyncController.default().directoryURLs = [URL(fileURLWithPath: "/")]
    }

    override func menu(for menuKind: FIMenuKind) -> NSMenu? {
        guard menuKind == .contextualMenuForItems else { return nil }
        let menu = NSMenu()
        if FIFinderSyncController.default().selectedItemURLs()?.contains(where: Unarchive.isArchive) == true {
            menu.addItem(withTitle: "Entpacken", action: #selector(unpack(_:)), keyEquivalent: "")
        }
        menu.addItem(withTitle: "Neues Shelf", action: #selector(newShelf(_:)), keyEquivalent: "")
        menu.addItem(withTitle: "Als ZIP ins Shelf", action: #selector(zip(_:)), keyEquivalent: "")
        return menu
    }

    @objc func unpack(_ sender: AnyObject?) { send(.unpack) }
    @objc func newShelf(_ sender: AnyObject?) { send(.newShelf) }
    @objc func zip(_ sender: AnyObject?) { send(.zip) }

    private func send(_ action: FinderAction) {
        guard let urls = FIFinderSyncController.default().selectedItemURLs(), !urls.isEmpty else { return }
        // …/DropShelf.app/Contents/PlugIns/DropShelfFinder.appex → DropShelf.app
        let app = Bundle.main.bundleURL.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        action.send(urls, to: app)
    }
}
