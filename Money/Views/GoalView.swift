import Charts
import MoneyCore
import SwiftData
import SwiftUI

/// The goal's settings, shared by the Overview card and the goal screen.
struct GoalSettings {
    @AppStorage("goalYear") var year = 2027
    @AppStorage("goalTarget") var target = 20_000.0
    @AppStorage("goalDayRate") var dayRate = 300.0
    @AppStorage("goalBudget") var budget = 2_000.0

    var plan: GoalPlan { GoalPlan(year: year, target: target, dayRate: dayRate, monthlyBudget: budget) }
}

func goalStatus(_ plan: GoalPlan, _ snapshot: Snapshot) -> GoalStatus {
    Analytics.goal(plan, months: snapshot.months, complete: Set(snapshot.complete.map(\.month)))
}

extension Double {
    var days: String { formatted(.number.precision(.fractionLength(1))) }
}

/// The compact version shown at the top of Overview.
struct GoalCard: View {
    let snapshot: Snapshot
    private var settings = GoalSettings()

    init(snapshot: Snapshot) { self.snapshot = snapshot }

    var body: some View {
        let plan = settings.plan
        let status = goalStatus(plan, snapshot)
        NavigationLink { GoalView() } label: {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("\(String(plan.year)) goal: save \(plan.target.pounds)").font(.headline)
                    Spacer()
                    Image(systemName: "chevron.right").font(.caption2).foregroundStyle(.tertiary)
                }
                ProgressView(value: min(max(status.saved / max(plan.target, 1), 0), 1)).tint(Palette.blue)
                if status.completeMonths == 0 {
                    Text("Starts with January \(String(plan.year)). Needs \(plan.plannedDaysPerMonth.days) paid days a month.")
                        .font(.caption).foregroundStyle(.secondary)
                } else {
                    Label("\(status.saved.pounds) saved after \(status.completeMonths) month\(status.completeMonths == 1 ? "" : "s"): \(abs(status.aheadBy).pounds) \(status.onTrack ? "ahead of" : "behind") pace",
                          systemImage: status.onTrack ? "checkmark.circle" : "exclamationmark.triangle")
                        .font(.caption).foregroundStyle(status.onTrack ? Palette.good : Palette.bad)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(14)
            .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 14))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

struct GoalView: View {
    @Query private var txns: [Txn]
    @AppStorage("goalYear") private var year = 2027
    @AppStorage("goalTarget") private var target = 20_000.0
    @AppStorage("goalDayRate") private var dayRate = 300.0
    @AppStorage("goalBudget") private var budget = 2_000.0

