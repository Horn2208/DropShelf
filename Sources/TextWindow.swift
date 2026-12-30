import AppKit
import PDFKit
import SwiftUI

/// Zustand des Fensters „Text erkennen“ (ohne Fenster testbar). Der Text verlässt es nur über „Kopieren“ und „Als Textdatei“.
@MainActor final class TextWindowModel: ObservableObject {
    enum State: Equatable { case recognizing, done, nothing, failed(String) }

    let source: URL
    let isPDF: Bool
    private let write: (String, Data) -> URL?
    private let copy: (String) -> Void
    @Published var text = ""
    @Published private(set) var state = State.recognizing
    @Published private(set) var truncated = false
    @Published private(set) var preview: CGImage?
    @Published private(set) var copied = false
    @Published var message = ""  // Fehler beim Speichern
    /// Erkannter bzw. zuletzt gespeicherter Stand; Abweichung davon fragt beim Schließen nach.
    private var saved = ""
    private var reset: Task<Void, Never>?

    init(url: URL, write: @escaping (String, Data) -> URL? = { Shelf.cacheFile($0, "txt", $1) },
         copy: @escaping (String) -> Void = { EditMenu.copyToClipboard($0) }) {
        source = url
        isPDF = EditMenu.plan([url]).pages != nil
        self.write = write; self.copy = copy
    }

    var canUse: Bool { state != .recognizing && !text.allSatisfy(\.isWhitespace) }
    var isDirty: Bool { text != saved }
    var words: Int { text.split(whereSeparator: \.isWhitespace).count }

    /// Statuszeile (auch für VoiceOver); leer: Text ist da und vollständig.
    var status: String {
        let cut = truncated ? "Nur die ersten \(TextRecognition.maxPages) Seiten gelesen." : ""
        switch state {
        case .recognizing: return "Text wird erkannt …"
        case .done: return cut
        case .nothing: return cut.isEmpty ? "Kein Text gefunden" : "Kein Text gefunden. \(cut)"
        case .failed(let why): return "Texterkennung fehlgeschlagen: \(why)"
        }
    }

    /// Erkennung abseits des Main-Actors. Abgebrochen (Fenster zu): Ergebnis verfällt, Vision selbst läuft zu Ende.
    func recognize() async {
        guard state == .recognizing else { return }
        let url = source
        let found = await Task.detached(priority: .userInitiated) {
            Swift.Result { try TextRecognition.recognize(url, qrCode: false) }
        }.value
        if !Task.isCancelled { finish(found) }
    }

    func finish(_ found: Swift.Result<(result: TextRecognition.Result, truncated: Bool), Error>) {
        switch found {
        case .success(let r):
            truncated = r.truncated
            let new: String
            switch r.result {
            case .text(let s): new = s
            case .link(let u): new = u.absoluteString
            case .nothing: state = .nothing; return
            }
            // Schon Getipptes bleibt stehen, das Erkannte kommt darunter (und gilt als ungespeichert).
            if text.allSatisfy(\.isWhitespace) { text = new; saved = new } else { text += "\n\n" + new }
            state = .done
        case .failure(let error):
            state = .failed(error.localizedDescription)
        }
    }

    /// Vorschaubild, gerade gedreht und höchstens 2400 px (PDFs zeigt `PDFView` selbst).
    func loadPreview() async {
        guard !isPDF, preview == nil else { return }
        let url = source
        let image = await Task.detached(priority: .userInitiated) {
            CGImageSourceCreateWithURL(url as CFURL, nil).flatMap {
                CGImageSourceCreateThumbnailAtIndex($0, 0, [
                    kCGImageSourceCreateThumbnailFromImageAlways: true,
                    kCGImageSourceCreateThumbnailWithTransform: true,  // Ausrichtung aus EXIF
                    kCGImageSourceThumbnailMaxPixelSize: 2400,
                ] as CFDictionary)
            }
        }.value
        if !Task.isCancelled { preview = image }
    }

    func copyText() {
        guard canUse else { return }
        copy(text)
        copied = true
        reset?.cancel()
        reset = Task { [weak self] in
            try? await Task.sleep(for: .seconds(1.5))
            if !Task.isCancelled { self?.copied = false }
        }
    }

    /// Neue `.txt` im Cache, benannt nach der Quelle; nil: nichts zu speichern oder Schreiben fehlgeschlagen.
    func save() -> URL? {
        guard canUse else { return nil }
        guard let url = write(Note.fileName(for: source.deletingPathExtension().lastPathComponent), Data(text.utf8)) else {
            message = "Speichern fehlgeschlagen. Der Text bleibt im Fenster."
            return nil
        }
        saved = text
        message = ""
        return url
    }
}

