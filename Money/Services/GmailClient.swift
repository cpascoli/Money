import CryptoKit
import Foundation
import MoneyCore

/// Read-only access to the user's Gmail, used for one thing: Grab e-receipts.
/// Sign-in goes through Google's own page; the app never sees the password.
@MainActor
enum GmailClient {
    static let clientIDKey = "gmailClientID"
    private static let refreshKey = "gmailRefreshToken"
    private static let scope = "https://www.googleapis.com/auth/gmail.readonly"

    static var clientID: String { (UserDefaults.standard.string(forKey: clientIDKey) ?? "").trimmingCharacters(in: .whitespacesAndNewlines) }
    static var isConnected: Bool { Keychain.get(refreshKey) != nil }
    static func disconnect() {
        Keychain.set(nil, for: refreshKey)
        forgetCache()
    }

    /// An iOS client id "123-abc.apps.googleusercontent.com" redirects to "com.googleusercontent.apps.123-abc:/oauthredirect".
    private static func scheme() throws -> String {
        let suffix = ".apps.googleusercontent.com"
        guard clientID.hasSuffix(suffix) else { throw ServiceError("The client ID should end with \(suffix).") }
        return "com.googleusercontent.apps." + clientID.dropLast(suffix.count)
    }

    static func connect() async throws {
        let scheme = try scheme()
        let redirect = scheme + ":/oauthredirect"
        let verifier = BankJWT.base64url(Data((0..<48).map { _ in UInt8.random(in: 0...255) }))
        let challenge = BankJWT.base64url(Data(SHA256.hash(data: Data(verifier.utf8))))
        var parts = URLComponents(string: "https://accounts.google.com/o/oauth2/v2/auth")!
        parts.queryItems = [
            .init(name: "client_id", value: clientID), .init(name: "redirect_uri", value: redirect),
            .init(name: "response_type", value: "code"), .init(name: "scope", value: scope),
            .init(name: "code_challenge", value: challenge), .init(name: "code_challenge_method", value: "S256"),
        ]
        let callback = try await WebAuth.shared.start(url: parts.url!, callbackScheme: scheme)
        if let error = HTTP.query(callback, "error") { throw ServiceError("Google refused: \(error).") }
        guard let code = HTTP.query(callback, "code") else { throw ServiceError("Google returned no sign-in code.") }
        let tokens = try await token(["grant_type": "authorization_code", "code": code, "client_id": clientID,
                                      "redirect_uri": redirect, "code_verifier": verifier])
        guard let refresh = tokens["refresh_token"] as? String else { throw ServiceError("Google returned no long-lived token.") }
        Keychain.set(refresh, for: refreshKey)
    }

    private static func token(_ fields: [String: String]) async throws -> [String: Any] {
        var request = URLRequest(url: URL(string: "https://oauth2.googleapis.com/token")!)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.httpBody = HTTP.form(fields)
        return (try await HTTP.json(request)) as? [String: Any] ?? [:]
    }

    private static func accessToken() async throws -> String {
        guard let refresh = Keychain.get(refreshKey) else { throw ServiceError("Gmail is not connected.") }
        do {
            let tokens = try await token(["grant_type": "refresh_token", "refresh_token": refresh, "client_id": clientID])
            guard let access = tokens["access_token"] as? String else { throw ServiceError("Google returned no access token.") }
            return access
        } catch {
            throw ServiceError("Gmail sign-in has expired; connect again. (\(error.localizedDescription))")
        }
    }

