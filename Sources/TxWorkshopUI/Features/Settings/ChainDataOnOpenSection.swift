import SwiftUI
import TxWorkshopCore

/// Whether opening a document asks the provider for its chain data.
struct ChainDataOnOpenSection: View {
    @AppStorage(ChainDataRefresh.onOpenKey) private var fetchesOnOpen = true

    var body: some View {
        Section {
            Toggle(isOn: $fetchesOnOpen) {
                Text("Fetch chain data when a document opens", bundle: #bundle)
            }
            .accessibilityIdentifier("fetchChainDataOnOpen")
        } footer: {
            Text("When a transaction has no chain data yet, your provider is asked for its inputs and the ledger state. Your provider sees which transaction you opened. Chain data a document already has is kept until you refresh it.", bundle: #bundle)
        }
    }
}
