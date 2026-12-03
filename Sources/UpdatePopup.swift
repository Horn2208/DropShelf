import AppKit
import SwiftUI
#if SPARKLE
import Sparkle
#endif

/// Ein Zustand des Update-Pop-ups: Titel, Hinweise, Fortschritt und bis zu drei Knöpfe.
struct UpdateContent {
    struct Choice {
        let title: String
        let run: @MainActor () -> Void
    }
    enum Bar { case none, busy, value(Double) }

    var title: String
    var detail: String?
    var notes: [String] = []
    var bar: Bar = .none
    var primary: Choice?
    var secondary: Choice?
    var skip: Choice?

    static var installedVersion: String { Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "?" }

    /// „Neues Update“ (Sparkle-Treiber und Debug-Vorschau).
    static func found(_ version: String, notes: [String], install: Choice, later: Choice, skip: Choice?) -> UpdateContent {
        UpdateContent(title: "Neues Update", detail: "DropShelf \(version) ist da – du hast \(installedVersion).",
                      notes: notes, primary: install, secondary: later, skip: skip)
    }
}

/// Update-Hinweis als Glas-Panel wie Verlauf/⌃V (rundes Glas, eigener Schatten, Pop beim Öffnen).
/// Nur nach Klick des Nutzers (`focus`) wird DropShelf sichtbar aktiv und das Pop-up Schlüsselfenster (Enter/Esc).
/// Sonst (geplante Prüfung) nur nach vorn: Als nicht aktivierendes Panel würde es sonst still die Tastatur der App
/// übernehmen, in der gerade getippt wird – ein Enter dort würde „Aktualisieren“ auslösen.
@MainActor
enum UpdatePopup {
    private static var panel: UpdatePanel?

    static func show(_ c: UpdateContent, focus: Bool = false) {
        let p = panel ?? UpdatePanel(c)
        panel = p
        p.host.rootView = UpdatePopupView(c: c)
        let fit = p.host.fittingSize, m = RoundGlassHost.margin
        let size = CGSize(width: fit.width + 2 * m, height: fit.height + 2 * m)
        var f = NSRect(origin: .zero, size: size)
        if p.isVisible {  // neuer Zustand: Oberkante und Mitte bleiben
            f.origin = CGPoint(x: p.frame.midX - size.width / 2, y: p.frame.maxY - size.height)
        } else {  // oben mittig auf dem Bildschirm mit der Maus
            let mouse = NSEvent.mouseLocation
            let vf = (NSScreen.screens.first { $0.frame.contains(mouse) } ?? NSScreen.main ?? NSScreen.screens[0]).visibleFrame
            f.origin = CGPoint(x: vf.midX - size.width / 2, y: vf.maxY - vf.height * 0.18 - size.height)
        }
        if f != p.frame { p.setFrame(f, display: true) }
        if focus { self.focus() } else { p.orderFrontRegardless() }
        GlassKit.retintSoon(p.glass)
    }

    static func focus() {
        guard let panel else { return }
        NSApp.activate()
        panel.makeKeyAndOrderFront(nil)
    }

    static func close() {
        panel?.close()
        panel = nil
    }

    #if DEBUG
    /// `-DebugUpdatePopup YES`: „Neues Update“ mit Beispieldaten, ohne Sparkle und Netz. Knöpfe schließen nur.
    /// Ohne Fokus, damit die Vorschau keine Tastendrücke aus anderen Apps abfängt.
    static func preview() {
        let notes = UpdateCheck.releaseNotes("<ul><li>Update-Hinweis jetzt im Glas-Look wie das Shelf</li>"
                                             + "<li>Version und kurze Notizen auf einen Blick</li><li>Ein Klick: laden, installieren, neu starten</li></ul>", html: true)
        show(.found("3.4", notes: notes, install: .init(title: "Aktualisieren", run: close),
                    later: .init(title: "Nicht jetzt", run: close), skip: .init(title: "Diese Version überspringen", run: close)))
    }
    #endif
}

private final class UpdatePanel: NSPanel {
    let host: NSHostingView<UpdatePopupView>
    private(set) var glass: NSView?

