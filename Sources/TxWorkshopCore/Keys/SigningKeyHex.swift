import Foundation
import SwiftCardanoCore
import SwiftNaCl

/// Finds signing keys given as plain hex.
///
/// A key that carries its public key proves what it is, wherever it stands. A
/// 32-byte key looks like any hash, so it is found only where no value of
/// that length belongs.
public enum SigningKeyHex {
    /// The hex in `text` that is a signing key followed by its own public key:
    /// 64 bytes (a seed, then the public key) or 128 (an extended key, the
    /// public key, then the chain code), with or without its CBOR header.
    public static func provenKeys(in text: String) -> [Range<String.Index>] {
        var found: [Range<String.Index>] = []
        let bytes = text.utf8
        var start: String.Index?
        var count = 0
        func close(at end: String.Index) {
            if let start, [128, 132, 256, 260].contains(count), isProven(text[start..<end]) { found.append(start..<end) }
        }
        for index in bytes.indices {
            switch bytes[index] {
            case 0x30...0x39, 0x41...0x46, 0x61...0x66:
                if start == nil { start = index }
                count += 1
            default:
                close(at: index)
                start = nil
                count = 0
            }
        }
        close(at: text.endIndex)
        return found
    }

    /// Whether `text`, given where a key hash, an id or an address belongs, is
    /// hex as long as a key. No such value has that length, so it is a signing
    /// key or a public key, and which can't be told.
    ///
    /// Pass `allowsPublicKey` where a public key is a value: hex that is a
    /// point on the curve, as every public key is, is then not a signing key.
    /// About one signing key in sixteen passes for one. Pass `allowsAddress`
    /// where an address is a value: a pointer or Byron address can be as long
    /// as a key, and one signing key in several hundred reads as one.
    public static func couldBeKey(_ text: String, allowsPublicKey: Bool = false, allowsAddress: Bool = false) -> Bool {
        guard text.utf8.count <= 1024, let bytes = try? TxDocumentCodec.bytes(fromHex: text) else { return false }
        let key = withoutHeader(bytes)
        guard [32, 64, 96, 128].contains(key.count) else { return false }
        if allowsAddress, (try? Address(from: .bytes(bytes))) != nil { return false }
        if allowsPublicKey, key.count == bytes.count, key.count <= 64,
            (try? Sodium().cryptoCore.ed25519IsValidPoint(Data(key.prefix(32)))) == true {
            return false
        }
        return true
    }

    private static func isProven(_ hex: Substring) -> Bool {
        guard let bytes = try? TxDocumentCodec.bytes(fromHex: String(hex)) else { return false }
        let key = [UInt8](withoutHeader(bytes))
        switch key.count {
        case 64:
            return (try? SwiftNaCl.SigningKey(seed: Data(key[..<32])).verifyKey.bytes) == Data(key[32...])
        case 128:
            return (try? Sodium().cryptoScalarmult.ed25519BaseNoclamp(n: Data(key[..<32]))) == Data(key[64..<96])
        default:
            return false
        }
    }

    /// The bytes inside a CBOR byte string that is all of `bytes`; otherwise
    /// `bytes`.
    private static func withoutHeader(_ bytes: Data) -> Data {
        let all = [UInt8](bytes)
        guard all.count > 2, all[0] == 0x58, Int(all[1]) == all.count - 2 else { return bytes }
        return Data(all[2...])
    }
}
