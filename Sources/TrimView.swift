import AVKit
import SwiftUI

/// Player, Marke und Ausschnitt des Kürzen-Fensters. `close()` beendet Ton und Beobachter; danach gibt nichts das Modell mehr fest.
@MainActor final class TrimModel: ObservableObject {
    struct Unusable: LocalizedError { let errorDescription: String? }

    let url: URL
    let player = AVPlayer()
    @Published private(set) var selection: TrimSelection?  // nil: noch nicht geladen
    @Published private(set) var time = 0.0
    @Published private(set) var playing = false
    @Published private(set) var videoSize: CGSize?  // nil: nur Ton
    @Published private(set) var frames: [CGImage?] = []
    @Published private(set) var peaks: [Float] = []
    private var ticks: Any?
    private var status: NSKeyValueObservation?
    private var running = false  // der Player läuft wirklich (nicht nur gewünscht)
    private var wanted: Double?  // Ziel des laufenden Sprungs

    init(url: URL) { self.url = url }

    /// Lädt Datei und Zeitleiste. Wirft `Unusable` mit Meldung; abgebrochen (Fenster zu): `CancellationError`.
    func load() async throws {
        let asset = AVURLAsset(url: url), name = url.lastPathComponent
        let playable = (try? await asset.load(.isPlayable)) == true
        let seconds = (try? await asset.load(.duration))?.seconds ?? 0
        let track = try? await asset.loadTracks(withMediaType: .video).first
        let shape = try? await track?.load(.naturalSize, .preferredTransform)
        try Task.checkCancellation()
        guard playable else {
            throw Unusable(errorDescription: "„\(name)“ kann nicht abgespielt werden. Die Datei ist beschädigt oder das Format wird nicht unterstützt.")
        }
        guard let s = TrimSelection(duration: seconds) else { throw Unusable(errorDescription: "„\(name)“ lässt sich nicht kürzen.") }
        if let shape {
            let r = CGRect(origin: .zero, size: shape.0).applying(shape.1)
            videoSize = r.isEmpty ? CGSize(width: 16, height: 9) : r.size
        }
        player.replaceCurrentItem(with: AVPlayerItem(asset: asset))
        ticks = player.addPeriodicTimeObserver(forInterval: CMTime(value: 1, timescale: 30), queue: .main) { [weak self] t in
            MainActor.assumeIsolated { self?.tick(t.seconds) }
        }
        status = player.observe(\.timeControlStatus) { [weak self] _, _ in Task { @MainActor in self?.statusChanged() } }
        selection = s
        if videoSize != nil {
            frames = Array(repeating: nil, count: FilmStrip.count)
            await FilmStrip.load(url, duration: s.duration) { [weak self] i, image in self?.frames[i] = image }
        } else {
            peaks = (try? await Peaks.load(url)) ?? []
        }
    }

    func close() {
        pause()
        if let ticks { player.removeTimeObserver(ticks) }
        ticks = nil
        status = nil
        player.replaceCurrentItem(with: nil)
    }

    // MARK: Abspielen

    func toggle() { playing ? pause() : play() }

    func pause() {
        playing = false
        running = false
        player.pause()
    }

    private func play() {
        guard let s = selection, let item = player.currentItem else { return }
        playing = true
        item.forwardPlaybackEndTime = s.range.end  // hier hält der Player selbst an
        time = s.playStart(from: time)
        Task {
            await player.seek(to: TrimSelection.time(time), toleranceBefore: .zero, toleranceAfter: .zero)
            guard playing else { return }
            running = true
            player.play()
        }
    }

    private func tick(_ t: Double) {
        guard player.timeControlStatus == .playing, wanted == nil, let s = selection else { return }
        time = min(max(t, s.start), s.end)
    }

    /// Von selbst angehalten: am Ende des Ausschnitts oder durch das System.
    private func statusChanged() {
        guard running, player.timeControlStatus == .paused, let s = selection else { return }
        playing = false
        running = false
        if player.currentTime().seconds >= s.end - 0.1 { time = s.end }
    }

    // MARK: Ausschnitt

    /// Marke oder Griff nach `t`; die Vorschau zeigt das Bild dort. Außerhalb des Ausschnitts läuft nichts weiter.
    func move(_ target: TrimTarget, to t: Double) {
        guard var s = selection, t.isFinite else { return }
        switch target {
        case .playhead: time = min(max(t, 0), s.duration)
        case .start: s.moveStart(to: t); time = s.start
        case .end: s.moveEnd(to: t); time = s.end
        }
        if target != .playhead || !s.plays(at: time) { pause() }
        if s != selection { selection = s }
        seek()
    }

    func position(_ target: TrimTarget) -> Double {
        switch target {
        case .playhead: time
        case .start: selection?.start ?? 0
        case .end: selection?.end ?? 0
        }
    }

