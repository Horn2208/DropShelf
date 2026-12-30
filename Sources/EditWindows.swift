import AppKit
import AVFoundation
import PDFKit
import SwiftUI

// MARK: - Seiten verwalten

/// Zustand des Seiten-Fensters (ohne Fenster testbar). Geändert wird nur das geladene Dokument, nie die Quelldatei.
@MainActor final class PDFPagesModel: ObservableObject {
    /// Eine Seite in aktueller Reihenfolge; Index = Seitenindex im Dokument.
    struct Page: Identifiable, Equatable { let id: UUID; var rotation: Int }

    let source: URL
    private let doc: PDFDocument
    @Published private(set) var pages: [Page] { didSet { selection.order = pages.map(\.id) } }
    @Published var selection = Selection()
    @Published var message = ""  // Rückmeldung im Fenster („Auszug gespeichert“, Fehler)
    private var saved: [Page]
    private var last: UUID  // zuletzt angeklickte Seite

    init(url: URL) throws {
        guard let doc = PDFDocument(url: url), !doc.isLocked, doc.pageCount > 0 else { throw PDFToolsError.unreadable }
        source = url
        self.doc = doc
        let pages = (0..<doc.pageCount).map { Page(id: UUID(), rotation: doc.page(at: $0)?.rotation ?? 0) }
        self.pages = pages
        saved = pages
        last = pages[0].id
        selection.order = pages.map(\.id)
    }

    /// Ausgewählte Seitenindizes, aufsteigend.
    var selected: [Int] { pages.indices.filter { selection.ids.contains(pages[$0].id) } }
    /// Abweichung vom gespeicherten Stand (zurückgedreht oder zurückgeschoben zählt nicht).
    var isDirty: Bool { pages != saved }
    /// Nie alle Seiten.
    var canDelete: Bool { !selected.isEmpty && selected.count < pages.count }

    func page(at i: Int) -> PDFPage? { doc.page(at: i) }

    /// Index der Seite in der großen Vorschau: die zuletzt angeklickte; ist sie abgewählt, die erste ausgewählte.
    /// Ohne Auswahl bleibt die zuletzt angeklickte stehen (beim Öffnen die erste).
    var preview: Int {
        let i = pages.firstIndex { $0.id == last } ?? 0
        return selection.ids.contains(last) ? i : selected.first ?? i
    }

    func click(_ id: UUID, command: Bool = false, shift: Bool = false) {
        last = id
        selection.click(id, command: command, shift: shift)
    }

    /// Pfeiltasten: Nachbarseite allein auswählen; ohne Auswahl die gezeigte.
    func step(_ d: Int) {
        click(pages[min(max(preview + (selection.ids.isEmpty ? 0 : d), 0), pages.count - 1)].id)
    }

    func rotate(by degrees: Int) {
        for i in selected {
            PDFTools.rotate(page: i, by: degrees, in: doc)
            pages[i].rotation = doc.page(at: i)?.rotation ?? 0
        }
    }

    /// Geht mindestens eine ausgewählte Seite um eins nach vorn (-1) bzw. hinten (1)?
    func canMove(_ d: Int) -> Bool {
        selected.contains { pages.indices.contains($0 + d) && !selection.ids.contains(pages[$0 + d].id) }
    }

    /// Verschiebt jede ausgewählte Seite um eins; ihre Reihenfolge untereinander bleibt, am Rand bleiben sie stehen.
    func move(_ d: Int) {
        for i in d < 0 ? selected : selected.reversed() {
            let j = i + d
            guard pages.indices.contains(j), !selection.ids.contains(pages[j].id),
                  PDFTools.move(from: i, to: j, in: doc) else { continue }
            pages.swapAt(i, j)
        }
    }

    func delete() {
        guard canDelete else { return }
        let gone = IndexSet(selected)
        PDFTools.delete(pages: gone, in: doc)
        let rest = pages.enumerated().filter { !gone.contains($0.offset) }.map(\.element)
        last = rest[min(gone.first ?? 0, rest.count - 1)].id  // Vorschau: die nachgerückte Seite
        pages = rest
    }

