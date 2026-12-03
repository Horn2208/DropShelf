import SwiftUI
import AluKit
import AppKit
import simd

/// Ausweiskarte an einem Band. Das Band ist eine Verlet-Seilkette mit Längen- und Biegebedingungen, die Karte hängt
/// als schwerer Punkt am Seilende. Karte und Band lassen sich greifen, ziehen und werfen; Klick dreht die Karte
/// (Vorder-/Rückseite), die Maus neigt sie, weit nach rechts gezogen dreht sie sich einmal um 360°.
struct NameBadge: View {
    static let nameKey = "userDisplayName"

    // MARK: Stellschrauben (Weltmaßstab: 1 Einheit = Kartenbreite = `unit` pt, y nach unten)
    private enum Tune {
        static let unit = 160.0              // pt pro Einheit
        static let segments = 18             // Seilsegmente (19 Seilpunkte, Punkt 0 = Anker)
        static let ropeLength = 1.4125 * unit    // Ruhelänge des Bands (pt)
        static let attach = 0.9375 * unit    // Seilende → Kartenmitte (Klemme + Haken + Schlitz, pt)
        static let gravity = 26.0 * unit     // pt/s²
        static let dt = 1.0 / 120            // fester Physik-Zeitschritt (s)
        static let maxFrame = 0.05           // längster Frame, der nachgerechnet wird (s)
        static let damping = 0.986           // Verlet-Geschwindigkeitsfaktor pro Schritt
        static let cardDamping = 0.982       // zusätzlich für die Karte
        static let iterations = 20           // Bedingungs-Iterationen pro Schritt
        static let ropeInvMass = 1.0, cardInvMass = 0.12
        static let bendMin = 1.72            // Punkt i ↔ i+2 mindestens bendMin × Segment
        static let bendStiffness = 0.35
        static let maxBend = 0.9             // max. Knick Seilende ↔ Karte (rad)
        static let lengthSpring = 190.0, lengthDamping = 9.5   // Seillänge federt zur Ruhelänge
        static let minLength = ropeLength - 0.5 * unit, maxLength = 2.0318 * unit
        static let stretch = 0.16            // Anteil, um den Ziehen das Seil verlängert
        static let grabCard = 0.18, grabRope = 0.3   // Annäherung des gegriffenen Punkts pro Schritt
        static let dragUp = 0.3 * unit       // Karte max. so weit über die Ruhelage (pt)
        static let dragRadius = 0.8 * unit   // Karte max. so weit von der Ruhelage (pt)
        static let anchorMin = 1.85 * unit, anchorMax = 2.95 * unit   // Abstand Anker ↔ gezogene Karte
        static let releaseMax = 0.018 * unit // Wurfgeschwindigkeit, max. pt pro Schritt
        static let yawSpring = 46.0, yawDamping = 7.6
        static let flipKick = 1.2            // rad/s
        static let flipNudge = 0.0012 * unit, dropNudge = 0.0022 * unit   // pt
        static let hoverTilt = 0.32          // rad bei Zeiger am Rand
        static let hoverSpan = 1.5           // Zeigerabstand wird durch Breite × hoverSpan geteilt
        static let dragThreshold = 6.0       // pt bis Ziehen statt Klick
        static let clickTime = 0.45          // s
        static let bandHit = 16.0            // Trefferradius Band (pt)
        static let dropHeight = 3.0 * unit, dropTime = 1.3   // Einflug beim Erscheinen
        static let quietFrames = 24          // ruhige Frames bis Pause
        static let spinTrigger = 0.6 * unit  // 360°: Karte so weit rechts der Ruhelage (pt)
        static let spinRearm = 0.3 * unit    // erst wieder unter diesem Wert scharf
        static let spinLock = 1.5            // Sperre nach einer Drehung (s)
    }
    private static let cardW = 160.0, cardH = 230.0, bandW = 32.0, slotY = 12.0   // Schlitzmitte unter der Kartenkante
    private static let frameW = 300.0, frameH = 395.0
    /// Ruhelage der Kartenmitte im Rahmen; der Anker liegt darüber außerhalb des Bilds.
    private static let rest = SIMD2(frameW / 2, 232.0)
    private static let anchor = SIMD2(rest.x, rest.y - Tune.ropeLength - Tune.attach)

