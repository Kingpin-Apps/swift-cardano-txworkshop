import Foundation
import Testing

@testable import TxWorkshopCore

@Suite("Signing key store")
@MainActor
struct SigningKeyStoreTests {
    /// Refuses to change what it holds, as a locked Keychain does.
    final class RefusingStore: SecretStore, @unchecked Sendable {
        var held: [String: String] = [:]
        var refuses = false
        func secret(for account: String) throws -> String? { held[account] }
        func setSecret(_ secret: String, for account: String) throws {
            if refuses { throw SecretStoreError(status: -25308) }
            held[account] = secret
        }
        func removeSecret(for account: String) throws {
            if refuses { throw SecretStoreError(status: -25308) }
            held[account] = nil
        }
    }

    @Test("A key whose secret can't be deleted stays listed, and can be removed later")
    func refusedRemoval() throws {
        let secrets = RefusingStore()
        let store = SigningKeyStore(defaults: UserDefaults(suiteName: "signing-key-test-\(UUID().uuidString)")!, secrets: secrets)
        let key = StoredSigningKey(name: "Test", kind: .mnemonic, keyHashes: ["aa"])
        try store.add(key, secret: "words")
        secrets.refuses = true
        store.remove(key)
        #expect(store.keys == [key])
        #expect(store.lastError != nil)
        secrets.refuses = false
        store.remove(key)
        #expect(store.keys.isEmpty && secrets.held.isEmpty)
        #expect(store.lastError == nil)
    }

    @Test("Keys are listed without their secrets, and removed with them")
    func store() throws {
        let secrets = InMemorySecretStore()
        let defaults = UserDefaults(suiteName: "signing-key-test-\(UUID().uuidString)")!
        let store = SigningKeyStore(defaults: defaults, secrets: secrets)
        let key = StoredSigningKey(name: "Test", kind: .mnemonic, keyHashes: ["aa", "bb"])
        try store.add(key, secret: "words")

        let reloaded = SigningKeyStore(defaults: defaults, secrets: secrets)
        #expect(reloaded.keys == [key])
        #expect(try reloaded.secret(for: key) == "words")
        // The list in defaults never holds the secret.
        let listed = String(decoding: defaults.data(forKey: "signingKeys") ?? Data(), as: UTF8.self)
        #expect(!listed.contains("words"))
        #expect(reloaded.keys(signingFor: ["bb", "cc"]).map(\.id) == [key.id])
        #expect(reloaded.keys(signingFor: ["cc"]).isEmpty)

        reloaded.remove(key)
        #expect(reloaded.keys.isEmpty)
        #expect(try secrets.secret(for: key.secretAccount) == nil)
    }
}
