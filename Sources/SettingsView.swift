import ApplicationServices
import Carbon
import FinderSync
import IOKit.hid
import ServiceManagement
import SwiftUI
import UserNotifications

/// Eigenes Fenster statt `Settings`-Szene: die Szene öffnet sich in reinen Menüleisten-Apps (LSUIElement) unzuverlässig.
@MainActor
enum SettingsOpener {
    private static var window: NSWindow?

    static func open() {
        if window == nil {
            let w = NSWindow(contentViewController: NSHostingController(rootView: SettingsView()))
            w.styleMask = [.titled, .closable, .resizable, .fullSizeContentView]
            w.titleVisibility = .hidden  // Ampelknöpfe schweben über der Seitenleiste
            w.titlebarAppearsTransparent = true
            w.isMovableByWindowBackground = true
            w.standardWindowButton(.miniaturizeButton)?.isHidden = true
            w.standardWindowButton(.zoomButton)?.isHidden = true
            w.setContentSize(NSSize(width: 660, height: 760))
            w.contentMinSize = NSSize(width: 640, height: 640)
            w.isReleasedWhenClosed = false
            w.center()
            window = w
        }
        #if DEBUG  // `-DebugNoActivate YES`: Fenster zeigen, ohne anderen Apps den Fokus zu nehmen (Screenshots, auch beim Kaltstart)
        if UserDefaults.standard.bool(forKey: "DebugNoActivate") {
            if let x = UserDefaults.standard.string(forKey: "DebugMoveX").flatMap(Double.init) { window?.setFrameOrigin(NSPoint(x: x, y: window?.frame.minY ?? 0)) }   // sofort außerhalb des Bildschirms
            window?.orderFrontRegardless(); return
        }
        #endif
        NSApp.activate(ignoringOtherApps: true)  // LSUIElement-App: sonst bleibt das Fenster hinten
        window?.makeKeyAndOrderFront(nil)
    }
}

enum SettingsSection: String, CaseIterable, Identifiable {
    case general, appearance, shortcuts, clipboard, activation, interactions, actions, history, fun, perms, about
    var id: String { rawValue }
    var title: String {
        switch self {
        case .general: "Allgemein"
        case .appearance: "Aussehen"
        case .shortcuts: "Kürzel"
        case .clipboard: "Zwischenablage"
        case .activation: "Aktivierung"
        case .interactions: "Interaktionen"
        case .actions: "Aktionen"
        case .history: "Verlauf"
        case .fun: "Spaß"
        case .perms: "Berechtigungen"
        case .about: "Über"
        }
    }
    var symbol: String {
        switch self {
        case .general: "gearshape"
        case .appearance: "paintbrush"
        case .shortcuts: "command"
        case .clipboard: "doc.on.clipboard"
        case .activation: "hand.draw"
        case .interactions: "rectangle.on.rectangle"
        case .actions: "square.grid.2x2"
        case .history: "clock.arrow.circlepath"
        case .fun: "party.popper"
        case .perms: "lock.shield"
        case .about: "info.circle"
        }
    }
    /// Zusätzliche Suchbegriffe (Zeilentitel der Seite).
    var keywords: String {
        switch self {
        case .general: "Anmelden Start Ablage öffnen"
        case .appearance: "Erscheinungsbild Hell Dunkel Dark Light Mode Glas Intensität Liquid Lichtbrechung Reichweite Canopy Animationen"
        case .shortcuts: "Tastenkürzel Hotkey Neue Ablage Zwischenablage AirDrop Verlauf"
        case .clipboard: "Verlauf kopiert Text Bilder Dateien Limit Ausgeschlossene Apps Löschen Passwort ⌃V Ablaufzeit Löschen nach Links säubern Tracking utm"
        case .activation: "Schütteln Empfindlichkeit Modifikatortaste"
        case .interactions: "Schließen leer AirDrop fragen Ansicht Raster Liste Umwandeln Ersetzen nachfragen Vorschläge Ablegen Aktionen vorschlagen"
        case .actions: "Knöpfe Quick Look ZIP Teilen Finder Pfade PDF zusammenfügen Hintergrund entfernen Freistellen In Ordner speichern Jedes Mal fragen Zielordner Downloads Text kopieren OCR QR-Code Optimieren Verkleinern Metadaten GPS"
        case .history: "Verlauf speichern Größe"
        case .fun: "Sound Bild Aufploppen"
        case .perms: "Bedienungshilfen Eingabeüberwachung Mitteilungen Ordner Dateizugriff Finder Erweiterung Rechtsklick Entpacken"
        case .about: "Version Projektseite"
        }
    }
    func matches(_ q: String) -> Bool { q.isEmpty || title.localizedStandardContains(q) || keywords.localizedStandardContains(q) }
}

let appVersion = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "?"

/// Wasserzeichen: Icon-Motiv (wie auf der Namenskarte) in Stahlblau, über der Kante zwischen Seitenleiste und Inhalt zentriert,
/// 84 % der Fensterbreite, unten zur Hälfte abgeschnitten. Folgt der Fenstergröße, fest beim Scrollen.
private struct SettingsWatermark: View {
    let edge: CGFloat
    @Environment(\.colorScheme) private var scheme
    var body: some View {
        GeometryReader { g in
            let w = g.size.width * 0.84
            Image(systemName: "tray.and.arrow.down").resizable().scaledToFit().fontWeight(.semibold)
                .foregroundStyle(Color(red: 0x4A / 255, green: 0x6F / 255, blue: 0xA5 / 255).opacity(scheme == .dark ? 0.35 : 0.18))
                .frame(width: w)
                .position(x: edge, y: g.size.height - w * 0.15)   // Schale (Boden) halb unter dem Fensterrand, Pfeil ganz sichtbar
        }
        .allowsHitTesting(false).accessibilityHidden(true)
    }
}

private struct QueryKey: EnvironmentKey { static let defaultValue = "" }
private extension EnvironmentValues {
    var settingsQuery: String { get { self[QueryKey.self] } set { self[QueryKey.self] = newValue } }
}

/// Blendet eine Zeile aus, wenn die Suche ihren Titel nicht trifft.
private struct SearchFilter: ViewModifier {
    @Environment(\.settingsQuery) private var q
    let title: String
    func body(content: Content) -> some View {
        if q.isEmpty || title.localizedStandardContains(q) { content }
    }
}

private extension View {
    func searchTitle(_ t: String) -> some View { modifier(SearchFilter(title: t)) }
}

struct SettingsView: View {
    @AppStorage("settingsTab") private var tab = SettingsSection.general.rawValue
    @State private var query = ""
    @State private var rows: [SettingsSection: CGRect] = [:]   // Zeilenrahmen in der Seitenleiste (für die Auswahl-Pille)
    @State private var lens = LensPhase.rest
    @State private var lensRun = 0   // nur der letzte Klick darf die Linse zurück in die graue Auswahl verwandeln
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private let top: [SettingsSection] = [.general, .appearance, .shortcuts, .clipboard]
    private let tray: [SettingsSection] = [.activation, .interactions, .actions, .history, .fun]
    private let bottom: [SettingsSection] = [.perms, .about]

    var body: some View {
        let current = SettingsSection(rawValue: tab) ?? .general
        HStack(spacing: 0) {
            sidebar(current)
                .frame(width: 196)
                .background(Color.primary.opacity(0.04).ignoresSafeArea())
            Rectangle().fill(Color.primary.opacity(0.08)).frame(width: 1).ignoresSafeArea()
            SettingsPage(section: current) {
                switch current {
                case .general: GeneralPage()
                case .appearance: AppearancePage()
                case .shortcuts: ShortcutsPage()
                case .clipboard: ClipboardPage()
                case .activation: ActivationPage()
                case .interactions: InteractionsPage()
                case .actions: ActionsPage()
                case .history: HistoryPage()
                case .fun: FunPage()
                case .perms: PermissionsPage()
                case .about: AboutPage()
                }
            }
            .id(current)
            .transition(.opacity.animation(.easeOut(duration: 0.18)))   // Seite blendet kurz über, unabhängig von der Feder der Pille
            .environment(\.settingsQuery, query)
        }
        .frame(minWidth: 640, idealWidth: 660, minHeight: 640, idealHeight: 760)
        .background {
            Color(nsColor: .windowBackgroundColor).ignoresSafeArea()
            SettingsWatermark(edge: 196.5)
        }
    }

