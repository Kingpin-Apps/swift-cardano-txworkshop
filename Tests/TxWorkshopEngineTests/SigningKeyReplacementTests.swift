import Foundation
import SwiftCardanoCore
import SwiftNaCl
import Testing
import TxWorkshopCore

@testable import TxWorkshopEngine

/// A signing key given for a value leaves only the value it gives.
@Suite("Signing keys in the build form")
struct SigningKeyReplacementTests {
    static let secret = String(repeating: "11", count: 32)
    /// Made-up keys, put together here so no key file text is in the repository.
    static func file(_ kind: String) -> String {
        #"{"type": "\#(kind + "Signing" + "KeyShelley_ed25519")", "description": "", "cborHex": "5820\#(secret)"}"#
    }
    static let bech32 = "ed25519_sk1" + String(repeating: "q", count: 58)

    @Test("A pasted key file becomes the value it gives, at once")
    func derived() throws {
        let hash = try #require(ValueReader.withoutSigningKeys(Self.file("Payment"), kind: .keyHash, network: .preprod))
        #expect(hash.isReplaced)
        #expect(hash.text == (try ValueReader.read(.keyHash, text: Self.file("Payment"), network: .preprod).value))
        #expect(!hash.text.contains(Self.secret))
        let address = try #require(ValueReader.withoutSigningKeys(Self.file("Payment"), kind: .address, network: .preprod))
        #expect(address.text.hasPrefix("addr_test1"))
        // Among other lines, only the key goes.
        let lines = try #require(ValueReader.withoutSigningKeys("abc\n" + Self.file("Payment") + "\ndef", kind: .keyHash, network: .preprod))
        #expect(lines.text == "abc\n\(hash.text)\ndef")
    }

