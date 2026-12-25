import FinderSync
import SwiftUI
import UniformTypeIdentifiers

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        FunEffects.registerDefaults()
        AppAppearance.apply()
        #if DEBUG
        // Vor allem anderen zurück: kein restore(), keine Kürzel/Schüttel-Geste, kein Zwischenablage-Verlauf, kein Cache-Putzen.
        if debugShelfSnapshot != nil { debugLaunchArgs(); return }
        #endif
        UpdateManager.shared.start()
        #if DEBUG
        ShelfRecord.selfCheck()
        ShakeDetector.selfCheck()
        BackdropPatch.selfCheck()
        ClipboardStore.selfCheck()
        Task {  // Drop-Auflösung: Datei bleibt Datei, Text wird Cache-Datei
            let f = URL(fileURLWithPath: "/etc/hosts")
            let a = await Shelf.resolve(NSItemProvider(object: f as NSURL))
            let b = await Shelf.resolve(NSItemProvider(object: "hallo" as NSString))
            assert(a?.path == f.path, "resolve file")
            assert(b.map(Shelf.isCacheFile) == true && (try? String(contentsOf: b!)) == "hallo", "resolve text")
            b.map { try? FileManager.default.removeItem(at: $0) }
            NSLog("DROP-SELFCHECK ok %@ %@", a?.path ?? "nil", b?.lastPathComponent ?? "nil")
        }
        #endif
        ShelfManager.shared.restore()
        ShelfManager.shared.startDailyCacheCleanup()
        // Start durch Finder-Rechtsklick/`open`: keine zusätzliche leere Ablage.
        #if DEBUG
        let quiet = UserDefaults.standard.bool(forKey: "DebugQuietLaunch")
        #else
        let quiet = false
        #endif
        if !quiet && ShelfManager.shared.isEmpty && pendingOpen.isEmpty && UserDefaults.standard.object(forKey: "openShelfOnLaunch") as? Bool ?? true {
            ShelfManager.shared.newShelf()
        }
        HotKey.shared.register()
        ShakeDetector.shared.sync()
        ClipboardStore.shared.sync()
        #if DEBUG
        debugLaunchArgs()
        #endif
        launched = true
        #if DEBUG
        if UserDefaults.standard.bool(forKey: "DebugQuietLaunch") { pendingOpen.forEach { handleOpen($0.files, $0.action) }; pendingOpen = []; return }  // `-DebugQuietLaunch YES`: nur Menüleistensymbol, kein Fenster
        #endif
        let welcome = WelcomeWindow.showIfNeeded()
        // Einstellungen nur beim normalen Start (Spotlight/Doppelklick): nicht als Anmeldeobjekt, nicht neben dem
        // Willkommensfenster und nicht, wenn Dateien anstehen (Finder-Rechtsklick/`open`).
        if pendingOpen.isEmpty && !welcome && !Self.launchedAsLoginItem { SettingsOpener.open() }
        if pendingOpen.isEmpty && !welcome && !Self.launchedAsLoginItem { showFinderHintOnce() }
        pendingOpen.forEach { handleOpen($0.files, $0.action) }
        pendingOpen = []
    }

    /// Einmaliger Hinweis (insgesamt), wenn die Finder-Erweiterung aus ist. Nicht bei Debug-Starts ohne Fokus.
    private func showFinderHintOnce() {
        let d = UserDefaults.standard
        #if DEBUG
        if d.bool(forKey: "DebugNoActivate") { return }
        #endif
        guard FinderAction.shouldShowHint(enabled: FIFinderSyncController.isExtensionEnabled, shown: d.bool(forKey: "finderHintShown")) else { return }
        d.set(true, forKey: "finderHintShown")
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
            NSApp.activate(ignoringOtherApps: true)
            let a = NSAlert()
            a.messageText = "Finder-Rechtsklick einschalten?"
            a.informativeText = "Mit der Finder-Erweiterung bietet der Rechtsklick „Entpacken“ und „Neues Shelf“ an. Einschalten kannst du sie in den Einstellungen unter „Berechtigungen“."
            a.addButton(withTitle: "Einstellungen öffnen")
            a.addButton(withTitle: "Später")
            if a.runModal() == .alertFirstButtonReturn {
                d.set(SettingsSection.perms.rawValue, forKey: "settingsTab")
                SettingsOpener.open()
            }
        }
    }

    private var launched = false
    private var pendingOpen: [(files: [URL], action: FinderAction?)] = []  // Kaltstart: `open` kann vor restore() eintreffen

    /// Dateien von außen: Finder-Rechtsklick (`FinderAction`) oder `open -b` (in die aktive Ablage, sonst in eine neue).
    func application(_ application: NSApplication, open urls: [URL]) {
        let files = urls.filter(\.isFileURL), action = FinderAction.current  // Aktion nur jetzt lesbar
        if launched { handleOpen(files, action) } else { pendingOpen.append((files, action)) }
    }

    private func handleOpen(_ files: [URL], _ action: FinderAction?) {
        guard !files.isEmpty else { return }
        let shelves = ShelfManager.shared
        switch action {
        case .unpack: Unarchive.unpack(files); return
        case .newShelf: shelves.newShelf(at: NSEvent.mouseLocation)
        case .zip:  // wie der Knopf „Als ZIP“, nur in ein neues Shelf an der Maus
            shelves.newShelf(at: NSEvent.mouseLocation)
            if let shelf = shelves.activeShelf { ShelfAction.zip.run(shelf: shelf, anchor: nil, urls: files) }
            return
        case nil: if shelves.activeShelf == nil { shelves.newShelf() }
        }
        files.forEach { shelves.activeShelf?.add($0) }
    }

    #if DEBUG
    /// Nur Debug: `-DebugSeed a:b` legt Dateien in eine Ablage, `-DebugDetail YES` öffnet die Detail-Ansicht,
    /// `-DebugOpenSettings YES` (mit `-settingsTab perms`) öffnet die Einstellungen, `-DebugUpdatePopup YES` das Update-Pop-up.
    /// `-DebugSnapshotShelf NAME` (mit `-DebugSeed`, `:` = leere Ablage; optional `-DebugDetail YES`,
    /// `-DebugShelfName NAME`, `-DebugPinned YES`): Ablage nach 3 s wie
    /// `-DebugSnapshot` ablegen. `-DebugNote TEXT` fotografiert stattdessen das Notizfenster.
    private func debugLaunchArgs() {
        let d = UserDefaults.standard
        if let a = d.string(forKey: "DebugAppearance") { NSApp.appearance = NSAppearance(named: a == "light" ? .aqua : .darkAqua) }   // `-DebugAppearance light|dark`
        if let page = d.string(forKey: "DebugSettingsPage") {   // `-DebugSettingsPage clipboard`: Einstellungsseite (rawValue) öffnen, ohne die gespeicherte Auswahl zu ändern
            var args = d.volatileDomain(forName: UserDefaults.argumentDomain); args["settingsTab"] = page
            d.setVolatileDomain(args, forName: UserDefaults.argumentDomain)
        }
        if let x = d.string(forKey: "DebugMoveX").flatMap(Double.init) {   // `-DebugMoveX 900`: Einstellungsfenster sofort dorthin schieben, bevor es gezeichnet wird
            NotificationCenter.default.addObserver(forName: NSWindow.didUpdateNotification, object: nil, queue: .main) { n in
                guard let w = n.object as? NSWindow, w.styleMask.contains(.titled), w.frame.height > 500, w.frame.origin.x != x else { return }
                w.alphaValue = 0; w.ignoresMouseEvents = true  // unsichtbar, aber per `screencapture -l` aufnehmbar
                w.setFrameOrigin(NSPoint(x: x, y: w.frame.origin.y))
            }
        }
        if let path = d.string(forKey: "DebugSnapshot") {   // `-DebugSnapshot NAME`: Inhalt des (unsichtbaren) Einstellungsfensters nach 3 s als PNG auf das benannte Pasteboard NAME legen (die App ist sandboxed)
            DispatchQueue.main.asyncAfter(deadline: .now() + 3) {
                guard let v = NSApp.windows.first(where: { $0.styleMask.contains(.titled) && $0.frame.height > 500 })?.contentView else { return }
                Self.debugPut(v, on: path)
            }
        }
        if let name = debugShelfSnapshot {
            DispatchQueue.main.asyncAfter(deadline: .now() + 3) {
                let note = d.string(forKey: "DebugNote").map { NoteWindow.debugShow(for: nil, text: $0) }
                note?.contentView?.layoutSubtreeIfNeeded()
                guard let v = (note ?? NSApp.windows.first(where: { $0 is ShelfPanel }))?.contentView else { return }
                Self.debugPut(v, on: name)
            }
        }
        if let seed = d.string(forKey: "DebugSeed") {
            ShelfManager.shared.newShelf()
            let shelf = ShelfManager.shared.activeShelf
            seed.split(separator: ":").forEach { shelf?.add(URL(fileURLWithPath: String($0))) }
            shelf?.name = d.string(forKey: "DebugShelfName")
            shelf?.pinned = d.bool(forKey: "DebugPinned")
            if d.bool(forKey: "DebugDetail") { DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { shelf?.expanded = true } }
            // `-DebugExpandLoop N`: N-mal auf-/zuklappen und Bildraten der Übergänge loggen (EXPAND-FRAMES).
            let loops = d.integer(forKey: "DebugExpandLoop")
            if loops > 0, #available(macOS 14, *), let shelf {
                for i in 0..<loops {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.5 + Double(i) * 1.0) {
                        guard let view = NSApp.windows.first(where: { ($0 as? ShelfPanel)?.shelf === shelf })?.contentView else { return }
                        FrameMeter.measure(view, seconds: 0.45, tag: shelf.expanded ? "collapse" : "expand")
                        shelf.expanded.toggle()
                    }
                }
            }
        }
        if d.bool(forKey: "DebugOpenHistory") {
            if HistoryStore.shared.entries.isEmpty {
                let png = NSImage(size: NSSize(width: 80, height: 60), flipped: false) { r in NSColor.systemTeal.setFill(); r.fill(); return true }
                    .tiffRepresentation.flatMap { NSBitmapImageRep(data: $0)?.representation(using: .png, properties: [:]) }
                for names in [["Notizen"], ["Foto", "Bericht", "Skizze"], ["Rechnung"]] {
                    let items = names.compactMap { n in
                        Shelf.cacheFile(n, n == "Foto" ? "png" : "txt", n == "Foto" ? png ?? Data() : Data(n.utf8))
                    }.map { u in Shelf.Item(url: u, bookmark: try? u.bookmarkData(options: .withSecurityScope)) }
                    HistoryStore.shared.add(items)
                }
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) { HistoryPanel.toggle() }
        }
        // `-DebugDrop a:b|c:d`: je Runde (alle 5 s, Runde 2 = warmer Prozess) Ablage öffnen wie beim Schütteln, Drag schwebt
        // darüber, Ablegen wie aus dem Finder; Bildraten je Abschnitt (EXPAND-FRAMES open1/hover1/drop1 …), DROP-DONE = alle da.
        if let drop = d.string(forKey: "DebugDrop"), #available(macOS 14, *) {
            DispatchQueue.main.async { NSApp.windows.filter { $0.styleMask.contains(.titled) }.forEach { $0.orderOut(nil) } }  // Einstellungen
            for (i, round) in drop.split(separator: "|").enumerated() {
                let urls = round.split(separator: ":").map { URL(fileURLWithPath: String($0)) }
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.5 + Double(i) * 5) { Self.debugDropRound(urls, n: i + 1) }
            }
        }
        if d.bool(forKey: "DebugOpenSettings") { DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { SettingsOpener.open() } }
        if d.bool(forKey: "DebugUpdatePopup") { DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { UpdatePopup.preview() } }
    }

    private static func debugPut(_ v: NSView, on name: String) {
        guard let rep = v.bitmapImageRepForCachingDisplay(in: v.bounds) else { return }
        v.cacheDisplay(in: v.bounds, to: rep)
        let pb = NSPasteboard(name: NSPasteboard.Name(name)); pb.clearContents()
        if let png = rep.representation(using: .png, properties: [:]) { pb.setData(png, forType: .png) }
    }

    @available(macOS 14, *)
    private static func debugDropRound(_ urls: [URL], n: Int) {
        let t = CACurrentMediaTime()
        ShelfManager.shared.newShelf(at: .zero)  // unten links, aus dem Weg
        guard let shelf = ShelfManager.shared.activeShelf,
              let panel = NSApp.windows.first(where: { ($0 as? ShelfPanel)?.shelf === shelf }), let view = panel.contentView else { return }
        panel.ignoresMouseEvents = true  // Klicks gehen durch, die Messung bleibt ungestört
        NSLog("DROP-OPEN%d sync=%.1fms", n, (CACurrentMediaTime() - t) * 1000)
        FrameMeter.measure(view, seconds: 0.6, tag: "open\(n)")
        // Messung läuft jeweils 0,3 s vorher an: Der Display-Link braucht selbst bis zum ersten Bild.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { FrameMeter.measure(view, seconds: 0.9, tag: "hover\(n)") }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.1) { shelf.setHover("drop", true) }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.8) { FrameMeter.measure(view, seconds: 3, tag: "drop\(n)") }
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.1) {
            let t = CACurrentMediaTime()
            // Wie SwiftUI-onDrop Finder-Dateien liefert: Text/Bild nur als Dateidarstellung ihres Typs (vor Ort), sonst file-URL.
            _ = shelf.drop(urls.map { u in
                guard let ut = UTType(filenameExtension: u.pathExtension), ut.conforms(to: .image) || ut.conforms(to: .plainText) else {
                    return NSItemProvider(object: u as NSURL)
                }
                let p = NSItemProvider()
                p.registerFileRepresentation(forTypeIdentifier: ut.identifier, fileOptions: .openInPlace, visibility: .all) { $0(u, true, nil); return nil }
                return p
            })
            shelf.setHover("drop", false)
            NSLog("DROP-CALL%d sync=%.1fms", n, (CACurrentMediaTime() - t) * 1000)
            Task { for await items in shelf.$items.values where items.count >= urls.count {
                NSLog("DROP-DONE%d n=%d after=%.1fms", n, items.count, (CACurrentMediaTime() - t) * 1000); break
            } }
        }
    }
    #endif

    /// Start als Anmeldeobjekt (SMAppService): das Start-Event trägt `keyAELaunchedAsLogInItem`.
    private static var launchedAsLoginItem: Bool {
        NSAppleEventManager.shared().currentAppleEvent?.paramDescriptor(forKeyword: keyAEPropData)?.enumCodeValue == keyAELaunchedAsLogInItem
    }

    /// Erneutes Öffnen (Spotlight/Finder/Dock) bei laufender App: Einstellungen statt neuer Ablage.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        #if DEBUG
        if debugShelfSnapshot != nil { return false }
        #endif
        SettingsOpener.open()
        return false
    }

    /// Einstellungsfenster zu = App läuft weiter (Ablagen, Kürzel, Zwischenablage).
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    /// Offene Notizen vor dem Beenden ablegen; lässt sich eine nicht speichern, läuft die App weiter.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        NoteWindow.saveAll() ? .terminateNow : .terminateCancel
    }

    func applicationWillTerminate(_ notification: Notification) {
        ShelfManager.shared.save()
        ShelfManager.shared.purgeOrphans()
        HotKey.shared.unregister()
        ClipboardStore.shared.flush()
    }
}

