import Foundation

/// A categorised transaction in pounds, the unit all the analysis works in.
public struct Entry: Sendable {
    public var date: Date
    /// Signed GBP. Negative is money out.
    public var amount: Double
    public var category: SpendCategory
    public var region: Region

    public init(date: Date, amount: Double, category: SpendCategory, region: Region) {
        self.date = date
        self.amount = amount
        self.category = category
        self.region = region
    }
}

public struct MonthSummary: Identifiable, Sendable {
    public var month: Date
    public var income: Double = 0
    public var spending: Double = 0
    public var byCategory: [SpendCategory: Double] = [:]
    public var byRegion: [Region: Double] = [:]
    public var byBucket: [Bucket: Double] = [:]

    public var id: Date { month }
    public var saved: Double { income - spending }
    public var savingsRate: Double? { income > 0 ? saved / income : nil }

    public func spending(in group: ChartGroup) -> Double {
        byCategory.filter { ChartGroup($0.key) == group }.values.reduce(0, +)
    }
}

public struct Averages: Sendable {
    public var months: Int = 0
    public var income: Double = 0
    public var spending: Double = 0
    public var byCategory: [SpendCategory: Double] = [:]
    public var byRegion: [Region: Double] = [:]
    public var byBucket: [Bucket: Double] = [:]
    public var saved: Double { income - spending }
    public var savingsRate: Double? { income > 0 ? saved / income : nil }
}

public struct Comparison: Sendable {
    public var before: Averages
    public var after: Averages
}

public enum Analytics {
    public static var calendar: Calendar = {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "UTC")!
        return c
    }()

    public static func monthStart(_ date: Date) -> Date {
        calendar.date(from: calendar.dateComponents([.year, .month], from: date)) ?? date
    }

    /// One summary per calendar month, oldest first, including empty months in between.
    /// Refunds reduce spending in their category; transfers are ignored.
    public static func monthly(_ entries: [Entry], moveDate: Date? = nil) -> [MonthSummary] {
        var map: [Date: MonthSummary] = [:]
        for e in entries where e.category != .transfer {
            let month = monthStart(e.date)
            var s = map[month] ?? MonthSummary(month: month)
            if e.category == .income {
                s.income += e.amount
            } else {
                s.spending -= e.amount
                s.byCategory[e.category, default: 0] -= e.amount
                s.byRegion[e.region, default: 0] -= e.amount
                if let bucket = Bucket(category: e.category, region: e.region, date: e.date, moveDate: moveDate) {
                    s.byBucket[bucket, default: 0] -= e.amount
                }
            }
            map[month] = s
        }
        guard let first = map.keys.min(), let last = map.keys.max() else { return [] }
        var out: [MonthSummary] = []
        var month = first
        while month <= last {
            out.append(map[month] ?? MonthSummary(month: month))
            month = calendar.date(byAdding: .month, value: 1, to: month)!
        }
        return out
    }

    public static func average(_ months: [MonthSummary]) -> Averages {
        var a = Averages(months: months.count)
        guard !months.isEmpty else { return a }
        let n = Double(months.count)
        a.income = months.reduce(0) { $0 + $1.income } / n
        a.spending = months.reduce(0) { $0 + $1.spending } / n
        for m in months {
            for (k, v) in m.byCategory { a.byCategory[k, default: 0] += v / n }
            for (k, v) in m.byRegion { a.byRegion[k, default: 0] += v / n }
            for (k, v) in m.byBucket { a.byBucket[k, default: 0] += v / n }
        }
        return a
    }

    /// Months that are complete in the data: the first and last months are
    /// dropped when the statements start or stop part-way through them.
    public static func completeMonths(_ months: [MonthSummary], firstDate: Date, lastDate: Date) -> [MonthSummary] {
        months.filter { m in
            let end = calendar.date(byAdding: .month, value: 1, to: m.month)!
            let startsCovered = firstDate < calendar.date(byAdding: .day, value: 5, to: m.month)!
            let endsCovered = lastDate >= calendar.date(byAdding: .day, value: -4, to: end)!
            return startsCovered && endsCovered
        }
    }

    /// Average month before the move against the average month after it. The
    /// month of the move itself belongs to neither side.
    public static func compare(_ months: [MonthSummary], moveDate: Date) -> Comparison {
        let moveMonth = monthStart(moveDate)
        return Comparison(before: average(months.filter { $0.month < moveMonth }),
                          after: average(months.filter { $0.month > moveMonth }))
    }
}

extension Analytics {
    /// Splits a cost paid up front into equal monthly parts, the first on the
    /// payment date and the rest on the first of each following month. Parts
    /// that would fall after `until` are left out, so no future months appear.
    public static func spread(_ entry: Entry, over months: Int, until: Date) -> [Entry] {
        guard months > 1 else { return [entry] }
        let first = monthStart(entry.date)
        return (0..<months).compactMap { i in
            let date = i == 0 ? entry.date : calendar.date(byAdding: .month, value: i, to: first)!
            guard date <= until else { return nil }
            return Entry(date: date, amount: entry.amount / Double(months), category: entry.category, region: entry.region)
        }
    }

    /// How many of a spread payment's monthly parts fall inside `range`.
    public static func spreadParts(of date: Date, over months: Int, in range: Range<Date>) -> Int {
        let first = monthStart(date)
        return (0..<max(1, months)).filter { i in
            range.contains(i == 0 ? date : calendar.date(byAdding: .month, value: i, to: first)!)
        }.count
    }
}

/// Grab statements do not say whether a charge was a meal or a ride, and carry
/// no time of day. First guess, to be confirmed by the user: on a working day
/// the largest unlabelled Grab charge is lunch; every other one is a ride.
public enum GrabHeuristic {
    public static func guess(_ rows: [(id: String, date: Date, amount: Double)]) -> [String: SpendCategory] {
        var out: [String: SpendCategory] = [:]
        let days = Dictionary(grouping: rows) { Analytics.calendar.startOfDay(for: $0.date) }
        for (day, charges) in days {
            for c in charges { out[c.id] = .transport }
            let weekday = Analytics.calendar.component(.weekday, from: day)
            guard (2...6).contains(weekday), let lunch = charges.filter({ $0.amount < 0 }).min(by: { $0.amount < $1.amount })
            else { continue }
            out[lunch.id] = .eatingOut
        }
        return out
    }
}
