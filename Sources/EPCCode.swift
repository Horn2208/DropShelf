import CoreImage.CIFilterBuiltins
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Bezahl-Code nach EPC069-12 v3.1 (19.03.2024): IBAN, Betrag, Payload und QR-Bild. Reine Logik, kein Dateizugriff, kein Protokoll.
enum IBAN {
    enum Problem: Error, Equatable { case empty, format, country(String), length(Int), checksum }

    /// Länge je SEPA-Land (Wikipedia „International Bank Account Number“ und „Single Euro Payments Area“: 41 Länder, dazu Gibraltar).
    /// Kanalinseln und Isle of Man nutzen GB, die französischen Gebiete FR.
    private static let lengths = [
        "AD": 24, "AL": 28, "AT": 20, "BE": 16, "BG": 22, "CH": 21, "CY": 28, "CZ": 24, "DE": 22, "DK": 18, "EE": 20, "ES": 24, "FI": 18, "FR": 27,
        "GB": 22, "GI": 23, "GR": 27, "HR": 21, "HU": 28, "IE": 22, "IS": 26, "IT": 27, "LI": 21, "LT": 20, "LU": 20, "LV": 21, "MC": 27, "MD": 24,
        "ME": 22, "MK": 19, "MT": 31, "NL": 18, "NO": 15, "PL": 28, "PT": 25, "RO": 24, "RS": 22, "SE": 24, "SI": 19, "SK": 24, "SM": 27, "VA": 22,
    ]
    /// SEPA, aber nicht im EWR: Der Code braucht den BIC.
    private static let outsideEEA: Set<String> = ["AD", "AL", "CH", "GB", "GI", "MC", "MD", "ME", "MK", "RS", "SM", "VA"]
    /// Länder, deren Kontonummer nur aus Ziffern besteht.
    private static let numeric: Set<String> = ["AT", "BE", "CZ", "DE", "DK", "EE", "ES", "FI", "HR", "HU", "IS", "LT", "ME", "NO", "PL", "PT", "RS", "SE", "SI", "SK"]

    /// Ohne Leerraum, groß (nur ASCII: „ı“ würde sonst still zu „I“).
    static func normalize(_ s: String) -> String {
        String(s.filter { !$0.isWhitespace }.map { $0.isASCII ? Character($0.uppercased()) : $0 })
    }

    static func grouped(_ s: String) -> String {
        let c = Array(normalize(s))
        return stride(from: 0, to: c.count, by: 4).map { String(c[$0..<min($0 + 4, c.count)]) }.joined(separator: " ")
    }

    static func needsBIC(_ s: String) -> Bool { outsideEEA.contains(String(normalize(s).prefix(2))) }

    /// nil: gültig und im SEPA-Raum. Verbessert nie etwas (O/0, I/1 …).
    static func check(_ s: String) -> Problem? {
        let iban = normalize(s)
        if iban.isEmpty { return .empty }
        guard iban.wholeMatch(of: /[A-Z]{2}[0-9]{2}[A-Z0-9]{1,30}/) != nil else { return .format }
        let country = String(iban.prefix(2))
        guard let length = lengths[country] else { return .country(country) }
        guard iban.count == length else { return .length(length) }
        if numeric.contains(country), !iban.dropFirst(4).allSatisfy(\.isNumber) { return .format }
        guard (2...98).contains(Int(iban.dropFirst(2).prefix(2)) ?? 0) else { return .checksum }  // andere Prüfziffern werden nie vergeben
        // Ziffer für Ziffer, Buchstaben als 10…35: bleibt immer kleiner als 97 · 100 + 35.
        let rest = (iban.dropFirst(4) + iban.prefix(4)).reduce(0) { r, c in
            let v = Int(String(c), radix: 36) ?? 0
            return (r * (v > 9 ? 100 : 10) + v) % 97
        }
        return rest == 1 ? nil : .checksum
    }

    /// Alle gültigen IBANs im Text, auch durch Leerraum zerteilte; ohne Doppelte, normalisiert.
    static func find(in text: String) -> [String] {
        let c = Array(text)
        func alnum(_ x: Character) -> Bool { x.isLetter || x.isNumber }
        var found: [String] = [], i = 0
        while i + 1 < c.count {
            defer { i += 1 }
            guard i == 0 || !alnum(c[i - 1]), let length = lengths[normalize(String(c[i...i + 1]))] else { continue }
            var iban = "", j = i
            while j < c.count, iban.count < length, alnum(c[j]) || c[j].isWhitespace {
                if !c[j].isWhitespace { iban.append(c[j]) }
                j += 1
            }
            guard j == c.count || !alnum(c[j]), check(iban) == nil else { continue }
            iban = normalize(iban)
            if !found.contains(iban) { found.append(iban) }
            i = j - 1
        }
        return found
    }
}

