import AppKit
import Combine
import Quartz
import SwiftUI

/// Verschiebt das Fenster per `performDrag` (SwiftUI-Inhalt schluckt sonst die Ereignisse).
/// `onPress`: läuft bei jedem Mausdruck auf dieser Fläche (z. B. Auswahl aufheben), ohne das Panel zum Schlüssel zu machen.
struct WindowDragArea: NSViewRepresentable {
    var onPress: (() -> Void)?
    func makeNSView(context: Context) -> WindowDragView { WindowDragView() }
    func updateNSView(_ v: WindowDragView, context: Context) { v.onPress = onPress }
}

/// Griff oben: nur hier reagiert die Maus (Hover-Hervorhebung, Cursor, Ziehen). Der Rest der Ablage bleibt still.
struct DragPill: View {
    @State private var hover = false

    var body: some View {
        Capsule(style: .continuous)
            .fill(Color.primary.opacity(hover ? 0.45 : 0.25))
            .frame(width: 36, height: 5)
            .frame(width: 56, height: 16)
            .contentShape(Rectangle())
            .background(WindowDragArea())
            .onHover { hover = $0 }
            .animation(Motion.snappy, value: hover)
    }
}

final class WindowDragView: NSView {
    var onPress: (() -> Void)?
    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .openHand) }

    override func mouseDown(with event: NSEvent) {
        onPress?()
        NSCursor.closedHand.set()
        window?.performDrag(with: event)  // kehrt laut SDK sofort zurück; das Loslassen erkennt `ShelfPanel.tick`
        window?.invalidateCursorRects(for: self)
    }
}

@MainActor
final class ShelfPanel: NSPanel, NSWindowDelegate, @preconcurrency QLPreviewPanelDataSource, @preconcurrency QLPreviewPanelDelegate {
    static let width: CGFloat = 198  // wie Dropovers kleine Ablage (Bildschirmaufnahme: ≈198×206 pt)
    static let collapsedHeight: CGFloat = 206
    static let detailSize = CGSize(width: 420, height: 360)

    let shelf: Shelf
    private let actions: ActionsPanel
    private var expandSub: AnyCancellable?
    private var tintSub: AnyCancellable?
    private var selectSub: AnyCancellable?
    private var motion: WindowMotion?           // eigene Bewegung läuft; Speichern, Glas und Schatten erst in `rest`
    private var drag: [WindowMotion.Sample]?    // die Maus zieht (oder hält) das Fenster
    private var placing = false                 // `windowDidMove` kommt von `place`, nicht von der Maus
    private var link: CADisplayLink?            // hält das Panel fest, bis `close()`; in Ruhe angehalten
    private var lastTick: CFTimeInterval = 0
    private var resizing: Bool { motion?.resizes == true }

