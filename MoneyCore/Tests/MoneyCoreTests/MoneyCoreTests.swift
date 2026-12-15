import XCTest
@testable import MoneyCore

final class MoneyCoreTests: XCTestCase {
    func day(_ y: Int, _ m: Int, _ d: Int) -> Date {
        Analytics.calendar.date(from: DateComponents(year: y, month: m, day: d))!
    }

    // MARK: CSV

    func testCSVHandlesQuotesAndEmbeddedNewlines() {
        let rows = CSV.parse("\u{FEFF}a,b,c\r\n\"x, y\",\"say \"\"hi\"\"\",\"two\nlines\"\r\n\r\n1,,3\n")
        XCTAssertEqual(rows, [["a", "b", "c"], ["x, y", "say \"hi\"", "two\nlines"], ["1", "", "3"]])
    }

    func testAmountFormats() {
        XCTAssertEqual(Parse.amount("£1,234.56"), Decimal(string: "1234.56"))
        XCTAssertEqual(Parse.amount("-12.30"), Decimal(string: "-12.3"))
        XCTAssertEqual(Parse.amount("(5.00)"), -5)
        XCTAssertEqual(Parse.amount("12.30 CR"), Decimal(string: "12.3"))
        XCTAssertNil(Parse.amount("Visa"))
        XCTAssertNil(Parse.amount(""))
    }

    // MARK: Importers

    let barclays = """
    Number,Date,Account,Amount,Subcategory,Memo
     ,28/11/2026,20-00-00 12345678,10500.00,DIRECTDEP,ACME LTD        INVOICE 42 BGC
     ,01/11/2026,20-00-00 12345678,-1650.00,DIRECTDEBIT,HALIFAX MORTGAGE    123456 DDR
     ,03/11/2026,20-00-00 12345678,-32.00,DIRECTDEBIT,VODAFONE LTD     998877 DDR
     ,04/11/2026,20-00-00 12345678,-1000.00,PAYMENT,REVOLUT**1234*      ON 03 NOV BCC
     ,26/11/2026,20-00-00 12345678,-812.40,DIRECTDEBIT,BARCLAYCARD VISA   4929 DDR
    """

    let revolut = """
    Type,Product,Started Date,Completed Date,Description,Amount,Fee,Currency,State,Balance
    TOPUP,Current,2026-11-04 09:00:00,2026-11-04 09:00:05,Top-Up by *1234,1000.00,0.00,GBP,COMPLETED,1000.00
    CARD_PAYMENT,Current,2026-11-05 12:10:00,2026-11-06 03:00:00,Grab,-4.20,0.00,GBP,COMPLETED,995.80
    CARD_PAYMENT,Current,2026-11-05 19:10:00,2026-11-06 03:00:00,Grab,-4.20,0.00,GBP,COMPLETED,991.60
    CARD_PAYMENT,Current,2026-11-05 19:10:00,2026-11-06 03:00:00,Grab,-4.20,0.00,GBP,COMPLETED,987.40
    ATM,Current,2026-11-06 10:00:00,2026-11-06 10:00:00,Cash withdrawal at Bangkok Bank,-220.00,4.40,GBP,COMPLETED,763.00
    CARD_PAYMENT,Current,2026-11-07 10:00:00,,Tops Market,-30.00,0.00,GBP,REVERTED,763.00
    EXCHANGE,Current,2026-11-08 10:00:00,2026-11-08 10:00:00,Exchanged to THB,-100.00,0.00,GBP,COMPLETED,663.00
    """

    // No header, purchases positive, repayment marked CR.
    let barclaycard = """
    02 Nov 26,"AIRBNB * HMABCDEF, 0000000000",Visa,MR A B,Travel,,1050.00
    05 Nov 26,"ANTHROPIC, SAN FRANCISCO",Visa,MR A B,Services,,90.00
    09 Nov 26,"AMAZON.CO.UK*AB12CD, AMAZON.CO.UK",Visa,MR A B,Shopping,,23.99
    26 Nov 26,"PAYMENT RECEIVED - THANK YOU",Visa,MR A B,,,812.40 CR
    """

    func testBarclaysImport() throws {
        let r = try Importer.parse(text: barclays)
        XCTAssertEqual(r.source, .barclays)
        XCTAssertEqual(r.transactions.count, 5)
        XCTAssertEqual(r.skippedRows, 0)
        XCTAssertEqual(r.transactions[1].date, day(2026, 11, 1))
        XCTAssertEqual(r.transactions[1].amount, -1650)
        XCTAssertEqual(r.transactions[1].kind, .directDebit)
        XCTAssertEqual(r.transactions[1].description, "HALIFAX MORTGAGE 123456 DDR")
        XCTAssertEqual(r.transactions[1].account, "5678")
    }

    func testRevolutImportSkipsRevertedAndSubtractsFees() throws {
        let r = try Importer.parse(text: revolut)
        XCTAssertEqual(r.source, .revolut)
        XCTAssertEqual(r.transactions.count, 6)
        let atm = r.transactions.first { $0.kind == .atm }!
        XCTAssertEqual(atm.amount, Decimal(string: "-224.4"))
        XCTAssertFalse(r.transactions.contains { $0.description == "Tops Market" })
    }

