import SwiftUI
import AppKit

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

    static func images(width: Double, height: Double) -> Images {
        let w = max(2, Int(width.rounded(.up))) * scale, h = max(2, Int(height.rounded(.up))) * scale
        let key = w << 20 | h
        lock.lock(); defer { lock.unlock() }
        if let c = cache[key] { return c }
        let made = make(w, h)
        cache[key] = made
        return made
    }

    private static func make(_ w: Int, _ h: Int) -> Images {
        var seed: UInt64 = 0x9E3779B97F4A7C15 ^ UInt64(w &* 31 &+ h)
        func rnd() -> Double { seed ^= seed << 13; seed ^= seed >> 7; seed ^= seed << 17; return Double(seed >> 11) / Double(1 << 53) }
        func gauss() -> Double { sqrt(-2 * log(max(rnd(), 1e-9))) * cos(2 * .pi * rnd()) }
        var shade = [UInt8](repeating: 0, count: w * h * 4), mask = [UInt8](repeating: 0, count: w * h)
        var prev = 0.0
        for y in 0..<h {
            let row = 0.25 * prev + 0.97 * gauss(); prev = row
            let l1 = (30 + 220 * rnd()) * Double(scale), l2 = (30 + 220 * rnd()) * Double(scale)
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

/// Gebürstete Alu-Fläche: kühles Silber, feiner Schliff, senkrechter Glanzstreifen (wandert mit `shine` −1…1), polierte Fase.
struct AluSurface<S: InsettableShape>: View {
    let shape: S
    var shine = 0.0
    @Environment(\.aluLight) private var light
    var body: some View {
        GeometryReader { g in
            let tex = BrushedTexture.images(width: g.size.width, height: g.size.height)
            let c = 0.38 + max(-1.6, min(1.6, shine + light)) * 0.22, sigma = 0.06
            let streak = Gradient(stops: stride(from: 0.0, through: 1.0, by: 0.05).map { l in
                .init(color: .white.opacity(0.62 * exp(-pow((l - c) / sigma, 2) / 2)), location: l) })
            let haze = Gradient(stops: stride(from: 0.0, through: 1.0, by: 0.1).map { l in
                .init(color: .white.opacity(0.16 * exp(-pow((l - c) / 0.3, 2) / 2)), location: l) })
            let bevel = Gradient(stops: stride(from: 0.0, through: 1.0, by: 0.05).map { l in
                .init(color: .white.opacity(0.25 + 0.7 * exp(-pow((l - c) / 0.1, 2) / 2)), location: l) })
            ZStack {
                Color(red: 0.72, green: 0.77, blue: 0.84)
                LinearGradient(colors: [.white.opacity(0.14), .clear, .black.opacity(0.12)], startPoint: .top, endPoint: .bottom)
                Image(decorative: tex.shade, scale: 2).resizable()
                ZStack {
                    LinearGradient(gradient: haze, startPoint: .leading, endPoint: .trailing)
                    LinearGradient(gradient: streak, startPoint: .leading, endPoint: .trailing)
                }
                .mask(Image(decorative: tex.mask, scale: 2).resizable())
            }
            .clipShape(shape)
            .overlay(shape.inset(by: 1.6).stroke(LinearGradient(gradient: bevel, startPoint: .leading, endPoint: .trailing), lineWidth: 0.7))
            .overlay(shape.strokeBorder(LinearGradient(colors: [.white.opacity(0.95), .black.opacity(0.4)], startPoint: .top, endPoint: .bottom), lineWidth: 1))
        }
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
}
