import SwiftUI
import AppKit

// MARK: - Farben

private func hex(_ h: UInt32, _ a: CGFloat = 1) -> NSColor {
    NSColor(srgbRed: CGFloat((h >> 16) & 255) / 255, green: CGFloat((h >> 8) & 255) / 255, blue: CGFloat(h & 255) / 255, alpha: a)
}
private func dynamic(_ name: String, dark: NSColor, light: NSColor) -> Color {
    Color(nsColor: NSColor(name: NSColor.Name(name)) { $0.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? dark : light })
}

/// Alu-Töne, die dem Erscheinungsbild folgen (hell: Silber, dunkel: Space Grau). Text-Töne halten ≥ 4,5:1 auf dem Metall.
public extension Color {
    /// Fensterfläche.
    static let aluWindow = dynamic("alu.window", dark: hex(0x45484D), light: hex(0xC9CED6))
    /// Erhabene Teile (Pillen, Chips): eine Stufe heller als das Fenster. Standardton von `AluChip`.
    static let aluRaised = dynamic("alu.raised", dark: hex(0x53575D), light: hex(0xDDE1E7))
    /// Polierte Auswahl: noch eine Stufe heller.
    static let aluPolished = dynamic("alu.polished", dark: hex(0x5A5E65), light: hex(0xEEF0F4))
    /// Schrift direkt auf dem Alu, ≥ 4,5:1 auch im Glanzstreifen.
    static let aluText = dynamic("alu.text", dark: hex(0xF5F7FA), light: hex(0x1A1D22))
    /// Zweitrangige Schrift in eingelassenen Flächen (`aluInset`); nicht direkt aufs Alu setzen.
    static let aluTextSecondary = dynamic("alu.text2", dark: hex(0xA3ABB6), light: hex(0x4A515C))
    /// Ruhiger Boden eingelassener Flächen: deckt den Schliff fast ganz ab.
    static let aluInsetFill = dynamic("alu.inset", dark: hex(0x1B1D21, 0.88), light: hex(0xF3F4F6, 0.88))
    /// Standard-Akzent gewählter Pillen: tiefes Blau, weiße Schrift darauf ≥ 4,5:1. Per Parameter ersetzbar.
    static let aluAccent = Color(nsColor: hex(0x1D4ED8))
}

// MARK: - Eingelassene Fläche

/// Weiche Glanzkurve als Verlauf (für Kanten, die dem Licht folgen).
private func aluPeak(_ c: Double, base: Double, width: Double) -> Gradient {
    Gradient(stops: stride(from: 0.0, through: 1.0, by: 0.1).map { l in
        .init(color: .white.opacity(base + (1 - base) * exp(-pow((l - c) / width, 2) / 2)), location: l) })
}

/// Ins Metall eingelassene, ruhige Fläche für Text und Bedienelemente: Innenschatten oben, feine Kante,
/// helle Lichtkante unten am Rand, am hellsten dort, wo das Licht steht.
private struct AluInset<S: InsettableShape>: ViewModifier {
    let shape: S
    let fill: Color
    @Environment(\.colorScheme) private var scheme
    @Environment(\.aluLight) private var light
    func body(content: Content) -> some View {
        let dark = scheme == .dark
        content.background {
            shape.fill(fill.shadow(.inner(color: .black.opacity(dark ? 0.6 : 0.28), radius: 2.5, y: 1.5)))
                .overlay {
                    shape.strokeBorder(LinearGradient(stops: [.init(color: .clear, location: 0.5), .init(color: .white.opacity(dark ? 0.2 : 0.8), location: 1)],
                                                      startPoint: .top, endPoint: .bottom), lineWidth: 1)
                        .mask(LinearGradient(gradient: aluPeak(aluHighlight(light), base: 0.45, width: 0.3), startPoint: .leading, endPoint: .trailing))
                }
                .overlay(shape.strokeBorder(Color.black.opacity(dark ? 0.45 : 0.16), lineWidth: 0.5))
        }
    }
}

public extension View {
    /// Legt den Inhalt in eine ins Alu eingelassene, ruhige Fläche (Form `shape`, G2-Rundung übergeben).
    func aluInset<S: InsettableShape>(_ shape: S, fill: Color = .aluInsetFill) -> some View { modifier(AluInset(shape: shape, fill: fill)) }
}

// MARK: - Flache Alu-Teile: Chip, Druck, Pillen

private struct AluPressedKey: EnvironmentKey { static let defaultValue = false }
public extension EnvironmentValues {
    /// Wahr, solange der umgebende Knopf (`AluPressStyle`) gedrückt ist: `AluChip` und `AluSurface` darin reagieren.
    var aluPressed: Bool { get { self[AluPressedKey.self] } set { self[AluPressedKey.self] = newValue } }
}

