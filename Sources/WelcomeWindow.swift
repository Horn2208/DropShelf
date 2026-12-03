import SwiftUI
import AppKit

/// Einmalige Namensabfrage beim ersten Start (nur wenn noch kein Name gesetzt ist).
@MainActor
enum WelcomeWindow {
    /// Schließen über das rote „x“ zählt wie „Später“ (Name bleibt, wie getippt).
    private final class Closer: NSObject, NSWindowDelegate {
        func windowWillClose(_ n: Notification) { UserDefaults.standard.set(true, forKey: WelcomeWindow.askedKey); WelcomeWindow.window = nil }
    }
    private static let closer = Closer()
    fileprivate static let askedKey = "didAskForName"
    fileprivate static var window: NSWindow?

    /// `true`, wenn das Fenster erscheint.
    @discardableResult
    static func showIfNeeded() -> Bool {
        let d = UserDefaults.standard
        guard !d.bool(forKey: askedKey),
              (d.string(forKey: NameBadge.nameKey) ?? "").trimmingCharacters(in: .whitespaces).isEmpty else { return false }
        let host = NSHostingController(rootView: AnyView(WelcomeView(done: close).milkyCobalt()))
        host.sizingOptions = []
        let w = NSWindow(contentViewController: host)
        w.styleMask = [.titled, .closable]
        w.title = "Willkommen"
        w.setContentSize(NSSize(width: 400, height: 645))
        w.isReleasedWhenClosed = false
        w.delegate = closer
        w.level = .floating
        w.center()
        window = w
        NSApp.activate(ignoringOtherApps: true)  // Menüleisten-App: sonst bleibt das Fenster hinten
        w.makeKeyAndOrderFront(nil)
        return true
    }

    private static func close() {
        window?.close()  // Delegate setzt didAskForName
    }
}

private struct WelcomeView: View {
    let done: () -> Void
    @AppStorage(NameBadge.nameKey) private var name = ""
    @State private var draft = ""
    @FocusState private var focused: Bool

    var body: some View {
        VStack(spacing: 14) {
            Text("Willkommen bei DropShelf").font(.system(size: 22, weight: .bold)).padding(.top, 20)
            Text("Wie heißt du? Dein Name kommt auf deine Karte.").font(.system(size: 13)).foregroundStyle(.secondary)
            NameBadge()
            TextField("Dein Name", text: $draft).textFieldStyle(.plain).multilineTextAlignment(.center)
                .padding(.vertical, 7).padding(.horizontal, 14).frame(width: 240)
                .background(Color.primary.opacity(0.08), in: Capsule(style: .continuous))
                .focused($focused)
                .onSubmit(save)
                .onChange(of: draft) { _, v in name = v }  // Karte zeigt live den Namen
            HStack(spacing: 10) {
                Button("Später") { name = ""; done() }.buttonStyle(.plain).foregroundStyle(.secondary).padding(.horizontal, 12)
                Button("Los geht's", action: save).buttonStyle(.borderedProminent).tint(NordicCobalt.accent)
            }
            Spacer(minLength: 0)
        }
        .padding(.bottom, 20)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onAppear { focused = true }
    }

    private func save() {
        name = draft.trimmingCharacters(in: .whitespaces)
        done()
    }
}