    // ponytail: Schreiben läuft auf dem Hauptthread (PDFDocument ist nicht Sendable); bei sehr großen PDFs hakt kurz das Fenster.
    /// Ausgewählte Seiten (mit den aktuellen Änderungen) als eigene PDF.
    func extract(cacheDir: URL = Shelf.cacheDir) throws -> FileOutput.Placement {
        try PDFTools.save(PDFTools.extract(pages: selected, from: doc), for: source, suffix: "Auszug", cacheDir: cacheDir)
    }

    func save(cacheDir: URL = Shelf.cacheDir) throws -> FileOutput.Placement {
        let p = try PDFTools.save(doc, for: source, cacheDir: cacheDir)
        saved = pages
        return p
    }
}

private struct PagesView: View {
    @ObservedObject var model: PDFPagesModel
    let extract: () -> Void
    let save: () -> Void
    let cancel: () -> Void
    @FocusState private var focused: Bool

    var body: some View {
        VStack(spacing: 12) {
            HStack(spacing: 12) {
                thumbnails
                PagePreview(model: model, page: model.pages[model.preview], number: model.preview + 1)
                    .overlay(alignment: .bottom) { tools.padding(.bottom, 14) }
            }
            EditorFooter(hint: "\(model.selected.count) von \(model.pages.count) Seiten ausgewählt"
                            + (model.message.isEmpty ? "" : " · " + model.message)) {
                Button("Abbrechen", action: cancel).keyboardShortcut(.cancelAction).buttonStyle(BarButtonStyle(kind: .quiet))
                Button("Speichern", action: save).keyboardShortcut(.defaultAction).buttonStyle(BarButtonStyle(kind: .primary))
                    .disabled(!model.isDirty)
            }
        }
        .padding(14)
    }

    private var thumbnails: some View {
        ScrollViewReader { proxy in
            GeometryReader { g in
                ScrollView {
                    LazyVStack(spacing: 6) {
                        ForEach(Array(model.pages.enumerated()), id: \.element.id) { i, p in
                            PageCell(model: model, page: p, number: i + 1)
                        }
                    }
                    .padding(8)
                    .frame(minHeight: g.size.height, alignment: .top)  // auch die freie Fläche darunter hebt die Auswahl auf
                    .background(Color.clear.contentShape(Rectangle()).onTapGesture { model.selection.clear() })
                }
            }
            .focusable(interactions: .edit)
            .focused($focused)
            .focusEffectDisabled()
            .onDeleteCommand { model.delete() }
            .onMoveCommand { d in
                guard d == .up || d == .down else { return }
                model.step(d == .up ? -1 : 1)
                proxy.scrollTo(model.pages[model.preview].id)
            }
        }
        .frame(width: 128)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(NordicCobalt.well))
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .onAppear { focused = true }
    }

    private var tools: some View {
        let none = model.selected.isEmpty
        return HStack(spacing: 6) {
            tool("rotate.left", "Links drehen") { model.rotate(by: -90) }.disabled(none)
            tool("rotate.right", "Rechts drehen") { model.rotate(by: 90) }.disabled(none)
            BarDivider()
            tool("arrow.up", "Nach vorn") { model.move(-1) }.disabled(!model.canMove(-1))
            tool("arrow.down", "Nach hinten") { model.move(1) }.disabled(!model.canMove(1))
            BarDivider()
            tool("rectangle.portrait.and.arrow.right", "Auswahl extrahieren", extract).disabled(none)
            tool("trash", "Löschen") { model.delete() }.keyboardShortcut(.delete, modifiers: []).disabled(!model.canDelete)
        }
        .glassCapsule()
    }

    private func tool(_ symbol: String, _ title: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) { Image(systemName: symbol) }
            .buttonStyle(BarButtonStyle(kind: .icon)).help(title).accessibilityLabel(title)
    }
}

