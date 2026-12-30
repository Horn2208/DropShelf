import SwiftUI
import UniformTypeIdentifiers

/// Vorschläge nach dem Ablegen: reine Auswahl (testbar), Ausführung über die vorhandenen Aktionen, Knopfreihe.
enum Suggestion: Equatable {
    case jpg([URL]), merge([URL]), unpack([URL]), payQR(URL), linkQR(URL), copyText(URL), rename(URL, String)

    static let maxCount = 3
    /// Mehr Bilder/PDFs auf der Ablage: Text gar nicht erst suchen (Fotostapel).
    static let maxTextChecks = 5
    static let key = "dropSuggestions"  // Standard an
    static func enabled(_ d: UserDefaults = .standard) -> Bool { d.object(forKey: key) as? Bool ?? true }

    /// Höchstens `maxCount` Vorschläge für den Inhalt der Ablage, ohne Dateizugriff (Typ nach Endung).
    /// `facts`: was in den Dateien steckt. Der Befund kommt später, darum stehen die Vorschläge daraus hinten.
    static func all(for urls: [URL], facts: Facts = Facts()) -> [Suggestion] {
        let heic = urls.filter { UTType(filenameExtension: $0.pathExtension)?.conforms(to: .heic) == true }
        let pdfs = EditMenu.plan(urls).compress
        let archives = urls.filter(Unarchive.isArchive)
        var r: [Suggestion] = []
        if !heic.isEmpty { r.append(.jpg(heic)) }
        if pdfs.count >= 2 { r.append(.merge(pdfs)) }
        if !archives.isEmpty { r.append(.unpack(archives)) }
        // Jeweils nur bei genau einer Datei.
        if let u = EditMenu.textSource(urls.filter(facts.invoices.contains)) { r.append(.payQR(u)) }
        if let u = EditMenu.plan(urls.filter(facts.links.contains)).link { r.append(.linkQR(u)) }
        if let u = EditMenu.textSource(urls.filter(facts.withText.contains)) { r.append(.copyText(u)) }
        let named = urls.filter { facts.names[$0] != nil }
        if named.count == 1, let name = facts.names[named[0]], ConvertMenu.split(named[0].lastPathComponent).base != name {
            r.append(.rename(named[0], name))
        }
        return Array(r.prefix(maxCount))
    }

    /// Befund je Datei, nie der Inhalt selbst (`names`: nur der fertige Vorschlag).
    struct Facts: Equatable, Sendable { var withText = Set<URL>(), invoices = Set<URL>(), links = Set<URL>(); var names: [URL: String] = [:] }

    /// Dateien, bei denen sich die Suche nach Text lohnt.
    static func textCandidates(_ urls: [URL]) -> [URL] {
        let c = urls.filter { EditMenu.textSource([$0]) != nil }
        return c.count <= maxTextChecks ? c : []
    }

    /// Läuft abseits des Main-Threads (nicht isoliert); ein Abbruch greift vor der nächsten Datei. Nach je zwei
    /// Treffern je Art ist klar, dass kein Vorschlag mehr eindeutig wäre.
    nonisolated static func facts(for urls: [URL]) async -> Facts {
        var found = Facts()
        for u in urls where WebLink.isFile(u) && found.links.count < 2 && !Task.isCancelled {
            if WebLink.read(u) != nil { found.links.insert(u) }
        }
        for u in textCandidates(urls) where min(found.withText.count, found.invoices.count) < 2 && !Task.isCancelled
            || found.names.count < 2 && !Task.isCancelled {
            let r = autoreleasepool { TextRecognition.facts(u) }
            if r.hasText { found.withText.insert(u) }
            if r.isInvoice { found.invoices.insert(u) }
            found.names[u] = r.name
        }
        return found
    }

