import Foundation

public struct Classification: Equatable, Sendable {
    public var category: SpendCategory
    public var region: Region
    public init(_ category: SpendCategory, _ region: Region) {
        self.category = category
        self.region = region
    }
}

public struct Rule: Sendable {
    public let keywords: [String]
    public let category: SpendCategory
    /// nil means "decide from the account and the date".
    public let region: Region?
}

public struct Categoriser: Sendable {
    /// The day the user stopped living in the UK. Before it, everyday spending
    /// defaults to UK; after it, card spending defaults to abroad.
    public var moveDate: Date?
    /// The user's own choices, keyed by `Merchant.key`. They beat every rule.
    public var overrides: [String: Classification]

    /// Single payments with a known purpose, from the user's personal rules.
    private let payments: [PersonalRules.Payment]
    /// The built-in rules with the personal ones before and after them.
    private let rules: [Rule]

    public init(moveDate: Date? = nil, overrides: [String: Classification] = [:], personal: PersonalRules = PersonalRules()) {
        self.moveDate = moveDate
        self.overrides = overrides
        payments = personal.payments ?? []
        rules = (personal.first ?? []).map(\.rule) + Self.builtIn + (personal.last ?? []).map(\.rule)
    }

    private static func rule(_ category: SpendCategory, _ region: Region?, _ keywords: String...) -> Rule {
        Rule(keywords: keywords, category: category, region: region)
    }

