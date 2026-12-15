import MoneyCore
import SwiftData
import SwiftUI
import UniformTypeIdentifiers
import WebKit

struct GmailView: View {
    @Environment(\.modelContext) private var context
    @Query private var txns: [Txn]
    @AppStorage(GmailClient.clientIDKey) private var clientID = ""
    @State private var connected = GmailClient.isConnected
    @State private var busy = false
    @State private var status = ""
    @State private var failure = ""

    var body: some View {
        let waiting = txns.filter(\.guessed).count
        Form {
            Section {
                TextField("Client ID", text: $clientID, axis: .vertical)
                    .textInputAutocapitalization(.never).autocorrectionDisabled().font(.callout.monospaced())
            } header: {
                Text("Google sign-in key")
            } footer: {
                Text("Create an OAuth client of type iOS in Google Cloud for bundle ID dev.moneytracker.money, enable the Gmail API, and paste its client ID here. It ends with .apps.googleusercontent.com.")
            }
            Section {
                if connected {
                    Label("Gmail is connected (read-only)", systemImage: "checkmark.circle")
                    Button(busy ? "Reading receipts…" : "Check receipts", action: check).disabled(busy)
                    Button("Disconnect", role: .destructive) {
                        GmailClient.disconnect()
                        connected = false
                    }
                } else {
                    Button(busy ? "Connecting…" : "Connect Gmail", action: connect).disabled(busy || clientID.isEmpty)
                }
            } footer: {
                Text("The app asks Gmail only for emails from Grab, accommodation sites and airlines. They are read on this phone and never sent anywhere.")
            }
            Section("Grab charges") {
                LabeledContent("Confirmed by receipt", value: "\(txns.filter(\.receiptConfirmed).count)")
                LabeledContent("Still a guess", value: "\(waiting)")
                if !status.isEmpty { Text(status).font(.callout) }
                if !failure.isEmpty { Label(failure, systemImage: "exclamationmark.triangle").font(.callout).foregroundStyle(Palette.bad) }
            }
        }
        .navigationTitle("Gmail")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func connect() {
        run {
            try await GmailClient.connect()
            connected = true
            status = "Connected. Tap “Check receipts”."
        }
    }

    private func check() {
        run {
            // Only emails since the move are read: a few days before it, to catch bookings made ahead.
            let first = Prefs.moveDate ?? txns.filter { $0.guessed || $0.category == .grab }.map(\.date).min() ?? Date()
            let since = Analytics.calendar.date(byAdding: .day, value: -3, to: first) ?? first
            let receipts = try await GmailClient.grabReceipts(since: since) { done, total in
                status = "Reading Grab emails: \(done) of \(total)…"
            }
            let unknown = receipts.filter { $0.kind == .unknown }.count
            let result = Ledger.applyReceipts(receipts, in: context)
            status = "Grab: read \(receipts.count) emails (\(unknown) not clearly food or a ride), confirmed \(result.confirmed) charges, \(result.open) still a guess."
            let grabLine = status
            let travel = try await GmailClient.travelReceipts(since: since) { done, total in
                status = grabLine + "\nReading booking and flight emails: \(done) of \(total)…"
            }
            let trips = Ledger.applyTravelReceipts(travel, in: context)
            status = grabLine + "\nBookings and flights: read \(travel.count) emails, matched \(trips.matched) payments, \(trips.open) without a matching email."
        }
    }

    private func run(_ work: @escaping () async throws -> Void) {
        busy = true
        failure = ""
        Task {
            do { try await work() } catch { failure = error.localizedDescription }
            busy = false
        }
    }
}

struct BanksView: View {
    @Environment(\.modelContext) private var context
    @AppStorage(BankClient.appIDKey) private var appID = ""
    @AppStorage(BankClient.redirectKey) private var redirect = ""
    @AppStorage(BankClient.ownerKey) private var owner = ""
    @AppStorage("bankLastSync") private var lastSync = 0.0
    @State private var hasKey = BankClient.hasKey
    @State private var pickingKey = false
    @State private var banks: [BankClient.Bank] = []
    @State private var search = ""
    @State private var connections = BankClient.connections
    @State private var pasted = ""
    @State private var busy = false
    @State private var status = ""
    @State private var failure = ""
    @State private var approval: ApprovalPage?

