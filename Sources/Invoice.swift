import Foundation

/// Ein Stück erkannter Text (Zeile oder Spalte einer Zeile); `box` in Punkten oder Pixeln, Ursprung oben links.
struct TextLine: Equatable, Sendable {
    var text: String
    var confidence: Float = 1
    var box: CGRect
    var page = 0
}

/// Bezahldaten einer Rechnung. Reine Logik: Was nicht eindeutig dasteht, ist unsicher oder fehlt; geraten wird nie.
struct Invoice: Equatable, Sendable {
    enum State: Equatable, Sendable { case ok, uncertain(String), missing }
    struct Field: Equatable, Sendable {
        var value = "", state = State.missing
        var candidates: [String] = []  // mehrere Funde zur Auswahl
        var fromCode = false  // aus dem Bezahl-Code der Rechnung
    }
    enum Warning: Equatable, Sendable {
        case directDebit, paid, creditNote
        var text: String {
            switch self {
            case .directDebit: "Laut Rechnung wird der Betrag abgebucht. Wahrscheinlich ist nichts zu überweisen."
            case .paid: "Die Rechnung ist laut Text schon bezahlt. Wahrscheinlich ist nichts zu überweisen."
            case .creditNote: "Das sieht nach einer Gutschrift aus. Wahrscheinlich ist nichts zu überweisen."
            }
        }
    }

    var recipient = Field(), iban = Field(), bic = Field(), amount = Field(), purpose = Field()
    var warning: Warning?
    var note: String?  // zum Bezahl-Code der Rechnung

    init(lines: [TextLine], codes: [String] = []) {
        let page = TextLayout(lines)
        let text = page.rows.map { $0.map(\.text).joined(separator: " ") }.joined(separator: " ")
        warning = Self.warning(in: text)
        iban = Self.resolve(Self.ibans(page), many: "mehrere IBANs gefunden")
        bic = Self.resolve(Self.bics(page), many: "mehrere BICs gefunden")
        recipient = Self.resolve(Self.recipients(page), many: "mehrere Empfänger gefunden")
        amount = Self.resolveAmount(Self.amounts(page, hasEuro: text.has(Amount.euroPattern)))
        purpose = Self.resolve(Self.purposes(page), many: "mehrere Angaben gefunden")
        if amount.state == .ok, page.values(Self.amountLabels[0]).isEmpty, text.has("Anzahlung|Abschlagszahlung|Teilzahlung|bereits gezahlt|Guthaben") {
            amount.state = .uncertain("Anzahlung oder Guthaben erwähnt")
        }
        use(codes)
        if warning == .directDebit {
            for f in [\Invoice.iban, \.recipient] where self[keyPath: f].state == .ok {
                self[keyPath: f].state = .uncertain("kann bei einer Abbuchung dein eigenes Konto sein")
            }
        }
    }

    /// Für den Vorschlag: gültige IBAN und ein Wort, das nach Rechnung oder Zahlung klingt.
    static func isInvoice(_ text: String) -> Bool {
        text.has("rechnung|zahlungsempf|überweis|zahlbar|zu zahlen|zahlbetrag|gesamtbetrag|verwendungszweck|fällig|mahnung") && !IBAN.find(in: text).isEmpty
    }

    // MARK: Funde

    /// `doubt`: Grund zum Prüfen; `rank`: kleiner ist verlässlicher.
    private struct Hit { var value: String, doubt: String?, rank = 0 }
    private static let blurry = "schlecht lesbar"

    /// Nur der beste Rang zählt. Verschiedene Werte: Feld bleibt leer, die Funde stehen zur Auswahl.
    private static func resolve(_ hits: [Hit], many: String) -> Field {
        guard let rank = hits.map(\.rank).min() else { return Field() }
        var best: [Hit] = []
        for h in hits where h.rank == rank {
            if let i = best.firstIndex(where: { same($0.value, h.value) }) {
                if h.doubt == nil { best[i].doubt = nil }
            } else { best.append(h) }
        }
        if best.count > 1 {
            let values = best.map(\.value).filter { !$0.isEmpty }
            return values.count == 1 ? Field(value: values[0], state: .uncertain(many)) : Field(state: .uncertain(many), candidates: values)
        }
        return Field(value: best[0].value, state: best[0].doubt.map(State.uncertain) ?? .ok)
    }

