import AppKit

/// Finder-Rechtsklick (Erweiterung DropShelfFinder) → App. Finder Sync bekommt keinen Sandbox-Zugriff auf die markierten
/// Dateien, also schickt die Erweiterung nur ihre Pfade: ein normales „Dokumente öffnen“-Ereignis (odoc) mit der Aktion als
/// Zusatz-Parameter. LaunchServices startet die App bei Bedarf und stellt es zu; AppKit ruft `application(_:open:)`.
/// Lesen darf die App die Dateien wie beim Kürzel ⌃⌥F über `temporary-exception.files.absolute-path.read-only: /`.
enum FinderAction: String {
    case unpack, newShelf, zip

    static let keyword = AEKeyword(0x4453_6163)  // 'DSac'

    /// odoc mit `urls` als Liste und dieser Aktion.
    func event(_ urls: [URL]) -> NSAppleEventDescriptor {
        let list = NSAppleEventDescriptor.list()
        urls.forEach { list.insert(NSAppleEventDescriptor(fileURL: $0), at: 0) }  // 0 = anhängen
        let event = NSAppleEventDescriptor(eventClass: AEEventClass(kCoreEventClass), eventID: AEEventID(kAEOpenDocuments),
                                           targetDescriptor: nil, returnID: AEReturnID(kAutoGenerateReturnID),
                                           transactionID: AETransactionID(kAnyTransactionID))
        event.setParam(list, forKeyword: keyDirectObject)
        event.setParam(NSAppleEventDescriptor(string: rawValue), forKeyword: Self.keyword)
        return event
    }

    /// Schickt `urls` mit dieser Aktion an die App unter `app`. LaunchServices stellt an die laufende Instanz mit
    /// derselben Bundle-ID zu und lässt einen Sandbox-Absender nur durch, weil die App `public.item` beansprucht.
    func send(_ urls: [URL], to app: URL) {
        let config = NSWorkspace.OpenConfiguration()
        config.appleEvent = event(urls)
        NSWorkspace.shared.openApplication(at: app, configuration: config) { _, error in
            if let error { NSLog("DropShelfFinder: %@", error.localizedDescription) }
        }
    }

    static func of(_ event: NSAppleEventDescriptor?) -> FinderAction? {
        event?.paramDescriptor(forKeyword: keyword)?.stringValue.flatMap(Self.init)
    }

    /// Aktion des Ereignisses, das gerade bearbeitet wird (nil = normales Öffnen, z. B. `open -b`).
    static var current: FinderAction? { of(NSAppleEventManager.shared().currentAppleEvent) }
}

extension FinderAction {
    /// Einmaliger Start-Hinweis: nur wenn die Erweiterung aus ist und er noch nie gezeigt wurde.
    static func shouldShowHint(enabled: Bool, shown: Bool) -> Bool { !enabled && !shown }
}
