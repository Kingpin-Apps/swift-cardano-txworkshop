import Foundation
import TxWorkshopCore

/// A validation written out for people (Markdown) or programs (JSON).
public struct ValidationReport: Sendable {
    public let transactionID: String
    public let network: CardanoNetwork?
    public let outcome: ValidationOutcome

    public init(transactionID: String, network: CardanoNetwork?, outcome: ValidationOutcome) {
        self.transactionID = transactionID
        self.network = network
        self.outcome = outcome
    }

    public func markdown() -> String {
        var lines = ["# Validation of \(transactionID)", ""]
        if let network { lines.append("Network: \(network.id)  ") }
        lines.append("Judged \(outcome.mode == .now ? "as if submitted now" : "as written"), on \(outcome.ranAt.formatted(.iso8601)).")
        func count(_ findings: [ValidationFinding], _ name: String) -> String { "\(findings.count) \(name)\(findings.count == 1 ? "" : "s")" }
        let unchecked = outcome.unchecked.isEmpty ? "" : ", \(outcome.unchecked.count) not checked"
        let verdict = switch outcome.verdict {
        case .valid: "**Valid**, with \(count(outcome.warnings, "warning"))."
        case .notFullyChecked: "**Not fully checked**: no errors found, but \(count(outcome.unchecked, "check")) could not be made. \(count(outcome.warnings, "warning"))."
        case .notValid: "**Not valid**: \(count(outcome.errors, "error")), \(count(outcome.warnings, "warning"))\(unchecked)."
        }
        lines += ["", verdict]
        for (phase, title) in [(1, "Ledger rules"), (2, "Scripts")] {
            let findings = outcome.issues.filter { $0.phase == phase }
            guard !findings.isEmpty else { continue }
            lines += ["", "## \(title)", ""]
            for finding in findings {
                lines.append("- **\(finding.isUnchecked ? "Not checked" : finding.isWarning ? "Warning" : "Error")** \(MarkdownText.code(finding.kind)) at \(MarkdownText.code(finding.fieldPath)): \(MarkdownText.inline(finding.message))")
                if let hint = finding.hint { lines.append("  - Hint: \(MarkdownText.inline(hint))") }
            }
        }
        if !outcome.redeemers.isEmpty {
            lines += ["", "## Script budgets", "", "| Redeemer | Result | Memory used / declared | Steps used / declared |", "| --- | --- | --- | --- |"]
            for redeemer in outcome.redeemers {
                func budget(_ used: Int64?, _ declared: Int64?) -> String {
                    "\(used.map(String.init) ?? "—") / \(declared.map(String.init) ?? "—")"
                }
                lines.append("| \(redeemer.tag) \(redeemer.index) | \(redeemer.isInconclusive ? "not checked" : redeemer.passed ? "passed" : "failed") | \(budget(redeemer.consumed?.memory, redeemer.declared?.memory)) | \(budget(redeemer.consumed?.steps, redeemer.declared?.steps)) |")
            }
            for redeemer in outcome.redeemers where !redeemer.logs.isEmpty || redeemer.error != nil {
                lines += ["", "### \(redeemer.tag) \(redeemer.index)", ""]
                if let error = redeemer.error { lines.append("Error: \(MarkdownText.code(error))") }
                if !redeemer.logs.isEmpty {
                    lines += [""] + MarkdownText.block(redeemer.logs)
                }
            }
        }
        return lines.joined(separator: "\n") + "\n"
    }

    private struct Export: Encodable {
        let transactionID: String
        let network: String?
        let outcome: ValidationOutcome
        let verdict: ValidationVerdict
        let isValid: Bool
    }

    public func json() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        encoder.dateEncodingStrategy = .iso8601
        return try encoder.encode(Export(transactionID: transactionID, network: network?.id, outcome: outcome, verdict: outcome.verdict, isValid: outcome.isValid))
    }
}
