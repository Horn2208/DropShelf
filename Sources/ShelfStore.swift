import AppKit
import UniformTypeIdentifiers

/// Lädt JSON-Listen, ohne wegen einzelner kaputter Einträge Daten zu verlieren.
enum PersistedList {
    /// Ersatz für ein fehlendes Datum: alt genug, um beim Kürzen keine datierten Einträge zu verdrängen.
    static let unknownDate = Date(timeIntervalSince1970: 0)

    private struct Slot<T: Decodable>: Decodable {
        let value: T?
        init(from decoder: Decoder) { value = try? T(from: decoder) }
    }

    /// Dekodiert pro Element; nil = gar kein JSON-Array, `complete` = kein Eintrag verworfen.
    static func decode<T: Decodable>(_ data: Data) -> (items: [T], complete: Bool)? {
        guard let slots = try? JSONDecoder().decode([Slot<T>?].self, from: data) else { return nil }
        let items = slots.compactMap { $0?.value }
        return (items, items.count == slots.count)
    }

    /// Fehlende Datei = leere Liste. Lesefehler oder fehlgeschlagene Sicherung: `writable` false, Datei nicht überschreiben.
    /// Unlesbarer Inhalt oder verworfene Einträge: Originalbytes landen vorher in `<datei>.corrupt[.n]`.
    /// `keepBackup: false` (Zwischenablage, kann Passwörter enthalten): nie eine Kopie; kein JSON-Array = nicht überschreiben.
    static func load<T: Decodable>(_ url: URL, keepBackup: Bool = true) -> (items: [T], writable: Bool) {
        let data: Data
        do { data = try Data(contentsOf: url) }
        catch CocoaError.fileReadNoSuchFile { return ([], true) }
        catch { return ([], false) }
        let decoded: (items: [T], complete: Bool)? = decode(data)
        if let decoded, decoded.complete { return (decoded.items, true) }
        guard keepBackup else { return (decoded?.items ?? [], decoded != nil) }
        return (decoded?.items ?? [], backup(data, of: url))
    }

    static func hasBackup(of url: URL) -> Bool { FileManager.default.fileExists(atPath: url.path + ".corrupt") }

    private static func backup(_ data: Data, of url: URL) -> Bool {
        for n in 0..<1000 {
            let target = URL(fileURLWithPath: url.path + ".corrupt" + (n == 0 ? "" : ".\(n)"))
            if (try? Data(contentsOf: target)) == data { return true }  // dieselben Bytes sind schon gesichert
            do { try data.write(to: target, options: .withoutOverwriting); return true }
            catch CocoaError.fileWriteFileExists { continue }
            catch { return false }
        }
        return false
    }
}

#if DEBUG
/// `-DebugSnapshotShelf NAME`: Ablage unsichtbar fotografieren. In diesem Modus keine gespeicherten Daten lesen
/// oder schreiben (gleicher Container wie die installierte App) und kein Fenster zeigen.
let debugShelfSnapshot = UserDefaults.standard.string(forKey: "DebugSnapshotShelf")
#endif

/// Speicherformat einer offenen Ablage.
struct ShelfRecord: Codable, Equatable {
    var id: UUID
    var origin: CGPoint
    var bookmarks: [Data]
    var name: String? = nil
    var pinned: Bool? = nil

    static func encode(_ records: [ShelfRecord]) throws -> Data { try JSONEncoder().encode(records) }
    static func decode(_ data: Data) -> [ShelfRecord] { PersistedList.decode(data)?.items ?? [] }

    /// Einfacher Self-Check (nur Debug, beim Start).
    static func selfCheck() {
        let r = ShelfRecord(id: UUID(), origin: CGPoint(x: 10, y: 20), bookmarks: [Data([1, 2, 3])])
        assert((try? decode(encode([r]))) == [r], "ShelfRecord roundtrip")
        assert(decode(Data("kaputt".utf8)).isEmpty, "ShelfRecord decode garbage")
    }
}