    init(_ c: UpdateContent) {
        host = NSHostingView(rootView: UpdatePopupView(c: c))
        super.init(contentRect: NSRect(x: 0, y: 0, width: 400, height: 300), styleMask: [.borderless, .nonactivatingPanel],
                   backing: .buffered, defer: false)
        level = .floating
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        isOpaque = false
        backgroundColor = .clear
        glass = RoundGlassHost.install(host, radius: UpdatePopupView.radius, in: self)
        GlassKit.retint(glass)
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
    override func becomeKey() { super.becomeKey(); GlassKit.retintSoon(glass) }  // wie Verlauf/⌃V
}

private struct UpdatePopupView: View {
    static let radius: CGFloat = 26
    let c: UpdateContent
    @State private var appeared = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 12) {
                Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 44, height: 44)
                VStack(alignment: .leading, spacing: 2) {
                    Text(c.title).font(.system(size: 15, weight: .semibold))
                    if let d = c.detail {
                        Text(d).font(.system(size: 12)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                }
                Spacer(minLength: 0)
            }
            if !c.notes.isEmpty {
                VStack(alignment: .leading, spacing: 5) {
                    ForEach(Array(c.notes.prefix(6).enumerated()), id: \.offset) { _, n in
                        HStack(alignment: .firstTextBaseline, spacing: 6) {
                            Text("•").foregroundStyle(.secondary)
                            Text(n).fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
                .font(.system(size: 12))
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.primary.opacity(0.06)))
            }
            switch c.bar {
            case .none: EmptyView()
            case .busy: ProgressView().progressViewStyle(.linear)
            case .value(let v): ProgressView(value: v).progressViewStyle(.linear)
            }
            if c.primary != nil || c.secondary != nil {
                // Zwei Knöpfe: links/rechts bündig mit der Notizen-Karte; ein Knopf allein: rechts.
                HStack(spacing: 8) {
                    if let s = c.secondary {
                        Button(s.title, action: s.run).buttonStyle(BarButtonStyle(kind: .quiet)).keyboardShortcut(.cancelAction)
                    }
                    if let p = c.primary {
                        Spacer(minLength: 8)
                        Button(p.title, action: p.run).buttonStyle(BarButtonStyle(kind: .primary)).keyboardShortcut(.defaultAction)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .trailing)
            }
            if let k = c.skip {
                Button(k.title, action: k.run).buttonStyle(.plain).font(.system(size: 11)).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity)
            }
        }
        .focusEffectDisabled()
        .tint(NordicCobalt.accent)
        .padding(20)
        .frame(width: 340)
        .glassPanelBody(radius: Self.radius, appeared: appeared, anchor: .top)
        .onAppear { DispatchQueue.main.async { appeared = true } }
    }
}

#if SPARKLE
/// Sparkle-Oberfläche als Glas-Pop-up statt Standardfenstern. Prüfen, Laden, Signatur und Installer-XPC bleiben Sparkles
/// Kern (`SPUUpdater`); hier nur Anzeige. Jede Rückfrage (`reply`, `acknowledgement`) muss beantwortet werden, sonst
/// bleibt die Update-Sitzung offen und „Nach Updates suchen“ gesperrt – darum hat jeder wartende Zustand einen Knopf.
@MainActor
final class UpdateDriver: NSObject, SPUUserDriver {
    private var installChosen = false  // „Aktualisieren“ geklickt: „Bereit zur Installation“ ohne zweite Rückfrage
    private var cancelDownload: (() -> Void)?
    private var expected: UInt64 = 0, received: UInt64 = 0, shownPercent = -2

    /// Knopf, der höchstens einmal auslöst (Doppelklick) und das Pop-up vorher schließt.
    private func choice(_ title: String, close: Bool = true, _ run: @escaping () -> Void) -> UpdateContent.Choice {
        var done = false
        return .init(title: title) {
            guard !done else { return }
            done = true
            if close { UpdatePopup.close() }
            run()
        }
    }

    func show(_ request: SPUUpdatePermissionRequest, reply: @escaping (SUUpdatePermissionResponse) -> Void) {
        // Info.plist setzt SUEnableAutomaticChecks, Sparkle fragt deshalb nie. Falls doch: so wie dort vorgesehen.
        reply(SUUpdatePermissionResponse(automaticUpdateChecks: true, sendSystemProfile: false))
    }

    func showUserInitiatedUpdateCheck(cancellation: @escaping () -> Void) {
        UpdatePopup.show(.init(title: "Suche nach Updates …", bar: .busy, secondary: choice("Abbrechen", cancellation)), focus: true)
    }

    func showUpdateFound(with item: SUAppcastItem, state: SPUUserUpdateState, reply: @escaping (SPUUserUpdateChoice) -> Void) {
        installChosen = false
        let install: UpdateContent.Choice
        if item.isInformationOnlyUpdate {  // nur Hinweis, nichts zu laden (Sparkle: dann nie .install antworten)
            install = choice("Mehr erfahren") {
                if let u = item.infoURL { NSWorkspace.shared.open(u) }
                reply(.dismiss)
            }
        } else {
            install = choice("Aktualisieren", close: false) { [weak self] in
                self?.installChosen = true
                UpdatePopup.show(.init(title: "Update wird vorbereitet …", bar: .busy))
                reply(.install)
            }
        }
        let notes = UpdateCheck.releaseNotes(item.itemDescription, html: item.itemDescriptionFormat != "plain-text")
        UpdatePopup.show(.found(item.displayVersionString, notes: notes, install: install,
                                later: choice("Nicht jetzt") { reply(.dismiss) },
                                skip: item.isCriticalUpdate ? nil : choice("Diese Version überspringen") { reply(.skip) }),
                         focus: state.userInitiated)
    }

