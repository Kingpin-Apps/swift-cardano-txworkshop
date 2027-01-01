import SwiftCardanoExplorers
import SwiftUI
import TxWorkshopCore
import TxWorkshopEngine

/// A field of the transaction that holds several things: its name with a
/// small count, then the things themselves. Long lists start folded.
///
/// One form row, so equal items in two fields can't be taken for one another.
struct SummaryField<Item, Line: View>: View {
    let title: LocalizedStringResource
    let items: [Item]
    /// Draws a line between the items, for those that take several lines.
    var isSeparated = false
    @ViewBuilder let line: (Item) -> Line
    @State private var showsAll = false

    private static var limit: Int { 5 }

    var body: some View {
        if !items.isEmpty {
            VStack(alignment: .leading, spacing: TWSpacing.s) {
                HStack(alignment: .firstTextBaseline, spacing: TWSpacing.xs) {
                    Text(title).foregroundStyle(TWColor.secondaryText)
                    Text(verbatim: "(\(items.count.formatted(.number)))")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(TWColor.secondaryText)
                }
                .accessibilityElement(children: .combine)
                .accessibilityAddTraits(.isHeader)
                // By position: two outputs can be alike in everything.
                ForEach(items.prefix(showsAll ? items.count : Self.limit).enumerated(), id: \.offset) { position, item in
                    if isSeparated, position > 0 { Divider().padding(.vertical, TWSpacing.xs) }
                    line(item)
                }
                if items.count > Self.limit {
                    Button {
                        showsAll.toggle()
                    } label: {
                        (showsAll ? Text("Show Fewer", bundle: #bundle) : Text("Show All \(items.count)", bundle: #bundle))
                            .twHitTarget()
                    }
                    .buttonStyle(.borderless)
                }
            }
            .padding(.vertical, TWSpacing.xxs)
        }
    }
}

/// One thing in a field, always in the same shape: what it is and its amount
/// on the first line, its id, hash or address with its buttons on the next,
/// and what it holds below.
struct SummaryLine<Details: View>: View {
    let text: String
    let item: ExplorerItem?
    let amount: String?
    let title: String?
    let note: String?
    let details: Details

    init(_ text: String, item: ExplorerItem? = nil, amount: String? = nil, title: String? = nil, note: String? = nil, @ViewBuilder details: () -> Details = { EmptyView() }) {
        self.text = text
        self.item = item
        self.amount = amount
        self.title = title
        self.note = note
        self.details = details()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: TWSpacing.xs) {
            if title != nil || amount != nil {
                SummaryHeading(title: title ?? "", amount: amount)
            }
            CopyableBytes(text, item: item)
            if let note {
                Text(verbatim: note).font(.caption).foregroundStyle(TWColor.secondaryText)
            }
            details
        }
        .accessibilityElement(children: .contain)
    }
}

/// A name with its amount at the far side, or below it where both don't fit.
struct SummaryHeading: View {
    let title: String
    let amount: String?

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .firstTextBaseline, spacing: TWSpacing.m) {
                Text(verbatim: title).lineLimit(1)
                Spacer(minLength: 0)
                amountText
            }
            VStack(alignment: .leading, spacing: TWSpacing.xxs) {
                Text(verbatim: title)
                amountText.frame(maxWidth: .infinity, alignment: .trailing)
            }
        }
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder private var amountText: some View {
        if let amount {
            Text(verbatim: amount).font(TWFont.figure)
        }
    }
}

/// A token in the summary: its name and quantity, and its fingerprint to copy
/// and open.
struct SummaryAssetLine: View {
    let asset: AssetDetail
    @Environment(\.fetchedTokens) private var fetchedTokens

    var body: some View {
        SummaryLine(
            asset.fingerprint ?? asset.id, item: ExplorerItem.asset(policy: asset.policyID, name: asset.assetNameHex),
            amount: asset.quantityText, title: title, note: note
        )
    }

    private var title: String {
        asset.displayName == nil && asset.assetNameHex.isEmpty ? String(localized: "Token without a name", bundle: #bundle) : asset.title
    }

    /// Who says it is called that, when this app did not look it up.
    private var note: String? {
        guard asset.nameSource == .registry, !fetchedTokens.contains(asset.registrySubject) else { return nil }
        return String(localized: "Named by the document, not looked up here", bundle: #bundle)
    }
}