extension ShelfRecord {
    /// Altes Schema: `id` und `origin` haben Ersatzwerte, `bookmarks` sind der Inhalt und bleiben Pflicht.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        origin = try c.decodeIfPresent(CGPoint.self, forKey: .origin) ?? .zero
        bookmarks = try c.decode([Data].self, forKey: .bookmarks)
        name = try c.decodeIfPresent(String.self, forKey: .name)
        pinned = try c.decodeIfPresent(Bool.self, forKey: .pinned)
    }

    /// Stand einer offenen Ablage, auch einer leeren.
    @MainActor init(_ shelf: Shelf, origin: CGPoint) {
        self.init(id: shelf.id, origin: origin, bookmarks: shelf.items.compactMap(\.bookmark),
                  name: shelf.name, pinned: shelf.pinned ? true : nil)
    }
}

/// Wunsch, das Namensfeld einer Datei zu öffnen. `suggestion`: vorgeschlagener Name ohne Endung, gilt erst mit Enter.
struct RenameRequest: Equatable, Sendable {
    let url: URL
    var suggestion: String? = nil
}

@MainActor
final class Shelf: ObservableObject, Identifiable {
    struct Item: Identifiable {
        var id = UUID()  // var: `replaceURLs` behält die ID über `Item(id:url:bookmark:)`
        let url: URL
        var bookmark: Data?
    }

    let id: UUID
    @Published private(set) var items: [Item] = [] {
        didSet { if items.map(\.url) != oldValue.map(\.url) { clearSuggestions() } }  // passen nicht mehr zum Inhalt
    }
    @Published private(set) var suggestions: [Suggestion] = []  // passende Aktionen nach dem Ablegen
    private var suggestTask: Task<Void, Never>?
    @Published var expanded = false
    @Published var name: String? { didSet { if name != oldValue { onChange?() } } }
    /// Angepinnt: schließt sich leer nie von selbst (nur noch per ✕).
    @Published var pinned = false { didSet { restartIdleClose(); onChange?() } }
    @Published var renameRequest: RenameRequest?  // Umbenennen bzw. Namensvorschlag: `NameField` dieser Datei wechselt in die Bearbeitung
    @Published var selection = Selection()  // Finder-Auswahl in der Detail-Ansicht (nicht gespeichert)
    @Published var appeared = false  // Pop-Animation beim Öffnen
    @Published var closing = false
    @Published private(set) var hovering = false  // Maus über Ablage oder Aktionsleiste
    @Published private(set) var dropping = false  // ein Drag schwebt über Ablage/Aktionsleiste (gilt bis `hovering` endet)
    /// Aktionsleiste sichtbar: beim Hovern mit Inhalt oder während ein Drag drüberschwebt (dann auch bei leerer Ablage).
    var showsActions: Bool { hovering && (!items.isEmpty || dropping) }
    private var hoverSources = Set<String>()
    private var hoverTask: Task<Void, Never>?
    private var idleTask: Task<Void, Never>?
    private var idleArmed = false  // leer geöffnet und noch nie befüllt
    private var idleHolds = 0      // offene Notizfenster
    var onChange: (() -> Void)?
    var onEmpty: (() -> Void)?
    private var scoped: [URL] = []
    private var orphans: [URL] = []  // entfernte Cache-Dateien, Empfänger liest evtl. noch – erst in discard() löschen

    nonisolated static let cacheDir: URL = FileManager.default
        .urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("DropShelf")

    init(id: UUID = UUID(), bookmarks: [Data] = [], name: String? = nil, pinned: Bool = false) {
        self.id = id
        self.name = name
        self.pinned = pinned
        for data in bookmarks {
            var stale = false
            guard let url = try? URL(resolvingBookmarkData: data, options: .withSecurityScope,
                                     relativeTo: nil, bookmarkDataIsStale: &stale) else { continue }
            let started = url.startAccessingSecurityScopedResource()
            guard FileManager.default.fileExists(atPath: url.path) else {
                if started { url.stopAccessingSecurityScopedResource() }
                continue
            }
            if started { scoped.append(url) }
            items.append(Item(url: url, bookmark: stale ? Self.bookmark(url) : data))
        }
    }