    @Test("A key that gives no value is removed, and the note says so")
    func removed() throws {
        for (text, kind) in [(Self.bech32, ValueKind?.some(.keyHash)), (Self.file("Payment"), nil), (Self.file("Payment"), .plutusData)] {
            let without = try #require(ValueReader.withoutSigningKeys(text, kind: kind, network: .preprod))
            #expect(without.text.isEmpty)
            #expect(!without.isReplaced)
            #expect(!without.note.contains(Self.secret))
        }
        // Nor is one read from a file, where its bytes could pass for data.
        #expect(throws: ValueReadError.self) {
            try ValueReader.read(.plutusData, file: Data(Self.file("Payment").utf8), name: "payment", network: .preprod)
        }
        #expect(ValueReader.withoutSigningKeys(String(repeating: "ab", count: 28), kind: .keyHash, network: .preprod) == nil)
    }

    static let hashKinds: [ValueKind] = [
        .address, .stakeAddress, .pool, .drep, .drepKeyHash, .committeeHotKeyHash, .committeeColdKeyHash, .keyHash, .policyID,
    ]

    @Test("Hex as long as a key is removed where no such value belongs", arguments: hashKinds)
    func hexRemoved(_ kind: ValueKind) throws {
        for key in [Self.secret, "0x" + Self.secret, "5820" + Self.secret, String(repeating: "11", count: 128), " \(Self.secret)\n"] {
            let without = try #require(ValueReader.withoutSigningKeys(key, kind: kind, network: .preprod))
            #expect(without.text.isEmpty && !without.isReplaced)
            #expect(!without.note.contains("1111"))
            #expect(throws: ValueReadError.self) { try ValueReader.read(kind, text: key, network: .preprod) }
            // While it is typed, and where any bytes are a value, it stays.
            #expect(ValueReader.withoutSigningKeys(key, kind: kind, network: .preprod, hexKeys: false) == nil)
        }
        // Among other lines, and broken over two.
        let hash = String(repeating: "ab", count: 28)
        #expect(ValueReader.withoutSigningKeys("\(hash)\n\(Self.secret)\n\(hash)", kind: kind, network: .preprod)?.text == "\(hash)\n\(hash)")
        #expect(ValueReader.withoutSigningKeys(Self.secret.prefix(30) + "\n" + Self.secret.dropFirst(30), kind: kind, network: .preprod)?.text == "")
        #expect(ValueReader.withoutSigningKeys("\(hash)\n\(hash)\n\(hash)\n\(hash)", kind: kind, network: .preprod) == nil)
    }

    @Test("Hex as long as a key is kept where a hash or other bytes belong", arguments: [
        ValueKind.vrfKeyHash, .anchorHash, .assetName, .plutusData, .transactionInput, .govActionID,
    ])
    func hexKept(_ kind: ValueKind) {
        #expect(ValueReader.withoutSigningKeys(Self.secret, kind: kind, network: .preprod) == nil)
    }

    @Test("A pool's public key in hex becomes its id, and a signing key in hex gives none")
    func poolHex() throws {
        let key = try SwiftNaCl.SigningKey(seed: Data(repeating: 0x11, count: 32)).verifyKey.bytes
        let without = try #require(ValueReader.withoutSigningKeys(key.hex, kind: .pool, network: .preprod))
        #expect(without.isReplaced && without.text.hasPrefix("pool1"))
        #expect(without.text == (try ValueReader.read(.pool, text: key.hex, network: .preprod).value))
        // Most of them: a few pass for a public key, and none is kept.
        var refused = 0
        for byte in UInt8(0)..<200 {
            let seed = ValueReader.blake2b(Data([byte]), size: 32)
            if (try? ValueReader.read(.pool, text: seed.hex, network: .preprod)) == nil { refused += 1 }
            #expect(ValueReader.withoutSigningKeys(seed.hex, kind: .pool, network: .preprod)?.text.contains(seed.hex) == false)
            let publicKey = try SwiftNaCl.SigningKey(seed: seed).verifyKey.bytes
            #expect(!SigningKeyHex.couldBeKey(publicKey.hex, allowsPublicKey: true))
        }
        #expect(refused > 170)
    }

    @Test("A key that carries its public key is removed from any field")
    func provenHex() throws {
        let seed = Data(repeating: 0x11, count: 32)
        let key = (seed + (try SwiftNaCl.SigningKey(seed: seed).verifyKey.bytes)).hex
        for kind in [ValueKind?.none, .vrfKeyHash, .plutusData, .keyHash, .assetName] {
            let without = try #require(ValueReader.withoutSigningKeys("5840" + key, kind: kind, network: .preprod, hexKeys: false))
            #expect(without.text.isEmpty && !without.isReplaced)
        }
        #expect(throws: ValueReadError.self) { try ValueReader.read(.plutusData, text: "5840" + key, network: .preprod) }
    }

    @Test("Removing signing keys takes hex keys out of hash fields and leaves other bytes")
    func hexRecipe() throws {
        let key = Self.secret
        let form = BlueprintForm(blueprint: "b", validator: "v", value: .bytes(key))
        let recipe = BuildRecipe(
            sourceAddresses: [key],
            outputs: [OutputDraft(address: key, assets: [AssetDraft(policyID: key, assetNameHex: key)], datum: .hash(key), datumForm: form)],
            changeAddress: key, requiredSigners: [key, String(repeating: "ab", count: 28)],
            certificates: [CertificateItem(certificate: .registerDRep(keyHash: key, anchorURL: "", anchorHash: key))],
            votes: [VoteDraft(voterID: key, action: "", anchorURL: "", anchorHash: key)]
        )
        #expect(recipe.holdsSigningKey)
        let cleaned = recipe.removingSigningKeys(network: .preprod)
        #expect(!cleaned.holdsSigningKey)
        #expect(cleaned.sourceAddresses.isEmpty && cleaned.changeAddress.isEmpty && cleaned.outputs[0].address.isEmpty)
        #expect(cleaned.outputs[0].assets[0].policyID.isEmpty && cleaned.votes[0].voterID.isEmpty)
        #expect(cleaned.requiredSigners == [String(repeating: "ab", count: 28)])
        // These take a hash or any bytes.
        #expect(cleaned.outputs[0].assets[0].assetNameHex == key && cleaned.outputs[0].datum == .hash(key) && cleaned.outputs[0].datumForm == form)
        #expect(cleaned.certificates[0].certificate == .registerDRep(keyHash: "", anchorURL: "", anchorHash: key))
    }

    @Test("Removing signing keys clears every field of a recipe, and keeps the rest")
    func everyField() throws {
        let key = Self.file("Payment")
        var pool = PoolRegistrationDraft()
        pool.pool = key; pool.vrfKey = key; pool.rewardAccount = key; pool.owners = [key]
        pool.margin = key; pool.metadataURL = key; pool.metadataHash = key
        pool.relays = [RelayDraft(kind: .dnsName, host: key)]
        let asset = AssetDraft(policyID: key, assetNameHex: key)
        let recipe = BuildRecipe(
            sourceAddresses: [key], utxos: [key], fixedInputs: [key], excludedInputs: [key],
            outputs: [
                OutputDraft(address: key, lovelace: 7, assets: [asset], datum: .inline(key), referenceScript: key),
                OutputDraft(address: key, datum: .hash(key)), OutputDraft(address: key, datum: .hashed(key)),
            ],
            changeAddress: key, message: key, requiredSigners: [key], mints: [MintDraft(script: .plutus(version: 3, cborHex: key), assets: [asset], redeemer: key)],
            scriptInputs: [ScriptInputDraft(input: key, script: .reference(input: key), datum: key, redeemer: key)],
            collateral: [key], referenceInputs: [key],
            certificates: [
                .registerStake(stakeAddress: key), .deregisterStake(stakeAddress: key), .registerStakeLegacy(stakeAddress: key),
                .deregisterStakeLegacy(stakeAddress: key), .delegateStake(stakeAddress: key, pool: key), .delegateVote(stakeAddress: key, drep: key),
                .delegateStakeAndVote(stakeAddress: key, pool: key, drep: key), .registerAndDelegateStake(stakeAddress: key, pool: key),
                .registerAndDelegateVote(stakeAddress: key, drep: key), .registerAndDelegateStakeAndVote(stakeAddress: key, pool: key, drep: key),
                .registerPool(pool), .retirePool(pool: key, epoch: 9), .registerDRep(keyHash: key, anchorURL: key, anchorHash: key),
                .unregisterDRep(keyHash: key), .updateDRep(keyHash: key, anchorURL: key, anchorHash: key),
                .authorizeCommitteeHot(coldKey: key, hotKey: key), .resignCommitteeCold(coldKey: key, anchorURL: key, anchorHash: key),
            ].map { CertificateItem(certificate: $0) },
            withdrawals: [WithdrawalDraft(stakeAddress: key, lovelace: 5)],
            votes: [VoteDraft(voterID: key, action: key, anchorURL: key, anchorHash: key)],
            proposals: [ProposalDraft(kind: .treasuryWithdrawal(stakeAddress: key, lovelace: 3), returnAddress: key, anchorURL: key, anchorHash: key)],
            donation: 4
        )
        #expect(recipe.holdsSigningKey)
        #expect(throws: RecipeEncodingError.signingKey) { try JSONEncoder().encode(recipe) }

        let cleaned = recipe.removingSigningKeys(network: .preprod)
        #expect(!cleaned.holdsSigningKey)
        let saved = String(decoding: try JSONEncoder().encode(cleaned), as: UTF8.self)
        #expect(!saved.contains(Self.secret))
        #expect(cleaned.outputs[0].lovelace == 7 && cleaned.donation == 4 && cleaned.certificates.count == 17)
        #expect(cleaned.changeAddress.hasPrefix("addr_test1"))
        #expect(cleaned.requiredSigners == [try ValueReader.read(.keyHash, text: key, network: .preprod).value])
    }

    @Test("A signing key in the recipe is a problem that stops the build")
    func problem() throws {
        let (_, utxo, address) = try TransactionComposerTests.setup()
        let recipe = BuildRecipe(
            utxos: [try utxo.toCBORData().hex], outputs: [OutputDraft(address: address, lovelace: 10_000_000)],
            changeAddress: address, requiredSigners: [Self.file("Payment")]
        )
        let problems = RecipeCheck.problems(recipe, network: .preprod)
        #expect(!problems.isEmpty)
        #expect(!problems.contains { $0.message.contains(Self.secret) })
        #expect(RecipeCheck.problems(recipe.removingSigningKeys(network: .preprod), network: .preprod).isEmpty)
    }
}