    var body: some View {
        let plan = GoalPlan(year: year, target: target, dayRate: dayRate, monthlyBudget: budget)
        let snapshot = Snapshot(txns)
        let status = goalStatus(plan, snapshot)
        ScrollView {
            VStack(spacing: 12) {
                headline(plan, status)
                daysTiles(plan, status)
                if status.completeMonths == 0 { recentPace(plan, snapshot) }
                chart(plan, status)
                table(plan, status)
                settings(plan)
            }
            .padding()
        }
        .background(Color(.systemGroupedBackground))
        .navigationTitle("\(String(year)) savings goal")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func headline(_ plan: GoalPlan, _ s: GoalStatus) -> some View {
        Card(title: "\(s.saved.pounds) of \(plan.target.pounds)",
             subtitle: s.completeMonths == 0 ? "No complete month of \(String(plan.year)) yet"
                 : "Saved in \(s.completeMonths) complete month\(s.completeMonths == 1 ? "" : "s"); income minus everything spent") {
            ProgressView(value: min(max(s.saved / max(plan.target, 1), 0), 1)).tint(Palette.blue)
            if s.completeMonths > 0 {
                Label("\(abs(s.aheadBy).pounds) \(s.onTrack ? "ahead of" : "behind") where you should be by now (\(s.expected.pounds))",
                      systemImage: s.onTrack ? "checkmark.circle" : "exclamationmark.triangle")
                    .font(.callout).foregroundStyle(s.onTrack ? Palette.good : Palette.bad)
                if let projected = s.projected {
                    Text("At the pace so far you would finish the year with \(projected.pounds).")
                        .font(.callout).foregroundStyle(.secondary)
                }
            }
            if s.monthsLeft > 0 {
                Text("To get there: save \(s.neededPerMonth.pounds) in each of the \(s.monthsLeft) month\(s.monthsLeft == 1 ? "" : "s") left.")
                    .font(.callout).foregroundStyle(.secondary)
            }
        }
    }

    private func daysTiles(_ plan: GoalPlan, _ s: GoalStatus) -> some View {
        let planned = plan.plannedDaysPerMonth
        return VStack(spacing: 8) {
            HStack(spacing: 8) {
                StatTile(title: "Planned days a month", value: planned.days,
                         detail: "\((planned * 12).formatted(.number.precision(.fractionLength(0)))) days over the year")
                if let average = s.averageDays {
                    StatTile(title: "Your average so far", value: average.days,
                             detail: average >= planned ? "\((average - planned).days) days a month above plan"
                                 : "\((planned - average).days) days a month below plan",
                             tint: average >= planned ? Palette.good : Palette.bad)
                } else {
                    StatTile(title: "Your average so far", value: "–", detail: "Shown after the first complete month")
                }
            }
            .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 8) {
                StatTile(title: "Days paid so far", value: s.daysSoFar.days,
                         detail: "of \((planned * 12).formatted(.number.precision(.fractionLength(0)))) planned")
                StatTile(title: "Needed from now", value: s.monthsLeft > 0 ? s.neededDaysPerMonth.days : "–",
                         detail: "days a month, if you spend \(plan.monthlyBudget.pounds) a month")
            }
            .fixedSize(horizontal: false, vertical: true)
            daysOff(plan, s)
            Text("Days are income divided by your day rate, so they follow when invoices are paid, not when the work was done.")
                .font(.caption).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    /// How much time off the plan leaves: invoiceable days (weekdays that are not bank
    /// holidays in England) minus the days the plan needs.
    private func daysOff(_ plan: GoalPlan, _ s: GoalStatus) -> some View {
        let available = WorkCalendar.workingDays(year: plan.year)
        let needed = plan.plannedDaysPerMonth * 12
        let stillNeeded = max(0, needed - s.daysSoFar)
        // Working days in the months not yet complete.
        let cal = Analytics.calendar
        let firstOpen = cal.date(from: DateComponents(year: plan.year, month: s.completeMonths + 1, day: 1))!
        let yearEnd = cal.date(from: DateComponents(year: plan.year, month: 12, day: 31))!
        let left = s.monthsLeft > 0 ? WorkCalendar.workingDays(from: firstOpen, through: yearEnd) : 0
        return HStack(spacing: 8) {
            StatTile(title: "Days off in the plan", value: (Double(available) - needed).formatted(.number.precision(.fractionLength(0))),
                     detail: "of \(available) working days (no weekends or UK bank holidays)")
            StatTile(title: "Days off still available", value: (Double(left) - stillNeeded).formatted(.number.precision(.fractionLength(0))),
                     detail: "\(left) working days left, \(stillNeeded.formatted(.number.precision(.fractionLength(0)))) still to invoice",
                     tint: Double(left) >= stillNeeded ? nil : Palette.bad)
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    /// Before the goal year starts: what the last three complete months would mean for it.
    private func recentPace(_ plan: GoalPlan, _ snapshot: Snapshot) -> some View {
        let recent = Array(snapshot.complete.suffix(3))
        let a = Analytics.average(recent)
        return Card(title: "Your recent pace", subtitle: recent.isEmpty ? "No complete months yet"
            : "Average of \(recent.first!.month.shortMonth) – \(recent.last!.month.shortMonth), everything counted") {
            if !recent.isEmpty {
                paceRow("Paid days a month", (plan.dayRate > 0 ? a.income / plan.dayRate : 0).days)
                paceRow("Income", a.income.pounds)
                paceRow("Spent", a.spending.pounds)
                paceRow("Saved", a.saved.pounds)
                Text("Twelve months like these would save \((a.saved * 12).pounds).").font(.callout).foregroundStyle(.secondary)
            }
        }
    }

    private func paceRow(_ title: String, _ value: String) -> some View {
        HStack {
            Text(title)
            Spacer()
            Text(value).monospacedDigit()
        }
    }

    private func chart(_ plan: GoalPlan, _ s: GoalStatus) -> some View {
        Card(title: "Running total", subtitle: "Saved since January against an even pace to \(plan.target.pounds), in pounds") {
            Chart {
                ForEach(s.months) { m in
                    LineMark(x: .value("Month", m.month, unit: .month), y: .value("Pounds", m.pace))
                        .foregroundStyle(by: .value("Line", "Even pace"))
                        .lineStyle(StrokeStyle(lineWidth: 2, dash: [5, 4]))
                }
                ForEach(s.months.filter(\.hasData)) { m in
                    LineMark(x: .value("Month", m.month, unit: .month), y: .value("Pounds", m.cumulative))
                        .foregroundStyle(by: .value("Line", "Saved"))
                        .lineStyle(StrokeStyle(lineWidth: 2))
                    PointMark(x: .value("Month", m.month, unit: .month), y: .value("Pounds", m.cumulative))
                        .foregroundStyle(by: .value("Line", "Saved"))
                        .symbolSize(m.isComplete ? 60 : 24)
                }
            }
            .chartForegroundStyleScale(["Saved": Palette.blue, "Even pace": Palette.neutral])
            .monthAxes()
            .frame(height: 220)
        }
    }

    private func table(_ plan: GoalPlan, _ s: GoalStatus) -> some View {
        Card(title: "Month by month", subtitle: "Days at \(plan.dayRate.pounds) a day · total against the pace for that month") {
            Grid(alignment: .trailing, horizontalSpacing: 8, verticalSpacing: 7) {
                GridRow {
                    Text("").gridColumnAlignment(.leading)
                    Text("Days"); Text("Income"); Text("Spent"); Text("Saved"); Text("Total")
                }
                .font(.caption2).foregroundStyle(.secondary)
                ForEach(s.months) { m in
                    GridRow {
                        Text(m.month.formatted(.dateTime.month(.abbreviated).timeZone(utc: true)) + (m.hasData && !m.isComplete ? "*" : ""))
                        if m.hasData {
                            Text(m.days.days)
                            Text(m.income.pounds)
                            Text(m.spending.pounds)
                            Text(m.saved.pounds)
                            if m.isComplete {
                                HStack(spacing: 2) {
                                    Image(systemName: m.cumulative >= m.pace ? "checkmark.circle" : "exclamationmark.triangle")
                                        .accessibilityLabel(m.cumulative >= m.pace ? "On pace" : "Behind pace")
                                    Text(m.cumulative.pounds)
                                }
                                    .foregroundStyle(m.cumulative >= m.pace ? Palette.good : Palette.bad)
                            } else {
                                Text(m.cumulative.pounds).foregroundStyle(.secondary)
                            }
                        } else {
                            Text("–"); Text("–"); Text("–"); Text("–")
                            Text(m.pace.pounds).foregroundStyle(.tertiary)
                        }
                    }
                    .monospacedDigit()
                }
            }
            .font(.caption)
            .lineLimit(1)
            .minimumScaleFactor(0.6)
            Text("Months without data show the total you need to have reached by then. * marks a month still in progress, which is not judged yet.")
                .font(.caption2).foregroundStyle(.secondary)
        }
    }

    private func settings(_ plan: GoalPlan) -> some View {
        Card(title: "The plan", subtitle: "Change any figure and everything above follows") {
            field("Save", $target)
            field("Day rate", $dayRate)
            field("Monthly spending you expect", $budget)
            HStack {
                Text("Year")
                Spacer()
                Picker("Year", selection: $year) {
                    ForEach(2026...2030, id: \.self) { Text(String($0)).tag($0) }
                }
                .labelsHidden()
            }
        }
    }

    private func field(_ title: String, _ value: Binding<Double>) -> some View {
        HStack {
            Text(title)
            Spacer()
            TextField(title, value: value, format: .currency(code: "GBP").precision(.fractionLength(0)))
                .keyboardType(.numberPad).multilineTextAlignment(.trailing).frame(maxWidth: 140)
        }
    }
}
