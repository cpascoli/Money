import Foundation

public struct ImportResult: Sendable {
    public var source: Source
    /// Human-readable name of the layout that was recognised.
    public var format: String
    public var transactions: [ParsedTransaction]
    /// Rows that could not be read (no date or no amount) or were deliberately ignored.
    public var skippedRows: Int
    public var notes: [String]
}

public enum ImportError: Error, LocalizedError {
    case empty
    case unrecognised(String)

    public var errorDescription: String? {
        switch self {
        case .empty: return "The file has no rows."
        case .unrecognised(let why): return "Could not read this file: \(why)"
        }
    }
}

public enum Importer {
    /// Reads a statement export. Barclays and Revolut are recognised by their
    /// headers; anything else goes through the generic reader as `fallback`.
    public static func parse(text: String, fallback: Source = .barclaycard) throws -> ImportResult {
        let rows = CSV.parse(text)
        guard let header = rows.first else { throw ImportError.empty }
        let names = header.map { $0.trimmingCharacters(in: .whitespaces).lowercased() }

        var result: ImportResult
        if names.contains("amountgbp"), names.contains("source") {
            result = try extracted(rows: rows, names: names)
        } else if names.contains("started date"), names.contains("state") {
            result = try revolut(rows: rows, names: names)
        } else if names.contains("subcategory"), names.contains("memo") {
            result = try barclays(rows: rows, names: names)
        } else {
            result = try generic(rows: rows, source: fallback)
        }
        assignIDs(&result.transactions)
        return result
    }

    // MARK: Output of tools/extract_statements.py — Date,Source,Account,Amount,Currency,AmountGBP,Description,Kind,Country,Detail

    static func extracted(rows: [[String]], names: [String]) throws -> ImportResult {
        func col(_ name: String) -> Int { names.firstIndex(of: name) ?? -1 }
        var out: [ParsedTransaction] = []
        var skipped = 0
        for row in rows.dropFirst() {
            guard let date = Parse.date(row[safe: col("date")]), let amount = Parse.amount(row[safe: col("amount")]),
                  let source = Source(rawValue: row[safe: col("source")]) else {
                skipped += 1
                continue
            }
            let currency = row[safe: col("currency")]
            out.append(ParsedTransaction(date: date, amount: amount, currency: currency.isEmpty ? "GBP" : currency,
                                         description: Merchant.clean(row[safe: col("description")]), source: source,
                                         account: row[safe: col("account")], kind: Kind(rawValue: row[safe: col("kind")]) ?? .other,
                                         detail: Merchant.clean(row[safe: col("detail")]), country: row[safe: col("country")],
                                         gbp: Parse.amount(row[safe: col("amountgbp")])))
        }
        return ImportResult(source: .barclays, format: "Extracted statements (all accounts)", transactions: out,
                            skippedRows: skipped, notes: [])
    }

    // MARK: Barclays current account — Number,Date,Account,Amount,Subcategory,Memo

    static func barclays(rows: [[String]], names: [String]) throws -> ImportResult {
        guard let dateCol = names.firstIndex(of: "date"), let amountCol = names.firstIndex(of: "amount"),
              let memoCol = names.firstIndex(of: "memo") else {
            throw ImportError.unrecognised("Barclays export is missing Date, Amount or Memo.")
        }
        let subCol = names.firstIndex(of: "subcategory")
        let accountCol = names.firstIndex(of: "account")
        var out: [ParsedTransaction] = []
        var skipped = 0
        for row in rows.dropFirst() {
            guard let date = Parse.date(row[safe: dateCol]), let amount = Parse.amount(row[safe: amountCol]) else {
                skipped += 1
                continue
            }
            let sub = subCol.map { row[safe: $0].uppercased().replacingOccurrences(of: " ", with: "") } ?? ""
            let kind: Kind
            switch sub {
            case "DIRECTDEBIT", "DDR": kind = .directDebit
            case "FT", "TRANSFER", "FUNDSTRANSFER": kind = .transfer
            case "CASH", "ATM": kind = .atm
            default: kind = .other
            }
            let account = accountCol.map { String(row[safe: $0].filter(\.isNumber).suffix(4)) } ?? ""
            out.append(ParsedTransaction(date: date, amount: amount, description: Merchant.clean(row[safe: memoCol]),
                                         source: .barclays, account: account, kind: kind))
        }
        return ImportResult(source: .barclays, format: "Barclays current account", transactions: out,
                            skippedRows: skipped, notes: [])
    }

