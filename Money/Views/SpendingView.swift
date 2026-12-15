import Charts
import MoneyCore
import SwiftData
import SwiftUI

enum Period: String, CaseIterable, Identifiable {
    case current = "Current month", last = "Last month", three = "Last 3 months", six = "Last 6 months"
    case twelve = "Last 12 months", sinceMove = "Since leaving the UK", all = "All time"
    var id: String { rawValue }

    /// `all` is every month with data; `complete` leaves out months the statements only partly
    /// cover; `current` is the month still in progress. "Last N months" count complete months only,
    /// so a half-finished month never drags the average down.
    func months(all: [MonthSummary], complete: [MonthSummary], current: Date?) -> [MonthSummary] {
        switch self {
        case .current: return all.filter { $0.month == current }
        case .last: return Array(complete.suffix(1))
        case .three: return Array(complete.suffix(3))
        case .six: return Array(complete.suffix(6))
        case .twelve: return Array(complete.suffix(12))
        case .sinceMove:
            guard let move = Prefs.moveDate else { return all }
            return all.filter { $0.month >= Analytics.monthStart(move) }
        case .all: return all
        }
    }
}

struct SpendingView: View {
    @Query private var txns: [Txn]
    @AppStorage("spendingPeriod") private var period = Period.three
    @AppStorage("spendingRegion") private var regionFilter = ""
    @AppStorage("spendingBucket") private var bucketFilter = ""
    /// Categories switched off, as raw values joined by commas. They stay listed but leave the totals.
    @AppStorage("spendingExcluded") private var excludedRaw = ""

    private var excluded: Set<SpendCategory> {
        Set(excludedRaw.split(separator: ",").compactMap { SpendCategory(rawValue: String($0)) })
    }

    private func setExcluded(_ set: Set<SpendCategory>) {
        excludedRaw = set.map(\.rawValue).sorted().joined(separator: ",")
    }

    private func toggle(_ category: SpendCategory) {
        var set = excluded
        if set.contains(category) { set.remove(category) } else { set.insert(category) }
        setExcluded(set)
    }