    /// Hover von mehreren Fenstern (Ablage + Aktionsleiste); Ausblenden leicht verzögert gegen Flackern.
    func setHover(_ key: String, _ on: Bool) {
        hoverTask?.cancel()
        if on {
            idleTask?.cancel()
            hoverSources.insert(key)
            if !hovering { hovering = true }
            if key.hasPrefix("drop") && !dropping { dropping = true }  // "drop", "dropbtn", "droprow"
            return
        }
        hoverSources.remove(key)
        guard hoverSources.isEmpty else { return }
        hoverTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 250_000_000)
            if !Task.isCancelled && self.hoverSources.isEmpty { self.hovering = false; self.dropping = false; self.restartIdleClose() }
        }
    }

    /// Name aus dem Textfeld; leer entfernt ihn.
    func rename(_ text: String) {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        name = t.isEmpty ? nil : t
    }

    /// Leere Ablage schließt sich nach X s von selbst (nur wenn sie leer geöffnet und nie befüllt wurde).
    /// Pausiert unter Maus/Drag, startet danach mit voller Frist neu; Ablegen einer Datei beendet es.
    func armIdleClose() { idleArmed = items.isEmpty; restartIdleClose() }

    /// Ein offenes Notizfenster hält die leere Ablage offen; danach läuft die Frist neu.
    func holdIdleClose(_ on: Bool) { idleHolds += on ? 1 : -1; restartIdleClose() }

    private func restartIdleClose() {
        idleTask?.cancel()
        let d = UserDefaults.standard
        guard idleArmed, !pinned, idleHolds == 0, items.isEmpty, !hovering, !expanded, d.object(forKey: "autoCloseEmptyEnabled") as? Bool ?? true else { return }
        let secs = min(max(d.object(forKey: "autoCloseEmptySeconds") as? Double ?? 5, 3), 30)
        idleTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: UInt64(secs * 1_000_000_000))
            if !Task.isCancelled && self.idleArmed && self.items.isEmpty && !self.hovering && !self.closing { self.onEmpty?() }
        }
    }

    var bookmarkCount: Int { items.filter { $0.bookmark != nil }.count }

    /// Vergisst gespeicherte Zugriffe (Einträge bleiben für diese Sitzung).
    func forgetBookmarks() { for i in items.indices { items[i].bookmark = nil }; onChange?() }

    private static func bookmark(_ url: URL) -> Data? {
        try? url.bookmarkData(options: .withSecurityScope, includingResourceValuesForKeys: nil, relativeTo: nil)
    }

    func add(_ url: URL) {
        guard !items.contains(where: { $0.url == url }) else { return }
        // Drag-Drop-URLs liefern evtl. false (Zugriff schon implizit erteilt) – trotzdem weitermachen.
        if url.startAccessingSecurityScopedResource() { scoped.append(url) }
        items.append(Item(url: url, bookmark: Self.bookmark(url)))  // nil = nur für diese Sitzung
        idleArmed = false; idleTask?.cancel()
        onChange?()
    }

    /// Nach Umbenennen (alt → neu): Eintrag bleibt an seiner Stelle mit gleicher ID, bekommt neue URL und neues Lesezeichen.
    /// Ein vergessenes Lesezeichen (nil, siehe `forgetBookmarks`) bleibt nil. Ein `onChange` für alle Änderungen.
    func replaceURLs(_ map: [URL: URL]) {
        let byPath = Dictionary(map.map { ($0.key.standardizedFileURL.path, $0.value) }, uniquingKeysWith: { a, _ in a })
        var changed = false
        for i in items.indices {
            guard let new = byPath[items[i].url.standardizedFileURL.path] else { continue }
            if new.startAccessingSecurityScopedResource() { scoped.append(new) }
            items[i] = Item(id: items[i].id, url: new, bookmark: items[i].bookmark == nil ? nil : Self.bookmark(new))
            changed = true
        }
        if changed { onChange?() }
    }

    func remove(_ urls: [URL]) {
        let gone = items.filter { urls.contains($0.url) }
        guard !gone.isEmpty else { return }
        // Wird die Ablage dadurch leer (Herausziehen, AirDrop, Leeren), den Stand vorher im Verlauf sichern.
        let archived = gone.count == items.count && HistoryStore.shared.add(items, name: name, pinned: pinned)
        items.removeAll { urls.contains($0.url) }
        if !archived { orphans += gone.map(\.url).filter(Self.isCacheFile) }
        // Scopes bleiben bis discard() offen, damit der Empfänger noch lesen kann.
        if items.isEmpty { expanded = false }
        onChange?()
        let auto = UserDefaults.standard.object(forKey: "autoCloseWhenEmpty") as? Bool ?? true
        if Self.closesWhenEmptied(isEmpty: items.isEmpty, pinned: pinned, auto: auto) { Task { @MainActor in self.onEmpty?() } }
    }

    nonisolated static func closesWhenEmptied(isEmpty: Bool, pinned: Bool, auto: Bool) -> Bool { isEmpty && auto && !pinned }

    /// Gibt Zugriffe frei und löscht selbst erzeugte Cache-Dateien.
    /// `keepItems`: Dateien liegen jetzt im Verlauf – Cache-Dateien nicht löschen.
    func discard(keepItems: Bool = false) {
        scoped.forEach { $0.stopAccessingSecurityScopedResource() }
        scoped = []
        for url in (keepItems ? [] : items.map(\.url)) + orphans where Self.isCacheFile(url) {
            try? FileManager.default.removeItem(at: url)
        }
        items = []
        orphans = []
    }

    /// Was diese Ablage noch braucht: Einträge und entfernte Cache-Dateien, die erst `discard()` löscht.
    var heldURLs: [URL] { items.map(\.url) + orphans }

    /// Löscht entfernte Cache-Dateien (beim Beenden; der Empfänger liest dann nicht mehr).
    func purgeOrphans() {
        orphans.forEach { try? FileManager.default.removeItem(at: $0) }
        orphans = []
    }

    nonisolated static func canonical(_ url: URL) -> String { url.standardizedFileURL.resolvingSymlinksInPath().path }

    nonisolated static func isCacheFile(_ url: URL) -> Bool {
        canonical(url).hasPrefix(canonical(cacheDir) + "/")
    }

    /// Löscht Cache-Einträge (Dateien/Ordner oben in `dir`), die weder in `urls` stehen noch eine davon enthalten.
    /// `before`: nur Einträge, die zuletzt davor erstellt und geändert wurden.
    nonisolated static func cleanCache(keeping urls: [URL], before: Date = .distantFuture, in dir: URL = cacheDir) {
        let keep = urls.map(canonical)
        let keys: Set<URLResourceKey> = [.creationDateKey, .contentModificationDateKey]
        let files = (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: Array(keys))) ?? []
        for f in files {
            let path = canonical(f)
            if keep.contains(where: { $0 == path || $0.hasPrefix(path + "/") }) { continue }
            let v = try? f.resourceValues(forKeys: keys)
            if max(v?.creationDate ?? .distantPast, v?.contentModificationDate ?? .distantPast) < before {
                try? FileManager.default.removeItem(at: f)
            }
        }
    }

    // MARK: Drop

    func drop(_ providers: [NSItemProvider]) -> Bool {
        for p in providers {
            Self.resolve(p) { url in
                guard let url else { return }
                Task { @MainActor in
                    let n = self.items.count
                    self.add(url)
                    if self.items.count > n { self.suggestSoon() }
                }
            }
        }
        return !providers.isEmpty
    }

    /// Nur nach echtem Ablegen (`add` nutzen auch eigene Aufträge). Die Dateien kommen einzeln an, darum kurz warten.
    /// Was sich an der Endung zeigt, erscheint sofort; die Suche nach Text, Rechnung und Link läuft im Hintergrund nach.
    private func suggestSoon() {
        suggestTask?.cancel()
        suggestTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(300))
            guard !Task.isCancelled, Suggestion.enabled(), let urls = self?.items.map(\.url) else { return }
            let quick = Suggestion.all(for: urls)
            if !quick.isEmpty { self?.suggestions = quick }
            guard quick.count < Suggestion.maxCount else { return }
            let found = await Suggestion.facts(for: urls)
            // Abgebrochen = Inhalt geändert, weggeklickt oder abgeschaltet.
            guard !Task.isCancelled else { return }
            let all = Suggestion.all(for: urls, facts: found)
            if all != quick { self?.suggestions = all }
        }
    }

    /// ✕, Klick auf einen Vorschlag, geänderter Inhalt oder Einstellung aus; bricht auch eine laufende Suche ab.
    func clearSuggestions() {
        suggestTask?.cancel()
        if !suggestions.isEmpty { suggestions = [] }
    }

    func accept(_ s: Suggestion) {
        clearSuggestions()
        s.run(shelf: self)
    }

    /// Dateien direkt, sonst Bild/Link/Text als Cache-Datei; `done` kommt genau einmal (nil = nichts lesbar).
    nonisolated static func resolve(_ p: NSItemProvider, _ done: @escaping @Sendable (URL?) -> Void) {
        // SwiftUI-onDrop liefert Finder-Dateien, deren Typ zu .plainText/.image passt (.md, .txt, .py, .png …),
        // nur als Dateirepräsentation ihres Typs, ohne public.file-url. Liegt die Datei vor Ort → Original nehmen.
        if !p.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier), let type = p.registeredTypeIdentifiers.first {
            _ = p.loadInPlaceFileRepresentation(forTypeIdentifier: type) { url, inPlace, _ in
                if inPlace, let url { done(url) } else { resolveContent(p, done) }
            }
        } else {
            resolveContent(p, done)
        }
    }

    private nonisolated static func resolveContent(_ p: NSItemProvider, _ done: @escaping @Sendable (URL?) -> Void) {
        if p.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
            _ = p.loadObject(ofClass: URL.self) { url, _ in
                if url?.isFileURL == true { return done(url) }
                // Eigene Links tragen Datei und Webadresse (`ShelfCard.dragTypes`), hier kommt dann die Adresse: Datei gezielt holen.
                _ = p.loadDataRepresentation(forTypeIdentifier: UTType.fileURL.identifier) { data, _ in
                    done(data.flatMap { URL(dataRepresentation: $0, relativeTo: nil) })
                }
            }
        } else if p.canLoadObject(ofClass: NSImage.self) {
            _ = p.loadObject(ofClass: NSImage.self) { obj, _ in
                guard let tiff = (obj as? NSImage)?.tiffRepresentation,
                      let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) else { return done(nil) }
                done(Self.cacheFile("Bild", "png", png))
            }
        } else if p.hasItemConformingToTypeIdentifier(UTType.url.identifier) {
            _ = p.loadObject(ofClass: URL.self) { url, _ in
                guard let url else { return done(nil) }
                if url.isFileURL { return done(url) }
                done(Self.weblocFile(for: LinkCleaner.enabled ? LinkCleaner.clean(url) : url))
            }
        } else if p.canLoadObject(ofClass: String.self) {
            _ = p.loadObject(ofClass: String.self) { text, _ in
                done(text.flatMap { Self.cacheFile("Text", "txt", Data($0.utf8)) })
            }
        } else {
            done(nil)
        }
    }

    /// Legt einen Link als `.webloc` in den Cache.
    nonisolated static func weblocFile(for url: URL) -> URL? {
        let plist = try? PropertyListSerialization.data(fromPropertyList: ["URL": url.absoluteString], format: .xml, options: 0)
        return plist.flatMap { cacheFile(url.host ?? "Link", "webloc", $0) }
    }

    @MainActor static func resolve(_ p: NSItemProvider) async -> URL? {
        await withCheckedContinuation { c in resolve(p) { c.resume(returning: $0) } }
    }

    nonisolated static func cacheFile(_ base: String, _ ext: String, _ data: Data) -> URL? {
        let safe = base.replacingOccurrences(of: "/", with: "-")
        let url = cacheDir.appendingPathComponent("\(safe) \(UUID().uuidString.prefix(6)).\(ext)")
        do {
            try FileManager.default.createDirectory(at: cacheDir, withIntermediateDirectories: true)
            try data.write(to: url)
            return url
        } catch { return nil }
    }
}

