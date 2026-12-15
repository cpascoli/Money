import Foundation
import MoneyCore
import SwiftData
import UIKit

/// Live, read-only bank data through Enable Banking (a licensed Open Banking provider).
/// The app signs each request with the user's own application key; it can read
/// balances and transactions and cannot move money.
@MainActor
enum BankClient {
    static let appIDKey = "bankAppID"
    static let redirectKey = "bankRedirectURL"
    static let ownerKey = "bankOwnerName"
    static let defaultRedirect = "https://moneyapp.bank/"
    private static let keyKey = "bankPrivateKey"
    private static let connectionsKey = "bankConnections"
    private static let pendingKey = "bankPendingBank"
    private static let base = "https://api.enablebanking.com"

    struct Bank: Identifiable, Hashable {
        var name: String
        var country: String
        var maxConsentSeconds: Double?
        var id: String { name }
    }

    struct Account: Codable, Identifiable, Hashable {
        var uid: String
        var label: String
        var currency: String
        var sourceRaw: String
        var enabled: Bool
        var id: String { uid }
    }

    struct Connection: Codable, Identifiable, Hashable {
        var sessionID: String
        var bank: String
        var validUntil: Date
        var accounts: [Account]
        var id: String { sessionID }
    }

    static var appID: String { (UserDefaults.standard.string(forKey: appIDKey) ?? "").trimmingCharacters(in: .whitespacesAndNewlines) }
    static var redirectURL: String {
        let stored = (UserDefaults.standard.string(forKey: redirectKey) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        return stored.isEmpty ? defaultRedirect : stored
    }
    static var hasKey: Bool { Keychain.get(keyKey) != nil }

    static func setKey(pem: String) throws {
        _ = try BankJWT.privateKey(pem: pem) // refuse anything that is not a usable key
        Keychain.set(pem, for: keyKey)
    }

    static var connections: [Connection] {
        get {
            guard let data = UserDefaults.standard.data(forKey: connectionsKey) else { return [] }
            return (try? JSONDecoder().decode([Connection].self, from: data)) ?? []
        }
        set { UserDefaults.standard.set(try? JSONEncoder().encode(newValue), forKey: connectionsKey) }
    }

    private static func request(_ method: String, _ path: String, query: [URLQueryItem] = [], body: [String: Any]? = nil) throws -> URLRequest {
        guard !appID.isEmpty else { throw ServiceError("Enter the application ID first.") }
        guard let pem = Keychain.get(keyKey) else { throw ServiceError("Add the private key file first.") }
        var parts = URLComponents(string: base + path)!
        if !query.isEmpty { parts.queryItems = query }
        var request = URLRequest(url: parts.url!)
        request.httpMethod = method
        request.setValue("Bearer \(try BankJWT.make(appID: appID, privateKeyPEM: pem))", forHTTPHeaderField: "Authorization")
        if let body {
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try JSONSerialization.data(withJSONObject: body)
        }
        return request
    }

    /// The UK banks the provider can connect to.
    static func banks() async throws -> [Bank] {
        let json = try await HTTP.json(try request("GET", "/aspsps", query: [.init(name: "country", value: "GB")])) as? [String: Any] ?? [:]
        return (json["aspsps"] as? [[String: Any]] ?? []).compactMap { item in
            guard let name = item["name"] as? String else { return nil }
            return Bank(name: name, country: item["country"] as? String ?? "GB",
                        maxConsentSeconds: (item["maximum_consent_validity"] as? NSNumber)?.doubleValue)
        }.sorted { $0.name < $1.name }
    }

    /// True when the redirect is a web address, which the in-app browser watches for.
    static var redirectIsWeb: Bool { ["https", "http"].contains(URL(string: redirectURL)?.scheme ?? "") }

    /// Asks the provider for the bank's own approval page.
    static func approvalURL(_ bank: Bank) async throws -> URL {
        let limit = min(bank.maxConsentSeconds ?? 90 * 86400, 180 * 86400)
        let until = Date().addingTimeInterval(limit - 3600)
        let body: [String: Any] = [
            "access": ["valid_until": ISO8601DateFormatter().string(from: until)],
            "aspsp": ["name": bank.name, "country": bank.country],
            "state": UUID().uuidString, "redirect_url": redirectURL, "psu_type": "personal",
        ]
        let json = try await HTTP.json(try request("POST", "/auth", body: body)) as? [String: Any] ?? [:]
        guard let link = json["url"] as? String, let url = URL(string: link) else { throw ServiceError("The provider returned no approval link.") }
        UserDefaults.standard.set(bank.name, forKey: pendingKey)
        return url
    }

    /// Exchanges the address the bank redirected to (or a pasted copy of it) for a session.
    static func finish(callback: String) async throws -> Connection {
        let text = callback.trimmingCharacters(in: .whitespacesAndNewlines)
        let url = URL(string: text)
        if let url, let error = HTTP.query(url, "error") {
            throw ServiceError("The bank did not approve: \(HTTP.query(url, "error_description") ?? error).")
        }
        // Accept either the whole address or just the code.
        guard let code = url.flatMap({ HTTP.query($0, "code") }) ?? (text.contains("://") ? nil : text), !code.isEmpty else {
            throw ServiceError("No approval code found in that address.")
        }
        let json = try await HTTP.json(try request("POST", "/sessions", body: ["code": code])) as? [String: Any] ?? [:]
        guard let session = json["session_id"] as? String else { throw ServiceError("The provider returned no session.") }
        let bank = (json["aspsp"] as? [String: Any])?["name"] as? String ?? UserDefaults.standard.string(forKey: pendingKey) ?? "Bank"
        let until = ((json["access"] as? [String: Any])?["valid_until"] as? String).flatMap { parseDate($0) } ?? Date().addingTimeInterval(90 * 86400)
        let accounts = (json["accounts"] as? [[String: Any]] ?? []).compactMap { account(from: $0, bank: bank) }
        let connection = Connection(sessionID: session, bank: bank, validUntil: until, accounts: accounts)
        connections = connections.filter { $0.bank != bank } + [connection]
        return connection
    }

    private static func parseDate(_ s: String) -> Date? {
        let f = ISO8601DateFormatter()
        if let d = f.date(from: s) { return d }
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f.date(from: s)
    }

    private static func account(from json: [String: Any], bank: String) -> Account? {
        guard let uid = json["uid"] as? String else { return nil }
        let name = json["name"] as? String ?? json["product"] as? String ?? json["details"] as? String ?? ""
        let iban = (json["account_id"] as? [String: Any])?["iban"] as? String ?? ""
        let other = ((json["account_id"] as? [String: Any])?["other"] as? [String: Any])?["identification"] as? String ?? ""
        let number = iban.isEmpty ? other : iban
        let type = (json["cash_account_type"] as? String ?? "").uppercased()
        let text = (bank + " " + name + " " + (json["product"] as? String ?? "")).lowercased()
        let source: Source = text.contains("revolut") ? .revolut
            : (text.contains("barclaycard") || text.contains("visa") || text.contains("credit") || type == "CARD") ? .barclaycard : .barclays
        let currency = json["currency"] as? String ?? "GBP"
        let label = [name.isEmpty ? source.title : name, number.isEmpty ? "" : "…" + number.suffix(4), currency]
            .filter { !$0.isEmpty }.joined(separator: " ")
        // Savings pots only ever move the user's own money around, so they start switched off.
        let saver = text.contains("saver") || text.contains("saving") || type == "SVGS"
        return Account(uid: uid, label: label, currency: currency, sourceRaw: source.rawValue, enabled: !saver)
    }

    struct SyncReport {
        var added = 0
        var seen = 0
        var problems: [String] = []
    }

    /// Fetches booked transactions newer than the last imported statement for
    /// each account and adds the ones not already stored.
    static func sync(into context: ModelContext) async -> SyncReport {
        var report = SyncReport()
        let owner = UserDefaults.standard.string(forKey: ownerKey) ?? ""
        let stored = (try? context.fetch(FetchDescriptor<Txn>())) ?? []
        for connection in connections {
            if connection.validUntil < Date() {
                report.problems.append("\(connection.bank): approval expired on \(connection.validUntil.dayTitle). Connect it again.")
                continue
            }
            for account in connection.accounts where account.enabled {
                let source = Source(rawValue: account.sourceRaw) ?? .barclays
                // Statements already cover everything up to their last day; the feed starts the day after.
                let statementEnd = stored.filter { $0.source == source && !$0.id.hasPrefix("feed-") }.map(\.date).max()
                let from = statementEnd.map { Analytics.calendar.date(byAdding: .day, value: 1, to: Analytics.calendar.startOfDay(for: $0))! }
                    ?? Date().addingTimeInterval(-89 * 86400)
                var key: String?
                var parsed: [ParsedTransaction] = []
                do {
                    repeat {
                        var query = [URLQueryItem(name: "date_from", value: String(ISO8601DateFormatter().string(from: from).prefix(10)))]
                        if let key { query.append(.init(name: "continuation_key", value: key)) }
                        let data = try await HTTP.data(try request("GET", "/accounts/\(account.uid)/transactions", query: query))
                        let page = try JSONDecoder().decode(FeedPage.self, from: data)
                        parsed += page.transactions.compactMap {
                            FeedMapper.parsed($0, source: source, account: String(account.uid.suffix(4)), ownerName: owner)
                        }
                        key = page.continuation_key
                    } while key != nil
                    report.seen += parsed.count
                    report.added += Ledger.insert(parsed.filter { $0.date >= from }, into: context).added
                } catch {
                    report.problems.append("\(connection.bank) \(account.label): \(error.localizedDescription)")
                }
            }
        }
        UserDefaults.standard.set(Date().timeIntervalSince1970, forKey: "bankLastSync")
        return report
    }
}
