import Foundation

/// Formatting shared across the app.
public enum TWFormat {
    /// Lovelace as ada, with all six decimals: `₳ 1,234.500000`.
    public static func ada(_ lovelace: Int64) -> String {
        (lovelace < 0 ? "−" : "") + ada(lovelace.magnitude)
    }

    public static func ada(_ lovelace: UInt64) -> String {
        let fraction = String(format: "%06d", Int(lovelace % 1_000_000))
        // A no-break space, so the symbol never ends a line alone.
        return "₳\u{00A0}\((lovelace / 1_000_000).formatted()).\(fraction)"
    }

    /// Lovelace as ada, without the decimals that say nothing: `₳ 1,234.5`.
    /// For sentences; columns of amounts keep all six.
    public static func adaInText(_ lovelace: UInt64) -> String {
        var text = ada(lovelace)
        while text.hasSuffix("0") { text.removeLast() }
        if text.hasSuffix(".") { text.removeLast() }
        return text
    }

    /// The start and end of an address or id, for a sentence. Two can share
    /// both, so the whole of it must be shown near by.
    public static func shortID(_ text: String) -> String {
        text.count <= 24 ? text : "\(text.prefix(12))…\(text.suffix(8))"
    }
}