/// Große Vorschau einer Seite; das alte Bild bleibt stehen, bis das neue da ist.
private struct PagePreview: View {
    let model: PDFPagesModel
    let page: PDFPagesModel.Page
    let number: Int
    @State private var image: NSImage?

    var body: some View {
        ZStack {  // auch ohne Bild da: sonst liefe `.task` nie
            if let image { Image(nsImage: image).resizable().scaledToFit().shadow(color: .black.opacity(0.25), radius: 4, y: 1) }
        }
        .editorWell()
        .accessibilityElement()
        .accessibilityLabel("Vorschau von Seite \(number)")
        .accessibilityAddTraits(.isImage)
        // ponytail: rendert wie die Miniaturen auf dem Hauptthread; bei sehr aufwendigen Seiten hakt kurz das Fenster.
        .task(id: page) { image = model.page(at: number - 1)?.thumbnail(of: CGSize(width: 1400, height: 1400), for: .mediaBox) }
    }
}

private struct PageCell: View {
    @ObservedObject var model: PDFPagesModel
    let page: PDFPagesModel.Page
    let number: Int
    @State private var image: NSImage?

    var body: some View {
        let selected = model.selection.ids.contains(page.id)
        VStack(spacing: 4) {
            ZStack {
                if let image { Image(nsImage: image).resizable().scaledToFit().shadow(color: .black.opacity(0.25), radius: 2) }
            }
            .frame(width: 88, height: 104)
            Text("\(number)").font(.system(size: 11)).monospacedDigit()
                .padding(.horizontal, 7).padding(.vertical, 1)
                .foregroundStyle(selected ? Color.white : NordicCobalt.textPrimary)
                .background(Capsule(style: .continuous).fill(selected ? NordicCobalt.accentPill : .clear))
        }
        .padding(8)
        .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(selected ? NordicCobalt.accent : .clear, lineWidth: 2))
        .contentShape(Rectangle())
        .onTapGesture {
            let m = NSEvent.modifierFlags
            model.click(page.id, command: m.contains(.command), shift: m.contains(.shift))
        }
        .accessibilityElement()
        .accessibilityLabel("Seite \(number)")
        .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
        // ponytail: Miniatur wird beim Erscheinen auf dem Hauptthread gerendert; Zwischenspeicher, falls Scrollen hakt.
        .task(id: page.rotation) { image = model.page(at: number - 1)?.thumbnail(of: CGSize(width: 220, height: 280), for: .mediaBox) }
    }
}

// MARK: - Kürzen

/// Ablauf des Kürzen-Fensters: Genau eine Reaktion der `TrimView` zählt, danach schließt das Fenster.
@MainActor final class TrimSession {
    private let start: (CMTimeRange) -> Void
    private let report: (String) -> Void
    private let close: () -> Void
    private var finished = false

    init(start: @escaping (CMTimeRange) -> Void, report: @escaping (String) -> Void, close: @escaping () -> Void) {
        self.start = start; self.report = report; self.close = close
    }

    func trim(_ range: CMTimeRange) { finish { start(range) } }
    func cancel() { finish {} }
    func fail(_ message: String) { finish { report(message) } }

    private func finish(_ action: () -> Void) {
        guard !finished else { return }
        finished = true
        action()
        close()
    }
}

// MARK: - Fenster

/// Eigenes Fenster je Datei und Werkzeug (Muster `SettingsOpener`). Hält den Dateizugriff, solange es offen ist,
/// und baut beim Schließen View (samt Player) ab.
@MainActor final class EditWindow: NSObject, NSWindowDelegate {
    enum Tool: String { case pages, trim, image, text, invoice, link }
    private static var open: [String: EditWindow] = [:]

