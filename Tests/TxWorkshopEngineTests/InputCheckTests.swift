import BigInt
import Foundation
import SwiftCardanoChain
import SwiftCardanoCore
import Testing
import TxWorkshopCore

@testable import TxWorkshopEngine

/// A provider in memory: some UTxOs, and protocol parameters.
struct StubProviderContext: ChainContext {
    var utxos: [String: (UTxO, Bool)] = [:]
    var parameters: ProtocolParameters?
    var fails = false
    /// The epoch and the tip's slot.
    var number = 0

    var name: String { "stub" }
    var type: ContextType { .online }
    var networkId: NetworkId { .testnet }

    func utxo(input: TransactionInput) async throws -> (UTxO, isSpent: Bool)? {
        if fails { throw CardanoChainError.valueError("offline") }
        return utxos[InputResolver.id(input)].map { ($0.0, isSpent: $0.1) }
    }
    func utxos(address: Address) async throws -> [UTxO] { [] }
    func protocolParameters() async throws -> ProtocolParameters {
        guard let parameters else { throw CardanoChainError.valueError("offline") }
        return parameters
    }
    func genesisParameters() async throws -> GenesisParameters { throw CardanoChainError.notImplemented(nil) }
    func epoch() async throws -> Int { number }
    func era() async throws -> Era? { nil }
    func lastBlockSlot() async throws -> Int { number }

    static let provider = ProviderConfiguration(name: "stub", kind: .koios, network: .preprod)
}

@Suite("Inputs checked before signing")
struct InputCheckTests {
    /// A transaction spending a UTxO of `owner`, and that UTxO.
    static func transaction(owner: String) async throws -> (bytes: Data, real: UTxO) {
        let (snapshot, hex) = try SigningTests.funded(owner)
        let recipe = BuildRecipe(utxos: [hex], outputs: [OutputDraft(address: owner, lovelace: 5_000_000)], changeAddress: owner)
        let built = try await TransactionComposer().compose(recipe, snapshot: snapshot, network: .preprod)
        return (built.transaction, try TransactionComposer.utxo(hex))
    }

    static func check(knowing utxo: UTxO?, spent: Bool = false, fails: Bool = false) -> InputCheck {
        InputCheck { _, _ in
            StubProviderContext(utxos: utxo.map { [InputResolver.id($0.input): ($0, spent)] } ?? [:], fails: fails)
        }
    }

