import AppKit
import SwiftUI

/// Zustand des Fensters „Bezahl-QR“ (ohne Fenster testbar). Die Werte leben nur hier: nichts wird gespeichert oder protokolliert.
@MainActor final class InvoiceModel: ObservableObject {
    enum State: Equatable { case reading, done, failed(String) }
    enum Kind: CaseIterable {
        case recipient, iban, bic, amount, purpose
        var title: String {
            switch self {
            case .recipient: "Empfänger"
            case .iban: "IBAN"
            case .bic: "BIC"
            case .amount: "Betrag (€)"
            case .purpose: "Verwendungszweck"
            }
        }
    }
    /// Kennzeichnung unter einem Feld; nie nur Farbe.
    struct Mark: Equatable {
        enum Level { case plain, check, bad }
        let level: Level, text: String
        var symbol: String {
            switch level {
            case .plain: "text.magnifyingglass"
            case .check: "exclamationmark.triangle"
            case .bad: "xmark.octagon"
            }
        }
    }

    let source: URL
    private let copy: (Data) -> Void
    @Published private(set) var state = State.reading
    @Published private(set) var fields = Dictionary(uniqueKeysWithValues: Kind.allCases.map { ($0, Invoice.Field()) })
    @Published private var edited = Set<Kind>()
    @Published private(set) var warning: Invoice.Warning?
    @Published private(set) var note = ""
    @Published private(set) var copied = false
    private var rendered: (payload: String, image: CGImage?)?  // gilt nur für genau diesen Inhalt
    private var reset: Task<Void, Never>?

    init(url: URL, copy: @escaping (Data) -> Void = { InvoiceModel.copyConcealed($0) }) {
        source = url
        self.copy = copy
    }

    /// Lesen abseits des Main-Actors; Fenster zu: Ergebnis verfällt.
    func read() async {
        guard state == .reading else { return }
        let url = source
        let found = await Task.detached(priority: .userInitiated) {
            Swift.Result {
                let r = try TextRecognition.layout(url)
                return (Invoice(lines: r.lines, codes: r.codes), r.truncated)
            }
        }.value
        if !Task.isCancelled { finish(found) }
    }

    func finish(_ found: Swift.Result<(Invoice, Bool), Error>) {
        switch found {
        case .success(let (r, truncated)):
            fields = [.recipient: r.recipient, .iban: r.iban, .bic: r.bic, .amount: r.amount, .purpose: r.purpose]
            warning = r.warning
            note = [r.note, truncated ? "Nur die ersten \(TextRecognition.maxInvoicePages) Seiten gelesen." : nil].compactMap { $0 }.joined(separator: " ")
            state = .done
        case .failure(let error): state = .failed(error.localizedDescription)
        }
    }

    // MARK: Felder

    func text(_ k: Kind) -> String { fields[k]?.value ?? "" }

    /// Von Hand geändert oder aus den Funden gewählt: Der Zweifel ist geklärt, die Gültigkeit wird weiter geprüft.
    func edit(_ k: Kind, _ new: String, chosen: Bool = false) {
        guard chosen || new != text(k) else { return }  // SwiftUI meldet auch unveränderten Text
        fields[k]?.value = new
        fields[k]?.state = .ok
        fields[k]?.fromCode = false
        edited.insert(k)
        copied = false
    }

    var needsBIC: Bool { IBAN.needsBIC(text(.iban)) }
    private var visible: [Kind] { Kind.allCases.filter { $0 != .bic || needsBIC } }
    private func isBlank(_ k: Kind) -> Bool { Payment.line(text(k)).isEmpty }
    var withoutAmount: Bool { isBlank(.amount) }
    /// Mindestens ein Wert ist noch als unsicher markiert.
    var isDoubtful: Bool { visible.contains { if case .uncertain = fields[$0]?.state { true } else { false } } }

    private var amount: Swift.Result<Decimal?, Unclear> {
        if withoutAmount { return .success(nil) }
        switch Amount.parse(text(.amount)) {
        case .value(let d): return .success(d)
        case .ambiguous: return .failure(Unclear(errorDescription: "Der Betrag ist nicht eindeutig. Bitte mit Cent angeben, z. B. 1.234,00."))
        case .invalid: return .failure(Unclear(errorDescription: EPCError.amount.localizedDescription))
        }
    }
    struct Unclear: LocalizedError { let errorDescription: String? }