    /// Schrittweite für Pfeiltasten: fein oder (⇧) grob, bei langen Dateien ein Hundertstel der Länge.
    func step(coarse: Bool) -> Double { coarse ? max(1, (selection?.duration ?? 0) / 100) : 0.1 }

    /// Immer nur ein Sprung zur Zeit, danach gleich zum neuesten Ziel: Sonst bliebe das Bild beim Ziehen stehen.
    private func seek() {
        guard wanted == nil else { wanted = time; return }
        wanted = time
        Task { [weak self, player] in
            while let t = self?.wanted {
                await player.seek(to: TrimSelection.time(t), toleranceBefore: .zero, toleranceAfter: .zero)
                if self?.wanted == t { self?.wanted = nil }
            }
        }
    }
}

// MARK: - Fenster

struct TrimView: View {
    @ObservedObject var model: TrimModel
    let session: TrimSession

    var body: some View {
        VStack(spacing: 12) {
            HStack(alignment: .top, spacing: 12) {
                preview
                VStack(spacing: 12) {
                    EditorCard(title: "Ausschnitt") {
                        EditorRow("Start", time(model.selection?.start))
                        EditorRow("Ende", time(model.selection?.end))
                        EditorRow("Dauer", time(model.selection?.length))
                    }
                    EditorCard(title: "Datei") {
                        EditorRow("Länge", time(model.selection?.duration))
                        EditorRow("Größe", FileInfo.bytes(FileInfo.size(model.url)))
                        EditorRow("Format", model.url.pathExtension.uppercased())
                    }
                }
                .frame(width: editorInspectorWidth)
            }
            Timeline(model: model)
            EditorFooter(hint: "Das Original bleibt unverändert.") {
                Button("Abbrechen") { session.cancel() }.keyboardShortcut(.cancelAction).buttonStyle(BarButtonStyle(kind: .quiet))
                Button("Speichern") { if let s = model.selection { session.trim(s.range) } }
                    .keyboardShortcut(.defaultAction).buttonStyle(BarButtonStyle(kind: .primary))
                    .disabled(model.selection?.isFull ?? true)
                    .help(model.selection?.isFull ?? true ? "Zuerst Start oder Ende verschieben" : "Ausschnitt als neue Datei speichern")
            }
        }
        .padding(14)
        .task {
            do { try await model.load() } catch {
                if !Task.isCancelled { session.fail(error.localizedDescription) }  // abgebaut: nichts mehr melden
            }
        }
        .onDisappear { model.close() }
    }

    private func time(_ s: Double?) -> String { s.map { TimeScale.text($0) } ?? "–" }

    private var preview: some View {
        Group {
            if let size = model.videoSize {
                PlayerView(player: model.player).aspectRatio(size, contentMode: .fit)
                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .accessibilityElement().accessibilityLabel("Vorschau von \(model.url.lastPathComponent)")
            } else if model.selection != nil {
                Image(systemName: "waveform").font(.system(size: 64, weight: .light)).foregroundStyle(NordicCobalt.accentIcon)
                    .padding(.bottom, 46)  // Platz der Kapsel
                    .accessibilityHidden(true)
            } else {
                ProgressView().controlSize(.small)
            }
        }
        .editorWell()
        .overlay(alignment: .bottom) { controls.padding(.bottom, 14) }
    }

    private var controls: some View {
        HStack(spacing: 6) {
            Button { model.move(.playhead, to: model.position(.start)) } label: { Image(systemName: "backward.end.fill") }
                .help("Zum Start des Ausschnitts").accessibilityLabel("Zum Start des Ausschnitts")
            Button { model.toggle() } label: { Image(systemName: model.playing ? "pause.fill" : "play.fill") }
                .keyboardShortcut(.space, modifiers: [])
                .help(model.playing ? "Anhalten (Leertaste)" : "Ausschnitt abspielen (Leertaste)")
                .accessibilityLabel(model.playing ? "Anhalten" : "Ausschnitt abspielen")
            Button { model.move(.playhead, to: model.position(.end)) } label: { Image(systemName: "forward.end.fill") }
                .help("Zum Ende des Ausschnitts").accessibilityLabel("Zum Ende des Ausschnitts")
            Text(TimeScale.text(model.time)).font(.system(size: 12.5, weight: .medium)).monospacedDigit()
                .foregroundStyle(NordicCobalt.textPrimary)
                .padding(.horizontal, 6)
                .accessibilityLabel("Aktuelle Zeit").accessibilityValue(TimeScale.spoken(model.time))
        }
        .buttonStyle(BarButtonStyle(kind: .icon))
        .glassCapsule()
        .disabled(model.selection == nil)
    }
}