    /// First match wins, so specific names sit above general ones.
    public static let builtIn: [Rule] = [
        rule(.family, .uk, "FAMILY ALLOWANCE"),
        rule(.subscriptions, .online, "NETLIFY", "MEETUP"),
        rule(.insurance, .abroad, "CIGNA", "SAFETYWING", "GENKI", "BUPA GLOBAL", "ALLIANZ CARE"),
        rule(.tax, .uk, "HMRC"),
        rule(.transfer, nil, "COINBASE", "IBKR", "INTERACTIVE BROKERS", "KRAKEN", "BINANCE"),
        rule(.housing, .uk, "HALIFAX"),
        rule(.bills, .uk, "BG SERVICES", "TESCO INSURANCE"),
        rule(.accommodation, .abroad, "BKG*"),
        rule(.flights, .abroad, "BRITISH AWYS", "QATARAIR", "AIRASIA"),
        rule(.transport, .abroad, "GRABTAXI", "GRAB TAXI"),
        rule(.eatingOut, .abroad, "GRABFOOD", "GRAB FOOD"),
        rule(.grab, .abroad, "GRAB"),
        rule(.housing, .uk, "MORTGAGE", "MTG", "COUNCIL TAX", "COUNCIL", "LBOROUGH", "LONDON BOROUGH", "SERVICE CHARGE",
             "GROUND RENT", "HOME INSURANCE", "BUILDINGS INS"),
        rule(.bills, .uk, "VODAFONE", "THAMES WATER", "BRITISH GAS", "OCTOPUS ENERGY", "EDF ENERGY", "E.ON", "EON NEXT",
             "OVO ENERGY", "SCOTTISH POWER", "BULB", "TV LICENCE", "TV LICENSING", "BT GROUP", "VIRGIN MEDIA", "SKY DIGITAL",
             "HYPEROPTIC", "COMMUNITY FIBRE", "THREE.CO.UK", "O2 ", "EE LIMITED", "GIFFGAFF"),
        rule(.bills, nil, "AIS ", "TRUE MOVE", "TRUEMOVE", "DTAC", "AIRALO", "HOLAFLY"),
        rule(.accommodation, .abroad, "AIRBNB", "BOOKING.COM", "BOOKING COM", "AGODA", "HOTELS.COM", "EXPEDIA", "HOSTELWORLD",
             "HOTEL", "RESORT", "HOSTEL", "GUESTHOUSE", "GUEST HOUSE", "VILLA "),
        rule(.flights, .abroad, "AIRASIA", "AIR ASIA", "THAI AIRWAYS", "THAI VIETJET", "VIETJET", "NOK AIR", "THAI LION",
             "BANGKOK AIRWAYS", "FLYSCOOT", "SCOOT ", "SINGAPORE AIR", "CATHAY", "EMIRATES", "QATAR AIR", "ETIHAD", "BRITISH AIRWAYS",
             "BRITISH A ", "EASYJET", "RYANAIR", "ITA AIRWAYS", "WIZZ", "LUFTHANSA", "KLM", "TURKISH AIR", "VIETNAM AIRLINES",
             "MALAYSIA AIRLINES", "BATIK AIR", "CEBU PACIFIC", "SKYSCANNER", "TRIP.COM", "KIWI.COM", "AIRLINE", "AIRWAYS"),
        rule(.eatingOut, .abroad, "GRABFOOD", "GRAB FOOD", "FOODPANDA", "LINEMAN", "LINE MAN", "ROBINHOOD"),
        rule(.eatingOut, nil, "CAFE AMAZON", "AMAZON CAFE", "DELIVEROO", "UBER EATS", "UBEREATS", "JUST EAT", "JUSTEAT"),
        rule(.transport, .abroad, "BOLT", "GOJEK", "BTS ", "MRT ", "RABBIT", "12GO", "INDRIVE", "MUVMI", "XANH SM"),
        rule(.transport, .uk, "TFL", "TRANSPORT FOR LONDON", "TRAINLINE", "NATIONAL RAIL", "LNER", "GWR", "HEATHROW EXPRESS",
             "GATWICK EXPRESS"),
        rule(.transport, nil, "UBER", "TAXI", "TRENITALIA", "ITALO", "PARKING", "PETROL", " SHELL ", " ESSO ", "CARS ON BOOKING", "BP "),
        rule(.subscriptions, .online, "ANTHROPIC", "CLAUDE", "OPENAI", "CHATGPT", "CURSOR", "GITHUB", "NETFLIX", "SPOTIFY",
             "APPLE.COM/BILL", "ICLOUD", "GOOGLE ONE", "GOOGLE STORAGE", "GOOGLE *", "YOUTUBE", "DISNEY", "AMAZON PRIME",
             "PRIME VIDEO", "AUDIBLE", "KINDLE", "MICROSOFT", "ADOBE", "DROPBOX", "NOTION", "1PASSWORD", "NORDVPN", "EXPRESSVPN",
             "PERPLEXITY", "MIDJOURNEY", "VERCEL", "CLOUDFLARE", "PATREON", "SUBSTACK", "MEDIUM.COM", "REVOLUT PREMIUM",
             "REVOLUT METAL", "PLAN FEE"),
        rule(.shopping, .online, "AMAZON", "AMZN", "EBAY", "ALIEXPRESS", "ETSY"),
        rule(.shopping, .abroad, "LAZADA", "SHOPEE", "UNIQLO", "DECATHLON", "CENTRAL DEPT", "SIAM PARAGON", "POWER BUY"),
        rule(.groceries, nil, "SUPERMERCAT", "SUPERMARKET", "MINIMART", "MINI MART"),
        rule(.groceries, .abroad, "7-ELEVEN", "7 ELEVEN", "7-11", "SEVEN ELEVEN", " TOPS", "BIG C", "BIGC", "LOTUS", "MAKRO",
             "VILLA MARKET", "GOURMET MARKET", "FOODLAND", "MAX VALU", "MAXVALU", "FAMILYMART", "FAMILY MART", "RIMPING",
             "CONAD", "ESSELUNGA", "COOP ", "CARREFOUR", "LIDL", "EUROSPIN", "PAM ", "WINMART", "COLD STORAGE", "FAIRPRICE"),
        rule(.groceries, .uk, "TESCO", "SAINSBURY", "WAITROSE", "MARKS&SPENCER", "MARKS & SPENCER", "M&S ", "ASDA", "MORRISONS",
             " ALDI", "CO-OP", "OCADO", "ICELAND"),
        rule(.eatingOut, nil, "KEBAB", "TANDOOR", " PHO ", "CHIPOTLE", "SHAWARMA", "STEAK", "FRASCHETTA", "GELATO",
             "RESTAURANT", "RISTORANTE", "TRATTORIA", "PIZZERIA", "OSTERIA", "CAFE", "COFFEE", "STARBUCKS",
             "MCDONALD", "KFC", "BURGER", "PIZZA", "SUSHI", "RAMEN", "NOODLE", "BISTRO", "BAR ", "PUB ", "BAKERY", "KITCHEN",
             "GRILL", "EATERY", "DINER", "PRET A MANGER", "COSTA", "NANDO", "AFTER YOU", "BREWERY"),
        rule(.health, nil, "PHARMACY", "BOOTS", "WATSONS", "HOSPITAL", "CLINIC", "DENTAL", "DENTIST", "BUPA", "INSURANCE",
             "GYM", "FITNESS", "MASSAGE", "SPA "),
        rule(.entertainment, nil, "CINEWORLD", "ROYAL ALBERT HALL", "BARBICAN", "AXS TICKETS", "DICE ", "SKIPASS",
             "CINEMA", "MAJOR CINEPLEX", "SF CINEMA", "TICKETMASTER", "EVENTBRITE", "STEAM", "PLAYSTATION",
             "NINTENDO", "MUSEUM", "KLOOK", "GETYOURGUIDE", "VIATOR"),
        // Less telling names. Last, so the words above win.
        rule(.eatingOut, nil, "FIVE GUYS", " ITSU ", "GAIL'S", "GAILS ", "SHAKE SHACK", "MARUGAME", "KOKORO", "ICE CRE", "GELATIERA",
             "GELATI ", "GELATERIA", "FALAFEL", "TRAMEZZINARI", "BIRRERIA", " FORNO", "RIFUGIO", "MOOKRATA", "DEAN AND DELUCA",
             "SALAD STOP", "JUICES"),
        rule(.groceries, nil, "MINI MARKET", "TODIS"),
        rule(.entertainment, nil, "MEGATIX", "TICKETMEL"),
        rule(.transport, nil, "THAMESLINK", "TSGN", " ATAC ", "PARCHEGGIO", " ENI "),
        rule(.shopping, nil, " OVS ", "HAMLEYS", "APPLE CENTRAL WORLD", "APPLE STORE", "EMPORIUM", "EMQUARTIER", "DUTY FREE", "RYMAN",
             "SNAPPY SNAPS", "TABACCHERIA"),
        rule(.health, nil, "CHEMIST", "BARBE"),
        rule(.bills, nil, "1GLOBAL"),
        rule(.fees, nil, "INTEREST", "LATE FEE", "OVERDRAFT", "COMMISSION", "ATM FEE"),
    ]