/// Karte der Bearbeitungsfenster: Überschrift und Inhalt.
struct EditorCard<Content: View>: View {
    let title: String
    @ViewBuilder let content: Content

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 14, style: .continuous)
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(.system(size: 12, weight: .semibold)).foregroundStyle(NordicCobalt.settingsSecondary)
                .accessibilityAddTraits(.isHeader)
            content
        }
        .padding(12)
        .background(shape.fill(NordicCobalt.panel))
        .overlay(shape.strokeBorder(NordicCobalt.hairline, lineWidth: 1).allowsHitTesting(false))
    }
}

private struct PDFPreview: NSViewRepresentable {
    let url: URL
    func makeNSView(context: Context) -> PDFView {
        let v = PDFView()
        v.autoScales = true
        v.backgroundColor = .clear
        v.document = PDFDocument(url: url)
        return v
    }
    func updateNSView(_ v: PDFView, context: Context) {}
}

struct TextWindowView: View {
    @ObservedObject var model: TextWindowModel
    let save: () -> Void
    let close: () -> Void
    @FocusState private var focused: Bool

    var body: some View {
        VStack(spacing: 12) {
            HStack(spacing: 12) {
                preview
                    .frame(minWidth: 260, maxWidth: .infinity, maxHeight: .infinity)
                    .padding(10)
                    .background(RoundedRectangle(cornerRadius: 18, style: .continuous).fill(Color.primary.opacity(0.07)))
                card.frame(minWidth: 280, maxWidth: 400)
            }
            footer
        }
        .padding(14)
        .onAppear { focused = true }
        .task { await model.loadPreview() }
        .task { await model.recognize() }
        .onChange(of: model.status) { _, s in
            if !s.isEmpty { AccessibilityNotification.Announcement(s).post() }
        }
    }

    @ViewBuilder private var preview: some View {
        let label = "Vorschau von \(model.source.lastPathComponent)"
        if model.isPDF {
            PDFPreview(url: model.source).accessibilityLabel(label)
        } else if let image = model.preview {
            Image(decorative: image, scale: 1).resizable().scaledToFit()
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                .accessibilityElement()
                .accessibilityLabel(label)
                .accessibilityAddTraits(.isImage)
        } else {
            Color.clear
        }
    }

    private var card: some View {
        EditorCard(title: "Erkannter Text") {
            if !model.status.isEmpty {
                HStack(spacing: 6) {
                    if model.state == .recognizing { ProgressView().controlSize(.small) }
                    Text(model.status).font(.system(size: 11.5)).foregroundStyle(statusColor).fixedSize(horizontal: false, vertical: true)
                }
                .accessibilityElement(children: .combine)
            }
            TextEditor(text: $model.text)
                .font(.system(size: 13))
                .scrollContentBackground(.hidden)
                .focused($focused)
                .padding(6)
                .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.primary.opacity(0.05)))
                .accessibilityLabel("Erkannter Text")
            count("Wörter", model.words)
            count("Zeichen", model.text.count)
        }
    }

    private var statusColor: Color {
        if case .failed = model.state { return NordicCobalt.errorText }
        return model.truncated ? NordicCobalt.warningText : NordicCobalt.settingsSecondary
    }

    private func count(_ title: String, _ n: Int) -> some View {
        HStack {
            Text(title).foregroundStyle(NordicCobalt.settingsSecondary)
            Spacer()
            Text("\(n)").monospacedDigit()
        }
        .font(.system(size: 11.5))
        .accessibilityElement(children: .combine)
    }

    private var footer: some View {
        VStack(spacing: 6) {
            HStack(spacing: 6) {
                Button("Schließen", action: close).keyboardShortcut(.cancelAction).buttonStyle(BarButtonStyle(kind: .quiet))
                BarDivider()
                Button { model.copyText() } label: {
                    Label(model.copied ? "Kopiert" : "Kopieren", systemImage: model.copied ? "checkmark" : "doc.on.doc")
                        .frame(minWidth: 80)  // Breite bleibt beim Wechsel zu „Kopiert“
                }
                .keyboardShortcut("c", modifiers: [.command, .shift])
                .buttonStyle(BarButtonStyle(kind: .pill))
                .help("Text kopieren (⇧⌘C)")
                .disabled(!model.canUse)
                Button("Als Textdatei", action: save)
                    .keyboardShortcut("s", modifiers: .command)
                    .buttonStyle(BarButtonStyle(kind: .primary))
                    .help("Als .txt in die Ablage legen (⌘S)")
                    .disabled(!model.canUse)
            }
            .glassCapsule()
            .animation(Motion.snappy, value: model.copied)
            if !model.message.isEmpty { Text(model.message).font(.caption).foregroundStyle(NordicCobalt.errorText) }
        }
    }
}
