import SwiftUI
import AppKit
import Metal

// MARK: - Gebürstetes Aluminium (Textur einmal erzeugen, pro Größe cachen)

/// Schliff als Rauschen, stark in waagerechter Richtung gestreckt: pro Pixelzeile eigene Helligkeit (Nachbarzeilen ≈ 25 % korreliert),
/// dazu eine langsame Schwankung entlang x (Wellenlänge 30–250 pt) und feines Korn. Liefert `shade` (±Aufhellung/Abdunkelung
/// als Alpha) und `mask` (Alpha ≈ 0,55…1, um den Glanz zu modulieren). Ersatz für `AluSurface`, wenn der Shader fehlt.
public enum BrushedTexture {
    /// Die beiden Ebenen einer Textur, je 2 Pixel pro pt.
    public struct Images: @unchecked Sendable {
        /// Vormultipliziertes Weiß/Schwarz als ± Aufhellung um den Grundton.
        public let shade: CGImage
        /// Graustufen-Maske für den Glanz (Glanz × (1 + k·Rauschen)).
        public let mask: CGImage
    }
    private static let lock = NSLock()
    nonisolated(unsafe) private static var cache: [Int: Images] = [:]
    private static let scale = 2   // Pixel pro pt (eine Pixelzeile = 0,5 pt)

    /// Textur für eine Fläche von `width` × `height` pt; pro Größe einmal erzeugt und gecacht.
    public static func images(width: Double, height: Double, periodic: Bool = false) -> Images {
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
    public static var tile: Images { images(width: 256, height: 256, periodic: true) }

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
public struct AluSurface<S: InsettableShape>: View {
    let shape: S
    var shine: Double
    var tone: Color
    var gloss: Double
    var edges: Bool
    var tiled: Bool
    var curvature: Double
    var brushing: Double
    var pressed: Bool
    @Environment(\.aluLight) private var light
    @Environment(\.aluPressed) private var pressedByButton
    @Environment(\.self) private var environment

    /// - Parameters:
    ///   - shape: Umriss der Fläche (G2-Rundung übergeben, z. B. `RoundedRectangle(…, style: .continuous)`).
    ///   - shine: Lage des Glanzstreifens −1…1 (z. B. Pendelwinkel); das Fensterlicht (`aluWindowLight()`) kommt dazu.
    ///   - tone: Grundfarbe des Metalls.
    ///   - gloss: Stärke von Glanz und Umgebungsspiegelung (1 = voll); Flächen unter Text brauchen weniger.
    ///   - edges: Fase und Außenkante: für erhabene Teile, nicht für ganze Fensterflächen.
    ///   - tiled: Ohne Shader kachelbare Textur statt einer pro Größe (für Flächen, deren Größe sich ständig ändert).
    ///   - curvature: Wölbung, Licht verläuft über die Höhe: > 0 erhaben, 0 flach.
    ///   - brushing: Schliff-Tiefe: 1 gebürstet, nahe 0 poliert.
    ///   - pressed: Gedrückt: Wölbung und Fase kehren sich um (auch automatisch in einem Knopf mit `AluPressStyle`).
    public init(shape: S, shine: Double = 0, tone: Color = Color(red: 0.72, green: 0.77, blue: 0.84), gloss: Double = 1,
                edges: Bool = true, tiled: Bool = false, curvature: Double = 0.15, brushing: Double = 1, pressed: Bool = false) {
        self.shape = shape; self.shine = shine; self.tone = tone; self.gloss = gloss; self.edges = edges
        self.tiled = tiled; self.curvature = curvature; self.brushing = brushing; self.pressed = pressed
    }

    public var body: some View {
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
        return Rectangle().colorEffect(ShaderLibrary.bundle(.module).aluBrushed(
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

/// Ob der Metal-Shader aus dem Paket-Bundle geladen werden kann; sonst zeichnet `AluSurface` den Ersatz (`BrushedTexture`).
/// Im Debug-Build erzwingt das Startargument `-DebugAluNoShader YES` den Ersatz.
public enum AluShader {
    public static let available: Bool = {
        #if DEBUG
        if UserDefaults.standard.bool(forKey: "DebugAluNoShader") { return false }
        #endif
        guard let lib = try? MTLCreateSystemDefaultDevice()?.makeDefaultLibrary(bundle: .module) else { return false }
        return lib.functionNames.contains("aluBrushed")
    }()
}

/// Fase rundum: zum Licht hin hell poliert, abgewandt dunkel; dazu ein schmaler, hellerer Diamantschliff-Glanz mit leicht
/// anderem Lichtwinkel und eine präzise dunkle Außenkante. Gedrückt kehrt sich das Licht um.
public struct AluEdges<S: InsettableShape>: View {
    let shape: S
    let c: Double
    var width: Double
    var pressed: Bool

    /// - Parameters:
    ///   - c: Lage des Glanzes 0…1 der Breite.
    ///   - width: Breite der Fase in pt.
    public init(shape: S, c: Double, width: Double = 2, pressed: Bool = false) {
        self.shape = shape; self.c = c; self.width = width; self.pressed = pressed
    }

    public var body: some View {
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

// MARK: - Licht pro Fenster (Alu-Glanz reagiert auf die Fensterposition)

private struct AluLightKey: EnvironmentKey { static let defaultValue = 0.0 }
public extension EnvironmentValues {
    /// Glanzverschiebung −1…1 durch die Fensterposition (feste Lichtquelle oben in der Bildschirmmitte). `AluSurface` addiert sie auf `shine`.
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

public extension View {
    /// Einmal pro Fenster auf die Wurzel-View: alle `AluSurface` darunter folgen dem Fensterlicht
    /// (`NSWindow.didMoveNotification`, weich nachgeführt; bei „Bewegung reduzieren“ fest).
    func aluWindowLight() -> some View { modifier(WindowLight()) }
}