@MainActor
final class ShelfManager {
    static let shared = ShelfManager()
    private var panels: [UUID: ShelfPanel] = [:]
    var lastActive: UUID?  // zuletzt angeklickt/geändert/geöffnet
    private var canSave = false  // erst nach vollständigem restore(); bleibt false bei unlesbarer Datei
    private let file: URL = {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("DropShelf")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("shelves.json")
    }()

    func restore() {
        let (records, writable): ([ShelfRecord], Bool) = PersistedList.load(file)
        for r in records {
            let onScreen = NSScreen.screens.contains { $0.frame.contains(r.origin) }
            open(Shelf(id: r.id, bookmarks: r.bookmarks, name: r.name, pinned: r.pinned ?? false), origin: onScreen ? r.origin : nil)
        }
        canSave = writable
        // ponytail: solange eine Sicherung existiert, bleibt der Cache ungeputzt (sie kann auf Cache-Dateien zeigen).
        if writable, !PersistedList.hasBackup(of: file), HistoryStore.shared.cacheIsSafeToClean {
            Shelf.cleanCache(keeping: panels.values.flatMap { $0.shelf.items.map(\.url) } + HistoryStore.shared.entries.flatMap(\.urls))
        }
        save()  // schreibt aufgeräumte Liste zurück (veraltete/fehlende Einträge)
    }

