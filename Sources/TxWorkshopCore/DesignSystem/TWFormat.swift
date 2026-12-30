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
}
