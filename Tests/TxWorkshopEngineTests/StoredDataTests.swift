import Foundation
import SwiftCardanoCore
import Testing
import TxWorkshopCore

@testable import TxWorkshopEngine

/// Plutus data a recipe keeps is built as it was stored, and a form can't show
/// something other than what is built.
@Suite("Stored Plutus data")
struct StoredDataTests {
    static func paying(_ datum: DatumDraft, form: BlueprintForm? = nil, blueprints: [StoredBlueprint] = []) async throws -> TransactionOutput {
        let (snapshot, utxo, address) = try TransactionComposerTests.setup()
        let recipe = BuildRecipe(
            utxos: [try utxo.toCBORData().hex],
            outputs: [OutputDraft(address: address, lovelace: 10_000_000, datum: datum, datumForm: form)],
            changeAddress: address, blueprints: blueprints
        )
        let built = try await TransactionComposer().compose(recipe, snapshot: snapshot, network: .preprod)
        return try TransactionValidation.decode(built.transaction).transactionBody.outputs[0]
    }

    static func hex(_ output: TransactionOutput) throws -> String {
        guard case .data(let data)? = output.datumOption?.datum else { return "none" }
        return try data.toCBORData().hex
    }

    @Test("A value the app stored as CBOR builds to the same CBOR, digits or not", arguments: [(16, "10"), (24, "1818"), (32, "1820"), (100, "1864")])
    func storedCBOR(_ number: Int, cbor: String) async throws {
        let stored = try ValueReader.read(.plutusData, text: "\(number)", network: nil).value
        #expect(ValueReader.ambiguous(stored) == nil)
        #expect(try Self.hex(try await Self.paying(.inline(stored))) == cbor)
        #expect(try Self.hex(try await Self.paying(.inline(ValueReader.stored(cborHex: "4112")))) == "4112")
    }

    @Test("Digits typed are a number, and show as they were typed")
    func typed() async throws {
        let stored = ValueReader.stored(typed: "4112")
        #expect(ValueReader.typed(stored: stored) == "4112")
        #expect(try Self.hex(try await Self.paying(.inline(stored))) == "191010")
        // Anything else is kept as it is.
        for text in ["d87980", "0x4112", #"{"bytes": "12"}"#, ""] {
            #expect(ValueReader.stored(typed: text) == text)
            #expect(ValueReader.typed(stored: text) == text)
        }
    }

    @Test("Digits alone in an older recipe are a problem to settle, not a guess")
    func ambiguous() async throws {
        let (_, utxo, address) = try TransactionComposerTests.setup()
        let both = try #require(ValueReader.ambiguous("4112"))
        #expect(both.number == "4112")
        #expect(both.meaning.contains("12"))
        var recipe = BuildRecipe(
            utxos: [try utxo.toCBORData().hex], outputs: [OutputDraft(address: address, lovelace: 10_000_000, datum: .inline("4112"))],
            changeAddress: address
        )
        let problem = try #require(RecipeCheck.problems(recipe, network: .preprod).first)
        #expect(problem.message.contains("4112") && problem.message.contains("CBOR"))
        await #expect(throws: ComposeError.self) { _ = try await Self.paying(.inline("4112")) }
        // Either answer settles it.
        for (answer, cbor) in [(both.asNumber, "191010"), (both.asCBOR, "4112")] {
            recipe.outputs[0].datum = .inline(answer)
            #expect(RecipeCheck.problems(recipe, network: .preprod).isEmpty)
            #expect(try Self.hex(try await Self.paying(.inline(answer))) == cbor)
        }
        // Small numbers read one way only: 5 is 5 as CBOR too.
        #expect(ValueReader.ambiguous("5") == nil)
    }

    @Test("Editing a transaction in Build and building it again keeps its inline datum")
    func importRoundTrip() async throws {
        for data in [#"{"int": 24}"#, #"{"bytes": "12"}"#, #"{"int": 5}"#] {
            let output = try await Self.paying(.inline(data))
            let again = try await Self.paying(try RecipeImporter.draft(output).datum)
            #expect(try Self.hex(output) == Self.hex(again))
        }
    }

    @Test("A form that shows other data than the recipe holds stops the build")
    func formMismatch() async throws {
        let stored = try BlueprintRecipeTests().stored()
        let spend = try BlueprintRecipeTests().spend(stored)
        let form = BlueprintForm(blueprint: stored.id, validator: spend.title, value: BlueprintTests.order)
        let shown = try #require(BlueprintCatalog.cborHex(form, role: .datum, in: [stored]))
        #expect(BlueprintCatalog.agrees(form, with: shown, role: .datum, in: [stored]))
        #expect(!BlueprintCatalog.agrees(form, with: "d8799f41ffff", role: .datum, in: [stored]))

        #expect(try Self.hex(try await Self.paying(.inline(shown), form: form, blueprints: [stored])) == shown)
        do {
            _ = try await Self.paying(.inline("d8799f41ffff"), form: form, blueprints: [stored])
            Issue.record("the form and the data differ")
        } catch ComposeError.invalidRecipe(let problems) {
            #expect(problems.count == 1)
        }
    }
}
