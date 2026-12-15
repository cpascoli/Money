import Charts
import MoneyCore
import SwiftData
import SwiftUI

struct OverviewView: View {
    @Query private var txns: [Txn]
    @State private var picked: Date?

    var body: some View {
        let snapshot = Snapshot(txns)
        let months = Array(snapshot.months.suffix(12))
        NavigationStack {
            Group {
                // Open on the newest month the statements cover in full.
                if let latest = months.last(where: { m in snapshot.complete.contains { $0.month == m.month } }) ?? months.last {
                    let selected = months.first { $0.month == picked.map(Analytics.monthStart) } ?? latest
                    ScrollView {
                        VStack(spacing: 12) {
                            GoalCard(snapshot: snapshot)
                            monthHeader(selected, months: months)
                            tiles(selected, snapshot: snapshot)
                            incomeChart(months, selected: selected)
                            bucketCard(months, selected: selected)
                            SlicesCard(title: "Slices", subtitle: "Spent in \(selected.month.monthTitle)",
                                       byCategory: selected.byCategory, range: TxnFilter.month(selected.month))
                        }
                        .padding()
                    }
                    .background(Color(.systemGroupedBackground))
                } else {
                    EmptyState()
                }
            }
            .navigationTitle("Overview")
        }
    }

    private func monthHeader(_ selected: MonthSummary, months: [MonthSummary]) -> some View {
        let index = months.firstIndex { $0.month == selected.month } ?? 0
        return HStack {
            Button { picked = months[index - 1].month } label: { Image(systemName: "chevron.left") }
                .disabled(index == 0)
                .accessibilityLabel("Previous month")
            Spacer()
            Text(selected.month.monthTitle).font(.headline)
            Spacer()
            Button { picked = months[index + 1].month } label: { Image(systemName: "chevron.right") }
                .disabled(index == months.count - 1)
                .accessibilityLabel("Next month")
        }
        .padding(.horizontal, 4)
    }

    private func tiles(_ m: MonthSummary, snapshot: Snapshot) -> some View {
        let partial = !snapshot.complete.contains { $0.month == m.month }
        return VStack(spacing: 8) {
            HStack(spacing: 8) {
                NavigationLink {
                    TransactionsView(title: "Income, \(m.month.shortMonth)",
                                     filter: TxnFilter(flow: .income, range: TxnFilter.month(m.month)))
                } label: {
                    StatTile(title: "Income", value: m.income.pounds, opens: true)
                }
                .buttonStyle(.plain)
                NavigationLink {
                    TransactionsView(title: "Spent, \(m.month.shortMonth)",
                                     filter: TxnFilter(flow: .spending, range: TxnFilter.month(m.month)))
                } label: {
                    StatTile(title: "Spent", value: m.spending.pounds, opens: true)
                }
                .buttonStyle(.plain)
            }
            .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 8) {
                StatTile(title: "Saved", value: m.saved.pounds,
                         detail: m.saved >= 0 ? "Income exceeded spending" : "Spending exceeded income",
                         tint: m.saved >= 0 ? Palette.good : Palette.bad)
                StatTile(title: "Savings rate", value: m.savingsRate.map { $0.formatted(.percent.precision(.fractionLength(0))) } ?? "–",
                         detail: m.income > 0 ? "of income kept" : "No income this month")
            }
            .fixedSize(horizontal: false, vertical: true)
            if partial {
                Label("Statements cover only part of this month.", systemImage: "info.circle")
                    .font(.caption).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    private func incomeChart(_ months: [MonthSummary], selected: MonthSummary) -> some View {
        Card(title: "Income and spending", subtitle: "Per month, in pounds. Tap a month to select it.") {
            Chart {
                ForEach(months) { m in
                    BarMark(x: .value("Month", m.month, unit: .month), y: .value("Pounds", m.income), width: .ratio(0.8))
                        .foregroundStyle(by: .value("Series", "Income"))
                        .position(by: .value("Series", "Income"), span: .ratio(0.8))
                        .cornerRadius(3)
                    BarMark(x: .value("Month", m.month, unit: .month), y: .value("Pounds", m.spending), width: .ratio(0.8))
                        .foregroundStyle(by: .value("Series", "Spending"))
                        .position(by: .value("Series", "Spending"), span: .ratio(0.8))
                        .cornerRadius(3)
                }
                selectionBand(selected)
            }
            .chartForegroundStyleScale(["Income": Palette.blue, "Spending": Palette.orange])
            .monthAxes()
            .chartXSelection(value: $picked)
            .frame(height: 220)
        }
    }

    private func bucketCard(_ months: [MonthSummary], selected: MonthSummary) -> some View {
        Card(title: "The big picture", subtitle: "Where \(selected.month.monthTitle)'s spending went") {
            ForEach(Bucket.allCases) { bucket in
                NavigationLink {
                    TransactionsView(title: "\(bucket.title), \(selected.month.shortMonth)",
                                     filter: TxnFilter(flow: .spending, bucket: bucket, range: TxnFilter.month(selected.month)))
                } label: {
                    HStack(alignment: .firstTextBaseline) {
                        Circle().fill(Palette.color(bucket)).frame(width: 9, height: 9)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(bucket.title)
                            Text(bucket.explanation).font(.caption).foregroundStyle(.secondary)
                                .multilineTextAlignment(.leading)
                        }
                        Spacer()
                        Text((selected.byBucket[bucket] ?? 0).pounds).monospacedDigit()
                        Image(systemName: "chevron.right").font(.caption2).foregroundStyle(.tertiary)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            Chart {
                ForEach(months) { m in
                    ForEach(Bucket.allCases) { bucket in
                        BarMark(x: .value("Month", m.month, unit: .month),
                                y: .value("Pounds", max(0, m.byBucket[bucket] ?? 0)), width: .ratio(0.6))
                            .foregroundStyle(by: .value("Group", bucket.title))
                    }
                }
                selectionBand(selected)
            }
            .chartForegroundStyleScale(domain: Bucket.allCases.map(\.title), range: Bucket.allCases.map { Palette.color($0) })
            .monthAxes()
            .chartXSelection(value: $picked)
            .frame(height: 220)
            .padding(.top, 6)
        }
    }

    @ChartContentBuilder
    private func selectionBand(_ selected: MonthSummary) -> some ChartContent {
        RectangleMark(x: .value("Month", selected.month, unit: .month))
            .foregroundStyle(Color.primary.opacity(0.07))
            .accessibilityHidden(true)
    }
}

extension View {
    /// Recessive month and pound axes shared by the time-series charts.
    func monthAxes() -> some View {
        chartXAxis {
            AxisMarks(values: .stride(by: .month, count: 2)) { _ in
                AxisValueLabel(format: .dateTime.month(.abbreviated), centered: true)
            }
        }
        .chartYAxis {
            AxisMarks { value in
                AxisGridLine().foregroundStyle(Palette.grid)
                AxisValueLabel {
                    if let v = value.as(Double.self) { Text(v.formatted(.currency(code: "GBP").notation(.compactName))) }
                }
            }
        }
        .chartLegend(position: .top, alignment: .leading)
    }
}
