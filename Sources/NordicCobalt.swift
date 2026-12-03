import SwiftUI
import AppKit
import Metal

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

    static let success = Color(nsColor: hex(0x16A34A))
    static let warning = Color(nsColor: hex(0xD97706))
    static let error = Color(nsColor: hex(0xDC2626))
}

// MARK: - Glas-, Metall- und Milchglas-Varianten (nur für Einstellungen und Bearbeitungs-Fenster, nicht für Shelf/Menüs)

extension NordicCobalt {
    /// Tiefes Kobalt-Blau, z.B. als Unterlage für Leuchteffekte.
    static let deep = Color(nsColor: hex(0x0A1233))
    /// Deckende Grundfläche der Bearbeitungs-Fenster: helles Milchgrau bzw. dunkles Schiefer.
    static let milkyBase = dynamic("nc.milky", dark: hex(0x1E222A), light: hex(0xF1F3F7))
    static let metalHi = Color(nsColor: hex(0xCBD5E1))
    static let metalLo = Color(nsColor: hex(0x94A3B8))
    static let metalGradient = LinearGradient(colors: [metalHi, metalLo], startPoint: .top, endPoint: .bottom)
}

private struct NordicShimmer: ViewModifier {
    func body(content: Content) -> some View {
        content.overlay {
            ZStack {
                LinearGradient(colors: [NordicCobalt.accent.opacity(0.08), NordicCobalt.highlight.opacity(0.04)],
                               startPoint: .topLeading, endPoint: .bottomTrailing)
                LinearGradient(stops: [.init(color: .clear, location: 0.30), .init(color: .white.opacity(0.10), location: 0.45),
                                       .init(color: .clear, location: 0.60)],
                               startPoint: .topLeading, endPoint: .bottomTrailing)
            }
            .allowsHitTesting(false)
        }
    }
}

/// Gebürstetes Metall: Verlauf #CBD5E1 → #94A3B8 mit feinem, waagerecht gestrecktem Schliff (`BrushedTexture`). Als Hintergrund gedacht.
private struct BrushedMetal: ViewModifier {
    @Environment(\.colorScheme) private var scheme
    func body(content: Content) -> some View {
        content.background {
            ZStack {
                NordicCobalt.metalGradient
                GeometryReader { g in
                    Image(decorative: BrushedTexture.images(width: g.size.width, height: g.size.height).shade, scale: 2).resizable()
                }
            }
            .opacity(scheme == .dark ? 0.28 : 0.55)
            .allowsHitTesting(false)
        }
    }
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

/// Milchglas für die Bearbeitungs-Fenster: Blur, darüber eine helle, leicht kobaltgetönte Schicht mit viel Deckkraft, Lichtkante oben.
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
                Capsule().fill(.ultraThinMaterial)
                    .overlay(Capsule().fill(Color.white.opacity(scheme == .dark ? 0.06 : 0.35)))
                    .overlay(Capsule().strokeBorder(LinearGradient(colors: [.white.opacity(scheme == .dark ? 0.35 : 0.9), .white.opacity(0.08)],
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
                Capsule().fill(fill(dark: dark, pressed: configuration.isPressed))
                    .overlay(Capsule().strokeBorder(kind == .primary ? Color.white.opacity(0.35) : NordicCobalt.hairline, lineWidth: 1))
            }
            .opacity(enabled ? 1 : 0.4)
            .scaleEffect(configuration.isPressed && !reduceMotion ? 0.95 : 1)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: configuration.isPressed)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.15), value: hover)
            .onHover { hover = $0 }
            .contentShape(Capsule())
    }

    private func fill(dark: Bool, pressed: Bool) -> AnyShapeStyle {
        if kind == .primary {
            let o = pressed ? 0.85 : (hover && enabled ? 1 : 0.92)
            return AnyShapeStyle(LinearGradient(colors: [NordicCobalt.accent.opacity(o), NordicCobalt.highlight.opacity(o)],
                                                startPoint: .leading, endPoint: .trailing))
        }
        let base = dark ? 0.10 : 0.45
        let boost = pressed ? 0.18 : (hover && enabled ? 0.12 : 0)
        return AnyShapeStyle(Color.white.opacity(base + boost))
    }
}

/// Dünne senkrechte Trennlinie zwischen Werkzeugen und Aktionen.
struct BarDivider: View {
    var body: some View { Rectangle().fill(NordicCobalt.hairline).frame(width: 1, height: 20).padding(.horizontal, 4) }
}

