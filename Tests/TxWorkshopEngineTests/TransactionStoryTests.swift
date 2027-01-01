import BigInt
import Foundation
import SwiftCardanoCore
import Testing
import TxWorkshopCore

@testable import TxWorkshopEngine

/// What a transaction is said to do. The order transactions are real ones
/// from mainnet; the ones that try to mislead are written here.
@Suite("Transaction story")
struct TransactionStoryTests {
    typealias Action = TransactionStory.Action

    static func bytes(_ name: String) throws -> Data {
        let url = try #require(Bundle.module.url(forResource: name, withExtension: "hex", subdirectory: "Fixtures/orders"))
        return try TxDocumentCodec.bytes(fromHex: try String(contentsOf: url, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines))
    }

    static func story(_ bytes: Data, utxos: [UTxO] = [], network: CardanoNetwork = .mainnet) async throws -> TransactionStory {
        let snapshot = utxos.isEmpty ? nil : ChainContextSnapshot(fetchedAt: .now, utxos: try utxos.map { try $0.toCBORData().hex })
        return try await TransactionInspector().inspection(of: bytes, network: network, chainContext: snapshot).story
    }

    // MARK: Protocols

    @Test("Real orders are named by what their datum asks for", arguments: [
        ("minswap-v2-withdraw", "Minswap", KnownContract.Order.withdraw), ("minswap-v2-swap", "Minswap", .swap), ("minswap-v2-stop", "Minswap", .limit),
        ("sundae-v3-withdraw", "SundaeSwap", .withdraw), ("sundae-v3-swap", "SundaeSwap", .swap), ("sundae-v3-deposit", "SundaeSwap", .deposit),
    ])
    func orders(name: String, protocolName: String, order: KnownContract.Order) async throws {
        let story = try await Self.story(Self.bytes(name))
        #expect(story.actions.first == .placesOrder(protocolName: protocolName, order: order, payee: nil, canceller: nil))
    }

    @Test("Real V1 orders are read from the datum in the witnesses", arguments: ["minswap-v1", "minswap-v1-b", "minswap-v1-c"])
    func firstVersionOrders(name: String) async throws {
        let story = try await Self.story(Self.bytes(name))
        guard case .placesOrder(let name, let order, _, _)? = story.actions.first else { Issue.record("\(story.actions)"); return }
        #expect(name == "Minswap")
        #expect(order == .swap)
    }

    /// The real outputs the real LP withdrawal spends.
    static func withdrawalInputs() throws -> [UTxO] {
        let url = try #require(Bundle.module.url(forResource: "minswap-v2-withdraw.parents", withExtension: "json", subdirectory: "Fixtures/orders"))
        let parents = try JSONDecoder().decode([String].self, from: Data(contentsOf: url)).map { try TransactionValidation.decode(TxDocumentCodec.bytes(fromHex: $0)) }
        let body = try TransactionValidation.decode(try bytes("minswap-v2-withdraw")).transactionBody
        return try body.inputs.asArray.map { input in
            let parent = try #require(parents.first { $0.id?.payload == input.transactionId.payload })
            return UTxO(input: input, output: parent.transactionBody.outputs[Int(input.index)])
        }
    }

    @Test("With its inputs known, a real order that pays its maker says nothing more")
    func ownOrder() async throws {
        let story = try await Self.story(Self.bytes("minswap-v2-withdraw"), utxos: Self.withdrawalInputs())
        #expect(story.actions == [.placesOrder(protocolName: "Minswap", order: .withdraw, payee: nil, canceller: nil)])
        #expect(story.payment.kind == .returnsToSender)
        #expect(story.lovelaceToNewKeys == 0)
    }

    @Test("An order that pays someone else, or that someone else can cancel, says so")
    func strangersOrder() async throws {
        let inputs = try Self.withdrawalInputs().map { UTxO(input: $0.input, output: TransactionOutput(address: try Self.address("77"), amount: $0.output.amount)) }
        let story = try await Self.story(Self.bytes("minswap-v2-withdraw"), utxos: inputs)
        guard case .placesOrder("Minswap", .withdraw?, let payee?, let canceller?)? = story.actions.first else { Issue.record("\(story.actions)"); return }
        #expect(payee.hasPrefix("addr1"))
        #expect(canceller.hasPrefix("key:"))
    }

    @Test("A batch is told by the script that runs, and an output to a pool alone is not one")
    func batch() async throws {
        let pool = "581d71" + "ea07b733d932129c378af627436e7cbc2ef0bf96e0036bb51b3bde6b"
        let story = try await Self.story(TransactionBytes.transaction(outputs: [TransactionBytes.output(to: pool)]))
        #expect(story.actions.isEmpty)
        #expect(story.payment.receivers.count == 1)
    }

    @Test("A message that claims to be from a protocol does not make it one")
    func messages() async throws {
        let metadata = "a11902a2a1" + TransactionBytes.text("msg") + "81" + TransactionBytes.text("Minswap: Withdraw")
        let story = try await Self.story(TransactionBytes.transaction(metadata: metadata))
        #expect(story.actions.isEmpty)
    }