    @AppStorage(NameBadge.nameKey) private var name = ""
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var model = Rope()
    @State private var paused = false
    @State private var back = false           // nur „Bewegung reduzieren“
    @State private var offset = CGSize.zero   // nur „Bewegung reduzieren“
    @State private var press: Press?

    private struct Press { var part: Int?; var start: Date; var dragging = false }

    // MARK: Physik
    @MainActor final class Rope {
        typealias V = SIMD2<Double>
        static let card = Tune.segments + 1
        var p: [V], q: [V], w: [Double]
        var rest: [Double]                    // Sollabstände Punkt i ↔ i+1
        var length = Tune.ropeLength, lengthVel = 0.0
        var anchor = NameBadge.anchor
        var yaw = 0.0, yawVel = 0.0, face = 0.0, tilt = 0.0
        var grab: Int?, target = V.zero, grabOffset = V.zero
        var last: Date?, acc = 0.0, quiet = 0, before: [V] = [], yawBefore = 0.0
        var dropStart: Date?, dropDone = 0.0
        var spinArmed = true, spinUntil = Date.distantPast
        var seg: Double { length / Double(Tune.segments) }

        init() {
            let n = Tune.segments
            w = (0...n + 1).map { $0 == 0 ? 0 : ($0 == n + 1 ? Tune.cardInvMass : Tune.ropeInvMass) }
            rest = Array(repeating: Tune.ropeLength / Double(n), count: n) + [Tune.attach]
            p = []; q = []
            place(dy: 0)
        }

        /// Gerade herabhängend, um dy nach oben versetzt.
        func place(dy: Double) {
            let n = Tune.segments, s = Tune.ropeLength / Double(n)
            anchor = NameBadge.anchor - V(0, dy)
            p = (0...n).map { anchor + V(0, Double($0) * s) } + [anchor + V(0, Tune.ropeLength + Tune.attach)]
            q = p; length = Tune.ropeLength; lengthVel = 0; setLength(length)
        }

        func drop(_ now: Date) { place(dy: Tune.dropHeight); dropStart = now; dropDone = Tune.dropHeight }

        func setLength(_ l: Double) {
            length = l
            for i in 0..<Tune.segments { rest[i] = seg }
        }

        func clampLength(_ l: Double) -> Double { min(Tune.maxLength, max(Tune.minLength, l)) }

        func shift(_ i: Int, _ d: V) { p[i] += d; q[i] += d }

        func advance(_ now: Date) {
            let frame = last.map { min(Tune.maxFrame, max(0, now.timeIntervalSince($0))) } ?? Tune.dt
            last = now
            if let start = dropStart {   // Einflug: alles gemeinsam absenken (Geschwindigkeit bleibt)
                let a = min(1, now.timeIntervalSince(start) / Tune.dropTime), o = a - 1
                let s = Tune.dropHeight * (1 - (1 + 2.2 * o * o * o + 1.2 * o * o))
                let d = V(0, dropDone - s)
                for i in p.indices { shift(i, d) }
                anchor += d; dropDone = s
                if a >= 1 { dropStart = nil; p[Self.card].x += Tune.dropNudge }
            }
            acc += frame
            while acc >= Tune.dt { step(now); acc -= Tune.dt }
            quiet = isQuiet() ? quiet + 1 : 0
        }

