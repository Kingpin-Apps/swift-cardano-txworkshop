import SwiftUI
import TxWorkshopCore
import TxWorkshopEngine

/// The summary of a decoded transaction, with its notes.
struct TransactionOverview: View {
    let document: TxWorkshopDocument
    let inspection: LoadState<TransactionInspection>

    private func isLookedUp(_ inspection: TransactionInspection) -> Bool {
        document.fetched.fetchedInputs(among: document.knownUTxOs, network: document.content.network)
            .isSuperset(of: inspection.inputs.map(\.id))
    }

    var body: some View {
        Form {
            switch inspection {
            case .idle, .loading:
                Section { ProgressView() }
            case .failed(let message):
                Section {
                    Label {
                        Text("This transaction did not decode: \(message)", bundle: #bundle)
                    } icon: {
                        Image(systemName: "xmark.octagon")
                    }
                    .labelStyle(.status(TWColor.failure))
                }
            case .loaded(let inspection):
                InShortSection(inspection: inspection, isLookedUp: isLookedUp(inspection))
                Section {
                    SummaryRows(inspection: inspection)
                } header: {
                    Text("Transaction", bundle: #bundle)
                }
                TermsSection(inspection: inspection)
                ValiditySection(validity: inspection.validity)
            }
            NetworkSection(document: document)
            NotesSection(document: document)
        }
        .formStyle(.grouped)
        .navigationTitle(Text("Overview", bundle: #bundle))
    }
}
