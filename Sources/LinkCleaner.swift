import Foundation

/// Entfernt Tracking-Parameter aus Links. Feste, vorsichtige Liste; alles andere (t, v, id, list, …) und das Fragment bleiben.
/// Kein Netzwerk, Kurzlinks werden nicht aufgelöst.
enum LinkCleaner {
    /// Schalter „Links säubern“ (Einstellung `cleanLinks`, Standard an).
    static var enabled: Bool { UserDefaults.standard.object(forKey: "cleanLinks") as? Bool ?? true }

    private static let names: Set<String> = ["fbclid", "gclid", "dclid", "gbraid", "wbraid", "msclkid", "mc_eid", "mc_cid",
                                             "igshid", "ref_src", "_hsenc", "_hsmi", "yclid"]
    private static let siHosts = ["open.spotify.com", "youtu.be", "youtube.com"]  // `si` nur hier Tracking (inkl. Subdomains wie www.)

    private static func isTracking(_ name: String, host: String) -> Bool {
        let n = name.lowercased()
        if n.hasPrefix("utm_") || names.contains(n) { return true }
        return n == "si" && siHosts.contains { host == $0 || host.hasSuffix("." + $0) }
    }

    /// Nur http(s). Die übrigen Parameter bleiben unverändert (keine neue Kodierung); ohne Treffer kommt `url` selbst zurück.
    static func clean(_ url: URL) -> URL {
        guard ["http", "https"].contains(url.scheme?.lowercased()),
              var c = URLComponents(url: url, resolvingAgainstBaseURL: false), let query = c.percentEncodedQuery else { return url }
        let host = (c.host ?? "").lowercased()
        let parts = query.split(separator: "&", omittingEmptySubsequences: false)
        let kept = parts.filter { part in
            let raw = part.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)[0]
            return !isTracking(String(raw).removingPercentEncoding ?? String(raw), host: host)
        }
        guard kept.count != parts.count else { return url }
        c.percentEncodedQuery = kept.isEmpty ? nil : kept.joined(separator: "&")
        return c.url ?? url
    }
}