    private func sidebar(_ current: SettingsSection) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass").font(.system(size: 14, weight: .medium)).foregroundStyle(NordicCobalt.settingsSecondary)
                TextField("Suchen", text: $query, prompt: Text("Suchen").foregroundColor(NordicCobalt.settingsSecondary))
                    .textFieldStyle(.plain).font(.system(size: 15))
                if !query.isEmpty {
                    Button { query = "" } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(NordicCobalt.settingsSecondary) }
                        .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 12).frame(height: 36)
            .background(Capsule(style: .continuous).fill(Color.primary.opacity(0.07)))
            .padding(.horizontal, 12).padding(.top, 46).padding(.bottom, 12)

            ScrollView {
                VStack(alignment: .leading, spacing: 2) {
                    group(top, current)
                    if tray.contains(where: { $0.matches(query) }) {
                        if top.contains(where: { $0.matches(query) }) { divider }
                        header("Ablage")
                    }
                    group(tray, current)
                }
                .padding(.horizontal, 10)
            }
            .scrollIndicators(.hidden)

            VStack(alignment: .leading, spacing: 2) {
                if bottom.contains(where: { $0.matches(query) }) { divider }
                group(bottom, current)
            }
            .padding(.horizontal, 10).padding(.top, 4).padding(.bottom, 12)
        }
        .coordinateSpace(name: "sidebar")
        .onPreferenceChange(RowFrames.self) { f in MainActor.assumeIsolated { rows = f } }
        .background { selection(current, glass: false) }   // graue Auswahl hinter der Schrift
        .overlay { selection(current, glass: true) }       // Glas-Linse darüber: bricht die Zeile darunter
    }

    /// Auswahl-Pille, als eine einzige View über alle Zeilen hinweg: Rahmen und Streckung federn, ein neuer Klick lenkt sie
    /// vom aktuellen Punkt aus um. „Bewegung reduzieren“: kein Weg, nur Überblenden (neue Identität je Rubrik).
    @ViewBuilder private func selection(_ current: SettingsSection, glass: Bool) -> some View {
        if let r = rows[current] {
            Group { if glass { SelectionLens(shape: RoundedRectangle(cornerRadius: 14, style: .continuous)) } else { polished } }
                .opacity(glass == lens.glass ? 1 : 0)
                .scaleEffect(x: lens.scale.width, y: lens.scale.height)
                .frame(width: r.width, height: r.height)
                .offset(x: r.minX, y: r.minY)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .id(reduceMotion ? current.rawValue : "pill")
                .transition(.opacity)
                .allowsHitTesting(false)
        }
    }

    /// Auswahl in Ruhe: flache graue Fläche.
    private var polished: some View {
        RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Color.primary.opacity(0.12))
    }

    /// Rubrik wechseln: die Auswahl löst sich in Glas (leicht größer), streckt sich unterwegs, federt am Ziel zurück in Grau (≈ 0,40 s).
    private func select(_ s: SettingsSection) {
        guard s.rawValue != tab else { return }
        if reduceMotion { withAnimation(.easeOut(duration: 0.15)) { tab = s.rawValue }; return }
        lensRun += 1
        let run = lensRun
        withAnimation(.easeOut(duration: 0.06)) { lens = .lift }
        withAnimation(.spring(duration: 0.36, bounce: 0.1)) { tab = s.rawValue }
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(0.05))
            guard run == lensRun else { return }
            withAnimation(.easeInOut(duration: 0.13)) { lens = .travel }
            try? await Task.sleep(for: .seconds(0.13))
            guard run == lensRun else { return }
            withAnimation(.spring(duration: 0.22, bounce: 0.12)) { lens = .rest }
        }
    }

    private var divider: some View {
        Rectangle().fill(Color.primary.opacity(0.1)).frame(height: 1).padding(.horizontal, 6).padding(.vertical, 8)
    }

    private func header(_ t: String) -> some View {
        Text(t).font(.system(size: 12, weight: .semibold)).foregroundStyle(NordicCobalt.settingsSecondary).padding(.horizontal, 8).padding(.top, 4).padding(.bottom, 4)
    }

    @ViewBuilder private func group(_ items: [SettingsSection], _ current: SettingsSection) -> some View {
        ForEach(items.filter { $0.matches(query) }) { s in
            SidebarRow(section: s, selected: s == current, reduceMotion: reduceMotion) { select(s) }
        }
    }
}

// MARK: Bausteine

/// Phasen der Auswahl beim Rubrikwechsel, wie die Linse der Tab-Leiste in iOS 26.
private enum LensPhase {
    case rest, lift, travel
    var glass: Bool { self != .rest }
    /// Losgelöst leicht größer (bleibt innerhalb der Seitenleiste); unterwegs senkrecht gestreckt und schmaler.
    var scale: CGSize {
        switch self {
        case .rest: CGSize(width: 1, height: 1)
        case .lift: CGSize(width: 1.03, height: 1.05)
        case .travel: CGSize(width: 0.94, height: 1.12)
        }
    }
    /// Waagerechte Streckung für Pillen-Leisten (Erscheinungsbild).
    var horizontalScale: CGSize {
        switch self {
        case .rest: CGSize(width: 1, height: 1)
        case .lift: CGSize(width: 1.05, height: 1.05)
        case .travel: CGSize(width: 1.12, height: 0.94)
        }
    }
}

/// Rahmen jeder sichtbaren Zeile im Koordinatenraum „sidebar“; von der Suche ausgeblendete fehlen.
private struct RowFrames: PreferenceKey {
    static let defaultValue: [SettingsSection: CGRect] = [:]
    static func reduce(value: inout [SettingsSection: CGRect], nextValue: () -> [SettingsSection: CGRect]) { value.merge(nextValue()) { $1 } }
}

/// Auswahl unterwegs: klare Glas-Linse mit Lichtkante oben (wie `GlassCapsule`) und feinem Schatten. Mit Liquid Glass bricht und
/// vergrößert sie den Inhalt darunter; sonst Material + heller Verlauf als Ersatz.
private struct SelectionLens<S: InsettableShape>: View {
    let shape: S
    @Environment(\.colorScheme) private var scheme
    var body: some View {
        let dark = scheme == .dark
        Group {
            if GlassKit.liquid, #available(macOS 26, *) { Color.clear.glassEffect(.clear, in: shape) }
            else {
                shape.fill(.ultraThinMaterial).opacity(0.65)
                    .overlay(shape.fill(LinearGradient(colors: [.white.opacity(dark ? 0.14 : 0.34), .white.opacity(0.04)], startPoint: .top, endPoint: .bottom)))
            }
        }
        .overlay(shape.strokeBorder(LinearGradient(colors: [.white.opacity(dark ? 0.45 : 0.9), .white.opacity(0.08)], startPoint: .top, endPoint: .bottom), lineWidth: 1))
        .shadow(color: .black.opacity(dark ? 0.35 : 0.16), radius: 5, y: 2.5)
    }
}

private struct SidebarRow: View {
    let section: SettingsSection
    let selected: Bool
    let reduceMotion: Bool
    let action: () -> Void
    @State private var hover = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 9) {
                SidebarIcon(symbol: section.symbol, selected: selected)
                Text(section.title).font(.system(size: 15, weight: .medium)).lineLimit(1).minimumScaleFactor(0.75)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 6).padding(.vertical, 3)
            .background {   // Auswahl-Pille zeichnet `SettingsView.selection` über alle Zeilen; hier nur Hover und Rahmen
                RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Color.primary.opacity(hover && !selected ? 0.06 : 0))
                    .background(GeometryReader { g in Color.clear.preference(key: RowFrames.self, value: [section: g.frame(in: .named("sidebar"))]) })
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { h in if reduceMotion { hover = h } else { withAnimation(.easeOut(duration: 0.12)) { hover = h } } }
    }
}

struct SidebarIcon: View {
    let symbol: String
    var size: CGFloat = 40
    var selected = false
    var body: some View {
        Image(systemName: symbol).font(.system(size: size * 0.45, weight: .regular))
            .foregroundStyle(selected ? NordicCobalt.accentIcon : Color.primary.opacity(0.9))
            .frame(width: size, height: size)
            .background(Color.primary.opacity(0.08), in: RoundedRectangle(cornerRadius: size / 4, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: size / 4, style: .continuous).strokeBorder(Color.primary.opacity(0.1), lineWidth: 1))
    }
}

private struct SettingsPage<Content: View>: View {
    let section: SettingsSection
    @ViewBuilder let content: Content
    var body: some View {
        ScrollViewReader { proxy in ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                HStack(spacing: 12) {
                    Image(systemName: section.symbol).font(.system(size: 28, weight: .light))
                    Text(section.title).font(.system(size: 30, weight: .bold))
                }
                .padding(.top, 44)
                if section == .about { Hero() }
                content
            }
            .padding(.horizontal, 28).padding(.bottom, 28)
            .frame(maxWidth: .infinity, alignment: .leading)
            .id("end")
        }
        #if DEBUG
        .onAppear {   // `-DebugScrollEnd YES`: ans Seitenende scrollen (Screenshots)
            if UserDefaults.standard.bool(forKey: "DebugScrollEnd") { for t in [0.5, 1.5] { DispatchQueue.main.asyncAfter(deadline: .now() + t) { proxy.scrollTo("end", anchor: .bottom) } } }
        }
        #endif
        }
    }
}