    // Das Appcast bettet die Hinweise ein (`description`); verlinkte Hinweise (`releaseNotesLink`) nutzt DropShelf nicht.
    func showUpdateReleaseNotes(with downloadData: SPUDownloadData) {}
    func showUpdateReleaseNotesFailedToDownloadWithError(_ error: Error) {}

    func showUpdateNotFoundWithError(_ error: Error, acknowledgement: @escaping () -> Void) {
        let e = error as NSError
        let reason = (e.userInfo[SPUNoUpdateFoundReasonKey] as? NSNumber).flatMap { SPUNoUpdateFoundReason(rawValue: $0.int32Value) }
        let latest = reason == .onLatestVersion || reason == .onNewerThanLatestVersion
        UpdatePopup.show(.init(title: latest ? "Du bist auf dem neuesten Stand" : "Kein passendes Update",
                               detail: latest ? "DropShelf \(UpdateContent.installedVersion) ist die neueste Version."
                                              : e.localizedRecoverySuggestion ?? e.localizedDescription,
                               primary: choice("OK", acknowledgement)), focus: true)
    }

    func showUpdaterError(_ error: Error, acknowledgement: @escaping () -> Void) {
        cancelDownload = nil
        UpdatePopup.show(.init(title: "Update fehlgeschlagen", detail: error.localizedDescription, primary: choice("OK", acknowledgement)))
    }

    func showDownloadInitiated(cancellation: @escaping () -> Void) {
        expected = 0; received = 0; shownPercent = -2
        cancelDownload = cancellation
        showDownload()
    }

    func showDownloadDidReceiveExpectedContentLength(_ expectedContentLength: UInt64) {
        expected = expectedContentLength
        showDownload()
    }

    func showDownloadDidReceiveData(ofLength length: UInt64) {
        received += length
        showDownload()
    }

    private func showDownload() {
        guard let cancel = cancelDownload else { return }  // abgebrochen: späte Datenpakete nicht wieder anzeigen
        progress("Update wird geladen …", expected > 0 ? min(Double(received) / Double(expected), 1) : nil,
                 cancel: choice("Abbrechen") { [weak self] in self?.cancelDownload = nil; cancel() })
    }

    func showDownloadDidStartExtractingUpdate() {
        cancelDownload = nil
        shownPercent = -2
        progress("Update wird entpackt …", nil)
    }

    func showExtractionReceivedProgress(_ progress: Double) { self.progress("Update wird entpackt …", progress) }

    /// Sparkle meldet jedes Datenpaket: nur bei neuem ganzen Prozent neu zeichnen.
    private func progress(_ title: String, _ fraction: Double?, cancel: UpdateContent.Choice? = nil) {
        let percent = fraction.map { Int($0 * 100) } ?? -1
        guard percent != shownPercent else { return }
        shownPercent = percent
        UpdatePopup.show(.init(title: title, bar: fraction.map { .value($0) } ?? .busy, secondary: cancel))
    }

    func showReady(toInstallAndRelaunch reply: @escaping (SPUUserUpdateChoice) -> Void) {
        if installChosen { reply(.install); return }  // schon „Aktualisieren“ gewählt
        UpdatePopup.show(.init(title: "Update ist bereit", detail: "DropShelf startet dafür kurz neu.",
                               primary: choice("Jetzt neu starten", close: false) { reply(.install) },
                               secondary: choice("Später") { reply(.dismiss) }))  // Sparkle installiert dann beim Beenden
    }

    func showInstallingUpdate(withApplicationTerminated applicationTerminated: Bool, retryTerminatingApplication: @escaping () -> Void) {
        // Läuft DropShelf noch (Beenden verzögert), darf der Nutzer das Beenden erneut anstoßen (mehrfach erlaubt).
        UpdatePopup.show(.init(title: "Update wird installiert …", detail: applicationTerminated ? nil : "DropShelf startet gleich neu.",
                               bar: .busy, primary: applicationTerminated ? nil : .init(title: "Jetzt neu starten") { retryTerminatingApplication() }))
    }

    func showUpdateInstalledAndRelaunched(_ relaunched: Bool, acknowledgement: @escaping () -> Void) {
        UpdatePopup.close()
        acknowledgement()
    }

    func showUpdateInFocus() { UpdatePopup.focus() }

    func dismissUpdateInstallation() {
        installChosen = false
        cancelDownload = nil
        UpdatePopup.close()
    }
}
#endif
