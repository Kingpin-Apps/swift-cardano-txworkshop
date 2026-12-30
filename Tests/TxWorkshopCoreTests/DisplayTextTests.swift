import Foundation
import Testing

@testable import TxWorkshopCore

@Suite("Shown text")
struct DisplayTextTests {
    @Test("Hidden characters are written out", arguments: [
        ("a\u{202E}b", #"a\u{202E}b"#), ("a\u{2067}b", #"a\u{2067}b"#), ("a\u{200B}b", #"a\u{200B}b"#), ("a\u{0000}b", #"a\u{0}b"#),
        ("a\nb", #"a\u{A}b"#), ("a\u{2028}b", #"a\u{2028}b"#), ("US\u{200D}DC", #"US\u{200D}DC"#), ("\u{E0041}", #"\u{E0041}"#),
    ])
    func hidden(text: String, shown: String) {
        #expect(DisplayText.visible(text) == shown)
    }

    @Test("Ordinary text is left as it is", arguments: ["Women’s café", "日本語", "مرحبا", "👩‍👩‍👧 ❤️", "tab"])
    func ordinary(_ text: String) {
        #expect(DisplayText.visible(text) == text)
    }

    @Test("Text with lines of its own keeps them")
    func lines() {
        #expect(DisplayText.visible("a\n\tb\u{202E}", keepsLineBreaks: true) == "a\n\tb\\u{202E}")
    }

    @Test("Hex is digits only: signs and other scripts' digits are refused", arguments: ["+f+a", "-1", "0x+1", "１２", "0g", "abc", ""])
    func strictHex(_ text: String) {
        #expect(throws: TxDocumentError.self) { try TxDocumentCodec.bytes(fromHex: text) }
    }

    @Test("Hex reads in either case, with spaces and a prefix")
    func hex() throws {
        #expect(try TxDocumentCodec.bytes(fromHex: "0xAb 0F\n") == Data([0xAB, 0x0F]))
    }

    @Test("A saved validation passed only when everything was checked")
    func validationRecord() throws {
        func passed(_ verdict: ValidationVerdict?) -> Bool { ValidationRecord(ranAt: .now, errorCount: 0, warningCount: 0, verdict: verdict).passed }
        #expect(passed(.valid))
        #expect(!passed(.notFullyChecked))
        // Saved before verdicts were: nothing says all of it was checked.
        #expect(!passed(nil))
    }
}