    var isEmpty: Bool { panels.isEmpty }

    /// Neue Ablage; mit `mouse` erscheint sie dort (Mauszeiger oben mittig), sonst oben rechts.
    func newShelf(at mouse: CGPoint? = nil) {
        open(Shelf(), origin: mouse.map(Self.origin))
    }

    /// Neue Ablage an der Maus, gefüllt aus der Zwischenablage (Dateien, sonst Bild, sonst URLs/Text); leer → Piepton.
    func newShelfFromClipboard() {
        let pb = NSPasteboard.general
        let opts: [NSPasteboard.ReadingOptionKey: Any] = [.urlReadingFileURLsOnly: true]
        let files = pb.readObjects(forClasses: [NSURL.self], options: opts) as? [NSURL] ?? []
        let objects: [NSItemProviderWriting] = !files.isEmpty ? files
            : (pb.readObjects(forClasses: [NSImage.self]) as? [NSImage] ?? []).prefix(1).map { $0 as NSItemProviderWriting }
        let all = !objects.isEmpty ? objects : (pb.readObjects(forClasses: [NSURL.self, NSString.self]) as? [NSItemProviderWriting] ?? [])
        guard !all.isEmpty else { NSSound.beep(); return }
        let shelf = Shelf()
        open(shelf, origin: Self.origin(forMouse: NSEvent.mouseLocation))
        _ = shelf.drop(all.map { NSItemProvider(object: $0) })
    }

