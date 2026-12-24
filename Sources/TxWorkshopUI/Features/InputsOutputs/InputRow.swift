import SwiftCardanoExplorers
import SwiftUI
import TxWorkshopCore
import TxWorkshopEngine

/// One input, and what it spends once it has been looked up.
struct InputRow: View {
    let input: InputDetail
    @Environment(\.horizontalSizeClass) private var sizeClass

    var body: some View {
        if let output = input.output {
            DisclosureGroup {
                TWFieldRow(LocalizedStringResource("Address", bundle: #bundle)) {
                    HStack(alignment: .firstTextBaseline) {
                        TWBytesText(output.address.text, font: TWFont.bytesSmall)
                        CopyButton(text: output.address.text)
                        ExplorerLinkButton(item: ExplorerItem.address(output.address.text))
                    }
                }
                ForEach(output.assets) { asset in
                    AssetRow(asset: asset)
                }
                if output.datum != nil {
                    TWFieldRow(LocalizedStringResource("Datum", bundle: #bundle)) {
                        Text(output.datum.isInline ? "Inline" : "By hash", bundle: #bundle)
                    }
                }
            } label: {
                summary(output)
            }
        } else {
            summary(nil)
        }
    }

    @ViewBuilder
    private func summary(_ output: OutputDetail?) -> some View {
        if sizeClass == .compact {
            // One line has no room for the status beside the id, its buttons
            // and the amount: it gets a line of its own with the amount.
            VStack(alignment: .leading, spacing: TWSpacing.xxs) {
                HStack(alignment: .firstTextBaseline) {
                    TWBytesText(input.id, font: TWFont.bytesSmall)
                    Spacer()
                    buttons
                }
                if output != nil || input.status != .unresolved {
                    HStack(alignment: .firstTextBaseline) {
                        InputStatusLabel(status: input.status)
                        Spacer()
                        if let output { amount(output) }
                    }
                }
            }
        } else {
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: TWSpacing.xxs) {
                    TWBytesText(input.id, font: TWFont.bytesSmall)
                    InputStatusLabel(status: input.status)
                }
                Spacer()
                buttons
                if let output { amount(output) }
            }
        }
    }

    @ViewBuilder
    private var buttons: some View {
        CopyButton(text: input.id)
        ExplorerLinkButton(item: ExplorerItem.transaction(input.transactionID))
    }

    /// The amount stays on one line; the id gives way first.
    private func amount(_ output: OutputDetail) -> some View {
        Text(verbatim: TWFormat.ada(output.lovelace))
            .font(TWFont.figure)
            .lineLimit(1)
            .minimumScaleFactor(0.75)
            .layoutPriority(1)
    }
}

private struct InputStatusLabel: View {
    let status: InputDetail.Status

    var body: some View {
        switch status {
        case .unresolved:
            EmptyView()
        case .unspent:
            Label {
                Text("Unspent", bundle: #bundle)
            } icon: {
                Image(systemName: "checkmark.circle")
            }
            .font(.caption)
            .labelStyle(.status(TWColor.success))
        case .spent:
            Label {
                Text("Already spent", bundle: #bundle)
            } icon: {
                Image(systemName: "xmark.circle")
            }
            .font(.caption)
            .labelStyle(.status(TWColor.failure))
        case .notFound:
            Label {
                Text("Not found, or already spent", bundle: #bundle)
            } icon: {
                Image(systemName: "questionmark.circle")
            }
            .font(.caption)
            .labelStyle(.status(TWColor.warning))
        }
    }
}

extension Optional where Wrapped == DatumReference {
    fileprivate var isInline: Bool {
        if case .inline? = self { return true }
        return false
    }
}