/// Knopfstil für Alu-Teile, deren Fläche im Label liegt: gibt den Druckzustand an `AluChip`/`AluSurface` weiter.
public struct AluPressStyle: ButtonStyle {
    public init() {}
    public func makeBody(configuration: Configuration) -> some View {
        configuration.label.environment(\.aluPressed, configuration.isPressed)
    }
}

/// Flache, ruhige Fläche: leises Alu (oder flacher Akzent), feine helle Oberkante, zarte Kontur, kleiner weicher Schatten.
/// Gedrückt nur leicht dunkler. Keine Wölbung, keine Fase.
public struct AluChip<S: InsettableShape>: View {
    let shape: S
    var tone: Color
    var accent: Color?
    var shadow: Bool
    var pressed: Bool
    @Environment(\.colorScheme) private var scheme
    @Environment(\.aluPressed) private var pressedByButton

    /// - Parameters:
    ///   - tone: Alu-Ton der Fläche.
    ///   - accent: Statt Alu flach in dieser Farbe füllen (z. B. gewählter Zustand).
    ///   - shadow: Kleiner Schatten unter dem Chip.
    ///   - pressed: Gedrückt zeigen (auch automatisch in einem Knopf mit `AluPressStyle`).
    public init(shape: S, tone: Color = .aluRaised, accent: Color? = nil, shadow: Bool = true, pressed: Bool = false) {
        self.shape = shape; self.tone = tone; self.accent = accent; self.shadow = shadow; self.pressed = pressed
    }

    public var body: some View {
        let dark = scheme == .dark, down = pressed || pressedByButton, filled = accent != nil
        ZStack {
            if let accent { shape.fill(accent) }
            else { AluSurface(shape: shape, tone: tone, gloss: dark ? 0.15 : 0.45, edges: false, curvature: 0, brushing: 0.5) }
            shape.strokeBorder(LinearGradient(colors: [.white.opacity(filled ? 0.22 : (dark ? 0.14 : 0.7)), .clear], startPoint: .top, endPoint: .center), lineWidth: 1)
            shape.strokeBorder(Color.black.opacity(dark ? 0.45 : (filled ? 0.22 : 0.14)), lineWidth: 0.5)
            if down { shape.fill(Color.black.opacity(dark ? 0.2 : 0.08)) }
        }
        .shadow(color: .black.opacity(shadow && !down ? (dark ? 0.3 : 0.1) : 0), radius: 2, y: 1)
        .allowsHitTesting(false)
    }
}

/// Pille als echter Schalter (Tab, Leertaste, VoiceOver „an/aus“): aus = leises Alu, an = flacher Akzent mit weißer Schrift.
public struct AluPillToggleStyle: ToggleStyle {
    var accent: Color
    var trailing: CGFloat
    var forcePressed: Bool

    /// - Parameters:
    ///   - accent: Füllung im Zustand „an“.
    ///   - trailing: Innenabstand rechts (mehr Platz z. B. für ein „×“ darüber).
    ///   - forcePressed: Dauerhaft gedrückt zeigen (Vorschau, Screenshots).
    public init(accent: Color = .aluAccent, trailing: CGFloat = 12, forcePressed: Bool = false) {
        self.accent = accent; self.trailing = trailing; self.forcePressed = forcePressed
    }

    public func makeBody(configuration: Configuration) -> some View {
        Button { configuration.isOn.toggle() } label: { configuration.label }
            .buttonStyle(AluPillButtonStyle(isOn: configuration.isOn, accent: accent, trailing: trailing, forcePressed: forcePressed))
            .accessibilityValue(configuration.isOn ? "an" : "aus")
            .accessibilityAddTraits(configuration.isOn ? .isSelected : [])
    }
}

private struct AluPillButtonStyle: ButtonStyle {
    let isOn: Bool
    let accent: Color
    let trailing: CGFloat
    let forcePressed: Bool

    func makeBody(configuration: Configuration) -> some View {
        let pill = Capsule(style: .continuous)
        return configuration.label
            .foregroundStyle(isOn ? Color.white : Color.aluText)
            .padding(.leading, 12).padding(.trailing, trailing).padding(.vertical, 6)
            .background(AluChip(shape: pill, accent: isOn ? accent : nil, pressed: configuration.isPressed || forcePressed))
            .contentShape(pill)
    }
}

// MARK: - Pillen-Auswahl

/// Phasen der gewählten Pille beim Wechsel: löst sich als Glas-Linse, streckt sich unterwegs, federt zurück.
private enum LensPhase {
    case rest, lift, travel
    var glass: Bool { self != .rest }
    var scale: CGSize {
        switch self {
        case .rest: CGSize(width: 1, height: 1)
        case .lift: CGSize(width: 1.05, height: 1.05)
        case .travel: CGSize(width: 1.12, height: 0.94)
        }
    }
}

