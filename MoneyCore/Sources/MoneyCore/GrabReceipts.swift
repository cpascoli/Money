import Foundation

/// One Grab e-receipt email, reduced to what matching needs.
public struct GrabReceipt: Sendable, Equatable {
    public enum Kind: String, Sendable { case food, ride, unknown }
    public var id: String
    public var date: Date
    public var kind: Kind
    public var subject: String
    /// Subject and body as plain text.
    public var text: String

    public init(id: String, date: Date, subject: String, body: String) {
        self.id = id
        self.date = date
        self.subject = subject
        text = subject + "\n" + body
        kind = Self.kind(of: text)
    }

    static let foodWords = ["GRABFOOD", "GRAB FOOD", "GRABMART", "GRAB MART", "GRABKITCHEN", "FOOD ORDER", "YOUR ORDER",
                            "ORDER FROM", "RESTAURANT", "DELIVERY FEE", "SMALL ORDER FEE", "อาหาร"]
    static let rideWords = ["GRABCAR", "GRAB CAR", "JUSTGRAB", "GRABBIKE", "GRAB BIKE", "GRABTAXI", "GRAB TAXI", "GRABSUV",
                            "YOUR RIDE", "YOUR TRIP", "PICK-UP", "PICKUP", "PICKED UP", "DROP-OFF", "DROPOFF", "DROPPED OFF",
                            "RIDE FARE", "TOLL", "DRIVER", "LICENSE PLATE", "LICENCE PLATE"]

    /// Counts tell-tale words; a tie (or nothing) is left for the user.
    static func kind(of text: String) -> Kind {
        let upper = text.uppercased()
        func hits(_ words: [String]) -> Int { words.filter { upper.contains($0) }.count }
        // Product names are decisive; generic words only break ties.
        for (names, kind) in [(["GRABFOOD", "GRAB FOOD", "GRABMART", "GRAB MART"], Kind.food),
                              (["GRABCAR", "JUSTGRAB", "GRABBIKE", "GRABTAXI", "GRABSUV"], Kind.ride)] {
            let other = kind == .food ? ["GRABCAR", "JUSTGRAB", "GRABBIKE", "GRABTAXI", "GRABSUV"] : ["GRABFOOD", "GRAB FOOD", "GRABMART", "GRAB MART"]
            if hits(names) > 0, hits(other) == 0 { return kind }
        }
        let food = hits(foodWords), ride = hits(rideWords)
        return food > ride ? .food : ride > food ? .ride : .unknown
    }

    /// True when the receipt mentions this amount as a standalone number ("474", "474.00", "1,250.50").
    public func mentions(amount: Double) -> Bool {
        let value = abs(amount)
        var forms = [String(format: "%.2f", value)]
        if value == value.rounded() { forms.append(String(format: "%.0f", value)) }
        let plain = text.replacingOccurrences(of: ",", with: "")
        if contains(forms, in: plain) { return true }
        // Vietnamese receipts group thousands with dots: 173680 is printed "173.680".
        guard value >= 1000, value == value.rounded() else { return false }
        var digits = String(format: "%.0f", value)
        var grouped = ""
        while digits.count > 3 {
            grouped = "." + digits.suffix(3) + grouped
            digits = String(digits.dropLast(3))
        }
        return contains([digits + grouped], in: text)
    }

    private func contains(_ forms: [String], in plain: String) -> Bool {
        forms.contains { form in
            var from = plain.startIndex
            while let r = plain.range(of: form, range: from..<plain.endIndex) {
                let before = r.lowerBound > plain.startIndex ? plain[plain.index(before: r.lowerBound)] : " "
                let after = r.upperBound < plain.endIndex ? plain[r.upperBound] : " "
                let afterNext = r.upperBound < plain.endIndex && plain.index(after: r.upperBound) < plain.endIndex
                    ? plain[plain.index(after: r.upperBound)] : " "
                let cleanBefore = !before.isNumber && before != "."
                let cleanAfter = !after.isNumber && !(after == "." && afterNext.isNumber)
                if cleanBefore, cleanAfter { return true }
                from = r.upperBound
            }
            return false
        }
    }
}

