import Foundation

/// Kluge Dateinamen: „2026-12-30 Telekom Rechnung“ aus erkanntem Text. Reine Logik; was nicht eindeutig dasteht,
/// bleibt weg, erfunden wird nichts (nie das heutige Datum oder das der Datei).
enum NameSuggestion {
    /// Liest die Datei (synchron, nie auf dem Main-Actor). Der Text verlässt die Funktion nicht.
    static func read(_ url: URL) throws -> String? {
        let r = try TextRecognition.layout(url, codes: false)
        return suggest(r.lines, partial: r.truncated)
    }

    /// Name ohne Endung; nil, wenn nicht Datum oder Absender und dazu noch ein Teil bekannt ist.
    /// `partial`: Es gibt ungelesene Seiten, „das einzige Datum“ ist dann nicht feststellbar.
    static func suggest(_ lines: [TextLine], partial: Bool = false, now: Date = Date()) -> String? {
        let page = TextLayout(lines)
        let cells = Array(page.rows.joined())
        let height = cells.filter { $0.page == 0 }.map(\.box.maxY).max() ?? 0  // ponytail: unterster Text ≈ Seitenhöhe
        let day = date(page, height: height, partial: partial, now: now), from = sender(lines, cells, height: height)
        let parts = [day, from, kind(cells, height: height)].compactMap { $0 }
        guard day != nil || from != nil, parts.count >= 2 else { return nil }
        let name = clean(parts.joined(separator: " "))
        return name.isEmpty ? nil : name
    }

    /// Als Dateiname brauchbar: ohne „/“, „:“, Steuerzeichen und führenden Punkt, höchstens `max` Zeichen.
    static func clean(_ s: String, max: Int = 80) -> String {
        var t = String.UnicodeScalarView()
        for c in s.unicodeScalars {
            if c.properties.isWhitespace || c == "/" || c == ":" { t.append(" ") }
            else if ![.control, .format].contains(c.properties.generalCategory) { t.append(c) }
        }
        var out = ""
        for word in String(t).precomposedStringWithCanonicalMapping.split(separator: " ") {
            let next = out.isEmpty ? String(word.drop { $0 == "." }) : out + " " + word
            if next.count > max { return out.isEmpty ? String(next.prefix(max)) : out }
            out = next
        }
        return out
    }

    // MARK: Datum

    private static let months = ["jan", "feb", "mär", "apr", "mai", "jun", "jul", "aug", "sep", "okt", "nov", "dez"]
    private static let monthName = #"(?:Januar|Jänner|Februar|März|April|Mai|Juni|Juli|August|September|Oktober|November|Dezember|(?:Jan|Feb|Mär|Mrz|Apr|Jun|Jul|Aug|Sept|Sep|Okt|Nov|Dez)\.?)"#
    private static let datePattern = #"(?<![\d.])(?:\d{4}-\d{2}-\d{2}|\d{1,2}\.\s?(?:\d{1,2}\.\s?|"# + monthName + #"\s?)(?:\d{4}|\d{2}))(?![\d])"#
    /// Davor: Das ist eine Frist, Lieferung, Leistung oder Geburt, nicht das Datum des Schreibens.
    private static let otherDate = #"(?<!\p{L})(?:bis|fällig\p{L}*|faellig\p{L}*|zahlbar|Zahlungsziel|(?:Zahlungs)?frist|Liefer(?:datum|termin|ung|zeit\p{L}*|t am)|geliefert|Leistung(?:s\p{L}+| am)?|erbracht|Geburt\p{L}*|geb\.|\p{L}*zeitraum|gültig\p{L}*|Termin|Ablauf\p{L}*|Valuta)(?!\p{L})|\d\.\s*[-–]\s*$"#

    /// „JJJJ-MM-TT“, nur für echte Kalendertage ab 1990 bis nächstes Jahr.
    private static func iso(_ raw: String, now: Date) -> String? {
        let calendar = Calendar(identifier: .gregorian), latest = calendar.component(.year, from: now) + 1
        let p = raw.split { !$0.isNumber && !$0.isLetter }.map(String.init)
        guard p.count == 3 else { return nil }
        let isoForm = p[0].count == 4
        let name = p[1].lowercased().replacingOccurrences(of: "mrz", with: "mär").replacingOccurrences(of: "jän", with: "jan")
        guard let month = Int(p[1]) ?? months.firstIndex(where: name.hasPrefix).map({ $0 + 1 }),
              let day = Int(p[isoForm ? 2 : 0]), var year = Int(p[isoForm ? 0 : 2]) else { return nil }
        if year < 100 { year += 2000 + year <= latest ? 2000 : 1900 }
        guard (1990...latest).contains(year),
              DateComponents(calendar: calendar, year: year, month: month, day: day).isValidDate else { return nil }
        return String(format: "%04d-%02d-%02d", year, month, day)
    }

