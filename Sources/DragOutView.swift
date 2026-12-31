import AppKit
import SwiftUI

/// Transparente Fläche über Stapel/Zeile: Ziehen startet eine Mehrfach-Drag-Session, Klick ruft `onClick`.
struct DragOut: NSViewRepresentable {
    let urls: () -> [URL]
    var onClick: (() -> Void)?
    var onRemove: (() -> Void)?
    var onAirDrop: (() -> Void)?
    var onRestore: (() -> Void)?
    var convertItem: (() -> NSMenuItem?)?
    var editItem: (() -> NSMenuItem?)?
    var unpackItem: (() -> NSMenuItem?)?
    var onZip: (() -> Void)?
    var onDragging: ((Bool) -> Void)?
    var removeTitle = "Entfernen"
    let onMoved: ([URL]) -> Void

    func makeNSView(context: Context) -> DragOutView { DragOutView() }
    func updateNSView(_ v: DragOutView, context: Context) {
        v.urls = urls; v.onClick = onClick; v.onRemove = onRemove; v.onAirDrop = onAirDrop; v.onRestore = onRestore; v.convertItem = convertItem; v.editItem = editItem; v.unpackItem = unpackItem; v.onZip = onZip; v.onDragging = onDragging; v.removeTitle = removeTitle; v.onMoved = onMoved
    }
}

final class DragOutView: NSView, NSDraggingSource {
    var urls: () -> [URL] = { [] }
    var onClick: (() -> Void)?
    var onRemove: (() -> Void)?
    var onAirDrop: (() -> Void)?
    var onRestore: (() -> Void)?
    var convertItem: (() -> NSMenuItem?)?
    var editItem: (() -> NSMenuItem?)?
    var unpackItem: (() -> NSMenuItem?)?
    var onZip: (() -> Void)?
    var onDragging: ((Bool) -> Void)?
    var removeTitle = "Entfernen"
    var onMoved: ([URL]) -> Void = { _ in }
    private var downPoint: NSPoint?
    private var dragURLs: [URL] = []
    private var accessed: [URL] = []
    private var keepCopy = false

    override func mouseDown(with event: NSEvent) { downPoint = event.locationInWindow }

    override func mouseUp(with event: NSEvent) {
        if downPoint != nil { onClick?() }
        downPoint = nil
    }

    override func mouseDragged(with event: NSEvent) {
        guard let start = downPoint,
              hypot(event.locationInWindow.x - start.x, event.locationInWindow.y - start.y) > 4 else { return }
        downPoint = nil
        dragURLs = urls()
        guard !dragURLs.isEmpty else { return }
        keepCopy = NSEvent.modifierFlags.contains(.option)
        accessed = dragURLs.filter { $0.startAccessingSecurityScopedResource() }
        let p = convert(start, from: nil)
        let single = dragURLs.count == 1 && onRestore == nil  // mehrere Dateien und der Verlauf: nur die Dateien
        let items = dragURLs.enumerated().map { i, url -> NSDraggingItem in
            let item = NSDraggingItem(pasteboardWriter: single ? Self.writer(for: url) : url as NSURL)
            let icon = NSWorkspace.shared.icon(forFile: url.path)
            icon.size = NSSize(width: 64, height: 64)
            let o = CGFloat(min(i, 4)) * 6
            item.setDraggingFrame(NSRect(x: p.x - 32 + o, y: p.y - 32 - o, width: 64, height: 64), contents: icon)
            return item
        }
        onDragging?(true)
        beginDraggingSession(with: items, event: event, source: self)
    }

    /// Links und eigene Texte bieten hinter der Datei auch Adresse bzw. Text an; alles andere nur die Datei.
    static func writer(for url: URL) -> NSPasteboardWriting {
        let extra = ShelfCard.dragTypes(url)
        return extra.isEmpty ? url as NSURL : FileWriter(url: url as NSURL, extra: extra)
    }

    /// Reicht die Datei-Typen an `NSURL` durch, damit sie erste Wahl und unverändert bleiben (samt Sandbox-Zugriff).
    private final class FileWriter: NSObject, NSPasteboardWriting {
        let url: NSURL
        let extra: [(type: NSPasteboard.PasteboardType, value: String)]
        init(url: NSURL, extra: [(type: NSPasteboard.PasteboardType, value: String)]) { self.url = url; self.extra = extra }

        func writableTypes(for pasteboard: NSPasteboard) -> [NSPasteboard.PasteboardType] {
            url.writableTypes(for: pasteboard) + extra.map(\.type)
        }
        func pasteboardPropertyList(forType type: NSPasteboard.PasteboardType) -> Any? {
            extra.first { $0.type == type }?.value ?? url.pasteboardPropertyList(forType: type)
        }
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        let m = NSMenu()
        let zip = onZip.map { _ in NSMenuItem(title: "Als ZIP komprimieren", action: #selector(zipUp), keyEquivalent: "") }
        zip?.target = self
        // Ohne onRemove (kleine Ablage): nur „Umwandeln in“, „Bearbeiten“, „Entpacken“, „Als ZIP“; passt nichts davon, kein Menü.
        guard onRemove != nil else {
            for case let i? in [convertItem?(), editItem?(), unpackItem?(), zip] { m.addItem(i) }
            return m.items.isEmpty ? nil : m
        }
        if onRestore != nil { m.addItem(withTitle: "Wiederherstellen", action: #selector(restore), keyEquivalent: "").target = self }
        if onAirDrop != nil {
            let i = m.addItem(withTitle: "Per AirDrop senden", action: #selector(airDrop), keyEquivalent: "")
            i.target = self
            i.image = NSImage.privateSymbol("airdrop")
        }
        if let i = convertItem?() { m.addItem(i) }
        m.addItem(withTitle: "Im Finder zeigen", action: #selector(reveal), keyEquivalent: "").target = self
        if let i = editItem?() { m.addItem(i) }
        if let i = unpackItem?() { m.addItem(i) }
        if let zip { m.addItem(zip) }
        m.addItem(withTitle: removeTitle, action: #selector(remove), keyEquivalent: "").target = self
        return m
    }

    @objc private func restore() { onRestore?() }
    @objc private func airDrop() { onAirDrop?() }
    @objc private func zipUp() { onZip?() }
    @objc private func reveal() { NSWorkspace.shared.activateFileViewerSelecting(urls()) }
    @objc private func remove() { onRemove?() }

    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        // Innerhalb der App nur Kopieren: Aktionsknöpfe (Senden) und andere Ablagen.
        context == .outsideApplication ? [.copy, .move, .generic] : [.copy]
    }

    func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
        accessed.forEach { $0.stopAccessingSecurityScopedResource() }
        accessed = []
        onDragging?(false)
        // Mit Wahltaste oder beim Ablegen auf eigene Fenster (Aktionsknöpfe, Ablagen) bleiben die Einträge in der Ablage.
        let own = MainActor.assumeIsolated {
            NSApp.windows.contains { ($0 is ActionsPanel || $0 is ShelfPanel) && $0.isVisible && $0.frame.contains(screenPoint) }
        }
        if operation != [] && !keepCopy && !own { onMoved(dragURLs) }
        dragURLs = []
    }
}