    func testBarclaycardHeaderlessImportFlipsSigns() throws {
        let r = try Importer.parse(text: barclaycard)
        XCTAssertEqual(r.source, .barclaycard)
        XCTAssertEqual(r.transactions.map(\.amount),
                       [-1050, -90, Decimal(string: "-23.99")!, Decimal(string: "812.4")!])
        XCTAssertTrue(r.transactions[0].description.hasPrefix("AIRBNB"))
    }

    func testBarclaycardWithHeadingsAndSignedAmounts() throws {
        let text = "Date,Description,Amount\n02/11/2026,AIRBNB,-1050.00\n26/11/2026,PAYMENT THANK YOU,812.40\n"
        let r = try Importer.parse(text: text)
        XCTAssertEqual(r.transactions.map(\.amount), [-1050, Decimal(string: "812.4")!])
    }

    func testIDsAreStableAndKeepGenuineDuplicates() throws {
        let a = try Importer.parse(text: revolut).transactions
        let b = try Importer.parse(text: revolut).transactions
        XCTAssertEqual(a.map(\.id), b.map(\.id))
        // Two identical Grab rides at the same second are both kept.
        XCTAssertEqual(Set(a.map(\.id)).count, a.count)
    }

    func testUnreadableFileThrows() {
        XCTAssertThrowsError(try Importer.parse(text: "hello\nworld\n"))
        XCTAssertThrowsError(try Importer.parse(text: ""))
    }

    // MARK: Categorisation

    func classifyAll(_ text: String, move: Date? = nil) throws -> [(String, Classification)] {
        let c = Categoriser(moveDate: move)
        return try Importer.parse(text: text).transactions.map { ($0.description, c.classify($0)) }
    }

    func testBarclaysCategories() throws {
        let c = try classifyAll(barclays).map(\.1)
        XCTAssertEqual(c[0], Classification(.income, .uk))
        XCTAssertEqual(c[1], Classification(.housing, .uk))
        XCTAssertEqual(c[2], Classification(.bills, .uk))
        XCTAssertEqual(c[3].category, .transfer) // Revolut top-up
        XCTAssertEqual(c[4].category, .transfer) // Barclaycard repayment
    }

    func testRevolutCategories() throws {
        let c = try classifyAll(revolut).map(\.1)
        XCTAssertEqual(c[0].category, .transfer)
        XCTAssertEqual(c[1], Classification(.grab, .abroad))
        XCTAssertEqual(c[4], Classification(.cash, .abroad))
        XCTAssertEqual(c[5].category, .transfer)
    }

    func testBarclaycardCategories() throws {
        let c = try classifyAll(barclaycard, move: day(2026, 3, 1)).map(\.1)
        XCTAssertEqual(c[0], Classification(.accommodation, .abroad))
        XCTAssertEqual(c[1], Classification(.subscriptions, .online))
        XCTAssertEqual(c[2], Classification(.shopping, .online))
        XCTAssertEqual(c[3].category, .transfer)
    }

    func testKeywordEdgeCases() {
        let c = Categoriser(moveDate: day(2026, 3, 1))
        func cat(_ text: String, _ source: Source = .revolut, _ amount: Decimal = -10) -> SpendCategory {
            c.classify(ParsedTransaction(date: day(2026, 11, 1), amount: amount, description: text, source: source, kind: .card)).category
        }
        XCTAssertEqual(cat("Cafe Amazon"), .eatingOut)
        XCTAssertEqual(cat("GrabFood"), .eatingOut)
        XCTAssertEqual(cat("Coffee Club"), .eatingOut)
        XCTAssertEqual(cat("Laptops Direct"), .other)
        XCTAssertEqual(cat("Amazon Prime"), .subscriptions)
        XCTAssertEqual(cat("AIRBNB REFUND", .barclaycard, 200), .accommodation)
        XCTAssertEqual(cat("Random Shop"), .other)
    }

    func testOverridesAndMoveDate() {
        let before = ParsedTransaction(date: day(2026, 1, 5), amount: -9, description: "JOE'S 123", source: .barclaycard)
        let after = ParsedTransaction(date: day(2026, 6, 5), amount: -9, description: "JOE'S 456", source: .barclaycard)
        var c = Categoriser(moveDate: day(2026, 3, 1))
        XCTAssertEqual(c.classify(before), Classification(.other, .uk))
        XCTAssertEqual(c.classify(after), Classification(.other, .abroad))
        XCTAssertEqual(before.merchantKey, after.merchantKey)
        c.overrides[before.merchantKey] = Classification(.eatingOut, .uk)
        XCTAssertEqual(c.classify(after), Classification(.eatingOut, .uk))
    }