    /// Ablage, in die Ergebnisse kommen (die, aus der zuletzt geöffnet wurde; ist sie zu, siehe `ShelfManager.target`).
    private var shelf: Shelf
    private let url: URL
    private let key: String
    private let scoped: Bool
    private var window: NSWindow?
    private var host: NSHostingController<AnyView>?
    private var shouldClose: () -> Bool = { true }
    private var isPrivate = false  // Rechnung: kein Verlauf der Zwischenablage, keine Wiederherstellung

    private init(url: URL, key: String, shelf: Shelf) {
        self.url = url; self.key = key; self.shelf = shelf
        scoped = url.startAccessingSecurityScopedResource()
    }

    static func openPages(_ url: URL, shelf: Shelf) {
        show(.pages, url, shelf, size: NSSize(width: 780, height: 600), min: NSSize(width: 600, height: 400)) { w in
            let model = try PDFPagesModel(url: url)
            w.shouldClose = { !model.isDirty || confirmDiscard("Die geänderten Seiten sind noch nicht gespeichert.") }
            return AnyView(PagesView(model: model, extract: { [weak w] in
                do {
                    let p = try model.extract()
                    w?.deliver(.init(p, for: url))
                    model.message = "Auszug gespeichert: \(p.url.lastPathComponent)"
                } catch { model.message = "Extrahieren fehlgeschlagen: \(error.localizedDescription)" }
            }, save: { [weak w] in
                do {
                    w?.deliver(.init(try model.save(), for: url))
                    w?.window?.close()
                } catch { model.message = "Speichern fehlgeschlagen: \(error.localizedDescription)" }
            }, cancel: { [weak w] in w?.window?.performClose(nil) }))
        }
    }

    static func openTrim(_ url: URL, shelf: Shelf) {
        show(.trim, url, shelf, size: NSSize(width: 860, height: 580), min: NSSize(width: 620, height: 430)) { w in
            let session = TrimSession(start: { [weak w] range in
                guard let w else { return }
                let started = ConvertJobs.shared.run([url], shelf: ShelfManager.shared.target(for: w.shelf),
                                                     failure: "Kürzen fehlgeschlagen") { try await EditMenu.trimJob(url, range: range) }
                if !started { alert("„\(url.lastPathComponent)“ wird gerade bearbeitet. Bitte danach erneut kürzen.") }
            }, report: { alert($0) }, close: { [weak w] in w?.window?.close() })
            return AnyView(TrimView(model: TrimModel(url: url), session: session))
        }
    }

    static func openImage(_ url: URL, shelf: Shelf) {
        show(.image, url, shelf, size: NSSize(width: 780, height: 560), min: NSSize(width: 580, height: 400)) { w in
            let model = ImageEditModel(url: url)
            return AnyView(ImageEditView(model: model, save: { [weak w] in
                do {
                    w?.deliver(try model.save())
                    w?.window?.close()
                } catch { model.message = "Speichern fehlgeschlagen: \(error.localizedDescription)" }
            }, cancel: { [weak w] in w?.window?.close() }))
        }
    }

    static func openText(_ url: URL, shelf: Shelf) {
        show(.text, url, shelf, size: NSSize(width: 820, height: 520), min: NSSize(width: 620, height: 380)) { w in
            let model = TextWindowModel(url: url)
            w.shouldClose = { !model.isDirty || confirmDiscard("Der geänderte Text ist noch nicht als Datei gespeichert.") }
            return AnyView(TextWindowView(model: model, save: { [weak w] in
                guard let file = model.save() else { return }
                w?.deliver(.init(add: [file]))
                w?.window?.close()
            }, close: { [weak w] in w?.window?.performClose(nil) }))
        }
    }

    /// Nichts davon verlässt das Fenster außer über „Code kopieren“; Schließen fragt nie.
    static func openInvoice(_ url: URL, shelf: Shelf) {
        show(.invoice, url, shelf, size: NSSize(width: 900, height: 680), min: NSSize(width: 720, height: 640)) { w in
            w.isPrivate = true
            return AnyView(InvoiceWindowView(model: InvoiceModel(url: url), close: { [weak w] in w?.window?.performClose(nil) }))
        }
    }