    // MARK: Revolut — Type,Product,Started Date,Completed Date,Description,Amount,Fee,Currency,State,Balance

    static func revolut(rows: [[String]], names: [String]) throws -> ImportResult {
        guard let dateCol = names.firstIndex(of: "started date"), let amountCol = names.firstIndex(of: "amount"),
              let descCol = names.firstIndex(of: "description") else {
            throw ImportError.unrecognised("Revolut export is missing Started Date, Amount or Description.")
        }
        let typeCol = names.firstIndex(of: "type")
        let productCol = names.firstIndex(of: "product")
        let feeCol = names.firstIndex(of: "fee")
        let currencyCol = names.firstIndex(of: "currency")
        let stateCol = names.firstIndex(of: "state")
        var out: [ParsedTransaction] = []
        var skipped = 0
        var notCompleted = 0
        for row in rows.dropFirst() {
            let state = stateCol.map { row[safe: $0].uppercased() } ?? "COMPLETED"
            if ["REVERTED", "DECLINED", "FAILED"].contains(state) {
                notCompleted += 1
                continue
            }
            guard let date = Parse.date(row[safe: dateCol]), var amount = Parse.amount(row[safe: amountCol]) else {
                skipped += 1
                continue
            }
            if let feeCol, let fee = Parse.amount(row[safe: feeCol]) { amount -= abs(fee) }
            let type = typeCol.map { row[safe: $0].uppercased().replacingOccurrences(of: " ", with: "_") } ?? ""
            let product = productCol.map { row[safe: $0] } ?? ""
            var kind: Kind
            switch type {
            case "TOPUP": kind = .topup
            case "EXCHANGE": kind = .exchange
            case "ATM": kind = .atm
            case "CARD_PAYMENT", "CARD_REFUND", "CARD_CHARGEBACK": kind = .card
            case "TRANSFER": kind = .transfer
            case "FEE", "CHARGE": kind = .fee
            default: kind = .other
            }
            // Movements in and out of savings vaults or pockets are not spending.
            if !product.isEmpty, product.lowercased() != "current" { kind = .exchange }
            let currency = currencyCol.map { row[safe: $0].uppercased() } ?? "GBP"
            out.append(ParsedTransaction(date: date, amount: amount, currency: currency.isEmpty ? "GBP" : currency,
                                         description: Merchant.clean(row[safe: descCol]), source: .revolut,
                                         account: currency, kind: kind))
        }
        var notes: [String] = []
        if notCompleted > 0 { notes.append("Ignored \(notCompleted) reverted or declined payments.") }
        return ImportResult(source: .revolut, format: "Revolut statement", transactions: out,
                            skippedRows: skipped, notes: notes)
    }

    // MARK: Generic reader (Barclaycard and anything unrecognised)

