import Charts
import MoneyCore
import SwiftData
import SwiftUI

struct CompareView: View {
    @Query private var txns: [Txn]
    @AppStorage(Prefs.moveDateKey) private var moveStamp = 0.0
    @AppStorage(Prefs.baselineIncomeKey) private var baselineIncome = 3000.0
    @AppStorage("tab") private var tab = 0
    @AppStorage(CompareSettings.key) private var excludedRaw = CompareSettings.defaultRaw
    @State private var showSettings = false

    private var excluded: Set<SpendCategory> { CompareSettings.decode(excludedRaw) }

    var body: some View {
        NavigationStack {
            Group {
                if txns.isEmpty {
                    EmptyState()
                } else if moveStamp == 0 {
                    ContentUnavailableView {
                        Label("When did you leave the UK?", systemImage: "airplane.departure")
                    } description: {
                        Text("Set the date on the Import tab to compare life in the UK with life abroad.")
                    } actions: {
                        Button("Set the date") { tab = 4 }.buttonStyle(.borderedProminent)
                    }
                } else {
                    content(CompareSettings.months(txns, excluding: excluded), move: Date(timeIntervalSince1970: moveStamp))
                }
            }
            .navigationTitle("UK vs now")
            .toolbar {
                if !txns.isEmpty, moveStamp != 0 {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button { showSettings = true } label: { Label("Choose what counts", systemImage: "gearshape") }
                    }
                }
            }
            .sheet(isPresented: $showSettings) {
                CompareSettings(txns: txns, move: Date(timeIntervalSince1970: moveStamp))
            }
        }
    }

    private func content(_ complete: [MonthSummary], move: Date) -> some View {
        let c = Analytics.compare(complete, moveDate: move)
        // The complete months after the month of the move.
        let after = complete.filter { $0.month > Analytics.monthStart(move) }
        let range: Range<Date>? = after.first.flatMap { first in
            after.last.map { first.month..<TxnFilter.month($0.month).upperBound }
        }
        return content(c, range: range)
    }

    private func bucketTile(_ bucket: Bucket, _ c: Comparison, range: Range<Date>?, detail: String) -> some View {
        NavigationLink {
            TransactionsView(title: bucket.title, filter: TxnFilter(flow: .spending, excluded: excluded, bucket: bucket, range: range))
        } label: {
            StatTile(title: bucket.title, value: (c.after.byBucket[bucket] ?? 0).pounds, detail: detail, opens: true)
        }
        .buttonStyle(.plain)
    }

    private func content(_ c: Comparison, range: Range<Date>?) -> some View {
        let hasBefore = c.before.months > 0
        let incomeBefore = hasBefore ? c.before.income : baselineIncome
        return ScrollView {
            VStack(spacing: 12) {
                if c.after.months == 0 {
                    Label("No complete month since the move yet. Import more recent statements.", systemImage: "info.circle")
                        .font(.callout).foregroundStyle(.secondary)
                }
                Text("Average month: \(c.before.months) before the move, \(c.after.months) after. Part-covered months and the month of the move are left out.")
                    .font(.caption).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading)
                let off = CompareSettings.order.filter(excluded.contains)
                if !off.isEmpty {
                    Button { showSettings = true } label: {
                        Label("Not counting \(off.map(\.title).joined(separator: ", "))", systemImage: "eye.slash")
                            .font(.caption).multilineTextAlignment(.leading)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }

                let n = Double(c.after.months)
                HStack(spacing: 8) {
                    bucketTile(.londonHome, c, range: range, detail: "per month: mortgage, council tax, bills")
                    bucketTile(.abroad, c, range: range, detail: "per month, all countries")
                }
                .fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 8) {
                    if !excluded.contains(.family) {
                        bucketTile(.family, c, range: range,
                                   detail: "per month · \(((c.after.byBucket[.family] ?? 0) * n).pounds) since the move")
                    }
                    bucketTile(.rest, c, range: range, detail: "per month: subscriptions, shopping, UK spending")
                    if excluded.contains(.family) {
                        StatTile(title: "Total", value: c.after.spending.pounds, detail: "per month, everything counted here")
                    }
                }
                .fixedSize(horizontal: false, vertical: true)
                SlicesCard(title: "Slices since the move", subtitle: "Average per month, wherever it was spent",
                           byCategory: c.after.byCategory, months: c.after.months, range: range, excluded: excluded)
                if hasBefore {
                    let saving = c.before.spending - c.after.spending
                    let extra = c.after.saved - c.before.saved
                    HStack(spacing: 8) {
                        StatTile(title: "Spending change", value: (-saving).signedPounds,
                                 detail: "\(c.after.spending.pounds) now, \(c.before.spending.pounds) in the UK",
                                 tint: saving >= 0 ? Palette.good : Palette.bad)
                        // With categories left out this is not what was really saved, so it says so.
                        StatTile(title: excluded.isEmpty ? "Saved per month" : "Left after these costs", value: c.after.saved.pounds,
                                 detail: "\(extra.signedPounds) vs \(c.before.saved.pounds) before",
                                 tint: extra >= 0 ? Palette.good : Palette.bad)
                    }
                    .fixedSize(horizontal: false, vertical: true)
                }
                HStack(spacing: 8) {
                    StatTile(title: "Income before", value: incomeBefore.pounds,
                             detail: hasBefore ? "per month, from statements" : "per month, your estimate")
                    StatTile(title: "Income now", value: c.after.income.pounds,
                             detail: "\((c.after.income - incomeBefore).signedPounds) per month",
                             tint: c.after.income >= incomeBefore ? Palette.good : Palette.bad)
                }
                .fixedSize(horizontal: false, vertical: true)
                if hasBefore {
                    chart(c)
                    table(c)
                } else {
                    Label("Import statements from before the move to compare spending by type.", systemImage: "info.circle")
                        .font(.callout).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .padding()
        }
        .background(Color(.systemGroupedBackground))
    }

    private func amount(_ a: Averages, _ group: ChartGroup) -> Double {
        a.byCategory.filter { ChartGroup($0.key) == group }.values.reduce(0, +)
    }

    /// Groups with something in them on either side.
    private func groups(_ c: Comparison) -> [ChartGroup] {
        ChartGroup.allCases.filter { abs(amount(c.before, $0)) >= 0.5 || abs(amount(c.after, $0)) >= 0.5 }
    }

    private func chart(_ c: Comparison) -> some View {
        Card(title: "Average monthly spending", subtitle: "In the UK against since the move, in pounds") {
            Chart {
                ForEach(groups(c)) { group in
                    BarMark(x: .value("Pounds", max(0, amount(c.before, group))), y: .value("Type", group.title))
                        .foregroundStyle(by: .value("When", "In the UK"))
                        .position(by: .value("When", "In the UK"))
                        .cornerRadius(3)
                    BarMark(x: .value("Pounds", max(0, amount(c.after, group))), y: .value("Type", group.title))
                        .foregroundStyle(by: .value("When", "Since the move"))
                        .position(by: .value("When", "Since the move"))
                        .cornerRadius(3)
                }
            }
            .chartForegroundStyleScale(["In the UK": Palette.blue, "Since the move": Palette.orange])
            .chartYScale(domain: groups(c).map(\.title))
            .chartXAxis {
                AxisMarks { value in
                    AxisGridLine().foregroundStyle(Palette.grid)
                    AxisValueLabel {
                        if let v = value.as(Double.self) { Text(v.formatted(.currency(code: "GBP").notation(.compactName))) }
                    }
                }
            }
            .chartLegend(position: .top, alignment: .leading)
            .frame(height: CGFloat(groups(c).count) * 42 + 30)
        }
    }

    private func table(_ c: Comparison) -> some View {
        Card(title: "The numbers", subtitle: "Average per month") {
            Grid(alignment: .trailing, horizontalSpacing: 10, verticalSpacing: 8) {
                GridRow {
                    Text("").gridColumnAlignment(.leading)
                    Text("UK"); Text("Now"); Text("Change")
                }
                .font(.caption).foregroundStyle(.secondary)
                ForEach(groups(c)) { group in
                    row(group.title, amount(c.before, group), amount(c.after, group))
                }
                Divider()
                row("Total spending", c.before.spending, c.after.spending).fontWeight(.semibold)
            }
            .font(.callout)
        }
    }

    private func row(_ title: String, _ before: Double, _ after: Double) -> some View {
        GridRow {
            Text(title)
            Text(before.pounds).monospacedDigit()
            Text(after.pounds).monospacedDigit()
            Text((after - before).signedPounds).monospacedDigit()
                .foregroundStyle(after <= before ? Palette.good : Palette.bad)
        }
    }
}

