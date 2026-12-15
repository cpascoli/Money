import MoneyCore
import SwiftData
import SwiftUI

/// What a transaction list is narrowed to. Everything is optional.
struct TxnFilter {
    enum Flow { case all, spending, income }
    var flow = Flow.all
    var categories: Set<SpendCategory>?
    var excluded: Set<SpendCategory> = []
    var region: Region?
    var bucket: Bucket?
    var range: Range<Date>?

    func matches(_ t: Txn, moveDate: Date?) -> Bool {
        switch flow {
        case .all: break
        case .spending: if !t.category.isSpending { return false }
        case .income: if t.category != .income { return false }
        }
        if let categories, !categories.contains(t.category) { return false }
        if excluded.contains(t.category) { return false }
        if let region, t.region != region { return false }
        if let bucket, t.bucket(moveDate) != bucket { return false }
        // A cost spread over several months appears in each month it covers.
        if let range, Analytics.spreadParts(of: t.date, over: t.spread, in: range) == 0 { return false }
        return true
    }

    /// The month starting at `month`.
    static func month(_ month: Date) -> Range<Date> {
        month..<Analytics.calendar.date(byAdding: .month, value: 1, to: month)!
    }
}

struct TransactionsView: View {
    enum Show: String, CaseIterable, Identifiable {
        case all = "All", toConfirm = "Grab to confirm", uncategorised = "Uncategorised"
        var id: String { rawValue }
    }

    var title: String
    var filter = TxnFilter()

    @Environment(\.modelContext) private var context
    @Query(sort: \Txn.date, order: .reverse) private var txns: [Txn]
    @State private var search = ""
    @State private var editing: Txn?
    @State private var adding = false
    @State private var show = Show.all
    /// A `ChartGroup` raw value, or "" for every type.
    @State private var group = ""

    private var shown: [Txn] {
        let needle = search.trimmingCharacters(in: .whitespaces).lowercased()
        let move = Prefs.moveDate
        return txns.filter { t in
            filter.matches(t, moveDate: move)
                && (show != .toConfirm || t.guessed)
                && (show != .uncategorised || t.category == .other)
                && (group.isEmpty || ChartGroup(t.category).rawValue == group)
                && (needle.isEmpty || t.desc.lowercased().contains(needle) || t.category.title.lowercased().contains(needle))
        }
    }

    var body: some View {
        let rows = shown
        let total = rows.reduce(0) { $0 + $1.share(in: filter.range) }
        List {
            if rows.isEmpty {
                Text(txns.isEmpty ? "No transactions yet. Import statements on the Import tab." : "No transactions match.")
                    .foregroundStyle(.secondary)
            } else {
                Section {
                    ForEach(rows) { t in
                        Button { editing = t } label: { TxnRow(t: t, range: filter.range) }
                            .buttonStyle(.plain)
                            .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                                if t.guessed {
                                    Button("Taxi") { Ledger.confirm(t, as: .transport, in: context) }.tint(Palette.yellow)
                                    Button("Food") { Ledger.confirm(t, as: .eatingOut, in: context) }.tint(Palette.aqua)
                                }
                            }
                    }
                } header: {
                    Text("\(rows.count) transactions · \(filter.flow == .all ? "net" : "total") \(abs(total).pence)")
                } footer: {
                    if rows.contains(where: \.guessed) {
                        Text("A yellow “?” marks a Grab charge the app guessed as food or taxi: swipe left to confirm which it was. A green tick means an email receipt confirmed it.")
                    }
                }
            }
        }
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
        .searchable(text: $search, prompt: "Merchant or category")
        .toolbar {
            ToolbarItem(placement: .topBarLeading) {
                Menu {
                    Picker("Type", selection: $group) {
                        Text("All types").tag("")
                        ForEach(ChartGroup.allCases) { Text($0.title).tag($0.rawValue) }
                    }
                    Picker("Show", selection: $show) {
                        ForEach(Show.allCases) { Text($0.rawValue).tag($0) }
                    }
                } label: {
                    let parts = [ChartGroup(rawValue: group)?.title, show == .all ? nil : show.rawValue].compactMap { $0 }
                    Label(parts.isEmpty ? "All" : parts.joined(separator: " · "), systemImage: "line.3.horizontal.decrease.circle")
                        .labelStyle(.titleAndIcon)
                }
            }
            ToolbarItem(placement: .topBarTrailing) {
                Button { adding = true } label: { Label("Label cash spending", systemImage: "plus") }
            }
        }
        .sheet(item: $editing) { EditTxnSheet(t: $0) }
        .sheet(isPresented: $adding) { AddCashSheet() }
    }
}