    /// Works out which column is the date, the description and the amount by
    /// looking at the cells, so it copes with or without a header row.
    static func generic(rows: [[String]], source: Source) throws -> ImportResult {
        let width = rows.map(\.count).max() ?? 0
        guard width >= 2 else { throw ImportError.unrecognised("expected at least a date and an amount column.") }
        let hasHeader = !rows[0].contains { Parse.date($0) != nil }
        let names = hasHeader ? rows[0].map { $0.trimmingCharacters(in: .whitespaces).lowercased() } : []
        let body = Array(hasHeader ? rows.dropFirst() : rows[...])
        guard !body.isEmpty else { throw ImportError.empty }

        func share(_ col: Int, _ test: (String) -> Bool) -> Double {
            Double(body.filter { test($0[safe: col]) }.count) / Double(body.count)
        }
        guard let dateCol = (0..<width).first(where: { share($0) { Parse.date($0) != nil } > 0.6 }) else {
            throw ImportError.unrecognised("no column looks like a date.")
        }
        let numericCols = (0..<width).filter { col in
            guard col != dateCol else { return false }
            let filled = body.map { $0[safe: col].trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
            guard !filled.isEmpty else { return false }
            let numeric = filled.filter { Parse.amount($0) != nil && Parse.date($0) == nil }
            return Double(numeric.count) / Double(filled.count) > 0.9
        }
        func named(_ words: [String]) -> Int? {
            numericCols.first { col in words.contains { names[safe: col].contains($0) } }
        }
        let debitCol = named(["debit", "paid out", "money out", "withdraw"])
        let creditCol = named(["credit", "paid in", "money in", "deposit"])
        var amountCol = named(["amount", "value"])
        var notes: [String] = []
        var split: (debit: Int, credit: Int)?
        if let debitCol, let creditCol, debitCol != creditCol {
            split = (debitCol, creditCol)
        } else if amountCol == nil {
            let candidates = numericCols.filter { col in !["balance", "number", "card"].contains { names[safe: col].contains($0) } }
            let sparse = candidates.filter { share($0) { !$0.trimmingCharacters(in: .whitespaces).isEmpty } < 0.95 }
            if sparse.count == 2 {
                split = (sparse[0], sparse[1])
                notes.append("Two amount columns found with no headings: treated the first as money out and the second as money in.")
            } else {
                amountCol = candidates.first
            }
        }
        guard split != nil || amountCol != nil else { throw ImportError.unrecognised("no column looks like an amount.") }

        let textCols = (0..<width).filter { $0 != dateCol && !numericCols.contains($0) }
        let descCol = textCols.first { ["description", "merchant", "memo", "details", "narrative"].contains(names[safe: $0]) }
            ?? textCols.max { a, b in
                body.reduce(0) { $0 + $1[safe: a].count } < body.reduce(0) { $0 + $1[safe: b].count }
            }

        var parsed: [(date: Date, value: Decimal, credit: Bool, text: String)] = []
        var skipped = 0
        for row in body {
            guard let date = Parse.date(row[safe: dateCol]) else { skipped += 1; continue }
            let text = Merchant.clean(descCol.map { row[safe: $0] } ?? "")
            if let split {
                if let out = Parse.amount(row[safe: split.debit]), out != 0 {
                    parsed.append((date, -abs(out), true, text))
                } else if let into = Parse.amount(row[safe: split.credit]), into != 0 {
                    parsed.append((date, abs(into), true, text))
                } else {
                    skipped += 1
                }
            } else if let amountCol, let value = Parse.amount(row[safe: amountCol]) {
                parsed.append((date, value, Parse.isExplicitCredit(row[safe: amountCol]), text))
            } else {
                skipped += 1
            }
        }
        // Card statements usually list purchases as positive numbers. If most
        // unsigned rows are positive, flip them so that money out is negative.
        if split == nil, source == .barclaycard {
            let plain = parsed.filter { !$0.credit }
            if plain.filter({ $0.value > 0 }).count * 2 > plain.count {
                parsed = parsed.map { $0.credit ? $0 : ($0.date, -$0.value, false, $0.text) }
                notes.append("Purchases were listed as positive amounts; treated them as money out.")
            }
        }
        let out = parsed.map {
            ParsedTransaction(date: $0.date, amount: $0.value, description: $0.text, source: source, kind: .card)
        }
        return ImportResult(source: source, format: hasHeader ? "\(source.title) (generic, with headings)" : "\(source.title) (generic, no headings)",
                            transactions: out, skippedRows: skipped, notes: notes)
    }

    // MARK: Stable identifiers

    /// The id is a hash of the row's content plus its position among identical
    /// rows, so importing overlapping date ranges never duplicates a transaction
    /// while two genuine identical purchases on one day are both kept.
    static func assignIDs(_ transactions: inout [ParsedTransaction]) {
        var seen: [String: Int] = [:]
        for i in transactions.indices {
            let t = transactions[i]
            let base = "\(t.source.rawValue)|\(t.account)|\(Int(t.date.timeIntervalSince1970))|\(t.amount)|\(t.currency)|\(t.description.uppercased())"
            let n = seen[base, default: 0]
            seen[base] = n + 1
            transactions[i].id = fnv1a("\(base)|\(n)")
        }
    }

    static func fnv1a(_ s: String) -> String {
        var hash: UInt64 = 0xcbf29ce484222325
        for byte in s.utf8 {
            hash ^= UInt64(byte)
            hash = hash &* 0x100000001b3
        }
        return String(hash, radix: 16)
    }
}

extension Array where Element == String {
    subscript(safe index: Int) -> String { indices.contains(index) ? self[index] : "" }
}
