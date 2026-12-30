import Foundation
import SwiftCardanoCore
import Testing
import TxWorkshopCore

@testable import TxWorkshopEngine

/// Everything a signer agrees to is shown, compared and reported.
@Suite("What a signer agrees to")
struct SignedContentTests {
    static func inspection(_ bytes: Data, tokens: [TokenInfo]? = nil) async throws -> TransactionInspection {
        try await TransactionInspector().inspection(
            of: bytes, network: .mainnet, chainContext: tokens.map { ChainContextSnapshot(fetchedAt: .now, utxos: [], tokens: $0) }
        )
    }

    static func proposalFields(_ action: String) async throws -> [String: String] {
        let inspection = try await inspection(TransactionBytes.transaction(extra: [TransactionBytes.proposal(action)]))
        let fields = try #require(inspection.proposals.first).fields
        return Dictionary(fields.map { ($0.label, $0.value) }, uniquingKeysWith: { "\($0); \($1)" })
    }

    @Test("A treasury withdrawal shows the amount and the account it pays")
    func treasuryWithdrawal() async throws {
        let fields = try await Self.proposalFields(TransactionBytes.treasuryWithdrawal(to: "77"))
        #expect(fields["Taken from the treasury"] == TWFormat.ada(UInt64(10_000_000_000_000)))
        #expect(fields["Amount"] == fields["Taken from the treasury"])
        #expect(fields["Paid to"]?.hasPrefix("stake1") == true)
        #expect(fields["Deposit"] == TWFormat.ada(UInt64(100_000_000_000)))
    }

    @Test("Each kind of governance action shows what it changes")
    func actions() async throws {
        let parameters = try await Self.proposalFields("8400f6a2001903e7011a000f4240f6")
        #expect(parameters["Fee per byte"] == TWFormat.ada(UInt64(999)))
        #expect(parameters["Fixed fee"] == TWFormat.ada(UInt64(1_000_000)))

        let hardFork = try await Self.proposalFields("8301f6820b00")
        #expect(hardFork["New protocol version"] == "11.0")

        let noConfidence = try await Self.proposalFields("8203f6")
        #expect(noConfidence["Effect"]?.contains("committee") == true)

        let removed = "8200581c" + String(repeating: "aa", count: 28), added = "8200581c" + String(repeating: "bb", count: 28)
        let committee = try await Self.proposalFields("8504f6d9010281" + removed + "a1" + added + "190258" + "d81e820203")
        #expect(committee["Removes member"]?.contains(String(repeating: "aa", count: 28)) == true)
        #expect(committee["Adds member"]?.contains(String(repeating: "bb", count: 28)) == true)
        #expect(committee["Member's last epoch"] == "600")
        #expect(committee["Votes needed"] != nil)

        let constitution = try await Self.proposalFields("8305f682" + TransactionBytes.anchor + "f6")
        #expect(constitution["Constitution URL"] == "https://x")
        #expect(constitution["Constitution hash"] == String(repeating: "66", count: 32))

        #expect(try await Self.proposalFields("8106")["Effect"] != nil)
    }

    @Test("Comparing shows that a treasury withdrawal pays another account")
    func comparesProposals() async throws {
        let bytes = ["77", "88"].map { TransactionBytes.transaction(extra: [TransactionBytes.proposal(TransactionBytes.treasuryWithdrawal(to: $0))]) }
        let diff = TransactionDiff(from: try await Self.inspection(bytes[0]), to: try await Self.inspection(bytes[1]))
        #expect(diff.changes.contains { $0.section == .proposals && $0.label.contains("Paid to") })
    }

    @Test("Transactions that differ only in a signature's bytes are not identical")
    func comparesBytes() async throws {
        let one = try await Self.inspection(TransactionBytes.transaction(witnesses: TransactionBytes.signature("02")))
        let other = try await Self.inspection(TransactionBytes.transaction(witnesses: TransactionBytes.signature("03")))
        let diff = TransactionDiff(from: one, to: other)
        #expect(diff.relation == .sameBody)
        #expect(!diff.changes.isEmpty)
    }

    @Test("The collateral at risk is the total stated, or its inputs less the return")
    func collateral() async throws {
        let collateral = "0dd901028182" + TransactionBytes.transactionID + "00"
        let stated = try await Self.inspection(TransactionBytes.transaction(extra: [collateral, "111a004c4b40"]))
        #expect(stated.collateralAtRisk == 5_000_000)
        let unknown = try await Self.inspection(TransactionBytes.transaction(extra: [collateral]))
        #expect(unknown.collateralAtRisk == nil)
        let utxo = "8282" + TransactionBytes.transactionID + "00" + TransactionBytes.output("1a00989680")
        let known = try await TransactionInspector().inspection(
            of: TransactionBytes.transaction(extra: [collateral, "10" + TransactionBytes.output("1a003d0900")]), network: .mainnet,
            chainContext: ChainContextSnapshot(fetchedAt: .now, utxos: [utxo])
        )
        #expect(known.collateralAtRisk == 6_000_000)
        #expect(known.facts.contains { $0.key == "collateralAtRisk" && $0.value == TWFormat.ada(UInt64(6_000_000)) })
    }