struct TxnRow: View {
    let t: Txn
    var range: Range<Date>?

    var body: some View {
        let share = t.share(in: range)
        HStack(spacing: 10) {
            // Always the category's icon; a small badge says how sure the category is.
            Image(systemName: t.category.symbol)
                .frame(width: 26).foregroundStyle(.secondary)
                .overlay(alignment: .bottomTrailing) {
                    if t.guessed || t.receiptConfirmed {
                        Image(systemName: t.guessed ? "questionmark.circle.fill" : "checkmark.circle.fill")
                            .font(.system(size: 11))
                            .foregroundStyle(t.guessed ? AnyShapeStyle(Palette.yellow) : AnyShapeStyle(Palette.good))
                            .background(Circle().fill(Color(.systemBackground)))
                            .offset(x: 4, y: 4)
                    }
                }
                .accessibilityLabel(t.guessed ? "Guessed, not confirmed" : t.receiptConfirmed ? "Confirmed by receipt" : "")
            VStack(alignment: .leading, spacing: 2) {
                Text(t.desc).lineLimit(1)
                Text("\(t.date.dayTitle) · \(t.source.title) · \(t.category.title)\(t.guessed ? " (guess)" : t.receiptConfirmed ? " (receipt)" : "")")
                    .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                if !t.note.isEmpty {
                    Text(t.note).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
                if t.spread > 1 {
                    Text("\(t.amount.pence) spread over \(t.spread) months")
                        .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
            }
            Spacer()
            Text(share.pence).monospacedDigit().foregroundStyle(share > 0 ? Palette.good : .primary)
        }
        .contentShape(Rectangle())
    }
}

struct EditTxnSheet: View {
    let t: Txn
    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    @State private var category = SpendCategory.other
    @State private var region = Region.uk
    @State private var spread = 1
    @State private var wholeMerchant = true

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    LabeledContent("Description", value: t.desc)
                    if !t.detail.isEmpty { LabeledContent("Details", value: t.detail) }
                    if !t.note.isEmpty { LabeledContent("Email", value: t.note) }
                    LabeledContent("Date", value: t.date.dayTitle)
                    LabeledContent("Amount", value: t.amount.pence)
                    if t.currency != "GBP" {
                        LabeledContent("Paid in", value: "\(abs(t.originalAmount).formatted()) \(t.currency)")
                    }
                    LabeledContent("Account", value: t.source.title)
                }
                if t.guessed {
                    Section {
                        Button { confirm(.eatingOut) } label: { Label("It was food", systemImage: "fork.knife") }
                        Button { confirm(.transport) } label: { Label("It was a taxi", systemImage: "car") }
                    } header: {
                        Text("Guess: \(t.category == .eatingOut ? "food" : "taxi")")
                    } footer: {
                        Text("Grab does not say what this was. The app guessed from the day and the amount; confirm it here.")
                    }
                }
                Section {
                    Picker("Category", selection: $category) {
                        ForEach(SpendCategory.allCases) { Label($0.title, systemImage: $0.symbol).tag($0) }
                    }
                    Picker("Region", selection: $region) {
                        ForEach(Region.allCases) { Text($0.title).tag($0) }
                    }
                    Picker("Count it over", selection: $spread) {
                        Text("The month it was paid").tag(1)
                        ForEach([3, 6, 12], id: \.self) { Text("\($0) months").tag($0) }
                    }
                } footer: {
                    Text("Spread a cost paid up front, such as yearly insurance, so each month carries its share.")
                }
                if t.source != .manual, !t.guessed {
                    Section {
                        Toggle("Apply to every “\(t.merchantKey)”", isOn: $wholeMerchant)
                    } footer: {
                        Text("On: past and future transactions from this merchant use this category and region. Off: only this one changes.")
                    }
                }
                if t.source == .manual {
                    Button("Delete this expense", role: .destructive) {
                        Ledger.deleteManual(t, in: context)
                        dismiss()
                    }
                }
            }
            .navigationTitle("Transaction")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) { Button("Save", action: save) }
            }
            .onAppear {
                category = t.category
                region = t.region
                spread = t.spread
            }
        }
    }

    private func confirm(_ category: SpendCategory) {
        Ledger.confirm(t, as: category, in: context)
        dismiss()
    }

    private func save() {
        t.spreadMonths = spread == category.defaultSpreadMonths ? 0 : spread
        let changed = category != t.category || region != t.region
        if changed, wholeMerchant, t.source != .manual, !t.guessed {
            t.userSet = false
            Ledger.setMerchant(t.merchantKey, to: Classification(category, region), in: context)
        } else if changed {
            t.category = category
            t.region = region
            t.userSet = true
            t.guessed = false
        }
        try? context.save()
        dismiss()
    }
}

