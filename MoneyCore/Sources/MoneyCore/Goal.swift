import Foundation

/// A savings target for one calendar year.
public struct GoalPlan: Sendable, Equatable {
    public var year: Int
    public var target: Double
    public var dayRate: Double
    /// What the user expects to spend in a typical month; used to turn "save this much" into "work this many days".
    public var monthlyBudget: Double

    /// Days to invoice in an average month for the whole plan to work: (target / 12 + budget) / day rate.
    public var plannedDaysPerMonth: Double { dayRate > 0 ? (target / 12 + monthlyBudget) / dayRate : 0 }

    public init(year: Int, target: Double, dayRate: Double, monthlyBudget: Double) {
        self.year = year
        self.target = target
        self.dayRate = dayRate
        self.monthlyBudget = monthlyBudget
    }
}

public struct GoalMonth: Identifiable, Sendable {
    public var month: Date
    public var income: Double
    public var spending: Double
    /// Income divided by the day rate: the working days that month's income pays for.
    public var days: Double
    /// Saved from January to the end of this month.
    public var cumulative: Double
    /// Where the running total should be by the end of this month to hit the target in equal steps.
    public var pace: Double
    public var hasData: Bool
    /// False for a month the statements only partly cover.
    public var isComplete: Bool

    public var id: Date { month }
    public var saved: Double { income - spending }
}

public struct GoalStatus: Sendable {
    /// Always twelve entries, January to December.
    public var months: [GoalMonth]
    public var completeMonths: Int
    /// Saved in complete months only; a month in progress is not judged.
    public var saved: Double
    /// Where `saved` should be after `completeMonths` months.
    public var expected: Double
    public var monthsLeft: Int
    /// What must be saved in each remaining month to reach the target.
    public var neededPerMonth: Double
    /// Days to invoice in each remaining month, given the monthly budget.
    public var neededDaysPerMonth: Double
    /// Year-end total if the remaining months match the average so far; nil before the first complete month.
    public var projected: Double?

    /// Days of income in complete months so far.
    public var daysSoFar: Double { months.filter(\.isComplete).reduce(0) { $0 + $1.days } }
    /// Average paid days per complete month; nil before the first one.
    public var averageDays: Double? { completeMonths > 0 ? daysSoFar / Double(completeMonths) : nil }

    public var aheadBy: Double { saved - expected }
    public var onTrack: Bool { saved >= expected }
}

extension Analytics {
    /// Progress towards `plan` from monthly summaries. `complete` holds the months the statements fully cover.
    public static func goal(_ plan: GoalPlan, months: [MonthSummary], complete: Set<Date>) -> GoalStatus {
        var rows: [GoalMonth] = []
        var running = 0.0
        var saved = 0.0
        var completeCount = 0
        for index in 0..<12 {
            let month = calendar.date(from: DateComponents(year: plan.year, month: index + 1, day: 1))!
            let summary = months.first { $0.month == month }
            let isComplete = complete.contains(month)
            running += summary?.saved ?? 0
            if isComplete {
                saved += summary?.saved ?? 0
                completeCount += 1
            }
            rows.append(GoalMonth(month: month, income: summary?.income ?? 0, spending: summary?.spending ?? 0,
                                  days: plan.dayRate > 0 ? (summary?.income ?? 0) / plan.dayRate : 0, cumulative: running,
                                  pace: plan.target * Double(index + 1) / 12, hasData: summary != nil, isComplete: isComplete))
        }
        let left = 12 - completeCount
        let needed = left > 0 ? (plan.target - saved) / Double(left) : 0
        return GoalStatus(months: rows, completeMonths: completeCount, saved: saved,
                          expected: plan.target * Double(completeCount) / 12, monthsLeft: left, neededPerMonth: needed,
                          neededDaysPerMonth: plan.dayRate > 0 ? max(0, needed + plan.monthlyBudget) / plan.dayRate : 0,
                          projected: completeCount > 0 ? saved + saved / Double(completeCount) * Double(left) : nil)
    }
}

/// Days that can be invoiced: weekdays that are not bank holidays in England.
public enum WorkCalendar {
    public static func bankHolidays(year: Int) -> Set<Date> {
        let cal = Analytics.calendar
        func date(_ month: Int, _ day: Int) -> Date { cal.date(from: DateComponents(year: year, month: month, day: day))! }
        func weekday(_ d: Date) -> Int { cal.component(.weekday, from: d) } // 1 = Sunday … 7 = Saturday
        func add(_ d: Date, _ days: Int) -> Date { cal.date(byAdding: .day, value: days, to: d)! }
        func firstMonday(_ month: Int) -> Date { add(date(month, 1), (9 - weekday(date(month, 1))) % 7) }
        func lastMonday(_ month: Int) -> Date {
            let end = add(cal.date(byAdding: .month, value: 1, to: date(month, 1))!, -1)
            return add(end, -((weekday(end) + 5) % 7))
        }
        // Easter Sunday, by the anonymous Gregorian algorithm.
        let a = year % 19, b = year / 100, c = year % 100
        let h = (19 * a + b - b / 4 - (b - (b + 8) / 25 + 1) / 3 + 15) % 30
        let l = (32 + 2 * (b % 4) + 2 * (c / 4) - h - c % 4) % 7
        let m = (a + 11 * h + 22 * l) / 451
        let easter = date((h + l - 7 * m + 114) / 31, (h + l - 7 * m + 114) % 31 + 1)

        var out: Set<Date> = [add(easter, -2), add(easter, 1), firstMonday(5), lastMonday(5), lastMonday(8)]
        // A holiday that falls on a weekend moves to the next free weekday.
        let newYear = date(1, 1)
        out.insert(weekday(newYear) == 7 ? add(newYear, 2) : weekday(newYear) == 1 ? add(newYear, 1) : newYear)
        switch weekday(date(12, 25)) {
        case 6: out.formUnion([date(12, 25), date(12, 28)])  // Friday, Boxing Day on Saturday moves to Monday
        case 7: out.formUnion([date(12, 27), date(12, 28)])  // Saturday and Sunday move to Monday and Tuesday
        case 1: out.formUnion([date(12, 26), date(12, 27)])  // Sunday moves to Tuesday; Boxing Day stays Monday
        default: out.formUnion([date(12, 25), date(12, 26)])
        }
        return out
    }

    /// Invoiceable days from `from` to `through`, both included.
    public static func workingDays(from: Date, through: Date) -> Int {
        let cal = Analytics.calendar
        var count = 0
        var day = cal.startOfDay(for: from)
        var holidays: [Int: Set<Date>] = [:]
        while day <= through {
            let year = cal.component(.year, from: day)
            if holidays[year] == nil { holidays[year] = bankHolidays(year: year) }
            let weekday = cal.component(.weekday, from: day)
            if weekday != 1, weekday != 7, !holidays[year]!.contains(day) { count += 1 }
            day = cal.date(byAdding: .day, value: 1, to: day)!
        }
        return count
    }

    public static func workingDays(year: Int) -> Int {
        let cal = Analytics.calendar
        return workingDays(from: cal.date(from: DateComponents(year: year, month: 1, day: 1))!,
                           through: cal.date(from: DateComponents(year: year, month: 12, day: 31))!)
    }
}
