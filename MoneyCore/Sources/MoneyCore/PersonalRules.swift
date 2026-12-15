import Foundation

/// Rules about the user's own payees, single payments and targets. They live in
/// `Personal/PersonalRules.json`, which is kept out of git and bundled into the app when present.
public struct PersonalRules: Codable, Sendable {
    public struct Entry: Codable, Sendable {
        public var category: SpendCategory
        /// Left out to decide from the account, the country and the date.
        public var region: Region?
        public var keywords: [String]
        var rule: Rule { Rule(keywords: keywords, category: category, region: region) }
    }

    /// One payment that no keyword could identify, such as a cash withdrawal for a known purpose.
    public struct Payment: Codable, Sendable {
        public var date: String
        public var amount: Decimal
        public var source: Source
        public var category: SpendCategory
        public var region: Region
    }

    /// Checked before the built-in rules.
    public var first: [Entry]?
    /// Checked after them, so a more telling built-in word wins.
    public var last: [Entry]?
    public var payments: [Payment]?
    /// Starting values for the app's settings, by key.
    public var defaults: [String: Double]?
    /// "2026-01-31"; used only by the private check on real statements.
    public var moveDate: String?

    public init(first: [Entry]? = nil, last: [Entry]? = nil, payments: [Payment]? = nil) {
        self.first = first
        self.last = last
        self.payments = payments
    }

    public init(contentsOf url: URL) throws {
        self = try JSONDecoder().decode(Self.self, from: Data(contentsOf: url))
    }
}
