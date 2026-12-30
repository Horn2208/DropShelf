import AppKit

/// Verfügbare Aktionsknöpfe unter der Ablage. Reihenfolge/Auswahl: `ActionPrefs` (UserDefaults „enabledActions“).
enum ShelfAction: String, CaseIterable, Identifiable {
    case airdrop, message, mail, share, quickLook, reveal, zip, copyPaths
    case convert, edit, mergePDF, removeBackground, saveToFolder, copyText, optimize, rename, clear, copy  // Standard: aus (siehe `ActionPrefs`)
    var id: String { rawValue }

    var symbol: String {
        switch self {
        case .airdrop: "airdrop"  // privates Systemsymbol, siehe `Image.symbol`
        case .message: "message"
        case .mail: "envelope"
        case .share: "square.and.arrow.up"
        case .quickLook: "eye"
        case .reveal: "folder"
        case .zip: "doc.zipper"
        case .copyPaths: "doc.on.doc"
        case .convert: "arrow.triangle.2.circlepath"
        case .edit: "slider.horizontal.3"
        case .mergePDF: "rectangle.stack"
        case .removeBackground: "wand.and.stars"
        case .saveToFolder: "square.and.arrow.down"
        case .copyText: "text.viewfinder"
        case .optimize: "arrow.down.right.and.arrow.up.left"
        case .rename: "character.cursor.ibeam"
        case .clear: "trash"
        case .copy: "doc.on.clipboard"
        }
    }
    var title: String {
        switch self {
        case .airdrop: "AirDrop"
        case .message: "Nachrichten"
        case .mail: "Mail"
        case .share: "Teilen…"
        case .quickLook: "Vorschau (Leertaste)"
        case .reveal: "Im Finder zeigen"
        case .zip: "Als ZIP"
        case .copyPaths: "Pfade kopieren"
        case .convert: "Konvertieren"
        case .edit: "Bearbeiten"
        case .mergePDF: "PDF zusammenfügen"
        case .removeBackground: "Hintergrund entfernen"
        case .saveToFolder: "In Ordner speichern"
        case .copyText: "Text kopieren"
        case .optimize: "Optimieren"
        case .rename: "Umbenennen"
        case .clear: "Shelf leeren"
        case .copy: "Kopieren"
        }
    }
    var help: String {
        switch self {
        case .airdrop: "Per AirDrop senden (⌃⌥A)"
        case .message: "Per Nachrichten senden"
        case .mail: "Per Mail senden"
        default: title
        }
    }
    private var serviceName: NSSharingService.Name? {
        switch self {
        case .airdrop: .sendViaAirDrop
        case .message: .composeMessage
        case .mail: .composeEmail
        default: nil
        }
    }

    /// Die Aktionsleiste fragt das bei jedem Neuzeichnen (jede Ablage-Änderung, Hover, Drag) für alle Knöpfe ab.
    /// `NSSharingService.canPerform` kostet auf dem Main-Thread ~15–20 ms bei 20–60 Dateien (AirDrop kalt >100 ms):
    /// darum Ergebnis merken, neu gerechnet wird nur bei anderer URL-Liste.
    /// ponytail: ein Eintrag pro Aktion; mehrere Ablagen im Wechsel rechnen neu, Dienst-Verfügbarkeit (z. B. Mail-Konto) erst bei neuer Liste.
    @MainActor private static var performCache: [ShelfAction: (urls: [URL], ok: Bool)] = [:]

    /// Konvertieren, Bearbeiten, Zusammenfügen, Freistellen, Speichern, Text kopieren, Optimieren, Umbenennen wirken auf die markierten Dateien (sonst alle): `Shelf.actionTargets`.
    var usesSelection: Bool { [.convert, .edit, .mergePDF, .removeBackground, .saveToFolder, .copyText, .optimize, .rename].contains(self) }