private struct PlayerView: NSViewRepresentable {
    let player: AVPlayer
    func makeNSView(context: Context) -> AVPlayerView {
        let v = AVPlayerView()
        v.controlsStyle = .none
        v.updatesNowPlayingInfoCenter = false  // Medientasten kennen den Ausschnitt nicht
        v.player = player
        return v
    }
    func updateNSView(_ v: AVPlayerView, context: Context) {}
    static func dismantleNSView(_ v: AVPlayerView, coordinator: ()) { v.player = nil }
}

// MARK: - Zeitleiste

private struct Timeline: View {
    @ObservedObject var model: TrimModel
    @FocusState private var focus: TrimTarget?
    @State private var drag: (from: CGPoint, target: TrimTarget, offset: Double)?
    private static let ruler = 20.0, track = 54.0

    var body: some View {
        GeometryReader { g in
            let pad = TrimTarget.handle
            let scale = TimeScale(width: g.size.width - 2 * pad, duration: model.selection?.duration ?? 1)
            ZStack(alignment: .topLeading) {
                ZStack {
                    NordicCobalt.well
                    if let s = model.selection {
                        Strip(frames: model.frames, peaks: model.peaks).equatable().padding(.horizontal, pad)
                        HStack(spacing: 0) {
                            NordicCobalt.dimmed.frame(width: pad + scale.x(s.start))
                            Spacer(minLength: 0)
                            NordicCobalt.dimmed.frame(width: max(0, g.size.width - pad - scale.x(s.end)))
                        }
                    }
                }
                .frame(width: g.size.width, height: Self.track)
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                .offset(y: Self.ruler)
                .accessibilityHidden(true)
                if let s = model.selection {
                    Ruler(scale: scale).frame(width: max(0, scale.width), height: Self.ruler).offset(x: pad)
                    selection(s, scale)
                    playhead.offset(x: pad + scale.x(model.time) - 6)
                }
            }
            .overlay {  // liegt über den Griffen: Sie nehmen Fokus an und würden den Klick sonst selbst schlucken
                Color.clear.contentShape(Rectangle()).gesture(dragging(scale)).accessibilityHidden(true)
                    .help("Griffe oder Marke ziehen, oder mit den Pfeiltasten verschieben (⇧ für große Schritte)")
            }
        }
        .frame(height: Self.ruler + Self.track)
        .onChange(of: model.selection == nil) { focus = .playhead }
    }

    private func selection(_ s: TrimSelection, _ scale: TimeScale) -> some View {
        let x = scale.x(s.start), w = scale.x(s.end) - x, pad = TrimTarget.handle
        return ZStack(alignment: .topLeading) {
            Rectangle().fill(NordicCobalt.accent).frame(width: w, height: 3).offset(x: pad)
            Rectangle().fill(NordicCobalt.accent).frame(width: w, height: 3).offset(x: pad, y: Self.track - 3)
            handle(.start, "Start des Ausschnitts")
            handle(.end, "Ende des Ausschnitts").offset(x: pad + w)
        }
        .offset(x: x, y: Self.ruler)
    }

    private func handle(_ t: TrimTarget, _ label: String) -> some View {
        let r = 8.0, left = t == .start
        let shape = UnevenRoundedRectangle(topLeadingRadius: left ? r : 0, bottomLeadingRadius: left ? r : 0,
                                           bottomTrailingRadius: left ? 0 : r, topTrailingRadius: left ? 0 : r, style: .continuous)
        return shape.fill(NordicCobalt.accent)
            .overlay(Capsule().fill(.white).frame(width: 2.5, height: 18))
            .overlay(shape.strokeBorder(.white, lineWidth: focus == t ? 2 : 0))
            .frame(width: TrimTarget.handle, height: Self.track)
            .modifier(Adjustable(model: model, target: t, label: label, focus: $focus))
    }

    private var playhead: some View {
        VStack(spacing: 0) {
            Circle().fill(NordicCobalt.error).frame(width: 11, height: 11)
                .overlay(Circle().strokeBorder(.white, lineWidth: focus == .playhead ? 2 : 0))
            Rectangle().fill(NordicCobalt.error).frame(width: 2).shadow(color: .white.opacity(0.7), radius: 0.5)
        }
        .frame(width: 12, height: Self.track + 12)
        .offset(y: Self.ruler - 12)
        .modifier(Adjustable(model: model, target: .playhead, label: "Abspielmarke", focus: $focus))
    }