extension View {
    /// Dezentes diagonales Glanzband mit Kobalt-Tönung.
    func nordicShimmer() -> some View { modifier(NordicShimmer()) }
    /// Feine gebürstete Metall-Textur als Hintergrund (Akzent, sparsam einsetzen).
    func brushedMetal() -> some View { modifier(BrushedMetal()) }
    /// Milchglas-Hintergrund (Blur + helle Milchschicht) mit Kobalt-Ton.
    func milkyCobalt() -> some View { modifier(MilkyCobalt()) }
    /// Schwebende Glas-Kapsel für die Bedienleiste.
    func glassCapsule() -> some View { modifier(GlassCapsule()) }
}

// MARK: - Gebürstetes Aluminium (Textur einmal erzeugen, pro Größe cachen)

/// Schliff als Rauschen, stark in waagerechter Richtung gestreckt: pro Pixelzeile eigene Helligkeit (Nachbarzeilen ≈ 25 % korreliert),
/// dazu eine langsame Schwankung entlang x (Wellenlänge 30–250 pt) und feines Korn. Liefert `shade` (±Aufhellung/Abdunkelung
/// als Alpha) und `mask` (Alpha ≈ 0,55…1, um den Glanz zu modulieren).
enum BrushedTexture {
    struct Images { let shade: CGImage; let mask: CGImage }
    private static let lock = NSLock()
    nonisolated(unsafe) private static var cache: [Int: Images] = [:]
    private static let scale = 2   // Pixel pro pt (eine Pixelzeile = 0,5 pt)

    static func images(width: Double, height: Double, periodic: Bool = false) -> Images {
        let w = max(2, Int(width.rounded(.up))) * scale, h = max(2, Int(height.rounded(.up))) * scale
        let key = w << 20 | h | (periodic ? 1 << 60 : 0)
        lock.lock(); defer { lock.unlock() }
        if let c = cache[key] { return c }
        let made = make(w, h, periodic: periodic)
        cache[key] = made
        return made
    }

    /// Kachelbare Textur (256 × 256 pt, die Wellen passen genau in die Kachel) für Flächen, deren Größe sich ändert (Fenster):
    /// einmal erzeugt, egal wie oft das Fenster seine Größe wechselt.
    static var tile: Images { images(width: 256, height: 256, periodic: true) }

    private static func make(_ w: Int, _ h: Int, periodic: Bool) -> Images {
        var seed: UInt64 = 0x9E3779B97F4A7C15 ^ UInt64(w &* 31 &+ h)
        func rnd() -> Double { seed ^= seed << 13; seed ^= seed >> 7; seed ^= seed << 17; return Double(seed >> 11) / Double(1 << 53) }
        func gauss() -> Double { sqrt(-2 * log(max(rnd(), 1e-9))) * cos(2 * .pi * rnd()) }
        var shade = [UInt8](repeating: 0, count: w * h * 4), mask = [UInt8](repeating: 0, count: w * h)
        var prev = 0.0
        for y in 0..<h {
            let row = 0.25 * prev + 0.97 * gauss(); prev = row
            var l1 = (30 + 220 * rnd()) * Double(scale), l2 = (30 + 220 * rnd()) * Double(scale)
            if periodic { l1 = Double(w) / max(1, (Double(w) / l1).rounded()); l2 = Double(w) / max(1, (Double(w) / l2).rounded()) }
            let p1 = rnd() * 2 * .pi, p2 = rnd() * 2 * .pi
            for x in 0..<w {
                let slow = 0.5 * sin(Double(x) / l1 * 2 * .pi + p1) + 0.35 * sin(Double(x) / l2 * 2 * .pi + p2)
                let n = max(-1, min(1, 0.55 * row + 0.45 * slow + 0.18 * gauss()))
                let a = UInt8(min(255, abs(n) * 0.11 * 255))   // ca. ±3–6 % um den Grundton
                let i = (y * w + x) * 4
                let v: UInt8 = n > 0 ? a : 0   // vormultipliziert: Weiß bzw. Schwarz
                shade[i] = v; shade[i + 1] = v; shade[i + 2] = v; shade[i + 3] = a
                mask[y * w + x] = UInt8(255 * (0.78 + 0.22 * n))   // Glanz × (1 + k·Rauschen)
            }
        }
        func image(_ data: [UInt8], gray: Bool) -> CGImage {
            let cs = gray ? CGColorSpaceCreateDeviceGray() : CGColorSpaceCreateDeviceRGB()
            let info = gray ? CGImageAlphaInfo.none.rawValue : CGImageAlphaInfo.premultipliedLast.rawValue
            return CGImage(width: w, height: h, bitsPerComponent: 8, bitsPerPixel: gray ? 8 : 32, bytesPerRow: gray ? w : w * 4, space: cs,
                           bitmapInfo: CGBitmapInfo(rawValue: info), provider: CGDataProvider(data: Data(data) as CFData)!, decode: nil,
                           shouldInterpolate: true, intent: .defaultIntent)!
        }
        return Images(shade: image(shade, gray: false), mask: image(mask, gray: true))
    }
}