    /// Markierte Dateien/Ordner im Finder (per AppleEvent) in die aktive Ablage; ohne offene Ablage wird eine neue geöffnet. Keine Auswahl → Piepton.
    func addFinderSelection() {
        let src = "tell application \"Finder\" to get selection as alias list"
        var err: NSDictionary?
        guard let r = NSAppleScript(source: src)?.executeAndReturnError(&err) else { NSSound.beep(); return }
        let urls = Self.urls(fromAliasList: r)
        guard !urls.isEmpty else { NSSound.beep(); return }
        if activeShelf == nil { newShelf(at: NSEvent.mouseLocation) }
        urls.forEach { activeShelf?.add($0) }
    }

    /// AppleScript-Ergebnis (Liste oder einzelnes Alias) → file-URLs.
    static func urls(fromAliasList d: NSAppleEventDescriptor) -> [URL] {
        let items = d.numberOfItems == 0 ? [d] : (1...d.numberOfItems).compactMap { d.atIndex($0) }
        return items.compactMap { $0.coerce(toDescriptorType: typeFileURL)?.data }
            .compactMap { URL(dataRepresentation: $0, relativeTo: nil) }
    }

    private static func origin(forMouse m: CGPoint) -> CGPoint {
        CGPoint(x: m.x - ShelfPanel.width / 2, y: m.y - ShelfPanel.collapsedHeight + 40)
    }

    /// Ablage aus dem Verlauf als neue schwebende Ablage zurückholen.
    func restore(_ entry: HistoryStore.Entry, at mouse: CGPoint) {
        open(Shelf(bookmarks: entry.bookmarks, name: entry.name, pinned: entry.pinned ?? false), origin: Self.origin(forMouse: mouse))
        HistoryStore.shared.remove(entry.id, deleteFiles: false)
        save()
    }

    private func open(_ shelf: Shelf, origin: CGPoint?) {
        let spot = origin ?? defaultOrigin()
        lastActive = shelf.id
        shelf.onChange = { [weak self, id = shelf.id] in self?.lastActive = id; self?.saveSoon() }
        shelf.onEmpty = { [weak self, id = shelf.id] in self?.close(id) }
        let panel = ShelfPanel(shelf: shelf, origin: spot)
        panels[shelf.id] = panel
        #if DEBUG
        if debugShelfSnapshot != nil {  // unsichtbar und außerhalb des Bildschirms, ohne Pop-Animation (blendet ein)
            ([panel] + (panel.childWindows ?? [])).forEach { $0.alphaValue = 0; $0.ignoresMouseEvents = true }
            panel.setFrameOrigin(CGPoint(x: -20_000, y: -20_000))
            panel.orderFrontRegardless()
            shelf.appeared = true
            GlassKit.retintSoon(panel.contentView)
            return
        }
        #endif
        panel.orderFrontRegardless()
        panel.popIn()
        shelf.armIdleClose()
        if origin == nil { save() }
    }