/// Klare Glas-Linse mit Lichtkante oben und feinem Schatten. Mit Liquid Glass (macOS 26) bricht sie den Inhalt darunter;
/// sonst Material + heller Verlauf als Ersatz.
private struct AluLens<S: InsettableShape>: View {
    let shape: S
    @Environment(\.colorScheme) private var scheme
    var body: some View {
        let dark = scheme == .dark
        Group {
            if #available(macOS 26, *) { Color.clear.glassEffect(.clear, in: shape) }
            else {
                shape.fill(.ultraThinMaterial).opacity(0.65)
                    .overlay(shape.fill(LinearGradient(colors: [.white.opacity(dark ? 0.14 : 0.34), .white.opacity(0.04)], startPoint: .top, endPoint: .bottom)))
            }
        }
        .overlay(shape.strokeBorder(LinearGradient(colors: [.white.opacity(dark ? 0.45 : 0.9), .white.opacity(0.08)], startPoint: .top, endPoint: .bottom), lineWidth: 1))
        .shadow(color: .black.opacity(dark ? 0.35 : 0.16), radius: 5, y: 2.5)
    }
}

private struct PillFrames: PreferenceKey {
    static let defaultValue: [String: CGRect] = [:]
    static func reduce(value: inout [String: CGRect], nextValue: () -> [String: CGRect]) { value.merge(nextValue()) { $1 } }
}

/// Waagerechte Pillen-Auswahl (eine aus mehreren): nicht gewählte Pillen sind leises Alu (`AluChip`), die gewählte ist flacher
/// Akzent, der beim Wechsel kurz zur Glas-Linse wird und hinübergleitet. „Bewegung reduzieren“: nur Überblenden.
public struct AluPillPicker: View {
    let options: [(id: String, title: String)]
    @Binding var selection: String
    var accent: Color
    @State private var frames: [String: CGRect] = [:]
    @State private var lens = LensPhase.rest
    @State private var lensRun = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// - Parameters:
    ///   - options: Kennung und Titel je Pille, in Anzeigereihenfolge.
    ///   - selection: Kennung der gewählten Pille.
    ///   - accent: Füllung der gewählten Pille.
    public init(options: [(id: String, title: String)], selection: Binding<String>, accent: Color = .aluAccent) {
        self.options = options; self._selection = selection; self.accent = accent
    }

    public var body: some View {
        let pill = Capsule(style: .continuous)
        HStack(spacing: 6) {
            ForEach(options, id: \.id) { opt in
                let active = opt.id == selection && !lens.glass
                Button { pick(opt.id) } label: {
                    Text(opt.title)
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(active ? Color.white : Color.aluText)
                        .padding(.horizontal, 12).padding(.vertical, 5)
                        .background {
                            AluChip(shape: pill)
                                .opacity(active ? 0 : 1)
                                .background(GeometryReader { g in Color.clear.preference(key: PillFrames.self, value: [opt.id: g.frame(in: .named("aluPillPicker"))]) })
                        }
                        .contentShape(pill)
                }
                .buttonStyle(AluPressStyle())
                .accessibilityAddTraits(opt.id == selection ? .isSelected : [])
            }
        }
        .coordinateSpace(name: "aluPillPicker")
        .onPreferenceChange(PillFrames.self) { f in MainActor.assumeIsolated { frames = f } }
        .background { moving(overlay: false) }
        .overlay { moving(overlay: true) }
    }

    @ViewBuilder private func moving(overlay: Bool) -> some View {
        if let r = frames[selection] {
            let pill = Capsule(style: .continuous)
            Group {
                if overlay { AluLens(shape: pill).opacity(lens.glass ? 1 : 0) }
                else { AluChip(shape: pill, accent: accent).opacity(lens.glass ? 0 : 1) }
            }
            .scaleEffect(x: lens.scale.width, y: lens.scale.height)
            .frame(width: r.width, height: r.height)
            .offset(x: r.minX, y: r.minY)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .id(reduceMotion ? selection : "pill")
            .transition(.opacity)
            .allowsHitTesting(false)
        }
    }

    private func pick(_ id: String) {
        guard id != selection else { return }
        if reduceMotion { withAnimation(.easeOut(duration: 0.15)) { selection = id }; return }
        lensRun += 1
        let run = lensRun
        withAnimation(.easeOut(duration: 0.06)) { lens = .lift }
        withAnimation(.spring(duration: 0.36, bounce: 0.1)) { selection = id }
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(0.05))
            guard run == lensRun else { return }
            withAnimation(.easeInOut(duration: 0.13)) { lens = .travel }
            try? await Task.sleep(for: .seconds(0.13))
            guard run == lensRun else { return }
            withAnimation(.spring(duration: 0.22, bounce: 0.12)) { lens = .rest }
        }
    }
}