struct AddCashSheet: View {
    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    @Query private var txns: [Txn]
    @AppStorage("cashCurrency") private var currency = "THB"
    @State private var amount: Double?
    @State private var text = ""
    @State private var date = Date()
    @State private var category = SpendCategory.eatingOut
    @State private var region = Region.abroad
    @State private var fromWithdrawals = true

    var body: some View {
        let rate = Ledger.rate(for: currency, in: context)
        let pounds = (amount ?? 0) / max(rate, 0.000001)
        // Withdrawn cash not yet given a label: withdrawals minus what has been labelled.
        let unlabelled = -txns.filter { $0.category == .cash }.reduce(0) { $0 + $1.amount }
        NavigationStack {
            Form {
                Section {
                    HStack {
                        TextField("Amount", value: $amount, format: .number).keyboardType(.decimalPad)
                        Picker("Currency", selection: $currency) {
                            ForEach(["THB", "VND", "GBP", "EUR", "USD"], id: \.self) { Text($0).tag($0) }
                        }
                        .labelsHidden()
                    }
                    if currency != "GBP", (amount ?? 0) > 0 {
                        LabeledContent("In pounds", value: pounds.pence)
                    }
                    TextField("What was it?", text: $text)
                    DatePicker("Date", selection: $date, displayedComponents: .date)
                    Picker("Category", selection: $category) {
                        ForEach(SpendCategory.allCases.filter { $0.isSpending && $0 != .cash && $0 != .grab }) {
                            Label($0.title, systemImage: $0.symbol).tag($0)
                        }
                    }
                    Picker("Region", selection: $region) {
                        ForEach(Region.allCases) { Text($0.title).tag($0) }
                    }
                } footer: {
                    if currency != "GBP" {
                        Text("Converted at \(rate.formatted(.number.precision(.fractionLength(0...2)))) \(currency) to the pound, the rate on your most recent \(currency) payment.")
                    }
                }
                Section {
                    Toggle("Paid with withdrawn cash", isOn: $fromWithdrawals)
                } footer: {
                    Text(fromWithdrawals
                        ? "The amount moves from “Cash withdrawals” to the category above, so your total spending stays the same. Cash not yet labelled: \(unlabelled.pounds)."
                        : "Counted as extra spending on top of your withdrawals. Use this only for cash that never came from a cash machine.")
                }
            }
            .navigationTitle("Label cash spending")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Add") {
                        Ledger.addManual(date: date, amount: amount ?? 0, currency: currency, rate: rate,
                                         text: text.isEmpty ? "Cash expense" : text, as: Classification(category, region),
                                         fromWithdrawals: fromWithdrawals, in: context)
                        dismiss()
                    }
                    .disabled((amount ?? 0) <= 0)
                }
            }
        }
    }
}