    var body: some View {
        Form {
            Section {
                TextField("Application ID", text: $appID)
                    .textInputAutocapitalization(.never).autocorrectionDisabled().font(.callout.monospaced())
                Button { pickingKey = true } label: {
                    Label(hasKey ? "Private key added. Replace…" : "Add private key file (.pem)", systemImage: hasKey ? "checkmark.circle" : "key")
                }
                TextField("Redirect address (\(BankClient.defaultRedirect))", text: $redirect)
                    .textInputAutocapitalization(.never).autocorrectionDisabled().font(.callout.monospaced())
                TextField("Your name as on statements", text: $owner).textInputAutocapitalization(.characters)
            } header: {
                Text("Enable Banking application")
            } footer: {
                Text("From the Enable Banking control panel: a production application, its ID, and the .pem key it downloads. The redirect address must match the one you whitelisted there. Your name lets the app recognise payments between your own accounts.")
            }

            Section {
                ForEach($connections) { $connection in
                    VStack(alignment: .leading, spacing: 6) {
                        Text(connection.bank).font(.headline)
                        Text("Approved until \(connection.validUntil.dayTitle)").font(.caption).foregroundStyle(.secondary)
                        ForEach($connection.accounts) { $account in
                            Toggle(account.label, isOn: $account.enabled).font(.callout)
                        }
                    }
                }
                .onDelete { connections.remove(atOffsets: $0) }
                if connections.isEmpty { Text("No bank connected yet.").foregroundStyle(.secondary) }
                Button(busy ? "Working…" : "Get latest transactions", action: sync).disabled(busy || connections.isEmpty)
                if lastSync > 0 {
                    Text("Last checked \(Date(timeIntervalSince1970: lastSync).formatted(date: .abbreviated, time: .shortened))")
                        .font(.caption).foregroundStyle(.secondary)
                }
            } header: {
                Text("Connected")
            } footer: {
                Text("Switch off accounts you do not want counted, such as savings pots. Swipe a bank to remove it. Only transactions after your last imported statement are added.")
            }
            .onChange(of: connections) { BankClient.connections = connections }

            if !status.isEmpty || !failure.isEmpty {
                Section {
                    if !status.isEmpty { Text(status).font(.callout) }
                    if !failure.isEmpty { Label(failure, systemImage: "exclamationmark.triangle").font(.callout).foregroundStyle(Palette.bad) }
                }
            }

            Section {
                Button(busy ? "Working…" : "Show UK banks", action: loadBanks).disabled(busy || appID.isEmpty || !hasKey)
                if !banks.isEmpty {
                    TextField("Search banks", text: $search)
                    ForEach(banks.filter { search.isEmpty || $0.name.localizedCaseInsensitiveContains(search) }) { bank in
                        Button(bank.name) { connect(bank) }.disabled(busy)
                    }
                }
            } header: {
                Text("Connect a bank")
            } footer: {
                Text("Choosing a bank opens its own approval page. You approve read-only access there; the app never sees your bank login.")
            }

            Section {
                TextField("Paste the address you ended up on", text: $pasted, axis: .vertical)
                    .textInputAutocapitalization(.never).autocorrectionDisabled().font(.callout.monospaced())
                Button("Finish connecting") { finish(pasted) }.disabled(busy || pasted.isEmpty)
            } header: {
                Text("If the bank does not return to the app")
            } footer: {
                Text("After approving, copy the address from the browser bar (it contains “code=”) and paste it here.")
            }
        }
        .navigationTitle("Banks")
        .navigationBarTitleDisplayMode(.inline)
        .sheet(item: $approval) { page in
            NavigationStack {
                BankWebView(url: page.url, redirect: BankClient.redirectURL) { callback in
                    approval = nil
                    finish(callback.absoluteString)
                }
                .ignoresSafeArea(edges: .bottom)
                .navigationTitle("Approve at your bank")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button("Cancel") { approval = nil } }
                    ToolbarItem(placement: .primaryAction) {
                        Button("Open in Safari") {
                            UIApplication.shared.open(page.url)
                            approval = nil
                            status = "Approve in Safari, then paste the address you end up on below."
                        }
                    }
                }
            }
        }
        .fileImporter(isPresented: $pickingKey, allowedContentTypes: [.data, .text, .item]) { result in
            guard case .success(let url) = result else { return }
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            do {
                try BankClient.setKey(pem: String(contentsOf: url, encoding: .utf8))
                // The control panel names the file after the application ID.
                let name = url.deletingPathExtension().lastPathComponent
                if appID.isEmpty, UUID(uuidString: name) != nil { appID = name }
                hasKey = true
                failure = ""
                status = "Private key stored in this phone's keychain."
            } catch {
                failure = error.localizedDescription
            }
        }
    }

    private func loadBanks() {
        run {
            banks = try await BankClient.banks()
            let wanted = banks.filter { $0.name.localizedCaseInsensitiveContains("barclay") || $0.name.localizedCaseInsensitiveContains("revolut") }
            status = "\(banks.count) UK banks available. Matching yours: \(wanted.isEmpty ? "none found" : wanted.map(\.name).joined(separator: ", "))."
        }
    }

    private func connect(_ bank: BankClient.Bank) {
        run {
            let url = try await BankClient.approvalURL(bank)
            if BankClient.redirectIsWeb {
                approval = ApprovalPage(url: url) // the sheet watches for the redirect address
            } else {
                let scheme = URL(string: BankClient.redirectURL)?.scheme ?? "moneyapp"
                try await complete(WebAuth.shared.start(url: url, callbackScheme: scheme).absoluteString)
            }
        }
    }

    private func finish(_ text: String) {
        run {
            try await complete(text)
            pasted = ""
        }
    }

    private func complete(_ callback: String) async throws {
        let connection = try await BankClient.finish(callback: callback)
        connections = BankClient.connections
        status = "\(connection.bank) connected with \(connection.accounts.count) account(s)."
    }

    private func sync() {
        run {
            BankClient.connections = connections
            let report = await BankClient.sync(into: context)
            status = "Added \(report.added) new transactions (\(report.seen) checked)."
            if !report.problems.isEmpty { failure = report.problems.joined(separator: "\n") }
        }
    }

    private func run(_ work: @escaping () async throws -> Void) {
        busy = true
        failure = ""
        Task {
            do { try await work() } catch { failure = error.localizedDescription }
            busy = false
        }
    }
}