/// Gebürstetes Alu, pro Pixel beleuchtet (Metal-Shader `aluBrushed`): Rillen als Normalen-Störung, anisotroper Glanz
/// (wandert mit `shine` −1…1 plus Fensterlicht), verwischte Umgebung, polierte Fase rundum. Ohne Shader: gecachte Textur + gemalter Streifen.
struct AluSurface<S: InsettableShape>: View {
    let shape: S
    var shine = 0.0
    var tone = Color(red: 0.72, green: 0.77, blue: 0.84)
    /// Stärke von Glanz und Umgebungsspiegelung (1 = Namenskarte); Flächen unter Text brauchen weniger.
    var gloss = 1.0
    /// Fase und Außenkante: für erhabene Teile, nicht für ganze Fensterflächen.
    var edges = true
    /// Ohne Shader: kachelbare Textur statt einer pro Größe (für Flächen, deren Größe sich ständig ändert).
    var tiled = false
    /// Wölbung, Licht verläuft über die Höhe: > 0 erhaben, 0 flach.
    var curvature = 0.15
    /// Schliff-Tiefe: 1 gebürstet, nahe 0 poliert.
    var brushing = 1.0
    /// Gedrückt: Wölbung und Fase kehren sich um (auch automatisch in einem Knopf mit `AluPressStyle`).
    var pressed = false
    @Environment(\.aluLight) private var light
    @Environment(\.aluPressed) private var pressedByButton
    @Environment(\.self) private var environment

    var body: some View {
        let down = pressed || pressedByButton
        GeometryReader { g in
            let c = aluHighlight(shine + light)
            Group {
                if AluShader.available { shaded(g.size, c, down) } else { textured(g.size, c, down) }
            }
            .clipShape(shape)
            .overlay {
                if edges { AluEdges(shape: shape, c: c, width: min(2.5, min(g.size.width, g.size.height) * 0.1), pressed: down) }
            }
        }
    }

    private func shaded(_ size: CGSize, _ c: Double, _ down: Bool) -> some View {
        let t = tone.resolve(in: environment)
        let seed = Double((Int(size.width) &* 31 &+ Int(size.height)) & 0xFFFF)
        return Rectangle().colorEffect(ShaderLibrary.aluBrushed(
            .float2(size), .float(c), .float3(t.red, t.green, t.blue), .float(gloss), .float(brushing),
            .float(down ? -curvature : curvature), .float(seed)))
    }

    /// Ersatz ohne Shader: gecachte Schliff-Textur, aufgemalter Glanzstreifen.
    private func textured(_ size: CGSize, _ c: Double, _ down: Bool) -> some View {
        let tex = tiled ? BrushedTexture.tile : BrushedTexture.images(width: size.width, height: size.height)
        let streak = Gradient(stops: stride(from: 0.0, through: 1.0, by: 0.05).map { l in
            .init(color: .white.opacity(0.62 * gloss * exp(-pow((l - c) / 0.06, 2) / 2)), location: l) })
        let haze = Gradient(stops: stride(from: 0.0, through: 1.0, by: 0.1).map { l in
            .init(color: .white.opacity(0.16 * gloss * exp(-pow((l - c) / 0.3, 2) / 2)), location: l) })
        return ZStack {
            tone
            LinearGradient(colors: [.white.opacity(0.14 * gloss), .clear, .black.opacity(0.12)], startPoint: down ? .bottom : .top, endPoint: down ? .top : .bottom)
            texture(tex.shade)
            ZStack {
                LinearGradient(gradient: haze, startPoint: .leading, endPoint: .trailing)
                LinearGradient(gradient: streak, startPoint: .leading, endPoint: .trailing)
            }
            .mask(texture(tex.mask))
        }
    }