        private func step(_ now: Date) {
            let dt = Tune.dt, c = Self.card
            p[0] = anchor; q[0] = anchor
            for i in 1...c {
                let k = i == c ? Tune.damping * Tune.cardDamping : Tune.damping
                let v = (p[i] - q[i]) * k
                q[i] = p[i]
                p[i] += v + V(0, Tune.gravity * dt * dt)
            }
            if let g = grab {
                let goal = target - grabOffset
                p[g] += (goal - p[g]) * (g == c ? Tune.grabCard : Tune.grabRope)
                var l = length
                if g == c {
                    let want = clampLength(simd_distance(goal, anchor) - Tune.attach)
                    l = want < length ? want : length + (want - length) * Tune.stretch
                }
                lengthVel = (l - length) / dt
                setLength(l)
            } else {
                lengthVel += (Tune.lengthSpring * (Tune.ropeLength - length) - Tune.lengthDamping * lengthVel) * dt
                setLength(clampLength(length + lengthVel * dt))
            }
            for _ in 0..<Tune.iterations {
                for i in 0..<c {   // Abstandsbedingungen
                    let d = p[i + 1] - p[i], dist = max(simd_length(d), 1e-6), m = w[i] + w[i + 1]
                    guard m > 0 else { continue }
                    let k = (dist - rest[i]) / (dist * m)
                    p[i] += d * (k * w[i]); p[i + 1] -= d * (k * w[i + 1])
                }
                let minD = seg * Tune.bendMin
                for i in 0..<(Tune.segments - 1) {   // Biegebedingung: nur Abstand nach unten begrenzen
                    let d = p[i + 2] - p[i], dist = max(simd_length(d), 1e-6), m = w[i] + w[i + 2]
                    guard dist < minD, m > 0 else { continue }
                    let k = (dist - minD) / (dist * m) * Tune.bendStiffness
                    p[i] += d * (k * w[i]); p[i + 2] -= d * (k * w[i + 2])
                }
            }
            followLeader()
            spinCheck(now)
            yawVel += (Tune.yawSpring * (face + tilt - yaw) - Tune.yawDamping * yawVel) * dt
            yaw += yawVel * dt
            if abs(face) >= 2 * .pi, abs(face + tilt - yaw) < 0.01, abs(yawVel) < 0.05 {   // volle Drehung fertig
                let turns = (face / (2 * .pi)).rounded() * 2 * .pi
                face -= turns; yaw -= turns
            }
        }

        /// Jeder Seilpunkt exakt eine Segmentlänge hinter den Vorgänger, Karte mit begrenztem Knick ans Ende.
        private func followLeader() {
            var dir = V(0, 1)
            for i in 1...Tune.segments {
                let d = p[i] - p[i - 1], l = simd_length(d)
                dir = l < 1e-9 ? V(0, 1) : d / l
                shift(i, p[i - 1] + dir * seg - p[i])
            }
            let end = p[Tune.segments], d = p[Self.card] - end, l = simd_length(d)
            var cd = l < 1e-9 ? dir : d / l
            let dot = simd_dot(cd, dir)
            if dot < cos(Tune.maxBend) {
                var side = cd - dir * dot
                side = simd_length_squared(side) < 1e-12 ? V(1, 0) : simd_normalize(side)
                cd = side * sin(Tune.maxBend) + dir * cos(Tune.maxBend)
            }
            shift(Self.card, end + cd * Tune.attach - p[Self.card])
        }

        /// 360°: Karte weit rechts der Ruhelage → einmal herumdrehen, danach Vorderseite.
        private func spinCheck(_ now: Date) {
            let dx = p[Self.card].x - NameBadge.rest.x
            if dx < Tune.spinRearm { spinArmed = true }
            guard dx > Tune.spinTrigger, spinArmed, now >= spinUntil else { return }
            spinArmed = false; spinUntil = now + Tune.spinLock
            face = 2 * .pi * ((face + 2 * .pi) / (2 * .pi)).rounded(.up)   // nächste Vorderseite ≥ 360° weiter
            yawVel += Tune.flipKick
        }

        func flip() {
            let toBack = cos(face) > 0
            face = toBack ? .pi : 0
            yawVel += toBack ? Tune.flipKick : -Tune.flipKick
            p[Self.card].x += Tune.flipNudge
        }

        /// Loslassen: Wurf übernehmen, aber Geschwindigkeit begrenzen.
        func release() {
            for i in 1...Self.card {
                let v = p[i] - q[i], l = simd_length(v)
                if l > Tune.releaseMax { q[i] = p[i] - v * (Tune.releaseMax / l) }
            }
            grab = nil
        }

        private func isQuiet() -> Bool {
            defer { before = p; yawBefore = yaw }
            guard grab == nil, dropStart == nil, before.count == p.count else { return false }
            let moved = zip(p, before).map { simd_distance_squared($0, $1) }.max() ?? 0
            let tol = 4e-8 * Tune.unit * Tune.unit
            return moved <= tol && abs(lengthVel) <= 1e-4 * Tune.unit
                && abs(yaw - yawBefore) <= 1e-4 && abs(face + tilt - yaw) <= 0.001
        }