    var body: some View {
        let region = Region(rawValue: regionFilter)
        let bucket = Bucket(rawValue: bucketFilter)
        let move = Prefs.moveDate
        let shown = txns.filter { (region == nil || $0.region == region) && (bucket == nil || $0.bucket(move) == bucket) }
        // Coverage comes from all transactions, so a filter cannot make a month look complete or not.
        let coverage = Snapshot(txns)
        let filtered = Snapshot(shown).months
        let complete = coverage.first.flatMap { first in
            coverage.last.map { Analytics.completeMonths(filtered, firstDate: first, lastDate: $0) }
        } ?? []
        let inProgress = coverage.last.map(Analytics.monthStart).flatMap { m in coverage.complete.contains { $0.month == m } ? nil : m }
        let months = period.months(all: filtered, complete: complete, current: inProgress)
        let span = months.first.map { first in
            months.count == 1 ? first.month.monthTitle : "\(first.month.shortMonth) – \(months.last!.month.shortMonth)"
        } ?? "No complete month yet"
        let off = excluded
        let totals = totals(months)
        let total = totals.filter { !off.contains($0.category) }.reduce(0) { $0 + $1.amount }
        let offShown = totals.filter { off.contains($0.category) }
        // The chart follows the same choice: switched-off categories are taken out of each month.
        let charted = months.map { m -> MonthSummary in
            var copy = m
            copy.byCategory = m.byCategory.filter { !off.contains($0.key) }
            return copy
        }
        NavigationStack {
            Group {
                if txns.isEmpty {
                    EmptyState()
                } else {
                    ScrollView {
                        VStack(spacing: 12) {
                            HStack(spacing: 8) {
                                StatTile(title: "Spent", value: total.pounds,
                                         detail: period == .current ? "\(span), so far" : span)
                                StatTile(title: "Per month", value: (months.isEmpty ? 0 : total / Double(months.count)).pounds,
                                         detail: period == .current ? "Month still in progress"
                                             : "Average over \(months.count) month\(months.count == 1 ? "" : "s")")
                            }
                            .fixedSize(horizontal: false, vertical: true)
                            if !offShown.isEmpty {
                                HStack(alignment: .firstTextBaseline) {
                                    Label("Not counting \(offShown.map(\.category.title).joined(separator: ", ")) (\(offShown.reduce(0) { $0 + $1.amount }.pounds))",
                                          systemImage: "eye.slash")
                                        .font(.caption).foregroundStyle(.secondary)
                                    Spacer()
                                    Button("Count everything") { setExcluded([]) }.font(.caption)
                                }
                            }
                            if months.count > 1 { stackedChart(charted) }
                            categoryList(totals, total: total, months: months, region: region, bucket: bucket)
                            countryCard(shown.filter { !off.contains($0.category) }, months: months)
                        }
                        .padding()
                    }
                    .background(Color(.systemGroupedBackground))
                }
            }
            .navigationTitle("Spending")
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Menu {
                        Picker("Group", selection: $bucketFilter) {
                            Text("All spending").tag("")
                            ForEach(Bucket.allCases) { Text($0.title).tag($0.rawValue) }
                        }
                        Picker("Region", selection: $regionFilter) {
                            Text("Everywhere").tag("")
                            ForEach(Region.allCases) { Text($0.title).tag($0.rawValue) }
                        }
                    } label: {
                        Label([bucket?.title, region?.title].compactMap { $0 }.joined(separator: " · ").ifEmpty("All spending"),
                              systemImage: "line.3.horizontal.decrease.circle")
                            .labelStyle(.titleAndIcon)
                    }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Picker("Period", selection: $period) {
                        ForEach(Period.allCases) { Text($0.rawValue).tag($0) }
                    }
                }
            }
        }
    }

    private func totals(_ months: [MonthSummary]) -> [(category: SpendCategory, amount: Double)] {
        var sums: [SpendCategory: Double] = [:]
        for m in months { for (k, v) in m.byCategory { sums[k, default: 0] += v } }
        return sums.map { ($0.key, $0.value) }.filter { abs($0.amount) >= 0.5 }.sorted { $0.amount > $1.amount }
    }

    private func stackedChart(_ months: [MonthSummary]) -> some View {
        Card(title: "By month", subtitle: "Spending by type, in pounds") {
            Chart {
                ForEach(months) { m in
                    ForEach(ChartGroup.allCases) { group in
                        BarMark(x: .value("Month", m.month, unit: .month),
                                y: .value("Pounds", max(0, m.spending(in: group))), width: .ratio(0.6))
                            .foregroundStyle(by: .value("Type", group.title))
                    }
                }
            }
            .chartForegroundStyleScale(domain: ChartGroup.allCases.map(\.title), range: ChartGroup.allCases.map { Palette.color($0) })
            .monthAxes()
            .frame(height: 260)
        }
    }

    private func categoryList(_ totals: [(category: SpendCategory, amount: Double)], total: Double,
                              months: [MonthSummary], region: Region?, bucket: Bucket?) -> some View {
        let off = excluded
        let largest = max(totals.first?.amount ?? 1, 1)
        let range = months.first.flatMap { first in
            months.last.map { first.month..<Analytics.calendar.date(byAdding: .month, value: 1, to: $0.month)! }
        }
        return Card(title: "By category", subtitle: "Tap the tick to leave a category out of the totals. Tap a row to see its transactions.") {
            if totals.isEmpty { Text("Nothing spent in this period.").foregroundStyle(.secondary) }
            ForEach(totals, id: \.category) { row in
                let isOff = off.contains(row.category)
                HStack(spacing: 4) {
                    Button { toggle(row.category) } label: {
                        Image(systemName: isOff ? "circle" : "checkmark.circle.fill")
                            .font(.title3)
                            .foregroundStyle(isOff ? AnyShapeStyle(.tertiary) : AnyShapeStyle(Palette.blue))
                            .frame(width: 30, height: 36)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(isOff ? "Count \(row.category.title)" : "Leave out \(row.category.title)")
                    NavigationLink {
                        TransactionsView(title: row.category.title,
                                         filter: TxnFilter(categories: [row.category], region: region, bucket: bucket, range: range))
                    } label: {
                        VStack(spacing: 5) {
                            HStack {
                                Label(row.category.title, systemImage: row.category.symbol).labelStyle(.titleAndIcon)
                                    .lineLimit(1).minimumScaleFactor(0.75)
                                Spacer()
                                Text(row.amount.pounds).monospacedDigit().strikethrough(isOff)
                                Text(isOff ? "off" : total > 0 ? (row.amount / total).formatted(.percent.precision(.fractionLength(0))) : "")
                                    .font(.caption).foregroundStyle(.secondary).frame(width: 38, alignment: .trailing)
                                Image(systemName: "chevron.right").font(.caption2).foregroundStyle(.tertiary)
                            }
                            GeometryReader { geo in
                                RoundedRectangle(cornerRadius: 3)
                                    .fill(isOff ? Palette.neutral.opacity(0.4) : Palette.color(ChartGroup(row.category)))
                                    .frame(width: max(3, geo.size.width * max(0, row.amount) / largest))
                            }
                            .frame(height: 6)
                        }
                        .padding(.vertical, 3)
                        .opacity(isOff ? 0.55 : 1)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
                .contextMenu {
                    Button { toggle(row.category) } label: {
                        Label(isOff ? "Count \(row.category.title)" : "Leave out \(row.category.title)", systemImage: isOff ? "eye" : "eye.slash")
                    }
                    Button { setExcluded(Set(totals.map(\.category)).subtracting([row.category])) } label: {
                        Label("Count only \(row.category.title)", systemImage: "scope")
                    }
                    Button { setExcluded([]) } label: { Label("Count everything", systemImage: "checklist") }
                }
            }
        }
    }

    /// Spending by the merchant's country, where the statement names one.
    private func countryCard(_ shown: [Txn], months: [MonthSummary]) -> some View {
        var sums: [String: Double] = [:]
        if let first = months.first?.month, let last = months.last?.month,
           let end = Analytics.calendar.date(byAdding: .month, value: 1, to: last) {
            for t in shown where t.category.isSpending && t.date >= first && t.date < end {
                sums[t.country, default: 0] -= t.amount
            }
        }
        let rows = sums.filter { abs($0.value) >= 0.5 }.sorted { $0.value > $1.value }
        let largest = max(rows.first?.value ?? 1, 1)
        return Card(title: "By country", subtitle: "Where the merchant is. Prepaid bookings such as Airbnb do not state one.") {
            ForEach(rows, id: \.key) { row in
                VStack(spacing: 5) {
                    HStack {
                        Text(Self.countryName(row.key))
                        Spacer()
                        Text(row.value.pounds).monospacedDigit()
                    }
                    GeometryReader { geo in
                        RoundedRectangle(cornerRadius: 3).fill(Palette.blue)
                            .frame(width: max(3, geo.size.width * max(0, row.value) / largest))
                    }
                    .frame(height: 6)
                }
                .padding(.vertical, 3)
            }
        }
    }

    static func countryName(_ code: String) -> String {
        switch code {
        case "": return "Not stated"
        case "EU": return "Eurozone (country not stated)"
        case "GB": return "United Kingdom"
        default: return Locale.current.localizedString(forRegionCode: code) ?? code
        }
    }
}

extension String {
    func ifEmpty(_ fallback: String) -> String { isEmpty ? fallback : self }
}