    @Test("Outputs on another network than the transaction are found")
    func networks() async throws {
        let test = TransactionBytes.output(to: TransactionBytes.testAddress), main = TransactionBytes.output()
        #expect(try await Self.inspection(TransactionBytes.transaction()).outputsOnAnotherNetwork.isEmpty)
        #expect(try await Self.inspection(TransactionBytes.transaction(outputs: [test])).outputsOnAnotherNetwork.isEmpty)
        #expect(try await Self.inspection(TransactionBytes.transaction(outputs: [])).outputsOnAnotherNetwork.isEmpty)
        #expect(try await Self.inspection(TransactionBytes.transaction(outputs: [main, main, test])).outputsOnAnotherNetwork.map(\.index) == [2])
        #expect(try await Self.inspection(TransactionBytes.transaction(outputs: [main, test])).outputsOnAnotherNetwork.count == 2)
        #expect(try await Self.inspection(TransactionBytes.transaction(extra: ["0f00"])).outputsOnAnotherNetwork.count == 1)
    }

    @Test("A deposit of 2^63 lovelace or more is shown")
    func largeDeposit() throws {
        let extra = "04d901028183078200581c" + String(repeating: "22", count: 28) + "1b8000000000000000"
        let transaction = try Transaction.fromCBOR(data: TransactionBytes.transaction(extra: [extra]))
        let certificate = try #require(transaction.transactionBody.certificates?.asList.first)
        let detail = CertificateDetail.of(certificate, index: 1, network: .mainnet)
        #expect(detail.fields.contains { $0.kind == .lovelace(1 << 63) })
        #expect(TWFormat.ada(UInt64(1) << 63).filter(\.isNumber) == "9223372036854775808")
    }

    // MARK: Names

    static let policy = String(repeating: "77", count: 28)

    /// Moves 1 ABC, or mints it too, with CIP-25 metadata calling it `name`.
    static func naming(_ name: String, minted: Bool) -> Data {
        let asset = "a1581c" + policy + "a14341424301"
        return TransactionBytes.transaction(
            extra: minted ? ["09" + asset] : [], outputs: ["82" + TransactionBytes.address + "821a001e8480" + asset],
            metadata: "a11902d1a1" + TransactionBytes.text(policy) + "a1" + TransactionBytes.text("ABC") + "a1" + TransactionBytes.text("name") + TransactionBytes.text(name)
        )
    }

    @Test("CIP-25 metadata names only the assets minted with it")
    func mintedNames() async throws {
        let moved = try #require(try await Self.inspection(Self.naming("USDC", minted: false)).outputs.first?.assets.first)
        #expect(moved.displayName == nil)
        #expect(moved.assetName == "ABC")
        let minted = try #require(try await Self.inspection(Self.naming("Kitten", minted: true)).outputs.first?.assets.first)
        #expect(minted.displayName == "Kitten")
        #expect(minted.nameSource == .cip25)
    }

    @Test("CIP-25 metadata does not replace a name from the token registry")
    func registryNames() async throws {
        let token = TokenInfo(subject: Self.policy + "414243", name: "Worthless\u{202E} Coin", ticker: "WRTH", decimals: 6)
        let asset = try #require(try await Self.inspection(Self.naming("USDC", minted: true), tokens: [token]).outputs.first?.assets.first)
        #expect(asset.displayName == "Worthless\\u{202E} Coin")
        #expect(asset.nameSource == .registry)
        #expect(asset.decimals == 6)
    }

    @Test("Facts tell an asset by its fingerprint as well as its name")
    func fingerprintInFacts() async throws {
        let inspection = try await Self.inspection(Self.naming("Kitten", minted: true))
        let fingerprint = try #require(inspection.outputs.first?.assets.first?.fingerprint)
        let named = inspection.facts.filter { $0.label.contains("Kitten") }
        #expect(!named.isEmpty)
        #expect(named.allSatisfy { $0.label.contains(fingerprint) })
    }

    @Test("Decimal places no quantity can have are ignored", arguments: [-1, 39, 1_000, 3_000_000_000])
    func decimals(_ decimals: Int) async throws {
        let token = TokenInfo(subject: Self.policy + "414243", name: "Coin", ticker: "C", decimals: decimals)
        let asset = try #require(try await Self.inspection(Self.naming("x", minted: false), tokens: [token]).outputs.first?.assets.first)
        #expect(asset.displayName == "Coin")
        #expect(asset.decimals == nil)
    }

    @Test("Metadata text shows its hidden characters", arguments: ["\u{202E}", "\u{200B}", "\u{2066}", "\u{0085}", "\u{0007}"])
    func hiddenCharacters(_ hidden: String) async throws {
        #expect(DataNode.printableText(Data("a\(hidden)b".utf8)) == nil)
        let message = "a11902a2a1" + TransactionBytes.text("msg") + "81" + TransactionBytes.text("a\(hidden)b")
        let inspection = try await Self.inspection(TransactionBytes.transaction(metadata: message))
        let code = String(hidden.unicodeScalars.first!.value, radix: 16, uppercase: true)
        #expect(inspection.metadata.first?.message == "a\\u{\(code)}b")
    }
}