        /// Richtung Seilende → Karte als Drehwinkel (0 = senkrecht nach unten, positiv im Uhrzeigersinn).
        var cardAngle: Double {
            let d = p[Self.card] - p[Tune.segments]
            return atan2(-d.x, d.y)
        }
    }

    // MARK: Body
    var body: some View {
        TimelineView(.animation(paused: reduceMotion ? press == nil && offset == .zero : paused)) { ctx in
            frame(ctx.date)
        }
        .frame(width: Self.frameW, height: Self.frameH, alignment: .top)
        .contentShape(Rectangle())
        .gesture(pointer)
        .onContinuousHover(coordinateSpace: .local) { phase in
            guard !reduceMotion, press?.part == nil else { return }
            switch phase {
            case .active(let at):
                let r = (at.x - Self.frameW / 2) / (Self.frameW * Tune.hoverSpan)
                model.tilt = min(1, max(-1, r)) * Tune.hoverTilt
            case .ended:
                model.tilt = 0
            }
            wake()
        }
        .onAppear {
            guard !reduceMotion else { return }
            wake(); model.drop(Date())
            #if DEBUG
            let d = UserDefaults.standard
            if d.bool(forKey: "DebugBadgeBack") { model.flip() }   // Screenshot der Rückseite
            if let deg = d.string(forKey: "DebugBadgeYaw").flatMap(Double.init) { model.face = deg * .pi / 180; model.yaw = model.face }   // Drehwinkel fest
            #endif
        }
        .aluWindowLight()
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Ausweiskarte: \(shown)")
    }

    private func frame(_ now: Date) -> some View {
        if reduceMotion {
            return hanging(points: [], center: Self.rest, angle: 0, yaw: back ? .pi : 0)
                .offset(offset)
        }
        model.advance(now)
        if model.quiet >= Tune.quietFrames && !paused { DispatchQueue.main.async { paused = true } }
        return hanging(points: Array(model.p[0...Tune.segments]), center: model.p[Rope.card],
                       angle: model.cardAngle, yaw: model.yaw)
            .offset(.zero)
    }

    private func hanging(points: [SIMD2<Double>], center: SIMD2<Double>, angle: Double, yaw: Double) -> some View {
        typealias V = SIMD2<Double>
        let down = V(-sin(angle), cos(angle))
        let end = points.last ?? center - down * Tune.attach
        let line = points.isEmpty ? [Self.anchor, end] : points
        let dir = simd_normalize(end - line[line.count - 2])
        let slot = center - down * (Self.cardH / 2 - Self.slotY)
        return ZStack(alignment: .topLeading) {
            Canvas { ctx, _ in Self.drawBand(&ctx, line: line) }
            clamp(at: end + dir * 7, angle: atan2(-dir.x, dir.y), shine: angle)
            Flip(angle: yaw * 180 / .pi, front: front(shine: angle), back: backSide(shine: angle))
                .shadow(color: .black.opacity(0.42), radius: 11, y: 6)
                .frame(width: Self.cardW, height: Self.cardH)
                .rotationEffect(.radians(angle))
                .position(x: center.x, y: center.y)
            Canvas { ctx, _ in Self.drawHook(&ctx, from: end + dir * 14, to: slot, down: down) }
        }
        .frame(width: Self.frameW, height: Self.frameH, alignment: .topLeading)
    }

    private static func cg(_ v: SIMD2<Double>) -> CGPoint { CGPoint(x: v.x, y: v.y) }

    /// Punkt und Laufrichtung (zur Klemme hin) `s` pt vor dem Bandende.
    private static func sample(_ pts: [SIMD2<Double>], back s: Double) -> (SIMD2<Double>, SIMD2<Double>) {
        var rem = s
        for i in stride(from: pts.count - 1, to: 0, by: -1) {
            let d = pts[i] - pts[i - 1], l = simd_length(d)
            guard l > 1e-9 else { continue }
            if rem <= l { return (pts[i] - d / l * rem, d / l) }
            rem -= l
        }
        return (pts[0], SIMD2(0, 1))
    }

