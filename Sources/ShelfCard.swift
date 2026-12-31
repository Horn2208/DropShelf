import SwiftUI

/// Karte statt Quick-Look-Bild für Links (`.webloc`) und eigene Texte. Zeigt nur, was in der Datei steht, nie etwas aus dem Netz.
enum ShelfCard: Equatable, Sendable {
    case link(host: String, path: String?), text(String)

    private static let prefixBytes = 4096
    private static let maxDragBytes: Int64 = 1_000_000

    static func fits(_ url: URL) -> Bool { WebLink.isFile(url) || isOwnText(url) }

    /// Abgelegter Text, Notiz oder anderes Textergebnis direkt im Cache. Textdateien des Nutzers behalten Quick Look.
    static func isOwnText(_ url: URL) -> Bool {
        url.pathExtension.lowercased() == "txt" && Shelf.canonical(url.deletingLastPathComponent()) == Shelf.canonical(Shelf.cacheDir)
    }

    /// nil: nicht lesbar oder leer, dann bleibt es beim Quick-Look-Bild. Liest von der Platte, nicht auf dem Main-Thread aufrufen.
    static func read(_ url: URL) -> ShelfCard? {
        if WebLink.isFile(url) { return WebLink.read(url).map(parts) }
        guard isOwnText(url), let file = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? file.close() }
        return (try? file.read(upToCount: prefixBytes)).flatMap(decode).flatMap { snippet($0) }.map(ShelfCard.text)
    }

    /// Host ohne „www.“, mit Port. Gegen Täuschung: Punycode und Prozent-Kodierung bleiben stehen, ein Anmeldename fällt weg.
    static func parts(_ link: URL) -> ShelfCard {
        var host = (link.host ?? "").lowercased()
        if host.hasPrefix("www."), host.dropFirst(4).contains(".") { host.removeFirst(4) }
        let path = link.path(percentEncoded: true)
        return .link(host: host + (link.port.map { ":\($0)" } ?? ""), path: path.isEmpty || path == "/" ? nil : path)
    }

    /// Die ersten nicht leeren Zeilen, je höchstens 200 Zeichen (mehr passt auf keine Karte).
    static func snippet(_ text: String, lines: Int = 8) -> String? {
        let found = text.split(whereSeparator: \.isNewline).lazy
            .map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }.prefix(lines).map { String($0.prefix(200)) }
        return found.isEmpty ? nil : found.joined(separator: "\n")
    }

    /// Dateianfang als UTF-8; ein am Ende zerschnittenes Zeichen (höchstens 3 Bytes) fällt weg.
    static func decode(prefix: Data) -> String? {
        (0...3).lazy.compactMap { String(data: prefix.dropLast($0), encoding: .utf8) }.first
    }

    /// Was beim Herausziehen zusätzlich zur Datei mitgeht: Adresse bzw. ganzer Text. Über 1 MB nur die Datei, nie ein halber Text.
    static func dragTypes(_ url: URL) -> [(type: NSPasteboard.PasteboardType, value: String)] {
        if WebLink.isFile(url), let link = WebLink.read(url)?.absoluteString { return [(.URL, link), (.string, link)] }
        guard isOwnText(url), (1...maxDragBytes).contains(FileInfo.size(url)),
              let text = try? String(contentsOf: url, encoding: .utf8) else { return [] }
        return [(.string, text)]
    }

    /// Für VoiceOver.
    var label: String {
        switch self {
        case .link(let host, let path): "Link: \(host)\(path ?? "")"
        case .text(let s): "Text: \(s)"
        }
    }
}

/// Deckende Karte in der Größe eines `Thumb`. In Liste und Verlauf (unter 60 pt) nur das Symbol, Text wäre dort unlesbar.
struct ShelfCardView: View {
    let card: ShelfCard
    let maxW: CGFloat
    let maxH: CGFloat
    @Environment(\.colorScheme) private var scheme
    private var small: Bool { maxW < 60 }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 8, style: .continuous)
        content
            .frame(width: maxW, height: maxH)
            .background(NordicCobalt.milkyBase)
            .clipShape(shape)
            .overlay(shape.strokeBorder(NordicCobalt.hairline, lineWidth: 1))
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(card.label)
    }

    @ViewBuilder private var content: some View {
        switch card {
        case .link where small: symbol("link")
        case .text where small: symbol("text.alignleft")
        case .link(let host, let path):
            VStack(alignment: .leading, spacing: 2) {
                symbol("link")
                Spacer(minLength: 0)
                // Vorn kürzen: Die Endung sagt, wem die Seite gehört.
                Text(host).font(.system(size: 12, weight: .semibold)).minimumScaleFactor(0.8).truncationMode(.head)
                if let path { Text(path).font(.system(size: 10)).opacity(0.75) }
            }
            .lineLimit(1)
            .foregroundStyle(NordicCobalt.textPrimary)
            .padding(8)
            .frame(maxWidth: .infinity, alignment: .leading)
        case .text(let s):
            Text(s).font(.system(size: 9)).foregroundStyle(NordicCobalt.textPrimary)
                .padding(8)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
    }

    private func symbol(_ name: String) -> some View {
        Image(systemName: name).font(.system(size: small ? 13 : 16, weight: .semibold)).foregroundStyle(scheme == .dark ? NordicCobalt.highlight : NordicCobalt.accent)
    }
}
