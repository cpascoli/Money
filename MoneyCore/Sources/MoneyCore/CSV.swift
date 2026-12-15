import Foundation

public enum CSV {
    /// RFC 4180 parser: quoted fields, escaped quotes, newlines inside quotes.
    /// The delimiter is sniffed from the first line (comma, semicolon or tab).
    public static func parse(_ input: String) -> [[String]] {
        var text = Substring(input)
        if text.hasPrefix("\u{FEFF}") { text = text.dropFirst() }
        let firstLine = text.prefix { $0 != "\n" && $0 != "\r\n" && $0 != "\r" }
        let delimiter: Character = [",", ";", "\t"].max { a, b in
            firstLine.filter { $0 == a }.count < firstLine.filter { $0 == b }.count
        } ?? ","

        var rows: [[String]] = []
        var row: [String] = []
        var field = ""
        var inQuotes = false
        var i = text.startIndex
        func endRow() {
            row.append(field)
            field = ""
            if !(row.count == 1 && row[0].trimmingCharacters(in: .whitespaces).isEmpty) { rows.append(row) }
            row = []
        }
        while i < text.endIndex {
            let c = text[i]
            let next = text.index(after: i)
            if inQuotes {
                if c == "\"" {
                    if next < text.endIndex, text[next] == "\"" {
                        field.append("\"")
                        i = text.index(after: next)
                        continue
                    }
                    inQuotes = false
                } else {
                    field.append(c)
                }
            } else if c == "\"" && field.trimmingCharacters(in: .whitespaces).isEmpty {
                field = ""
                inQuotes = true
            } else if c == delimiter {
                row.append(field)
                field = ""
            } else if c == "\n" || c == "\r\n" || c == "\r" {
                endRow()
            } else {
                field.append(c)
            }
            i = next
        }
        if !field.isEmpty || !row.isEmpty { endRow() }
        return rows
    }
}

enum Parse {
    static let utc = TimeZone(identifier: "UTC")!

    static let dateFormatters: [DateFormatter] = [
        "yyyy-MM-dd HH:mm:ss", "yyyy-MM-dd'T'HH:mm:ss", "yyyy-MM-dd", "dd/MM/yyyy", "dd/MM/yy",
        "dd MMM yyyy", "dd MMM yy", "dd-MM-yyyy", "dd-MMM-yyyy", "dd-MMM-yy", "d MMMM yyyy",
    ].map { format in
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_GB_POSIX")
        f.timeZone = utc
        f.dateFormat = format
        f.isLenient = false
        return f
    }

    static func date(_ raw: String) -> Date? {
        let s = raw.trimmingCharacters(in: .whitespaces)
        guard s.count >= 6, s.count <= 25, s.first?.isNumber == true else { return nil }
        for f in dateFormatters {
            if let d = f.date(from: s) {
                let year = Calendar(identifier: .gregorian).dateComponents(in: utc, from: d).year ?? 0
                if (2000...2100).contains(year) { return d }
            }
        }
        return nil
    }

    /// Accepts "1,234.56", "£12.30", "-5", "(5.00)", "12.30 CR", "12.30-".
    static func amount(_ raw: String) -> Decimal? {
        var s = raw.trimmingCharacters(in: .whitespaces).uppercased()
        guard !s.isEmpty else { return nil }
        var negative = false
        var credit = false
        if s.hasSuffix("CR") { credit = true; s = String(s.dropLast(2)) }
        if s.hasSuffix("DR") { s = String(s.dropLast(2)) }
        if s.hasPrefix("("), s.hasSuffix(")") { negative = true; s = String(s.dropFirst().dropLast()) }
        s = s.replacingOccurrences(of: "£", with: "").replacingOccurrences(of: ",", with: "")
            .replacingOccurrences(of: "GBP", with: "").trimmingCharacters(in: .whitespaces)
        if s.hasSuffix("-") { negative.toggle(); s = String(s.dropLast()) }
        if s.hasPrefix("-") { negative.toggle(); s = String(s.dropFirst()) }
        if s.hasPrefix("+") { s = String(s.dropFirst()) }
        guard !s.isEmpty, s.allSatisfy({ $0.isNumber || $0 == "." }), s.filter({ $0 == "." }).count <= 1,
              var value = Decimal(string: s, locale: Locale(identifier: "en_US_POSIX")) else { return nil }
        if negative { value = -value }
        return credit ? abs(value) : value
    }

    /// True when the cell carries an explicit credit marker ("12.30 CR").
    static func isExplicitCredit(_ raw: String) -> Bool {
        raw.trimmingCharacters(in: .whitespaces).uppercased().hasSuffix("CR")
    }
}
