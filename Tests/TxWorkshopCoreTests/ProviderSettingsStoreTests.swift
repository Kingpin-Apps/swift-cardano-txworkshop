import Foundation
import Testing

@testable import TxWorkshopCore

@MainActor
@Suite("Provider settings")
struct ProviderSettingsStoreTests {
    func store(directDistribution: Bool = false) -> (ProviderSettingsStore, InMemoryProviderSettingsPersistence, InMemorySecretStore) {
        let persistence = InMemoryProviderSettingsPersistence()
        let secrets = InMemorySecretStore()
        return (ProviderSettingsStore(persistence: persistence, secrets: secrets, directDistribution: directDistribution), persistence, secrets)
    }

    @Test("The first provider for a network becomes its selection")
    func firstProviderIsSelected() {
        let (store, _, _) = store()
        let koios = ProviderConfiguration(name: "Koios", kind: .koios, network: .preprod)
        store.save(koios)
        store.save(ProviderConfiguration(name: "Other", kind: .koios, network: .preprod))
        #expect(store.selectedProvider(for: .preprod) == koios)
        #expect(store.selectedProvider(for: .mainnet) == nil)
    }

    @Test("An API key the Keychain refuses to save or delete is reported")
    func refusedAPIKey() throws {
        let secrets = SigningKeyStoreTests.RefusingStore()
        let store = ProviderSettingsStore(persistence: InMemoryProviderSettingsPersistence(), secrets: secrets)
        let provider = ProviderConfiguration(name: "Mine", kind: .blockfrost, network: .preprod)
        store.save(provider, apiKey: "one")
        #expect(store.lastError == nil)
        secrets.refuses = true
        store.save(provider, apiKey: "two")
        #expect(store.lastError?.contains("Mine") == true)
        store.remove(provider)
        #expect(store.providers == [provider], "It still has a key to delete.")
        #expect(store.lastError?.contains("Mine") == true)
        secrets.refuses = false
        store.remove(provider)
        #expect(store.providers.isEmpty && secrets.held.isEmpty && store.lastError == nil)
    }

    @Test("API keys go to the secret store, never to the settings")
    func apiKeysStaySecret() throws {
        let (store, persistence, secrets) = store()
        let provider = ProviderConfiguration(name: "Blockfrost", kind: .blockfrost, network: .mainnet)
        store.save(provider, apiKey: "mainnetSECRET")
        #expect(try secrets.secret(for: provider.secretAccount) == "mainnetSECRET")
        let saved = try JSONEncoder().encode(try #require(try persistence.load()))
        #expect(!String(decoding: saved, as: UTF8.self).contains("mainnetSECRET"))
        #expect(store.hasAPIKey(provider))

        store.save(provider, apiKey: "")
        #expect(!store.hasAPIKey(provider))
    }

    @Test("Settings survive a new store")
    func persistence() {
        let (store, persistence, secrets) = store()
        let provider = ProviderConfiguration(name: "Koios", kind: .koios, network: .preview)
        store.save(provider)
        let reopened = ProviderSettingsStore(persistence: persistence, secrets: secrets)
        #expect(reopened.providers == [provider])
        #expect(reopened.selectedProvider(for: .preview) == provider)
    }

    @Test("Removing the selected provider selects another and forgets its key")
    func removal() throws {
        let (store, _, secrets) = store()
        let first = ProviderConfiguration(name: "A", kind: .blockfrost, network: .mainnet)
        let second = ProviderConfiguration(name: "B", kind: .koios, network: .mainnet)
        store.save(first, apiKey: "key")
        store.save(second)
        store.remove(first)
        #expect(store.selectedProvider(for: .mainnet) == second)
        #expect(try secrets.secret(for: first.secretAccount) == nil)
    }

    @Test("The local node is offered only in the Developer ID build")
    func directOnlyKinds() {
        #expect(!store().0.availableKinds.contains(.localNode))
        #expect(store(directDistribution: true).0.availableKinds.contains(.localNode))
        #expect(!store().0.availableKinds.contains(.cardanoCLI))
        #expect(store(directDistribution: true).0.availableKinds.contains(.cardanoCLI))
    }

    @Test("A configuration says what it still needs")
    func problems() {
        #expect(ProviderConfiguration(name: "", kind: .koios, network: .mainnet).problem(hasAPIKey: false) != nil)
        #expect(ProviderConfiguration(name: "B", kind: .blockfrost, network: .mainnet).problem(hasAPIKey: false) != nil)
        #expect(ProviderConfiguration(name: "B", kind: .blockfrost, network: .mainnet).problem(hasAPIKey: true) == nil)
        #expect(ProviderConfiguration(name: "O", kind: .ogmios, network: .mainnet).problem(hasAPIKey: false) != nil)
        #expect(ProviderConfiguration(name: "O", kind: .ogmios, network: .mainnet, url: URL(string: "ws://localhost:1337")).problem(hasAPIKey: false) == nil)
    }
}

@Suite("Local node providers")
struct LocalNodeProviderTests {
    @Test("Node providers need a socket, and cardano-cli is found or given")
    func nodeProviders() {
        let cli = ProviderConfiguration(name: "CLI", kind: .cardanoCLI, network: .preview)
        #expect(cli.problem(hasAPIKey: false) != nil)
        var withSocket = cli
        withSocket.socketPath = "~/cardano/node.socket"
        #expect(withSocket.problem(hasAPIKey: false) == nil)
        withSocket.cliPath = "~/bin/cardano-cli"
        #expect(withSocket.resolvedCLIPath == NSHomeDirectory() + "/bin/cardano-cli")
        #expect(ProviderConfiguration.expandingTilde("/ipc/node.socket") == "/ipc/node.socket")
    }
}

@Suite("Blockfrost-compatible provider kinds")
struct BlockfrostCompatibleProviderKindTests {
    @Test func compatibleKindsNeedAKeyAndLookUpTransactions() {
        for kind in [ProviderKind.blockfrost, .demeter, .iagonInsight, .nexus] {
            #expect(kind.isBlockfrostCompatible)
            #expect(kind.requiresAPIKey)
            #expect(kind.looksUpTransactions)
        }
        #expect(ProviderKind.koios.looksUpTransactions)
        #expect(!ProviderKind.koios.requiresAPIKey)
        #expect(!ProviderKind.ogmios.looksUpTransactions)
    }

    @Test func iagonInsightHasNoPreview() {
        #expect(!ProviderKind.iagonInsight.serves(.preview))
        #expect(ProviderKind.iagonInsight.serves(.preprod))
        #expect(ProviderConfiguration(name: "I", kind: .iagonInsight, network: .preview).problem(hasAPIKey: true) != nil)
        #expect(ProviderConfiguration(name: "I", kind: .iagonInsight, network: .mainnet).problem(hasAPIKey: true) == nil)
        #expect(ProviderConfiguration(name: "D", kind: .demeter, network: .preview).problem(hasAPIKey: false) != nil)
    }

    @Test func savedKindsStillDecode() throws {
        let decoded = try JSONDecoder().decode([ProviderKind].self, from: Data(#"["blockfrost","koios","nexus","iagonInsight","demeter"]"#.utf8))
        #expect(decoded == [.blockfrost, .koios, .nexus, .iagonInsight, .demeter])
    }
}