enum BIC {
    static func isValid(_ s: String) -> Bool { IBAN.normalize(s).wholeMatch(of: /[A-Z]{6}[A-Z0-9]{2}([A-Z0-9]{3})?/) != nil }
}

/// Eurobeträge, unabhängig von der Spracheinstellung, nie über `Double`.
enum Amount {
    enum Parsed: Equatable { case value(Decimal), ambiguous, invalid }
    /// Fund im Text. `parsed` ist `.invalid` bei Minus, fremder Währung oder unsinniger Gruppierung.
    struct Token { let raw: String, parsed: Parsed, hasEuro: Bool, foreign: Bool, hasCents: Bool, range: Range<String.Index> }

    static let foreignPattern = #"[$£¥]|(?<!\p{L})(?:CHF|USD|GBP|PLN|CZK|SEK|DKK|NOK|HUF|RON|Fr\.)(?!\p{L})"#
    static let euroPattern = #"€|(?<!\p{L})EURO?(?!\p{L})"#
    private static let regex: NSRegularExpression = {
        let currency = #"(€|(?<!\p{L})EURO?|[$£¥]|(?<!\p{L})(?:CHF|USD|GBP|PLN|CZK|SEK|DKK|NOK|HUF|RON|Fr\.))?"#
        let after = #"(€|EURO?(?!\p{L})|[$£¥]|(?:CHF|USD|GBP|PLN|CZK|SEK|DKK|NOK|HUF|RON|Fr\.)(?!\p{L}))?"#
        let number = #"(?<![0-9.,])([0-9]{1,3}(?:[ .,'’][0-9]{3})+(?:[.,][0-9]{1,2})?|[0-9]+(?:[.,][0-9]{1,2})?)(?![0-9]|[.,'’][0-9]|\s?%)"#
        return try! NSRegularExpression(pattern: #"([-−–]?)\s?"# + currency + #"\s?([-−–]?)\s?"# + number + #"\s?"# + after + "([-−–]?)", options: .caseInsensitive)
    }()

    static func tokens(in text: String) -> [Token] {
        let ns = text as NSString
        return regex.matches(in: text, range: NSRange(location: 0, length: ns.length)).compactMap { m in
            func group(_ i: Int) -> String { m.range(at: i).location == NSNotFound ? "" : ns.substring(with: m.range(at: i)) }
            guard let range = Range(m.range, in: text) else { return nil }
            let marks = [group(2), group(5)].filter { !$0.isEmpty }
            let euro = marks.contains { $0 == "€" || $0.lowercased().hasPrefix("eur") }
            let foreign = marks.contains { $0 != "€" && !$0.lowercased().hasPrefix("eur") }
            let negative = [1, 3, 6].contains { !group($0).isEmpty }
            let raw = group(4)
            return Token(raw: raw, parsed: negative || foreign ? .invalid : value(raw, euro: euro), hasEuro: euro, foreign: foreign,
                         hasCents: raw.range(of: "[.,][0-9]{2}$", options: .regularExpression) != nil, range: range)
        }
    }

    /// Der ganze Text ist genau ein Betrag. „1.234“ ohne Euro und „1,234“ überhaupt sind mehrdeutig.
    static func parse(_ s: String) -> Parsed {
        let t = clean(s), found = tokens(in: t)
        return found.count == 1 && found[0].range == t.startIndex..<t.endIndex ? found[0].parsed : .invalid
    }

    /// Alle Leerzeichenarten zu einem einfachen.
    static func clean(_ s: String) -> String { s.split(whereSeparator: \.isWhitespace).joined(separator: " ") }

    private static func value(_ raw: String, euro: Bool) -> Parsed {
        let parts = raw.split { !$0.isNumber }.map(String.init), seps = raw.filter { !$0.isNumber }.map { $0 == "’" ? "'" : $0 }
        guard let last = parts.last, let first = parts.first else { return .invalid }
        let cents = !seps.isEmpty && last.count < 3 ? last : nil
        let grouping = cents == nil ? seps[...] : seps.dropLast()
        guard Set(grouping).count <= 1, cents == nil || grouping.first != seps.last,
              grouping.isEmpty || !first.hasPrefix("0") else { return .invalid }
        // Eine einzelne Dreiergruppe ohne Cent: nur „1.234 €“ ist eindeutig Tausend.
        if cents == nil, grouping.count == 1, !(euro && grouping.first != ",") { return .ambiguous }
        let digits = (cents == nil ? parts : parts.dropLast()).joined()
        guard digits.count <= 12, let d = Decimal(string: digits + "." + (cents ?? "0"), locale: Locale(identifier: "en_US_POSIX")), epc(d) != nil
        else { return .invalid }
        return .value(d)
    }

    /// Ganze Cent; nil außerhalb 0,01 … 999.999.999,99 oder bei mehr als zwei Nachkommastellen.
    private static func cents(_ d: Decimal) -> Int? {
        var x = d * 100, whole = Decimal()
        NSDecimalRound(&whole, &x, 0, .plain)
        guard whole == x, x >= 1, x <= 99_999_999_999 else { return nil }
        return Int(whole.description)
    }

    /// „1.234,56“
    static func display(_ d: Decimal) -> String {
        guard let c = cents(d) else { return "" }
        var euros = String(c / 100), i = euros.count - 3
        while i > 0 { euros.insert(".", at: euros.index(euros.startIndex, offsetBy: i)); i -= 3 }
        return euros + "," + String(format: "%02d", c % 100)
    }

    /// „EUR1234.56“
    static func epc(_ d: Decimal) -> String? { cents(d).map { "EUR\($0 / 100)." + String(format: "%02d", $0 % 100) } }
}

enum EPCError: LocalizedError, Equatable {
    case recipientMissing, recipientTooLong(Int), iban(IBAN.Problem), bicMissing, bicInvalid, amount, purposeTooLong(Int), tooLarge(Int)