    /// Stoffband (weiß, Kantenschatten, feines Gewebe, senkrechter Schriftzug).
    private static func drawBand(_ ctx: inout GraphicsContext, line: [SIMD2<Double>]) {
        let path = bandPath(line)
        let round = StrokeStyle(lineWidth: bandW, lineJoin: .round)
        ctx.drawLayer { l in
            l.addFilter(.shadow(color: .black.opacity(0.3), radius: 3, x: 0, y: 2))
            l.stroke(path, with: .color(Color(red: 0.66, green: 0.71, blue: 0.78)), style: round)
        }
        ctx.drawLayer { l in   // weicher Verlauf: Kante dunkler, Mitte hell
            l.addFilter(.blur(radius: 2.2))
            for (w, c) in [(bandW - 2, 0.84), (bandW - 8, 0.91), (bandW - 15, 0.96), (bandW - 22, 0.99)] {
                l.stroke(path, with: .color(Color(red: c, green: c + 0.01, blue: min(1, c + 0.03))),
                         style: StrokeStyle(lineWidth: w, lineJoin: .round))
            }
        }
        let weave = StrokeStyle(lineWidth: bandW - 1, lineJoin: .round, dash: [0.7, 1.5])
        ctx.stroke(path, with: .color(.black.opacity(0.07)), style: weave)
        ctx.stroke(path, with: .color(.white.opacity(0.35)), style: StrokeStyle(lineWidth: bandW - 1, lineJoin: .round, dash: [0.5, 2.9], dashPhase: 1.2))
        let font = Font.system(size: 10, weight: .heavy, design: .monospaced)
        func put(_ item: GraphicsContext.ResolvedText, _ s: Double) {
            let (pt, t) = sample(line, back: s)
            var c = ctx
            c.translateBy(x: pt.x, y: pt.y); c.rotate(by: .radians(atan2(-t.y, -t.x)))
            c.draw(item, at: .zero)
        }
        for (i, ch) in "DROPSHELF".enumerated() {
            put(ctx.resolve(Text(String(ch)).font(font).foregroundColor(NordicCobalt.accent)), 8 + (Double(i) + 0.5) * 6.5)
        }
        let (pt, t) = sample(line, back: 77)   // Logo über dem Schriftzug
        var c = ctx
        c.translateBy(x: pt.x, y: pt.y); c.rotate(by: .radians(atan2(-t.y, -t.x)))
        c.draw(ctx.resolve(Image(nsImage: NSApp.applicationIconImage)), in: CGRect(x: -6, y: -6, width: 12, height: 12))
    }

    /// Dünner Drahthaken: Öse an der Klemme, Draht bis in den Kartenschlitz.
    private static func drawHook(_ ctx: inout GraphicsContext, from eye: SIMD2<Double>, to slot: SIMD2<Double>, down: SIMD2<Double>) {
        let tip = slot + down * 1.5
        let wire = Path { $0.move(to: cg(eye)); $0.addLine(to: cg(tip)) }
        let ring = Path(ellipseIn: CGRect(x: eye.x - 3.6, y: eye.y - 3.6, width: 7.2, height: 7.2))
        ctx.drawLayer { l in
            l.addFilter(.shadow(color: .black.opacity(0.35), radius: 1.5, x: 0, y: 1))
            l.stroke(wire, with: .color(NordicCobalt.metalLo.opacity(0.9)), style: StrokeStyle(lineWidth: 3, lineCap: .round))
            l.stroke(ring, with: .color(NordicCobalt.metalLo.opacity(0.9)), lineWidth: 2.4)
        }
        ctx.stroke(wire, with: .color(NordicCobalt.metalHi), style: StrokeStyle(lineWidth: 1.6, lineCap: .round))
        ctx.stroke(ring, with: .color(NordicCobalt.metalHi), lineWidth: 1.2)
    }

    /// Glatte Kurve durch die Seilpunkte (Mittelpunkte als Stützstellen).
    private static func bandPath(_ pts: [SIMD2<Double>]) -> Path {
        Path { path in
            guard let first = pts.first else { return }
            let cg = { (v: SIMD2<Double>) in CGPoint(x: v.x, y: v.y) }
            path.move(to: cg(first))
            for i in 1..<max(1, pts.count - 1) {
                path.addQuadCurve(to: cg((pts[i] + pts[i + 1]) / 2), control: cg(pts[i]))
            }
            if let last = pts.last { path.addLine(to: cg(last)) }
        }
    }

