import Foundation
import Security

public enum OpenBankingError: Error, LocalizedError {
    case badKey(String)
    case signing(String)

    public var errorDescription: String? {
        switch self {
        case .badKey(let why): return "The private key could not be read: \(why)"
        case .signing(let why): return "Could not sign the request: \(why)"
        }
    }
}

/// Request signing for the Enable Banking API: an RS256 JWT whose `kid` is the application id.
public enum BankJWT {
    public static func make(appID: String, privateKeyPEM: String, now: Date = Date(), lifetime: TimeInterval = 3600) throws -> String {
        let header = #"{"typ":"JWT","alg":"RS256","kid":"\#(appID)"}"#
        let iat = Int(now.timeIntervalSince1970)
        let body = #"{"iss":"enablebanking.com","aud":"api.enablebanking.com","iat":\#(iat),"exp":\#(iat + Int(lifetime))}"#
        let signingInput = base64url(Data(header.utf8)) + "." + base64url(Data(body.utf8))
        let key = try privateKey(pem: privateKeyPEM)
        var error: Unmanaged<CFError>?
        guard let signature = SecKeyCreateSignature(key, .rsaSignatureMessagePKCS1v15SHA256, Data(signingInput.utf8) as CFData, &error) else {
            throw OpenBankingError.signing(error?.takeRetainedValue().localizedDescription ?? "unknown error")
        }
        return signingInput + "." + base64url(signature as Data)
    }

    public static func base64url(_ data: Data) -> String {
        data.base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    /// Accepts "BEGIN PRIVATE KEY" (PKCS#8) and "BEGIN RSA PRIVATE KEY" (PKCS#1) PEM text.
    public static func privateKey(pem: String) throws -> SecKey {
        let lines = pem.components(separatedBy: .newlines).map { $0.trimmingCharacters(in: .whitespaces) }
        let base64 = lines.filter { !$0.hasPrefix("-----") && !$0.isEmpty }.joined()
        guard var der = Data(base64Encoded: base64), !der.isEmpty else { throw OpenBankingError.badKey("it is not PEM text.") }
        if !pem.contains("BEGIN RSA PRIVATE KEY") { der = try unwrapPKCS8(der) }
        let attributes: [CFString: Any] = [kSecAttrKeyType: kSecAttrKeyTypeRSA, kSecAttrKeyClass: kSecAttrKeyClassPrivate]
        var error: Unmanaged<CFError>?
        guard let key = SecKeyCreateWithData(der as CFData, attributes as CFDictionary, &error) else {
            throw OpenBankingError.badKey(error?.takeRetainedValue().localizedDescription ?? "not an RSA private key.")
        }
        return key
    }

    /// PKCS#8 wraps the RSA key as SEQUENCE { version, algorithm, OCTET STRING { key } }; returns the inner key.
    static func unwrapPKCS8(_ der: Data) throws -> Data {
        let bytes = [UInt8](der)
        var i = 0
        func header() throws -> (tag: UInt8, length: Int) {
            guard i + 2 <= bytes.count else { throw OpenBankingError.badKey("it is cut short.") }
            let tag = bytes[i]
            var length = Int(bytes[i + 1])
            i += 2
            if length & 0x80 != 0 {
                let count = length & 0x7f
                guard count <= 4, i + count <= bytes.count else { throw OpenBankingError.badKey("it is malformed.") }
                length = bytes[i..<i + count].reduce(0) { $0 << 8 | Int($1) }
                i += count
            }
            return (tag, length)
        }
        guard try header().tag == 0x30 else { throw OpenBankingError.badKey("it is malformed.") }
        let version = try header()
        i += version.length
        let algorithm = try header()
        i += algorithm.length
        let key = try header()
        guard key.tag == 0x04, i + key.length <= bytes.count else { throw OpenBankingError.badKey("it is not a PKCS#8 key.") }
        return Data(bytes[i..<i + key.length])
    }
}

/// One transaction as the bank feed returns it. Every field is optional because banks differ.
public struct FeedTransaction: Decodable, Sendable {
    public struct Amount: Decodable, Sendable {
        public var amount: String
        public var currency: String