    private func defaultOrigin() -> CGPoint {
        let vf = (NSScreen.main ?? NSScreen.screens[0]).visibleFrame
        let n = CGFloat(panels.count % 8) * 24
        return CGPoint(x: vf.maxX - ShelfPanel.width - 20 - n, y: vf.maxY - ShelfPanel.collapsedHeight - 20 - n)
    }

    func close(_ id: UUID) {
        guard let panel = panels.removeValue(forKey: id) else { return }
        if lastActive == id { lastActive = panels.keys.first }
        let archived = HistoryStore.shared.add(panel.shelf.items, name: panel.shelf.name, pinned: panel.shelf.pinned)
        save()
        panel.animateOut { panel.shelf.discard(keepItems: archived); panel.close() }
    }

    var bookmarkCount: Int { panels.values.reduce(0) { $0 + $1.shelf.bookmarkCount } }

    /// Einstellung „Vorschläge beim Ablegen“ ausgeschaltet.
    func clearSuggestions() { panels.values.forEach { $0.shelf.clearSuggestions() } }

    func resetBookmarks() { panels.values.forEach { $0.shelf.forgetBookmarks() }; save() }

    /// Ziel für Ergebnisse aus eigenen Fenstern: `shelf`, solange sie offen ist, sonst die aktive, sonst eine neue.
    func target(for shelf: Shelf) -> Shelf {
        if panels[shelf.id] != nil { return shelf }
        if activeShelf == nil { newShelf() }
        return activeShelf ?? shelf
    }

    var activeShelf: Shelf? { lastActive.flatMap { panels[$0]?.shelf } ?? panels.values.first?.shelf }

    func purgeOrphans() { panels.values.forEach { $0.shelf.purgeOrphans() } }

    /// Beim Start und danach stündlich prüfen, ob das tägliche Aufräumen fällig ist.
    func startDailyCacheCleanup() {
        Task { while true { cleanCacheIfDue(); try? await Task.sleep(for: .seconds(3600)) } }
    }

    /// Höchstens alle 24 h (Zeitpunkt in UserDefaults): Cache-Einträge löschen, die älter als 24 h sind und in keiner
    /// offenen Ablage liegen. Der Verlauf verliert dabei Cache-Dateien, leere Verlaufseinträge verschwinden.
    /// Originale liegen nie im Cache und bleiben unberührt.
    func cleanCacheIfDue(now: Date = Date()) {
        let d = UserDefaults.standard, key = "lastCacheCleanup", day: TimeInterval = 86_400
        if let last = d.object(forKey: key) as? Date, (0..<day).contains(now.timeIntervalSince(last)) { return }
        // Wie in restore(): eine unlesbare oder gesicherte shelves.json kann offene Ablagen mit Cache-Dateien enthalten.
        guard canSave, !PersistedList.hasBackup(of: file) else { return }
        // ponytail: löscht auf dem Main-Thread, damit keine Datei zwischen Keep-Liste und Löschen in eine Ablage wandert;
        // bei sehr großem Cache kurz spürbar – dann im Hintergrund löschen und Wiederherstellen solange sperren.
        Shelf.cleanCache(keeping: panels.values.flatMap { $0.shelf.heldURLs }, before: now.addingTimeInterval(-day))
        HistoryStore.shared.dropMissingCacheFiles()
        d.set(now, forKey: key)
    }

    private var saveQueued = false

    /// Schreibt am Ende dieses Main-Durchlaufs: 50 abgelegte Dateien (50 × `add`) schreiben `shelves.json` einmal statt
    /// 50-mal. Beim Beenden schreibt `applicationWillTerminate` direkt per `save()`.
    func saveSoon() {
        guard !saveQueued else { return }
        saveQueued = true
        DispatchQueue.main.async { self.saveQueued = false; self.save() }
    }

    func save() {
        guard canSave else { return }
        let records = panels.values.map { ShelfRecord($0.shelf, origin: $0.restingOrigin) }
        if let data = try? ShelfRecord.encode(records) { try? data.write(to: file, options: .atomic) }
    }
}