/// The sheet behind the cog on "UK vs now": which categories the comparison counts.
struct CompareSettings: View {
    static let key = "compareExcluded"
    static let defaultRaw = encode(SpendCategory.notCore)
    /// Spending categories, the temporary ones first.
    static let order: [SpendCategory] = {
        let spending = SpendCategory.allCases.filter(\.isSpending)
        return spending.filter(SpendCategory.notCore.contains) + spending.filter { !SpendCategory.notCore.contains($0) }
    }()

    static func encode(_ set: Set<SpendCategory>) -> String { set.map(\.rawValue).sorted().joined(separator: ",") }
    static func decode(_ raw: String) -> Set<SpendCategory> {
        Set(raw.split(separator: ",").compactMap { SpendCategory(rawValue: String($0)) })
    }

    /// Complete months without the excluded categories. Which months are complete is judged
    /// on every transaction, so leaving a category out cannot change the months compared.
    static func months(_ txns: [Txn], excluding excluded: Set<SpendCategory>) -> [MonthSummary] {
        let complete = Set(Snapshot(txns).complete.map(\.month))
        return Snapshot(txns.filter { !excluded.contains($0.category) }).months.filter { complete.contains($0.month) }
    }

    let txns: [Txn]
    let move: Date
    @Environment(\.dismiss) private var dismiss
    @AppStorage(Self.key) private var raw = Self.defaultRaw