    @Test("A document that names another owner for an input is found out, and its data replaced")
    func forgedOwner() async throws {
        let victim = try SigningTests.testWallet()
        let stranger = try SigningTests.testWallet()
        let (bytes, real) = try await Self.transaction(owner: victim.address)
        let forged = UTxO(input: real.input, output: TransactionOutput(address: try Address(from: .string(stranger.address)), amount: Value(coin: 1_000_000)))
        let lie = try forged.toCBORData().hex
        #expect(try RequiredSignatures.analyze(bytes, utxos: [lie]).signers.map(\.keyHash) == [stranger.keyHash])

        let outcome = try await Self.check(knowing: real).check(bytes, known: [lie], provider: StubProviderContext.provider, apiKey: nil)
        guard case .changed(let utxos, let changes) = outcome else { Issue.record("\(outcome)"); return }
        #expect(changes == [.init(id: InputResolver.id(real.input), differences: [
            .address(document: stranger.address, fetched: victim.address), .lovelace(document: 1_000_000, fetched: 100_000_000),
        ])])

        var content = TxDocumentContent(transaction: bytes, chainContext: ChainContextSnapshot(fetchedAt: .now, utxos: [lie]))
        content.recipe = BuildRecipe(utxos: [lie])
        content.replaceUTxOs(with: utxos)
        #expect(content.chainContext?.utxos == utxos && content.recipe?.utxos == utxos)
        #expect(try RequiredSignatures.analyze(bytes, utxos: utxos).signers.map(\.keyHash) == [victim.keyHash])
        let again = try await Self.check(knowing: real).check(bytes, known: utxos, provider: StubProviderContext.provider, apiKey: nil)
        #expect(again == .confirmed(utxos: utxos))
    }

    @Test("A true copy beside a false one does not hide it")
    func twoCopies() async throws {
        let wallet = try SigningTests.testWallet()
        let (bytes, real) = try await Self.transaction(owner: wallet.address)
        let lie = UTxO(input: real.input, output: TransactionOutput(address: real.output.address, amount: Value(coin: 1)))
        let known = [try real.toCBORData().hex, try lie.toCBORData().hex]
        let outcome = try await Self.check(knowing: real).check(bytes, known: known, provider: StubProviderContext.provider, apiKey: nil)
        guard case .changed(_, let changes) = outcome else { Issue.record("\(outcome)"); return }
        #expect(changes.first?.differences == [.lovelace(document: 1, fetched: 100_000_000)])
    }

    @Test("Tokens, datum, a spent input and one the document lacked are each named")
    func differences() async throws {
        let wallet = try SigningTests.testWallet()
        let (bytes, real) = try await Self.transaction(owner: wallet.address)
        let provider = StubProviderContext.provider
        let policy = ScriptHash(payload: Data(repeating: 7, count: 28))
        let tokens = try MultiAsset([policy: Asset([AssetName(payload: Data([1])): 5])])
        let richer = UTxO(input: real.input, output: TransactionOutput(
            address: real.output.address, amount: Value(coin: 100_000_000, multiAsset: tokens),
            datumHash: DatumHash(payload: Data(repeating: 9, count: 32))
        ))
        let known = [try real.toCBORData().hex]
        func found(_ check: InputCheck, _ known: [String]) async throws -> [InputCheck.Change.Difference] {
            guard case .changed(_, let changes) = try await check.check(bytes, known: known, provider: provider, apiKey: nil) else { return [] }
            return changes.flatMap(\.differences)
        }
        #expect(try await found(Self.check(knowing: richer), known) == [.assets, .datum])
        #expect(try await found(Self.check(knowing: real, spent: true), known) == [.spent])
        #expect(try await found(Self.check(knowing: real), []) == [.notInDocument(address: wallet.address, lovelace: 100_000_000)])
    }

    @Test("Without an answer the inputs count as unchecked, and it says why")
    func unchecked() async throws {
        let wallet = try SigningTests.testWallet()
        let (bytes, real) = try await Self.transaction(owner: wallet.address)
        let (known, id) = ([try real.toCBORData().hex], InputResolver.id(real.input))
        #expect(try await Self.check(knowing: real).check(bytes, known: known, provider: nil, apiKey: nil)
            == .unchecked(reason: .noProvider, inputs: [id], utxos: []))
        #expect(try await Self.check(knowing: nil).check(bytes, known: known, provider: StubProviderContext.provider, apiKey: nil)
            == .unchecked(reason: .notFound, inputs: [id], utxos: []))
        guard case .unchecked(.failed, [id], []) = try await Self.check(knowing: nil, fails: true)
            .check(bytes, known: known, provider: StubProviderContext.provider, apiKey: nil)
        else { Issue.record("a provider that fails leaves them unchecked"); return }
    }
}

@Suite("Where chain data came from")
struct FetchedChainDataTests {
    @Test("Chain data read from a document is the document's until it is fetched here")
    func origin() throws {
        var snapshot = try TransactionValidationTests.snapshot()
        snapshot.fetchedAt = .now
        snapshot.tokens = [TokenInfo(subject: "aa", name: "USDX", ticker: nil, decimals: nil)]
        // A file can say what it likes; nothing in it vouches for itself.
        let files = try TxDocumentCodec.packageFiles(for: TxDocumentContent(chainContext: snapshot))
        let opened = try #require(try TxDocumentCodec.content(fromPackageFiles: files).chainContext)
        var fetched = FetchedChainData()
        #expect(fetched.origin(of: opened, network: .preprod) == .document)
        #expect(fetched.fetchedTokens(among: opened.tokens ?? [], network: .preprod).isEmpty)

        fetched.record(fetched: opened, network: .preprod)
        #expect(fetched.origin(of: opened, network: .preprod) == .document, "The names were only kept.")
        fetched.record(tokens: opened.tokens ?? [], network: .preprod)
        #expect(fetched.origin(of: opened, network: .preprod) == .fetched)
        #expect(fetched.fetchedTokens(among: opened.tokens ?? [], network: .preprod) == ["aa"])
        #expect(fetched.origin(of: opened, network: .mainnet) == .document)
        // Another name for the same asset did not come from the registry.
        let renamed = [TokenInfo(subject: "aa", name: "Fake", ticker: nil, decimals: nil)]
        #expect(fetched.fetchedTokens(among: (opened.tokens ?? []) + renamed, network: .preprod).isEmpty)
    }

