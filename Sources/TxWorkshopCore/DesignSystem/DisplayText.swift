import Foundation

/// Text from a transaction, a registry or a script, made safe to show. Such
/// text can hide characters, or reverse the order the rest is read in, to pass
/// for something else.
public enum DisplayText {
    /// `text` with every control, bidirectional and invisible character
    /// written out as `\u{202E}`. Line breaks and tabs are kept only when
    /// `keepsLineBreaks` is set, for text that has lines of its own.
    public static func visible(_ text: String, keepsLineBreaks: Bool = false) -> String {
        guard text.unicodeScalars.contains(where: isHidden) else { return text }
        var shown = String.UnicodeScalarView()
        var previous: Unicode.Scalar?
        for scalar in text.unicodeScalars {
            let isKept = !isHidden(scalar)
                || (keepsLineBreaks && (scalar == "\n" || scalar == "\t"))
                || (isEmojiJoiner(scalar) && previous.map(isEmoji) == true)
            if isKept {
                shown.append(scalar)
            } else {
                shown.append(contentsOf: "\\u{\(String(scalar.value, radix: 16, uppercase: true))}".unicodeScalars)
            }
            previous = scalar
        }
        return String(shown)
    }

    /// Whether `scalar` leaves no mark of its own where it stands, or changes
    /// how the text around it reads.
    public static func isHidden(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.properties.generalCategory {
        case .control, .format, .lineSeparator, .paragraphSeparator, .surrogate, .privateUse, .unassigned: true
        // U+2800 is a braille cell with no dots.
        default: scalar.properties.isDefaultIgnorableCodePoint || scalar == "\u{2800}"
        }
    }

    /// The zero-width joiner and the emoji variation selector, which emoji are
    /// written with.
    private static func isEmojiJoiner(_ scalar: Unicode.Scalar) -> Bool {
        scalar == "\u{200D}" || scalar == "\u{FE0F}"
    }

    private static func isEmoji(_ scalar: Unicode.Scalar) -> Bool {
        // Digits, `#` and `*` count as emoji too, being the base of keycaps.
        (scalar.properties.isEmoji && scalar.value > 0x7F) || scalar == "\u{FE0F}"
    }
}
