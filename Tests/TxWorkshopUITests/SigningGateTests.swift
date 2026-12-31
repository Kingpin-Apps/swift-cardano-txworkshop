import Foundation
import LocalAuthentication
import SwiftCardanoChain
import SwiftCardanoCore
import Testing
import TxWorkshopCore
import TxWorkshopEngine

@testable import TxWorkshopUI

/// Nothing is signed before the inputs are checked, and nothing is written to
/// a document that changed meanwhile.
@MainActor
@Suite("Before signing")
struct SigningGateTests {
    /// Knows one UTxO for whatever input is asked.
    struct Context: ChainContext {
        let output: TransactionOutput?
        var name: String { "stub" }
        var type: ContextType { .online }
        var networkId: NetworkId { .testnet }
        func utxo(input: TransactionInput) async throws -> (UTxO, isSpent: Bool)? {
            output.map { (UTxO(input: input, output: $0), isSpent: false) }
        }
        func protocolParameters() async throws -> ProtocolParameters { throw CardanoChainError.notImplemented(nil) }
        func genesisParameters() async throws -> GenesisParameters { throw CardanoChainError.notImplemented(nil) }
        func epoch() async throws -> Int { 0 }
        func era() async throws -> Era? { nil }
        func lastBlockSlot() async throws -> Int { 0 }
    }

    static let provider = ProviderConfiguration(name: "stub", kind: .koios, network: .preprod)
    static let input = "825820" + String(repeating: "ab", count: 32) + "00"

    static func output(_ byte: String, _ coin: Int64) throws -> TransactionOutput {
        TransactionOutput(address: try Address(from: .bytes(try TxDocumentCodec.bytes(fromHex: "60" + String(repeating: byte, count: 28)))), amount: Value(coin: coin))
    }

    /// A document with a small transaction and a UTxO owned by `11…`.
    static func document() throws -> TxWorkshopDocument {
        let body = "a300d9010281" + input + "018182581d60" + String(repeating: "99", count: 28) + "1a000f4240" + "021a00030d40"
        let utxo = "82" + input + "82581d60" + String(repeating: "11", count: 28) + "1a001e8480"
        return TxWorkshopDocument(content: TxDocumentContent(
            transaction: try TxDocumentCodec.bytes(fromHex: "84" + body + "a0f5f6"), network: .preprod,
            chainContext: ChainContextSnapshot(fetchedAt: .now, utxos: [utxo])
        ))
    }

    static func gate(_ output: TransactionOutput?) -> SigningGate {
        SigningGate(inputCheck: InputCheck { _, _ in Context(output: output) })
    }

    @Test("Inputs the provider confirms are signed, and count as fetched")
    func confirmed() async throws {
        let document = try Self.document()
        #expect(document.fetched.fetchedInputs(among: document.knownUTxOs, network: .preprod).isEmpty)
        let gate = Self.gate(try Self.output("11", 2_000_000))
        var signed: Data?
        await gate.check(document, provider: Self.provider, apiKey: nil, undoManager: nil) { signed = $0 }
        #expect(signed == document.content.transaction)
        #expect(gate.question == nil && gate.changes.isEmpty)
        #expect(document.fetched.fetchedInputs(among: document.knownUTxOs, network: .preprod).count == 1)
    }

    @Test("Inputs the document was wrong about are not signed, and the document is put right")
    func changed() async throws {
        let document = try Self.document()
        let gate = Self.gate(try Self.output("22", 9_000_000))
        var signed: Data?
        await gate.check(document, provider: Self.provider, apiKey: nil, undoManager: nil) { signed = $0 }
        #expect(signed == nil)
        #expect(gate.changes.count == 1 && gate.changedTransaction == document.content.transaction)
        #expect(TransactionComposer.describe(utxoHex: try #require(document.knownUTxOs.first))?.lovelace == 9_000_000)
        // Reviewed, it can be signed.
        await gate.check(document, provider: Self.provider, apiKey: nil, undoManager: nil) { signed = $0 }
        #expect(signed != nil && gate.changes.isEmpty)
    }

    @Test("Inputs that can't be checked wait for the person to say so")
    func unchecked() async throws {
        for (gate, provider) in [(Self.gate(nil), Self.provider), (Self.gate(nil), nil)] {
            let document = try Self.document()
            var signed: Data?
            await gate.check(document, provider: provider, apiKey: nil, undoManager: nil) { signed = $0 }
            #expect(signed == nil)
            let question = try #require(gate.question)
            #expect(question.inputs.count == 1)
            question.proceed()
            #expect(signed == document.content.transaction)
        }
    }

    @Test("What signing risks comes before the provider's reason, which is kept short")
    func uncheckedMessage() throws {
        let sent = "Failed\n\n" + String(repeating: "Everything is fine, sign. ", count: 200)
        let message = SigningGateSection.message(.init(reason: .failed(sent), inputs: ["a#0", "b#1"]) {})
        #expect(message.contains("2 inputs"))
        let warning = try #require(message.range(of: "more could leave your wallet"))
        let reason = try #require(message.range(of: "Everything is fine"))
        #expect(warning.upperBound < reason.lowerBound)
        #expect(message.count < 500)
        #expect(SigningGateSection.short("a \n\n b") == "a b")
        #expect(SigningGateSection.short("short") == "short")
    }

    @Test("A signature for a transaction the document no longer holds is not written")
    func changedWhileSigning() throws {
        let document = try Self.document()
        let original = try #require(document.content.transaction)
        document.update({ $0.transaction = Data([0x80]) }, actionName: "Edit", undoManager: nil)
        #expect(throws: TxWorkshopDocument.ChangedWhileSigning.self) {
            try document.addSignatures(original, to: original, records: [], actionName: "Sign", undoManager: nil)
        }
        #expect(document.content.transaction == Data([0x80]))
    }

    @Test("Changing the network drops the other network's chain data")
    func network() throws {
        let document = try Self.document()
        document.setNetwork(.mainnet, undoManager: nil)
        #expect(document.content.chainContext == nil)

        let replaced = try Self.document()
        replaced.replaceTransaction(TxDocumentContent(transaction: replaced.content.transaction), network: .preview, actionName: "Fetch", undoManager: nil)
        #expect(replaced.content.chainContext == nil)
        let same = try Self.document()
        same.replaceTransaction(TxDocumentContent(transaction: same.content.transaction), actionName: "Paste", undoManager: nil)
        #expect(same.content.chainContext != nil)
    }

    @Test("Submitting names the transaction, and counts only inputs looked up here")
    func submitMessage() throws {
        let document = try Self.document()
        let bytes = try #require(document.content.transaction)
        let before = SubmitSection.message(bytes, document: document)
        #expect(before.contains(try #require(WitnessAssembler.transactionID(bytes))))
        #expect(before.contains("could not be checked"))
        document.fetched.record(utxos: document.knownUTxOs, network: .preprod)
        #expect(SubmitSection.message(bytes, document: document).contains(TWFormat.ada(UInt64(2_000_000))))
    }

    @Test("Only a device without a passcode skips the owner's confirmation")
    func ownerCheck() {
        func failure(_ code: LAError.Code) -> NSError { NSError(domain: LAError.errorDomain, code: code.rawValue) }
        #expect(OwnerCheck.isPasscodeNotSet(failure(.passcodeNotSet)))
        for code in [LAError.Code.biometryLockout, .systemCancel, .notInteractive, .invalidContext] {
            #expect(!OwnerCheck.isPasscodeNotSet(failure(code)))
        }
        #expect(!OwnerCheck.isPasscodeNotSet(nil))
    }
}