private struct Hero: View {
    var body: some View {
        VStack(spacing: 6) {
            Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 96, height: 96)
                .clipShape(Circle())
                .overlay(Circle().strokeBorder(Color.white.opacity(0.25), lineWidth: 1))
                .shadow(color: .black.opacity(0.35), radius: 10, y: 4)
                .padding(.bottom, 6)
            Text("DropShelf").font(.system(size: 22, weight: .bold)).foregroundStyle(.white)
            Text("Version \(appVersion)").font(.system(size: 14)).foregroundStyle(.white.opacity(0.75))
        }
        .frame(maxWidth: .infinity).padding(.vertical, 28)
        .background {
            ZStack {
                RoundedRectangle(cornerRadius: 22, style: .continuous).fill(NordicCobalt.deep)  // deckend: weiße Schrift ≥ 4,5:1 in Hell und Dunkel
                RadialGradient(colors: [NordicCobalt.accent.opacity(0.55), .clear],
                               center: .center, startRadius: 0, endRadius: 230)
            }
            .mask(RoundedRectangle(cornerRadius: 22, style: .continuous))
        }
    }
}

/// Gruppe: grauer Titel oberhalb, Karte, optionale Fußnote darunter.
private struct SettingsGroup<Content: View>: View {
    var title: String? = nil
    var footer: String?
    var footerColor: Color = NordicCobalt.settingsSecondary
    @ViewBuilder let content: Content
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let title { Text(title).font(.system(size: 13, weight: .semibold)).foregroundStyle(NordicCobalt.settingsSecondary).padding(.horizontal, 6) }
            SettingsCard { content }
            if let footer {
                Text(footer).font(.system(size: 12)).foregroundStyle(footerColor).padding(.horizontal, 6)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

private struct SettingsCard<Content: View>: View {
    @ViewBuilder let content: Content
    var body: some View {
        VStack(spacing: 0) { content }
            .padding(.bottom, -1)  // letzte Trennlinie liegt außerhalb und wird abgeschnitten
            .frame(maxWidth: .infinity)
            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Color.primary.opacity(0.08), lineWidth: 1))
    }
}

private struct SettingsRow<Control: View>: View {
    var symbol: String?
    var dot: Color?
    let title: String
    var subtitle: String?
    @ViewBuilder let control: Control
    var body: some View {
        HStack(spacing: 12) {
            if let symbol {
                Image.symbol(symbol).font(.system(size: 16)).foregroundStyle(NordicCobalt.settingsSecondary).frame(width: 24)
            }
            if let dot { Circle().fill(dot).frame(width: 10, height: 10).frame(width: 24) }
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.system(size: 15)).lineLimit(1)
                if let subtitle {
                    Text(subtitle).font(.system(size: 12)).foregroundStyle(NordicCobalt.settingsSecondary).fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 8)
            control
        }
        .padding(.horizontal, 16).padding(.vertical, 10).frame(minHeight: 52)
        .overlay(alignment: .bottom) { Rectangle().fill(Color.primary.opacity(0.08)).frame(height: 1).padding(.leading, 16) }
        .searchTitle(title)
    }
}

private struct SettingsToggleRow: View {
    var symbol: String?
    let title: String
    var subtitle: String?
    @Binding var isOn: Bool
    var body: some View {
        SettingsRow(symbol: symbol, title: title, subtitle: subtitle) {
            Toggle("", isOn: $isOn).labelsHidden().toggleStyle(.switch).controlSize(.large)
        }
    }
}

private func sliderControl(_ value: Binding<Double>, _ low: String, _ high: String) -> some View {
    HStack(spacing: 6) {
        Text(low).font(.system(size: 12)).foregroundStyle(NordicCobalt.settingsSecondary).fixedSize()
        Slider(value: value, in: 0...1).frame(width: 100)
        Text(high).font(.system(size: 12)).foregroundStyle(NordicCobalt.settingsSecondary).fixedSize()
    }
}

/// „Wert ⌄“-Menü ohne Rahmen.
private func menuPicker<T: Hashable, C: View>(_ sel: Binding<T>, @ViewBuilder _ items: () -> C) -> some View {
    Picker("", selection: sel, content: items).labelsHidden().pickerStyle(.menu).menuStyle(.borderlessButton).fixedSize()
}

// MARK: Seiten

private struct GeneralPage: View {
    @AppStorage("openShelfOnLaunch") private var openOnLaunch = true
    @State private var login = SMAppService.mainApp.status
    @State private var error: String?
    @AppStorage(NameBadge.nameKey) private var name = ""
    @FocusState private var nameFocused: Bool
    @ObservedObject private var updates = UpdateManager.shared

    var body: some View {
        VStack(spacing: 20) { profileGroup; startGroup; updateGroup }
    }

    private var profileGroup: some View {
        SettingsGroup {
            NameBadge().frame(maxWidth: .infinity)
            VStack(spacing: 8) {
                Label("Klick die Karte, um sie zu drehen", systemImage: "arrow.triangle.2.circlepath")
                    .font(.system(size: 12)).foregroundStyle(NordicCobalt.settingsSecondary)
                Text("SCHREIB DEINEN NAMEN DRAUF").font(.system(size: 11, weight: .semibold)).tracking(1.5)
                TextField("Dein Name", text: $name, prompt: Text("Dein Name").foregroundColor(NordicCobalt.settingsSecondary))
                    .textFieldStyle(.plain).multilineTextAlignment(.center)
                    .focused($nameFocused)
                    .padding(.vertical, 7).padding(.horizontal, 14).frame(width: 240)
                    .background(Color.primary.opacity(0.08), in: Capsule(style: .continuous))
                    .overlay {   // sichtbarer Rand (≥ 3:1), beim Tippen Fokusring in Akzentfarbe
                        Capsule(style: .continuous)
                            .strokeBorder(nameFocused ? NordicCobalt.accent : Color.primary.opacity(0.45), lineWidth: nameFocused ? 2 : 1)
                    }
            }
            .padding(.bottom, 16)
        }
    }

    private var updateGroup: some View {
        SettingsGroup(title: "Updates", footer: updates.message) {
            if updates.automaticChecksAvailable {
                SettingsToggleRow(symbol: "arrow.triangle.2.circlepath", title: "Automatisch nach Updates suchen",
                                  subtitle: "Sparkle prüft regelmäßig im Hintergrund und installiert nach Rückfrage.",
                                  isOn: Binding(get: { updates.automaticChecks }, set: { updates.automaticChecks = $0 }))
            }
            SettingsRow(symbol: "arrow.down.circle", title: "Nach Updates suchen") {
                Button("Jetzt prüfen") { updates.checkForUpdates() }.disabled(!updates.canCheck)
            }
        }
    }

    private var startGroup: some View {
        SettingsGroup(title: "Start", footer: error, footerColor: NordicCobalt.errorText) {
            SettingsToggleRow(symbol: "power", title: "Beim Anmelden starten",
                              subtitle: "Status: \(loginText(login))",
                              isOn: Binding(get: { login == .enabled }, set: setLogin))
            SettingsToggleRow(symbol: "tray.and.arrow.down", title: "Beim Start Ablage öffnen",
                              subtitle: "Öffnet eine leere Ablage, wenn keine andere offen ist.", isOn: $openOnLaunch)
        }
    }

    private func setLogin(_ on: Bool) {
        do {
            if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
            error = nil
        } catch { self.error = error.localizedDescription }
        login = SMAppService.mainApp.status
    }
}

private func loginText(_ s: SMAppService.Status) -> String {
    switch s {
    case .enabled: "aktiv"
    case .requiresApproval: "wartet auf Freigabe in den Systemeinstellungen"
    case .notRegistered: "nicht registriert"
    case .notFound: "nicht gefunden"
    @unknown default: "unbekannt"
    }
}

/// Graue Pille (wie die Format-Pillen in 3.3.5): aus = zartes Grau mit feiner Kontur, an = flaches Kobalt, weiße Schrift ≥ 4,5:1.
private struct PillFill: View {
    var on = false
    var hover = false
    var pressed = false
    var body: some View {
        let pill = Capsule(style: .continuous)
        pill.fill(on ? NordicCobalt.accentPill : Color.primary.opacity(pressed ? 0.14 : hover ? 0.10 : 0.05))
            .overlay(pill.strokeBorder(Color.primary.opacity(on ? 0 : 0.18), lineWidth: 1))
            .overlay(pill.fill(Color.black.opacity(on && pressed ? 0.15 : 0)))
    }
}