    private func texture(_ img: CGImage) -> Image {
        let i = Image(decorative: img, scale: 2)
        return tiled ? i.resizable(resizingMode: .tile) : i.resizable()
    }
}

/// Lage des Glanzstreifens (0…1 der Breite) für Pendel + Fensterlicht.
func aluHighlight(_ light: Double) -> Double { 0.38 + max(-1.6, min(1.6, light)) * 0.22 }

/// Ob der Metal-Shader geladen werden kann; sonst zeichnet `AluSurface` den Ersatz.
enum AluShader {
    static let available: Bool = {
        #if DEBUG
        if UserDefaults.standard.bool(forKey: "DebugAluNoShader") { return false }   // `-DebugAluNoShader YES`: Ersatz prüfen
        #endif
        guard let lib = try? MTLCreateSystemDefaultDevice()?.makeDefaultLibrary(bundle: .main) else { return false }
        return lib.functionNames.contains("aluBrushed")
    }()
}

/// Fase rundum: zum Licht hin hell poliert, abgewandt dunkel; dazu ein schmaler, hellerer Diamantschliff-Glanz mit leicht
/// anderem Lichtwinkel und eine präzise dunkle Außenkante. Gedrückt kehrt sich das Licht um.
struct AluEdges<S: InsettableShape>: View {
    let shape: S
    let c: Double
    var width = 2.0
    var pressed = false
    var body: some View {
        let cut = Gradient(stops: stride(from: 0.0, through: 1.0, by: 0.025).map { l in
            .init(color: .white.opacity((pressed ? 0.25 : 0.95) * exp(-pow((l - c - 0.05) / 0.035, 2) / 2)), location: l) })
        let lit: [Color] = [.white.opacity(0.85), .white.opacity(0.12), .black.opacity(0.32)]
        ZStack {
            shape.strokeBorder(LinearGradient(colors: pressed ? lit.reversed() : lit, startPoint: .top, endPoint: .bottom), lineWidth: width)
            shape.inset(by: width / 2).stroke(LinearGradient(gradient: cut, startPoint: .leading, endPoint: .trailing), lineWidth: width * 0.6)
                .mask(LinearGradient(colors: [.white, .white.opacity(0.25)], startPoint: pressed ? .bottom : .top, endPoint: pressed ? .top : .bottom))   // Schliff glänzt zum Licht hin
            shape.strokeBorder(Color.black.opacity(0.3), lineWidth: 0.5)
        }
        .allowsHitTesting(false)
    }
}

/// Weiche Glanzkurve als Verlauf (für Kanten, die dem Licht folgen).
private func aluPeak(_ c: Double, base: Double, width: Double) -> Gradient {
    Gradient(stops: stride(from: 0.0, through: 1.0, by: 0.1).map { l in
        .init(color: .white.opacity(base + (1 - base) * exp(-pow((l - c) / width, 2) / 2)), location: l) })
}

// MARK: - Alu für ganze Fenster (Einstellungen)

extension NordicCobalt {
    /// Fensterfläche: helles Silber bzw. Space Grau.
    static let aluWindow = dynamic("nc.aluWindow", dark: hex(0x45484D), light: hex(0xC9CED6))
    /// Erhabene Teile (Pillen im Ruhezustand) und polierte Auswahl: eine Stufe heller als das Fenster.
    static let aluRaised = dynamic("nc.aluRaised", dark: hex(0x53575D), light: hex(0xDDE1E7))
    static let aluPolished = dynamic("nc.aluPolished", dark: hex(0x5A5E65), light: hex(0xEEF0F4))
    /// Schrift direkt auf dem Alu (Seitentitel, Gruppentitel, Seitenleiste, Pillen): ≥ 4,5:1 auch im Glanzstreifen.
    static let aluText = dynamic("nc.aluText", dark: hex(0xF5F7FA), light: hex(0x1A1D22))
    /// Zweitrangige Schrift in eingelassenen Flächen (≥ 4,5:1 dort; nicht direkt aufs Alu setzen).
    static let aluTextSecondary = dynamic("nc.aluText2", dark: hex(0xA3ABB6), light: hex(0x4A515C))
    /// Ruhiger Boden eingelassener Flächen: deckt den Schliff fast ganz ab.
    static let aluInset = dynamic("nc.aluInset", dark: hex(0x1B1D21, 0.88), light: hex(0xF3F4F6, 0.88))
    /// Warn-/Fehlertext mit ≥ 4,5:1 in eingelassenen Flächen (die Grundfarben sind im Hellen zu blass).
    static let warningText = dynamic("nc.warnText", dark: hex(0xD97706), light: hex(0x92400E))
    static let errorText = dynamic("nc.errText", dark: hex(0xF87171), light: hex(0xB91C1C))
    /// Kobalt gewählter Pillen: eine Stufe tiefer als `accent`, damit weiße Schrift trotz Wölbungslicht ≥ 4,5:1 hat.
    static let accentPill = Color(nsColor: hex(0x1D4ED8))
}

