import Foundation

public enum Source: String, Codable, CaseIterable, Sendable, Identifiable {
    case barclays, barclaycard, revolut, manual
    public var id: String { rawValue }
    public var title: String {
        switch self {
        case .barclays: return "Barclays"
        case .barclaycard: return "Barclaycard"
        case .revolut: return "Revolut"
        case .manual: return "Cash / manual"
        }
    }
}

public enum SpendCategory: String, Codable, CaseIterable, Sendable, Identifiable {
    case income, housing, bills, accommodation, groceries, eatingOut, transport, flights
    case subscriptions, shopping, cash, health, entertainment, fees, transfer, other
    case family, tax, grab, loan, insurance, renovation, charity

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .income: return "Income"
        case .housing: return "Mortgage & housing"
        case .bills: return "Bills & utilities"
        case .accommodation: return "Accommodation"
        case .groceries: return "Groceries"
        case .eatingOut: return "Restaurants & delivery"
        case .transport: return "Transport"
        case .flights: return "Flights"
        case .subscriptions: return "Subscriptions"
        case .shopping: return "Shopping"
        case .cash: return "Cash withdrawals"
        case .health: return "Health"
        case .entertainment: return "Entertainment"
        case .fees: return "Fees & charges"
        case .transfer: return "Transfer (not counted)"
        case .other: return "Other"
        case .family: return "Family"
        case .tax: return "Tax & visas"
        case .charity: return "Charity"
        case .grab: return "Grab (food or rides)"
        case .loan: return "Loan repayments"
        case .insurance: return "Health insurance"
        case .renovation: return "Renovation & decoration (one-off)"
        }
    }

    public var symbol: String {
        switch self {
        case .income: return "sterlingsign.circle"
        case .housing: return "house"
        case .bills: return "bolt"
        case .accommodation: return "bed.double"
        case .groceries: return "cart"
        case .eatingOut: return "fork.knife"
        case .transport: return "car"
        case .flights: return "airplane"
        case .subscriptions: return "repeat"
        case .shopping: return "bag"
        case .cash: return "banknote"
        case .health: return "cross.case"
        case .entertainment: return "ticket"
        case .fees: return "percent"
        case .transfer: return "arrow.left.arrow.right"
        case .other: return "questionmark.circle"
        case .family: return "figure.2.and.child.holdinghands"
        case .tax: return "building.columns"
        case .charity: return "heart"
        case .grab: return "bag.badge.questionmark"
        case .loan: return "creditcard.and.123"
        case .insurance: return "cross.case"
        case .renovation: return "hammer"
        }
    }

    /// Counts towards spending totals (refunds in these categories reduce them).
    public var isSpending: Bool { self != .income && self != .transfer }

    /// Temporary or one-off: left out of the UK-against-now comparison until the user says otherwise.
    public static let notCore: Set<SpendCategory> = [.family, .loan, .renovation, .tax]

    /// Paid once but covering many months: counted a month at a time unless the user says otherwise.
    public var defaultSpreadMonths: Int { self == .insurance ? 12 : 1 }
}

/// Coarser grouping used by charts, so no chart needs more than eight colours.
public enum ChartGroup: String, CaseIterable, Sendable, Identifiable {
    case home, accommodation, food, transport, flights, subscriptions, cash, family, other
    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .home: return "Housing & bills"
        case .accommodation: return "Accommodation"
        case .food: return "Food"
        case .transport: return "Transport"
        case .flights: return "Flights"
        case .subscriptions: return "Subscriptions"
        case .cash: return "Cash"
        case .family: return "Family"
        case .other: return "Other"
        }
    }

    public init(_ category: SpendCategory) {
        switch category {
        case .housing, .bills: self = .home
        case .accommodation: self = .accommodation
        // Grab charges that are not clearly a taxi are mostly food orders.
        case .groceries, .eatingOut, .grab: self = .food
        case .transport: self = .transport
        case .flights: self = .flights
        case .subscriptions: self = .subscriptions
        case .cash: self = .cash
        case .family: self = .family
        default: self = .other
        }
    }
}

