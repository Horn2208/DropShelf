import SwiftUI
import QuickLookThumbnailing
import UniformTypeIdentifiers

struct ShelfView: View {
    @ObservedObject var shelf: Shelf
    let close: () -> Void
    @State private var targeted = false
    @State private var renaming = false  // Textfeld für den Namen der Ablage in der Kapsel
    @AppStorage("glassIntensity") private var glass = 0.25
    @Environment(\.colorScheme) private var scheme
    @Namespace private var ns  // Vorschau „fliegt“ ins Raster der Detail-Ansicht
    @ObservedObject private var jobs = ConvertJobs.shared  // Spinner am Stapel (eine Datei: an der Endung)
    static let animationDuration = 0.22
    static let radius: CGFloat = 26
    private var edge: Color { scheme == .dark ? .white.opacity(0.2) : .black.opacity(0.12) }
    private var detail: Bool { shelf.expanded && !shelf.items.isEmpty }
    private var shown: Bool { shelf.appeared && !shelf.closing }
    /// Wechsel klein ↔ groß: nur weiches Überblenden, kein Skalieren. Aufklappen: Klein 0,12 s aus, Detail 0,2 s ein (ab 0,08 s).
    /// Zuklappen: Detail 0,1 s aus, Klein 0,14 s ein. Reduzierte Bewegung: 0,15 s Fade.
    private func fade(_ d: Double, delay: Double = 0) -> AnyTransition {
        guard Motion.userOn else { return .identity }
        return AnyTransition.opacity.animation(.easeOut(duration: Motion.enabled ? d : 0.15).delay(Motion.enabled ? delay : 0))
    }
    private var detailSwap: AnyTransition { .asymmetric(insertion: fade(0.2, delay: 0.08), removal: fade(0.1)) }
    private var smallSwap: AnyTransition { .asymmetric(insertion: fade(0.14, delay: 0.04), removal: fade(0.12)) }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: Self.radius, style: .continuous)
        ZStack {
            WindowDragArea { shelf.selection.clear() }  // unterste Ebene: überall, wo Glas ist, lässt sich das Fenster ziehen
            Group {
                if detail {
                    // Feste Größen: Während das Fenster auf-/zuklappt, muss SwiftUI den Inhalt nicht jedes Bild neu
                    // layouten (Raster-Spalten fließen sonst bei jeder Breite um); das Fenster schneidet ihn nur zu.
                    DetailView(shelf: shelf, ns: ns) { shelf.expanded = false }
                        .frame(width: ShelfPanel.detailSize.width, height: ShelfPanel.detailSize.height)
                        .transition(detailSwap)
                } else {
                    VStack(spacing: 0) {
                        topBar
                        content
                    }
                    .frame(width: ShelfPanel.width, height: ShelfPanel.collapsedHeight)
                    .transition(smallSwap)
                }
            }
            .overlay(alignment: .bottom) { ConvertBanner(shelf: shelf) }
            .popScale(shown: shown, closing: shelf.closing)
            .scaleEffect(targeted && Motion.enabled ? 1.03 : 1)
        }
        // min 0: Ist das Fenster beim Auf-/Zuklappen kleiner als der Inhalt, bleibt der oben mittig und wird zugeschnitten.
        .frame(minWidth: 0, maxWidth: .infinity, minHeight: 0, maxHeight: .infinity, alignment: .top)
        .background(alignment: .top) {
            // Ohne Liquid Glass: nur leichte Tönung über dem Glas (Stärke per Einstellung), oben ein dezenter Glanz.
            let tint = 0.05 + 0.3 * glass
            if !GlassKit.liquid {
                ZStack(alignment: .top) {
                    (scheme == .dark ? Color.black.opacity(tint) : Color.white.opacity(tint * 1.5))
                    LinearGradient(colors: [.white.opacity(0.1), .white.opacity(0)], startPoint: .top, endPoint: .bottom)
                        .frame(height: 90)
                }
                .allowsHitTesting(false)
            } else {
                // Liquid Glass: Mitte dunkel getönt (Regler), der Rand bleibt frei für die Lichtbrechung.
                shape.fill(Color.black.opacity(0.06 + 0.5 * glass)).padding(20).blur(radius: 14).allowsHitTesting(false)
            }
        }
        .clipShape(shape)
        .overlay(shape.strokeBorder(targeted ? Color.accentColor : (GlassKit.liquid ? .clear : edge), lineWidth: targeted ? 2.5 : 1).allowsHitTesting(false))
        .animation(detail ? Motion.expand : Motion.collapse, value: detail)  // Aufklappen ruhig, Zuklappen schneller
        .animation(Motion.smooth, value: shelf.items.isEmpty)
        .animation(Motion.snappy, value: targeted)
        .onHover { shelf.setHover("main", $0) }
        .onDrop(of: [.fileURL, .image, .plainText, .url], isTargeted: $targeted) { shelf.drop($0) }
        .onChange(of: targeted) { shelf.setHover("drop", $0) }  // Aktionsleiste erscheint beim Drüberziehen
    }

    private var topBar: some View {
        HStack {
            HStack(spacing: 4) {
                GlassCircleButton(symbol: "xmark", help: "Schließen", action: close)
                GlassCircleButton(symbol: shelf.pinned ? "pin.fill" : "pin",
                                  help: shelf.pinned ? "Anpinnen aufheben" : "Ablage anpinnen") { shelf.pinned.toggle() }
                    .accessibilityLabel(shelf.pinned ? "Anpinnen aufheben" : "Ablage anpinnen")
            }
            Spacer()
            if shelf.items.isEmpty {
                GlassCircleButton(symbol: "square.and.pencil", help: "Neue Notiz") { NoteWindow.show(for: shelf) }
                    .accessibilityLabel("Neue Notiz")
            } else {
                GlassCircleButton(symbol: "chevron.down", help: "Details öffnen") { shelf.expanded = true }
            }
        }
        .overlay { DragPill() }
        .padding(.horizontal, 12).padding(.top, 12).padding(.bottom, 4)
    }

    @ViewBuilder private var content: some View {
        if shelf.items.isEmpty {
            VStack(spacing: 8) {
                Group {
                    Image(systemName: "tray.and.arrow.down").font(.system(size: 44, weight: .thin))
                        .foregroundStyle(NordicCobalt.emptyHint)
                        .bounceSymbol(targeted)
                    Text("Dateien hierher ziehen").font(.system(size: 12)).foregroundStyle(NordicCobalt.emptyHint)
                }
                .legible()
                .allowsHitTesting(false)
                if shelf.pinned || shelf.name != nil || renaming { nameCapsule }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            VStack(spacing: 10) {
                stack
                nameCapsule
            }
            .frame(maxHeight: .infinity)
        }
    }

    private var stack: some View {
        let shown = Array(shelf.items.suffix(3))
        return ZStack {
            ForEach(Array(shown.enumerated()), id: \.element.id) { i, item in
                let d = CGFloat(i - (shown.count - 1)) * 3  // ältere Dateien liegen 3 pt versetzt dahinter
                Thumb(url: item.url, maxW: 100, maxH: 104).offset(x: d, y: -d).allowsHitTesting(false)
                    .transition(Motion.enabled ? .scale(scale: 0.6).combined(with: .opacity) : .opacity)
            }
        }
        .animation(Motion.land, value: shelf.items.count)
        .frame(width: 120, height: 116)
        .overlay {
            DragOut(urls: { shelf.items.map(\.url) }, onClick: { shelf.expanded = true },
                    convertItem: { shelf.items.count == 1 ? ConvertMenu.menuItem(for: shelf.items[0].url, shelf: shelf) : nil },
                    editItem: { EditMenu.menuItem(for: shelf.items.map(\.url), shelf: shelf) },
                    unpackItem: { Unarchive.menuItem(for: shelf.items.map(\.url), shelf: shelf) },
                    onZip: { ShelfAction.zip.run(shelf: shelf, anchor: nil) },
                    onDragging: { shelf.setHover("dragout", $0) }, onMoved: { shelf.remove($0) })
        }
    }

    /// Eine Datei: Name und Endung als ein Text – Klick auf den Namen benennt um, die Endung öffnet „Umwandeln in …“, der Pfeil klappt auf.
    /// Mehrere Dateien: „n Dateien“ klappt auf. Hat die Ablage einen Namen, steht er statt dessen da (Doppelklick ändert ihn);
    /// ohne Namen gibt ihn das Kontextmenü.
    private var nameCapsule: some View {
        let n = shelf.items.count
        let url = n == 1 ? shelf.items[0].url : nil
        let files = url?.lastPathComponent ?? "\(n) Dateien"
        let label = shelf.name ?? (n == 0 ? "Benennen" : url.map { ConvertMenu.split($0.lastPathComponent).base } ?? files)
        let naming = shelf.name == nil ? "Ablage benennen" : "Ablage umbenennen"
        return HStack(spacing: 0) {
            if renaming {
                ShelfNameField(shelf: shelf) { renaming = false }
                    .font(.system(size: 13, weight: .medium))
                    .padding(.horizontal, 12)
                    .frame(height: 26)
            } else {
                if shelf.name != nil || n == 0 {
                    Text(label)
                        .font(.system(size: 13, weight: .medium))
                        .lineLimit(1).truncationMode(.middle)
                        .padding(.leading, 12).padding(.trailing, n == 0 ? 12 : 0)
                        .frame(height: 26).contentShape(Rectangle())
                        .onTapGesture(count: 2) { renaming = true }
                        .help(n == 0 ? "Doppelklick zum Benennen" : "\(files) – Doppelklick zum Umbenennen der Ablage")
                        .accessibilityAction(named: naming) { renaming = true }
                } else if let url {
                    NameField(url: url, shelf: shelf, size: 13)  // Name und Endung zusammenhängend
                        .padding(.leading, 12)
                        .frame(height: 26)
                } else {
                    Button { shelf.expanded = true } label: {
                        Text(label)
                            .font(.system(size: 13, weight: .medium))
                            .lineLimit(1).truncationMode(.middle)
                            .contentTransition(.numericText())
                            .padding(.leading, 12)
                            .frame(height: 26).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
                // Das eigene Namensfeld einer Datei zeigt den Spinner an der Endung selbst.
                if (url == nil || shelf.name != nil) && shelf.items.contains(where: { jobs.busy.contains($0.url) }) {
                    ProgressView().controlSize(.mini).padding(.leading, 5).help("Wird bearbeitet …")
                }
            }
            if n > 0 {
                Button { shelf.expanded = true } label: {
                    Image(systemName: "chevron.right").font(.system(size: 9, weight: .bold)).bounceSymbol(n)
                        .padding(.leading, 5).padding(.trailing, 12)
                        .frame(height: 26).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        .foregroundStyle(Color.primary.opacity(0.9))
        .legible()
        .glassBG(Capsule(style: .continuous), line: 0.5)
        .contextMenu { Button("\(naming)…") { renaming = true } }
        .frame(maxWidth: 170)
        .animation(Motion.smooth, value: label)
        .task(id: renaming ? "" : label) { ShelfPanel.retint(shelf) }  // andere Breite = neue Glas-Ebene, sonst milchig
        // Knopf „Umbenennen“ bei benannter Ablage (bzw. Namensvorschlag bei mehreren Dateien):
        // Das Namensfeld der Datei gibt es nur in der großen Ansicht.
        .onReceive(shelf.$renameRequest) { r in
            guard let r, !shelf.expanded else { return }
            if r.url == url && shelf.name != nil || r.suggestion != nil && url == nil { shelf.expanded = true }
        }
    }
}

/// Textfeld für den Namen der Ablage (nicht `NameField`, das benennt Dateien um).
/// Der Name gilt schon beim Tippen: Ein Klick woandershin oder Beenden nimmt dem Feld nicht den Fokus, ginge also sonst
/// verloren. Enter oder Fokusverlust schließt das Feld, Esc stellt den alten Namen wieder her, leer entfernt ihn.
struct ShelfNameField: View {
    let shelf: Shelf
    let done: () -> Void
    @State private var text = ""
    @State private var before: String?
    @FocusState private var focused: Bool

    var body: some View {
        TextField("Name", text: $text)
            .textFieldStyle(.plain)
            .focused($focused)
            .onSubmit(done)
            .onExitCommand { shelf.name = before; done() }
            .onChange(of: text) { shelf.rename(text) }
            .onChange(of: focused) { _, f in if !f { done() } }
            .accessibilityLabel("Name der Ablage")
            .onAppear {
                before = shelf.name
                text = before ?? ""
                ShelfPanel.focus(shelf)  // Panel muss Schlüsselfenster sein, sonst kommen keine Tasten an
                DispatchQueue.main.async { focused = true }
            }
    }
}

/// Freie Vorschau (keine Fläche dahinter): Bild exakt eingepasst, Ecken, feiner Rand, Schatten. Links und eigene Texte: `ShelfCard`.
struct Thumb: View {
    let url: URL
    var maxW: CGFloat = 110
    var maxH: CGFloat = 130
    var shadow = true
    @State private var image: NSImage
    @State private var loaded: Bool
    @State private var card: ShelfCard?

    /// Vorschaubilder und Symbole bleiben im Speicher: Beim Auf-/Zuklappen entstehen neue `Thumb`s – ohne Cache würde
    /// jedes Mal Quick Look neu rechnen und mitten in der Animation Bild für Bild nachladen.
    private static let cache = NSCache<NSString, AnyObject>()  // NSImage oder ShelfCard
    private var key: NSString { "\(url.path)|\(Int(maxW))x\(Int(maxH))" as NSString }

    init(url: URL, maxW: CGFloat = 110, maxH: CGFloat = 130, shadow: Bool = true) {
        self.url = url; self.maxW = maxW; self.maxH = maxH; self.shadow = shadow
        let cached = Self.cache.object(forKey: "\(url.path)|\(Int(maxW))x\(Int(maxH))" as NSString) as? NSImage
        _card = State(initialValue: Self.cache.object(forKey: Self.cardKey(url)) as? ShelfCard)
        _loaded = State(initialValue: cached != nil)
        _image = State(initialValue: cached ?? Self.icon(url))
    }

    private static func cardKey(_ url: URL) -> NSString { "card|\(url.path)" as NSString }

    private static func icon(_ url: URL) -> NSImage {
        let k = "icon|\(url.path)" as NSString
        if let i = cache.object(forKey: k) as? NSImage { return i }
        let i = NSWorkspace.shared.icon(forFile: url.path)
        i.size = NSSize(width: 64, height: 64)
        cache.setObject(i, forKey: k)
        return i
    }

    private var fitted: CGSize {
        let s = image.size
        guard s.width > 0, s.height > 0 else { return CGSize(width: maxW, height: maxH) }
        let k = min(maxW / s.width, maxH / s.height, 1.5)
        return CGSize(width: s.width * k, height: s.height * k)
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 8, style: .continuous)
        ZStack {
            if let card {
                ShelfCardView(card: card, maxW: maxW, maxH: maxH)
                    .shadow(color: .black.opacity(shadow ? 0.28 : 0), radius: 6, y: 2)
            } else {
                Image(nsImage: image)
                    .resizable()
                    .frame(width: fitted.width, height: fitted.height)
                    .clipShape(shape)
                    .overlay(shape.strokeBorder(Color.white.opacity(loaded ? 0.15 : 0), lineWidth: 0.5))
                    .shadow(color: .black.opacity(shadow && loaded ? 0.28 : 0), radius: 6, y: 2)
            }
        }
        .task(id: url) {
            // Karten bei jedem Erscheinen neu lesen (wenige KB): Der Speicher überbrückt nur das erste Bild.
            let u = url
            let new = ShelfCard.fits(u) ? await Task.detached(priority: .userInitiated) { ShelfCard.read(u) }.value : nil
            guard !Task.isCancelled else { return }
            if card != new { card = new }
            if let new { return Self.cache.setObject(new as AnyObject, forKey: Self.cardKey(u)) }
            Self.cache.removeObject(forKey: Self.cardKey(u))
            guard !loaded else { return }
            let req = QLThumbnailGenerator.Request(
                fileAt: url, size: CGSize(width: maxW, height: maxH),
                scale: NSScreen.main?.backingScaleFactor ?? 2, representationTypes: .thumbnail)
            if let rep = try? await QLThumbnailGenerator.shared.generateBestRepresentation(for: req) {
                // Fertig dekodiertes CGImage statt der lazy NSImage-Darstellung: beim Aufklappen nichts mehr zu dekodieren.
                let img = NSImage(cgImage: rep.cgImage, size: rep.nsImage.size)
                image = img
                loaded = true
                Self.cache.setObject(img, forKey: key)
            }
        }
    }
}
