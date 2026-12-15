import MoneyCore
import SwiftData
import SwiftUI
import UniformTypeIdentifiers

struct SettingsView: View {
    @Environment(\.modelContext) private var context
    @Query private var txns: [Txn]
    @AppStorage(Prefs.moveDateKey) private var moveStamp = 0.0
    @AppStorage(Prefs.baselineIncomeKey) private var baselineIncome = 3000.0
    @State private var picking = false
    @State private var reports: [FileReport] = []
    @State private var confirmDelete = false

    private var moveDate: Binding<Date> {
        Binding(get: { moveStamp == 0 ? Date() : Date(timeIntervalSince1970: moveStamp) },
                set: { moveStamp = Analytics.calendar.startOfDay(for: $0).timeIntervalSince1970 })
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Button { picking = true } label: { Label("Import CSV statements", systemImage: "square.and.arrow.down") }
                } footer: {
                    Text("Choose one or more CSV files from Barclays, Barclaycard or Revolut. Importing the same period twice is safe: transactions already here are left alone.")
                }

                if !reports.isEmpty {
                    Section("Last import") { ForEach(reports) { ReportRow(report: $0) } }
                }

                Section {
                    NavigationLink { BanksView() } label: { Label("Bank connections", systemImage: "building.columns") }
                    NavigationLink { GmailView() } label: { Label("Gmail: Grab receipts", systemImage: "envelope") }
                } header: {
                    Text("Connections")
                } footer: {
                    Text("Banks bring in new transactions without statements. Gmail settles whether each Grab charge was food or a ride.")
                }

                Section("What is in the app") {
                    if txns.isEmpty { Text("Nothing yet.").foregroundStyle(.secondary) }
                    ForEach(Source.allCases) { source in
                        let rows = txns.filter { $0.source == source }
                        if let first = rows.map(\.date).min(), let last = rows.map(\.date).max() {
                            LabeledContent(source.title) {
                                VStack(alignment: .trailing) {
                                    Text("\(rows.count) transactions")
                                    Text("\(first.dayTitle) – \(last.dayTitle)").font(.caption).foregroundStyle(.secondary)
                                }
                            }
                        }
                    }
                    let other = txns.filter { $0.category == .other }.count
                    if other > 0 {
                        LabeledContent("Not yet categorised", value: "\(other)")
                    }
                }

                Section {
                    Toggle("I have left the UK", isOn: Binding(
                        get: { moveStamp != 0 },
                        set: { moveStamp = $0 ? Analytics.calendar.startOfDay(for: Date()).timeIntervalSince1970 : 0 }))
                    if moveStamp != 0 {
                        DatePicker("Left the UK on", selection: moveDate, displayedComponents: .date)
                    }
                    LabeledContent("UK monthly income") {
                        TextField("Pounds", value: $baselineIncome, format: .number)
                            .keyboardType(.numberPad).multilineTextAlignment(.trailing)
                    }
                } header: {
                    Text("Your move")
                } footer: {
                    Text("The date splits “UK” from “now” in the comparison, and decides whether unknown card spending counts as UK or abroad. The income figure is used only when there are no statements from before the move.")
                }

                Section("Data") {
                    if txns.contains(where: \.isDemo) {
                        Button("Remove demo data") { Ledger.delete(context, demoOnly: true) }
                    } else if txns.isEmpty {
                        Button("Load demo data") { Ledger.loadDemo(context) }
                    }
                    Button("Delete everything", role: .destructive) { confirmDelete = true }.disabled(txns.isEmpty)
                }
            }
            .navigationTitle("Import & settings")
            .onChange(of: moveStamp) { Ledger.reclassify(context) }
            .fileImporter(isPresented: $picking, allowedContentTypes: [.commaSeparatedText, .plainText, .data],
                          allowsMultipleSelection: true) { result in
                if case .success(let urls) = result {
                    reports = urls.map { Ledger.importFile($0, into: context) }
                } else if case .failure(let error) = result {
                    reports = [FileReport(name: "Import", error: error.localizedDescription)]
                }
            }
            .confirmationDialog("Delete all transactions and your category choices? This cannot be undone.",
                                isPresented: $confirmDelete, titleVisibility: .visible) {
                Button("Delete everything", role: .destructive) {
                    Ledger.delete(context, demoOnly: false)
                    reports = []
                }
            }
        }
    }
}

struct ReportRow: View {
    let report: FileReport

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(report.name).font(.subheadline.weight(.medium)).lineLimit(1)
            if let error = report.error {
                Label(error, systemImage: "exclamationmark.triangle").font(.caption).foregroundStyle(Palette.bad)
            } else {
                Text("\(report.format): \(report.added) added, \(report.duplicates) already imported, \(report.skipped) unreadable rows")
                    .font(.caption)
                if let range = report.range {
                    Text("\(range.lowerBound.dayTitle) – \(range.upperBound.dayTitle)").font(.caption).foregroundStyle(.secondary)
                }
                if report.uncategorised > 0 {
                    Text("\(report.uncategorised) could not be categorised; review them under Transactions.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                ForEach(report.notes, id: \.self) { Text($0).font(.caption).foregroundStyle(.secondary) }
            }
        }
    }
}
