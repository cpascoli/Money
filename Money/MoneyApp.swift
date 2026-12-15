import MoneyCore
import SwiftData
import SwiftUI

@main
struct MoneyApp: App {
    init() {
        // Starting values only: anything the user has changed in the app wins.
        UserDefaults.standard.register(defaults: Prefs.personal.defaults ?? [:])
    }

    var body: some Scene {
        WindowGroup {
            RootView()
                // Statement dates carry no time zone, so the whole app reads
                // them in UTC; otherwise a row could slip into the previous day.
                .environment(\.timeZone, Analytics.calendar.timeZone)
                .environment(\.calendar, Analytics.calendar)
        }
        .modelContainer(for: [Txn.self, MerchantChoice.self])
    }
}

struct RootView: View {
    @Environment(\.modelContext) private var context
    @AppStorage("tab") private var tab = 0
    /// `-showGoal YES` opens the goal screen at launch (used for checking it in the simulator).
    @State private var showGoal = UserDefaults.standard.bool(forKey: "showGoal")

    var body: some View {
        TabView(selection: $tab) {
            OverviewView().tabItem { Label("Overview", systemImage: "chart.bar") }.tag(0)
            SpendingView().tabItem { Label("Spending", systemImage: "list.bullet.rectangle") }.tag(1)
            CompareView().tabItem { Label("UK vs now", systemImage: "arrow.left.arrow.right") }.tag(2)
            NavigationStack { TransactionsView(title: "Transactions") }
                .tabItem { Label("Transactions", systemImage: "creditcard") }.tag(3)
            SettingsView().tabItem { Label("Import", systemImage: "square.and.arrow.down") }.tag(4)
        }
        .sheet(isPresented: $showGoal) { NavigationStack { GoalView() } }
        .task {
            // Rules improve between versions, so re-apply them to what is stored.
            Ledger.reclassify(context)
            // `-loadDemo YES` on the command line fills an empty app with demo data.
            if UserDefaults.standard.bool(forKey: "loadDemo") { Ledger.loadDemo(context) }
            // `-initMoveDate <unix time>` stores the date the user left the UK.
            let initial = UserDefaults.standard.double(forKey: "initMoveDate")
            if initial > 0, Prefs.moveDate == nil {
                UserDefaults.standard.set(initial, forKey: Prefs.moveDateKey)
            }
            // `-initGmailClientID <id>` stores the Google sign-in key.
            if let id = UserDefaults.standard.string(forKey: "initGmailClientID"), !id.isEmpty {
                UserDefaults.standard.set(id, forKey: GmailClient.clientIDKey)
            }
            // `-bankKeyFile <name>.pem` moves a key file from Documents into the keychain;
            // the file is named after the application ID, and is deleted once stored.
            if let name = UserDefaults.standard.string(forKey: "bankKeyFile") {
                let file = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent(name)
                if let pem = try? String(contentsOf: file, encoding: .utf8), (try? BankClient.setKey(pem: pem)) != nil {
                    UserDefaults.standard.set(file.deletingPathExtension().lastPathComponent, forKey: BankClient.appIDKey)
                    try? FileManager.default.removeItem(at: file)
                    print("bank key stored")
                }
            }
            // `-importPath <file>` imports a statement file at launch (used when testing in the simulator).
            if let path = UserDefaults.standard.string(forKey: "importPath") {
                // A bare file name means a file in the app's Documents folder.
                let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
                let url = path.hasPrefix("/") ? URL(fileURLWithPath: path) : documents.appendingPathComponent(path)
                let report = Ledger.importFile(url, into: context)
                print("import:", report.added, "added,", report.duplicates, "duplicates,", report.error ?? "no error")
            }
        }
    }
}
