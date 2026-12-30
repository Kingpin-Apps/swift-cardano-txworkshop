import Foundation
import Testing

@testable import TxWorkshopCore

/// A document is shared, so its build form never carries a signing key.
@Suite("No signing keys in documents")
struct RecipeSigningKeyTests {
    static let secret = String(repeating: "11", count: 32)
    static let file = #"{"type": "\#("PaymentSigning" + "KeyShelley_ed25519")", "description": "", "cborHex": "5820\#(secret)"}"#

    @Test("A key file or bech32 key anywhere in the form is not written", arguments: [
        BuildRecipe(requiredSigners: [file]),
        BuildRecipe(message: "note: " + file),
        BuildRecipe(certificates: [CertificateItem(certificate: .registerStake(stakeAddress: file))]),
        BuildRecipe(sourceAddresses: file.replacingOccurrences(of: ", ", with: ",\n").split(separator: "\n").map(String.init)),
        BuildRecipe(changeAddress: "addr_xsk1" + String(repeating: "q", count: 160)),
        BuildRecipe(changeAddress: "xprv1" + String(repeating: "Q", count: 160)),
    ])
    func refused(_ recipe: BuildRecipe) throws {
        #expect(recipe.holdsSigningKey)
        #expect(throws: RecipeEncodingError.signingKey) { try TxDocumentCodec.packageFiles(for: TxDocumentContent(recipe: recipe)) }
    }

    @Test("Public values are written as before")
    func publicValues() throws {
        let vkey = Self.file.replacingOccurrences(of: "Signing", with: "Verification")
        let recipe = BuildRecipe(changeAddress: "addr_test1" + String(repeating: "q", count: 58), validUntil: 9, requiredSigners: [Self.secret, vkey], donation: 3)
        #expect(!recipe.holdsSigningKey)
        #expect(try JSONDecoder().decode(BuildRecipe.self, from: JSONEncoder().encode(recipe)) == recipe)
    }

    @Test("An older document that holds one still opens")
    func opens() throws {
        let quoted = String(decoding: try JSONEncoder().encode([Self.file]), as: UTF8.self)
        let recipe = try JSONDecoder().decode(BuildRecipe.self, from: Data(#"{"requiredSigners": \#(quoted)}"#.utf8))
        #expect(recipe.requiredSigners == [Self.file])
        #expect(recipe.holdsSigningKey)
    }
}
