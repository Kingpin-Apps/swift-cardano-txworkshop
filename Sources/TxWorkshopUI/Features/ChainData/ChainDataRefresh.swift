import SwiftUI
import TxWorkshopCore
import TxWorkshopEngine

/// One document window's fetching of chain data: on its own when the document
/// has none, and from the toolbar or Chain Data. Shared, so each shows what
/// another is doing, and no two fetch at once.
@MainActor
@Observable
final class ChainDataRefresh {
    /// Whether a document without chain data gets it when it opens.
    static let onOpenKey = "fetchesChainDataOnOpen"

    private(set) var isFetching = false
    /// Why the last fetch failed; `nil` once one works.
    private(set) var problem: String?

    /// What fetching on its own depends on; a change to any of it tries
    /// again, once.
    struct Trigger: Equatable {
        let isOn: Bool
        let transaction: Data?
        let network: CardanoNetwork?
        let provider: ProviderConfiguration?
    }

    /// Fetches when the person asks. The change can be undone, and is saved.
    func refresh(
        _ document: TxWorkshopDocument, providers: ProviderSettingsStore, undoManager: UndoManager?,
        using fetch: ChainDataFetch.Fetch = ChainDataFetch.live
    ) async {
        guard !isFetching else { return }
        await run { try await ChainDataFetch.run(document: document, providers: providers, undoManager: undoManager, using: fetch) }
    }

    /// Fetches for a document that has a transaction and no chain data. What
    /// a document has is left alone: it may have been entered by hand, or
    /// kept to work with the chain as it was.
    ///
    /// Opening a file must not change it, so this registers no undo: what
    /// came is saved with the person's next change.
    func fetchIfNone(
        _ document: TxWorkshopDocument, providers: ProviderSettingsStore, using fetch: ChainDataFetch.Fetch = ChainDataFetch.live
    ) async {
        guard !isFetching, document.content.transaction != nil, document.content.chainContext == nil,
            ChainDataFetch.provider(for: document, in: providers) != nil
        else { return }
        await run {
            try await ChainDataFetch.run(document: document, providers: providers, undoManager: nil, onlyIfNone: true, using: fetch)
        }
    }

    private func run(_ fetch: () async throws -> Void) async {
        isFetching = true
        problem = nil
        defer { isFetching = false }
        do {
            try await fetch()
        } catch is CancellationError {
        } catch {
            if !Task.isCancelled { problem = String(describing: error) }
        }
    }
}

/// Fetches or refreshes the chain data from any section. Shows that it is
/// fetching, and a warning when the last fetch failed.
struct RefreshChainDataButton: View {
    let document: TxWorkshopDocument
    @Environment(WorkshopSession.self) private var session
    @Environment(ProviderSettingsStore.self) private var providers
    @Environment(\.undoManager) private var undoManager
    @State private var showsProblem = false

    private var refresh: ChainDataRefresh { session.chainData }

    var body: some View {
        Button {
            Task {
                await refresh.refresh(document, providers: providers, undoManager: undoManager)
                showsProblem = refresh.problem != nil
            }
        } label: {
            Label {
                if document.content.chainContext == nil {
                    Text("Fetch Chain Data", bundle: #bundle)
                } else {
                    Text("Refresh Chain Data", bundle: #bundle)
                }
            } icon: {
                Image(systemName: refresh.problem == nil ? "arrow.clockwise" : "exclamationmark.arrow.circlepath")
                    .opacity(refresh.isFetching ? 0 : 1)
                    .overlay { if refresh.isFetching { ProgressView().controlSize(.small) } }
            }
        }
        .disabled(refresh.isFetching || ChainDataFetch.provider(for: document, in: providers) == nil)
        .help(help)
        .accessibilityValue(refresh.isFetching ? Text("Fetching", bundle: #bundle) : refresh.problem.map { Text(verbatim: $0) } ?? Text(verbatim: ""))
        .accessibilityIdentifier("refreshChainData")
        .alert(String(localized: "Chain data was not fetched", bundle: #bundle), isPresented: $showsProblem) {
            Button(role: .cancel) {} label: { Text("OK", bundle: #bundle) }
        } message: {
            Text(verbatim: refresh.problem ?? "")
        }
    }

    private var help: Text {
        if let problem = refresh.problem { return Text("Chain data was not fetched: \(problem)", bundle: #bundle) }
        guard let provider = ChainDataFetch.provider(for: document, in: providers) else {
            return Text("Add a provider for this network in Settings to fetch chain data", bundle: #bundle)
        }
        return Text("Fetch the inputs, protocol parameters and ledger state from \(provider.name)", bundle: #bundle)
    }
}
