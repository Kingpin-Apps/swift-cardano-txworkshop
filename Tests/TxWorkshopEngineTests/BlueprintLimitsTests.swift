import Foundation
import SwiftCardanoCore
import Testing
import TxWorkshopCore

@testable import TxWorkshopEngine

/// Blueprints come from strangers with the documents that hold them.
@Suite("Blueprints that cannot be trusted")
struct BlueprintLimitsTests {
    static let hash = String(repeating: "33", count: 28)

    static func json(code: String = "450101002499", hash: String = hash, definitions: String = "{}", schema: String = #"{"dataType":"integer"}"#) -> String {
        #"{"preamble":{"title":"t","version":"1","plutusVersion":"v3"},"validators":[{"title":"m.v.spend","redeemer":{"title":"r","schema":\#(schema)},"compiledCode":"\#(code)","hash":"\#(hash)"}],"definitions":\#(definitions)}"#
    }

    static func redeemer(definitions: String = "{}", schema: String) throws -> (Blueprint, BlueprintSchema) {
        let blueprint = try Blueprint(json: Data(json(definitions: definitions, schema: schema).utf8))
        return (blueprint, try #require(blueprint.validators.first?.redeemer?.schema))
    }

    static let toA = ##"{"$ref":"#/definitions/A"}"##

    @Test("A blueprint stored under another's id does not take its place")
    func ownID() throws {
        let trusted = StoredBlueprint(json: Self.json())
        let object = ["id": trusted.id, "json": Self.json(code: "4746010000222499")]
        let other = try JSONDecoder().decode(StoredBlueprint.self, from: JSONSerialization.data(withJSONObject: object))
        #expect(other.id != trusted.id)
        _ = BlueprintCatalog.choices([other], role: .redeemer)
        #expect(BlueprintCatalog.choices([trusted], role: .redeemer).first?.validator.compiledCode == "450101002499")
    }

    @Test("Scripts are matched by the hash of a validator's code, not the hash it states")
    func codeHash() throws {
        let stored = StoredBlueprint(json: Self.json())
        #expect(BlueprintCatalog.choices([stored], scriptHash: Self.hash, role: .redeemer).isEmpty)
        let validator = try #require(try BlueprintCatalog.blueprint(stored).validators.first)
        #expect(BlueprintCatalog.choices([stored], scriptHash: try #require(try validator.computedHash()), role: .redeemer).count == 1)
    }

    @Test("A type that is only itself shows the plain data")
    func selfReference() async throws {
        let (blueprint, schema) = try Self.redeemer(definitions: #"{"A":{"anyOf":[\#(Self.toA)]}}"#, schema: Self.toA)
        let data = PlutusData.bigInt(.int(1))
        #expect(blueprint.dataNode(data, as: schema) == DataNode.plutus(data, label: "", path: "$"))
        #expect(throws: BlueprintError.tooComplex) { try blueprint.decode(data, as: schema, path: "r") }
    }

    @Test("A constructor that always holds itself starts as raw data")
    func endlessConstructor() throws {
        let (blueprint, schema) = try Self.redeemer(
            definitions: #"{"A":{"dataType":"constructor","index":0,"fields":[\#(Self.toA),\#(Self.toA)]}}"#, schema: Self.toA
        )
        #expect(blueprint.emptyValue(for: schema) == .data(""))
    }

    @Test("Data that fits several forms at every level is given up on in time")
    func manyForms() throws {
        let (blueprint, schema) = try Self.redeemer(
            definitions: ##"{"L":{"dataType":"list","items":\##(Self.toA)},"M":{"dataType":"list","items":\##(Self.toA)},"A":{"anyOf":[{"$ref":"#/definitions/L"},{"$ref":"#/definitions/M"}]}}"##,
            schema: Self.toA
        )
        // 60 lists in one another, around a number that fits neither form.
        let data = try PlutusData.fromCBOR(data: Data(repeating: 0x81, count: 60) + [0x00])
        let start = ContinuousClock.now
        #expect(blueprint.dataNode(data, as: schema) == DataNode.plutus(data, label: "", path: "$"))
        #expect(ContinuousClock.now - start < .seconds(30))
    }

    @Test("A constructor number beyond Int is not one of the type's")
    func largeConstructor() throws {
        let (blueprint, schema) = try Self.redeemer(schema: #"{"anyOf":[{"dataType":"constructor","index":0,"fields":[]}]}"#)
        let data = try PlutusData.fromCBOR(data: TransactionBytes.hex("d866821b800000000000000080"))
        #expect(blueprint.dataNode(data, as: schema).kind == .constructor(1 << 63))
        #expect(throws: BlueprintError.self) { try blueprint.decode(data, as: schema, path: "r") }
    }

    @Test("A negative constructor index is refused")
    func negativeIndex() {
        #expect(throws: BlueprintError.self) { try Self.redeemer(schema: #"{"dataType":"constructor","index":-1,"fields":[]}"#) }
    }

    @Test("A schema nested past the limit is refused")
    func deepSchema() {
        let depth = BlueprintBudget.maxDepth + 1
        let schema = String(repeating: #"{"dataType":"list","items":"#, count: depth) + #"{"dataType":"integer"}"# + String(repeating: "}", count: depth)
        #expect(throws: BlueprintError.self) { try Self.redeemer(schema: schema) }
    }
}