    static func openLink(_ url: URL, shelf: Shelf) {
        show(.link, url, shelf, size: NSSize(width: 420, height: 520), min: NSSize(width: 360, height: 440)) { w in
            guard let link = WebLink.read(url) else { throw WebLink.Unreadable() }
            return AnyView(LinkWindowView(link: link, deliver: { [weak w] file in
                w?.deliver(.init(add: [file]))
                w?.window?.close()
            }, close: { [weak w] in w?.window?.performClose(nil) }))
        }
    }

    private static func show(_ tool: Tool, _ url: URL, _ shelf: Shelf, size: NSSize, min: NSSize,
                             content: (EditWindow) throws -> AnyView) {
        let key = tool.rawValue + "|" + Shelf.canonical(url)
        NSApp.activate(ignoringOtherApps: true)  // LSUIElement-App: sonst bleibt das Fenster hinten
        if let w = open[key] {
            w.shelf = shelf
            w.window?.makeKeyAndOrderFront(nil)
            return
        }
        let w = EditWindow(url: url, key: key, shelf: shelf)
        let root: AnyView
        do { root = try content(w) } catch {
            w.releaseAccess()
            return alert("„\(url.lastPathComponent)“: \(error.localizedDescription)")
        }
        let (window, host) = makeWindow(AnyView(root.background(NordicCobalt.canvas)), title: url.lastPathComponent, size: size, min: min)
        window.delegate = w
        window.isRestorable = !w.isPrivate
        window.center()
        w.window = window
        w.host = host
        open[key] = w
        window.makeKeyAndOrderFront(nil)
    }

    /// Werkzeugfenster über der schwebenden Ablage (auch für die Notiz); den Hintergrund bringt `root` mit.
    static func makeWindow(_ root: AnyView, title: String, size: NSSize, min: NSSize) -> (NSWindow, NSHostingController<AnyView>) {
        let host = NSHostingController(rootView: root)
        host.sizingOptions = []  // Größe bestimmt das Fenster, nicht der Inhalt
        let window = NSWindow(contentViewController: host)
        window.styleMask = [.titled, .closable, .resizable, .fullSizeContentView]
        window.titlebarAppearsTransparent = true  // Hintergrund reicht bis unter die Titelzeile
        window.isOpaque = false
        window.backgroundColor = .clear  // Milchglas der Notiz: sonst scheint der Desktop nicht durch
        window.title = title
        window.level = NSWindow.Level(rawValue: NSWindow.Level.floating.rawValue + 1)
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        window.setContentSize(size)
        window.contentMinSize = min
        window.isReleasedWhenClosed = false
        return (window, host)
    }

    private func deliver(_ outcome: EditMenu.Outcome) {
        ConvertJobs.shared.deliver(outcome, to: ShelfManager.shared.target(for: shelf))
    }

    private func releaseAccess() { if scoped { url.stopAccessingSecurityScopedResource() } }

    func windowShouldClose(_ sender: NSWindow) -> Bool { shouldClose() }

    func windowDidBecomeKey(_ notification: Notification) { if isPrivate { ClipboardStore.shared.setPrivate(true) } }
    func windowDidResignKey(_ notification: Notification) { if isPrivate { ClipboardStore.shared.setPrivate(false) } }

    func windowWillClose(_ notification: Notification) {
        guard Self.open[key] === self else { return }
        if isPrivate, window?.isKeyWindow == true { ClipboardStore.shared.setPrivate(false) }
        Self.open[key] = nil
        // Erst nach dem Schließen abbauen (der Aufruf kann aus der View selbst kommen); die Task hält uns bis dahin.
        Task {
            if let host { Self.dismantle(host) }
            window?.delegate = nil
            window?.contentViewController = nil
            window?.contentView = nil
            host = nil
            window = nil
            shouldClose = { true }
            releaseAccess()
        }
    }