    @MainActor func canPerform(_ urls: [URL], check: (NSSharingService.Name, [URL]) -> Bool = {
        NSSharingService(named: $0)?.canPerform(withItems: $1) ?? false
    }) -> Bool {
        guard !urls.isEmpty else { return false }
        switch self {
        case .convert: return urls.count == 1 && !ConvertMenu.targets(for: urls[0]).isEmpty
        case .edit: return !EditMenu.plan(urls).isEmpty || ShelfAction.optimize.canPerform(urls)  // wie `EditMenu.menuItem`
        case .mergePDF: return !EditMenu.plan(urls).merge.isEmpty
        case .removeBackground: return !EditMenu.plan(urls).cutout.isEmpty
        case .copyText: return EditMenu.textSource(urls) != nil
        case .optimize: return !Optimize.candidates(urls, .strip).isEmpty
        case .rename: return urls.count == 1
        default: break
        }
        guard let name = serviceName else { return true }
        if let c = Self.performCache[self], c.urls == urls { return c.ok }
        let ok = check(name, urls)
        Self.performCache[self] = (urls, ok)
        return ok
    }

    /// Per Drag auf den Knopf: nur Senden/Teilen (AirDrop, Nachrichten, Mail, Teilen); genau die abgelegten Dateien.
    var acceptsDrop: Bool { self == .airdrop || self == .message || self == .mail || self == .share }

    @MainActor func drop(_ providers: [NSItemProvider], shelf: Shelf, anchor: NSView?) -> Bool {
        guard acceptsDrop, !providers.isEmpty else { return false }
        Task { @MainActor in
            var urls: [URL] = []
            for p in providers { if let u = await Shelf.resolve(p) { urls.append(u) } }
            guard canPerform(urls) else { return NSSound.beep() }
            run(shelf: shelf, anchor: anchor, urls: urls)
        }
        return true
    }

    /// `dropped`: nur diese Dateien statt der ganzen Ablage.
    @MainActor func run(shelf: Shelf, anchor: NSView?, urls dropped: [URL]? = nil) {
        let all = shelf.items.map(\.url)
        let urls = dropped ?? all
        switch self {
        case .convert, .edit, .optimize:
            let t = shelf.actionTargets
            let item = self == .convert ? t.first.flatMap { ConvertMenu.menuItem(for: $0, shelf: shelf) } : self == .edit ? EditMenu.menuItem(for: t, shelf: shelf)
                : Optimize.menuItem(for: t, shelf: shelf)
            guard t.count == 1 || self != .convert, let sub = item?.submenu, let view = anchor, let win = view.window else { return NSSound.beep() }
            sub.popUp(positioning: nil, at: view.convert(win.mouseLocationOutsideOfEventStream, from: nil), in: view)
        case .mergePDF: EditMenu.merge(shelf.actionTargets, shelf: shelf)
        case .removeBackground: EditMenu.cutout(shelf.actionTargets, shelf: shelf)
        case .saveToFolder: SaveTarget.save(shelf.actionTargets, shelf: shelf)
        case .copyText: EditMenu.copyText(shelf.actionTargets, shelf: shelf)
        case .rename:
            if let u = shelf.actionTargets.first { shelf.renameRequest = RenameRequest(url: u) }
        case .clear:
            NSApp.activate(ignoringOtherApps: true)
            let a = NSAlert()
            a.messageText = "Shelf leeren?"
            a.informativeText = "Alle \(all.count) Einträge werden aus dem Shelf entfernt. Die Originaldateien bleiben unverändert."
            a.addButton(withTitle: "Abbrechen")  // Standard
            a.addButton(withTitle: "Leeren")
            if a.runModal() == .alertSecondButtonReturn { shelf.remove(all) }
        case .copy:
            NSPasteboard.general.clearContents()
            NSPasteboard.general.writeObjects(urls as [NSURL])
        case .airdrop:
            // „Ablage leeren?“ nur, wenn wirklich die ganze Ablage gesendet wird.
            let whole = Set(urls.map(Shelf.canonical)) == Set(all.map(Shelf.canonical))
            AirDropSender.shared.send(shelf: whole ? shelf : nil, urls: urls)
        case .message, .mail:
            NSApp.activate(ignoringOtherApps: true)  // nonactivating Panel: Teilen-Dialog braucht aktive App
            serviceName.flatMap { NSSharingService(named: $0) }?.perform(withItems: urls)
        case .share:
            NSApp.activate(ignoringOtherApps: true)
            if let anchor { NSSharingServicePicker(items: urls).show(relativeTo: .zero, of: anchor, preferredEdge: .minY) }
        case .quickLook: ((anchor?.window as? ActionsPanel)?.anchorWindow as? ShelfPanel)?.toggleQuickLook()
        case .reveal: NSWorkspace.shared.activateFileViewerSelecting(urls)
        case .copyPaths:
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(urls.map(\.path).joined(separator: "\n"), forType: .string)
        case .zip: Self.zip(urls, into: shelf)
        }
    }