    var body: some View {
        let all = Analytics.compare(Self.months(txns, excluding: []), moveDate: move)
        let used = Self.order.filter { abs(all.before.byCategory[$0] ?? 0) >= 0.5 || abs(all.after.byCategory[$0] ?? 0) >= 0.5 }
        let off = Self.decode(raw)
        let before = used.filter { !off.contains($0) }.reduce(0) { $0 + (all.before.byCategory[$1] ?? 0) }
        let after = used.filter { !off.contains($0) }.reduce(0) { $0 + (all.after.byCategory[$1] ?? 0) }
        NavigationStack {
            Form {
                Section {
                    LabeledContent("In the UK", value: before.pounds)
                    LabeledContent("Now", value: after.pounds)
                    LabeledContent("Change", value: (after - before).signedPounds)
                } header: {
                    Text("Per month, with your choices")
                }
                Section {
                    ForEach(used.filter(SpendCategory.notCore.contains)) { toggle($0, all) }
                } header: {
                    Text("One-off or temporary")
                } footer: {
                    Text("Left out to begin with, so the comparison shows core costs.")
                }
                Section("Core costs") {
                    ForEach(used.filter { !SpendCategory.notCore.contains($0) }) { toggle($0, all) }
                }
                Section {
                    Button("Core costs only") { raw = Self.defaultRaw }.disabled(off == SpendCategory.notCore)
                    Button("Count everything") { raw = "" }.disabled(off.isEmpty)
                } footer: {
                    Text("These choices apply only to “UK vs now”.")
                }
            }
            .navigationTitle("What counts")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
        }
        .presentationDetents([.medium, .large])
    }

    private func toggle(_ category: SpendCategory, _ c: Comparison) -> some View {
        Toggle(isOn: Binding(
            get: { !Self.decode(raw).contains(category) },
            set: { on in
                var set = Self.decode(raw)
                if on { set.remove(category) } else { set.insert(category) }
                raw = Self.encode(set)
            }
        )) {
            Label {
                VStack(alignment: .leading, spacing: 1) {
                    Text(category.title)
                    Text("\((c.before.byCategory[category] ?? 0).pounds) in the UK, \((c.after.byCategory[category] ?? 0).pounds) now")
                        .font(.caption).foregroundStyle(.secondary)
                }
            } icon: {
                Image(systemName: category.symbol)
            }
        }
    }
}
