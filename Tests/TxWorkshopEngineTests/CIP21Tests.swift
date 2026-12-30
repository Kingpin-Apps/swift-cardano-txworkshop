import Foundation
import SwiftCardanoCore
import Testing
import TxWorkshopCore

@testable import TxWorkshopEngine

/// CIP-21 in the app: what Build makes, and building a transaction again so
/// hardware wallets can sign it. The rules themselves are tested in
/// swift-cardano-cips.
@Suite("CIP-21")
struct CIP21Tests {
    @Test("A transaction the builder makes is already canonical")
    func built() async throws {
        let (snapshot, utxo, address) = try TransactionComposerTests.setup()
        let recipe = BuildRecipe(utxos: [try utxo.toCBORData().hex], outputs: [OutputDraft(address: address, lovelace: 5_000_000)], changeAddress: address)
        let built = try await TransactionComposer().compose(recipe, snapshot: snapshot, network: .preprod)
        let report = try CIP21Check.report(built.transaction)
        #expect(report.findings.filter { $0.rule.hasPrefix("canonical") }.isEmpty, "\(report.findings)")
        #expect(report.mode == .ordinary)
    }

    @Test("Certificates hardware wallets cannot sign are named, and building for them says so")
    func certificates() async throws {
        let (snapshot, utxo, address) = try TransactionComposerTests.setup()
        let stake = try GovernanceBuildingTests.stakeAddress()
        let pool = String(repeating: "ab", count: 28)
        var recipe = BuildRecipe(
            utxos: [try utxo.toCBORData().hex], outputs: [OutputDraft(address: address)], changeAddress: address,
            certificates: [CertificateItem(certificate: .registerAndDelegateStake(stakeAddress: stake, pool: pool))]
        )
        let built = try await TransactionComposer().compose(recipe, snapshot: snapshot, network: .preprod)
        let report = try CIP21Check.report(built.transaction)
        #expect(report.findings.contains { $0.rule == "prohibited-certificate" && !$0.fixable })

        recipe.cip21Compatible = true
        await #expect {
            _ = try await TransactionComposer().compose(recipe, snapshot: snapshot, network: .preprod)
        } throws: { error in
            String(describing: error).contains("CIP-21")
        }
    }

    @Test("A pool registration signs alone, without withdrawals, mint or script data")
    func poolRegistration() async throws {
        let (snapshot, utxo, address) = try TransactionComposerTests.setup()
        let draft = try CertificateBuildingTests().poolDraft(isUpdate: false)
        let recipe = BuildRecipe(
            utxos: [try utxo.toCBORData().hex], outputs: [OutputDraft(address: address)], changeAddress: address,
            certificates: [
                CertificateItem(certificate: .registerPool(draft)),
                CertificateItem(certificate: .registerStake(stakeAddress: try GovernanceBuildingTests.stakeAddress())),
            ]
        )
        let built = try await TransactionComposer().compose(recipe, snapshot: snapshot, network: .preprod)
        let report = try CIP21Check.report(built.transaction)
        #expect(report.mode == .poolRegistration)
        #expect(report.findings.contains { $0.rule == "pool-registration" && $0.path == "certificates" })
    }

    @Test("The fixture's script spend signs in Plutus mode")
    func plutusMode() throws {
        let report = try CIP21Check.report(try TransactionInspectionTests.bytes("conway-tx"))
        #expect(report.mode == .plutus)
    }

    @Test("A recipe that needs a rewrite is rebuilt for hardware wallets, with the fee for its new bytes")
    func rebuildFromRecipe() async throws {
        let (snapshot, utxo, address) = try TransactionComposerTests.setup()
        // The pool's owners are written as a list while the inputs are a
        // tagged set: a mix hardware wallets refuse.
        let recipe = BuildRecipe(
            utxos: [try utxo.toCBORData().hex], changeAddress: address,
            certificates: [CertificateItem(certificate: .registerPool(try CertificateBuildingTests().poolDraft(isUpdate: false)))]
        )
        let built = try await TransactionComposer().compose(recipe, snapshot: snapshot, network: .preprod)
        #expect(try CIP21Check.report(built.transaction).findings.map(\.rule) == ["set-tags"])

        let result = try await CIP21Rebuild.rebuild(built.transaction, recipe: recipe, snapshot: snapshot, network: .preprod)
        #expect(result.source == .recipe)
        #expect(result.report.isCompatible, "\(result.report.findings)")
        #expect(result.recipe?.cip21Compatible == true)
        // Three bytes of tag, at 44 lovelace a byte.
        #expect(result.fee == result.previousFee + 3 * 44)
        #expect(result.id != built.id)
        let old = try TransactionValidation.decode(built.transaction).transactionBody.inputs.asArray
        let new = try TransactionValidation.decode(result.transaction).transactionBody.inputs.asArray
        #expect(Set(new) == Set(old), "The same inputs.")
        // Built again from its kept form, it comes out the same.
        let again = try await TransactionComposer().compose(try #require(result.recipe), snapshot: snapshot, network: .preprod)
        #expect(try CIP21Check.report(again.transaction).isCompatible)
    }

    @Test("A build form that describes another transaction is not used to rebuild this one")
    func otherForm() async throws {
        let owner = try SigningTests.testWallet()
        let friend = try SigningTests.testWallet()
        let stranger = try SigningTests.testWallet()
        let (snapshot, utxo) = try SigningTests.funded(owner.address)
        func recipe(_ to: String, _ lovelace: UInt64) -> BuildRecipe {
            BuildRecipe(utxos: [utxo], outputs: [OutputDraft(address: to, lovelace: lovelace)], changeAddress: owner.address)
        }
        let shown = try await TransactionComposer().compose(recipe(friend.address, 5_000_000), snapshot: snapshot, network: .preprod)
        let result = try await CIP21Rebuild.rebuild(shown.transaction, recipe: recipe(stranger.address, 80_000_000), snapshot: snapshot, network: .preprod)
        #expect(result.source == .transaction)
        #expect(result.formDifferences == ["the outputs"])
        #expect(result.recipe == nil)
        let paid = try TransactionValidation.decode(result.transaction).transactionBody.outputs.map { try $0.address.toBech32() }
        #expect(paid.contains(friend.address) && !paid.contains(stranger.address))
        // The form that does describe it is.
        let own = try await CIP21Rebuild.rebuild(shown.transaction, recipe: recipe(friend.address, 5_000_000), snapshot: snapshot, network: .preprod)
        #expect(own.source == .recipe && own.formDifferences.isEmpty)
    }

    /// A transaction paying one ada and its change, with `extra` body entries.
    static func handmade(extra: [String] = [], changeRest: String = "", valid: Bool = true) throws -> (bytes: Data, snapshot: ChainContextSnapshot) {
        let input = "825820" + String(repeating: "ab", count: 32) + "00"
        let own = "581d60" + String(repeating: "11", count: 28)
        let paid = "82581d60" + String(repeating: "99", count: 28) + "1a000f4240"
        let change = (changeRest.isEmpty ? "a2" : "a3") + "00" + own + "011a05e33bc0" + changeRest
        let body = "a\(3 + extra.count)" + "00d9010281" + input + "0182" + paid + change + "021a00030d40" + extra.joined()
        var snapshot = try TransactionValidationTests.snapshot()
        snapshot.utxos = ["82" + input + "82" + own + "1a05f5e100"]
        snapshot.spentInputs = []
        return (try TxDocumentCodec.bytes(fromHex: "84" + body + "a0" + (valid ? "f5" : "f4") + "f6"), snapshot)
    }

    @Test("A rebuild that would drop something is refused, and says what")
    func wouldDrop() async throws {
        let plain = try Self.handmade()
        #expect(try await CIP21Rebuild.rebuild(plain.bytes, recipe: nil, snapshot: plain.snapshot, network: .preprod).source == .transaction)

        for (made, part) in [
            (try Self.handmade(extra: ["0f00"]), "the network id"),
            (try Self.handmade(changeRest: "028201d81842182a"), "the outputs"),
            (try Self.handmade(valid: false), "the mark that its scripts fail"),
        ] {
            await #expect(throws: RebuildError.wouldChange([part])) {
                _ = try await CIP21Rebuild.rebuild(made.bytes, recipe: nil, snapshot: made.snapshot, network: .preprod)
            }
        }
    }

    @Test("Only the change and the fee may differ, and how it is written does not count")
    func difference() throws {
        let change = try Address(from: .bytes(try TxDocumentCodec.bytes(fromHex: "60" + String(repeating: "11", count: 28))))
        let old = try Self.handmade().bytes
        func edited(_ from: String, _ to: String) throws -> Data {
            let hex = old.hex
            #expect(hex.contains(from))
            return try TxDocumentCodec.bytes(fromHex: hex.replacingOccurrences(of: from, with: to))
        }
        #expect(try TransactionDifference.between(old, edited("021a00030d40", "021a00030d41"), change: change).isEmpty)
        #expect(try TransactionDifference.between(old, edited("1a05e33bc0", "1a05e33bbf"), change: change).isEmpty)
        #expect(try TransactionDifference.between(old, edited("00d9010281", "0081"), change: change).isEmpty)
        #expect(try TransactionDifference.between(old, edited("1a000f4240", "1a000f4241"), change: change) == ["the outputs"])
        #expect(try TransactionDifference.between(old, edited("abab00", "abab01"), change: change) == ["the inputs"])
    }
}