/// Ins Metall gefräste, ruhige Fläche für Text und Bedienelemente: deutlicher Innenschatten oben (Tiefe), scharfe Fräskante,
/// helle Lichtkante unten am Rand, am hellsten dort, wo das Licht steht.
private struct AluInset<S: InsettableShape>: ViewModifier {
    let shape: S
    @Environment(\.colorScheme) private var scheme
    @Environment(\.aluLight) private var light
    func body(content: Content) -> some View {
        let dark = scheme == .dark
        content.background {
            shape.fill(NordicCobalt.aluInset
                        .shadow(.inner(color: .black.opacity(dark ? 0.75 : 0.4), radius: 3.5, y: 2.5))
                        .shadow(.inner(color: .black.opacity(dark ? 0.55 : 0.28), radius: 0.6, y: 0.8)))
                .overlay {
                    shape.strokeBorder(LinearGradient(stops: [.init(color: .clear, location: 0.5), .init(color: .white.opacity(dark ? 0.24 : 0.95), location: 1)],
                                                      startPoint: .top, endPoint: .bottom), lineWidth: 1)
                        .mask(LinearGradient(gradient: aluPeak(aluHighlight(light), base: 0.45, width: 0.3), startPoint: .leading, endPoint: .trailing))
                }
                .overlay(shape.strokeBorder(Color.black.opacity(dark ? 0.5 : 0.2), lineWidth: 0.5))
        }
    }
}

// MARK: - Pillen-Schalter auf Alu

private struct AluPressedKey: EnvironmentKey { static let defaultValue = false }
extension EnvironmentValues {
    /// Wahr, solange der umgebende Knopf (`AluPressStyle`) gedrückt ist: `AluSurface` darin wirkt eingedrückt.
    var aluPressed: Bool { get { self[AluPressedKey.self] } set { self[AluPressedKey.self] = newValue } }
}

/// Knopfstil für Alu-Teile, deren Fläche im Label liegt: gibt den Druckzustand an `AluSurface` weiter und senkt minimal ab.
struct AluPressStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .environment(\.aluPressed, configuration.isPressed)
            .offset(y: configuration.isPressed ? 0.5 : 0)
    }
}

/// Pille als echter Schalter (Tab, Leertaste, VoiceOver „an/aus“). Aus: erhabene, gebürstete Alu-Füllung mit gravierter Schrift;
/// an: Kobalt. Fase, Schlag- und Kontaktschatten außen; gedrückt kehren sich Fase und Schatten um.
struct AluPillToggleStyle: ToggleStyle {
    var trailing: CGFloat = 12
    var forcePressed = false
    func makeBody(configuration: Configuration) -> some View {
        Button { configuration.isOn.toggle() } label: { configuration.label }
            .buttonStyle(AluPillButtonStyle(isOn: configuration.isOn, trailing: trailing, forcePressed: forcePressed))
            .accessibilityValue(configuration.isOn ? "an" : "aus")
            .accessibilityAddTraits(configuration.isOn ? .isSelected : [])
    }
}

private struct AluPillButtonStyle: ButtonStyle {
    let isOn: Bool
    let trailing: CGFloat
    let forcePressed: Bool
    @Environment(\.colorScheme) private var scheme
    @Environment(\.aluLight) private var light