    private struct Found { let day: String, cell: TextLine, forbidden: Bool }

    private static func dates(_ page: TextLayout, now: Date) -> [Found] {
        page.rows.indices.flatMap { r in
            page.rows[r].indices.flatMap { i -> [Found] in
                let cell = page.rows[r][i], text = cell.text
                return text.all(datePattern).compactMap { m in
                    guard let day = iso(String(text[m]), now: now) else { return nil }
                    var before = page.rows[r][..<i].map(\.text).joined(separator: " ") + " " + text[..<m.lowerBound]
                    // Steht das Datum am Anfang, gehört die Beschriftung bzw. der Satzanfang in die Zeile darüber.
                    if r > 0, text[..<m.lowerBound].allSatisfy(\.isWhitespace) {
                        before = page.rows[r - 1].filter { $0.page == cell.page && $0.box.maxX > cell.box.minX && $0.box.minX < cell.box.maxX
                            && cell.box.minY - $0.box.maxY < cell.box.height * 2 && !$0.text.has(datePattern) }.map(\.text).joined(separator: " ") + " " + before
                    }
                    let after = String(text[m.upperBound...])
                    return Found(day: day, cell: cell, forbidden: before.has(otherDate) || after.has(#"^\s*(?:[-–]\s*\d|fällig|zur Zahlung)"#))
                }
            }
        }
    }

    private static func date(_ page: TextLayout, height: CGFloat, partial: Bool, now: Date) -> String? {
        for label in ["Rechnungsdatum|Belegdatum|Ausstellungsdatum", "Datum"] {
            let hits = Set(page.values(label).compactMap { v -> String? in
                guard let text = v.first?.text, let m = text.range(of: "^\\s*" + datePattern, options: [.regularExpression, .caseInsensitive]),
                      !v.before.has(otherDate),
                      !(v.isBelow && (page.isItemTable(v) || page.rows[v.row].contains { $0.text.has("Buchung|Umsatz|Betrag|Soll|Haben") })) else { return nil }
                return iso(String(text[m]), now: now)
            })
            if !hits.isEmpty { return hits.count == 1 ? hits.first : nil }
        }
        let all = dates(page, now: now)
        // Briefkopf: „Musterstadt, den 6. März 2026“ oben auf Seite 1.
        let letter = Set(all.filter { !$0.forbidden && $0.cell.page == 0 && $0.cell.box.minY < height * 0.4
            && $0.cell.text.has(#"^\p{Lu}[\p{L} .()/-]{1,40},\s*(?:den\s+|am\s+)?"# + datePattern + "$") }.map(\.day))
        if !letter.isEmpty { return letter.count == 1 ? letter.first : nil }
        guard !partial, Set(all.map(\.day)).count == 1, all.allSatisfy({ !$0.forbidden }) else { return nil }
        return all.first?.day
    }

    // MARK: Absender

    private static let legalForm = #"(?<!\p{L})(?:(?:GmbH|AG|SE|UG(?:\s*\(haftungsbeschränkt\))?)\s*&\s*Co\.?\s*(?:KGaA|KG|OHG)|UG\s*\(haftungsbeschränkt\)|gGmbH|GmbH|mbH|KGaA|AG|KG|OHG|SE|UG|eG|e\.\s?V\.|e\.\s?K\.|Ltd\.?|Inc\.?|GbR)(?!\p{L})"#
    private static let customerMarker = #"^(?:An(?:\s*:|$)|Herrn?(?!\p{L})|Frau(?!\p{L})|Familie(?!\p{L})|z\.\s?Hd|Rechnungs(?:empfänger|adresse|anschrift)|Liefer(?:adresse|anschrift)|Empfänger|Kunde(?:\s*:|$)|Kundenanschrift|Auftraggeber|Besteller)"#

    /// Firmenname ohne Rechtsform und Anschrift, höchstens 40 Zeichen.
    private static func company(_ raw: String) -> String? {
        // Absenderzeilen „Firma GmbH · Straße · Ort“: nur das Stück mit der Rechtsform.
        let piece = raw.split { "·•|".contains($0) }.map(String.init).first { $0.range(of: legalForm, options: .regularExpression) != nil } ?? raw
        var name = piece.range(of: legalForm, options: .regularExpression).map { String(piece[..<$0.lowerBound]) } ?? piece
        if let colon = name.lastIndex(of: ":") { name = String(name[name.index(after: colon)...]) }
        name = name.trimmingCharacters(in: CharacterSet(charactersIn: " ,;-–&+."))
        if name.hasSuffix(" Deutschland") { name.removeLast(" Deutschland".count) }  // „Telekom Deutschland“ → „Telekom“
        let words = name.split(separator: " ")
        guard name.first.map({ $0.isUppercase || $0.isNumber }) == true, words.count <= 6 else { return nil }  // sonst Fließtext
        name = clean(name, max: 40).trimmingCharacters(in: CharacterSet(charactersIn: " ,;-–&+"))
        return name.isEmpty ? nil : name
    }

    private static func sender(_ lines: [TextLine], _ cells: [TextLine], height: CGFloat) -> String? {
        let payee = Invoice(lines: lines).recipient
        if payee.state == .ok, let name = company(payee.value) { return name }

        let first = cells.filter { $0.page == 0 }
        func sameColumn(_ a: TextLine, _ b: TextLine) -> Bool { a.box.maxX > b.box.minX && a.box.minX < b.box.maxX }
        /// Die Zeilen direkt unter `top`, ohne größeren Abstand.
        func block(under top: TextLine, max: Int) -> [TextLine] {
            var found: [TextLine] = [], last = top
            for c in first where found.count < max && c.box.midY > last.box.maxY && sameColumn(c, top) {
                guard c.box.minY - last.box.maxY < last.box.height * 1.8 else { break }
                found.append(c)
                last = c
            }
            return found
        }
        let customer = first.filter { $0.text.has(customerMarker) }.flatMap { [$0] + block(under: $0, max: 5) }
        var names: [String] = []
        for c in first where c.box.minY < height * 0.35 || c.box.minY > height * 0.8 {
            guard c.text.range(of: legalForm, options: .regularExpression) != nil, !customer.contains(c) else { continue }
            // Anschriftfeld ohne Anrede: Firma, darunter Straße und Ort, etwa 4–10 cm unter der Oberkante.
            if c.box.minY > height * 0.13, c.box.minY < height * 0.35, block(under: c, max: 3).contains(where: { $0.text.has(#"^(?:D-)?\d{5}\s+\p{L}"#) }) { continue }
            if let n = company(c.text) { names.append(n) }
        }
        // Dieselbe Firma mit Zusatz zählt einmal; die Hausbank in der Fußzeile ist nicht der Absender.
        var distinct: [String] = []
        for n in names.sorted(by: { $0.count < $1.count }) where !distinct.contains(where: { n.lowercased().hasPrefix($0.lowercased()) }) { distinct.append(n) }
        if distinct.count > 1 { distinct.removeAll { $0.has("bank|sparkasse") } }
        return distinct.count == 1 ? distinct[0] : nil
    }

    // MARK: Art

    /// Nach Vorrang.
    private static let kinds: [(pattern: String, name: String)] = [
        (#"(?:(?:\d\.|Letzte)\s*)?(?:Mahnung|Zahlungserinnerung)"#, "Mahnung"), ("Gutschrift", "Gutschrift"),
        ("Stornorechnung", "Stornorechnung"), (#"(?:Ihre\s+)?(?:\p{L}+-|\p{L}+(?=rechnung))?Rechnung"#, "Rechnung"),
        ("Angebot", "Angebot"), ("Auftragsbestätigung", "Auftragsbestätigung"), ("Lieferschein", "Lieferschein"),
        ("(?:Quittung|Kassenbon|Kassenbeleg)", "Quittung"), ("Kontoauszug", "Kontoauszug"), (#"\p{L}*vertrag"#, "Vertrag"),
        ("Kündigung", "Kündigung"), (#"\p{L}*bescheid"#, "Bescheid"),
    ]

    private static func kind(_ cells: [TextLine], height: CGFloat) -> String? {
        let titles = cells.filter { $0.page == 0 && $0.box.minY < height * 0.5 && $0.text.split(separator: " ").count <= 8 }
        if let k = kinds.first(where: { k in titles.contains { $0.text.has("^" + k.pattern + #"(?!\p{L})"#) } }) { return k.name }
        return cells.contains { $0.text.has(#"Rechnungs(?:-?\s?(?:nummer|nr)|betrag|datum)|Rechnung\s?Nr"#) } ? "Rechnung" : nil
    }
}