    static let ownAccountWords = ["REVOLUT", "BARCLAYCARD", "BCARD", "B/CARD", "BARCLAYS BANK CARD", "TO SAVINGS", "FROM SAVINGS",
                                  "SAVINGS ACCOUNT", "ISA "]
    static let cardRepaymentWords = ["PAYMENT", "THANK YOU", "DIRECT DEBIT", "RECEIVED"]

    public func classify(_ t: ParsedTransaction) -> Classification {
        let text = " " + t.description.uppercased() + " " + t.detail.uppercased() + " "

        // 1. Money moving between the user's own accounts is not income or spending.
        if isOwnTransfer(t, text: text) { return Classification(.transfer, defaultRegion(t, .transfer)) }

        // 2. The user's own choice for this merchant.
        if let own = overrides[t.merchantKey] { return own }

        // 2b. Payments explained one by one.
        if !payments.isEmpty {
            let day = t.date.formatted(.iso8601.year().month().day())
            if let known = payments.first(where: { $0.date == day && $0.amount == t.amount && $0.source == t.source }) {
                return Classification(known.category, known.region)
            }
        }

        // 3. Cash machines.
        if t.kind == .atm || text.contains(" ATM ") || text.contains("CASH WITHDRAWAL") {
            return Classification(.cash, defaultRegion(t, .cash))
        }

        // 4. Keyword rules.
        for rule in rules where rule.keywords.contains(where: { text.contains($0) }) {
            return Classification(rule.category, region(for: t, category: rule.category, ruleRegion: rule.region))
        }
        if t.kind == .fee { return Classification(.fees, defaultRegion(t, .fees)) }

        // 5. Fallbacks.
        if t.amount > 0, t.source == .barclays { return Classification(.income, .uk) }
        return Classification(.other, defaultRegion(t, .other))
    }

    func isOwnTransfer(_ t: ParsedTransaction, text: String) -> Bool {
        if t.kind == .internal { return true }
        switch t.source {
        case .revolut:
            if t.kind == .topup || t.kind == .exchange { return true }
            // Incoming transfers are treated as the user's own money arriving.
            return t.kind == .transfer && t.amount > 0
        case .barclays:
            return Self.ownAccountWords.contains { text.contains($0) }
        case .barclaycard:
            return t.amount > 0 && Self.cardRepaymentWords.contains { text.contains($0) }
                && !rules.contains { $0.keywords.contains { text.contains($0) } && $0.category != .fees }
        case .manual:
            return false
        }
    }

    func region(for t: ParsedTransaction, category: SpendCategory, ruleRegion: Region?) -> Region {
        guard let ruleRegion else { return defaultRegion(t, category) }
        // A UK chain rule must not override a statement that says otherwise, and vice versa.
        if !t.country.isEmpty, ruleRegion != .online, category != .accommodation, category != .flights,
           category != .family, category != .tax, category != .housing, category != .insurance, category != .loan, category != .renovation {
            return t.country == "GB" ? .uk : .abroad
        }
        // A rule that says "abroad" (hotels, flights) still means a trip, even
        // before the move; a rule that says "UK" or "online" is always right.
        return ruleRegion
    }

    func defaultRegion(_ t: ParsedTransaction, _ category: SpendCategory) -> Region {
        if category == .subscriptions { return .online }
        if category == .income { return .uk }
        // The statement naming the merchant's country beats any guess.
        if !t.country.isEmpty { return t.country == "GB" ? .uk : .abroad }
        switch t.source {
        case .revolut: return .abroad
        case .barclays: return .uk
        case .barclaycard, .manual:
            guard let moveDate else { return t.source == .manual ? .abroad : .uk }
            return t.date >= moveDate ? .abroad : .uk
        }
    }
}