        enum CodingKeys: String, CodingKey { case amount, currency }
        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            currency = (try? c.decode(String.self, forKey: .currency)) ?? "GBP"
            if let s = try? c.decode(String.self, forKey: .amount) { amount = s }
            else { amount = String(try c.decode(Double.self, forKey: .amount)) }
        }
    }
    public struct Party: Decodable, Sendable { public var name: String? }
    public struct Code: Decodable, Sendable { public var description: String? }

    public var entry_reference: String?
    public var transaction_id: String?
    public var transaction_amount: Amount
    public var credit_debit_indicator: String?
    public var status: String?
    public var booking_date: String?
    public var value_date: String?
    public var transaction_date: String?
    public var remittance_information: [String]?
    public var creditor: Party?
    public var debtor: Party?
    public var bank_transaction_code: Code?
}

public struct FeedPage: Decodable, Sendable {
    public var transactions: [FeedTransaction]
    public var continuation_key: String?
}

public enum FeedMapper {
    static let currencyCountry = ["THB": "TH", "VND": "VN", "EUR": "EU", "USD": "US", "MYR": "MY", "SGD": "SG", "QAR": "QA",
                                  "IDR": "ID", "KHR": "KH", "LAK": "LA", "JPY": "JP", "HKD": "HK"]
    static let ownMoves = ["EXCHANGED TO", "EXCHANGED FROM", "TOP-UP", "TOP UP", "OPEN BANKING DEPOSIT", "B/CARD", "BARCLAYCARD",
                           "PAYMENT BY DIRECT DEBIT", "PAYMENT RECEIVED", "TRANSFER FROM SORT CODE", "TRANSFER TO SORT CODE"]

    /// Booked transactions only: pending ones change id and amount before they settle.
    /// `ownerName` (as printed on statements) marks payments between the user's own accounts.
    public static func parsed(_ t: FeedTransaction, source: Source, account: String, ownerName: String) -> ParsedTransaction? {
        guard (t.status ?? "BOOK").uppercased() == "BOOK",
              let date = [t.booking_date, t.transaction_date, t.value_date].compactMap({ $0 }).compactMap({ Parse.date(String($0.prefix(10))) }).first,
              var amount = Decimal(string: t.transaction_amount.amount, locale: Locale(identifier: "en_US_POSIX")) else { return nil }
        let debit = (t.credit_debit_indicator ?? "DBIT").uppercased() != "CRDT"
        amount = debit ? -abs(amount) : abs(amount)
        let remittance = Merchant.clean((t.remittance_information ?? []).joined(separator: " "))
        let counterparty = Merchant.clean((debit ? t.creditor?.name : t.debtor?.name) ?? "")
        let description = counterparty.isEmpty ? (remittance.isEmpty ? (t.bank_transaction_code?.description ?? "Transaction") : remittance) : counterparty
        let detail = counterparty.isEmpty ? "" : remittance
        let text = (description + " " + detail).uppercased()
        let owner = ownerName.trimmingCharacters(in: .whitespaces).uppercased()
        var kind = Kind.other
        if (!owner.isEmpty && text.contains(owner)) || ownMoves.contains(where: { text.contains($0) }) { kind = .internal }
        else if text.contains("CASH WITHDRAWAL") || text.contains("CASH MACHINE") || text.contains(" ATM ") { kind = .atm }
        else if text.contains("DIRECT DEBIT") { kind = .directDebit }
        let currency = t.transaction_amount.currency.uppercased()
        var p = ParsedTransaction(date: date, amount: amount, currency: currency, description: description, source: source,
                                  account: account, kind: kind, detail: detail,
                                  country: currency == "GBP" ? "" : (currencyCountry[currency] ?? ""))
        let reference = t.transaction_id ?? t.entry_reference ?? ""
        let seed = reference.isEmpty ? "\(Int(date.timeIntervalSince1970))|\(amount)|\(description)|\(detail)" : reference
        p.id = "feed-" + Importer.fnv1a("\(source.rawValue)|\(account)|\(seed)")
        return p
    }
}