    init(shelf: Shelf, origin: CGPoint) {
        self.shelf = shelf
        actions = ActionsPanel(shelf: shelf)
        super.init(contentRect: NSRect(origin: origin, size: CGSize(width: Self.width, height: Self.collapsedHeight)),
                   styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        level = .floating
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        isMovableByWindowBackground = true
        // Klick/Ziehen macht das Panel nicht zum Schlüsselfenster: Jeder Schlüssel-Wechsel baut auf macOS 26 Glas und
        // Schatten um (anderes Aussehen). Schlüssel wird es nur noch per `makeKey()` (Quick Look) oder für Textfelder.
        becomesKeyOnlyIfNeeded = true
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        delegate = self

        // Ab macOS 26 echtes Liquid Glass (NSGlassEffectView), sonst Effekt-View; Schatten folgt der runden Form.
        let host = NSHostingView(rootView: ShelfView(shelf: shelf) { ShelfManager.shared.close(shelf.id) })
        host.sizingOptions = []  // sonst zwingt die Mindestgröße der Detail-Ansicht das Fenster mitten im Aufklappen auf 420 pt
        contentView = GlassKit.wrap(host, radius: ShelfView.radius)
        GlassKit.retint(contentView)
        // Neu anwenden bei Regler-Änderung und wenn SwiftUI neue Glas-Ebenen anlegt (Kapsel/Knöpfe bei Dateien, Detail-Ansicht).
        tintSub = Publishers.MergeMany(
            NotificationCenter.default.publisher(for: UserDefaults.didChangeNotification).map { _ in () }.eraseToAnyPublisher(),
            shelf.$items.map { _ in () }.eraseToAnyPublisher(), shelf.$expanded.map { _ in () }.eraseToAnyPublisher())
            .sink { [weak self] _ in GlassKit.retintSoon(self?.contentView) }

        actions.anchorWindow = self
        actions.onResize = { [weak self] in self?.layoutActions() }
        clampToScreen()
        actions.setFrame(actionsFrame(for: frame), display: false)
        addChildWindow(actions, ordered: .above)  // Kindfenster: bewegt sich beim Ziehen ohne Nachlauf mit
        refreshGlassShadow()

        // Auswahl ändert sich bei offener Vorschau → Quick Look zeigt die neue Auswahl (Sink läuft vor der Änderung).
        selectSub = shelf.$selection.dropFirst().sink { [weak self] _ in
            DispatchQueue.main.async { self?.reloadQuickLook() }
        }

        expandSub = shelf.$expanded.dropFirst().sink { [weak self] open in
            guard let self else { return }
            if !open { self.shelf.selection.clear() }
            let size = open ? Self.detailSize : CGSize(width: Self.width, height: Self.collapsedHeight)
            // Oberkante und waagrechte Mitte bleiben: wächst nur nach unten und gleichmäßig zu beiden Seiten.
            let old = self.frame
            let f = self.clamped(NSRect(x: old.midX - size.width / 2, y: old.maxY - size.height, width: size.width, height: size.height))
            self.drag = nil
            guard Motion.enabled, self.isVisible else {
                self.motion = nil
                self.place(f)
                self.attachActions()
                return
            }
            // Umkehr mittendrin: Lage und Tempo der laufenden Feder bleiben. Ein Ausgleiten endet dagegen hier.
            var m = self.resizing ? self.motion! : WindowMotion(old)
            m.aim(at: f, with: open ? Motion.Window.expand : Motion.Window.collapse)
            // Während der Animation lösen, sonst verschiebt AppKit das Kindfenster zusätzlich zu `place`.
            self.removeChildWindow(self.actions)
            self.start(m)
        }
    }

    // MARK: Bewegung

    private func start(_ m: WindowMotion) { motion = m; startLink() }

    private func startLink() {
        if link == nil {
            link = displayLink(target: self, selector: #selector(tick(_:)))
            link?.add(to: .main, forMode: .common)
        }
        if link?.isPaused == true || lastTick == 0 { lastTick = CACurrentMediaTime() }
        link?.isPaused = false
    }

    @objc private func tick(_ l: CADisplayLink) {
        let dt = l.targetTimestamp - lastTick
        lastTick = l.targetTimestamp
        if let samples = drag {
            if NSEvent.pressedMouseButtons & 1 == 1 {
                drag = samples.filter { l.timestamp - $0.time <= Motion.Window.throwWindow } + [.init(time: l.timestamp, origin: frame.origin)]
                return
            }
            drag = nil
            clampToScreen(velocity: Motion.enabled ? WindowMotion.throwVelocity(samples, at: l.timestamp) : .zero)
            if motion == nil { rest() }
        } else if var m = motion {
            let running = m.step(dt, animated: Motion.enabled)
            motion = m
            place(m.frame)
            if !running { motion = nil; rest(resized: m.resizes) }
        } else {
            l.isPaused = true
        }
    }

    /// Ablage und Aktionsleiste im selben Durchlauf setzen.
    private func place(_ f: NSRect) {
        placing = true
        if f.size == frame.size { setFrameOrigin(f.origin) } else { setFrame(f, display: true) }
        placing = false
        let a = actionsFrame(for: f)
        if a != actions.frame { actions.setFrame(a, display: true) }
    }

    /// Bewegung oder Ziehen zu Ende: einmal nachholen, was je Bild zu teuer wäre oder flackerte.
    private func rest(resized: Bool = false) {
        link?.isPaused = true
        attachActions()
        if resized { windowDidResize(Notification(name: NSWindow.didResizeNotification)) } else { GlassKit.retintSoon(contentView) }
        ShelfManager.shared.save()
        // Unter der stehenden Maus weggeglitten oder weggeklappt: Darauf, dass AppKit das meldet, nicht verlassen.
        let mouse = NSEvent.mouseLocation
        if !frame.contains(mouse) { shelf.setHover("main", false) }
        if !actions.frame.contains(mouse) { shelf.setHover("actions", false) }
        layoutActions()  // Vorschläge können unterwegs erschienen sein
    }

    private func attachActions() {
        if isVisible, actions.parent == nil { addChildWindow(actions, ordered: .above) }
    }

    /// Ab jetzt führt die Maus; `tick` sammelt Proben und merkt das Loslassen.
    private func beginDrag() {
        guard drag == nil else { return }
        if let m = motion {
            motion = nil
            if m.resizes {  // Größe sofort fertig, sonst zögen Feder und Maus am selben Fenster
                let size = m.restingFrame.size
                place(NSRect(x: frame.midX - size.width / 2, y: frame.maxY - size.height, width: size.width, height: size.height))
                attachActions()
            }
        }
        drag = []
        startLink()
    }

    /// Wo das Fenster zur Ruhe kommt (zum Speichern, auch mitten in der Bewegung).
    var restingOrigin: CGPoint { (motion?.restingFrame ?? frame).origin }

    /// Pop beim Öffnen: Fenster fix, Inhalt federt auf, Panel blendet ein.
    func popIn() {
        FunEffects.onPop(screen: screen)
        guard Motion.userOn else { shelf.appeared = true; DispatchQueue.main.async { GlassKit.retint(self.contentView) }; return }
        alphaValue = 0
        DispatchQueue.main.async {
            withAnimation(Motion.pop) { self.shelf.appeared = true }
            NSAnimationContext.runAnimationGroup { $0.duration = 0.2; $0.timingFunction = Motion.Curve.enter; self.animator().alphaValue = 1 }
            GlassKit.retint(self.contentView)  // Glas-Ebenen gibt es erst auf dem Bildschirm
        }
    }

    /// Kurz schrumpfen + ausblenden, dann `done`.
    func animateOut(_ done: @escaping @MainActor () -> Void) {
        guard Motion.userOn else { done(); return }
        withAnimation(Motion.close) { shelf.closing = true }
        NSAnimationContext.runAnimationGroup({ c in
            c.duration = Motion.Curve.close
            c.timingFunction = Motion.Curve.exit
            self.animator().alphaValue = 0
            self.actions.animator().alphaValue = 0
        }, completionHandler: { MainActor.assumeIsolated { done() } })
    }

    /// Aktionsleiste: schmaler Streifen direkt unter der Ablage, mit Vorschlägen eine Zeile höher und breiter.
    private func actionsFrame(for f: NSRect) -> NSRect {
        Self.actionsFrame(for: f, area: actions.area, chips: actions.chipsWidth, in: Self.visibleFrame(for: f))
    }

    /// `chips`: Breite der Vorschläge; nur sie rücken am Bildschirmrand nach innen (nil = immer mittig).
    static func actionsFrame(for f: NSRect, area: CGSize, chips: CGFloat?, in vf: NSRect) -> NSRect {
        let mid = chips.map { min(max(f.midX, vf.minX + $0 / 2), vf.maxX - $0 / 2) } ?? f.midX
        return NSRect(x: mid - area.width / 2, y: f.minY - area.height - 2, width: area.width, height: area.height)
    }

    /// Vorschläge oder Leiste darunter sind erschienen/verschwunden. Die Ablage rückt nur hoch, wenn die zweite Zeile
    /// sonst unten aus dem Bildschirm ragte, und nicht, während die Maus sie gerade zieht (danach greift `tick`).
    private func layoutActions() {
        guard motion == nil else { return }  // `place` führt die Leiste mit, `rest` ruft erneut auf
        if actions.chipsWidth != nil, NSEvent.pressedMouseButtons == 0 { clampToScreen() }
        actions.setFrame(actionsFrame(for: frame), display: true)
    }

    /// Bildschirm mit dem größten Anteil an `f`.
    private static func visibleFrame(for f: NSRect) -> NSRect {
        func share(_ s: NSScreen) -> CGFloat { let r = s.frame.intersection(f); return r.width * r.height }
        let best = NSScreen.screens.max { share($0) < share($1) }
        return (best.flatMap { share($0) > 0 ? $0 : nil } ?? NSScreen.main ?? NSScreen.screens[0]).visibleFrame
    }

    /// Wo die Ablage liegen darf: sichtbarer Bildschirm ohne den Platz für Aktionsleiste und Vorschläge darunter.
    private func area(for f: NSRect) -> NSRect {
        var a = Self.visibleFrame(for: f)
        let below = ActionsPanel.size.height + 2 + (actions.chipsWidth == nil ? 0 : ActionsPanel.rowHeight)
        a.origin.y += below
        a.size.height -= below
        return a
    }

    private func clamped(_ f: NSRect) -> NSRect {
        #if DEBUG
        if debugShelfSnapshot != nil { return f }  // nie auf den Bildschirm holen
        #endif
        return WindowMotion.clamp(f, in: area(for: f))
    }

    /// Zurück in den sichtbaren Bereich, sichtbar federnd; mit `velocity` (Wurf) vorher ausgleiten.
    private func clampToScreen(velocity: CGVector = .zero) {
        let f = clamped(frame)
        // Unter 1 pt nichts tun: Das kann auch nur die Rundung in `WindowMotion.frame` sein.
        guard velocity != .zero || max(abs(f.minX - frame.minX), abs(f.minY - frame.minY)) >= 1 else { return }
        guard Motion.enabled, isVisible else { place(f); return }
        var m = WindowMotion(frame)
        m.glide(velocity, in: area(for: frame))
        start(m)
    }

    // Quick Look (Leertaste): Panel darf Taste werden, ohne die App zu aktivieren.
    override var canBecomeKey: Bool { true }

    /// Panel zur Ablage zum Schlüsselfenster machen (Auswahl, Umbenennen) – nicht beim Verschieben über freies Glas.
    static func focus(_ shelf: Shelf) { panel(of: shelf)?.makeKey() }

    /// Nach einer neuen Glas-Ebene, die weder Einträge noch Auf-/Zuklappen auslösen (Namenskapsel bei Pin und Umbenennen).
    static func retint(_ shelf: Shelf) { GlassKit.retintSoon(panel(of: shelf)?.contentView) }

    private static func panel(of shelf: Shelf) -> NSWindow? {
        NSApp.windows.first { ($0 as? ShelfPanel)?.shelf === shelf }
    }

    /// Quick Look zeigt die markierten Dateien, ohne Auswahl alle.
    private var previewURLs: [URL] {
        let sel = shelf.items.filter { shelf.selection.ids.contains($0.id) }
        return (sel.isEmpty ? shelf.items : sel).map(\.url)
    }

    func toggleQuickLook() {
        guard let ql = QLPreviewPanel.shared() else { return }
        if QLPreviewPanel.sharedPreviewPanelExists() && ql.isVisible { ql.orderOut(nil); return }
        guard !shelf.items.isEmpty else { return }
        makeKey()
        ql.makeKeyAndOrderFront(nil)
    }

    private func reloadQuickLook() {
        guard QLPreviewPanel.sharedPreviewPanelExists(), let ql = QLPreviewPanel.shared(), ql.isVisible, ql.dataSource === self else { return }
        ql.reloadData()
    }

    override func keyDown(with event: NSEvent) {
        switch event.keyCode {
        case 49: toggleQuickLook()                                   // Leertaste
        case 53: shelf.selection.clear()                             // Esc
        case 123, 126: if shelf.expanded { shelf.selection.step(-1) } // ← ↑
        case 124, 125: if shelf.expanded { shelf.selection.step(1) }  // → ↓
        default:  // 1–3: Vorschlag ausführen
            let mods = event.modifierFlags.intersection([.command, .control, .option])
            guard mods.isEmpty, !event.isARepeat, let n = Int(event.charactersIgnoringModifiers ?? ""),
                  shelf.suggestions.indices.contains(n - 1) else { return super.keyDown(with: event) }
            shelf.accept(shelf.suggestions[n - 1])
        }
    }

    // Vermutung: Beim Schlüssel-Wechsel legt macOS 26 neue Glas-Ebenen an; wie beim Verschieben die eigenen Werte nachziehen.
    func windowDidBecomeKey(_ notification: Notification) { GlassKit.retintSoon(contentView) }
    func windowDidResignKey(_ notification: Notification) { GlassKit.retintSoon(contentView) }

    override func acceptsPreviewPanelControl(_ panel: QLPreviewPanel!) -> Bool { true }
    override func beginPreviewPanelControl(_ panel: QLPreviewPanel!) { panel.dataSource = self; panel.delegate = self }
    override func endPreviewPanelControl(_ panel: QLPreviewPanel!) {
        if panel.dataSource === self { panel.dataSource = nil; panel.delegate = nil }
    }

    override func close() {
        link?.invalidate()  // gibt das Panel frei
        link = nil
        motion = nil
        drag = nil
        actions.close()
        super.close()
    }

    override func sendEvent(_ event: NSEvent) {
        if event.type == .leftMouseDown {
            ShelfManager.shared.lastActive = shelf.id
            if motion != nil, !resizing { beginDrag() }  // Anfassen hält ein Ausgleiten sofort an
        }
        super.sendEvent(event)
    }

    func windowDidMove(_ notification: Notification) {
        // Beide Wege (Griff per `performDrag`, Fensterhintergrund) landen hier; Aktionsleiste folgt als Kindfenster.
        if !placing, NSEvent.pressedMouseButtons & 1 == 1 { beginDrag() }
        guard motion == nil else { return }
        if drag == nil { ShelfManager.shared.save() }  // beim Ziehen erst nach dem Loslassen
        // Beim Verschieben (`performDrag`, Schlüsselfenster per Klick) baut das System sein Glas um; neue Filter fängt
        // `BackdropPatch` ab, falls dabei eine neue Glas-Ebene entsteht, bekommt sie hier ihre Werte (sonst nur Lesen).
        GlassKit.retintSoon(contentView)
    }


    func windowDidResize(_ notification: Notification) {
        guard !resizing else { return }
        invalidateShadow()
        GlassKit.retint(contentView)
    }

    /// Form für den Fensterschatten. Ohne sie zeichnet macOS 26+ beim Schlüsselfenster (Klick, Quick Look) einen
    /// eckigen Schatten samt Kante um das ganze Fenster – der „Kasten“ hinter der runden Ablage.
    /// Private AppKit-Methode (wie bei NSVisualEffectView.maskImage); wird nur aufgerufen, nie vorausgesetzt.
    @objc func _cornerMask() -> NSImage? { Self.cornerMask }

    private static let cornerMask: NSImage = {
        // Kontinuierliche Ecke wie das Glas; ihr Übergang reicht ~1,53·r weit, daher Kappen 1,6·r (Mitte bleibt gerade).
        let r = ShelfView.radius, cap = (r * 1.6).rounded(.up), d = cap * 2 + 1
        let img = NSImage(size: NSSize(width: d, height: d), flipped: false) { rect in
            guard let c = NSGraphicsContext.current?.cgContext else { return false }
            c.addPath(CGPath.continuous(rect, radius: r)); c.fillPath()
            return true
        }
        img.capInsets = NSEdgeInsets(top: cap, left: cap, bottom: cap, right: cap)
        img.resizingMode = .stretch
        return img
    }()

    func numberOfPreviewItems(in panel: QLPreviewPanel!) -> Int { previewURLs.count }
    func previewPanel(_ panel: QLPreviewPanel!, previewItemAt index: Int) -> QLPreviewItem! {
        let urls = previewURLs
        return urls.indices.contains(index) ? urls[index] as NSURL : nil
    }
}
