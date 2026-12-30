import SwiftUI
import AppKit

/// Erscheinungsbild der App (System, Hell oder Dunkel), gespeichert in UserDefaults.
enum AppAppearance: String, CaseIterable {
    case system, light, dark
    static let key = "appAppearance"
    var title: String {
        switch self {
        case .system: "System"
        case .light: "Hell"
        case .dark: "Dunkel"
        }
    }
    @MainActor static func apply(_ raw: String? = UserDefaults.standard.string(forKey: key)) {
        switch AppAppearance(rawValue: raw ?? "system") ?? .system {
        case .system: NSApp.appearance = nil
        case .light: NSApp.appearance = NSAppearance(named: .aqua)
        case .dark: NSApp.appearance = NSAppearance(named: .darkAqua)
        }
    }
}

/// Farb-Tokens des Designs "Nordic Cobalt". Dark/Light folgen dem Erscheinungsbild.
enum NordicCobalt {
    private static func hex(_ h: UInt32, _ a: CGFloat = 1) -> NSColor {
        NSColor(srgbRed: CGFloat((h >> 16) & 255) / 255, green: CGFloat((h >> 8) & 255) / 255, blue: CGFloat(h & 255) / 255, alpha: a)
    }
    private static func dynamic(_ name: String, dark: NSColor, light: NSColor) -> Color {
        Color(nsColor: NSColor(name: NSColor.Name(name)) { $0.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? dark : light })
    }

    static let accent = Color(nsColor: hex(0x2563EB))
    static let highlight = Color(nsColor: hex(0x38BDF8))
    static let tint = Color(nsColor: hex(0x2563EB, 0.12))

    static let canvas = dynamic("nc.canvas", dark: hex(0x181B20), light: hex(0xF4F3EF))
    static let panel = dynamic("nc.panel", dark: hex(0x1E222A, 0.78), light: hex(0xFFFFFF, 0.82))
    static let card = dynamic("nc.card", dark: hex(0x262B35), light: hex(0xECEAE4))
    static let hairline = dynamic("nc.hairline", dark: hex(0xFFFFFF, 0.10), light: hex(0x181B20, 0.10))
    static let textPrimary = dynamic("nc.text1", dark: hex(0xF8FAFC), light: hex(0x181B20))
    static let textSecondary = dynamic("nc.text2", dark: hex(0x94A3B8), light: hex(0x64748B))

    /// Fester Grauton für den leeren Zustand der Ablage (~4,5:1 gegen Weiß und Schwarz), unabhängig von Erscheinungsbild und Glas.
    static let emptyHint = Color(nsColor: hex(0x767676))

    static let success = Color(nsColor: hex(0x16A34A))
    static let warning = Color(nsColor: hex(0xD97706))
    static let error = Color(nsColor: hex(0xDC2626))
}

// MARK: - Glas- und Milchglas-Varianten (nur für Einstellungen und Bearbeitungs-Fenster, nicht für Shelf/Menüs)

extension NordicCobalt {
    /// Tiefes Kobalt-Blau, z.B. als Unterlage für Leuchteffekte.
    static let deep = Color(nsColor: hex(0x0A1233))
    /// Deckende Grundfläche der Bearbeitungs-Fenster: helles Milchgrau bzw. dunkles Schiefer.
    static let milkyBase = dynamic("nc.milky", dark: hex(0x1E222A), light: hex(0xF1F3F7))
    /// Vertiefung hinter Vorschau und Zeitleiste: dunkler als das Fenster, in Hell und Dunkel.
    static let well = dynamic("nc.well", dark: hex(0x000000, 0.34), light: hex(0x181B20, 0.10))
    /// Abdeckung außerhalb des gewählten Ausschnitts.
    static let dimmed = dynamic("nc.dimmed", dark: hex(0x101216, 0.72), light: hex(0xE6E4DE, 0.78))
    static let metalHi = Color(nsColor: hex(0xCBD5E1))
    static let metalLo = Color(nsColor: hex(0x94A3B8))
}