    @Test("A negative epoch or slot from a provider is left out")
    func negativeNumbers() async throws {
        let parameters = TransactionValidation.protocolParameters(try TransactionValidationTests.snapshot())
        let snapshot = try await ChainDataFetcher { _, _ in StubProviderContext(parameters: parameters, number: -1) }
            .fetchChain(provider: StubProviderContext.provider, apiKey: nil, keeping: nil)
        #expect(snapshot.tipSlot == nil)
        #expect(LedgerState.decode(snapshot.ledgerState).currentEpoch == nil)
    }

    @Test("Fetching the chain alone does not vouch for the UTxOs it kept")
    func chainOnly() throws {
        let snapshot = try TransactionValidationTests.snapshot()
        var fetched = FetchedChainData()
        fetched.record(chain: snapshot, keeping: snapshot, network: .preprod)
        #expect(fetched.origin(ofParameters: try #require(snapshot.protocolParameters), network: .preprod) == .fetched)
        #expect(fetched.origin(ofUTxO: try #require(snapshot.utxos.first), network: .preprod) == .document)
        #expect(fetched.fetchedInputs(among: snapshot.utxos, network: .preprod).isEmpty)
        #expect(fetched.origin(of: snapshot, network: .preprod) == .document)
    }
}

@Suite("Fees")
struct FeeCheckTests {
    static func changing(_ snapshot: ChainContextSnapshot, fixedFee: Int) throws -> ChainContextSnapshot {
        var changed = snapshot
        let text = String(decoding: snapshot.protocolParameters ?? Data(), as: UTF8.self)
        changed.protocolParameters = Data(text.replacing(/"txFeeFixed"\s*:\s*\d+/, with: "\"txFeeFixed\":\(fixedFee)").utf8)
        #expect(changed != snapshot)
        return changed
    }

    @Test("A provider's protocol parameters set the fee, whatever the document says")
    func liveParameters() async throws {
        let (snapshot, utxo, address) = try TransactionComposerTests.setup()
        let recipe = BuildRecipe(utxos: [try utxo.toCBORData().hex], outputs: [OutputDraft(address: address, lovelace: 10_000_000)], changeAddress: address)
        let honest = try await TransactionComposer().compose(recipe, snapshot: snapshot, network: .preprod)
        let inflated = try Self.changing(snapshot, fixedFee: 40_000_000)
        let parameters = try #require(TransactionValidation.protocolParameters(snapshot))
        let live = try await TransactionComposer { _, _ in StubProviderContext(parameters: parameters) }
            .compose(recipe, snapshot: inflated, network: .preprod, provider: StubProviderContext.provider, apiKey: nil)
        #expect(live.fee.total == honest.fee.total)
        #expect(FeeCheck.unusualFee(live.transaction) == nil)
        // A provider that does not answer is an error, not a reason to fall
        // back to the document.
        await #expect(throws: ComposeError.self) {
            _ = try await TransactionComposer { _, _ in StubProviderContext() }
                .compose(recipe, snapshot: inflated, network: .preprod, provider: StubProviderContext.provider, apiKey: nil)
        }
        // Offline the document's are all there is, and the fee is called out.
        let offline = try await TransactionComposer().compose(recipe, snapshot: inflated, network: .preprod)
        let unusual = try #require(FeeCheck.unusualFee(offline.transaction))
        #expect(unusual.fee > 40_000_000 && unusual.usual < 250_000)
    }

    @Test("A script transaction's own fee is not unusual")
    func scripts() throws {
        #expect(FeeCheck.unusualFee(try TransactionInspectionTests.bytes("conway-tx"), utxos: try TransactionValidationTests.snapshot().utxos) == nil)
    }

    @Test("What leaves is what the inputs hold less what comes back")
    func outflow() async throws {
        let wallet = try SigningTests.testWallet()
        let friend = try SigningTests.testWallet()
        let (snapshot, hex) = try SigningTests.funded(wallet.address)
        let recipe = BuildRecipe(utxos: [hex], outputs: [OutputDraft(address: friend.address, lovelace: 5_000_000)], changeAddress: wallet.address)
        let built = try await TransactionComposer().compose(recipe, snapshot: snapshot, network: .preprod)
        #expect(try FeeCheck.outflow(built.transaction, utxos: [hex]) == .init(lovelace: 5_000_000 + UInt64(built.fee.total), isExact: true))
        #expect(try FeeCheck.outflow(built.transaction, utxos: []) == .init(lovelace: 100_000_000, isExact: false))
    }
}