/// The three big questions, plus everything that belongs to none of them.
public enum Bucket: String, CaseIterable, Sendable, Identifiable {
    case londonHome, abroad, family, rest
    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .londonHome: return "London home"
        case .abroad: return "Living abroad"
        case .family: return "Family"
        case .rest: return "Everything else"
        }
    }

    public var explanation: String {
        switch self {
        case .londonHome: return "Mortgage, council tax, service charge and bills for the flat"
        case .abroad: return "Everything spent abroad since leaving the UK"
        case .family: return "Money sent to family, gifts included"
        case .rest: return "UK daily life, trips before the move, subscriptions, tax"
        }
    }

    /// nil for income and transfers, which are not spending.
    public init?(category: SpendCategory, region: Region, date: Date, moveDate: Date?) {
        guard category.isSpending else { return nil }
        if category == .family {
            self = .family
        } else if (category == .housing || category == .bills) && region == .uk {
            self = .londonHome
        } else if region == .abroad, let moveDate, date >= moveDate {
            self = .abroad
        } else {
            self = .rest
        }
    }
}

public enum Region: String, Codable, CaseIterable, Sendable, Identifiable {
    case uk, abroad, online
    public var id: String { rawValue }
    public var title: String {
        switch self {
        case .uk: return "UK"
        case .abroad: return "Abroad"
        case .online: return "Online"
        }
    }
}

public enum Kind: String, Codable, Sendable {
    /// `internal` is money moving between the user's own accounts.
    case card, atm, topup, exchange, transfer, directDebit, fee, other, `internal`
}

/// One row from a statement, before categorisation.
public struct ParsedTransaction: Sendable, Equatable {
    public var id: String
    public var date: Date
    /// Signed, in `currency`. Negative is money out.
    public var amount: Decimal
    public var currency: String
    public var description: String
    public var source: Source
    public var account: String
    public var kind: Kind
    /// Extra statement text (payee line, exchange rate) used for categorising.
    public var detail: String
    /// ISO country of the merchant when the statement says so ("GB", "TH"); "" if unknown.
    public var country: String
    /// The pound value when the statement provides it, overriding `FX`.
    public var gbp: Decimal?

    public init(id: String = "", date: Date, amount: Decimal, currency: String = "GBP",
                description: String, source: Source, account: String = "", kind: Kind = .other,
                detail: String = "", country: String = "", gbp: Decimal? = nil) {
        self.detail = detail
        self.country = country
        self.gbp = gbp
        self.id = id
        self.date = date
        self.amount = amount
        self.currency = currency
        self.description = description
        self.source = source
        self.account = account
        self.kind = kind
    }

    public var merchantKey: String { Merchant.key(description) }
}

public enum Merchant {
    /// Collapses whitespace and strips statement noise so the text is readable.
    public static func clean(_ raw: String) -> String {
        var s = raw.replacingOccurrences(of: "\t", with: " ")
        while s.contains("  ") { s = s.replacingOccurrences(of: "  ", with: " ") }
        return s.trimmingCharacters(in: .whitespaces)
    }

    /// A stable key for "the same merchant": leading words up to the first token
    /// that carries a reference number, at most three words, upper-cased.
    public static func key(_ raw: String) -> String {
        var upper = clean(raw).uppercased()
        // Payments routed through PayPal are keyed by the real merchant.
        // Bank wording in front of the payee's name is not part of the merchant.
        for prefix in ["PAYPAL *", "DIRECT DEBIT TO ", "CARD PAYMENT TO ", "BILL PAYMENT TO ", "RECEIVED FROM ",
                       "STANDING ORDER TO ", "TRANSFER TO ", "TO "] where upper.hasPrefix(prefix) {
            upper = String(upper.dropFirst(prefix.count))
            break
        }
        var words: [String] = []
        for token in upper.split(whereSeparator: { " *,/".contains($0) }) {
            if token.contains(where: \.isNumber) { if words.isEmpty { continue } else { break } }
            let word = token.filter { $0.isLetter || $0 == "&" || $0 == "." || $0 == "'" }
            if word.isEmpty { continue }
            words.append(word)
            if words.count == 3 { break }
        }
        return words.isEmpty ? upper : words.joined(separator: " ")
    }
}

/// Approximate conversion for the rare rows not already in pounds (for example a
/// Revolut balance held in baht). Revolut's main statement is already in GBP.
public enum FX {
    public static var perGBP: [String: Double] = [
        "GBP": 1, "EUR": 1.17, "USD": 1.27, "THB": 44, "VND": 32000, "MYR": 5.7,
        "SGD": 1.7, "IDR": 20500, "PHP": 73, "KHR": 5200, "LAK": 27500, "JPY": 195,
        "HKD": 9.9, "AUD": 1.95, "CHF": 1.12, "INR": 107,
    ]

    public static func toGBP(_ amount: Decimal, currency: String) -> Double? {
        guard let rate = perGBP[currency.uppercased()] else { return nil }
        return NSDecimalNumber(decimal: amount).doubleValue / rate
    }
}
