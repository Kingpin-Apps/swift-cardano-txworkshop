import SwiftUI
import TxWorkshopCore
import TxWorkshopEngine

/// The one line that says what the transaction does, set in the display
/// serif: the first thing read on the Overview. Its own view, so the line is
/// only built again when the inspection changes.
struct InShortSection: View {
    let inspection: TransactionInspection
    /// Whether this app looked up every input itself.
    let isLookedUp: Bool

    var body: some View {
        let story = inspection.story
        Section {
            VStack(alignment: .leading, spacing: TWSpacing.s) {
                Text(verbatim: TransactionDescription.headline(for: story))
                    .font(TWFont.displayTitle)
                    .textSelection(.enabled)
                    .accessibilityIdentifier("transactionHeadline")
                if let caveat = TransactionDescription.caveat(for: story, isLookedUp: isLookedUp) {
                    Label {
                        Text(verbatim: caveat)
                    } icon: {
                        Image(systemName: "info.circle")
                    }
                    .font(.caption)
                    .foregroundStyle(TWColor.secondaryText)
                }
            }
            .padding(.vertical, TWSpacing.xs)
        } header: {
            Text("In short", bundle: #bundle)
        }
    }
}
