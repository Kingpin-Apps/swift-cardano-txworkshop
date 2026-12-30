import Foundation
import SwiftCardanoCore
import Testing
import TxWorkshopCore

@testable import TxWorkshopEngine

/// Numbers a document can hold that do not fit the types the builder counts
/// in are errors, never a crash.
@Suite("Numbers too large to build with")
struct LargeNumberTests {
    @Test("Lovelace above what a signed number holds")
    func lovelace() async {
        await #expect(processExitsWith: .success) {
            let (snapshot, utxo, address) = try TransactionComposerTests.setup()
            let recipe = BuildRecipe(utxos: [try utxo.toCBORData().hex], outputs: [OutputDraft(address: address, lovelace: .max)], changeAddress: address)
            await #expect(throws: ComposeError.self) { _ = try await TransactionComposer().compose(recipe, snapshot: snapshot, network: .preprod) }
        }
    }

    @Test("A pool margin with too many digits")
    func margin() async {
        await #expect(processExitsWith: .success) {
            var draft = PoolRegistrationDraft()
            draft.margin = "18446744073709551615.5"
            _ = RecipeCheck.problems(BuildRecipe(certificates: [CertificateItem(certificate: .registerPool(draft))]), network: .preprod)
        }
    }

    @Test("A margin is read from ASCII digits only")
    func marginDigits() {
        #expect(PoolMargin.parse("0.\u{0665}") == nil)
        #expect(PoolMargin.parse("0.05") == UnitInterval(numerator: 1, denominator: 20))
    }

    @Test("The same asset twice, adding up past the limit")
    func assets() async {
        await #expect(processExitsWith: .success) {
            let (snapshot, utxo, address) = try TransactionComposerTests.setup()
            let policy = String(repeating: "ab", count: 28)
            let recipe = BuildRecipe(
                utxos: [try utxo.toCBORData().hex],
                outputs: [OutputDraft(address: address, lovelace: 10_000_000, assets: [
                    AssetDraft(policyID: policy, assetNameHex: "aa", quantity: .max), AssetDraft(policyID: policy, assetNameHex: "aa", quantity: 1),
                ])],
                changeAddress: address
            )
            await #expect(throws: (any Error).self) { _ = try await TransactionComposer().compose(recipe, snapshot: snapshot, network: .preprod) }
        }
    }

    @Test("A fee buffer, donation or tip slot past the limit")
    func others() async {
        await #expect(processExitsWith: .success) {
            var (snapshot, utxo, address) = try TransactionComposerTests.setup()
            snapshot.tipSlot = .max
            let hex = try utxo.toCBORData().hex
            for (buffer, donation, slot) in [(UInt64.max, UInt64?.none, UInt64?.none), (0, .max, nil), (0, nil, .max)] {
                let recipe = BuildRecipe(
                    utxos: [hex], outputs: [OutputDraft(address: address, lovelace: 10_000_000)], changeAddress: address,
                    validUntil: slot, feeBuffer: buffer, donation: donation
                )
                await #expect(throws: (any Error).self) { _ = try await TransactionComposer().compose(recipe, snapshot: snapshot, network: .preprod) }
            }
        }
    }
}
