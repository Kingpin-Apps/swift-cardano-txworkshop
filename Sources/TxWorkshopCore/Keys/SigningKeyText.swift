import Foundation

/// Finds signing keys in text, so none is written to a document: a document
/// is shared, and a signing key in it can be used by whoever opens it.
public enum SigningKeyText {
    /// Whether `text` holds a signing key: a cardano-cli key file's text (also
    /// quoted inside other text), a bech32 key such as `ed25519_sk1…`,
    /// `addr_xsk1…` or `xprv1…`, or hex that holds a key and its public key.
    ///
    /// A 32-byte key in hex cannot be told from a hash and is not found; see
    /// ``SigningKeyHex/couldBeKey(_:allowsPublicKey:allowsAddress:)``.
    public static func isPresent(in text: String) -> Bool {
        guard text.utf8.count >= 40 else { return false }
        return isKeyFile(text) || !bech32Keys(in: text).isEmpty || !SigningKeyHex.provenKeys(in: text).isEmpty
    }

    private static func isKeyFile(_ text: String) -> Bool {
        // As written, or quoted (`\"type\"`) inside other JSON; both keep
        // these words.
        if text.contains("SigningKey"), text.contains("cborHex") || text.contains("encrHex") { return true }
        // Escapes (`\u0053igning`) can hide the words; the parsed text can't.
        guard text.contains("\\u"), let object = try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any] else { return false }
        return (object["type"] as? String)?.contains("SigningKey") == true
            && object.keys.contains { $0 == "cborHex" || $0 == "encrHex" }
    }

    /// The bech32 signing keys in `text`.
    public static func bech32Keys(in text: String) -> [Range<String.Index>] {
        text.ranges(of: /(?:[a-z0-9_]*_x?sk|ed25519e?_sk|xprv)1[02-9ac-hj-np-z]{45,}/.ignoresCase())
    }
}

extension BuildRecipe {
    /// Whether any text in the recipe holds a signing key, or hex that could
    /// be one where only a key hash, an id or an address belongs.
    public var holdsSigningKey: Bool { Self.holdsSigningKey(self, field: "") }

    /// Fields no value as long as a key belongs in.
    private static let hashFields: Set<String> = ["drep", "keyHash", "coldKey", "hotKey", "policyID"]
    /// Fields that take an address too.
    private static let addressFields: Set<String> = [
        "sourceAddresses", "requiredSigners", "changeAddress", "address", "stakeAddress", "returnAddress", "rewardAccount", "owners",
    ]
    /// Fields that also take a pool's public cold key in hex.
    private static let poolFields: Set<String> = ["pool", "voterID"]

    /// Walks every string the recipe keeps, in fields and enum payloads, so a
    /// field added later is covered too. `field` is the name of the nearest
    /// one around `value`.
    private static func holdsSigningKey(_ value: Any, field: String) -> Bool {
        if let text = value as? String { return isSigningKey(text, field: field) }
        // A pasted key is split over lines in a list of values.
        if let lines = value as? [String] {
            return lines.contains { isSigningKey($0, field: field) } || isSigningKey(lines.joined(separator: "\n"), field: field)
        }
        return Mirror(reflecting: value).children.contains { holdsSigningKey($0.value, field: $0.label ?? field) }
    }

    private static func isSigningKey(_ text: String, field: String) -> Bool {
        if SigningKeyText.isPresent(in: text) { return true }
        if hashFields.contains(field) { return SigningKeyHex.couldBeKey(text) }
        if addressFields.contains(field) { return SigningKeyHex.couldBeKey(text, allowsAddress: true) }
        return poolFields.contains(field) && SigningKeyHex.couldBeKey(text, allowsPublicKey: true)
    }
}
