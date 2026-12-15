import MoneyCore
import SwiftUI
import UIKit

enum Palette {
    static func dyn(_ light: UInt32, _ dark: UInt32) -> Color {
        Color(UIColor { traits in
            let hex = traits.userInterfaceStyle == .dark ? dark : light
            return UIColor(red: CGFloat((hex >> 16) & 0xff) / 255, green: CGFloat((hex >> 8) & 0xff) / 255,
                           blue: CGFloat(hex & 0xff) / 255, alpha: 1)
        })
    }

    // Categorical slots, in the order that keeps neighbours distinguishable
    // for colour-blind readers. Stacks and legends follow this order.
    static let blue = dyn(0x257de0, 0x338ced)
    static let orange = dyn(0xf47230, 0xe76624)
    static let aqua = dyn(0x00b894, 0x00a888)
    static let yellow = dyn(0xf2a600, 0xd28e05)
    static let magenta = dyn(0xee7fac, 0xe24d8b)
    static let green = dyn(0x008a17, 0x0aac23)
    static let violet = dyn(0x6a4ce2, 0x9887ef)
    static let red = dyn(0xec4647, 0xeb6263)
    static let neutral = dyn(0x9c9c9c, 0x6f6f6f)

    static let grid = dyn(0xe7e7e7, 0x303030)
    static let good = dyn(0x006c10, 0x53c556)
    static let bad = dyn(0xdc3c3d, 0xeb6263)

    static func color(_ group: ChartGroup) -> Color {
        switch group {
        case .home: return blue
        case .accommodation: return orange
        case .food: return aqua
        case .transport: return yellow
        case .flights: return magenta
        case .subscriptions: return green
        case .cash: return violet
        case .family: return red
        case .other: return neutral
        }
    }

    static func color(_ bucket: Bucket) -> Color {
        switch bucket {
        case .londonHome: return blue
        case .abroad: return orange
        case .family: return aqua
        case .rest: return neutral
        }
    }

    static func color(_ region: Region) -> Color {
        switch region {
        case .uk: return blue
        case .abroad: return orange
        case .online: return aqua
        }
    }
}

extension Double {
    /// "£1,234" for totals.
    var pounds: String { formatted(.currency(code: "GBP").precision(.fractionLength(0))) }
    /// "£12.34" for single transactions.
    var pence: String { formatted(.currency(code: "GBP")) }
    var signedPounds: String { (self >= 0 ? "+" : "−") + abs(self).pounds }
}

extension Date {
    var monthTitle: String { formatted(.dateTime.month(.wide).year().timeZone(utc: true)) }
    var shortMonth: String { formatted(.dateTime.month(.abbreviated).year(.twoDigits).timeZone(utc: true)) }
    var dayTitle: String { formatted(.dateTime.day().month(.abbreviated).year().timeZone(utc: true)) }
}

extension Date.FormatStyle {
    func timeZone(utc: Bool) -> Date.FormatStyle {
        var style = self
        style.timeZone = Analytics.calendar.timeZone
        return style
    }
}

/// One headline number with its label.
struct StatTile: View {
    var title: String
    var value: String
    var detail: String?
    var tint: Color?
    /// Shows a chevron, for tiles that open a list when tapped.
    var opens = false

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(title).font(.caption).foregroundStyle(.secondary)
                Spacer()
                if opens { Image(systemName: "chevron.right").font(.caption2).foregroundStyle(.tertiary) }
            }
            Text(value).font(.title2.weight(.semibold)).minimumScaleFactor(0.6).lineLimit(1)
            if let detail {
                Text(detail).font(.caption).foregroundStyle(tint ?? .secondary).lineLimit(2)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .padding(12)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 12))
    }
}

struct Card<Content: View>: View {
    var title: String
    var subtitle: String?
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.headline)
                if let subtitle { Text(subtitle).font(.caption).foregroundStyle(.secondary) }
            }
            content
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 14))
    }
}

struct EmptyState: View {
    @AppStorage("tab") private var tab = 0

    var body: some View {
        ContentUnavailableView {
            Label("No transactions yet", systemImage: "tray")
        } description: {
            Text("Import CSV statements from Barclays, Barclaycard and Revolut to see where your money goes.")
        } actions: {
            Button("Go to Import") { tab = 4 }.buttonStyle(.borderedProminent)
        }
    }
}

/// The everyday questions, each a fixed set of categories.
enum Slice: String, CaseIterable, Identifiable {
    case accommodation = "Accommodation"
    case food = "Food"
    case transport = "Transport, excluding flights"
    case flights = "Flights"
    case travel = "Transport, including flights"
    case entertainment = "Entertainment"

    var id: String { rawValue }

    var categories: Set<SpendCategory> {
        switch self {
        case .accommodation: return [.accommodation]
        case .food: return [.groceries, .eatingOut, .grab]
        case .transport: return [.transport]
        case .flights: return [.flights]
        case .travel: return [.transport, .flights]
        case .entertainment: return [.entertainment]
        }
    }

    var note: String? {
        switch self {
        case .accommodation: return "Airbnb, Booking.com, hotels"
        case .food: return "Groceries, restaurants, delivery; Grab charges guessed as food"
        case .transport: return "Taxis, trains, buses; Grab charges guessed as rides"
        default: return nil
        }
    }

    var symbol: String {
        switch self {
        case .accommodation: return "bed.double"
        case .food: return "fork.knife"
        case .transport: return "car"
        case .flights: return "airplane"
        case .travel: return "arrow.triangle.swap"
        case .entertainment: return "ticket"
        }
    }

    func amount(_ byCategory: [SpendCategory: Double]) -> Double {
        byCategory.filter { categories.contains($0.key) }.values.reduce(0, +)
    }
}

struct SlicesCard: View {
    var title: String
    var subtitle: String
    var byCategory: [SpendCategory: Double]
    /// When set, a second figure shows the total over this many months.
    var months: Int?
    /// When set, each row opens the transactions behind it for this period.
    var range: Range<Date>?
    /// Categories the screen is not counting; a slice made only of these is hidden.
    var excluded: Set<SpendCategory> = []

    var body: some View {
        Card(title: title, subtitle: subtitle) {
            ForEach(Slice.allCases.filter { !$0.categories.isSubset(of: excluded) }) { slice in
                if let range {
                    NavigationLink {
                        TransactionsView(title: slice.rawValue,
                                         filter: TxnFilter(flow: .spending, categories: slice.categories, excluded: excluded, range: range))
                    } label: {
                        row(slice, chevron: true)
                    }
                    .buttonStyle(.plain)
                } else {
                    row(slice, chevron: false)
                }
            }
        }
    }

    private func row(_ slice: Slice, chevron: Bool) -> some View {
        Group {
            Group {
                HStack(alignment: .firstTextBaseline) {
                    Image(systemName: slice.symbol).frame(width: 24).foregroundStyle(.secondary)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(slice.rawValue)
                        if let note = slice.note { Text(note).font(.caption).foregroundStyle(.secondary) }
                    }
                    Spacer()
                    VStack(alignment: .trailing, spacing: 1) {
                        Text(slice.amount(byCategory).pounds).monospacedDigit()
                        if let months, months > 1 {
                            Text("\((slice.amount(byCategory) * Double(months)).pounds) in total")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    if chevron { Image(systemName: "chevron.right").font(.caption2).foregroundStyle(.tertiary) }
                }
                .padding(.vertical, 2)
                .contentShape(Rectangle())
            }
        }
    }
}