    func testExtractedStatementFormat() throws {
        let text = """
        Date,Source,Account,Amount,Currency,AmountGBP,Description,Kind,Country,Detail
        2026-11-04,revolut,THB,-440.00,THB,-10.00,Grab,card,TH,"To: Www.grab.com, Bangkok, TH"
        2026-11-06,revolut,THB,-20.00,THB,-0.45,Grab,card,TH,"To: Grabtaxi, Bangkok, TH"
        2026-11-12,revolut,GBP,-100.00,GBP,-100.00,Exchanged to THB,internal,,"4,400.00 THB"
        2026-11-01,revolut,GBP,-250.00,GBP,-250.00,Family allowance,transfer,,
        2026-06-02,revolut,GBP,-5.00,GBP,-5.00,Tesco,card,GB,"To: Tesco Stores, London"
        2026-04-10,revolut,EUR,-12.00,EUR,-10.40,Tesco,card,IT,To: Tesco Roma
        2026-02-01,barclaycard,0001,-25.00,GBP,-25.00,"Paypal *Deliveroo, 00000000000",card,,
        2026-02-02,barclays,0000,-980.00,GBP,-980.00,Direct Debit to Halifax,directDebit,GB,Ref: 1000000000000000
        2026-01-26,barclays,0000,-500.00,GBP,-500.00,Bill Payment to Someone,internal,GB,Ref: to Revolut
        """
        let r = try Importer.parse(text: text)
        XCTAssertEqual(r.transactions.count, 9)
        XCTAssertEqual(r.transactions[0].gbp, Decimal(string: "-10"))
        XCTAssertEqual(r.transactions[6].merchantKey, "DELIVEROO")
        let c = Categoriser(moveDate: day(2026, 7, 1))
        let got = r.transactions.map { c.classify($0) }
        XCTAssertEqual(got[0], Classification(.grab, .abroad))
        XCTAssertEqual(got[1], Classification(.transport, .abroad))
        XCTAssertEqual(got[2].category, .transfer)
        XCTAssertEqual(got[3].category, .family)
        XCTAssertEqual(got[4], Classification(.groceries, .uk))
        XCTAssertEqual(got[5], Classification(.groceries, .abroad)) // the statement's country beats the UK-chain rule
        XCTAssertEqual(got[6].category, .eatingOut)
        XCTAssertEqual(got[7], Classification(.housing, .uk))
        XCTAssertEqual(got[8].category, .transfer)
    }