struct ApprovalPage: Identifiable {
    let id = UUID()
    var url: URL
}

/// Shows the bank's approval page and reports the moment it redirects to the
/// registered address, which carries the approval code and need not exist.
struct BankWebView: UIViewRepresentable {
    var url: URL
    var redirect: String
    var onRedirect: (URL) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(redirect: redirect, onRedirect: onRedirect) }

    func makeUIView(context: Context) -> WKWebView {
        let view = WKWebView()
        view.navigationDelegate = context.coordinator
        view.load(URLRequest(url: url))
        return view
    }

    func updateUIView(_ view: WKWebView, context: Context) {}

    final class Coordinator: NSObject, WKNavigationDelegate {
        let redirect: String
        let onRedirect: (URL) -> Void
        private var done = false

        init(redirect: String, onRedirect: @escaping (URL) -> Void) {
            self.redirect = redirect
            self.onRedirect = onRedirect
        }

        func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                     decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
            guard let url = action.request.url else { return decisionHandler(.allow) }
            let target = URL(string: redirect)
            if !done, url.host == target?.host, url.scheme == target?.scheme {
                done = true
                decisionHandler(.cancel)
                onRedirect(url)
            } else if let scheme = url.scheme, !["http", "https", "about", "blob", "data"].contains(scheme) {
                // A link into the bank's own app.
                UIApplication.shared.open(url)
                decisionHandler(.cancel)
            } else {
                decisionHandler(.allow)
            }
        }
    }
}