    /// Ersetzt den Inhalt durch nichts: SwiftUI baut die Views ab (`TrimView` beendet dabei den Player).
    static func dismantle(_ host: NSHostingController<AnyView>) {
        host.rootView = AnyView(EmptyView())
        host.view.layoutSubtreeIfNeeded()
    }

    private static func alert(_ text: String) {
        NSApp.activate()
        let a = NSAlert()
        a.messageText = text
        a.runModal()
    }

    private static func confirmDiscard(_ info: String) -> Bool {
        let a = NSAlert()
        a.messageText = "Änderungen verwerfen?"
        a.informativeText = info
        a.addButton(withTitle: "Verwerfen")
        a.addButton(withTitle: "Abbrechen")
        return a.runModal() == .alertFirstButtonReturn
    }
}

// MARK: - Bild bearbeiten

/// Arbeitet auf Zwischendateien in einem eigenen Temp-Ordner; das Original ändert sich nie.
@MainActor final class ImageEditModel: ObservableObject {
    let source: URL
    private let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    @Published private(set) var work: URL
    @Published private(set) var image: NSImage?
    @Published var message = ""
    @Published var busy = false

    init(url: URL) {
        source = url
        work = url
        image = NSImage(contentsOf: url)
    }

    deinit { try? FileManager.default.removeItem(at: dir) }

    var isDirty: Bool { work != source }

    private func apply(_ step: (URL) async throws -> URL) async {
        busy = true
        defer { busy = false }
        do {
            work = try await step(work)
            image = NSImage(contentsOf: work)
            message = ""
        } catch { message = error.localizedDescription }
    }

    func rotate(clockwise: Bool) async { await apply { try ImageTools.rotate($0, clockwise: clockwise, mode: .cache, cacheDir: self.dir) } }
    func flip() async { await apply { try ImageTools.flip($0, horizontal: true, mode: .cache, cacheDir: self.dir) } }
    func removeBackground() async { await apply { try await ImageTools.removeBackground($0, mode: .cache, cacheDir: self.dir) } }

    func crop(_ a: CropAspect) async {
        await apply {
            let px = FileInfo.pixels($0) ?? .zero
            return try ImageTools.crop($0, to: ImageTools.fitAspect(CGRect(x: 0, y: 0, width: 1, height: 1), in: px, a),
                                       mode: .cache, cacheDir: self.dir)
        }
    }

    /// Kopie neben dem Original: „Name (bearbeitet).ext“.
    func save() throws -> EditMenu.Outcome {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + "." + work.pathExtension)
        try FileManager.default.copyItem(at: work, to: tmp)
        let p = try FileOutput.placeReporting(tmp, for: source, suffix: "bearbeitet", ext: work.pathExtension,
                                              mode: .besideOriginal, cacheDir: Shelf.cacheDir)
        return .init(p, for: source)
    }
}

struct ImageEditView: View {
    @ObservedObject var model: ImageEditModel
    let save: () -> Void
    let cancel: () -> Void