    var title: String {
        switch self {
        case .jpg: "In JPG"
        case .merge: "Zusammenfügen"
        case .unpack: "Entpacken"
        case .payQR: "Bezahl-QR"
        case .linkQR: "QR-Code"
        case .copyText: "Text kopieren"
        case .rename: "Benennen"
        }
    }
    var symbol: String {
        switch self {
        case .jpg: "photo"
        case .merge: ShelfAction.mergePDF.symbol
        case .unpack: "archivebox"
        case .payQR: "eurosign.circle"
        case .linkQR: "qrcode"
        case .copyText: ShelfAction.copyText.symbol
        case .rename: ShelfAction.rename.symbol
        }
    }
    private var help: String {
        switch self {
        case .jpg(let u): u.count == 1 ? "Als JPG hinzufügen, das Original bleibt" : "\(u.count) Bilder als JPG hinzufügen, die Originale bleiben"
        case .merge(let u): "\(u.count) PDFs zu einem zusammenfügen"
        case .unpack(let u): u.count == 1 ? "Archiv entpacken" : "\(u.count) Archive entpacken"
        case .payQR(let u): "Bezahl-Code aus „\(u.lastPathComponent)“ erstellen"
        case .linkQR(let u): "Link aus „\(u.lastPathComponent)“ als QR-Code zeigen"
        case .copyText(let u): "Text aus „\(u.lastPathComponent)“ kopieren"
        case .rename(let u, let name): "„\(u.lastPathComponent)“ in „\(name + ConvertMenu.split(u.lastPathComponent).ext)“ umbenennen; erst Enter bestätigt"
        }
    }

    @MainActor func run(shelf: Shelf, jobs: ConvertJobs = .shared) {
        switch self {
        case .jpg(let urls):
            let target = ConvertMenu.Target(type: .jpeg, title: "JPG", presets: [], warning: nil)
            urls.forEach { jobs.start($0, target, preset: nil, shelf: shelf, placement: .add) }
        case .merge(let urls): EditMenu.merge(urls, shelf: shelf, jobs: jobs)
        case .unpack(let urls): Unarchive.unpack(urls, into: shelf)
        case .payQR(let url): EditWindow.openInvoice(url, shelf: shelf)
        case .linkQR(let url): EditWindow.openLink(url, shelf: shelf)
        case .copyText(let url): EditMenu.copyText([url], shelf: shelf, jobs: jobs)
        case .rename(let url, let name): shelf.renameRequest = RenameRequest(url: url, suggestion: name)
        }
    }

    /// Kleine Glas-Knöpfe mit Symbol und Text, dahinter ✕.
    struct Row: View {
        @ObservedObject var shelf: Shelf

        var body: some View {
            GlassGroup(spacing: 6) {
                HStack(spacing: 6) {
                    ForEach(Array(shelf.suggestions.enumerated()), id: \.element.title) { i, s in
                        Button { shelf.accept(s) } label: {
                            HStack(spacing: 5) {
                                Image(systemName: s.symbol).font(.system(size: 11, weight: .semibold))
                                Text(s.title).font(.system(size: 12, weight: .medium)).lineLimit(1)
                            }
                            .padding(.horizontal, 10)
                            .frame(height: 26)
                            .modifier(HoverGlass(shape: Capsule(style: .continuous), line: 0.5))
                        }
                        .buttonStyle(.plain)
                        .help("\(s.help) (Taste \(i + 1), wenn die Ablage aktiv ist)")
                        .accessibilityLabel(s.title)
                        .accessibilityHint(s.help)
                    }
                    Button { shelf.clearSuggestions() } label: {
                        Image(systemName: "xmark").font(.system(size: 9.5, weight: .semibold))
                            .frame(width: 22, height: 22)
                            .modifier(HoverGlass(shape: Circle(), line: 1))
                    }
                    .buttonStyle(.plain)
                    .help("Vorschläge ausblenden")
                    .accessibilityLabel("Vorschläge ausblenden")
                }
            }
            .padding(.horizontal, 6)
            .fixedSize()
        }
    }

    /// Glas-Knopf mit Hover: helle Fläche zwischen Glas und Beschriftung, Schrift in voller Stärke. Nur Farbe, keine
    /// andere Größe: Das Fenster sitzt eng um die Knöpfe. Der Zustand verschwindet mit dem Knopf.
    private struct HoverGlass<S: InsettableShape>: ViewModifier {
        let shape: S, line: CGFloat
        @State private var hover = false

        func body(content: Content) -> some View {
            content
                .foregroundStyle(Color.primary.opacity(hover ? 1 : 0.85))
                .legible()
                .background(shape.fill(Color.primary.opacity(hover ? 0.2 : 0)))
                .contentShape(shape)
                .glassBG(shape, line: line)
                .onHover { hover = $0 }
                .animation(Motion.snappy, value: hover)
        }
    }
}