@main
struct DropShelfApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @ObservedObject private var history = HistoryStore.shared
    @ObservedObject private var hotkeys = HotKey.shared
    @ObservedObject private var updates = UpdateManager.shared

    private static let dates: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "de")
        f.doesRelativeDateFormatting = true  // „Heute, 16:31“
        f.dateStyle = .short; f.timeStyle = .short
        return f
    }()

    var body: some Scene {
        MenuBarExtra {
            let _ = hotkeys.revision  // Kürzel-Anzeige neu aufbauen, wenn sich ein Kürzel ändert
            hotkeyButton("Neue Ablage", 2) { ShelfManager.shared.newShelf(at: NSEvent.mouseLocation) }
            hotkeyButton("Ablage aus der Zwischenablage", 4) { ShelfManager.shared.newShelfFromClipboard() }
            hotkeyButton("Zwischenablage-Verlauf…", 5) { ClipboardPanel.toggle() }
            Button("Neue Notiz") { NoteWindow.show(for: ShelfManager.shared.activeShelf) }
            if HistoryStore.enabled, !history.entries.isEmpty {
                Section("Vorherige Ablagen") {
                    ForEach(history.entries.prefix(3)) { e in
                        Button { HistoryPanel.restore(e) } label: {
                            Text("\(e.title) — \(Self.dates.string(from: e.date))")
                            Image(nsImage: Self.icon(e))
                        }
                    }
                }
                Button("Alle Ablagen…") { HistoryPanel.toggle() }
            }
            Divider()
            Button("Version \(Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "?")") {}.disabled(true)
            Button("Nach Updates suchen…") { updates.checkForUpdates() }.disabled(!updates.canCheck)
            Button("Über DropShelf…") { UserDefaults.standard.set(SettingsSection.about.rawValue, forKey: "settingsTab"); SettingsOpener.open() }
            Button("Einstellungen…") { SettingsOpener.open() }.keyboardShortcut(",")
            Divider()
            Button("DropShelf beenden") { NSApplication.shared.terminate(nil) }.keyboardShortcut("q")
        }
        label: { Image("MenuBarIcon").renderingMode(.template).accessibilityLabel("DropShelf") }
        .menuBarExtraStyle(.menu)
    }

    /// Menüeintrag mit dem aktuell aufgenommenen Kürzel (nur zur Anzeige; ausgelöst wird es global über Carbon).
    @ViewBuilder
    private func hotkeyButton(_ title: String, _ id: UInt32, _ action: @escaping () -> Void) -> some View {
        let on = UserDefaults.standard.object(forKey: ["hotkeyAirDropEnabled", "hotkeyShelfEnabled", "hotkeyHistoryEnabled", "hotkeyClipboardEnabled", "hotkeyClipHistoryEnabled", "hotkeyFinderEnabled"][Int(id) - 1]) as? Bool ?? true
        if on, let k = HotKey.menuShortcut(id) {
            Button(title, action: action).keyboardShortcut(k.key, modifiers: k.mods)
        } else {
            Button(title, action: action)
        }
    }

    private static func icon(_ e: HistoryStore.Entry) -> NSImage {
        let img = (e.urls.first.map { NSWorkspace.shared.icon(forFile: $0.path) } ?? NSImage()).copy() as! NSImage
        img.size = NSSize(width: 18, height: 18)
        return img
    }
}