    func mark(_ k: Kind) -> Mark {
        let doubt: String? = if case .uncertain(let why) = fields[k]?.state { why } else { nil }
        if isBlank(k) {
            if let doubt { return Mark(level: .check, text: "Bitte prüfen: \(doubt)") }
            switch k {
            case .amount: return Mark(level: .check, text: "Fehlt")
            case .purpose: return Mark(level: .check, text: "Fehlt (freiwillig)")
            default: return Mark(level: .bad, text: "Fehlt")
            }
        }
        let bad: String? = switch k {
        case .recipient: Payment.line(text(k)).unicodeScalars.count > Payment.maxRecipient ? "Zu lang (höchstens \(Payment.maxRecipient) Zeichen)" : nil
        case .purpose: Payment.line(text(k)).unicodeScalars.count > Payment.maxPurpose ? "Zu lang (höchstens \(Payment.maxPurpose) Zeichen)" : nil
        case .bic: BIC.isValid(text(k)) ? nil : "Ungültiger BIC (8 oder 11 Zeichen)"
        case .amount: if case .failure = amount { "Kein eindeutiger Betrag" } else { nil }
        case .iban:
            switch IBAN.check(text(k)) {
            case nil: nil
            case .checksum: "Ungültige Prüfsumme"
            case .length(let n): "Falsche Länge (\(n) Zeichen nötig)"
            case .country(let c): "\(c) gehört nicht zum SEPA-Raum"
            case .format, .empty: "Ungültige Zeichen oder unvollständig"
            }
        }
        if let bad { return Mark(level: .bad, text: bad) }
        if let doubt { return Mark(level: .check, text: "Bitte prüfen: \(doubt)") }
        let from = edited.contains(k) ? "Von dir eingegeben" : fields[k]?.fromCode == true ? "Aus dem Bezahl-Code der Rechnung" : "Aus der Rechnung gelesen"
        return Mark(level: .plain, text: k == .iban ? "\(from), Prüfsumme stimmt" : from)
    }

    // MARK: Code

    /// Immer aus den aktuellen Feldern gebaut, nie aufgehoben.
    var code: Swift.Result<String, Error> {
        Swift.Result {
            try Payment(recipient: text(.recipient), iban: text(.iban), bic: text(.bic), amount: amount.get(), purpose: text(.purpose)).payload()
        }
    }

    var image: CGImage? {
        guard let payload = try? code.get() else { return nil }
        if rendered?.payload != payload { rendered = (payload, QRCode.image(payload, maxModules: QRCode.maxEPCModules)) }
        return rendered?.image
    }

    /// Warum es keinen Code gibt; leer: Es gibt einen.
    var problem: String {
        if case .failure(let e) = code { return e.localizedDescription }
        return image == nil ? "Der QR-Code konnte nicht erstellt werden." : ""
    }

    func copyCode() {
        guard let png = image.flatMap(QRCode.png) else { return }
        copy(png)
        copied = true
        reset?.cancel()
        reset = Task { [weak self] in
            try? await Task.sleep(for: .seconds(1.5))
            if !Task.isCancelled { self?.copied = false }
        }
    }

    /// Als vertraulich markiert: Der eigene Verlauf und andere Zwischenablage-Programme lassen das Bild aus.
    static func copyConcealed(_ png: Data, to pb: NSPasteboard = .general) {
        let item = NSPasteboardItem()
        item.setData(png, forType: .png)
        item.setData(Data(), forType: .init("org.nspasteboard.ConcealedType"))
        pb.clearContents()
        pb.writeObjects([item])
    }
}

/// QR-Bild auf weißer Fläche, auch im Dunkelmodus.
private struct QRImage: View {
    let image: CGImage, label: String
    var body: some View {
        Image(decorative: image, scale: 1).resizable().interpolation(.high).scaledToFit()
            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            .accessibilityElement()
            .accessibilityLabel(label)
            .accessibilityAddTraits(.isImage)
    }
}

struct InvoiceWindowView: View {
    static let hint = "Bitte Empfänger, IBAN und Betrag mit der Rechnung vergleichen."
    @ObservedObject var model: InvoiceModel
    let close: () -> Void
    @FocusState private var focus: InvoiceModel.Kind?

    var body: some View {
        VStack(spacing: 12) {
            HStack(spacing: 12) {
                FilePreview(url: model.source)
                VStack(spacing: 12) {
                    ScrollView { fields }.scrollBounceBehavior(.basedOnSize)
                    code
                }
                .frame(width: 400)
            }
            footer
        }
        .padding(14)
        .task { await model.read() }
        .onChange(of: model.state) { _, s in
            switch s {
            case .reading: break
            case .done: AccessibilityNotification.Announcement([model.warning?.text, "Rechnung gelesen.", Self.hint].compactMap { $0 }.joined(separator: " ")).post()
            case .failed(let why): AccessibilityNotification.Announcement("Rechnung nicht lesbar: \(why)").post()
            }
        }
        .onChange(of: focus) { old, _ in  // erst nach dem Tippen gruppieren, sonst springt die Einfügemarke
            if old == .iban, IBAN.check(model.text(.iban)) == nil { model.edit(.iban, IBAN.grouped(model.text(.iban))) }
        }
    }