    /// Runs only on a machine that has private statements and rules: every row must be read once and only once.
    func testRealStatementsIfPresent() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("../../..").standardized
        guard let text = try? String(contentsOf: root.appendingPathComponent("data/extracted/transactions.csv"), encoding: .utf8),
              let personal = try? PersonalRules(contentsOf: root.appendingPathComponent("Personal/PersonalRules.json")) else {
            throw XCTSkip("no private data")
        }
        let r = try Importer.parse(text: text)
        XCTAssertEqual(r.skippedRows, 0)
        XCTAssertEqual(Set(r.transactions.map(\.id)).count, r.transactions.count)
        let move = personal.moveDate.flatMap(Parse.date)
        let c = Categoriser(moveDate: move, personal: personal)
        var totals: [String: (Int, Double)] = [:]
        let entries = r.transactions.map { t -> Entry in
            let k = c.classify(t)
            return Entry(date: t.date, amount: NSDecimalNumber(decimal: t.gbp ?? 0).doubleValue, category: k.category, region: k.region)
        }
        for e in entries {
            totals[e.category.rawValue] = ((totals[e.category.rawValue]?.0 ?? 0) + 1, (totals[e.category.rawValue]?.1 ?? 0) + e.amount)
        }
        for (k, v) in totals.sorted(by: { $0.key < $1.key }) { print("SUMMARY", k, v.0, Int(v.1)) }
        let until = r.transactions.map(\.date).max()!
        let spread = entries.flatMap { Analytics.spread($0, over: $0.category.defaultSpreadMonths, until: until) }
        for m in Analytics.monthly(spread, moveDate: move) {
            let cats = m.byCategory.sorted { $0.key.rawValue < $1.key.rawValue }.map { "\($0.key.rawValue)=\(Int($0.value.rounded()))" }
            print("MONTH", m.month.formatted(.iso8601.year().month()), "income=\(Int(m.income))", "spend=\(Int(m.spending))", cats.joined(separator: " "))
        }
    }

    // MARK: Analytics

    func testMonthlyTotalsIgnoreTransfersAndNetRefunds() {
        let entries = [
            Entry(date: day(2026, 1, 28), amount: 7000, category: .income, region: .uk),
            Entry(date: day(2026, 1, 3), amount: -1650, category: .housing, region: .uk),
            Entry(date: day(2026, 1, 9), amount: -100, category: .shopping, region: .online),
            Entry(date: day(2026, 1, 12), amount: 40, category: .shopping, region: .online),
            Entry(date: day(2026, 1, 26), amount: -800, category: .transfer, region: .uk),
            Entry(date: day(2026, 3, 2), amount: -50, category: .eatingOut, region: .abroad),
        ]
        let months = Analytics.monthly(entries)
        XCTAssertEqual(months.count, 3) // February is present and empty
        XCTAssertEqual(months[0].income, 7000)
        XCTAssertEqual(months[0].spending, 1710)
        XCTAssertEqual(months[0].byCategory[.shopping], 60)
        XCTAssertEqual(months[0].saved, 5290)
        XCTAssertEqual(months[1].spending, 0)
        XCTAssertEqual(months[2].byRegion[.abroad], 50)
        XCTAssertEqual(months[2].spending(in: .food), 50)
    }

    func testBuckets() {
        let move = day(2026, 7, 1)
        func bucket(_ c: SpendCategory, _ r: Region, _ d: Date) -> Bucket? {
            Bucket(category: c, region: r, date: d, moveDate: move)
        }
        XCTAssertEqual(bucket(.housing, .uk, day(2026, 10, 1)), .londonHome)
        XCTAssertEqual(bucket(.bills, .uk, day(2026, 2, 1)), .londonHome)
        XCTAssertEqual(bucket(.family, .uk, day(2026, 10, 1)), .family)
        XCTAssertEqual(bucket(.flights, .abroad, day(2026, 10, 1)), .abroad)
        XCTAssertEqual(bucket(.eatingOut, .abroad, day(2026, 4, 1)), .rest) // a trip before the move
        XCTAssertEqual(bucket(.subscriptions, .online, day(2026, 10, 1)), .rest)
        XCTAssertNil(bucket(.transfer, .uk, day(2026, 10, 1)))
        XCTAssertNil(bucket(.income, .uk, day(2026, 10, 1)))
        let months = Analytics.monthly([
            Entry(date: day(2026, 10, 2), amount: -1700, category: .housing, region: .uk),
            Entry(date: day(2026, 10, 3), amount: -900, category: .accommodation, region: .abroad),
            Entry(date: day(2026, 10, 4), amount: -1200, category: .family, region: .uk),
            Entry(date: day(2026, 10, 5), amount: -20, category: .subscriptions, region: .online),
        ], moveDate: move)
        XCTAssertEqual(months[0].byBucket, [.londonHome: 1700, .abroad: 900, .family: 1200, .rest: 20])
        XCTAssertEqual(months[0].byBucket.values.reduce(0, +), months[0].spending)
    }

    func testSpreadSplitsAnUpfrontCostAndStopsAtTheLastMonth() {
        let e = Entry(date: day(2026, 9, 17), amount: -1200, category: .insurance, region: .abroad)
        let parts = Analytics.spread(e, over: 12, until: day(2026, 12, 14))
        XCTAssertEqual(parts.map(\.date), [day(2026, 9, 17), day(2026, 10, 1), day(2026, 11, 1), day(2026, 12, 1)])
        XCTAssertTrue(parts.allSatisfy { $0.amount == -100 })
        XCTAssertEqual(Analytics.spread(e, over: 1, until: day(2026, 12, 14)).count, 1)
        XCTAssertEqual(Analytics.spreadParts(of: day(2026, 9, 17), over: 12, in: day(2026, 10, 1)..<day(2026, 12, 1)), 2)
        XCTAssertEqual(Analytics.spreadParts(of: day(2026, 9, 17), over: 1, in: day(2026, 10, 1)..<day(2026, 12, 1)), 0)
        XCTAssertEqual(SpendCategory.insurance.defaultSpreadMonths, 12)
    }

    func testGrabGuess() {
        // 4 Nov 2026 is a Wednesday, 7 Nov a Saturday.
        let g = GrabHeuristic.guess([
            ("a", day(2026, 11, 4), -10.7), ("b", day(2026, 11, 4), -1.2), ("c", day(2026, 11, 4), -3.0),
            ("d", day(2026, 11, 7), -15.0), ("e", day(2026, 11, 7), -4.0),
        ])
        XCTAssertEqual(g, ["a": .eatingOut, "b": .transport, "c": .transport, "d": .transport, "e": .transport])
    }

    func testInsuranceRule() {
        let c = Categoriser(moveDate: day(2026, 7, 1))
        let cigna = ParsedTransaction(date: day(2026, 9, 17), amount: -1200, description: "Cigna", source: .revolut,
                                      kind: .card, country: "GB")
        XCTAssertEqual(c.classify(cigna), Classification(.insurance, .abroad))
    }

    // MARK: Gmail receipts

    func testReceiptKindAndAmount() {
        let food = GrabReceipt(id: "1", date: day(2026, 11, 4), subject: "Your Grab E-Receipt",
                               body: "GrabFood order from Example Kitchen. Subtotal THB 410.00 Delivery fee 44 Total paid ฿452.00")
        let ride = GrabReceipt(id: "2", date: day(2026, 11, 4), subject: "Your Grab E-Receipt",
                               body: "JustGrab. Pick-up Siam, drop-off Ari. Total THB 170")
        let vague = GrabReceipt(id: "3", date: day(2026, 11, 4), subject: "Your Grab E-Receipt", body: "Total THB 40")
        XCTAssertEqual([food.kind, ride.kind, vague.kind], [.food, .ride, .unknown])
        XCTAssertTrue(food.mentions(amount: -452))
        XCTAssertFalse(food.mentions(amount: 52))     // part of 452
        XCTAssertFalse(food.mentions(amount: 410.5))
        XCTAssertTrue(ride.mentions(amount: 170))
        XCTAssertFalse(ride.mentions(amount: 17))
        let big = GrabReceipt(id: "4", date: day(2026, 11, 4), subject: "", body: "GrabCar Total THB 1,250.50")
        XCTAssertTrue(big.mentions(amount: 1250.5))
    }

    func testReceiptMatching() {
        let receipts = [
            GrabReceipt(id: "r1", date: day(2026, 11, 4), subject: "", body: "GrabFood Total ฿452.00"),
            GrabReceipt(id: "r2", date: day(2026, 11, 5), subject: "", body: "GrabBike Total THB 40"),
            GrabReceipt(id: "r3", date: day(2026, 11, 5), subject: "", body: "GrabFood Total THB 40"),
            GrabReceipt(id: "r4", date: day(2026, 11, 20), subject: "", body: "GrabCar Total THB 620"),
            GrabReceipt(id: "r5", date: day(2026, 11, 6), subject: "", body: "Total THB 510"),
        ]
        let charges = [
            GrabMatcher.Charge(id: "a", date: day(2026, 11, 4), amount: -452),   // same day
            GrabMatcher.Charge(id: "b", date: day(2026, 11, 4), amount: -40),    // receipt arrives next day
            GrabMatcher.Charge(id: "c", date: day(2026, 11, 5), amount: -40),    // second 40 baht charge, second receipt
            GrabMatcher.Charge(id: "d", date: day(2026, 11, 6), amount: -620),   // receipt two weeks away: no match
            GrabMatcher.Charge(id: "e", date: day(2026, 11, 6), amount: -510),   // receipt of unknown kind: no match
        ]
        let got = GrabMatcher.match(charges: charges, receipts: receipts)
        XCTAssertEqual(got["a"], .eatingOut)
        XCTAssertEqual(Set([got["b"], got["c"]]), [.transport, .eatingOut]) // one receipt each, never reused
        XCTAssertNil(got["d"])
        XCTAssertNil(got["e"])
    }

    func testTravelReceiptPairsByEitherAmountAndWiderWindow() {
        let receipts = [
            GrabReceipt(id: "x", date: day(2026, 9, 22), subject: "Your receipt from Airbnb", body: "Bangkok · 30 nights. Amount paid (GBP) £1,100.50"),
            GrabReceipt(id: "y", date: day(2026, 12, 1), subject: "Booking confirmed: Example Saigon Hotel", body: "Total VND 9,000,000"),
        ]
        let charges = [
            GrabMatcher.Charge(id: "airbnb", date: day(2026, 9, 24), amount: -1100.50),
            GrabMatcher.Charge(id: "hotel", date: day(2026, 12, 3), amount: -270.10, alternatives: [-9_000_000]),
            GrabMatcher.Charge(id: "none", date: day(2026, 10, 2), amount: -150.25),
        ]
        let got = GrabMatcher.pairs(charges: charges, receipts: receipts, daysBefore: 3, daysAfter: 3)
        XCTAssertEqual(got["airbnb"]?.subject, "Your receipt from Airbnb")
        XCTAssertEqual(got["hotel"]?.id, "y")
        XCTAssertNil(got["none"])
        XCTAssertTrue(GrabMatcher.pairs(charges: charges, receipts: receipts, daysBefore: 1, daysAfter: 1).keys.allSatisfy { $0 != "airbnb" })
    }

    func testChargesPostDaysAfterTheReceiptAndDongUseDots() {
        // Rides on 4 Sep reach the statement on 6 Sep.
        let receipts = [
            GrabReceipt(id: "r125", date: day(2026, 9, 4), subject: "", body: "JustGrab Total ฿125 Fare ฿101 ฿20 ฿4"),
            GrabReceipt(id: "r165", date: day(2026, 9, 4), subject: "", body: "JustGrab Total ฿165 Fare ฿140 ฿20 ฿5"),
            GrabReceipt(id: "vn", date: day(2026, 11, 30), subject: "", body: "GrabCar Total 151.200 ₫"),
            GrabReceipt(id: "late", date: day(2026, 9, 20), subject: "", body: "GrabFood Total ฿ 300"),
        ]
        let charges = [
            GrabMatcher.Charge(id: "c125", date: day(2026, 9, 6), amount: -125),
            GrabMatcher.Charge(id: "c165", date: day(2026, 9, 6), amount: -165),
            GrabMatcher.Charge(id: "cvn", date: day(2026, 12, 2), amount: -151_200),
            GrabMatcher.Charge(id: "early", date: day(2026, 9, 17), amount: -300), // three days BEFORE the email: no
            GrabMatcher.Charge(id: "gbp", date: day(2026, 9, 21), amount: -6.82, alternatives: [300]),
        ]
        let got = GrabMatcher.match(charges: charges, receipts: receipts)
        XCTAssertEqual(got["c125"], .transport)
        XCTAssertEqual(got["c165"], .transport)
        XCTAssertEqual(got["cvn"], .transport)
        XCTAssertNil(got["early"])
        XCTAssertEqual(got["gbp"], .eatingOut) // paid from pounds, receipt in baht
        XCTAssertFalse(receipts[2].mentions(amount: 151)) // "151.200" is not 151
    }

    func testOneTripPaidInTwoCharges() {
        let receipts = [GrabReceipt(id: "r", date: day(2026, 11, 22), subject: "", body: "JustGrab Total ฿300 Fare ฿221 ฿20 ฿50 ฿9")]
        let charges = [
            GrabMatcher.Charge(id: "a", date: day(2026, 11, 23), amount: -249),
            GrabMatcher.Charge(id: "b", date: day(2026, 11, 23), amount: -51),
            GrabMatcher.Charge(id: "c", date: day(2026, 11, 23), amount: -133),
        ]
        let got = GrabMatcher.match(charges: charges, receipts: receipts)
        XCTAssertEqual(got, ["a": .transport, "b": .transport])
    }

    func testHTMLStrip() {
        XCTAssertEqual(HTMLText.strip("<html><head><style>p{}</style></head><body><p>Total&nbsp;<b>THB 452.00</b></p><script>x()</script></body></html>"),
                       "Total THB 452.00")
    }

    // MARK: Bank feed

    func testJWTIsSignedAndVerifiable() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        func openssl(_ args: [String]) throws {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/usr/bin/openssl")
            p.arguments = args
            p.standardOutput = FileHandle.nullDevice
            p.standardError = FileHandle.nullDevice
            try p.run()
            p.waitUntilExit()
            XCTAssertEqual(p.terminationStatus, 0)
        }
        let keyPath = dir.appendingPathComponent("key.pem").path
        try openssl(["genpkey", "-algorithm", "RSA", "-pkeyopt", "rsa_keygen_bits:2048", "-out", keyPath])
        let pem = try String(contentsOfFile: keyPath, encoding: .utf8)
        XCTAssertTrue(pem.contains("BEGIN PRIVATE KEY")) // PKCS#8, as the provider's control panel generates

        let token = try BankJWT.make(appID: "app-123", privateKeyPEM: pem, now: day(2026, 12, 14))
        let parts = token.split(separator: ".").map(String.init)
        XCTAssertEqual(parts.count, 3)
        func decode(_ s: String) -> Data {
            var b = s.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
            while b.count % 4 != 0 { b += "=" }
            return Data(base64Encoded: b)!
        }
        let header = try JSONSerialization.jsonObject(with: decode(parts[0])) as! [String: String]
        XCTAssertEqual(header, ["typ": "JWT", "alg": "RS256", "kid": "app-123"])
        let body = try JSONSerialization.jsonObject(with: decode(parts[1])) as! [String: Any]
        XCTAssertEqual(body["iss"] as? String, "enablebanking.com")
        XCTAssertEqual(body["aud"] as? String, "api.enablebanking.com")
        XCTAssertEqual((body["exp"] as! Int) - (body["iat"] as! Int), 3600)

        let publicKey = SecKeyCopyPublicKey(try BankJWT.privateKey(pem: pem))!
        XCTAssertTrue(SecKeyVerifySignature(publicKey, .rsaSignatureMessagePKCS1v15SHA256,
                                            Data((parts[0] + "." + parts[1]).utf8) as CFData, decode(parts[2]) as CFData, nil))
        XCTAssertThrowsError(try BankJWT.make(appID: "x", privateKeyPEM: "not a key"))
    }

    func testFeedMapping() throws {
        let json = """
        {"transactions":[
          {"entry_reference":"e1","transaction_amount":{"amount":"440.00","currency":"THB"},"credit_debit_indicator":"DBIT","status":"BOOK",
           "booking_date":"2026-12-10","creditor":{"name":"Grab"},"remittance_information":["Www.grab.com Bangkok"]},
          {"entry_reference":"e2","transaction_amount":{"amount":4500,"currency":"GBP"},"credit_debit_indicator":"CRDT","status":"BOOK",
           "booking_date":"2026-12-03","debtor":{"name":"Acme Limited"},"remittance_information":["Invoice 12"]},
          {"entry_reference":"e3","transaction_amount":{"amount":"500.00","currency":"GBP"},"credit_debit_indicator":"DBIT","status":"BOOK",
           "booking_date":"2026-12-04","creditor":{"name":"Jane Example"},"remittance_information":["to Revolut"]},
          {"entry_reference":"e4","transaction_amount":{"amount":"9.99","currency":"GBP"},"credit_debit_indicator":"DBIT","status":"PDNG",
           "booking_date":"2026-12-12","creditor":{"name":"Pending Shop"}},
          {"transaction_amount":{"amount":"32.00","currency":"GBP"},"credit_debit_indicator":"DBIT",
           "value_date":"2026-12-12T00:00:00Z","remittance_information":["VODAFONE LTD","DIRECT DEBIT"]}
        ],"continuation_key":null}
        """
        let page = try JSONDecoder().decode(FeedPage.self, from: Data(json.utf8))
        let rows = page.transactions.compactMap { FeedMapper.parsed($0, source: .barclays, account: "0001", ownerName: "Jane Example") }
        XCTAssertEqual(rows.count, 4) // the pending one is left out
        XCTAssertEqual(rows[0].amount, -440)
        XCTAssertEqual(rows[0].country, "TH")
        XCTAssertEqual(rows[0].description, "Grab")
        XCTAssertEqual(rows[1].amount, 4500)
        XCTAssertEqual(rows[2].kind, .internal) // paid to the account holder's own name
        XCTAssertEqual(rows[3].date, day(2026, 12, 12))
        XCTAssertEqual(rows[3].kind, .directDebit)
        XCTAssertEqual(rows[3].description, "VODAFONE LTD DIRECT DEBIT")
        XCTAssertTrue(rows.allSatisfy { $0.id.hasPrefix("feed-") })
        let again = page.transactions.compactMap { FeedMapper.parsed($0, source: .barclays, account: "0001", ownerName: "Jane Example") }
        XCTAssertEqual(rows.map(\.id), again.map(\.id))
        let c = Categoriser(moveDate: day(2026, 7, 1))
        XCTAssertEqual(c.classify(rows[1]).category, .income)
        XCTAssertEqual(c.classify(rows[3]), Classification(.bills, .uk))
    }

    func testLessTellingNames() {
        let c = Categoriser(moveDate: day(2026, 7, 1))
        func cls(_ text: String, _ country: String, _ source: Source = .revolut) -> Classification {
            c.classify(ParsedTransaction(date: day(2026, 5, 5), amount: -20, description: text, source: source, kind: .card, country: country))
        }
        XCTAssertEqual(cls("itsu", "GB"), Classification(.eatingOut, .uk))
        XCTAssertEqual(cls("Gelateria Roma", "IT"), Classification(.eatingOut, .abroad))
        XCTAssertEqual(cls("Shell", "GB"), Classification(.transport, .uk))
        XCTAssertEqual(cls("The Seashell Room", "GB").category, .other) // " SHELL " is a whole word
        XCTAssertEqual(cls("Cars On Booking, London", "", .barclaycard), Classification(.transport, .uk))
        XCTAssertEqual(cls("Tesco", "GB"), Classification(.groceries, .uk))
    }

    func testPersonalRules() throws {
        let json = """
        {"first":[{"category":"family","region":"uk","keywords":["JANE EXAMPLE"]},{"category":"renovation","region":"uk","keywords":["EXAMPLE HOTEL PAINTERS"]}],
         "last":[{"category":"eatingOut","keywords":["CORNER PLACE"]}],
         "payments":[{"date":"2026-01-15","amount":-500,"source":"barclays","category":"renovation","region":"uk"}]}
        """
        let personal = try JSONDecoder().decode(PersonalRules.self, from: Data(json.utf8))
        let mine = Categoriser(personal: personal), plain = Categoriser()
        func t(_ text: String, _ d: Int, _ amount: Decimal, _ kind: Kind = .other) -> ParsedTransaction {
            ParsedTransaction(date: day(2026, 1, d), amount: amount, description: text, source: .barclays, kind: kind, country: "GB")
        }
        XCTAssertEqual(mine.classify(t("Transfer to Jane Example", 2, -50)), Classification(.family, .uk))
        XCTAssertEqual(plain.classify(t("Transfer to Jane Example", 2, -50)).category, .other)
        XCTAssertEqual(mine.classify(t("Example Hotel Painters", 2, -50)).category, .renovation) // first beats the built-in "HOTEL"
        XCTAssertEqual(mine.classify(t("Corner Place", 2, -50)), Classification(.eatingOut, .uk))
        XCTAssertEqual(mine.classify(t("Corner Place Pharmacy", 2, -50)).category, .health)      // last does not
        XCTAssertEqual(mine.classify(t("Cash Withdrawal", 15, -500, .atm)).category, .renovation)
        XCTAssertEqual(mine.classify(t("Cash Withdrawal", 16, -500, .atm)).category, .cash)      // same amount, another day
    }

    /// The example people copy must stay valid.
    func testExamplePersonalRulesDecode() throws {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("../../../Docs/PersonalRules.example.json")
        XCTAssertEqual(try PersonalRules(contentsOf: url.standardized).first?.count, 2)
    }

    func testGoalProgress() {
        let plan = GoalPlan(year: 2027, target: 60_000, dayRate: 500, monthlyBudget: 3_000)
        // Nothing yet: the whole target is spread over twelve months.
        let start = Analytics.goal(plan, months: [], complete: [])
        XCTAssertEqual(start.months.count, 12)
        XCTAssertEqual(start.neededPerMonth, 60_000 / 12, accuracy: 0.01)
        XCTAssertEqual(start.neededDaysPerMonth, 16, accuracy: 0.01)
        XCTAssertNil(start.projected)
        XCTAssertTrue(start.onTrack) // nothing is expected before the first month ends

        // January and February complete, March in progress.
        let months = [
            MonthSummary(month: day(2027, 1, 1), income: 9_000, spending: 3_000),  // saved 6,000
            MonthSummary(month: day(2027, 2, 1), income: 6_000, spending: 4_000),  // saved 2,000
            MonthSummary(month: day(2027, 3, 1), income: 0, spending: 2_000),
        ]
        let s = Analytics.goal(plan, months: months, complete: [day(2027, 1, 1), day(2027, 2, 1)])
        XCTAssertEqual(s.completeMonths, 2)
        XCTAssertEqual(s.saved, 8_000)
        XCTAssertEqual(s.expected, 60_000 / 6, accuracy: 0.01)
        XCTAssertEqual(s.aheadBy, 8_000 - 60_000 / 6, accuracy: 0.01)
        XCTAssertFalse(s.onTrack)
        XCTAssertEqual(s.monthsLeft, 10)
        XCTAssertEqual(s.neededPerMonth, 5_200)
        XCTAssertEqual(s.neededDaysPerMonth, (5_200 + 3_000) / 500, accuracy: 0.001)
        XCTAssertEqual(s.projected, 8_000 + 4_000 * 10)
        XCTAssertEqual(s.months[0].days, 18)
        XCTAssertEqual(s.daysSoFar, 30)
        XCTAssertEqual(s.averageDays, 15)
        XCTAssertEqual(plan.plannedDaysPerMonth, 16, accuracy: 0.01)
        XCTAssertNil(start.averageDays)
        XCTAssertEqual(s.months[1].cumulative, 8_000)
        XCTAssertEqual(s.months[2].cumulative, 6_000) // the month in progress shows, but is not judged
        XCTAssertFalse(s.months[2].isComplete)
        XCTAssertEqual(s.months[11].pace, 60_000, accuracy: 0.01)
    }

    func testWorkingDays() {
        let h27 = WorkCalendar.bankHolidays(year: 2027)
        XCTAssertEqual(h27, [day(2027, 1, 1), day(2027, 3, 26), day(2027, 3, 29), day(2027, 5, 3), day(2027, 5, 31),
                             day(2027, 8, 30), day(2027, 12, 27), day(2027, 12, 28)])
        XCTAssertEqual(WorkCalendar.workingDays(year: 2027), 253)
        XCTAssertEqual(WorkCalendar.workingDays(from: day(2027, 5, 1), through: day(2027, 5, 31)), 19)
        // 2026: Good Friday 3 April, Boxing Day on a Saturday moves to Monday 28 December.
        let h26 = WorkCalendar.bankHolidays(year: 2026)
        XCTAssertTrue(h26.isSuperset(of: [day(2026, 4, 3), day(2026, 4, 6), day(2026, 12, 25), day(2026, 12, 28)]))
        XCTAssertEqual(h26.count, 8)
        // 2028: New Year's Day on a Saturday moves to Monday 3 January.
        XCTAssertTrue(WorkCalendar.bankHolidays(year: 2028).contains(day(2028, 1, 3)))
    }

    func testCompareSplitsAroundTheMoveMonth() {
        let months = (1...6).map { m in
            MonthSummary(month: day(2026, m, 1), income: m < 4 ? 4000 : 7000, spending: m < 4 ? 3000 : 2000)
        }
        let c = Analytics.compare(months, moveDate: day(2026, 4, 10))
        XCTAssertEqual(c.before.months, 3)
        XCTAssertEqual(c.after.months, 2)
        XCTAssertEqual(c.before.saved, 1000)
        XCTAssertEqual(c.after.saved, 5000)
    }

    func testCompleteMonthsDropsPartialEnds() {
        let months = (1...3).map { MonthSummary(month: day(2026, $0, 1)) }
        let full = Analytics.completeMonths(months, firstDate: day(2026, 1, 14), lastDate: day(2026, 3, 9))
        XCTAssertEqual(full.map(\.month), [day(2026, 2, 1)])
    }

    func testDemoDataBalancesAndIsLabelled() {
        let demo = DemoData.make(end: day(2026, 12, 14))
        XCTAssertTrue(demo.transactions.allSatisfy { $0.description.hasPrefix(DemoData.prefix) })
        XCTAssertEqual(Set(demo.transactions.map(\.id)).count, demo.transactions.count)
        let c = Categoriser(moveDate: demo.moveDate)
        let entries = demo.transactions.map { t -> Entry in
            let k = c.classify(t)
            return Entry(date: t.date, amount: FX.toGBP(t.amount, currency: t.currency)!, category: k.category, region: k.region)
        }
        let cmp = Analytics.compare(Analytics.monthly(entries), moveDate: demo.moveDate)
        XCTAssertGreaterThan(cmp.after.income, cmp.before.income)
        XCTAssertGreaterThan(cmp.after.byRegion[.abroad] ?? 0, 1000)
        XCTAssertNil(cmp.before.byCategory[.transfer])
    }
}
