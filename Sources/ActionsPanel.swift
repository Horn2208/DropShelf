import AppKit
import Combine
import SwiftUI

/// Eigenes kleines Fenster unter der Ablage: Glas nur hinter den Knöpfen, der Rest bleibt durchsichtig.
/// Vorschläge stehen direkt unter der Ablage, die Aktionsleiste rückt dann eine Zeile tiefer.
@MainActor
final class ActionsPanel: NSPanel {
    static let size = CGSize(width: 240, height: 44)
    static let rowHeight: CGFloat = 36  // Zeile der Vorschläge
    weak var anchorWindow: NSWindow?
    /// Gewünschte Fenstergröße hat sich geändert; `ShelfPanel` setzt den Rahmen.
    var onResize: (() -> Void)?
    /// Fenster nur so groß wie das Sichtbare: Daneben gehen Klicks durch. Ohne Vorschläge immer `size`.
    private(set) var area = ActionsPanel.size
    /// Breite der Vorschläge, nil = keine.
    var chipsWidth: CGFloat? { shelf?.suggestions.isEmpty == false ? rowWidth : nil }
    private var rowWidth: CGFloat = ActionsPanel.size.width
    private weak var shelf: Shelf?
    private var sub: AnyCancellable?

    init(shelf: Shelf) {
        self.shelf = shelf
        super.init(contentRect: NSRect(origin: .zero, size: Self.size),
                   styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        level = .floating
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        ignoresMouseEvents = true
        let host = NSHostingView(rootView: ActionsView(shelf: shelf, anchor: { [weak self] in self?.contentView }) { [weak self] w in
            self?.rowWidth = (w / 2).rounded(.up) * 2  // gerade: mittig auf ganzen Punkten
            self?.refreshArea()
            GlassKit.retintSoon(self?.contentView)
        })
        host.sizingOptions = []  // Rahmen bestimmt nur `area`, nicht die Mindestgröße des Inhalts
        host.frame = NSRect(origin: .zero, size: Self.size)
        contentView = host
        // Unsichtbar = Klicks gehen durch.
        // Erst im nächsten Durchlauf lesen: `@Published` meldet vor dem Setzen.
        sub = shelf.$hovering.combineLatest(shelf.$items, shelf.$dropping, shelf.$suggestions).sink { [weak self, weak shelf] _, _, _, _ in
            DispatchQueue.main.async {
                if let shelf { self?.ignoresMouseEvents = !shelf.showsActions && shelf.suggestions.isEmpty }
                self?.refreshArea()
            }
            GlassKit.retintSoon(self?.contentView)  // neue Glas-Knöpfe: gleich klar wie die Ablage
        }
    }

    private var wantedArea: CGSize {
        guard let shelf, let chips = chipsWidth else { return Self.size }
        return shelf.showsActions ? CGSize(width: max(Self.size.width, chips), height: Self.rowHeight + Self.size.height)
            : CGSize(width: chips, height: Self.rowHeight)
    }

    /// Größer sofort, kleiner erst nach dem Ausblenden (sonst schneidet das Fenster die Knöpfe ab).
    private func refreshArea() {
        let want = wantedArea
        guard want != area else { return }
        area = CGSize(width: max(area.width, want.width), height: max(area.height, want.height))
        onResize?()
        guard area != want else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self] in
            guard let self, self.area != self.wantedArea else { return }
            self.area = self.wantedArea
            self.onResize?()
        }
    }
}

private struct ActionsView: View {
    @ObservedObject var shelf: Shelf
    @ObservedObject private var prefs = ActionPrefs.shared
    let anchor: () -> NSView?
    let rowWidth: (CGFloat) -> Void
    @State private var settling = false  // Leiste rückt gerade hoch: Doppelklick auf einen Vorschlag darf sie nicht treffen
    @Namespace private var ns
    @State private var target: ShelfAction?  // Knopf, über dem gerade eine Datei schwebt
    @State private var rowTargeted = false  // Drag über der Leiste (zwischen den Knöpfen): Leiste bleibt offen
    private var visible: Bool { shelf.showsActions }
    private var shown: [ShelfAction] { Array(prefs.enabled.prefix(ActionPrefs.maxActive)) }