    // MARK: Zeiger
    private var pointer: some Gesture {
        DragGesture(minimumDistance: 0, coordinateSpace: .local)
            .onChanged { v in
                if press == nil { press = Press(part: hit(v.startLocation), start: Date()) }
                guard var pr = press, let part = pr.part else { return }
                if reduceMotion {
                    if part == Rope.card, hypot(v.translation.width, v.translation.height) >= Tune.dragThreshold {
                        offset = v.translation
                    }
                    return
                }
                let at = SIMD2(Double(v.location.x), Double(v.location.y))
                if !pr.dragging {
                    guard hypot(v.translation.width, v.translation.height) >= Tune.dragThreshold else { return }
                    pr.dragging = true; press = pr
                    model.grab = part; model.grabOffset = at - model.p[part]; model.tilt = 0
                }
                wake()
                guard part == Rope.card else { model.target = at; return }
                var s = at - model.grabOffset - Self.rest   // Kartenmitte relativ zur Ruhelage
                s.y = max(s.y, -Tune.dragUp)
                if simd_length(s) > Tune.dragRadius { s = simd_normalize(s) * Tune.dragRadius }
                var c = Self.rest + s
                let u = c - model.anchor, d = max(simd_length(u), 1e-6)
                c = model.anchor + u * (min(Tune.anchorMax, max(Tune.anchorMin, d)) / d)
                model.target = c + model.grabOffset
            }
            .onEnded { _ in
                defer { press = nil }
                guard let pr = press, let part = pr.part else { return }
                if reduceMotion {
                    if offset != .zero { offset = .zero } else if part == Rope.card { back.toggle() }
                    return
                }
                if pr.dragging { model.release() }
                else if part == Rope.card, Date().timeIntervalSince(pr.start) < Tune.clickTime { model.flip() }
                wake()
            }
    }

    /// Karte (Index `Rope.card`), nächster Seilpunkt des Bands oder nichts.
    private func hit(_ at: CGPoint) -> Int? {
        let p = SIMD2(Double(at.x), Double(at.y))
        let center = reduceMotion ? Self.rest : model.p[Rope.card]
        let a = reduceMotion ? 0 : model.cardAngle
        let d = p - center
        let u = d.x * cos(a) + d.y * sin(a), v = -d.x * sin(a) + d.y * cos(a)
        if abs(u) <= Self.cardW / 2, abs(v) <= Self.cardH / 2 { return Rope.card }
        guard !reduceMotion else { return nil }
        let near = (1...Tune.segments).min { simd_distance(model.p[$0], p) < simd_distance(model.p[$1], p) }!
        return simd_distance(model.p[near], p) <= Tune.bandHit ? near : nil
    }

    private func wake() { model.quiet = 0; if paused { model.last = nil; paused = false } }

    // MARK: Karte
    private var shown: String {
        let n = name.trimmingCharacters(in: .whitespaces)
        return n.isEmpty ? "DropShelf" : n
    }
    private var hasName: Bool { !name.trimmingCharacters(in: .whitespaces).isEmpty }
    private var version: String { appVersion }

    /// Langloch oben in der Karte (Vertiefung, in die der Haken greift).
    private func slot(shine: Double) -> some View {
        ZStack {
            AluSurface(shape: Capsule(style: .continuous), shine: shine).frame(width: 46, height: 15)
                .shadow(color: .black.opacity(0.35), radius: 1.5, y: 1)
            Capsule(style: .continuous)
                .fill(LinearGradient(colors: [.black.opacity(0.9), .black.opacity(0.5)], startPoint: .top, endPoint: .bottom))
                .frame(width: 36, height: 7)
        }
        .padding(.top, Self.slotY - 7.5)
    }

    /// Klemme (Crimp) aus gebürstetem Alu mit Pressrillen und Öse.
    private func clamp(at c: SIMD2<Double>, angle: Double, shine: Double) -> some View {
        AluSurface(shape: RoundedRectangle(cornerRadius: 4, style: .continuous), shine: shine)
            .overlay(alignment: .top) {
                VStack(spacing: 2) { ForEach(0..<3) { _ in Rectangle().fill(.black.opacity(0.28)).frame(height: 0.8) } }.padding(.top, 5)
            }
            .overlay(alignment: .bottom) { Circle().fill(.black.opacity(0.65)).frame(width: 7, height: 7).padding(.bottom, 3.5) }
            .frame(width: 38, height: 26)
            .shadow(color: .black.opacity(0.35), radius: 2.5, y: 1.5)
            .rotationEffect(.radians(angle))
            .position(x: c.x, y: c.y)
    }

