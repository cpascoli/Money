import Foundation

/// Invented transactions for trying the app before real statements are imported.
/// Every description starts with "DEMO" so they can never be mistaken for real data.
public enum DemoData {
    public static let prefix = "DEMO "

    /// 18 months ending at `end`, with the move abroad 9 months before `end`.
    public static func make(end: Date = Date()) -> (transactions: [ParsedTransaction], moveDate: Date) {
        let cal = Analytics.calendar
        let lastMonth = Analytics.monthStart(end)
        let moveDate = cal.date(byAdding: .month, value: -9, to: lastMonth)!
        var out: [ParsedTransaction] = []
        var seed: UInt64 = 42
        func rnd(_ range: ClosedRange<Double>) -> Double {
            seed = seed &* 6364136223846793005 &+ 1442695040888963407
            let unit = Double(seed >> 11) / Double(1 << 53)
            return range.lowerBound + unit * (range.upperBound - range.lowerBound)
        }
        func add(_ month: Date, _ day: Int, _ amount: Double, _ text: String, _ source: Source, _ kind: Kind = .card) {
            let date = cal.date(byAdding: .day, value: day - 1, to: month)!
            guard date <= end else { return }
            let pence = Decimal((amount * 100).rounded()) / 100
            out.append(ParsedTransaction(date: date, amount: pence, description: prefix + text, source: source, kind: kind))
        }

        for offset in stride(from: -17, through: 0, by: 1) {
            let month = cal.date(byAdding: .month, value: offset, to: lastMonth)!
            let abroad = month >= moveDate

            // Income: salary before the move, day-rate invoices after it.
            add(month, 28, abroad ? 450 * rnd(15...21).rounded() : rnd(4000...4400), "ACME LTD INVOICE", .barclays, .other)

            // The London flat costs the same wherever its owner is.
            add(month, 1, -980, "HALIFAX MORTGAGE", .barclays, .directDebit)
            add(month, 3, -130, "LONDON BOROUGH COUNCIL TAX", .barclays, .directDebit)
            add(month, 12, -32, "VODAFONE LTD BROADBAND", .barclays, .directDebit)
            add(month, 12, -24, "VODAFONE LTD MOBILE", .barclays, .directDebit)
            add(month, 15, abroad ? -rnd(20...35) : -rnd(90...150), "OCTOPUS ENERGY", .barclays, .directDebit)

            add(month, 6, -250, "FAMILY ALLOWANCE", .barclays, .transfer)

            // Subscriptions and online shopping on the Barclaycard.
            add(month, 5, -18, "ANTHROPIC CLAUDE", .barclaycard)
            add(month, 7, -20, "OPENAI CHATGPT", .barclaycard)
            add(month, 9, -rnd(15...120), "AMAZON.CO.UK", .barclaycard)

            if abroad {
                add(month, 2, -rnd(600...850), "AIRBNB", .barclaycard)
                if offset % 3 == 0 { add(month, 18, -rnd(90...320), "AIRASIA", .barclaycard) }
                add(month, 1, -1200, "REVOLUT TOP UP", .barclays, .other)
                add(month, 1, 1200, "Top-Up by *1234", .revolut, .topup)
                for day in stride(from: 2, through: 28, by: 2) {
                    add(month, day, -rnd(3...9), "Grab", .revolut)
                    add(month, day, -rnd(4...14), "GrabFood", .revolut)
                }
                for day in [4, 11, 18, 25] {
                    add(month, day, -rnd(15...45), "Tops Market", .revolut)
                    add(month, day + 1, -rnd(12...40), "Somtam Restaurant", .revolut)
                    add(month, day + 2, -rnd(2...6), "7-Eleven", .revolut)
                }
                add(month, 6, -rnd(80...120), "Cash withdrawal at Bangkok Bank", .revolut, .atm)
                add(month, 20, -rnd(80...120), "Cash withdrawal at Kasikorn", .revolut, .atm)
            } else {
                for day in [3, 10, 17, 24] {
                    add(month, day, -rnd(60...110), "TESCO STORES", .barclaycard)
                    add(month, day + 1, -rnd(35...90), "DISHOOM RESTAURANT", .barclaycard)
                    add(month, day + 2, -rnd(12...30), "DELIVEROO", .barclaycard)
                }
                for day in stride(from: 2, through: 26, by: 3) { add(month, day, -rnd(6...11), "TFL TRAVEL CH", .barclaycard) }
                add(month, 14, -rnd(20...45), "UBER TRIP", .barclaycard)
                add(month, 21, -rnd(40...160), "PUB THE CROWN", .barclaycard)
            }
            // The card is cleared in full from the current account each month.
            add(month, 26, -rnd(600...900), "BARCLAYCARD VISA", .barclays, .directDebit)
            add(month, 26, rnd(600...900), "PAYMENT RECEIVED THANK YOU", .barclaycard)
        }
        Importer.assignIDs(&out)
        return (out, moveDate)
    }
}