/// A pool.json may be someone else's: only key files beside it are read, and
/// only for the hashes they give.
@Suite("Files a pool.json names")
struct PoolJSONFileTests {
    @Test("Files outside its folder are not read, however they are named")
    func outside() throws {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("pool-\(UUID().uuidString)")
        let folder = base.appendingPathComponent("pool")
        let other = base.appendingPathComponent("other")
        for url in [folder, other] { try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true) }
        defer { try? FileManager.default.removeItem(at: base) }
        let vkey = try Self.coldKey()
        try Data(vkey.utf8).write(to: other.appendingPathComponent("cold.vkey"))
        try Data(vkey.utf8).write(to: folder.appendingPathComponent("cold.vkey"))
        try FileManager.default.createSymbolicLink(at: folder.appendingPathComponent("link.vkey"), withDestinationURL: other.appendingPathComponent("cold.vkey"))

        #expect(ValueReader.keyFile("cold.vkey", in: folder) == vkey)
        #expect(ValueReader.keyFile(folder.path + "/cold.vkey", in: folder) == vkey)
        for path in ["../other/cold.vkey", other.path + "/cold.vkey", "link.vkey", "~/cold.vkey", ".", ""] {
            #expect(ValueReader.keyFile(path, in: folder) == nil, "\(path)")
        }
        #expect(ValueReader.keyFile(folder.path + "/cold.vkey", in: nil) == nil)