    private static func resolveAmount(_ hits: [Hit]) -> Field {
        let many = "mehrere Beträge gefunden"
        var f = resolve(hits, many: many)
        // „Zu zahlen“ geht vor, ein abweichender Rechnungsbetrag (Anzahlung?) wird aber genannt.
        guard f.state == .ok, hits.contains(where: { $0.rank == 0 }) else { return f }
        let others = hits.filter { $0.rank == 1 && !$0.value.isEmpty && $0.value != f.value }.map(\.value)
        if !others.isEmpty {
            f.candidates = [f.value] + others.unique
            f.state = .uncertain(many)
        }
        return f
    }

    private static func same(_ a: String, _ b: String) -> Bool { IBAN.normalize(a).lowercased() == IBAN.normalize(b).lowercased() }

    private static func ibans(_ page: TextLayout) -> [Hit] {
        var hits: [Hit] = []
        for (r, row) in page.rows.enumerated() {
            let line = row.map(\.text).joined(separator: "\t")
            let own = line.has(#"ihre?m?\s+(iban|konto|bankverbindung)"#) ? "kann dein eigenes Konto sein" : nil
            let blur = row.contains { $0.confidence < TextLayout.sure } ? blurry : nil
            let valid = IBAN.find(in: line)
            hits += valid.map { Hit(value: IBAN.grouped($0), doubt: own ?? blur) }
            // Beschriftet, aber ungültig: genau so zeigen, wie sie gelesen wurde.
            guard valid.isEmpty else { continue }
            for v in page.values(#"IBAN"#, row: r) {
                guard let cell = v.first, IBAN.find(in: cell.text).isEmpty,
                      let m = cell.text.range(of: #"^[A-Z0-9]{2,}(?: ?(?!BIC|SWIFT)[A-Z0-9]+)*"#, options: [.regularExpression, .caseInsensitive]) else { continue }
                let read = String(cell.text[m])
                if read.filter(\.isNumber).count >= 8 { hits.append(Hit(value: read, doubt: "ungültige IBAN", rank: 1)) }
            }
        }
        if hits.contains(where: { $0.rank == 1 }) {
            for i in hits.indices where hits[i].rank == 0 { hits[i].doubt = hits[i].doubt ?? "eine weitere IBAN ist ungültig" }
        }
        return hits
    }

    private static func bics(_ page: TextLayout) -> [Hit] {
        page.values(#"BIC|SWIFT(?:-Code)?"#).compactMap { v in
            guard let c = v.first, let m = c.text.range(of: #"^[A-Z]{6}[A-Z0-9]{2}(?:[A-Z0-9]{3})?(?![A-Z0-9])"#, options: .regularExpression) else { return nil }
            return Hit(value: String(c.text[m]), doubt: c.confidence < TextLayout.sure ? blurry : nil)
        }
    }

    private static let recipientLabel = #"Kontoinhaber(?:in)?|Zahlungsempf[äa]nger(?:in)?|Beg[üu]nstigter?|Empf[äa]nger(?:in)?"#

    private static func recipients(_ page: TextLayout) -> [Hit] {
        let bank = page.rows.joined().filter { $0.text.has(#"(?<!\p{L})IBAN(?!\p{L})"#) }
        return page.values(recipientLabel).compactMap { v in
            guard let c = v.first else { return nil }
            // Bankdaten in derselben Zeile abschneiden.
            let cut = c.text.range(of: #"\s*[,;|/]?\s*(?:(?<!\p{L})(?:IBAN|BIC|SWIFT|BLZ)(?!\p{L})|(?<!\p{L})(?:Bank|Kreditinstitut|Konto\p{L}*|Verwendungszweck|Betrag)\s*:).*$"#,
                                   options: [.regularExpression, .caseInsensitive])
            let name = Payment.line(cut.map { String(c.text[..<$0.lowerBound]) } ?? c.text)
            guard name.filter(\.isLetter).count >= 2, !name.has(recipientLabel), Amount.tokens(in: name).allSatisfy({ !$0.hasEuro }) else { return nil }
            // „Empfänger“ allein steht auch über der Kundenanschrift; neben der IBAN ist es der Zahlungsempfänger.
            let vague = v.label.lowercased().hasPrefix("empf") && !bank.contains { $0.page == c.page && abs($0.box.midY - v.column.midY) < 5 * v.column.height }
            return Hit(value: name, doubt: vague ? "kann auch der Rechnungsempfänger sein" : c.confidence < TextLayout.sure ? blurry : nil,
                       rank: v.label.lowercased().hasPrefix("empf") ? 1 : 0)
        }
    }

    /// Nach Vorrang: was zu zahlen ist, die Gesamtsumme, zuletzt nur „Brutto“.
    private static let amountLabels = [
        #"(?:noch )?zu zahlen(?:der Betrag)?|zu überweisen(?:der Betrag)?|Zahlbetrag|(?:offener )?Restbetrag|offener Betrag"#,
        #"Rechnungsbetrag|Gesamtbetrag|Endbetrag|Gesamtsumme|Rechnungssumme|Bruttobetrag"#,
        #"Brutto(?:summe)?(?!-?\p{L})"#,
    ]

    private static func amounts(_ page: TextLayout, hasEuro: Bool) -> [Hit] {
        amountLabels.enumerated().flatMap { rank, label in
            page.values(label).flatMap { v -> [Hit] in
                // Steuer, Netto, Skonto: Der Betrag daneben ist ein anderer.
                let context = v.before + " " + (v.sameCell ? v.first?.text ?? "" : "")
                if v.before.has(#"(?<!\p{L})(?:MwSt|USt|\p{L}*steuer)"#) || context.has(#"netto|zwischensumme|skonto|enth[aä]lt|davon|darin|zzgl|ohne (?:mwst|ust|\p{L}*steuer)"#) { return [] }
                if v.isBelow, page.isItemTable(v) { return [] }
                let foreignLabel = (v.before + v.unit).has(Amount.foreignPattern)
                var hits: [Hit] = []
                for c in v.cells {
                    for t in Amount.tokens(in: c.text) {
                        let alone = c.text.trimmingCharacters(in: .whitespaces).count == c.text[t.range].trimmingCharacters(in: .whitespaces).count
                        guard t.hasEuro || t.foreign || t.hasCents || alone else { continue }  // „innerhalb von 14 Tagen“
                        if t.foreign || foreignLabel { hits.append(Hit(value: "", doubt: "Betrag nicht in Euro", rank: rank)); continue }
                        switch t.parsed {
                        case .ambiguous: hits.append(Hit(value: "", doubt: "„\(t.raw)“ ist nicht eindeutig", rank: rank))
                        case .invalid: hits.append(Hit(value: "", doubt: "„\(c.text[t.range].trimmingCharacters(in: .whitespaces))“ ist kein Betrag zum Überweisen", rank: rank))
                        case .value(let d):
                            let doubt = !hasEuro ? "keine Währung gefunden" : !t.hasCents && !t.hasEuro ? "Betrag ohne Cent und Währung"
                                : c.confidence < TextLayout.sure ? blurry : nil
                            hits.append(Hit(value: Amount.display(d), doubt: doubt, rank: rank))
                        }
                    }
                }
                return hits
            }
        }
    }

    private static func purposes(_ page: TextLayout) -> [Hit] {
        let own = page.values(#"Verwendungszweck|Zahlungsreferenz"#).compactMap { v -> Hit? in
            guard let c = v.first else { return nil }
            let text = Payment.line(c.text)
            // „bitte Rechnungsnummer angeben“ ist eine Anweisung, kein Wert.
            if text.isEmpty || !text.contains(where: \.isNumber) && text.has("nummer|-nr|angeben|angabe") { return nil }
            return Hit(value: text, doubt: c.confidence < TextLayout.sure ? blurry : nil)
        }
        let numbers = page.values(#"Rechnungs?\s?-?\s?(?:Nummer|Nr\.?|No\.?)(?!\p{L})"#).compactMap { v -> Hit? in
            guard let c = v.first, let m = c.text.range(of: #"^[\p{L}0-9][\p{L}0-9/._-]*"#, options: .regularExpression) else { return nil }
            let number = c.text[m].trimmingCharacters(in: CharacterSet(charactersIn: "."))
            return number.contains(where: \.isNumber) ? Hit(value: number, doubt: "nur die Rechnungsnummer gefunden", rank: 1) : nil
        }
        return own + numbers
    }

    private static func warning(in text: String) -> Warning? {
        if text.has(#"abgebucht|abbuchen|SEPA-?\s?Lastschrift|Lastschriftverfahren|per Lastschrift|Lastschrifteinzug"#) { return .directDebit }
        if text.has(#"(?<!\p{L})Gutschrift(?!\p{L})"#) { return .creditNote }
        for m in text.all("dankend erhalten|bereits (?:bezahlt|beglichen)") {
            let sentence = text[..<m.lowerBound].split(separator: ".", omittingEmptySubsequences: false).last ?? ""
            if !String(sentence).has("falls|sollte|wenn") { return .paid }
        }
        return nil
    }

    // MARK: Bezahl-Code auf der Rechnung

    /// Seine Werte gehen vor. Steht im Text etwas anderes, ist das Feld unsicher.
    private mutating func use(_ codes: [String]) {
        let own = codes.filter { $0.hasPrefix("BCD") }.unique
        guard let code = own.first else { return }
        guard own.count == 1 else { return doubtAll("Mehrere Bezahl-Codes auf der Rechnung, keiner wurde übernommen.") }
        guard let (p, doubt) = Payment.parse(code) else {
            note = "Der Bezahl-Code auf der Rechnung ist ungültig und wurde nicht übernommen."
            return
        }
        note = "Werte aus dem Bezahl-Code der Rechnung übernommen."
        func merge(_ f: inout Field, _ value: String, labelled: Bool = true) {
            guard !value.isEmpty else {
                if f.state == .ok { f.state = .uncertain("steht nicht im Bezahl-Code der Rechnung") }
                return
            }
            let printed = labelled ? (f.candidates + [f.value]).filter { !$0.isEmpty }.unique : []
            let clash = !printed.isEmpty && !printed.contains { Self.same($0, value) }
            f = Field(value: value, state: clash ? .uncertain("Text und Bezahl-Code der Rechnung widersprechen sich") : doubt.map(State.uncertain) ?? .ok,
                      candidates: clash ? [value] + printed : [], fromCode: true)
        }
        merge(&recipient, p.recipient)
        merge(&iban, IBAN.grouped(p.iban))
        if !p.bic.isEmpty { merge(&bic, p.bic) }
        merge(&amount, p.amount.map(Amount.display) ?? "")
        // Die bloße Rechnungsnummer widerspricht einem ausführlicheren Zweck nicht.
        merge(&purpose, p.purpose, labelled: purpose.state != .uncertain("nur die Rechnungsnummer gefunden"))
    }

    private mutating func doubtAll(_ why: String) {
        note = why
        for f in [\Invoice.recipient, \.iban, \.amount, \.purpose] where self[keyPath: f].state == .ok {
            self[keyPath: f].state = .uncertain("mehrere Bezahl-Codes auf der Rechnung")
        }
    }
}

// MARK: - Anordnung

/// Textstücke als Zeilen von Spalten, dazu die Suche „Beschriftung → Wert“.
struct TextLayout {
    /// Vision stuft `.accurate` grob ein (0,3 / 0,5 / 1): Alles unter „sicher“ gilt als schlecht lesbar.
    static let sure: Float = 0.8
    private static let anyLabel = #"^(?:IBAN|BIC|SWIFT|BLZ|Bank|Kreditinstitut|Konto\p{L}*|Zahlungs\p{L}+|Empf[äa]nger|Beg[üu]nstigte\p{L}*|Rechnungs?(?:-?\s?\p{L}+)?\.?|Rechnung\s?Nr\.?|Verwendungszweck|Datum|\p{L}+datum|Kunden\p{L}*(?:-?Nr)?\.?|Kunde|Steuer\p{L}*|USt\p{L}*(?:-\p{L}+)?\.?|Netto\p{L}*|Brutto\p{L}*|MwSt\.?|Gesamt\p{L}*|Endbetrag|Zahlbetrag|Zwischensumme|Betrag|Zu zahlen|Fällig\p{L}*(?: am)?|Liefer\p{L}+|Leistungs\p{L}+|Seite|Telefon|E-?Mail)\s*(?::.*)?$"#

    let rows: [[TextLine]]

    init(_ lines: [TextLine]) {
        var rows: [[TextLine]] = []
        for var l in lines.sorted(by: { ($0.page, $0.box.midY) < ($1.page, $1.box.midY) }) {
            l.text = Amount.clean(l.text.precomposedStringWithCanonicalMapping)
            guard !l.text.isEmpty else { continue }
            if let last = rows.last, last[0].page == l.page,
               abs(l.box.midY - last.map(\.box.midY).reduce(0, +) / CGFloat(last.count)) < min(l.box.height, last[0].box.height) / 2 {
                rows[rows.count - 1].append(l)
            } else { rows.append([l]) }
        }
        self.rows = rows.map { $0.sorted { $0.box.minX < $1.box.minX } }
    }

    struct Value {
        let label: String, before: String, unit: String  // Text vor der Beschriftung; Klammer dahinter („(CHF)“)
        let cells: [TextLine]  // Wert, bei Beträgen auch weitere Spalten rechts
        let row: Int, column: CGRect, valueRow: Int, sameCell: Bool
        var first: TextLine? { cells.first }
        var isBelow: Bool { valueRow != row }
    }

    /// Alle Stellen mit dieser Beschriftung: Wert dahinter, sonst rechts daneben, sonst direkt darunter.
    func values(_ label: String, row only: Int? = nil) -> [Value] {
        (only.map { [$0] } ?? Array(rows.indices)).flatMap { r in
            rows[r].indices.flatMap { i -> [Value] in
                let cell = rows[r][i], t = cell.text
                return t.all(#"(?<!\p{L}|\p{L}-)(?:"# + label + #")(?!\p{L})"#).compactMap { m in
                    var rest = String(t[m.upperBound...]), unit = ""
                    if let p = rest.range(of: #"^\s*\([^)]*\)"#, options: .regularExpression) { unit = String(rest[p]); rest.removeSubrange(p) }
                    let colon = rest.has(#"^\s*[:=]"#)
                    if let p = rest.range(of: #"^(?:[\s:=.]|[-–]\s)+"#, options: .regularExpression) { rest.removeSubrange(p) }
                    func value(_ cells: [TextLine], _ row: Int, same: Bool = false) -> Value {
                        Value(label: String(t[m]), before: String(t[..<m.lowerBound]), unit: unit, cells: cells, row: r, column: cell.box, valueRow: row, sameCell: same)
                    }
                    let right = Array(rows[r][(i + 1)...].prefix { !$0.text.has(Self.anyLabel) })
                    if !rest.isEmpty {
                        // Ohne Doppelpunkt nur, was wie ein Wert beginnt („Der Empfänger bezahlt …“ ist Fließtext).
                        let starts = rest.first.map { $0.isUppercase || !$0.isLetter } ?? false
                        guard !rest.has(Self.anyLabel) else { return nil }
                        var own = cell
                        own.text = rest
                        if colon || starts || !Amount.tokens(in: rest).isEmpty { return value([own] + right, r, same: true) }
                        // „Zu zahlen bis 14.01.2026 | 119,00 €“
                        return right.contains { !Amount.tokens(in: $0.text).isEmpty } ? value(right, r) : nil
                    }
                    if !right.isEmpty { return value(right, r) }
                    for below in rows.indices[(r + 1)...] {
                        guard let b = rows[below].first(where: { $0.box.maxX > cell.box.minX && $0.box.minX < cell.box.maxX }) else {
                            if rows[below][0].box.minY - cell.box.maxY < cell.box.height * 2 { continue }
                            return nil
                        }
                        guard b.page == cell.page, b.box.minY - cell.box.maxY < cell.box.height * 2, !b.text.has(Self.anyLabel) else { return nil }
                        return value([b], below)
                    }
                    return nil
                }
            }
        }
    }

    /// Steht der Wert unter einer Spaltenüberschrift einer Postenliste (weitere Beträge darunter oder typische Spalten)?
    func isItemTable(_ v: Value) -> Bool {
        if rows[v.row].contains(where: { $0.text.has(#"^(?:Pos\b|Position|Menge|Anzahl|Artikel|Einzelpreis|E-?Preis|Bezeichnung|Beschreibung|Leistung|Produkt)"#) }) { return true }
        guard let next = rows[(v.valueRow + 1)...].first(where: { row in row.contains { $0.box.maxX > v.column.minX && $0.box.minX < v.column.maxX } }),
              next[0].page == rows[v.row][0].page else { return false }
        return next.contains { $0.box.maxX > v.column.minX && $0.box.minX < v.column.maxX && Amount.tokens(in: $0.text).contains { $0.hasCents || $0.hasEuro } }
    }
}

extension String {
    func has(_ pattern: String) -> Bool { range(of: pattern, options: [.regularExpression, .caseInsensitive]) != nil }

    func all(_ pattern: String) -> [Range<String.Index>] {
        var found: [Range<String.Index>] = [], from = startIndex
        while from < endIndex, let r = range(of: pattern, options: [.regularExpression, .caseInsensitive], range: from..<endIndex), !r.isEmpty {
            found.append(r)
            from = r.upperBound
        }
        return found
    }
}

private extension Array where Element: Hashable {
    /// Ohne Doppelte, Reihenfolge bleibt.
    var unique: [Element] { var seen = Set<Element>(); return filter { seen.insert($0).inserted } }
}