    var body: some View {
        VStack(spacing: 12) {
            HStack(alignment: .top, spacing: 12) {
                Group {
                    if let image = model.image {
                        Image(nsImage: image).resizable().scaledToFit()
                            .accessibilityElement().accessibilityLabel("Vorschau von \(model.source.lastPathComponent)").accessibilityAddTraits(.isImage)
                    } else { Text("Das Bild konnte nicht gelesen werden.").foregroundStyle(NordicCobalt.settingsSecondary) }
                }
                .editorWell()
                .overlay { if model.busy { ProgressView().padding(14).background(.regularMaterial, in: Circle()).accessibilityLabel("Bild wird bearbeitet") } }
                VStack(spacing: 12) {
                    EditorCard(title: "Drehen und spiegeln") {
                        HStack(spacing: 6) {
                            tool(.icon, "Links drehen", { Image(systemName: "rotate.left") }) { await model.rotate(clockwise: false) }
                            tool(.icon, "Rechts drehen", { Image(systemName: "rotate.right") }) { await model.rotate(clockwise: true) }
                            tool(.icon, "Spiegeln", { Image(systemName: "arrow.left.and.right.righttriangle.left.righttriangle.right") }) { await model.flip() }
                        }
                    }
                    EditorCard(title: "Zuschneiden") {
                        HStack(spacing: 6) {
                            tool(.pill, "Auf 1:1 (Quadrat) zuschneiden", { Text("1:1") }) { await model.crop(.square) }
                            tool(.pill, "Auf 16:9 zuschneiden", { Text("16:9") }) { await model.crop(.r16x9) }
                            tool(.pill, "Auf 4:3 zuschneiden", { Text("4:3") }) { await model.crop(.r4x3) }
                        }
                        .fixedSize()
                    }
                    EditorCard(title: "Hintergrund") {
                        tool(.pill, "Hintergrund entfernen", { Label("Entfernen", systemImage: "wand.and.stars") }) { await model.removeBackground() }
                    }
                }
                .frame(width: editorInspectorWidth)
                .disabled(model.busy || model.image == nil)
            }
            EditorFooter(hint: model.message.isEmpty ? "Wird als Kopie gespeichert." : model.message,
                         color: model.message.isEmpty ? NordicCobalt.settingsSecondary : NordicCobalt.warningText) {
                Button("Abbrechen", action: cancel).keyboardShortcut(.cancelAction).buttonStyle(BarButtonStyle(kind: .quiet))
                Button("Speichern", action: save).keyboardShortcut(.defaultAction).buttonStyle(BarButtonStyle(kind: .primary))
                    .disabled(!model.isDirty || model.busy)
            }
        }
        .padding(14)
    }

    private func tool(_ kind: BarButtonStyle.Kind, _ title: String, @ViewBuilder _ label: () -> some View,
                      action: @escaping () async -> Void) -> some View {
        Button { Task { await action() } } label: { label() }
            .buttonStyle(BarButtonStyle(kind: kind)).help(title).accessibilityLabel(title)
    }
}

// MARK: - Notiz

enum Note {
    /// Dateiname ohne Endung: erste nicht leere Zeile, höchstens 40 Zeichen, sonst „Notiz“.
    static func fileName(for text: String) -> String {
        let line = text.split(whereSeparator: \.isNewline).lazy
            .map { $0.trimmingCharacters(in: .whitespaces) }.first { !$0.isEmpty } ?? ""
        var name = String(line.prefix(40).map {
            "/:".contains($0) ? "-" : $0.unicodeScalars.first?.properties.generalCategory == .control ? " " : $0
        })
        while name.utf8.count > 200 { name.removeLast() }  // Emoji: 40 Zeichen können die 255 Bytes eines Dateinamens sprengen
        name = name.drop { $0 == "." || $0.isWhitespace }.trimmingCharacters(in: .whitespaces)  // Punkt vorn: unsichtbare Datei
        return name.isEmpty ? "Notiz" : name
    }
}

/// Text eines Notizfensters (ohne Fenster testbar).
@MainActor final class NoteModel: ObservableObject {
    @Published var text = ""
    private let write: (String, Data) -> URL?
    private let deliver: (URL) -> Void

    init(write: @escaping (String, Data) -> URL? = { Shelf.cacheFile($0, "txt", $1) }, deliver: @escaping (URL) -> Void) {
        self.write = write; self.deliver = deliver
    }

    /// true: Fenster darf zu (abgelegt oder leer). false: Schreiben fehlgeschlagen, der Text bleibt.
    /// Nach true muss das Fenster schließen, sonst läge die Notiz beim nächsten Aufruf doppelt ab.
    func save() -> Bool {
        if text.allSatisfy(\.isWhitespace) { return true }
        guard let url = write(Note.fileName(for: text), Data(text.utf8)) else { return false }
        deliver(url)
        return true
    }
}