    // MARK: Werte

    private var fields: some View {
        EditorCard(title: "Zahlungsdaten") {
            if let w = model.warning {
                label("exclamationmark.triangle.fill", w.text, NordicCobalt.warningText).font(.system(size: 12.5, weight: .semibold))
                    .padding(8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(NordicCobalt.warning.opacity(0.14)))
            }
            switch model.state {
            case .reading:
                HStack(spacing: 6) {
                    ProgressView().controlSize(.small)
                    Text("Rechnung wird gelesen …").foregroundStyle(NordicCobalt.settingsSecondary)
                }
                .font(.system(size: 11.5)).accessibilityElement(children: .combine)
            case .failed(let why): label("xmark.octagon", "Rechnung nicht lesbar: \(why) Du kannst die Werte selbst eintragen.", NordicCobalt.errorText)
            case .done: if !model.note.isEmpty { label("info.circle", model.note, NordicCobalt.settingsSecondary) }
            }
            ForEach(InvoiceModel.Kind.allCases.filter { $0 != .bic || model.needsBIC }, id: \.self) { row($0) }
        }
    }

    private func row(_ k: InvoiceModel.Kind) -> some View {
        let mark = model.mark(k), candidates = model.fields[k]?.candidates ?? []
        return HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text(k.title).font(.system(size: 11.5)).foregroundStyle(NordicCobalt.settingsSecondary)
                .frame(width: 116, alignment: .leading).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 4) {
                    TextField("", text: Binding(get: { model.text(k) }, set: { model.edit(k, $0) }), axis: k == .purpose || k == .recipient ? .vertical : .horizontal)
                        .labelsHidden()
                        .textFieldStyle(.plain)
                        .lineLimit(1...3)
                        .autocorrectionDisabled()
                        .font(.system(size: 13)).monospacedDigit()
                        .focused($focus, equals: k)
                        .accessibilityLabel(k.title)
                        .accessibilityValue(model.text(k))
                        .accessibilityHint(model.state == .reading ? "" : mark.text)
                    if !candidates.isEmpty {
                        Menu {
                            ForEach(candidates, id: \.self) { c in Button(c) { model.edit(k, c, chosen: true) } }
                        } label: { Image(systemName: "list.bullet") }
                            .menuStyle(.borderlessButton).fixedSize()
                            .help("Gefundene Werte").accessibilityLabel("Gefundene Werte für \(k.title)")
                    }
                }
                .padding(.horizontal, 8).padding(.vertical, 5)
                .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.primary.opacity(0.05)))
                .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(focus == k ? NordicCobalt.accent : .clear, lineWidth: 1.5).allowsHitTesting(false))
                if model.state != .reading { label(mark.symbol, mark.text, color(mark.level)).accessibilityHidden(true) }
            }
        }
        .disabled(model.state == .reading)
    }

    private func color(_ l: InvoiceModel.Mark.Level) -> Color {
        switch l {
        case .plain: NordicCobalt.settingsSecondary
        case .check: NordicCobalt.warningText
        case .bad: NordicCobalt.errorText
        }
    }

    private func label(_ symbol: String, _ text: String, _ color: Color) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 4) {
            Image(systemName: symbol).accessibilityHidden(true)
            Text(text).fixedSize(horizontal: false, vertical: true)
        }
        .font(.system(size: 11)).foregroundStyle(color)
    }

    // MARK: Code

    private var code: some View {
        EditorCard(title: "Bezahl-Code") {
            HStack(alignment: .top, spacing: 12) {
                Group {
                    if let image = model.image { QRImage(image: image, label: "Bezahl-Code als QR-Code") }
                    else {
                        RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.primary.opacity(0.05))
                            .overlay(Image(systemName: "qrcode").font(.system(size: 34)).foregroundStyle(NordicCobalt.settingsSecondary.opacity(0.5)))
                            .accessibilityHidden(true)
                    }
                }
                .frame(width: 180, height: 180)
                VStack(alignment: .leading, spacing: 8) {
                    if model.state != .reading {
                        if !model.problem.isEmpty {
                            label("xmark.octagon", "Noch kein Code: \(model.problem)", NordicCobalt.errorText)
                        } else {
                            if model.withoutAmount { label("exclamationmark.triangle", "Ohne Betrag – in der Banking-App eintragen", NordicCobalt.warningText) }
                            if model.isDoubtful { label("exclamationmark.triangle", "Enthält Werte, die du noch prüfen musst.", NordicCobalt.warningText) }
                        }
                    }
                    Text(Self.hint).font(.system(size: 12.5, weight: .semibold)).foregroundStyle(NordicCobalt.textPrimary)
                        .fixedSize(horizontal: false, vertical: true)
                    Text("DropShelf löst keine Zahlung aus.").font(.system(size: 11)).foregroundStyle(NordicCobalt.settingsSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    private var footer: some View {
        HStack(spacing: 6) {
            Button("Schließen", action: close).keyboardShortcut(.cancelAction).buttonStyle(BarButtonStyle(kind: .quiet))
            BarDivider()
            Button { model.copyCode() } label: {
                Label(model.copied ? "Kopiert" : "Code kopieren", systemImage: model.copied ? "checkmark" : "doc.on.doc").frame(minWidth: 116)
            }
            .keyboardShortcut("c", modifiers: [.command, .shift])
            .buttonStyle(BarButtonStyle(kind: .primary))
            .help("QR-Code als Bild kopieren (⇧⌘C)")
            .disabled(model.image == nil)
        }
        .glassCapsule()
        .animation(Motion.snappy, value: model.copied)
    }
}

// MARK: - Link

/// Link aus einer `.webloc` (XML oder binär), nur http und https.
enum WebLink {
    struct Unreadable: LocalizedError { let errorDescription: String? = "Darin steckt kein http- oder https-Link." }

    static func isFile(_ url: URL) -> Bool { url.pathExtension.lowercased() == "webloc" }

    static func read(_ url: URL) -> URL? {
        let started = url.startAccessingSecurityScopedResource()
        defer { if started { url.stopAccessingSecurityScopedResource() } }
        guard let data = try? Data(contentsOf: url),
              let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
              let s = plist["URL"] as? String, case .link(let link) = TextRecognition.classify(payload: s) else { return nil }
        return link
    }
}

struct LinkWindowView: View {
    let link: URL
    let deliver: (URL) -> Void
    let close: () -> Void
    private let image: CGImage?
    @State private var copied = false
    @State private var message = ""

    init(link: URL, deliver: @escaping (URL) -> Void, close: @escaping () -> Void) {
        self.link = link; self.deliver = deliver; self.close = close
        image = QRCode.image(link.absoluteString)
    }

    var body: some View {
        VStack(spacing: 12) {
            EditorCard(title: "QR-Code") {
                Group {
                    if let image { QRImage(image: image, label: "QR-Code für \(link.absoluteString)") }
                    else {
                        Label("Der Link ist zu lang für einen QR-Code.", systemImage: "xmark.octagon")
                            .font(.system(size: 12.5)).foregroundStyle(NordicCobalt.errorText)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                ScrollView {
                    Text(link.absoluteString).font(.system(size: 12)).foregroundStyle(NordicCobalt.textPrimary)
                        .textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(height: 48)
            }
            HStack(spacing: 6) {
                Button("Schließen", action: close).keyboardShortcut(.cancelAction).buttonStyle(BarButtonStyle(kind: .quiet))
                BarDivider()
                Button(action: copy) {
                    Label(copied ? "Kopiert" : "Kopieren", systemImage: copied ? "checkmark" : "doc.on.doc").frame(minWidth: 80)
                }
                .keyboardShortcut("c", modifiers: [.command, .shift])
                .buttonStyle(BarButtonStyle(kind: .pill))
                .help("QR-Code als Bild kopieren (⇧⌘C)")
                .disabled(image == nil)
                Button("Als PNG", action: save)
                    .keyboardShortcut("s", modifiers: .command)
                    .buttonStyle(BarButtonStyle(kind: .primary))
                    .help("Als PNG in die Ablage legen (⌘S)")
                    .disabled(image == nil)
            }
            .glassCapsule()
            .animation(Motion.snappy, value: copied)
            if !message.isEmpty { Text(message).font(.caption).foregroundStyle(NordicCobalt.errorText) }
        }
        .padding(14)
        .task(id: copied) {
            guard copied else { return }
            try? await Task.sleep(for: .seconds(1.5))
            copied = false
        }
    }

    private func copy() {
        guard let png = image.flatMap(QRCode.png) else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setData(png, forType: .png)
        copied = true
    }

    private func save() {
        guard let png = image.flatMap(QRCode.png), let file = Shelf.cacheFile("QR \(link.host ?? "Link")", "png", png) else {
            message = "Speichern fehlgeschlagen."
            return
        }
        deliver(file)
    }
}
