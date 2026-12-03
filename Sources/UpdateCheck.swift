import AppKit
import Foundation
#if SPARKLE
import Sparkle
#endif

/// Reine Logik rund um Updates (kein Netz, keine UI).
enum UpdateCheck {
    /// Release-Seite für Builds ohne Sparkle (Troll-Varianten, Tests).
    static let releasesPage = URL(string: "https://github.com/Horn2208/DropShelf/releases/latest")!

    /// Alter Schalter aus der Zeit vor Sparkle; wird einmalig übernommen.
    static let legacyAutoKey = "updateCheckEnabled"

    /// true, wenn `key` ein gültiger EdDSA-Public-Key ist (Base64, 32 Byte).
    /// Ohne gültigen Schlüssel wird Sparkle nicht gestartet, damit kein Fehlerdialog beim Start erscheint.
    static func isValidPublicKey(_ key: String?) -> Bool {
        guard let key, let d = Data(base64Encoded: key.trimmingCharacters(in: .whitespaces)) else { return false }
        return d.count == 32
    }

    /// Übernimmt den alten Schalter: nur ein ausdrückliches „aus“ wird weitergegeben, sonst nil (Sparkle-Standard gilt).
    static func migratedAutomaticChecks(legacy: Any?) -> Bool? {
        (legacy as? Bool) == false ? false : nil
    }

    /// Versionshinweise aus der Appcast-`description` als einzelne Punkte (HTML-Liste oder Text-Zeilen).
    static func releaseNotes(_ text: String?, html: Bool) -> [String] {
        guard var s = text else { return [] }
        if html {
            s = s.replacingOccurrences(of: "<(li|br|p|div|h[1-6])\\b[^>]*>", with: "\n", options: [.regularExpression, .caseInsensitive])
            s = s.replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
            for (e, c) in [("&nbsp;", " "), ("&lt;", "<"), ("&gt;", ">"), ("&quot;", "\""), ("&#39;", "'"), ("&amp;", "&")] {
                s = s.replacingOccurrences(of: e, with: c)  // &amp; zuletzt, sonst wird „&amp;lt;“ doppelt entschlüsselt
            }
        }
        return s.split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: "^[-*•]\\s*", with: "", options: .regularExpression) }
            .filter { !$0.isEmpty }
    }
}

/// Zustand für Menü und Einstellungen. In der Haupt-App steuert Sparkle Prüfung, Download und Installation.
@MainActor
final class UpdateManager: ObservableObject {
    static let shared = UpdateManager()

    @Published private(set) var canCheck = false
    @Published private(set) var message: String?

    #if SPARKLE
    /// Eigene Oberfläche (Glas-Pop-up) statt Sparkles Standardfenstern; Download/Installer (XPC) bleiben Sparkles Kern.
    private let driver = UpdateDriver()
    private let updater: SPUUpdater
    private var canCheckObservation: NSKeyValueObservation?
    private let started: Bool

    private init() {
        let ok = UpdateCheck.isValidPublicKey(Bundle.main.object(forInfoDictionaryKey: "SUPublicEDKey") as? String)
        updater = SPUUpdater(hostBundle: .main, applicationBundle: .main, userDriver: driver, delegate: nil)
        var failure: Error?
        if ok { do { try updater.start() } catch { failure = error } }
        started = ok && failure == nil
        guard started else {
            message = failure.map { "Updates konnten nicht gestartet werden: \($0.localizedDescription)" }
                ?? "Updates sind in diesem Build nicht eingerichtet (SUPublicEDKey fehlt)."
            return
        }
        let d = UserDefaults.standard
        if let v = UpdateCheck.migratedAutomaticChecks(legacy: d.object(forKey: UpdateCheck.legacyAutoKey)) {
            updater.automaticallyChecksForUpdates = v
        }
        d.removeObject(forKey: UpdateCheck.legacyAutoKey)
        canCheckObservation = updater.observe(\.canCheckForUpdates, options: [.initial, .new]) { @Sendable u, _ in
            let v = u.canCheckForUpdates
            Task { @MainActor in UpdateManager.shared.canCheck = v }
        }
    }

    /// Automatische Prüfung (Sparkle speichert den Wert selbst).
    var automaticChecks: Bool {
        get { started && updater.automaticallyChecksForUpdates }
        set {
            guard started else { return }
            objectWillChange.send()
            updater.automaticallyChecksForUpdates = newValue
        }
    }

    var automaticChecksAvailable: Bool { started }

    /// Sparkle prüft, lädt und installiert; Hinweise und Fortschritt zeigt das Glas-Pop-up (`UpdateDriver`).
    func checkForUpdates() {
        guard started else { return }
        updater.checkForUpdates()
    }
    #else
    private init() { canCheck = true }

    var automaticChecks: Bool {
        get { false }
        set {}
    }

    var automaticChecksAvailable: Bool { false }

    /// Ohne Sparkle: Release-Seite öffnen.
    func checkForUpdates() { NSWorkspace.shared.open(UpdateCheck.releasesPage) }
    #endif

    /// Beim Start aufrufen: der Zugriff auf `shared` legt den Updater an, Sparkle übernimmt dann den Zeitplan.
    func start() {}
}
