import Foundation

/// Archiv-Erkennung für „Entpacken“. Eigene Datei, weil die Finder-Erweiterung (DropShelfFinder) sie mitkompiliert;
/// das Entpacken selbst steht in Unarchive.swift.
enum Unarchive {
    private static let bsdtarExts: Set<String> = ["zip", "rar", "7z", "tar", "tgz", "tbz", "tbz2", "txz", "iso", "cab"]
    private static let gzipExts: Set<String> = ["gz", "bz2", "xz"]

    /// „x.tar.gz“ → ("x", true); „x.zip“ → ("x", true); „b.txt.gz“ → ("b.txt", false); kein Archiv → nil.
    static func kind(_ url: URL) -> (base: String, bsdtar: Bool)? {
        let ext = url.pathExtension.lowercased()
        let stem = url.deletingPathExtension()
        if stem.pathExtension.lowercased() == "tar" { return (stem.deletingPathExtension().lastPathComponent, true) }
        if bsdtarExts.contains(ext) { return (stem.lastPathComponent, true) }
        if gzipExts.contains(ext) { return (stem.lastPathComponent, false) }
        return nil
    }

    static func isArchive(_ url: URL) -> Bool { kind(url) != nil }
}