    var errorDescription: String? {
        switch self {
        case .recipientMissing: "Der Empfänger fehlt."
        case .recipientTooLong(let n): "Der Empfänger ist zu lang (\(n) von höchstens \(Payment.maxRecipient) Zeichen)."
        case .iban(.empty): "Die IBAN fehlt."
        case .iban(.format): "Die IBAN enthält ungültige Zeichen oder ist unvollständig."
        case .iban(.country(let c)): "Das Land \(c) der IBAN gehört nicht zum SEPA-Raum."
        case .iban(.length(let n)): "Die IBAN hat die falsche Länge (für dieses Land sind es \(n) Zeichen)."
        case .iban(.checksum): "Die Prüfsumme der IBAN ist ungültig."
        case .bicMissing: "Für Länder außerhalb des EWR fehlt der BIC."
        case .bicInvalid: "Der BIC ist ungültig (8 oder 11 Zeichen)."
        case .amount: "Der Betrag ist ungültig (0,01 bis 999.999.999,99 Euro)."
        case .purposeTooLong(let n): "Der Verwendungszweck ist zu lang (\(n) von höchstens \(Payment.maxPurpose) Zeichen)."
        case .tooLarge(let n): "Empfänger und Verwendungszweck sind zusammen zu lang (\(n) von höchstens \(Payment.maxBytes) Byte). Bitte den Verwendungszweck kürzen."
        }
    }
}

/// Inhalt eines Bezahl-Codes. `payload()` ist die einzige Stelle, die ihn baut, und prüft dabei alles.
struct Payment: Equatable, Sendable {
    static let maxRecipient = 70, maxPurpose = 140, maxBytes = 331
    var recipient = "", iban = "", bic = "", amount: Decimal?, purpose = ""

    /// Eine Zeile je Feld: Umbrüche und Steuerzeichen werden Leerzeichen, unsichtbare Formatzeichen (z. B. Schreibrichtung) entfallen.
    static func line(_ s: String) -> String {
        var out = String.UnicodeScalarView()
        for u in s.precomposedStringWithCanonicalMapping.unicodeScalars where u.properties.generalCategory != .format {
            out.append(u.properties.generalCategory == .control ? " " : u)
        }
        return Amount.clean(String(out))
    }

