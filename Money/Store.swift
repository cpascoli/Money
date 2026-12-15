import Foundation
import MoneyCore
import SwiftData

@Model
final class Txn {
    @Attribute(.unique) var id: String
    var date: Date
    /// Signed pounds; negative is money out.
    var amount: Double
    var originalAmount: Double
    var currency: String
    var desc: String
    var merchantKey: String
    var sourceRaw: String
    var account: String
    var kindRaw: String
    var categoryRaw: String
    var regionRaw: String
    /// True once the user has set this row's category by hand.
    var userSet: Bool
    var detail: String = ""
    var country: String = ""
    /// True while the category is the app's guess (Grab: food or taxi) and awaits confirmation.
    var guessed: Bool = false
    /// Months to spread the cost over; 0 means the category's default.
    var spreadMonths: Int = 0
    /// True when a Grab e-receipt from Gmail settled whether this was food or a ride.
    var receiptConfirmed: Bool = false
    /// What a matching email said this payment was for (its subject line).
    var note: String = ""
    /// The Gmail message that settled this row, so one email is never used for two payments.
    var receiptID: String = ""

    init(_ t: ParsedTransaction, gbp: Double, as c: Classification, userSet: Bool = false) {
        id = t.id
        date = t.date
        amount = gbp
        originalAmount = NSDecimalNumber(decimal: t.amount).doubleValue
        currency = t.currency
        desc = t.description
        merchantKey = t.merchantKey
        sourceRaw = t.source.rawValue
        account = t.account
        kindRaw = t.kind.rawValue
        categoryRaw = c.category.rawValue
        regionRaw = c.region.rawValue
        self.userSet = userSet
        detail = t.detail
        country = t.country
    }

    var category: SpendCategory {
        get { SpendCategory(rawValue: categoryRaw) ?? .other }
        set { categoryRaw = newValue.rawValue }
    }

    var region: Region {
        get { Region(rawValue: regionRaw) ?? .uk }
        set { regionRaw = newValue.rawValue }
    }

    var source: Source { Source(rawValue: sourceRaw) ?? .manual }
    var entry: Entry { Entry(date: date, amount: amount, category: category, region: region) }
    var spread: Int { spreadMonths > 0 ? spreadMonths : category.defaultSpreadMonths }

    /// The part of this transaction that counts inside `range` (all of it when nothing is spread).
    func share(in range: Range<Date>?) -> Double {
        guard let range else { return amount }
        return amount * Double(Analytics.spreadParts(of: date, over: spread, in: range)) / Double(spread)
    }
    func bucket(_ moveDate: Date?) -> Bucket? { Bucket(category: category, region: region, date: date, moveDate: moveDate) }
    var isDemo: Bool { desc.hasPrefix(DemoData.prefix) }

    var parsed: ParsedTransaction {
        ParsedTransaction(id: id, date: date, amount: Decimal(originalAmount), currency: currency, description: desc,
                          source: source, account: account, kind: Kind(rawValue: kindRaw) ?? .other,
                          detail: detail, country: country, gbp: Decimal(amount))
    }
}

/// The user's standing choice for every transaction from one merchant.
@Model
final class MerchantChoice {
    @Attribute(.unique) var merchantKey: String
    var categoryRaw: String
    var regionRaw: String

    init(merchantKey: String, _ c: Classification) {
        self.merchantKey = merchantKey
        categoryRaw = c.category.rawValue
        regionRaw = c.region.rawValue
    }
}

enum Prefs {
    /// The user's own rules, when the app was built with them. Demo mode ignores them.
    static let personal: PersonalRules = {
        guard !UserDefaults.standard.bool(forKey: "loadDemo"),
              let url = Bundle.main.url(forResource: "PersonalRules", withExtension: "json") else { return PersonalRules() }
        do { return try PersonalRules(contentsOf: url) } catch {
            assertionFailure("PersonalRules.json: \(error)")
            return PersonalRules()
        }
    }()

