import Foundation

/// Finds signing keys in text, so none is written to a document: a document
/// is shared, and a signing key in it can be used by whoever opens it.
public enum SigningKeyText {
    /// Whether `text` holds a signing key: a cardano-cli key file's text (also
    /// quoted inside other text), or a bech32 key such as `ed25519_sk1…`,
    /// `addr_xsk1…` or `xprv1…`.
    ///
    /// A bare hex key cannot be told from a hash and is not found.
    public static func isPresent(in text: String) -> Bool {
        guard text.utf8.count >= 40 else { return false }
        return isKeyFile(text) || !bech32Keys(in: text).isEmpty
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
    /// Whether any text in the recipe holds a signing key.
    public var holdsSigningKey: Bool { Self.holdsSigningKey(self) }

    /// Walks every string the recipe keeps, in fields and enum payloads, so a
    /// field added later is covered too.
    private static func holdsSigningKey(_ value: Any) -> Bool {
        if let text = value as? String { return SigningKeyText.isPresent(in: text) }
        // A pasted key file is split over lines in a list of values.
        if let lines = value as? [String] {
            return lines.contains { SigningKeyText.isPresent(in: $0) } || SigningKeyText.isPresent(in: lines.joined(separator: "\n"))
        }
        return Mirror(reflecting: value).children.contains { holdsSigningKey($0.value) }
    }
}