    /// Gegriffen wird beim Aufsetzen, mit Abstand zur Grenze: Der Griff springt nicht unter den Zeiger. Oben im Lineal immer die Marke.
    private func dragging(_ scale: TimeScale) -> some Gesture {
        DragGesture(minimumDistance: 0)
            .onChanged { v in
                guard let s = model.selection else { return }
                let pad = TrimTarget.handle
                if drag?.from != v.startLocation {
                    let from = v.startLocation.x - pad, a = scale.x(s.start), b = scale.x(s.end)
                    let target = v.startLocation.y < Self.ruler ? .playhead : TrimTarget.at(from, start: a, end: b)
                    drag = (v.startLocation, target, target == .start ? a - from : target == .end ? b - from : 0)
                    focus = target
                }
                guard let drag else { return }
                if drag.target == .playhead || v.translation.width != 0 {
                    model.move(drag.target, to: scale.time(v.location.x - pad + drag.offset))
                }
            }
            .onEnded { _ in drag = nil }
    }
}

/// Griff oder Marke: Pfeiltasten bei Fokus und Anpassen mit VoiceOver.
private struct Adjustable: ViewModifier {
    let model: TrimModel
    let target: TrimTarget
    let label: String
    var focus: FocusState<TrimTarget?>.Binding

    func body(content: Content) -> some View {
        let now = model.position(target)
        content
            .focusable(interactions: .edit)
            .focused(focus, equals: target)
            .focusEffectDisabled()
            .onKeyPress(keys: [.leftArrow, .rightArrow], phases: [.down, .repeat]) { k in
                // Erst nach dem laufenden View-Update: SwiftUI ruft hier mitten darin auf.
                Task { @MainActor in move(k.key == .rightArrow ? 1 : -1, coarse: k.modifiers.contains(.shift)) }
                return .handled
            }
            .accessibilityElement()
            .accessibilityLabel(label)
            .accessibilityValue(TimeScale.spoken(now))
            .accessibilityAdjustableAction { d in
                let coarse = (model.selection?.duration ?? 0) > 10
                switch d {
                case .increment: move(1, coarse: coarse)
                case .decrement: move(-1, coarse: coarse)
                @unknown default: break
                }
            }
    }

    private func move(_ d: Double, coarse: Bool) { model.move(target, to: model.position(target) + d * model.step(coarse: coarse)) }
}

private struct Ruler: View {
    let scale: TimeScale
    var body: some View {
        Canvas { ctx, size in
            let step = scale.step()
            for i in 0...Int(scale.duration / step * 5) {  // vier kleine Striche zwischen den Zeiten
                let t = Double(i) * step / 5, x = scale.x(t), big = i % 5 == 0
                ctx.fill(Path(CGRect(x: x, y: size.height - (big ? 10 : 6), width: 1, height: big ? 6 : 2)), with: .color(NordicCobalt.settingsSecondary))
                guard big else { continue }
                let label = ctx.resolve(Text(TimeScale.text(t, tenths: step < 1)).font(.system(size: 10)).monospacedDigit()
                    .foregroundStyle(NordicCobalt.settingsSecondary))
                if x + 4 + label.measure(in: size).width <= size.width { ctx.draw(label, at: CGPoint(x: x + 4, y: 0), anchor: .topLeading) }
            }
        }
        .accessibilityHidden(true)
    }
}

/// Filmstreifen oder Wellenform; hängt nicht an der Abspielzeit und wird darum nicht bei jedem Bild neu gezeichnet.
private struct Strip: View, Equatable {
    let frames: [CGImage?], peaks: [Float]

    nonisolated static func == (a: Strip, b: Strip) -> Bool {
        a.peaks == b.peaks && a.frames.count == b.frames.count && zip(a.frames, b.frames).allSatisfy { $0 === $1 }
    }

    var body: some View {
        Canvas { ctx, size in
            let cell = size.width / Double(max(frames.count, 1))
            for (i, image) in frames.enumerated() {
                guard let image else { continue }
                let r = CGRect(x: Double(i) * cell, y: 0, width: cell + 0.5, height: size.height)
                let k = max(r.width / Double(image.width), r.height / Double(image.height))
                let w = Double(image.width) * k, h = Double(image.height) * k
                ctx.drawLayer { c in
                    c.clip(to: Path(r))
                    c.draw(Image(decorative: image, scale: 1), in: CGRect(x: r.midX - w / 2, y: r.midY - h / 2, width: w, height: h))
                }
            }
            // Leise Aufnahmen bleiben sichtbar: Die lauteste Stelle füllt die Höhe.
            let loud = Double(max(peaks.max() ?? 0, 0.01)), bar = size.width / Double(max(peaks.count, 1))
            for (i, p) in peaks.enumerated() {
                let h = max(1.5, Double(p) / loud * (size.height - 16))
                ctx.fill(Path(CGRect(x: Double(i) * bar, y: (size.height - h) / 2, width: max(1, bar * 0.65), height: h)), with: .color(NordicCobalt.accentIcon))
            }
        }
    }
}
