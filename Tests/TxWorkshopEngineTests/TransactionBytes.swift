import Foundation
import TxWorkshopCore

/// Transactions written byte by byte, for content no builder would write.
enum TransactionBytes {
    static let transactionID = "5820" + String(repeating: "ab", count: 32)
    static let address = "581d61" + String(repeating: "11", count: 28)
    static let testAddress = "581d60" + String(repeating: "11", count: 28)
    static let rewardAccount = "581de1" + String(repeating: "55", count: 28)

    static func hex(_ text: String) -> Data { try! TxDocumentCodec.bytes(fromHex: text) }

    static func text(_ text: String) -> String {
        let count = text.utf8.count
        precondition(count < 256)
        return String(format: count < 24 ? "%02x" : "78%02x", count < 24 ? 0x60 + count : count) + TxDocumentCodec.hex(Data(text.utf8))
    }

    static func output(_ lovelace: String = "1a000f4240", to address: String = address) -> String { "82" + address + lovelace }

    /// One input, `outputs`, a fee of 0.2 ada, and `extra` body entries.
    static func transaction(
        extra: [String] = [], outputs: [String] = [output()], witnesses: String = "a0", metadata: String = "f6", isValid: Bool = true
    ) -> Data {
        let body = String(format: "%02x", 0xA3 + extra.count) + "00d901028182" + transactionID + "00"
            + "01" + String(format: "%02x", 0x80 + outputs.count) + outputs.joined() + "021a00030d40" + extra.joined()
        return hex("84" + body + witnesses + (isValid ? "f5" : "f4") + metadata)
    }

    /// One proposal with a 100,000 ada deposit and `action`.
    static func proposal(_ action: String) -> String {
        "14d9010281" + "84" + "1b000000174876e800" + rewardAccount + action + anchor
    }

    static let anchor = "82" + text("https://x") + "5820" + String(repeating: "66", count: 32)

    /// Takes 10,000,000 ada from the treasury for the account of `key`.
    static func treasuryWithdrawal(to key: String) -> String {
        "8302a1581de1" + String(repeating: key, count: 28) + "1b000009184e72a000f6"
    }

    static func signature(_ byte: String) -> String {
        "a1008182" + "5820" + String(repeating: "01", count: 32) + "5840" + String(repeating: byte, count: 64)
    }
}