public enum GrabMatcher {
    public struct Charge: Sendable {
        public var id: String
        public var date: Date
        /// In the currency Grab charged (baht in Thailand), sign ignored.
        public var amount: Double
        /// Other figures the same payment may be quoted in (for example pounds as well as baht).
        public var alternatives: [Double]
        public init(id: String, date: Date, amount: Double, alternatives: [Double] = []) {
            self.id = id
            self.date = date
            self.amount = amount
            self.alternatives = alternatives
        }
    }

    /// Pairs charges with the emails that name their amount, nearest date first,
    /// each email used once. A card charge usually reaches the statement one to
    /// three days after the email, so the window is wider after than before:
    /// the charge may be up to `daysAfter` later or `daysBefore` earlier than the email.
    public static func pairs(charges: [Charge], receipts: [GrabReceipt], daysBefore: Int, daysAfter: Int,
                             usable: (GrabReceipt) -> Bool = { _ in true }) -> [String: GrabReceipt] {
        var out: [String: GrabReceipt] = [:]
        var used = Set<String>()
        let cal = Analytics.calendar
        // Closest dates first: same day, then a day later, a day earlier, two days later…
        let offsets = (-daysBefore...daysAfter).sorted { (abs($0), -$0) < (abs($1), -$1) }
        for offset in offsets {
            for charge in charges.sorted(by: { $0.date < $1.date }) where out[charge.id] == nil {
                let day = cal.startOfDay(for: charge.date)
                let candidate = receipts.first { r in
                    guard !used.contains(r.id), usable(r) else { return false }
                    let gap = cal.dateComponents([.day], from: cal.startOfDay(for: r.date), to: day).day ?? 99
                    return gap == offset && ([charge.amount] + charge.alternatives).contains { $0 != 0 && r.mentions(amount: $0) }
                }
                if let candidate {
                    used.insert(candidate.id)
                    out[charge.id] = candidate
                }
            }
        }
        // Grab sometimes takes one trip in two card charges that reach the statement on the
        // same day (317 = 266 + 51). Pair an unused email with two leftover charges that add up to it.
        for receipt in receipts where !used.contains(receipt.id) && usable(receipt) {
            let near = charges.filter { c in
                guard out[c.id] == nil else { return false }
                let gap = cal.dateComponents([.day], from: cal.startOfDay(for: receipt.date), to: cal.startOfDay(for: c.date)).day ?? 99
                return (-daysBefore...daysAfter).contains(gap)
            }
            search: for (i, first) in near.enumerated() {
                for second in near[(i + 1)...] where cal.isDate(first.date, inSameDayAs: second.date) {
                    for x in [first.amount] + first.alternatives {
                        for y in [second.amount] + second.alternatives where abs(x) + abs(y) >= 50 && receipt.mentions(amount: abs(x) + abs(y)) {
                            used.insert(receipt.id)
                            out[first.id] = receipt
                            out[second.id] = receipt
                            break search
                        }
                    }
                }
            }
        }
        return out
    }

    /// Pairs each card charge with the receipt that names its amount within a
    /// day either side. Each receipt answers one charge; same-day pairs win.
    /// Receipts whose kind is unknown confirm nothing.
    public static func match(charges: [Charge], receipts: [GrabReceipt]) -> [String: SpendCategory] {
        pairs(charges: charges, receipts: receipts, daysBefore: 1, daysAfter: 3) { $0.kind != .unknown }
            .mapValues { $0.kind == .food ? .eatingOut : .transport }
    }
}

public enum HTMLText {
    /// Crude HTML-to-text: drops scripts, styles and tags, decodes common entities.
    public static func strip(_ html: String) -> String {
        var s = html
        for block in ["script", "style", "head"] {
            s = s.replacingOccurrences(of: "<\(block)[^>]*>[\\s\\S]*?</\(block)>", with: " ", options: [.regularExpression, .caseInsensitive])
        }
        s = s.replacingOccurrences(of: "<[^>]+>", with: " ", options: .regularExpression)
        for (entity, char) in ["&nbsp;": " ", "&amp;": "&", "&lt;": "<", "&gt;": ">", "&quot;": "\"", "&#39;": "'", "&#3647;": "฿"] {
            s = s.replacingOccurrences(of: entity, with: char)
        }
        return s.replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression).trimmingCharacters(in: .whitespaces)
    }
}