    @Test("No hash is listed twice, and each is 28 bytes")
    func contracts() {
        #expect(Set(KnownContract.all.map(\.hash)).count == KnownContract.all.count)
        #expect(KnownContract.all.allSatisfy { $0.hash.count == 56 && $0.hash.allSatisfy { "0123456789abcdef".contains($0) } })
    }

    // MARK: Payments

    /// A mainnet address of the payment key `byte`, and the stake key `stake`.
    static func address(_ byte: String, stake: String? = nil) throws -> Address {
        func hash(_ byte: String) throws -> VerificationKeyHash { VerificationKeyHash(payload: try TxDocumentCodec.bytes(fromHex: String(repeating: byte, count: 28))) }
        return try Address(paymentPart: .verificationKeyHash(hash(byte)), stakingPart: stake.map { .verificationKeyHash(try hash($0)) }, network: .mainnet)
    }

    static func output(_ lovelace: Int, to address: Address) -> String {
        let bytes = address.toBytes()
        return TransactionBytes.output(String(format: "1a%08x", lovelace), to: String(format: "58%02x", bytes.count) + bytes.hex)
    }

    /// The only input of ``TransactionBytes``, holding `lovelace` for `owner`.
    static func input(_ lovelace: Int, of owner: Address) throws -> UTxO {
        UTxO(
            input: TransactionInput(transactionId: TransactionId(payload: try TxDocumentCodec.bytes(fromHex: String(repeating: "ab", count: 32))), index: 0),
            output: TransactionOutput(address: owner, amount: Value(coin: Int64(lovelace)))
        )
    }

    @Test("A transfer leaves the change out")
    func transfer() async throws {
        let (a, b) = (try Self.address("11"), try Self.address("22"))
        let bytes = TransactionBytes.transaction(outputs: [Self.output(10_000_000, to: b), Self.output(89_800_000, to: a)])
        let story = try await Self.story(bytes, utxos: [Self.input(100_000_000, of: a)])
        #expect(story.actions.isEmpty)
        #expect(story.payment == .init(kind: .transfer, senders: [try a.toBech32()], receivers: [try b.toBech32()], lovelace: 10_000_000, assets: []))

        let unknown = try await Self.story(bytes)
        #expect(unknown.payment.kind == .unknownChange)
        #expect(unknown.payment.receivers.count == 2)
        #expect(unknown.payment.lovelace == 99_800_000)
    }

    @Test("Funds that only come back are told as such")
    func within() async throws {
        let a = try Self.address("11")
        let story = try await Self.story(TransactionBytes.transaction(outputs: [Self.output(99_800_000, to: a)]), utxos: [Self.input(100_000_000, of: a)])
        #expect(story.payment.kind == .returnsToSender)
        #expect(story.payment.senders == [try a.toBech32()])
    }

    @Test("An address made from the sender's stake key and another payment key is pointed out")
    func frankenAddress() async throws {
        let (own, made) = (try Self.address("11", stake: "55"), try Self.address("22", stake: "55"))
        let story = try await Self.story(TransactionBytes.transaction(outputs: [Self.output(99_800_000, to: made)]), utxos: [Self.input(100_000_000, of: own)])
        #expect(story.lovelaceToNewKeys == 99_800_000)
    }

    @Test("A payment beside an action is told too")
    func hiddenPayment() async throws {
        let (a, b) = (try Self.address("11"), try Self.address("22"))
        let delegation = "0481" + "83028200581c" + String(repeating: "11", count: 28) + "581c" + String(repeating: "99", count: 28)
        let story = try await Self.story(
            TransactionBytes.transaction(extra: [delegation], outputs: [Self.output(95_000_000, to: b), Self.output(4_800_000, to: a)]),
            utxos: [Self.input(100_000_000, of: a)]
        )
        guard case .certificate("stakeDelegation", let pool?, _, _)? = story.actions.first else { Issue.record("\(story.actions)"); return }
        #expect(pool.hasPrefix("pool1"))
        #expect(story.payment.kind == .transfer)
        #expect(story.payment.lovelace == 95_000_000)
    }

    @Test("A transaction marked as failing does nothing else")
    func failing() async throws {
        let story = try await Self.story(TransactionBytes.transaction(extra: ["161a000f4240"], isValid: false))
        #expect(story.actions == [.fails])
    }

    @Test("Withdrawing nothing is not withdrawing rewards")
    func emptyWithdrawal() async throws {
        #expect(try await Self.story(TransactionBytes.transaction(extra: ["05a1" + TransactionBytes.rewardAccount + "00"])).actions.isEmpty)
        #expect(try await Self.story(TransactionBytes.transaction(extra: ["05a1" + TransactionBytes.rewardAccount + "1a000f4240"])).actions == [.withdrawsRewards(1_000_000, accounts: 1)])
    }
}