/// Echtes Hintergrund-Material (verschwommener Desktop dahinter). Braucht ein transparentes Fenster.
private struct BehindWindowBlur: NSViewRepresentable {
    func makeNSView(context: Context) -> NSVisualEffectView {
        let v = NSVisualEffectView()
        v.material = .hudWindow
        v.blendingMode = .behindWindow
        v.state = .active
        return v
    }
    func updateNSView(_ v: NSVisualEffectView, context: Context) {}
}

/// Milchglas für Notiz- und Willkommensfenster: Blur, darüber eine helle, leicht kobaltgetönte Schicht mit viel Deckkraft, Lichtkante oben.
private struct MilkyCobalt: ViewModifier {
    @Environment(\.colorScheme) private var scheme
    func body(content: Content) -> some View {
        let dark = scheme == .dark
        content.background {
            ZStack {
                BehindWindowBlur()
                (dark ? Color.white.opacity(0.16) : Color.white.opacity(0.62))  // Milch
                NordicCobalt.accent.opacity(dark ? 0.10 : 0.06)
                LinearGradient(colors: [.white.opacity(dark ? 0.10 : 0.30), .clear], startPoint: .top, endPoint: .center)
                VStack(spacing: 0) {  // Lichtkante
                    LinearGradient(colors: [.white.opacity(0.0), .white.opacity(dark ? 0.35 : 0.9), .white.opacity(0.0)],
                                   startPoint: .leading, endPoint: .trailing).frame(height: 1)
                    Spacer()
                }
            }
            .ignoresSafeArea()
        }
    }
}

// MARK: - Bedienleiste ("Armatur") der Bearbeitungsfenster

/// Schwebende Glas-Kapsel mit Lichtkante und Schatten.
private struct GlassCapsule: ViewModifier {
    @Environment(\.colorScheme) private var scheme
    func body(content: Content) -> some View {
        content
            .padding(.horizontal, 10).padding(.vertical, 8)
            .background {
                Capsule(style: .continuous).fill(.ultraThinMaterial)
                    .overlay(Capsule(style: .continuous).fill(Color.white.opacity(scheme == .dark ? 0.06 : 0.35)))
                    .overlay(Capsule(style: .continuous).strokeBorder(LinearGradient(colors: [.white.opacity(scheme == .dark ? 0.35 : 0.9), .white.opacity(0.08)],
                                                                   startPoint: .top, endPoint: .bottom), lineWidth: 1))
                    .shadow(color: .black.opacity(0.18), radius: 12, y: 5)
            }
    }
}

/// Gemeinsame Optik der Leistenknöpfe: Klick skaliert leicht herunter (nicht bei „Bewegung reduzieren“).
struct BarButtonStyle: ButtonStyle {
    enum Kind { case icon, pill, primary, quiet }
    let kind: Kind
    @Environment(\.isEnabled) private var enabled
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hover = false

    func makeBody(configuration: Configuration) -> some View {
        let dark = scheme == .dark
        let label = configuration.label
            .font(.system(size: 12.5, weight: kind == .icon ? .regular : .medium))
            .foregroundStyle(kind == .primary ? Color.white : NordicCobalt.textPrimary)
            .padding(.horizontal, kind == .icon ? 0 : 14)
            .frame(width: kind == .icon ? 30 : nil, height: 30)
        return label
            .background {
                Capsule(style: .continuous).fill(fill(dark: dark, pressed: configuration.isPressed))
                    .overlay(Capsule(style: .continuous).strokeBorder(kind == .primary ? Color.white.opacity(0.35) : NordicCobalt.hairline, lineWidth: 1))
            }
            .opacity(enabled ? 1 : 0.4)
            .scaleEffect(configuration.isPressed && !reduceMotion ? 0.95 : 1)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: configuration.isPressed)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.15), value: hover)
            .onHover { hover = $0 }
            .contentShape(Capsule(style: .continuous))
    }

    private func fill(dark: Bool, pressed: Bool) -> AnyShapeStyle {
        if kind == .primary {
            let o = pressed ? 0.85 : (hover && enabled ? 1 : 0.92)
            return AnyShapeStyle(NordicCobalt.accent.opacity(o))
        }
        let base = dark ? 0.10 : 0.45
        let boost = pressed ? 0.18 : (hover && enabled ? 0.12 : 0)
        return AnyShapeStyle(Color.white.opacity(base + boost))
    }
}