    var body: some View {
        VStack(spacing: 0) {
            if !shelf.suggestions.isEmpty {
                Suggestion.Row(shelf: shelf)
                    .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { rowWidth($0) }
                    .frame(height: ActionsPanel.rowHeight)
                    .transition(.opacity)
            }
            bar.allowsHitTesting(!settling)
                .frame(width: ActionsPanel.size.width, height: ActionsPanel.size.height)
        }
        .animation(shelf.suggestions.isEmpty ? Motion.close : Motion.pop, value: shelf.suggestions)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .contentShape(Rectangle())
        .onHover { shelf.setHover("actions", $0) }
        .onDrop(of: [.fileURL, .image, .plainText, .url], isTargeted: $rowTargeted) { _ in false }
        .onChange(of: rowTargeted) { shelf.setHover("droprow", $0) }
        .onChange(of: shelf.suggestions.isEmpty) { _, empty in
            settling = empty
            if empty { DispatchQueue.main.asyncAfter(deadline: .now() + NSEvent.doubleClickInterval) { settling = false } }
        }
    }

    private var bar: some View {
        let urls = shelf.items.map(\.url)
        return GlassGroup(spacing: 14) {
            HStack(spacing: 10) {
                // Ab macOS 26 fließen die Glas-Knöpfe beim Erscheinen ineinander (Morph über glassEffectID).
                if visible || !GlassKit.liquid {
                    ForEach(Array(shown.enumerated()), id: \.element) { i, a in
                        // Beim Drag zählt, was gezogen wird (Dienst wird beim Ablegen geprüft), nicht der Ablage-Inhalt.
                        let ok = shelf.dropping && a.acceptsDrop || a.canPerform(a.usesSelection ? shelf.actionTargets : urls)
                        button(a, ok: ok).opacity(GlassKit.liquid ? (ok ? 1 : 0.35) : (visible ? (ok ? 1 : 0.35) : 0))
                            .scaleEffect(GlassKit.liquid ? 1 : Motion.scale(0.5, on: visible))
                            .animation(Motion.pop.map { $0.delay(Double(i) * 0.03) }, value: visible)
                    }
                }
            }
            .animation(visible ? Motion.pop : Motion.close, value: visible)  // ausblenden schneller als einblenden
            .animation(Motion.smooth, value: shown)
        }
    }

    @ViewBuilder private func button(_ a: ShelfAction, ok: Bool) -> some View {
        let on = target == a
        let b = GlassCircleButton(symbol: a.symbol, size: 34, help: a.help) { a.run(shelf: shelf, anchor: anchor()) }.disabled(!ok)
            .overlay(Circle().strokeBorder(Color.accentColor, lineWidth: 2.5).opacity(on ? 1 : 0).allowsHitTesting(false))
            .scaleEffect(on && Motion.enabled ? 1.15 : 1)
            .animation(Motion.snappy, value: on)
            .onDrop(of: [.fileURL, .image, .plainText, .url], delegate: ButtonDrop(
                ok: ok && a.acceptsDrop, shelf: shelf,
                enter: { target = a; shelf.setHover("dropbtn", true) },
                exit: { if target == a { target = nil }; shelf.setHover("dropbtn", false) },
                perform: { a.drop($0, shelf: shelf, anchor: anchor()) }))
        if #available(macOS 26, *) { b.glassEffectID(a.rawValue, in: ns) } else { b }
    }
}

/// Drop auf einen Aktionsknopf: Kopieren-Cursor nur, wenn der Dienst verfügbar ist; sonst abgelehnt.
private struct ButtonDrop: DropDelegate {
    let ok: Bool
    let shelf: Shelf
    let enter: () -> Void
    let exit: () -> Void
    let perform: ([NSItemProvider]) -> Bool

    func validateDrop(info: DropInfo) -> Bool { ok }
    func dropEntered(info: DropInfo) { if ok { enter() } }
    func dropExited(info: DropInfo) { exit() }
    func dropUpdated(info: DropInfo) -> DropProposal? { DropProposal(operation: ok ? .copy : .forbidden) }
    func performDrop(info: DropInfo) -> Bool {
        exit()
        return perform(info.itemProviders(for: [.fileURL, .image, .plainText, .url]))
    }
}