    /// `ditto -c -k --sequesterRsrc --keepParent` in den Caches; das Archiv landet wieder in der Ablage.
    @MainActor private static func zip(_ urls: [URL], into shelf: Shelf) {
        let scoped = urls.filter { $0.startAccessingSecurityScopedResource() }
        Task.detached {
            let fm = FileManager.default
            let tag = UUID().uuidString.prefix(6)
            let name = urls.count == 1 ? urls[0].deletingPathExtension().lastPathComponent : "Archiv"
            let out = Shelf.cacheDir.appendingPathComponent("\(name) \(tag).zip")
            var source = urls[0]
            var tmp: URL?
            do {
                try fm.createDirectory(at: Shelf.cacheDir, withIntermediateDirectories: true)
                if urls.count > 1 {  // ditto nimmt eine Quelle: Dateien erst in einen Ordner sammeln
                    let dir = Shelf.cacheDir.appendingPathComponent("tmp \(tag)/Archiv")
                    try fm.createDirectory(at: dir, withIntermediateDirectories: true)
                    for u in urls { try fm.copyItem(at: u, to: dir.appendingPathComponent(u.lastPathComponent)) }
                    source = dir; tmp = dir.deletingLastPathComponent()
                }
                let p = Process()
                p.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
                p.arguments = ["-c", "-k", "--sequesterRsrc", "--keepParent", source.path, out.path]
                try p.run()
                p.waitUntilExit()
                guard p.terminationStatus == 0 else { throw CocoaError(.fileWriteUnknown) }
                await MainActor.run { ShelfManager.shared.target(for: shelf).add(out) }  // Shelf inzwischen zu: aktives/neues
            } catch {
                await MainActor.run { NSSound.beep() }
            }
            if let tmp { try? fm.removeItem(at: tmp) }
            scoped.forEach { $0.stopAccessingSecurityScopedResource() }
        }
    }
}

/// Aktive Aktionen in Reihenfolge, live beobachtbar (Einstellungen ↔ Aktionsleiste).
@MainActor
final class ActionPrefs: ObservableObject {
    static let shared = ActionPrefs()
    static let key = "enabledActions"
    static let maxActive = 5

    @Published var enabled: [ShelfAction] {
        didSet { UserDefaults.standard.set(enabled.map(\.rawValue), forKey: Self.key) }
    }

    private init() {
        let raw = UserDefaults.standard.stringArray(forKey: Self.key) ?? ["airdrop", "message", "share"]
        enabled = raw.compactMap(ShelfAction.init(rawValue:))
    }

    /// Aktive zuerst (in Reihenfolge), danach die übrigen.
    var ordered: [ShelfAction] { enabled + ShelfAction.allCases.filter { !enabled.contains($0) } }
}

extension Shelf {
    /// Ziel für Konvertieren/Bearbeiten/Umbenennen: markierte Dateien, ohne Markierung alle; große Ansicht: in Anzeigereihenfolge.
    var actionTargets: [URL] {
        // Zugeklappt oder direkt nach einer Änderung passt `order` nicht zum Inhalt: dann alle, wie sie liegen.
        guard !selection.ids.isEmpty || (expanded && Set(selection.order) == Set(items.map(\.id))) else { return items.map(\.url) }
        let urls = Dictionary(items.map { ($0.id, $0.url) }) { a, _ in a }
        return selection.order.filter { selection.ids.isEmpty || selection.ids.contains($0) }.compactMap { urls[$0] }
    }
}