    /// Gmail allows a limited number of requests per minute. When it says the
    /// limit is reached, wait and try the same request again, a little longer each time.
    nonisolated private static func get(_ path: String, _ query: [URLQueryItem], token: String) async throws -> [String: Any] {
        var parts = URLComponents(string: "https://gmail.googleapis.com/gmail/v1/users/me/" + path)!
        parts.queryItems = query
        var request = URLRequest(url: parts.url!)
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        for wait in [5.0, 15, 30, 60, 60, 0] {
            let (data, response) = try await URLSession.shared.data(for: request)
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            if (200..<300).contains(status) {
                return (try JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
            }
            let body = String(data: data.prefix(400), encoding: .utf8) ?? ""
            let limited = status == 429 || (status == 403 && body.lowercased().contains("quota"))
            guard limited, wait > 0 else { throw ServiceError("Gmail answered \(status). \(body)") }
            try await Task.sleep(for: .seconds(wait))
        }
        throw ServiceError("Gmail kept refusing because of its rate limit. Try again in a few minutes.")
    }

    // Emails already read are kept on this phone, so later checks fetch only new ones.
    private struct Cached: Codable {
        var date: Date
        var subject: String
        var body: String
    }

    private static let cacheFile = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("gmail-receipts.json")

    private static func loadCache() -> [String: Cached] {
        guard let data = try? Data(contentsOf: cacheFile) else { return [:] }
        return (try? JSONDecoder().decode([String: Cached].self, from: data)) ?? [:]
    }

    private static func saveCache(_ cache: [String: Cached]) {
        try? FileManager.default.createDirectory(at: cacheFile.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? JSONEncoder().encode(cache).write(to: cacheFile, options: [.atomic, .completeFileProtection])
    }

    static func forgetCache() { try? FileManager.default.removeItem(at: cacheFile) }

    static let travelSenders = ["airbnb.com", "booking.com", "agoda.com", "hotels.com", "expedia.com", "trip.com", "airasia.com",
                                "britishairways.com", "ba.com", "qatarairways.com", "vietjetair.com", "thaiairways.com",
                                "bangkokair.com", "nokair.com", "flyscoot.com", "easyjet.com", "ryanair.com", "ita-airways.com",
                                "skyscanner.net", "kiwi.com"]

    /// Every email from Grab since `since`.
    static func grabReceipts(since: Date, progress: @escaping (Int, Int) -> Void = { _, _ in }) async throws -> [GrabReceipt] {
        try await messages(from: ["grab.com"], since: since, progress: progress)
    }

    /// Booking and ticket emails from accommodation sites and airlines since `since`.
    static func travelReceipts(since: Date, progress: @escaping (Int, Int) -> Void = { _, _ in }) async throws -> [GrabReceipt] {
        try await messages(from: travelSenders, since: since, progress: progress)
    }

    /// Only messages from the named senders are ever requested.
    private static func messages(from senders: [String], since: Date, progress: @escaping (Int, Int) -> Void) async throws -> [GrabReceipt] {
        let token = try await accessToken()
        let day = since.formatted(.iso8601.year().month().day().dateSeparator(.omitted))
        let after = "\(day.prefix(4))/\(day.dropFirst(4).prefix(2))/\(day.suffix(2))"
        var ids: [String] = []
        var page: String?
        repeat {
            var query = [URLQueryItem(name: "q", value: "from:(\(senders.joined(separator: " OR "))) after:\(after) -category:promotions"), .init(name: "maxResults", value: "500")]
            if let page { query.append(.init(name: "pageToken", value: page)) }
            let list = try await get("messages", query, token: token)
            ids += (list["messages"] as? [[String: Any]] ?? []).compactMap { $0["id"] as? String }
            page = list["nextPageToken"] as? String
        } while page != nil

        // Two at a time, saving as it goes: faster than one by one, gentle on Gmail's
        // per-minute limit, and an interrupted run resumes where it stopped.
        var cache = loadCache()
        let missing = ids.filter { cache[$0] == nil }
        progress(ids.count - missing.count, ids.count)
        for start in stride(from: 0, to: missing.count, by: 2) {
            let batch = Array(missing[start..<min(start + 2, missing.count)])
            let fetched = try await withThrowingTaskGroup(of: GrabReceipt.self) { group in
                for id in batch {
                    group.addTask { try await message(id, token: token) }
                }
                var out: [GrabReceipt] = []
                for try await receipt in group { out.append(receipt) }
                return out
            }
            for r in fetched { cache[r.id] = Cached(date: r.date, subject: r.subject, body: String(r.text.dropFirst(r.subject.count + 1))) }
            if start % 20 == 0 || start + 2 >= missing.count { saveCache(cache) }
            progress(ids.count - missing.count + min(start + 2, missing.count), ids.count)
        }
        return ids.compactMap { id in cache[id].map { GrabReceipt(id: id, date: $0.date, subject: $0.subject, body: $0.body) } }
    }

    nonisolated private static func message(_ id: String, token: String) async throws -> GrabReceipt {
        let message = try await get("messages/\(id)", [.init(name: "format", value: "full")], token: token)
        let payload = message["payload"] as? [String: Any] ?? [:]
        let headers = payload["headers"] as? [[String: Any]] ?? []
        let subject = headers.first { ($0["name"] as? String)?.lowercased() == "subject" }?["value"] as? String ?? ""
        let millis = Double(message["internalDate"] as? String ?? "") ?? 0
        return GrabReceipt(id: id, date: Date(timeIntervalSince1970: millis / 1000), subject: subject, body: text(of: payload))
    }

    /// Walks the MIME tree and joins the readable parts.
    nonisolated private static func text(of part: [String: Any]) -> String {
        var out = ""
        let mime = part["mimeType"] as? String ?? ""
        if let body = part["body"] as? [String: Any], let encoded = body["data"] as? String, mime.hasPrefix("text/") {
            var b64 = encoded.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
            while b64.count % 4 != 0 { b64 += "=" }
            if let data = Data(base64Encoded: b64), let string = String(data: data, encoding: .utf8) {
                out += (mime == "text/html" ? HTMLText.strip(string) : string) + "\n"
            }
        }
        for child in part["parts"] as? [[String: Any]] ?? [] { out += text(of: child) }
        return out
    }
}
