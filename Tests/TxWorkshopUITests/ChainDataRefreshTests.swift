import Foundation
import Testing
import TxWorkshopCore
import TxWorkshopEngine

@testable import TxWorkshopUI

@MainActor
@Suite("Fetching chain data on opening and from the toolbar")
struct ChainDataRefreshTests {
    struct Settings: ProviderSettingsPersistence {
        let settings: ProviderSettings
        func load() throws -> ProviderSettings? { settings }
        func save(_ settings: ProviderSettings) throws {}
    }

    static func providers(for network: CardanoNetwork = .preprod) -> ProviderSettingsStore {
        let provider = ProviderConfiguration(name: "Test", kind: .koios, network: network, url: URL(string: "http://127.0.0.1:9/")!)
        return ProviderSettingsStore(persistence: Settings(settings: .init(providers: [provider], selection: [network.id: provider.id])), secrets: InMemorySecretStore())
    }

    static func document(chainContext: ChainContextSnapshot? = nil) -> TxWorkshopDocument {
        var content = TxDocumentContent(transaction: Data([0x84]))
        content.network = .preprod
        content.chainContext = chainContext
        return TxWorkshopDocument(content: content)
    }

    nonisolated static let came = ChainContextSnapshot(fetchedAt: Date(timeIntervalSince1970: 5), utxos: ["00"])
    nonisolated static let kept = ChainContextSnapshot(fetchedAt: Date(timeIntervalSince1970: 1), utxos: ["01"])
    nonisolated struct Offline: Error, CustomStringConvertible { let description = "offline" }

    @Test("A document without chain data gets it, and is known to have been fetched here")
    func fetches() async {
        let document = Self.document(), refresh = ChainDataRefresh()
        await refresh.fetchIfNone(document, providers: Self.providers()) { _, _, _, _ in Self.came }
        #expect(document.content.chainContext == Self.came)
        #expect(document.fetched.origin(of: Self.came, network: .preprod) == .fetched)
        #expect(refresh.problem == nil && !refresh.isFetching)
    }

    @Test("Chain data a document has is kept, also when it came while fetching")
    func keeps() async {
        let document = Self.document(chainContext: Self.kept)
        await ChainDataRefresh().fetchIfNone(document, providers: Self.providers()) { _, _, _, _ in Issue.record("It asked"); return Self.came }
        #expect(document.content.chainContext == Self.kept)

        let racing = Self.document()
        await ChainDataRefresh().fetchIfNone(racing, providers: Self.providers()) { _, _, _, _ in
            await MainActor.run { racing.update({ $0.chainContext = Self.kept }, actionName: "Enter", undoManager: nil) }
            return Self.came
        }
        #expect(racing.content.chainContext == Self.kept)
    }

    @Test("Nobody is asked without a provider for the network")
    func noProvider() async {
        let document = Self.document(), refresh = ChainDataRefresh()
        await refresh.fetchIfNone(document, providers: Self.providers(for: .mainnet)) { _, _, _, _ in Issue.record("It asked"); return Self.came }
        #expect(document.content.chainContext == nil)
        #expect(refresh.problem == nil)
    }

    @Test("Refreshing replaces it and can be undone; a failure keeps it and is told")
    func refreshes() async {
        let document = Self.document(chainContext: Self.kept), refresh = ChainDataRefresh(), undo = UndoManager()
        await refresh.refresh(document, providers: Self.providers(), undoManager: undo) { _, _, _, _ in throw Offline() }
        #expect(document.content.chainContext == Self.kept)
        #expect(refresh.problem == "offline")
        await refresh.refresh(document, providers: Self.providers(), undoManager: undo) { _, _, _, _ in Self.came }
        #expect(document.content.chainContext == Self.came)
        #expect(refresh.problem == nil)
        undo.undo()
        #expect(document.content.chainContext == Self.kept)
    }
}