    func payload() throws(EPCError) -> String {
        let name = Self.line(recipient), text = Self.line(purpose), code = IBAN.normalize(iban)
        guard !name.isEmpty else { throw .recipientMissing }
        guard name.unicodeScalars.count <= Self.maxRecipient else { throw .recipientTooLong(name.unicodeScalars.count) }
        if let p = IBAN.check(code) { throw .iban(p) }
        var bank = ""  // im EWR leer
        if IBAN.needsBIC(code) {
            bank = IBAN.normalize(bic)
            guard !bank.isEmpty else { throw .bicMissing }
            guard BIC.isValid(bank) else { throw .bicInvalid }
        }
        var euro = ""
        if let amount {
            guard let e = Amount.epc(amount) else { throw .amount }
            euro = e
        }
        guard text.unicodeScalars.count <= Self.maxPurpose else { throw .purposeTooLong(text.unicodeScalars.count) }
        // Reihenfolge nach Abschnitt 2.2; hinter dem Betrag: Zweckcode, strukturierte Referenz, freier Text (Hinweis an den Zahler entfällt).
        var fields = ["BCD", "002", "1", "SCT", bank, name, code, euro, "", "", text]
        while fields.last == "" { fields.removeLast() }  // nach dem letzten gefüllten Feld folgt kein Trenner
        let s = fields.joined(separator: "\n")
        guard s.utf8.count <= Self.maxBytes else { throw .tooLarge(s.utf8.count) }
        return s
    }

    /// Liest einen vorhandenen Bezahl-Code nach denselben Regeln; nil: keiner oder ungültig. `doubt`: Grund, ihn zu prüfen.
    static func parse(_ payload: String) -> (payment: Payment, doubt: String?)? {
        var f = payload.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
        guard (7...12).contains(f.count), f[0] == "BCD", ["001", "002"].contains(f[1]), let set = Int(f[2]), (1...8).contains(set), f[3] == "SCT"
        else { return nil }
        f += Array(repeating: "", count: 12 - f.count)
        var amount: Decimal?
        if !f[7].isEmpty {
            guard f[7].wholeMatch(of: /EUR[0-9]{1,9}(\.[0-9]{1,2})?/) != nil,
                  let d = Decimal(string: String(f[7].dropFirst(3)), locale: Locale(identifier: "en_US_POSIX")) else { return nil }
            amount = d
        }
        let p = Payment(recipient: line(f[5]), iban: IBAN.normalize(f[6]), bic: IBAN.normalize(f[4]), amount: amount, purpose: line(f[10].isEmpty ? f[9] : f[10]))
        guard (try? p.payload()) != nil else { return nil }
        let text = p.recipient + p.purpose
        let doubt = text.contains("\u{FFFD}") || set != 1 && !text.allSatisfy(\.isASCII) ? "Sonderzeichen im QR-Code"
            : f[10].isEmpty && !f[9].isEmpty ? "Strukturierte Referenz aus dem QR-Code" : nil
        return (p, doubt)
    }
}

enum QRCode {
    /// Version 13, die größte für Bezahl-Codes.
    static let maxEPCModules = 69
    private static let quiet = 4, target = 1024
    private static let context = CIContext(options: [.useSoftwareRenderer: true])

    /// Schwarz auf Weiß, Fehlerkorrektur M, vier Module Rand, ganze Pixel je Modul, höchstens 1024 px. nil: passt nicht in den Code.
    static func image(_ payload: String, maxModules: Int = 177) -> CGImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(payload.utf8)
        filter.correctionLevel = "M"
        guard let out = filter.outputImage else { return nil }
        // Ein Pixel je Modul; der Rand des Filters ist nicht zugesichert, darum das Dunkle selbst suchen (drei Ecken sind immer dunkel).
        let w = Int(out.extent.width), h = Int(out.extent.height)
        var px = [UInt8](repeating: 255, count: w * h * 4)
        context.render(out, toBitmap: &px, rowBytes: w * 4, bounds: out.extent, format: .RGBA8, colorSpace: nil)
        let dark = (0..<w * h).filter { px[$0 * 4] < 128 }
        guard let x0 = dark.map({ $0 % w }).min(), let x1 = dark.map({ $0 % w }).max(), let y0 = dark.first.map({ $0 / w }) else { return nil }
        let modules = x1 - x0 + 1
        guard modules <= maxModules else { return nil }
        let scale = target / (modules + 2 * quiet), size = (modules + 2 * quiet) * scale
        guard let ctx = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceGray(),
                                  bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return nil }
        ctx.setFillColor(gray: 1, alpha: 1)
        ctx.fill(CGRect(x: 0, y: 0, width: size, height: size))
        ctx.setFillColor(gray: 0, alpha: 1)
        for i in dark {  // Bitmap von oben, CGContext von unten
            ctx.fill(CGRect(x: (i % w - x0 + quiet) * scale, y: size - (i / w - y0 + quiet + 1) * scale, width: scale, height: scale))
        }
        return ctx.makeImage()
    }

    static func png(_ image: CGImage) -> Data? {
        let data = NSMutableData()
        guard let d = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(d, image, nil)
        return CGImageDestinationFinalize(d) ? data as Data : nil
    }
}
