import SwiftUI
import TxWorkshopCore
import TxWorkshopEngine

/// Fetches a document's chain data from its network's provider: everything
/// its transaction needs, or, without a transaction, the chain alone.
@MainActor
enum ChainDataFetch {
    enum FetchError: Error, CustomStringConvertible {
        case noNetwork
        case noProvider(CardanoNetwork)
        /// The transaction or network changed while it was fetched.
        case documentChanged

        var description: String {
            switch self {
            case .noNetwork: String(localized: "Set the document's network first.", bundle: #bundle)
            case .noProvider(let network):
                String(localized: "Add a provider for \(String(localized: network.name)) in Settings first.", bundle: #bundle)
            case .documentChanged:
                String(localized: "The document changed while its chain data was fetched, so what came is not used. Fetch it again.", bundle: #bundle)
            }
        }
    }

    /// The provider a fetch would use, if there is one.
    static func provider(for document: TxWorkshopDocument, in providers: ProviderSettingsStore) -> ProviderConfiguration? {
        document.content.network.flatMap { providers.selectedProvider(for: $0) }
    }

    /// Asks a provider for what a transaction needs, or without one for the
    /// chain alone, keeping what only the last snapshot has.
    typealias Fetch = @Sendable (Data?, ProviderConfiguration, String?, ChainContextSnapshot?) async throws -> ChainContextSnapshot

    static let live: Fetch = { transaction, provider, apiKey, previous in
        if let transaction {
            try await ChainDataFetcher().fetch(transaction: transaction, provider: provider, apiKey: apiKey, keeping: previous)
        } else {
            try await ChainDataFetcher().fetchChain(provider: provider, apiKey: apiKey, keeping: previous)
        }
    }

    /// With `onlyIfNone`, chain data the document was given meanwhile is kept
    /// and what came is not used.
    static func run(
        document: TxWorkshopDocument, providers: ProviderSettingsStore, undoManager: UndoManager?, onlyIfNone: Bool = false,
        using fetch: Fetch = live
    ) async throws {
        guard let network = document.content.network else { throw FetchError.noNetwork }
        guard let provider = providers.selectedProvider(for: network) else { throw FetchError.noProvider(network) }
        let apiKey = providers.apiKey(for: provider)
        let previous = document.content.chainContext
        let transaction = document.content.transaction
        let snapshot = try await fetch(transaction, provider, apiKey, previous)
        if onlyIfNone, document.content.chainContext != nil { return }
        guard document.content.transaction == transaction, document.content.network == network else { throw FetchError.documentChanged }
        if transaction != nil {
            document.fetched.record(fetched: snapshot, network: network)
        } else {
            document.fetched.record(chain: snapshot, keeping: previous, network: network)
        }
        document.update(
            { $0.chainContext = snapshot },
            actionName: LocalizedStringResource("Fetch Chain Data", bundle: #bundle),
            undoManager: undoManager
        )
    }
}