/// Pille als echter Schalter (Tab, Leertaste, VoiceOver „an/aus“).
private struct PillToggleStyle: ToggleStyle {
    var trailing: CGFloat = 12
    var forcePressed = false
    func makeBody(configuration: Configuration) -> some View {
        Button { configuration.isOn.toggle() } label: { configuration.label }
            .buttonStyle(PillButtonStyle(isOn: configuration.isOn, trailing: trailing, forcePressed: forcePressed))
            .accessibilityValue(configuration.isOn ? "an" : "aus")
            .accessibilityAddTraits(configuration.isOn ? .isSelected : [])
    }
}

private struct PillButtonStyle: ButtonStyle {
    let isOn: Bool
    let trailing: CGFloat
    let forcePressed: Bool
    @State private var hover = false
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .foregroundStyle(isOn ? Color.white : NordicCobalt.settingsSecondary)
            .padding(.leading, 12).padding(.trailing, trailing).padding(.vertical, 5)
            .background(PillFill(on: isOn, hover: hover, pressed: configuration.isPressed || forcePressed))
            .contentShape(Capsule(style: .continuous))
            .onHover { hover = $0 }
    }
}

private struct PillFrames: PreferenceKey {
    static let defaultValue: [String: CGRect] = [:]
    static func reduce(value: inout [String: CGRect], nextValue: () -> [String: CGRect]) { value.merge(nextValue()) { $1 } }
}

/// Waagerechte Pillen-Auswahl: nicht gewählte Pillen grau, die gewählte flaches Kobalt, das beim Wechsel zur Glas-Linse wird
/// und hinübergleitet (wie die Auswahl der Seitenleiste). „Bewegung reduzieren“: nur Überblenden.
private struct PillPicker: View {
    let options: [(id: String, title: String)]
    @Binding var selection: String
    @State private var frames: [String: CGRect] = [:]
    @State private var lens = LensPhase.rest
    @State private var lensRun = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        HStack(spacing: 6) {
            ForEach(options, id: \.id) { opt in
                let active = opt.id == selection && !lens.glass
                Button { pick(opt.id) } label: {
                    Text(opt.title)
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(active ? Color.white : NordicCobalt.settingsSecondary)
                        .padding(.horizontal, 12).padding(.vertical, 5)
                        .background {
                            PillFill().opacity(active ? 0 : 1)
                                .background(GeometryReader { g in Color.clear.preference(key: PillFrames.self, value: [opt.id: g.frame(in: .named("pillPicker"))]) })
                        }
                        .contentShape(Capsule(style: .continuous))
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(opt.id == selection ? .isSelected : [])
            }
        }
        .coordinateSpace(name: "pillPicker")
        .onPreferenceChange(PillFrames.self) { f in MainActor.assumeIsolated { frames = f } }
        .background { moving(overlay: false) }
        .overlay { moving(overlay: true) }
    }