/// Breite der Spalte mit den Karten rechts neben der Vorschau.
let editorInspectorWidth = 200.0

/// Karte der Bearbeitungsfenster: Überschrift und Inhalt.
struct EditorCard<Content: View>: View {
    let title: String
    @ViewBuilder let content: Content

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(.system(size: 12, weight: .medium)).foregroundStyle(NordicCobalt.settingsSecondary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityAddTraits(.isHeader)
            content
        }
        .padding(12)
        .background(shape.fill(NordicCobalt.card))
        .overlay(shape.strokeBorder(NordicCobalt.hairline, lineWidth: 1).allowsHitTesting(false))
    }
}

/// Zeile einer Karte: Bezeichnung links, Wert rechts.
struct EditorRow: View {
    let title: String, value: String
    init(_ title: String, _ value: String) { self.title = title; self.value = value }

    var body: some View {
        HStack {
            Text(title).foregroundStyle(NordicCobalt.settingsSecondary)
            Spacer()
            Text(value).foregroundStyle(NordicCobalt.textPrimary).monospacedDigit()
        }
        .font(.system(size: 11.5)).lineLimit(1)
        .accessibilityElement(children: .combine)
    }
}

/// Fußzeile der Bearbeitungsfenster: ruhiger Hinweis oder Meldung links, Knöpfe rechts.
struct EditorFooter<Buttons: View>: View {
    var hint = ""
    var color = NordicCobalt.settingsSecondary
    @ViewBuilder let buttons: Buttons

    var body: some View {
        HStack(spacing: 8) {
            Text(hint).font(.system(size: 11.5)).foregroundStyle(color).lineLimit(2).help(hint)
            Spacer(minLength: 8)
            buttons.fixedSize()
        }
    }
}

/// Dünne senkrechte Trennlinie zwischen Werkzeugen und Aktionen.
struct BarDivider: View {
    var body: some View { Rectangle().fill(NordicCobalt.hairline).frame(width: 1, height: 20).padding(.horizontal, 4) }
}

extension View {
    /// Füllt den Platz der Vorschau und legt sie in eine dunklere Vertiefung.
    func editorWell() -> some View {
        frame(maxWidth: .infinity, maxHeight: .infinity).padding(10)
            .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(NordicCobalt.well))
    }
    /// Milchglas-Hintergrund (Blur + helle Milchschicht) mit Kobalt-Ton.
    func milkyCobalt() -> some View { modifier(MilkyCobalt()) }
    /// Schwebende Glas-Kapsel für die Bedienleiste.
    func glassCapsule() -> some View { modifier(GlassCapsule()) }
}

extension NordicCobalt {
    /// Kobalt gewählter Pillen und des Namenskarten-Bands: eine Stufe tiefer als `accent`, weiße Schrift darauf ≥ 4,5:1.
    static let accentPill = Color(nsColor: hex(0x1D4ED8))
    /// Kobalt für das Symbol der gewählten Seitenleisten-Zeile auf dem grauen Kästchen: ≥ 3:1 (im Dunkeln eine hellere Stufe).
    static let accentIcon = dynamic("nc.accentIcon", dark: hex(0x93C5FD), light: hex(0x1D4ED8))
    /// Zweitrangige Schrift in den Einstellungen: ≥ 4,5:1 auf Fenster und Karten (das System-Grau `.secondary` erreicht das nicht).
    static let settingsSecondary = dynamic("nc.settings2", dark: hex(0xA3ABB6), light: hex(0x4A515C))
    /// Warn-/Fehlertext mit ≥ 4,5:1 (die Grundfarben sind im Hellen zu blass).
    static let warningText = dynamic("nc.warnText", dark: hex(0xD97706), light: hex(0x92400E))
    static let errorText = dynamic("nc.errText", dark: hex(0xF87171), light: hex(0xB91C1C))
}