    func makeBody(configuration: Configuration) -> some View {
        let dark = scheme == .dark, down = configuration.isPressed || forcePressed
        let pill = Capsule(style: .continuous)
        let engraveLight = isOn || dark
        return configuration.label
            .foregroundStyle(isOn ? Color.white : NordicCobalt.aluText)
            .shadow(color: engraveLight ? .black.opacity(0.45) : .white.opacity(0.75), radius: 0, y: engraveLight ? -0.5 : 0.6)   // graviert
            .padding(.leading, 12).padding(.trailing, trailing).padding(.vertical, 6)
            .background {
                ZStack {
                    if isOn {
                        pill.fill(NordicCobalt.accentPill)
                            .overlay(pill.fill(LinearGradient(colors: [.white.opacity(0.10), .clear, .black.opacity(0.16)],
                                                              startPoint: down ? .bottom : .top, endPoint: down ? .top : .bottom)))
                            .overlay(GeometryReader { g in AluEdges(shape: pill, c: aluHighlight(light), width: min(2.5, g.size.height * 0.1), pressed: down) })
                    } else {
                        AluSurface(shape: pill, tone: NordicCobalt.aluRaised, gloss: dark ? 0.25 : 0.9, curvature: 0.3, pressed: down)
                    }
                    if down {   // eingedrückt: Innenschatten oben
                        pill.stroke(Color.black.opacity(dark ? 0.6 : 0.35), lineWidth: 3).blur(radius: 1.5).offset(y: 1.2).mask(pill)
                    }
                }
                .shadow(color: .black.opacity(down ? 0 : (dark ? 0.5 : 0.2)), radius: 3, y: 2)       // weicher Schlagschatten
                .shadow(color: .black.opacity(down ? 0 : (dark ? 0.6 : 0.28)), radius: 0.5, y: 0.6)  // Kontaktschatten an der Unterkante
            }
            .offset(y: down ? 0.5 : 0)
            .contentShape(pill)
    }
}

// MARK: - Licht pro Fenster (Alu-Glanz reagiert auf die Fensterposition)

private struct AluLightKey: EnvironmentKey { static let defaultValue = 0.0 }
extension EnvironmentValues {
    /// Glanzverschiebung −1…1 durch die Fensterposition (feste Lichtquelle oben in der Bildschirmmitte). `AluSurface` addiert sie auf den Pendelwinkel.
    var aluLight: Double { get { self[AluLightKey.self] } set { self[AluLightKey.self] = newValue } }
}

/// Liest die Fensterposition (auch während des Ziehens), führt den Wert weich nach und gibt ihn als `aluLight` weiter.
@MainActor private final class WindowLightModel: ObservableObject {
    @Published var value = 0.0
    private var target = 0.0, timer: Timer?, observer: NSObjectProtocol?
    private weak var window: NSWindow?

    func attach(_ w: NSWindow?) {
        guard w !== window else { return }
        window = w
        if let o = observer { NotificationCenter.default.removeObserver(o) }
        observer = w.map { win in
            NotificationCenter.default.addObserver(forName: NSWindow.didMoveNotification, object: win, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.update(snap: false) }
            }
        }
        update(snap: true)
    }

    private func update(snap: Bool) {
        guard let w = window, let s = w.screen ?? NSScreen.main else { return }
        let tx = (w.frame.midX - s.frame.midX) / (s.frame.width / 2)       // −1 links … 1 rechts
        let ty = (s.frame.maxY - w.frame.midY) / s.frame.height             // 0 oben … 1 unten
        target = max(-1, min(1, -tx * 2.2 + (ty - 0.5) * 0.4))
        if snap { value = target; return }
        guard timer == nil else { return }
        timer = Timer.scheduledTimer(withTimeInterval: 1 / 60, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.value += (self.target - self.value) * 0.22
                if abs(self.target - self.value) < 0.002 { self.value = self.target; self.timer?.invalidate(); self.timer = nil }
            }
        }
    }
}

private struct WindowLightProbe: NSViewRepresentable {
    let model: WindowLightModel
    final class V: NSView {
        var model: WindowLightModel?
        override func viewDidMoveToWindow() { super.viewDidMoveToWindow(); let w = window; MainActor.assumeIsolated { model?.attach(w) } }
    }
    func makeNSView(context: Context) -> V { let v = V(); v.model = model; return v }
    func updateNSView(_ v: V, context: Context) {}
}

private struct WindowLight: ViewModifier {
    @StateObject private var model = WindowLightModel()
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    func body(content: Content) -> some View {
        content
            .background(WindowLightProbe(model: model).frame(width: 0, height: 0))
            .environment(\.aluLight, reduceMotion ? 0 : model.value)
    }
}

extension View {
    /// Einmal pro Fenster auf die Wurzel-View: alle `AluSurface` darunter folgen dem Fensterlicht.
    func aluWindowLight() -> some View { modifier(WindowLight()) }
    /// Legt den Inhalt in eine ins Alu eingelassene, ruhige Fläche (Form `shape`, G2-Rundung übergeben).
    func aluInset<S: InsettableShape>(_ shape: S) -> some View { modifier(AluInset(shape: shape)) }
}
