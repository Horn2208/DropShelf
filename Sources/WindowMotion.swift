import SwiftUI

/// Bewegung des Ablage-Fensters als reine Rechnung (Auf-/Zuklappen, Ausgleiten, Randabfedern); `ShelfPanel` setzt nur
/// die Rahmen. Lage und Tempo bleiben gebrochen, gerundet wird erst in `frame`. Werte: `Motion.Window`.
struct WindowMotion {
    struct Sample { let time: CFTimeInterval, origin: CGPoint }

    struct Axis {
        var x: CGFloat
        var v: CGFloat = 0
        var target: CGFloat?  // Feder dorthin; nil = gleitet aus, bis es ruht oder `lo`/`hi` erreicht
        var lo = -CGFloat.infinity, hi = CGFloat.infinity

        /// Wohin es ohne Rand ausgleitet.
        private var free: CGFloat { x + v / Motion.Window.friction }
        var end: CGFloat { target ?? WindowMotion.clamp(free, lo, hi) }
        var resting: Bool { abs(end - x) < 0.5 && abs(v) < 10 }

        mutating func step(_ dt: CFTimeInterval, _ spring: Spring) {
            if let target { spring.update(value: &x, velocity: &v, target: target, deltaTime: dt); return }
            let k = Motion.Window.friction, e = exp(-k * dt)
            x += v * (1 - e) / k
            v *= e
            // Über den Rand hinaus und nicht auf dem Weg zurück: Feder an den Rand, der Schwung bleibt.
            let edge = WindowMotion.clamp(x, lo, hi)
            if (free - edge) * (edge - x) < 0 { target = edge }
        }
    }

    // Mitte und Oberkante statt Ursprung: Beim Auf-/Zuklappen stehen beide still.
    private(set) var mid: Axis, top: Axis, width: Axis, height: Axis
    private(set) var resizes = false
    private var spring = Motion.Window.edge

    /// Ruht in `f`, bis `aim` oder `glide` folgt.
    init(_ f: NSRect) {
        mid = Axis(x: f.midX); top = Axis(x: f.maxY); width = Axis(x: f.width); height = Axis(x: f.height)
    }

    /// Auf-/Zuklappen nach `f`; unterwegs erneut aufgerufen bleiben Lage und Tempo erhalten.
    mutating func aim(at f: NSRect, with spring: Spring) {
        self.spring = spring
        resizes = true
        mid.target = f.midX; top.target = f.maxY; width.target = f.width; height.target = f.height
    }

    /// Ausgleiten mit Tempo `v`; endet immer wie `clamp` in `area`. Tempo 0 außerhalb = sanft zurückfedern.
    mutating func glide(_ v: CGVector, in area: NSRect) {
        mid.v = v.dx; mid.lo = area.minX + width.x / 2; mid.hi = area.maxX - width.x / 2
        top.v = v.dy; top.lo = area.minY + height.x; top.hi = area.maxY
    }

    /// Ein Bild weiter; false = angekommen, `frame` ist dann genau das Ziel. Ohne Animation sofort dort.
    mutating func step(_ dt: CFTimeInterval, animated: Bool) -> Bool {
        // Nach Hängern oder Ruhezustand höchstens 1/20 s weiter; Teilschritte treffen den Rand bei jeder Bildrate gleich.
        let dt = min(max(dt, 0), 0.05), n = (dt * 240).rounded(.up), spring = spring
        if animated { for _ in 0..<Int(n) { each { $0.step(dt / n, spring) } } }
        guard !animated || [mid, top, width, height].allSatisfy(\.resting) else { return true }
        each { $0.x = $0.end; $0.v = 0 }
        return false
    }

    private mutating func each(_ f: (inout Axis) -> Void) { f(&mid); f(&top); f(&width); f(&height) }

    /// Auf ganzen Punkten (AppKit rundet Fensterrahmen ohnehin), Breite gerade: Die Mitte und der Inhalt zittern nicht.
    var frame: NSRect {
        let w = (width.x / 2).rounded() * 2, h = height.x.rounded()
        return NSRect(x: (mid.x - w / 2).rounded(), y: top.x.rounded() - h, width: w, height: h)
    }

    /// Rahmen am Ende der Bewegung.
    var restingFrame: NSRect {
        var m = self
        _ = m.step(0, animated: false)
        return m.frame
    }

    /// Passt etwas nicht hinein, gewinnt `hi`: rechts und oben (Griff, Schließen) bleiben sichtbar.
    static func clamp(_ x: CGFloat, _ lo: CGFloat, _ hi: CGFloat) -> CGFloat { min(max(x, lo), hi) }

    static func clamp(_ f: NSRect, in area: NSRect) -> NSRect {
        NSRect(x: clamp(f.minX, area.minX, area.maxX - f.width), y: clamp(f.minY, area.minY, area.maxY - f.height),
               width: f.width, height: f.height)
    }

    /// Tempo beim Loslassen aus den letzten Augenblicken davor; `.zero` = kein Wurf (langsam oder vorher innegehalten).
    static func throwVelocity(_ samples: [Sample], at now: CFTimeInterval) -> CGVector {
        let s = samples.filter { now - $0.time <= Motion.Window.throwWindow }
        guard let a = s.first, let b = s.last, b.time - a.time > 0.01 else { return .zero }
        let dx = (b.origin.x - a.origin.x) / (b.time - a.time), dy = (b.origin.y - a.origin.y) / (b.time - a.time)
        let speed = hypot(dx, dy)
        guard speed >= Motion.Window.throwMin else { return .zero }
        let k = min(1, Motion.Window.throwMax / speed)
        return CGVector(dx: dx * k, dy: dy * k)
    }
}