        let imported = try PoolRegistrationSource.poolJSON(Data(#"{"cold_vkey": "../other/cold.vkey"}"#.utf8), folder: folder)
        #expect(imported.draft.pool.isEmpty)
        #expect(imported.notes.contains { $0.contains("../other/cold.vkey") })
    }

    @Test("A key file beside it gives its hash, and a signing key gives nothing")
    func beside() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("pool-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        try Data(try Self.coldKey().utf8).write(to: folder.appendingPathComponent("cold.vkey"))
        let signing = SigningKeyReplacementTests.file("Payment")
        for name in ["vrf", "stake"] { try Data(signing.utf8).write(to: folder.appendingPathComponent(name)) }
        let json = #"{"cold_vkey": "cold.vkey", "vrf_vkey": "vrf", "owners": [{"stake_vkey": "stake"}], "rewards_owner": {"stake_vkey": "stake"}}"#
        let draft = try PoolRegistrationSource.poolJSON(Data(json.utf8), folder: folder).draft
        #expect(draft.pool == (try ValueReader.pool(try Self.coldKey()).value))
        #expect(!draft.pool.contains("cborHex"))
        #expect(draft.vrfKey.isEmpty && draft.owners.isEmpty && draft.rewardAccount.isEmpty)
    }

    static func coldKey() throws -> String {
        #"{"type": "StakePoolVerificationKey_ed25519", "description": "", "cborHex": "5820\#(String(repeating: "22", count: 32))"}"#
    }

    @Test("A relay port that is no port is left out")
    func port() throws {
        let json = #"{"relays": [{"type": "dns", "host": "r.example", "port": 68537, "host_type": "single"}]}"#
        #expect(try PoolRegistrationSource.poolJSON(Data(json.utf8), folder: nil).draft.relays.first?.port == nil)
    }
}
