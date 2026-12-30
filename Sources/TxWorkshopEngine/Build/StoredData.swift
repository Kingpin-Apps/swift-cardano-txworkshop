import Foundation
import SwiftCardanoCore
import TxWorkshopCore

/// How a build recipe keeps Plutus data as text.
///
/// Digits alone can be read two ways: `16` is the number 16, and it is also
/// CBOR for the number 22. So the app never stores digits alone: CBOR that
/// happens to be all digits is kept with a `0x` prefix, and a typed number as
/// `{"int": 16}`. Every version of the app reads both forms the same way.
/// Recipes saved before this may hold digits alone; ``ambiguous(_:)`` finds
/// those, so the person can say which was meant.
extension ValueReader {
    /// Plutus data text that can be read two ways.
    public struct AmbiguousData: Sendable, Equatable {
        /// The digits, read as a number.
        public let number: String
        /// What the CBOR reading holds, in detailed-schema JSON.
        public let meaning: String
        /// The text to store when the number was meant.
        public let asNumber: String
        /// The text to store when the CBOR was meant.
        public let asCBOR: String
    }

    /// Both readings of `text` when it is digits alone, is CBOR for Plutus
    /// data too, and the two differ; otherwise `nil`.
    public static func ambiguous(_ text: String) -> AmbiguousData? {
        let digits = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard isDigits(digits), let number = Int(digits), let bytes = hexBytes(digits),
            let data = try? PlutusData.fromCBOR(data: bytes)
        else { return nil }
        if let integer = try? PlutusData.fromJSON(#"{"int": \#(number)}"#), integer == data { return nil }
        let meaning = (try? data.toJSON()).map { $0.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }.joined(separator: " ") }
        return AmbiguousData(
            number: String(number), meaning: meaning ?? "0x" + digits, asNumber: #"{"int": \#(number)}"#, asCBOR: "0x" + digits
        )
    }

    /// CBOR hex as a recipe keeps it.
    public static func stored(cborHex hex: String) -> String {
        isDigits(hex) && Int(hex) != nil ? "0x" + hex : hex
    }

    /// Typed Plutus data as a recipe keeps it: digits alone are a number, and
    /// anything else already reads one way.
    public static func stored(typed text: String) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard isDigits(trimmed), let number = Int(trimmed) else { return text }
        return #"{"int": \#(number)}"#
    }

    /// The text to show for editing `stored`: a number as its digits.
    public static func typed(stored text: String) -> String {
        guard text.hasPrefix(#"{"int": "#), text.hasSuffix("}") else { return text }
        let digits = String(text.dropFirst(8).dropLast())
        return stored(typed: digits) == text ? digits : text
    }

    /// Plutus data a recipe holds. Digits alone that read two ways are
    /// refused, never guessed at.
    static func storedPlutusData(_ text: String) throws -> ReadValue {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if let both = ambiguous(trimmed) {
            throw ValueReadError("\(trimmed) can be read as the number \(both.number), or as CBOR for \(both.meaning). Choose which one it is.")
        }
        return try plutusData(trimmed)
    }

    private static func isDigits(_ text: String) -> Bool {
        !text.isEmpty && text.utf8.allSatisfy { (0x30...0x39).contains($0) }
    }
}

extension BuildRecipe {
    /// The recipe with digits-only data resolved where its blueprint form
    /// says which reading was stored: a form always stores CBOR.
    func resolvingDataWithForms() -> BuildRecipe {
        var recipe = self
        func resolved(_ text: String, _ form: BlueprintForm?, _ role: BlueprintRole) -> String {
            guard let form, let both = ValueReader.ambiguous(text), let cbor = BlueprintCatalog.cborHex(form, role: role, in: blueprints),
                cbor == both.asCBOR
            else { return text }
            return cbor
        }
        for index in recipe.outputs.indices {
            let form = recipe.outputs[index].datumForm
            switch recipe.outputs[index].datum {
            case .inline(let text): recipe.outputs[index].datum = .inline(resolved(text, form, .datum))
            case .hashed(let text): recipe.outputs[index].datum = .hashed(resolved(text, form, .datum))
            case .none, .hash: break
            }
        }
        for index in recipe.mints.indices {
            recipe.mints[index].redeemer = resolved(recipe.mints[index].redeemer, recipe.mints[index].redeemerForm, .redeemer)
        }
        for index in recipe.scriptInputs.indices {
            let input = recipe.scriptInputs[index]
            recipe.scriptInputs[index].datum = resolved(input.datum, input.datumForm, .datum)
            recipe.scriptInputs[index].redeemer = resolved(input.redeemer, input.redeemerForm, .redeemer)
        }
        return recipe
    }
}

extension BlueprintCatalog {
    /// The CBOR hex a form stands for, as a recipe keeps it; `nil` when the
    /// form is incomplete or its blueprint is gone.
    public static func cborHex(_ form: BlueprintForm, role: BlueprintRole, in stored: [StoredBlueprint]) -> String? {
        guard let choice = choice(for: form, in: stored), let argument = role.argument(of: choice.validator) else { return nil }
        return try? choice.blueprint.cborHex(form.value, as: argument.schema, path: role.path)
    }

    /// Whether the data a recipe holds is what its form shows. Two encodings
    /// of the same value agree.
    public static func agrees(_ form: BlueprintForm, with text: String, role: BlueprintRole, in stored: [StoredBlueprint]) -> Bool {
        guard let choice = choice(for: form, in: stored), let argument = role.argument(of: choice.validator),
            let shown = cborHex(form, role: role, in: stored)
        else { return false }
        // Saved before digits were marked as CBOR; a form always stores CBOR.
        if let both = ValueReader.ambiguous(text), both.asCBOR == shown { return true }
        guard let held = try? ValueReader.storedPlutusData(text).value
        else { return false }
        if shown == held { return true }
        func value(_ hex: String) -> BlueprintValue? { try? choice.blueprint.decode(cborHex: hex, as: argument.schema, path: role.path) }
        guard let first = value(shown), let second = value(held) else { return false }
        return first == second
    }

    /// Whether the script a recipe holds is the validator with the parameters
    /// its form shows.
    public static func agrees(_ parameters: BlueprintParameters, with script: ScriptDraft, in stored: [StoredBlueprint]) -> Bool {
        guard case .plutus(let version, _) = script, let hash = scriptHash(script), let choice = choice(for: parameters, in: stored),
            let applied = try? choice.blueprint.apply(parameters.values, to: choice.validator)
        else { return false }
        return applied.hash == hash && applied.plutusVersion == version
    }
}
