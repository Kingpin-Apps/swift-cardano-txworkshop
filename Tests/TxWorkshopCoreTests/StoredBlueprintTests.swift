import Foundation
import Testing

@testable import TxWorkshopCore

@Suite("Stored blueprints")
struct StoredBlueprintTests {
    static let json = #"{"preamble":{"title":"a"},"validators":[]}"#

    static func folder() throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appending(path: "tw-blueprints-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    @Test("The id is the SHA-256 of the JSON, whatever a file states")
    func id() throws {
        let object = ["id": "0123456789abcdef", "json": "abc"]
        let decoded = try JSONDecoder().decode(StoredBlueprint.self, from: JSONSerialization.data(withJSONObject: object))
        #expect(decoded.id == "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
        #expect(decoded == StoredBlueprint(json: "abc"))
    }

    @Test("A recipe saved with former ids still finds its blueprint")
    func recipe() throws {
        let stored = StoredBlueprint(json: Self.json)
        let form = BlueprintForm(blueprint: stored.id, validator: "v", value: .integer("1"))
        let parameters = BlueprintParameters(blueprint: stored.id, validator: "v", values: [.integer("1")])
        let recipe = BuildRecipe(
            outputs: [OutputDraft(address: "a", lovelace: 1, assets: [], datum: .inline("01"), datumForm: form)],
            mints: [MintDraft(script: .plutus(version: 3, cborHex: "00"), redeemer: "01", redeemerForm: form, scriptParameters: parameters)],
            blueprints: [stored]
        )
        let saved = String(decoding: try JSONEncoder().encode(recipe), as: UTF8.self)
        let former = StoredBlueprint.formerID(of: Self.json)
        #expect(former.count == 16)
        let old = saved.replacingOccurrences(of: stored.id, with: former)
        #expect(old != saved)
        #expect(try JSONDecoder().decode(BuildRecipe.self, from: Data(old.utf8)) == recipe)
        #expect(try JSONDecoder().decode(BuildRecipe.self, from: Data(saved.utf8)) == recipe)
    }

    @Test("A library kept under former ids is read, renamed, and can be removed from")
    @MainActor
    func library() throws {
        let folder = try Self.folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let old = folder.appending(path: "\(StoredBlueprint.formerID(of: Self.json)).json")
        try Data(Self.json.utf8).write(to: old)

        let stored = StoredBlueprint(json: Self.json)
        let library = BlueprintLibrary(folder: folder)
        #expect(library.blueprints == [stored])
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path) == ["\(stored.id).json"])

        // The same blueprint kept twice is listed once.
        try Data(Self.json.utf8).write(to: old)
        let again = BlueprintLibrary(folder: folder)
        #expect(again.blueprints == [stored])
        again.remove(stored.id)
        #expect(BlueprintLibrary(folder: folder).blueprints.isEmpty)
    }
}
