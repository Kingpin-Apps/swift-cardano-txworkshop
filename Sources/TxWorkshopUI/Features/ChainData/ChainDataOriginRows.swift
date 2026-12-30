import SwiftUI
import TxWorkshopCore
import TxWorkshopEngine

/// When the document's chain data is from, and whether this app fetched it or
/// it came with the document.
struct ChainDataOriginRows: View {
    let document: TxWorkshopDocument
    let date: Date

    private var isFetched: Bool {
        document.content.chainContext.map { document.fetched.origin(of: $0, network: document.content.network) == .fetched } ?? false
    }

    var body: some View {
        TWFieldRow(isFetched ? LocalizedStringResource("Fetched", bundle: #bundle) : LocalizedStringResource("From the document, dated", bundle: #bundle)) {
            Text(date, format: .relative(presentation: .named))
        }
        if !isFetched {
            Label {
                Text("Some or all of it came with the document or was entered by hand. It is not checked until you fetch it here.", bundle: #bundle)
            } icon: {
                Image(systemName: "exclamationmark.triangle")
            }
            .labelStyle(.status(TWColor.warning))
            .font(.caption)
        }
    }
}