    static let moveDateKey = "moveDate"
    static let baselineIncomeKey = "baselineIncome"

    /// nil until the user says when they left the UK.
    static var moveDate: Date? {
        let t = UserDefaults.standard.double(forKey: moveDateKey)
        return t == 0 ? nil : Date(timeIntervalSince1970: t)
    }
}

struct FileReport: Identifiable {
    let id = UUID()
    var name: String
    var format = ""
    var added = 0
    var duplicates = 0
    var skipped = 0
    var uncategorised = 0
    var range: ClosedRange<Date>?
    var notes: [String] = []
    var error: String?
}

@MainActor
enum Ledger {
    static func categoriser(_ context: ModelContext) -> Categoriser {
        let choices = (try? context.fetch(FetchDescriptor<MerchantChoice>())) ?? []
        var overrides: [String: Classification] = [:]
        for c in choices {
            overrides[c.merchantKey] = Classification(SpendCategory(rawValue: c.categoryRaw) ?? .other,
                                                      Region(rawValue: c.regionRaw) ?? .uk)
        }
        return Categoriser(moveDate: Prefs.moveDate, overrides: overrides, personal: Prefs.personal)
    }

    static func importFile(_ url: URL, into context: ModelContext) -> FileReport {
        var report = FileReport(name: url.lastPathComponent)
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        do {
            let data = try Data(contentsOf: url)
            if data.starts(with: Array("PK".utf8)) {
                throw ImportError.unrecognised("this is an Excel workbook. Export it as CSV instead.")
            }
            if data.starts(with: Array("%PDF".utf8)) {
                throw ImportError.unrecognised("this is a PDF. Export the statement as CSV instead.")
            }
            guard let text = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .utf16)
                ?? String(data: data, encoding: .isoLatin1) else {
                throw ImportError.unrecognised("the text encoding is not supported.")
            }
            let name = url.path.lowercased()
            let fallback: Source = name.contains("revolut") ? .revolut : name.contains("barclaycard") ? .barclaycard
                : name.contains("barclays") ? .barclays : .barclaycard
            let result = try Importer.parse(text: text, fallback: fallback)
            report.format = result.format
            report.skipped = result.skippedRows
            report.notes = result.notes
            if let first = result.transactions.map(\.date).min(), let last = result.transactions.map(\.date).max() {
                report.range = first...last
            }
            let outcome = insert(result.transactions, into: context)
            report.added = outcome.added
            report.duplicates = outcome.duplicates
            report.uncategorised = outcome.uncategorised
            if outcome.unknownCurrency > 0 {
                report.notes.append("\(outcome.unknownCurrency) rows in a currency the app cannot convert were left out.")
            }
        } catch {
            report.error = error.localizedDescription
        }
        return report
    }

    @discardableResult
    static func insert(_ parsed: [ParsedTransaction], into context: ModelContext)
        -> (added: Int, duplicates: Int, uncategorised: Int, unknownCurrency: Int) {
        let existing = Set(((try? context.fetch(FetchDescriptor<Txn>())) ?? []).map(\.id))
        let categoriser = categoriser(context)
        var seen = existing
        var added = 0, duplicates = 0, uncategorised = 0, unknownCurrency = 0
        for t in parsed {
            guard seen.insert(t.id).inserted else { duplicates += 1; continue }
            guard let gbp = t.gbp.map({ NSDecimalNumber(decimal: $0).doubleValue }) ?? FX.toGBP(t.amount, currency: t.currency) else {
                unknownCurrency += 1
                continue
            }
            let c = categoriser.classify(t)
            if c.category == .other { uncategorised += 1 }
            context.insert(Txn(t, gbp: gbp, as: c))
            added += 1
        }
        guessGrab(context)
        try? context.save()
        return (added, duplicates, uncategorised, unknownCurrency)
    }

    /// Re-runs the rules over everything the user has not categorised by hand.
    static func reclassify(_ context: ModelContext) {
        let categoriser = categoriser(context)
        for t in (try? context.fetch(FetchDescriptor<Txn>())) ?? [] where !t.userSet {
            let c = categoriser.classify(t.parsed)
            if t.category != c.category { t.category = c.category }
            if t.region != c.region { t.region = c.region }
            if t.guessed { t.guessed = false }
        }
        guessGrab(context)
        try? context.save()
    }

    /// Turns unlabelled Grab charges into a first guess of food or taxi.
    static func guessGrab(_ context: ModelContext) {
        let open = ((try? context.fetch(FetchDescriptor<Txn>())) ?? []).filter { $0.category == .grab && !$0.userSet }
        let guesses = GrabHeuristic.guess(open.map { ($0.id, $0.date, $0.amount) })
        for t in open {
            guard let guess = guesses[t.id] else { continue }
            t.category = guess
            t.guessed = true
        }
    }

    /// The user's answer for one guessed row.
    static func confirm(_ t: Txn, as category: SpendCategory, in context: ModelContext) {
        t.category = category
        t.guessed = false
        t.userSet = true
        try? context.save()
    }

    /// Uses Grab e-receipts to settle food-or-ride for charges the user has not confirmed by hand.
    /// Every run starts from scratch: earlier receipt answers are withdrawn and worked out again
    /// from the full set of emails, so running it twice gives the same result as running it once.
    static func applyReceipts(_ receipts: [GrabReceipt], in context: ModelContext) -> (confirmed: Int, open: Int) {
        let all = (try? context.fetch(FetchDescriptor<Txn>())) ?? []
        let rules = categoriser(context)
        for t in all where t.receiptConfirmed && t.desc.uppercased().hasPrefix("GRAB") {
            t.category = rules.classify(t.parsed).category
            t.userSet = false
            t.guessed = false
            t.receiptConfirmed = false
            t.receiptID = ""
        }
        guessGrab(context)
        // Charges the statement labels "Grabtaxi" are offered too: Revolut uses that label
        // for tips, including tips to food couriers, and the receipt says which it was.
        let open = all.filter { t in
            guard !t.userSet, t.desc.uppercased().hasPrefix("GRAB") else { return false }
            return t.guessed || t.category == .grab || t.category == .transport
        }
        let charges = open.map { GrabMatcher.Charge(id: $0.id, date: $0.date, amount: $0.originalAmount, alternatives: localAmounts($0)) }
        let answers = GrabMatcher.pairs(charges: charges, receipts: receipts, daysBefore: 1, daysAfter: 3) { $0.kind != .unknown }
        for t in open {
            guard let receipt = answers[t.id] else { continue }
            t.category = receipt.kind == .food ? .eatingOut : .transport
            t.guessed = false
            t.userSet = true
            t.receiptConfirmed = true
            t.receiptID = receipt.id
        }
        try? context.save()
        writeReceiptReport(receipts, used: Set(answers.values.map(\.id)), unmatched: open.filter { answers[$0.id] == nil })
        return (answers.count, open.filter { answers[$0.id] == nil && $0.guessed }.count)
    }

    /// The local-currency figure of a payment made from the pound balance, which the
    /// statement prints at the end of its exchange-rate line ("… 500.00 THB").
    static func localAmounts(_ t: Txn) -> [Double] {
        // "Revolut Rate £1.00 = 43.60 THB (ECB rate* £1.00 = 43.82 THB) 272.00 THB To: …"
        guard let match = t.detail.range(of: #"\) [\d,]+(?:\.\d+)? [A-Z]{3}"#, options: .regularExpression) else { return [] }
        let number = t.detail[match].split(separator: " ")[1].replacingOccurrences(of: ",", with: "")
        return Double(number).map { [$0] } ?? []
    }

    /// A plain-text summary in the app's Documents folder for working out why receipts
    /// and charges did not pair: dates, subjects and the figures in each email, no bodies.
    static func writeReceiptReport(_ receipts: [GrabReceipt], used: Set<String>, unmatched: [Txn]) {
        var lines = ["RECEIPTS (\(receipts.count)): date | kind | paired | subject | figures"]
        let figure = try? NSRegularExpression(pattern: "(?:THB|VND|฿|₫|£|GBP)\\s?[\\d,]+(?:\\.\\d+)?|[\\d,]+(?:\\.\\d+)?\\s?(?:THB|VND|฿|₫)")
        for r in receipts.sorted(by: { $0.date < $1.date }) {
            let range = NSRange(r.text.startIndex..., in: r.text)
            let found = (figure?.matches(in: r.text, range: range) ?? []).prefix(12).compactMap { Range($0.range, in: r.text).map { String(r.text[$0]) } }
            lines.append("\(r.date.dayTitle) | \(r.kind.rawValue) | \(used.contains(r.id) ? "yes" : "NO") | \(r.subject.prefix(70)) | \(found.joined(separator: "; "))")
        }
        lines.append("")
        lines.append("CHARGES WITHOUT A RECEIPT (\(unmatched.count)): date | amount | detail")
        for t in unmatched.sorted(by: { $0.date < $1.date }) {
            lines.append("\(t.date.dayTitle) | \(abs(t.originalAmount)) \(t.currency) | \(t.detail.prefix(40))")
        }
        let file = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("receipt-report.txt")
        try? lines.joined(separator: "\n").write(to: file, atomically: true, encoding: .utf8)
    }

    /// Attaches booking and ticket emails to the accommodation, flight and transport
    /// payments they belong to, so each one says what it was for. Categories are not changed.
    /// Worked out afresh on every run, like the Grab answers.
    static func applyTravelReceipts(_ receipts: [GrabReceipt], in context: ModelContext) -> (matched: Int, open: Int) {
        let all = (try? context.fetch(FetchDescriptor<Txn>())) ?? []
        for t in all where !t.note.isEmpty {
            t.note = ""
            t.receiptConfirmed = false
            t.receiptID = ""
        }
        let first = receipts.map(\.date).min() ?? Date()
        let open = all.filter { [.accommodation, .flights].contains($0.category) && $0.amount < 0 && $0.date >= first.addingTimeInterval(-4 * 86400) }
        let charges = open.map { GrabMatcher.Charge(id: $0.id, date: $0.date, amount: $0.amount, alternatives: [$0.originalAmount]) }
        let found = GrabMatcher.pairs(charges: charges, receipts: receipts, daysBefore: 3, daysAfter: 3)
        for t in open {
            guard let receipt = found[t.id] else { continue }
            t.note = String(receipt.subject.prefix(140))
            t.receiptConfirmed = true
            t.receiptID = receipt.id
        }
        try? context.save()
        var lines = ["", "TRAVEL EMAILS (\(receipts.count)): date | paired | subject"]
        let used = Set(found.values.map(\.id))
        for r in receipts.sorted(by: { $0.date < $1.date }) {
            lines.append("\(r.date.dayTitle) | \(used.contains(r.id) ? "yes" : "NO") | \(r.subject.prefix(90))")
        }
        lines.append("TRAVEL PAYMENTS WITHOUT AN EMAIL: " + open.filter { found[$0.id] == nil }.map { "\($0.date.dayTitle) \($0.desc.prefix(24)) \(abs($0.amount))" }.joined(separator: " | "))
        let file = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("receipt-report.txt")
        if let handle = try? FileHandle(forWritingTo: file) {
            handle.seekToEndOfFile()
            handle.write(Data(lines.joined(separator: "\n").utf8))
            try? handle.close()
        }
        return (found.count, open.count - found.count)
    }

    /// Remembers a choice for a merchant and applies it to all of its rows.
    static func setMerchant(_ key: String, to c: Classification, in context: ModelContext) {
        let existing = (try? context.fetch(FetchDescriptor<MerchantChoice>())) ?? []
        if let choice = existing.first(where: { $0.merchantKey == key }) {
            choice.categoryRaw = c.category.rawValue
            choice.regionRaw = c.region.rawValue
        } else {
            context.insert(MerchantChoice(merchantKey: key, c))
        }
        try? context.save()
        reclassify(context)
    }

    /// Records what some cash was spent on. With `fromWithdrawals` the same amount is taken
    /// back out of "Cash withdrawals", so the money moves between categories and the total
    /// spent does not change. `amount` is in `currency`; `rate` is units of it per pound.
    static func addManual(date: Date, amount: Double, currency: String, rate: Double, text: String,
                          as c: Classification, fromWithdrawals: Bool, in context: ModelContext) {
        let base = "manual-\(UUID().uuidString)"
        let gbp = abs(amount) / max(rate, 0.000001)
        var spent = ParsedTransaction(date: date, amount: Decimal(-abs(amount)), currency: currency, description: text,
                                      source: .manual, kind: .other)
        spent.id = base
        context.insert(Txn(spent, gbp: -gbp, as: c, userSet: true))
        if fromWithdrawals {
            var back = ParsedTransaction(date: date, amount: Decimal(abs(amount)), currency: currency,
                                         description: "Cash labelled as \(c.category.title): \(text)", source: .manual, kind: .other)
            back.id = base + "-offset"
            context.insert(Txn(back, gbp: gbp, as: Classification(.cash, c.region), userSet: true))
        }
        try? context.save()
    }

    /// Deletes a hand-entered expense together with its matching entry against cash withdrawals.
    static func deleteManual(_ t: Txn, in context: ModelContext) {
        let base = t.id.hasSuffix("-offset") ? String(t.id.dropLast(7)) : t.id
        for other in (try? context.fetch(FetchDescriptor<Txn>())) ?? [] where other.id == base || other.id == base + "-offset" {
            context.delete(other)
        }
        try? context.save()
    }

    /// Units of `currency` per pound, taken from the user's most recent payment in it.
    static func rate(for currency: String, in context: ModelContext) -> Double {
        if currency == "GBP" { return 1 }
        let recent = ((try? context.fetch(FetchDescriptor<Txn>(sortBy: [SortDescriptor(\.date, order: .reverse)]))) ?? [])
            .first { $0.currency == currency && $0.source != .manual && abs($0.amount) > 0.5 }
        if let recent { return abs(recent.originalAmount / recent.amount) }
        return FX.perGBP[currency] ?? 1
    }

    static func loadDemo(_ context: ModelContext) {
        let count = (try? context.fetchCount(FetchDescriptor<Txn>())) ?? 0
        guard count == 0 else { return }
        let demo = DemoData.make()
        UserDefaults.standard.set(demo.moveDate.timeIntervalSince1970, forKey: Prefs.moveDateKey)
        insert(demo.transactions, into: context)
    }

    static func delete(_ context: ModelContext, demoOnly: Bool) {
        for t in (try? context.fetch(FetchDescriptor<Txn>())) ?? [] where !demoOnly || t.isDemo {
            context.delete(t)
        }
        if !demoOnly {
            for c in (try? context.fetch(FetchDescriptor<MerchantChoice>())) ?? [] { context.delete(c) }
        }
        try? context.save()
    }
}

/// Everything the charts need, derived from the stored transactions.
struct Snapshot {
    var months: [MonthSummary] = []
    /// Months fully covered by the imported statements.
    var complete: [MonthSummary] = []
    var first: Date?
    var last: Date?

    init(_ txns: [Txn]) {
        first = txns.map(\.date).min()
        last = txns.map(\.date).max()
        let until = last ?? Date()
        months = Analytics.monthly(txns.flatMap { Analytics.spread($0.entry, over: $0.spread, until: until) },
                                   moveDate: Prefs.moveDate)
        if let first, let last {
            complete = Analytics.completeMonths(months, firstDate: first, lastDate: last)
        }
    }
}