    /// Gravierte Schrift: dunkle Füllung, dunkle Innenkante oben, helle Kante unten.
    private func engraved(_ s: String, size: Double, tracking: Double) -> some View {
        let t = Text(s).font(.system(size: size, weight: .heavy)).tracking(tracking)
        return ZStack {
            t.foregroundStyle(.white.opacity(0.85)).offset(y: 0.6)
            t.foregroundStyle(.black.opacity(0.7)).offset(y: -0.5)
            t.foregroundStyle(NordicCobalt.deep)
        }
    }

    /// Farbe des Wellenbands (dunkles Kobalt, Wellen in `wave`): hier ändern.
    private static let band = (tint: NordicCobalt.accentPill, wave: NordicCobalt.highlight)

    /// Hintergrund der Vorderseite: Navy, Kobalt-Licht oben links, Icon-Motiv als Wasserzeichen unten rechts,
    /// darüber eine schwache Navy-Bürstung (eloxiertes Alu; Glanz folgt `shine`/`aluLight`).
    private func frontBackground(shine: Double) -> some View {
        ZStack {
            NordicCobalt.deep
            RadialGradient(colors: [NordicCobalt.accent.opacity(0.45), .clear], center: .topLeading, startRadius: 0, endRadius: 230)
            Image(systemName: "tray.and.arrow.down").font(.system(size: 210, weight: .semibold))
                .foregroundStyle(NordicCobalt.accent.opacity(0.16))
                .offset(x: 55, y: 45).frame(width: Self.cardW, height: Self.cardH, alignment: .bottomTrailing)
            AluSurface(shape: Rectangle(), shine: shine, tone: Color(red: 0.16, green: 0.24, blue: 0.5), gloss: 0.6, edges: false, curvature: 0.04)
                .blendMode(.overlay).opacity(Self.brushing)
        }
        .clipped()
    }
    private static let brushing = 1.0

