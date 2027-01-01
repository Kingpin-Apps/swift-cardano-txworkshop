import Foundation
import SwiftNaCl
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
        let recipe = BuildRecipe(changeAddress: "addr_test1" + String(repeating: "q", count: 58), validUntil: 9, message: Self.secret, requiredSigners: [String(repeating: "11", count: 28), vkey], donation: 3)
        #expect(!recipe.holdsSigningKey)
        #expect(try JSONDecoder().decode(BuildRecipe.self, from: JSONEncoder().encode(recipe)) == recipe)
    }

    static let seed = Data(repeating: 0x11, count: 32)
    static func publicKey() throws -> Data { try SigningKey(seed: seed).verifyKey.bytes }
    /// A seed and its public key, as a VRF signing key is kept.
    static func seedAndPublicKey() throws -> String { TxDocumentCodec.hex(seed + (try publicKey())) }
    /// An extended key: 64 private bytes, the public key and the chain code.
    static func extendedKey() throws -> String {
        var scalar = Data(repeating: 0x22, count: 32)
        scalar[0] = 0x20
        scalar[31] = 0x42
        let publicKey = try Sodium().cryptoScalarmult.ed25519BaseNoclamp(n: scalar)
        return TxDocumentCodec.hex(scalar + Data(repeating: 0x33, count: 32) + publicKey + Data(repeating: 0x44, count: 32))
    }

    @Test("Hex that holds a key and its public key is found in any field")
    func provenHex() throws {
        for key in [try Self.seedAndPublicKey(), "5840" + (try Self.seedAndPublicKey()), try Self.extendedKey(), "5880" + (try Self.extendedKey())] {
            for text in [key, "0x" + key, key.uppercased(), "note: \(key)."] {
                let recipe = BuildRecipe(message: text)
                #expect(recipe.holdsSigningKey, "\(text.prefix(12)), \(text.count)")
                #expect(throws: RecipeEncodingError.signingKey) { try JSONEncoder().encode(recipe) }
            }
            // With another first byte, the public key is not its own.
            let other = key.hasPrefix("58") ? key.prefix(4) + "77" + key.dropFirst(6) : "77" + key.dropFirst(2)
            #expect(!BuildRecipe(message: String(other)).holdsSigningKey)
        }
        // A signature is as long, and is data.
        #expect(!BuildRecipe(message: String(repeating: "ab", count: 64)).holdsSigningKey)
        #expect(!BuildRecipe(outputs: [OutputDraft(datum: .inline("5840" + String(repeating: "ab", count: 64)))]).holdsSigningKey)
    }

    @Test("Hex as long as a key is refused where a key hash, an id or an address belongs", arguments: [32, 64, 96, 128])
    func hexLength(_ count: Int) throws {
        let bare = String(repeating: "11", count: count)
        for key in [bare, "0x" + bare, "58" + String(format: "%02x", count) + bare, bare.prefix(16) + " " + bare.dropFirst(16)] {
            var pool = PoolRegistrationDraft()
            pool.owners = [key]
            var account = PoolRegistrationDraft()
            account.rewardAccount = key
            var id = PoolRegistrationDraft()
            id.pool = key
            let asset = AssetDraft(policyID: key, assetNameHex: "")
            let certificates: [CertificateDraft] = [
                .registerStake(stakeAddress: key), .deregisterStake(stakeAddress: key), .registerStakeLegacy(stakeAddress: key),
                .deregisterStakeLegacy(stakeAddress: key), .delegateStake(stakeAddress: key, pool: ""), .delegateStake(stakeAddress: "", pool: key),
                .delegateVote(stakeAddress: "", drep: key), .registerPool(pool), .registerPool(account), .registerPool(id),
                .retirePool(pool: key, epoch: 9), .registerDRep(keyHash: key, anchorURL: "", anchorHash: ""), .unregisterDRep(keyHash: key),
                .updateDRep(keyHash: key, anchorURL: "", anchorHash: ""), .authorizeCommitteeHot(coldKey: key, hotKey: ""),
                .authorizeCommitteeHot(coldKey: "", hotKey: key), .resignCommitteeCold(coldKey: key, anchorURL: "", anchorHash: ""),
            ]
            let recipes = [
                BuildRecipe(sourceAddresses: [key]), BuildRecipe(requiredSigners: [key]), BuildRecipe(changeAddress: key),
                BuildRecipe(requiredSigners: [String(key.prefix(20)), String(key.dropFirst(20))]),
                BuildRecipe(outputs: [OutputDraft(address: key)]), BuildRecipe(outputs: [OutputDraft(address: "", assets: [asset])]),
                BuildRecipe(mints: [MintDraft(script: .reference(input: ""), assets: [asset])]),
                BuildRecipe(withdrawals: [WithdrawalDraft(stakeAddress: key, lovelace: 1)]),
                BuildRecipe(votes: [VoteDraft(voterID: key, action: "", anchorURL: "", anchorHash: "")]),
                BuildRecipe(proposals: [ProposalDraft(kind: .treasuryWithdrawal(stakeAddress: key, lovelace: 3), returnAddress: "", anchorURL: "", anchorHash: "")]),
                BuildRecipe(proposals: [ProposalDraft(kind: .info, returnAddress: key, anchorURL: "", anchorHash: "")]),
            ] + certificates.map { BuildRecipe(certificates: [CertificateItem(certificate: $0)]) }
            for (index, recipe) in recipes.enumerated() { #expect(recipe.holdsSigningKey, "\(index): \(key.prefix(8))") }
        }
    }

    @Test("Hashes, addresses and public keys in hex are kept where they belong")
    func hexValues() throws {
        let hash28 = String(repeating: "11", count: 28)
        let hash32 = String(repeating: "11", count: 32)
        let publicKey = TxDocumentCodec.hex(try Self.publicKey())
        // A pointer address is 32 bytes here, as long as a key.
        let pointer = "40" + hash28 + "010203"
        var pool = PoolRegistrationDraft()
        pool.pool = publicKey
        pool.vrfKey = hash32
        pool.metadataHash = hash32
        let recipe = BuildRecipe(
            sourceAddresses: ["00" + hash28 + hash28, "60" + hash28, pointer], fixedInputs: [hash32 + "#0"],
            outputs: [
                OutputDraft(address: "60" + hash28, assets: [AssetDraft(policyID: hash28, assetNameHex: hash32)], datum: .hash(hash32)),
                OutputDraft(address: pointer, datum: .inline("5820" + hash32)),
            ],
            requiredSigners: [hash28, hash28, hash28, hash28],
            certificates: [.registerPool(pool), .retirePool(pool: publicKey, epoch: 1), .registerDRep(keyHash: hash28, anchorURL: "", anchorHash: hash32)]
                .map { CertificateItem(certificate: $0) },
            votes: [VoteDraft(voterID: publicKey, action: hash32 + "#0", anchorURL: "", anchorHash: hash32)]
        )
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