    @ViewBuilder private func moving(overlay: Bool) -> some View {
        if let r = frames[selection] {
            Group {
                if overlay { SelectionLens(shape: Capsule(style: .continuous)).opacity(lens.glass ? 1 : 0) }
                else { PillFill(on: true).opacity(lens.glass ? 0 : 1) }
            }
            .scaleEffect(x: lens.horizontalScale.width, y: lens.horizontalScale.height)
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

private struct AppearancePage: View {
    @AppStorage(AppAppearance.key) private var appearance = AppAppearance.system.rawValue
    @AppStorage("glassIntensity") private var glass = 0.25
    @AppStorage("liquidRefraction") private var refraction = true
    @AppStorage("refractionStrength") private var strength = 0.6
    @AppStorage("refractionReach") private var reach = 0.5
    @AppStorage("animationsEnabled") private var anim = true

    var body: some View {
        SettingsGroup(title: "Erscheinungsbild") {
            SettingsRow(symbol: "circle.lefthalf.filled", title: "Darstellung") {
                PillPicker(options: AppAppearance.allCases.map { ($0.rawValue, $0.title) }, selection: $appearance)
            }
        }
        .onChange(of: appearance) { _, v in AppAppearance.apply(v) }
        SettingsGroup(title: "Glas") {
            SettingsRow(symbol: "circle.lefthalf.filled", title: "Glas-Intensität") { sliderControl($glass, "klar", "dunkel") }
            if GlassKit.liquid {
                SettingsToggleRow(symbol: "sparkles", title: "Liquid Glass mit Lichtbrechung",
                                  subtitle: "Der Inhalt hinter der Ablage wird am Rand wie durch dickes Glas verbogen.", isOn: $refraction)
                SettingsRow(symbol: "camera.filters", title: "Lichtbrechung am Rand") { sliderControl($strength, "leicht", "stark") }
                    .disabled(!refraction)
                SettingsRow(symbol: "arrow.left.and.right", title: "Reichweite der Lichtbrechung") { sliderControl($reach, "schmal", "breit") }
                    .disabled(!refraction)
                SettingsToggleRow(symbol: "drop", title: "Klares Glas mit starker Lichtbrechung",
                                  subtitle: "Glas wird klar, die Lichtbrechung stark und breit.",
                                  isOn: Binding(
                                      get: { glass <= 0.11 && refraction && strength >= 0.99 && abs(reach - 0.7) < 0.01 },
                                      set: { on in
                                          if on { glass = 0.1; refraction = true; strength = 1; reach = 0.7 }
                                          else { refraction = false }
                                      }))
            }
        }
        SettingsGroup(title: "Bewegung",
                      footer: "„Bewegung reduzieren“ in den Systemeinstellungen wird zusätzlich beachtet (nur Einblenden).") {
            SettingsToggleRow(symbol: "wand.and.stars", title: "Animationen", isOn: $anim)
        }
    }
}

private struct ShortcutsPage: View {
    @AppStorage("hotkeyShelfEnabled") private var shelfOn = true
    @AppStorage("hotkeyClipboardEnabled") private var clipOn = true
    @AppStorage("hotkeyAirDropEnabled") private var airOn = true
    @AppStorage("hotkeyHistoryEnabled") private var histOn = true
    @AppStorage("hotkeyClipHistoryEnabled") private var clipHistOn = true
    @AppStorage("hotkeyFinderEnabled") private var finderOn = true

    var body: some View {
        SettingsGroup(title: "Globale Kürzel",
                      footer: "AirDrop sendet die aktive Ablage. Zum Ändern das Feld anklicken und das neue Kürzel drücken (mindestens ⌃, ⌥ oder ⌘). Esc bricht ab. „Neue Ablage“ öffnet sie dort, wo der Mauszeiger steht.") {
            shortcut("Neue Ablage", "plus.rectangle.on.rectangle", 2, $shelfOn)
            shortcut("Zwischenablage", "doc.on.clipboard", 4, $clipOn)
            shortcut("Aktive Ablage per AirDrop", "airdrop", 1, $airOn)
            shortcut("Verlauf öffnen", "clock.arrow.circlepath", 3, $histOn)
            shortcut("Zwischenablage-Verlauf", "doc.on.doc", 5, $clipHistOn)
            shortcut("Finder-Auswahl ins Shelf", "folder", 6, $finderOn)
        }
        .onChange(of: shelfOn) { _ in HotKey.shared.sync() }
        .onChange(of: clipOn) { _ in HotKey.shared.sync() }
        .onChange(of: airOn) { _ in HotKey.shared.sync() }
        .onChange(of: histOn) { _ in HotKey.shared.sync() }
        .onChange(of: clipHistOn) { _ in HotKey.shared.sync() }
        .onChange(of: finderOn) { _ in HotKey.shared.sync() }
    }

    private func shortcut(_ title: String, _ symbol: String, _ id: UInt32, _ on: Binding<Bool>) -> some View {
        SettingsRow(symbol: symbol, title: title) {
            HStack(spacing: 10) {
                ShortcutRecorder(id: id)
                Toggle("", isOn: on).labelsHidden().toggleStyle(.switch).controlSize(.large)
            }
        }
    }
}

private struct ActivationPage: View {
    @AppStorage("shakeEnabled") private var shakeOn = true
    @AppStorage("shakeSensitivity") private var shakeSens = 0.5
    @AppStorage("shakeModifier") private var modifier = "none"

    var body: some View {
        SettingsGroup(title: "Schütteln",
                      footer: "Beim Ziehen einer Datei die Maus hin und her bewegen. Braucht „Bedienungshilfen“.") {
            SettingsToggleRow(symbol: "hand.draw", title: "Schütteln beim Ziehen", isOn: $shakeOn)
            SettingsRow(symbol: "dial.medium", title: "Empfindlichkeit") { sliderControl($shakeSens, "niedrig", "hoch") }
                .disabled(!shakeOn)
        }
        SettingsGroup(title: "Modifikatortaste", footer: "Beim Ziehen mit gehaltener Taste öffnet sich sofort eine Ablage.") {
            SettingsRow(symbol: "option", title: "Mit Modifikatortaste aktivieren") {
                menuPicker($modifier) {
                    Text("Aus").tag("none"); Text("⇧ Umschalt").tag("shift"); Text("⌥ Wahl").tag("option")
                    Text("⌃ Control").tag("control"); Text("⌘ Befehl").tag("command")
                }
            }
        }
        .onChange(of: modifier) { _ in ShakeDetector.shared.sync() }
        .onChange(of: shakeOn) { on in
            ShakeDetector.shared.sync()
            if on, !AXIsProcessTrusted() { ShakeDetector.requestAccessibility() }  // nur auf Wunsch, nie beim Start
        }
    }
}

private struct FileFormatsGroup: View {
    @State private var entries = FileFormats.load()
    @State private var expanded: Set<FileFormats.Category> = []
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    #if DEBUG
    private let debugPressed = UserDefaults.standard.string(forKey: "DebugPillPressed")   // `-DebugPillPressed xcf`: Pille gedrückt zeigen
    #else
    private let debugPressed: String? = nil
    #endif

    var body: some View {
        SettingsGroup(title: "Dateiformate", footer: "Pille anklicken (oder per Tab und Leertaste), um ein Format ein- oder auszuschalten.") {
            ForEach(FileFormats.Category.allCases, id: \.self) { cat in
                VStack(alignment: .leading, spacing: 8) {
                    FormatSubheading(cat.title)
                    FlowLayout(spacing: 8) {
                        ForEach(visiblePills(cat), id: \.id) { p in
                            FormatPill(title: p.title, detail: p.detail, isOn: p.on, removable: p.custom,
                                       toggle: { toggle(p, cat) },
                                       remove: { entries.removeAll { $0.ext == p.id && $0.category == cat }; FileFormats.save(entries) },
                                       forcePressed: p.id == debugPressed)
                        }
                    }
                    moreButton(cat)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 16).padding(.vertical, 12)
                .overlay(alignment: .bottom) { Rectangle().fill(Color.primary.opacity(0.08)).frame(height: 1).padding(.leading, 16) }
            }
            FormatSubheading("Zusatzpakete").padding(.horizontal, 16).padding(.top, 12).padding(.bottom, 4)
                .frame(maxWidth: .infinity, alignment: .leading)
            ForEach(ConverterRegistry.packManifest.packs) { CodecPackRow(pack: $0) }
        }
    }

    private struct Pill { let id: String; let title: String; let detail: String?; let exts: [String]; let on: Bool; let custom: Bool; let common: Bool }

    private func isOn(_ e: String, _ cat: FileFormats.Category) -> Bool {
        entries.contains { $0.ext == e && $0.category == cat && $0.enabled }
    }

    /// Familien (an, wenn alle Endungen aktiv) gefolgt von eigenen Endungen dieser Kategorie.
    private func pills(_ cat: FileFormats.Category) -> [Pill] {
        let fams = FileFormats.families[cat] ?? []
        let known = Set(fams.flatMap(\.exts))
        let base = fams.map { fam in
            Pill(id: fam.exts[0], title: fam.name ?? ".\(fam.exts[0])", detail: fam.name == nil ? nil : fam.exts.joined(separator: " "),
                 exts: fam.exts, on: fam.exts.allSatisfy { isOn($0, cat) }, custom: false, common: fam.common)
        }
        let own = entries.filter { $0.category == cat && !known.contains($0.ext) }
            .map { Pill(id: $0.ext, title: ".\($0.ext)", detail: nil, exts: [$0.ext], on: $0.enabled, custom: true, common: true) }
        return base + own
    }

    /// Häufige, eigene und aktivierte Pillen; ausgeklappt zusätzlich alle seltenen.
    private func visiblePills(_ cat: FileFormats.Category) -> [Pill] {
        pills(cat).filter { $0.common || $0.on || expanded.contains(cat) }
    }

    @ViewBuilder private func moreButton(_ cat: FileFormats.Category) -> some View {
        let open = expanded.contains(cat)
        let n = pills(cat).filter { !$0.common }.count
        if n > 0 {
            Button {
                let flip = { if open { expanded.remove(cat) } else { expanded.insert(cat) } }
                if reduceMotion { flip() } else { withAnimation(.easeOut(duration: 0.18), flip) }
            } label: {
                HStack(spacing: 4) {
                    Text(open ? "Weniger anzeigen" : "Weitere Formate (\(n))")
                    Image(systemName: "chevron.down").font(.system(size: 9, weight: .bold))
                        .rotationEffect(.degrees(open ? 180 : 0))
                }
                .font(.system(size: 12)).foregroundStyle(NordicCobalt.settingsSecondary)
            }
            .buttonStyle(.plain)
            .accessibilityValue(open ? "ausgeklappt" : "eingeklappt")
        }
    }

    /// Familie: alle an -> alle aus, sonst alle an. Eigene Endungen bleiben mit „aus“ erhalten.
    private func toggle(_ p: Pill, _ cat: FileFormats.Category) {
        if p.custom, let i = entries.firstIndex(where: { $0.ext == p.id && $0.category == cat }) {
            entries[i].enabled.toggle()
        } else if p.on {
            entries.removeAll { $0.category == cat && p.exts.contains($0.ext) }
        } else {
            for e in p.exts {
                if let i = entries.firstIndex(where: { $0.ext == e && $0.category == cat }) { entries[i].enabled = true }
                else { entries.append(.init(ext: e, category: cat)) }
            }
        }
        FileFormats.save(entries)
    }
}

private struct FormatSubheading: View {
    let title: String
    init(_ title: String) { self.title = title }
    var body: some View { Text(title).font(.system(size: 12, weight: .semibold)).foregroundStyle(NordicCobalt.settingsSecondary).textCase(.uppercase) }
}

/// Format-Pille als echter Schalter (Tab, Leertaste, VoiceOver „an/aus“): aus = zartes Grau, an = Kobalt mit Häkchen.
/// Eigene Endungen: „×“ mit 22-pt-Trefferfläche und „Entfernen“ im Kontextmenü.
private struct FormatPill: View {
    let title: String
    let detail: String?
    let isOn: Bool
    let removable: Bool
    let toggle: () -> Void
    let remove: () -> Void
    var forcePressed = false

    var body: some View {
        Toggle(isOn: Binding(get: { isOn }, set: { _ in toggle() })) {
            HStack(spacing: 5) {
                if isOn { Image(systemName: "checkmark").font(.system(size: 10, weight: .heavy)) }
                Text(title).font(.system(size: 13, weight: .medium))
                if let detail { Text(detail).font(.system(size: 10)).opacity(isOn ? 1 : 0.9) }
            }
        }
        .toggleStyle(PillToggleStyle(trailing: removable ? 30 : 12, forcePressed: forcePressed))
        .overlay(alignment: .trailing) {
            if removable {
                Button(action: remove) {
                    Image(systemName: "xmark").font(.system(size: 9, weight: .bold)).frame(width: 22, height: 22).contentShape(Circle())
                }
                .buttonStyle(.plain).foregroundStyle(isOn ? Color.white : NordicCobalt.settingsSecondary).padding(.trailing, 4)
                .help("Entfernen").accessibilityLabel("\(title) entfernen")
            }
        }
        .contextMenu { if removable { Button("Entfernen", action: remove) } }
    }
}

/// Bricht Unteransichten wie Fließtext in neue Zeilen um.
private struct FlowLayout: Layout {
    var spacing: CGFloat = 8

    private func rows(_ subviews: Subviews, width: CGFloat) -> (positions: [CGPoint], size: CGSize) {
        var pos: [CGPoint] = [], x: CGFloat = 0, y: CGFloat = 0, rowH: CGFloat = 0, maxX: CGFloat = 0
        for v in subviews {
            let s = v.sizeThatFits(.unspecified)
            if x > 0, x + s.width > width { x = 0; y += rowH + spacing; rowH = 0 }
            pos.append(CGPoint(x: x, y: y))
            x += s.width + spacing; rowH = max(rowH, s.height); maxX = max(maxX, x - spacing)
        }
        return (pos, CGSize(width: maxX, height: y + rowH))
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        rows(subviews, width: proposal.width ?? .infinity).size
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let r = rows(subviews, width: bounds.width)
        for (v, p) in zip(subviews, r.positions) { v.place(at: CGPoint(x: bounds.minX + p.x, y: bounds.minY + p.y), proposal: .unspecified) }
    }
}

/// Status und Laden/Entfernen eines nachladbaren Codec-Pakets.
private struct CodecPackRow: View {
    let pack: Pack
    @State private var version: String?
    @State private var progress: Double?
    @State private var error: String?

    var body: some View {
        SettingsRow(symbol: "shippingbox", title: pack.formats.map { $0.uppercased() }.joined(separator: ", "),
                    subtitle: error ?? (version.map { "Geladen, Version \($0)" } ?? "Nicht geladen")) {
            if let progress {
                ProgressView(value: progress).frame(width: 90)
            } else if version != nil {
                Button("Entfernen") { PackRegistry.remove(pack.id); version = nil; ConvertMenu.resetCache() }
            } else {
                Button("Laden") { load() }
            }
        }
        .onAppear { version = PackRegistry.installedVersion(pack.id) }
    }

    private func load() {
        progress = 0; error = nil
        Task {
            do {
                try await PackInstall.run(pack) { p in Task { @MainActor in progress = p } }
                version = PackRegistry.installedVersion(pack.id)
            } catch { self.error = error.localizedDescription }
            progress = nil
        }
    }
}

private struct InteractionsPage: View {
    @AppStorage("autoCloseWhenEmpty") private var autoClose = true
    @AppStorage("autoCloseEmptyEnabled") private var idleOn = true
    @AppStorage("autoCloseEmptySeconds") private var idleSecs = 5.0
    @AppStorage("askClearAfterAirDrop") private var askClear = true
    @AppStorage("viewMode") private var mode = "grid"
    @AppStorage(ConvertPrefs.replaceKey) private var convertReplaces = true
    @AppStorage(ConvertPrefs.askKey) private var convertAsk = true
    @AppStorage(Suggestion.key) private var suggest = true

    var body: some View {
        SettingsGroup(title: "Umwandeln") {
            SettingsToggleRow(symbol: "arrow.triangle.2.circlepath", title: "Beim Umwandeln die Datei in der Ablage ersetzen",
                              subtitle: "Nur der Eintrag in der Ablage wird ausgetauscht, die Originaldatei bleibt unverändert. Aus: Die neue Datei kommt zusätzlich neben das Original und in die Ablage.", isOn: $convertReplaces)
            SettingsToggleRow(symbol: "questionmark.bubble", title: "Vor dem Umwandeln nachfragen",
                              subtitle: "Fragt jedes Mal, ob ersetzt oder als neue Datei hinzugefügt werden soll.", isOn: $convertAsk)
        }
        SettingsGroup(title: "Verhalten") {
            SettingsToggleRow(symbol: "sparkles", title: "Vorschläge beim Ablegen",
                              subtitle: "Zeigt unter der Ablage bis zu drei passende Aktionen, zum Beispiel „Entpacken“. Nichts startet ohne Klick.", isOn: $suggest)
                .onChange(of: suggest) { _, on in if !on { ShelfManager.shared.clearSuggestions() } }
            SettingsToggleRow(symbol: "xmark.rectangle", title: "Ablage schließen, wenn sie leer ist",
                              subtitle: "Nach dem Herausziehen der letzten Datei schließt sich das Fenster. Angepinnte Ablagen bleiben offen.", isOn: $autoClose)
            SettingsToggleRow(symbol: "timer", title: "Leere Ablage automatisch schließen",
                              subtitle: "Eine Ablage, in die nichts gelegt wird, schließt sich nach der eingestellten Zeit. Angepinnte Ablagen bleiben offen.", isOn: $idleOn)
            SettingsRow(symbol: "hourglass", title: "Nach \(Int(idleSecs)) s") {
                Slider(value: $idleSecs, in: 3...30, step: 1).frame(width: 140)
            }
            .disabled(!idleOn)
            SettingsToggleRow(symbol: "airdrop", title: "Nach AirDrop fragen",
                              subtitle: "Ob die Ablage nach dem Senden geleert werden soll.", isOn: $askClear)
            SettingsRow(symbol: "square.grid.2x2", title: "Standard-Ansicht") {
                menuPicker($mode) { Text("Raster").tag("grid"); Text("Liste").tag("list") }
            }
        }
        FileFormatsGroup()
    }
}

private struct ClipboardPage: View {
    @AppStorage("clipboardEnabled") private var on = true
    @AppStorage("clipboardLimit") private var limit = 200
    @AppStorage("clipboardImages") private var images = true
    @AppStorage("clipboardTextLifetime") private var lifetime = 24.0 * 60 * 60
    @AppStorage("cleanLinks") private var cleanLinks = true
    @ObservedObject private var store = ClipboardStore.shared
    @State private var excluded = ClipboardStore.excluded

    var body: some View {
        SettingsGroup(title: "Zwischenablage-Verlauf",
                      footer: "⌃V öffnet den Verlauf an der Maus (Kürzel änderbar unter „Kürzel“). Achtung: In manchen Textfeldern bedeutet ⌃V „Seite runter“ (Emacs-Tastenbelegung). Mit Bedienungshilfen fügt ⏎ direkt in die vorige App ein, sonst wird nur kopiert. ⌥⏎ fügt als reinen Text ein (Links als Adresse, Dateien als Pfade).") {
            SettingsToggleRow(symbol: "doc.on.clipboard", title: "Verlauf aufzeichnen",
                              subtitle: "Merkt sich Text, Links, Bilder und Dateien. Nicht angepinnter Text und Links werden nach der gewählten Zeit gelöscht (siehe „Löschen nach“). Passwörter werden nur übersprungen, wenn die Quell-App sie als vertraulich markiert oder ausgeschlossen ist. Aus Notizen oder Browser-Erweiterungen können sie im Verlauf landen: Pausiere die Aufzeichnung vorher.", isOn: $on)
            SettingsRow(symbol: store.pausedUntil == nil ? "pause.circle" : "play.circle",
                        title: store.pausedUntil == nil ? "5 Minuten pausieren" : "Aufzeichnung pausiert",
                        subtitle: store.pausedUntil.map { "Läuft um \($0.formatted(date: .omitted, time: .shortened)) automatisch weiter." }
                            ?? "Was du währenddessen kopierst, wird nicht gespeichert.") {
                Button(store.pausedUntil == nil ? "Pausieren" : "Fortsetzen") {
                    if store.pausedUntil == nil { store.pause() } else { store.endPause() }
                }
            }
            .disabled(!on)
            SettingsRow(symbol: "number", title: "Limit") {
                menuPicker($limit) { ForEach([50, 100, 200, 500], id: \.self) { Text("\($0) Einträge").tag($0) } }
            }
            .disabled(!on)
            SettingsToggleRow(symbol: "photo", title: "Bilder speichern", isOn: $images).disabled(!on)
        }
        SettingsGroup(footer: lifetime == 0 ? "Achtung: Kopierte Passwörter und andere vertrauliche Texte bleiben dauerhaft auf der Festplatte, bis du sie löschst."
                                              : "Gilt für nicht angepinnten Text und Links, auch für schon gespeicherte. Bilder und Dateien bleiben bis zum Limit.",
                      footerColor: lifetime == 0 ? NordicCobalt.warningText : NordicCobalt.settingsSecondary) {
            SettingsRow(symbol: "clock", title: "Löschen nach") {
                menuPicker($lifetime) {
                    Text("1 Stunde").tag(60.0 * 60)
                    Text("24 Stunden").tag(24.0 * 60 * 60)
                    Text("7 Tage").tag(7.0 * 24 * 60 * 60)
                    Text("Nie").tag(0.0)
                }
            }
        }
        SettingsGroup(footer: "Entfernt Tracking-Parameter wie utm_*, fbclid oder gclid aus Links, die du aufs Shelf ziehst oder aus dem Verlauf einfügst. Die laufende Zwischenablage bleibt unverändert, Kurzlinks werden nicht aufgelöst.") {
            SettingsToggleRow(symbol: "link", title: "Links säubern", isOn: $cleanLinks)
        }
        SettingsGroup(title: "Ausgeschlossene Apps", footer: "Aus diesen Apps kopierte Inhalte werden nicht gespeichert.") {
            ForEach(excluded, id: \.self) { id in
                SettingsRow(symbol: "app", title: ClipboardStore.appName(id), subtitle: id) {
                    Button("Entfernen") { excluded.removeAll { $0 == id }; ClipboardStore.excluded = excluded }
                }
            }
            SettingsRow(symbol: "plus.app", title: "App hinzufügen…") { Button("Auswählen…", action: addApp) }
        }
        SettingsGroup {
            SettingsRow(symbol: "trash", title: "Verlauf löschen", subtitle: "\(store.entries.count) Einträge, davon \(store.entries.filter(\.pinned).count) angepinnt") {
                Button("Löschen…", action: clear).disabled(store.entries.isEmpty && !store.unreadable)
            }
        }
        .onChange(of: on) { _ in ClipboardStore.shared.sync() }
        .onChange(of: limit) { _ in ClipboardStore.shared.trim() }
        .onChange(of: lifetime) { _ in ClipboardStore.shared.expire() }
    }

    private func addApp() {
        let p = NSOpenPanel()
        p.directoryURL = URL(fileURLWithPath: "/Applications")
        p.allowedContentTypes = [.application]
        p.allowsMultipleSelection = false
        guard p.runModal() == .OK, let u = p.url, let id = Bundle(url: u)?.bundleIdentifier, !excluded.contains(id) else { return }
        excluded.append(id)
        ClipboardStore.excluded = excluded
    }

    /// Angepinnte bleiben standardmäßig erhalten; „Alles löschen“ entfernt auch sie.
    private func clear() {
        let a = NSAlert()
        a.messageText = "Zwischenablage-Verlauf löschen?"
        a.informativeText = store.unreadable
            ? "Der gespeicherte Verlauf ist nicht lesbar und wird in beiden Fällen vollständig gelöscht, auch angepinnte Einträge darin."
            : "Angepinnte Einträge bleiben erhalten, wenn du „Ohne Angepinnte“ wählst."
        a.addButton(withTitle: "Ohne Angepinnte").hasDestructiveAction = true
        a.addButton(withTitle: "Alles löschen").hasDestructiveAction = true
        a.addButton(withTitle: "Abbrechen")
        switch a.runModal() {
        case .alertFirstButtonReturn: ClipboardStore.shared.clear(includingPinned: false)
        case .alertSecondButtonReturn: ClipboardStore.shared.clear(includingPinned: true)
        default: break
        }
    }
}

private struct HistoryPage: View {
    @AppStorage("historyEnabled") private var history = true
    @AppStorage("historyLimit") private var historyLimit = 30

    var body: some View {
        SettingsGroup(title: "Verlauf") {
            SettingsToggleRow(symbol: "clock.arrow.circlepath", title: "Verlauf speichern",
                              subtitle: "Geschlossene und geleerte Ablagen bleiben wiederherstellbar.", isOn: $history)
            SettingsRow(symbol: "number", title: "Verlaufsgröße") {
                menuPicker($historyLimit) { ForEach([10, 30, 50], id: \.self) { Text("\($0) Ablagen").tag($0) } }
            }
            .disabled(!history)
        }
        .onChange(of: historyLimit) { _ in HistoryStore.shared.trim() }
    }
}

private struct FunPage: View {
    @AppStorage("funSoundEnabled") private var soundOn = false
    @AppStorage("funSoundPath") private var soundPath = ""
    @AppStorage("funSoundMaxSeconds") private var maxSeconds = 10.0
    @AppStorage("funImageEnabled") private var imageOn = false
    @AppStorage("funImagePath") private var imagePath = ""

    var body: some View {
        SettingsGroup(title: "Sound") {
            SettingsToggleRow(symbol: "speaker.wave.2", title: "Sound beim Aufploppen", isOn: $soundOn)
            fileRow("Sound", soundPath, "Kein Sound gewählt") {
                Button("Wählen…") { FunEffects.pick(.audio, prefix: "sound", key: "funSoundPath") }
                Button("Vorhören") { FunEffects.playSound() }.disabled(soundPath.isEmpty)
                Button("Entfernen") { FunEffects.remove(prefix: "sound", key: "funSoundPath") }.disabled(soundPath.isEmpty)
            }
            SettingsRow(symbol: "timer", title: "Maximale Länge") {
                HStack(spacing: 8) {
                    Slider(value: $maxSeconds, in: 0.1...30, step: 0.1).frame(width: 140)
                    Text(maxSeconds.formatted(.number.precision(.fractionLength(1))) + " s").font(.system(size: 12)).monospacedDigit().foregroundStyle(NordicCobalt.settingsSecondary)
                        .frame(width: 46, alignment: .trailing)
                }
            }
        }
        SettingsGroup(title: "Bild", footer: "Vorsicht bei Lichtempfindlichkeit.") {
            SettingsToggleRow(symbol: "photo", title: "Bild beim Aufploppen einblenden", isOn: $imageOn)
            fileRow("Bild", imagePath, "Kein Bild gewählt") {
                Button("Wählen…") { FunEffects.pick(.image, prefix: "image", key: "funImagePath") }
                Button("Vorschau") { FunEffects.flash(on: NSScreen.main) }.disabled(imagePath.isEmpty)
                Button("Entfernen") { FunEffects.remove(prefix: "image", key: "funImagePath") }.disabled(imagePath.isEmpty)
            }
        }
    }

    private func fileRow<B: View>(_ title: String, _ path: String, _ empty: String, @ViewBuilder buttons: () -> B) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(path.isEmpty ? empty : (path as NSString).lastPathComponent)
                .font(.system(size: 12)).foregroundStyle(NordicCobalt.settingsSecondary).lineLimit(1).truncationMode(.middle)
            HStack(spacing: 8) { buttons().controlSize(.regular) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 16).padding(.vertical, 10)
        .overlay(alignment: .bottom) { Rectangle().fill(Color.primary.opacity(0.08)).frame(height: 1).padding(.leading, 16) }
        .searchTitle(title)
    }
}

/// Aktionsknöpfe: Schalter und Reihenfolge per Ziehen; höchstens 5 aktiv.
private struct ActionsPage: View {
    @ObservedObject private var prefs = ActionPrefs.shared
    @AppStorage(SaveTarget.askKey) private var saveAsk = false
    @State private var saveFolder: URL??  // nil: noch nicht nachgesehen

    var body: some View {
        let full = prefs.enabled.count >= ActionPrefs.maxActive
        SettingsGroup(title: "Knöpfe unter der Ablage",
                      footer: full ? "Es sind höchstens \(ActionPrefs.maxActive) Aktionen gleichzeitig möglich – erst eine ausschalten."
                                   : "Reihenfolge per Ziehen ändern. Änderungen wirken sofort.",
                      footerColor: full ? NordicCobalt.warningText : NordicCobalt.settingsSecondary) {
            List {
                ForEach(prefs.ordered) { a in
                    let on = prefs.enabled.contains(a)
                    Toggle(isOn: Binding(get: { on }, set: { set(a, $0) })) {
                        Label { Text(a.title) } icon: { Image.symbol(a.symbol) }.font(.system(size: 15))
                    }
                    .toggleStyle(.switch).controlSize(.large)
                    .disabled(!on && full)
                    .padding(.vertical, 4)
                    .listRowBackground(Color.clear)
                }
                .onMove { from, to in
                    var all = prefs.ordered
                    all.move(fromOffsets: from, toOffset: to)
                    prefs.enabled = all.filter(prefs.enabled.contains)
                }
            }
            .listStyle(.plain).scrollContentBackground(.hidden).scrollDisabled(true)
            .frame(height: CGFloat(prefs.ordered.count) * 46 + 12)
        }
        SettingsGroup(title: "In Ordner speichern", footer: "Kopiert die markierten Dateien (sonst alle). Vorhandene Dateien werden nie überschrieben.") {
            SettingsRow(symbol: "folder", title: "Zielordner",
                        subtitle: saveAsk ? "wird jedes Mal erfragt"
                            : saveFolder.map { $0.map { FileManager.default.displayName(atPath: $0.path) } ?? "Ordner fehlt" } ?? "…") {
                Button("Ändern…") {
                    guard let url = SaveTarget.choose(prompt: "Auswählen", message: "Zielordner für „In Ordner speichern“",
                                                      start: saveFolder ?? nil) else { return }
                    do {
                        try SaveTarget.store.replaceAll(with: url)
                        saveFolder = .some(url)
                    } catch { NSAlert(error: error).runModal() }
                }
                .disabled(saveAsk)
                .task { saveFolder = .some(await Task.detached { SaveTarget.folder() }.value) }
            }
            SettingsToggleRow(symbol: "questionmark.folder", title: "Jedes Mal fragen", isOn: $saveAsk)
        }
    }

    private func set(_ a: ShelfAction, _ on: Bool) {
        if on { if prefs.enabled.count < ActionPrefs.maxActive { prefs.enabled.append(a) } }
        else { prefs.enabled.removeAll { $0 == a } }
    }
}

/// Zeigt das Kürzel als Symbole; Klick startet die Aufnahme (nächster Tastendruck mit ⌃/⌥/⌘, Esc bricht ab).
struct ShortcutRecorder: View {
    let id: UInt32
    @State private var combo: (code: Int, mods: Int)
    @State private var recording = false
    @State private var monitor: Any?

    init(id: UInt32) { self.id = id; _combo = State(initialValue: HotKey.combo(id)) }

    var body: some View {
        HStack(spacing: 6) {
            Button(recording ? "Kürzel drücken …" : Self.label(combo)) { recording ? stop() : start() }
                .font(.system(.body, design: .rounded)).frame(minWidth: 96)
            Button { save(HotKey.defaultCombo(id)) } label: { Image(systemName: "arrow.counterclockwise") }
                .buttonStyle(.borderless).help("Auf Standard zurücksetzen")
        }
        .onDisappear(perform: stop)
    }

    private func start() {
        recording = true
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { e in
            if e.keyCode == 53 { stop(); return nil }  // Esc
            let m = e.modifierFlags.intersection(.deviceIndependentFlagsMask)
            guard m.contains(.control) || m.contains(.option) || m.contains(.command) else { NSSound.beep(); return nil }
            var carbon = 0
            if m.contains(.control) { carbon |= controlKey }
            if m.contains(.option) { carbon |= optionKey }
            if m.contains(.shift) { carbon |= shiftKey }
            if m.contains(.command) { carbon |= cmdKey }
            save((Int(e.keyCode), carbon))
            return nil
        }
    }

    private func stop() {
        recording = false
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
    }

    private func save(_ c: (code: Int, mods: Int)) {
        stop()
        if (1...6).contains(where: { UInt32($0) != id && HotKey.combo(UInt32($0)) == c }) { NSSound.beep(); return }  // schon von einem anderen Kürzel belegt
        combo = c
        UserDefaults.standard.set(c.code, forKey: "hotkeyCode\(id)")
        UserDefaults.standard.set(c.mods, forKey: "hotkeyMods\(id)")
        HotKey.shared.sync()
    }

    static func label(_ c: (code: Int, mods: Int)) -> String {
        (c.mods & controlKey != 0 ? "⌃" : "") + (c.mods & optionKey != 0 ? "⌥" : "")
            + (c.mods & shiftKey != 0 ? "⇧" : "") + (c.mods & cmdKey != 0 ? "⌘" : "") + keyName(c.code)
    }

    /// Tastenname über das aktuelle Tastaturlayout; Sondertasten fest.
    static func keyName(_ code: Int) -> String {
        let special: [Int: String] = [kVK_Space: "Space", kVK_Return: "↩", kVK_Tab: "⇥", kVK_Delete: "⌫", kVK_ForwardDelete: "⌦",
            kVK_LeftArrow: "←", kVK_RightArrow: "→", kVK_UpArrow: "↑", kVK_DownArrow: "↓", kVK_Home: "↖", kVK_End: "↘",
            kVK_PageUp: "⇞", kVK_PageDown: "⇟", kVK_F1: "F1", kVK_F2: "F2", kVK_F3: "F3", kVK_F4: "F4", kVK_F5: "F5",
            kVK_F6: "F6", kVK_F7: "F7", kVK_F8: "F8", kVK_F9: "F9", kVK_F10: "F10", kVK_F11: "F11", kVK_F12: "F12"]
        if let s = special[code] { return s }
        guard let src = TISCopyCurrentASCIICapableKeyboardLayoutInputSource()?.takeRetainedValue(),
              let ptr = TISGetInputSourceProperty(src, kTISPropertyUnicodeKeyLayoutData) else { return "Taste \(code)" }
        let layout = unsafeBitCast(ptr, to: CFData.self)
        var dead: UInt32 = 0, len = 0
        var chars = [UniChar](repeating: 0, count: 4)
        let ok = CFDataGetBytePtr(layout).withMemoryRebound(to: UCKeyboardLayout.self, capacity: 1) {
            UCKeyTranslate($0, UInt16(code), UInt16(kUCKeyActionDisplay), 0, UInt32(LMGetKbdType()),
                           OptionBits(kUCKeyTranslateNoDeadKeysBit), &dead, 4, &len, &chars)
        }
        return ok == noErr && len > 0 ? String(utf16CodeUnits: chars, count: len).uppercased() : "Taste \(code)"
    }
}


private enum PermState {
    case granted, denied, notNeeded
    var color: Color { self == .granted ? NordicCobalt.success : self == .denied ? .gray : NordicCobalt.warning }
    var text: String { self == .granted ? "erteilt" : self == .denied ? "nicht erteilt" : "nicht nötig" }
}

private struct PermissionsPage: View {
    @State private var ax = PermState.denied
    @State private var input = PermState.denied
    @State private var notif = PermState.notNeeded
    @State private var login = SMAppService.mainApp.status
    @State private var finder = FIFinderSyncController.isExtensionEnabled
    @State private var bookmarks = 0
    @State private var confirm = false

    var body: some View {
        SettingsGroup(title: "Systemrechte") {
            row("Bedienungshilfen", "Nötig, damit DropShelf das Schütteln beim Ziehen einer Datei bemerkt. DropShelf liest dabei nur die Mausbewegung, keine Tasten oder Inhalte.", ax, "Privacy_Accessibility")
            row("Eingabeüberwachung", "Maus-Gesten global verfolgen (nur falls macOS danach fragt).", input, "Privacy_ListenEvent")
            row("Mitteilungen", "Wird aktuell nicht benötigt.", notif, "Notifications")
            row("Anmeldeobjekt", "Start beim Anmelden: \(loginText(login)).", login == .enabled ? .granted : .denied, "LoginItems")
            SettingsRow(dot: finder ? NordicCobalt.success : .gray, title: "Finder-Erweiterung – \(finder ? "eingeschaltet" : "ausgeschaltet")",
                        subtitle: finder
                            ? "Rechtsklick-Einträge im Finder (Entpacken, Neues Shelf). Erscheinen sie nicht, den Finder neu starten: ⌥-Rechtsklick auf das Finder-Symbol im Dock, „Neu starten“."
                            : "Für die Einträge im Finder-Rechtsklick. Falls sich nichts öffnet: Systemeinstellungen › Allgemein › Anmeldeobjekte & Erweiterungen › Erweiterungen › Nach App › DropShelf. Danach eventuell den Finder neu starten (⌥-Rechtsklick auf das Finder-Symbol im Dock, „Neu starten“).") {
                Button("Einschalten…") { FIFinderSyncController.showExtensionManagementInterface() }
            }
        }
        SettingsGroup(title: "Dateizugriff") {
            SettingsRow(symbol: "folder", title: "Ordner-/Dateizugriff",
                        subtitle: "\(bookmarks) gespeicherte Zugriffe (Lesezeichen) für Dateien in Ablagen.") {
                Button("Zurücksetzen…") { confirm = true }.disabled(bookmarks == 0)
            }
        }
        .confirmationDialog("Gespeicherte Zugriffe zurücksetzen?", isPresented: $confirm) {
            Button("Zurücksetzen", role: .destructive) { ShelfManager.shared.resetBookmarks(); bookmarks = ShelfManager.shared.bookmarkCount }
            Button("Abbrechen", role: .cancel) {}
        } message: { Text("Ablagen bleiben bis zum Beenden gefüllt, werden danach aber nicht wiederhergestellt.") }
        .task {
            while !Task.isCancelled {  // alle 2 s, nur solange der Bereich sichtbar ist
                await refresh()
                try? await Task.sleep(nanoseconds: 2_000_000_000)
            }
        }
    }

    private func row(_ title: String, _ hint: String, _ state: PermState, _ pane: String) -> some View {
        SettingsRow(dot: state.color, title: "\(title) – \(state.text)", subtitle: hint) {
            HStack(spacing: 8) {
                if pane == "Privacy_Accessibility", state != .granted {
                    Button("Erlauben…") { ShakeDetector.requestAccessibility() }
                }
                Button("Öffnen…") {
                    if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?\(pane)") ?? nil,
                       !NSWorkspace.shared.open(url) {
                        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:")!)
                    }
                }
            }
        }
    }

    private func refresh() async {
        ax = AXIsProcessTrusted() ? .granted : .denied
        input = IOHIDCheckAccess(kIOHIDRequestTypeListenEvent) == kIOHIDAccessTypeGranted ? .granted : .denied
        let status = await UNUserNotificationCenter.current().notificationSettings().authorizationStatus
        notif = status == .authorized || status == .provisional ? .granted : .notNeeded
        login = SMAppService.mainApp.status
        finder = FIFinderSyncController.isExtensionEnabled
        bookmarks = ShelfManager.shared.bookmarkCount
    }
}

private struct AboutPage: View {
    var body: some View {
        SettingsGroup(title: "DropShelf") {
            SettingsRow(symbol: "info.circle", title: "DropShelf", subtitle: "Version \(appVersion)") { EmptyView() }
            SettingsRow(symbol: "link", title: "Projektseite") {
                Link("github.com/Horn2208/DropShelf", destination: URL(string: "https://github.com/Horn2208/DropShelf")!)
            }
        }
    }
}