struct NoteView: View {
    @ObservedObject var model: NoteModel
    let done: () -> Void
    @FocusState private var focused: Bool

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)
        VStack(spacing: 10) {
            TextEditor(text: $model.text)
                .font(.system(size: 13))
                .scrollContentBackground(.hidden)
                .focused($focused)
                .padding(8)
                .background(shape.fill(Color.primary.opacity(0.06)))
                .overlay(shape.strokeBorder(NordicCobalt.hairline, lineWidth: 1))
                .accessibilityLabel("Notiztext")
            HStack {
                Spacer()
                Button("Fertig", action: done)
                    .keyboardShortcut(.return, modifiers: .command)
                    .buttonStyle(BarButtonStyle(kind: .primary))
                    .help("Notiz in die Ablage legen (⌘⏎)")
            }
        }
        .padding(14)
        .onAppear { focused = true }
    }
}

/// Notizfenster, je Ablage höchstens eines. Jedes Schließen (auch Beenden der App) legt Text als `.txt` in die Ablage.
@MainActor final class NoteWindow: NSObject, NSWindowDelegate {
    private static var open: [NoteWindow] = []
    private let shelf: Shelf?  // nil: aktive Ablage beim Speichern, sonst eine neue
    let model: NoteModel
    private(set) var window: NSWindow!

    private init(shelf: Shelf?) {
        self.shelf = shelf
        model = NoteModel { url in
            let shelves = ShelfManager.shared
            if let shelf { return shelves.target(for: shelf).add(url) }
            if shelves.activeShelf == nil { shelves.newShelf() }
            shelves.activeShelf?.add(url)
        }
        super.init()
        let view = NoteView(model: model) { [weak self] in self?.window.performClose(nil) }
        window = EditWindow.makeWindow(AnyView(view.milkyCobalt()), title: "Neue Notiz",
                                       size: NSSize(width: 380, height: 260), min: NSSize(width: 300, height: 180)).0
        window.delegate = self
        shelf?.holdIdleClose(true)  // die leere Ablage soll nicht unter dem Schreiben verschwinden
        Self.open.append(self)
    }

    static func show(for shelf: Shelf?) {
        NSApp.activate(ignoringOtherApps: true)
        if let w = open.first(where: { $0.shelf === shelf }) { return w.window.makeKeyAndOrderFront(nil) }
        let w = NoteWindow(shelf: shelf)
        w.window.center()
        w.window.makeKeyAndOrderFront(nil)
    }

    #if DEBUG
    /// Nur für `-DebugNote`: unsichtbar, außerhalb des Bildschirms, ohne Aktivierung.
    static func debugShow(for shelf: Shelf?, text: String) -> NSWindow {
        let w = NoteWindow(shelf: shelf)
        w.model.text = text
        w.window.alphaValue = 0
        w.window.ignoresMouseEvents = true
        w.window.setFrameOrigin(NSPoint(x: -20_000, y: -20_000))
        w.window.orderFrontRegardless()
        return w.window
    }
    #endif

    /// Beim Beenden. false: eine Notiz ließ sich nicht speichern, ihr Fenster bleibt offen.
    static func saveAll() -> Bool {
        var ok = true
        for w in open {
            if w.save() { w.window.close() } else { ok = false }
        }
        return ok
    }

    private func save() -> Bool {
        if model.save() { return true }
        NSApp.activate()
        let a = NSAlert()
        a.messageText = "Notiz konnte nicht gespeichert werden."
        a.informativeText = "Der Text bleibt im Fenster. Bitte kopiere ihn oder versuche es noch einmal."
        a.runModal()
        return false
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool { save() }

    func windowWillClose(_ notification: Notification) {
        guard let i = Self.open.firstIndex(where: { $0 === self }) else { return }
        shelf?.holdIdleClose(false)
        // Erst im nächsten Durchlauf abbauen: Der Aufruf kann aus der View selbst kommen.
        Task { window.delegate = nil; window.contentViewController = nil }
        Self.open.remove(at: i)
    }
}