    /// Vorderseite „Ausweis“: App-Icon als Foto links, Angaben rechts, Begrüßung mit Name, Wellenband unten.
    private func front(shine: Double) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .top, spacing: 8) {   // Kopfzeile: Foto + App links, Version rechts
                ZStack {
                    AluChip(shape: RoundedRectangle(cornerRadius: 11, style: .continuous))
                    Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 32, height: 32)
                }
                .frame(width: 44, height: 50)
                Spacer(minLength: 0)
                VStack(alignment: .trailing, spacing: 2) {
                    if hasName { Text("DropShelf").font(.system(size: 10, weight: .bold)).foregroundStyle(.white) }
                    Text("V\(version)").font(.system(size: 8, weight: .semibold)).tracking(0.8).foregroundStyle(.white.opacity(0.75))
                }
                .lineLimit(1).padding(.top, 5)
            }
            .padding(.horizontal, 14).padding(.top, 32)
            Spacer(minLength: 8)
            HStack(alignment: .top, spacing: 8) {   // Namensblock mit senkrechtem Akzentstrich
                Capsule(style: .continuous).fill(NordicCobalt.highlight).frame(width: 3)
                VStack(alignment: .leading, spacing: 2) {
                    Text(hasName ? "Hallo" : "Dein Pass für").font(.system(size: 11, weight: .medium)).foregroundStyle(.white.opacity(0.85))
                    Text(hasName ? "\(shown)." : "DropShelf.").font(.system(size: 30, weight: .heavy)).foregroundStyle(NordicCobalt.highlight)
                        .lineLimit(2).minimumScaleFactor(0.5).fixedSize(horizontal: false, vertical: true)
                }
            }
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 14)
            Spacer(minLength: 14)
            ZStack(alignment: .bottomLeading) {
                Rectangle().fill(Self.band.tint)
                Waves(phase: 0).stroke(Self.band.wave.opacity(0.22), lineWidth: 1.2)
                Waves(phase: 1.3).stroke(Self.band.wave.opacity(0.14), lineWidth: 1)
                Waves(phase: 2.6).stroke(Self.band.wave.opacity(0.1), lineWidth: 2.4).blur(radius: 1.5)
                Text("ALL ACCESS · MAC").font(.system(size: 7, weight: .bold)).tracking(1.4)
                    .foregroundStyle(.white).padding(.horizontal, 14).padding(.bottom, 8)
            }
            .frame(height: 48).clipped()
        }
        .frame(width: Self.cardW, height: Self.cardH)
        .background { frontBackground(shine: shine) }
        .overlay(alignment: .top) { slot(shine: shine) }
        .overlay {   // sanfter Glanzstreifen, wandert mit der Auslenkung
            LinearGradient(colors: [.clear, .white.opacity(0.16), .clear],
                           startPoint: UnitPoint(x: 0.1 + shine * 0.9, y: 0), endPoint: UnitPoint(x: 0.5 + shine * 0.9, y: 1))
                .blendMode(.plusLighter).allowsHitTesting(false)
        }
    }

    private func backSide(shine: Double) -> some View {
        let plate = RoundedRectangle(cornerRadius: 12, style: .continuous)
        return VStack(spacing: 0) {
            Spacer(minLength: 22)
            ZStack {   // Alu-Plakette mit eingelassenem Icon und Gravur
                AluSurface(shape: plate, shine: shine).shadow(color: .black.opacity(0.4), radius: 5, y: 3)
                VStack(spacing: 5) {
                    Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 54, height: 54)
                        .shadow(color: .black.opacity(0.4), radius: 3, y: 2)
                    engraved("DROPSHELF", size: 12, tracking: 2)
                }
            }
            .frame(width: 124, height: 100)
            Text(shown).font(.system(size: 17, weight: .bold)).foregroundStyle(.white)
                .lineLimit(1).minimumScaleFactor(0.5).padding(.top, 12)
            Text("Danke, dass du DropShelf nutzt.").font(.system(size: 8, weight: .medium))
                .foregroundStyle(.white.opacity(0.7)).padding(.top, 3)
            Spacer(minLength: 8)
            ZStack {   // Alu-Streifen wie ein Magnetstreifen
                AluSurface(shape: Rectangle(), shine: shine)
                engraved("V\(version) · macOS", size: 9, tracking: 1.4)
            }
            .frame(height: 26).padding(.bottom, 22)
        }
        .frame(width: Self.cardW, height: Self.cardH)
        .background {
            ZStack {
                LinearGradient(colors: [NordicCobalt.deep, NordicCobalt.accent], startPoint: .top, endPoint: .bottom)
                Waves(phase: 0.6).stroke(NordicCobalt.highlight.opacity(0.18), lineWidth: 1).offset(y: -70)
                Waves(phase: 2.0).stroke(NordicCobalt.highlight.opacity(0.12), lineWidth: 1).offset(y: 80)
            }
        }
        .overlay(alignment: .top) { slot(shine: shine) }
    }
}

/// Dreht Vorder- und Rückseite; Rückseite wird gegengedreht, damit sie nicht gespiegelt erscheint.
private struct Flip<F: View, B: View>: View, Animatable {
    var angle: Double
    let front: F, back: B
    nonisolated var animatableData: Double { get { angle } set { angle = newValue } }
    var body: some View {
        ZStack {
            if cos(angle * .pi / 180) < 0 { back.rotation3DEffect(.degrees(180), axis: (0, 1, 0)) } else { front }
        }
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))   // vor der 3D-Drehung, sonst schneidet ein flaches Rechteck die Perspektive ab
        .rotation3DEffect(.degrees(angle), axis: (0, 1, 0), perspective: 0.5)
    }
}

private struct Waves: Shape {
    var phase: Double
    func path(in r: CGRect) -> Path {
        var p = Path()
        let y = r.midY + sin(phase) * 8
        p.move(to: CGPoint(x: r.minX, y: y))
        p.addCurve(to: CGPoint(x: r.maxX, y: y - 10 + cos(phase) * 8),
                   control1: CGPoint(x: r.width * 0.3, y: y - 28 - phase * 3),
                   control2: CGPoint(x: r.width * 0.65, y: y + 30 + phase * 3))
        return p
    }
}