#if DEBUG
/// Nur Debug: zählt Bilder per Display-Link während eines Übergangs; „late“ = Abstand > 1,5 Bildzeiten (Hänger).
@available(macOS 14, *)
@MainActor
final class FrameMeter: NSObject {
    private var stamps: [CFTimeInterval] = []
    private var frame: CFTimeInterval = 0
    private var link: CADisplayLink?
    private let tag: String
    private let start = CACurrentMediaTime()

    private init(tag: String) { self.tag = tag }

    static func measure(_ view: NSView, seconds: Double, tag: String) {
        let m = FrameMeter(tag: tag)
        m.link = view.displayLink(target: m, selector: #selector(tick(_:)))
        m.link?.add(to: .main, forMode: .common)
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds) { m.finish() }
    }

    @objc private func tick(_ l: CADisplayLink) { stamps.append(l.timestamp); frame = l.targetTimestamp - l.timestamp }

    private func finish() {
        link?.invalidate()
        let gaps = zip(stamps.dropFirst(), stamps).map { $0 - $1 }
        let first = (stamps.first ?? start) - start
        NSLog("EXPAND-FRAMES %@ frames=%d hz=%.0f firstFrameAfter=%.1fms maxGap=%.1fms late=%d dropped=%d ge100=%d", tag, stamps.count,
              frame > 0 ? 1 / frame : 0, first * 1000, (gaps.max() ?? 0) * 1000, gaps.filter { $0 > frame * 1.5 }.count,
              frame > 0 ? gaps.reduce(0) { $0 + max(0, Int(($1 / frame).rounded()) - 1) } : 0, gaps.filter { $0 >= 0.1 }.count)
    }
}
#endif
