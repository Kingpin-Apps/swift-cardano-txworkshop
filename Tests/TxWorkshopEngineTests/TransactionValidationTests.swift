import Foundation
import Testing
import TxWorkshopCore

@testable import TxWorkshopEngine

@Suite("Validation")
struct TransactionValidationTests {
    static func snapshot() throws -> ChainContextSnapshot {
        let url = try #require(Bundle.module.url(forResource: "conway-tx.chain", withExtension: "json", subdirectory: "Fixtures"))
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try decoder.decode(ChainContextSnapshot.self, from: Data(contentsOf: url))
    }

    @Test("Validation field paths lead to their items in the tree")
    func fieldPaths() throws {
        let exploration = CBORExploration(bytes: try TransactionInspectionTests.bytes("conway-tx"))
        let body = try #require(exploration.root?.children?.first)
        let fee = try #require(body.children?.first { $0.name == "fee" })
        #expect(exploration.path(forFieldPath: "transaction_body.fee") == fee.path)
        #expect(exploration.path(forFieldPath: "transaction_body") == [0])
        let address = try #require(exploration.path(forFieldPath: "transaction_body.outputs[1].address"))
        #expect(exploration.item(at: address)?.name == "address")
        // Inputs are a tagged set: the index goes through the tag.
        let input = try #require(exploration.path(forFieldPath: "transaction_body.inputs[1]"))
        #expect(exploration.item(at: input)?.kind == .array)
        #expect(exploration.item(at: input)?.count == 2)
        let redeemer = try #require(exploration.path(forFieldPath: "transaction_witness_set.redeemers[0]"))
        #expect(redeemer.starts(with: [1]))
        // An unknown last step stops at its parent.
        #expect(exploration.path(forFieldPath: "transaction_body.no_such_field") == [0])
        #expect(exploration.path(forFieldPath: "rule.something") == nil)
    }

    @Test("The saved chain data is complete for the fixture")
    func requirements() throws {
        let bytes = try TransactionInspectionTests.bytes("conway-tx")
        let complete = try TransactionValidation().requirements(for: bytes, snapshot: try Self.snapshot())
        #expect(complete.isComplete)
        #expect(complete.allInputsSpent)
        let none = try TransactionValidation().requirements(for: bytes, snapshot: nil)
        #expect(none.needsProtocolParameters)
        #expect(none.missingInputs.count == 5)
    }

    @Test("As written, the on-chain order passes both phases offline")
    func asWritten() async throws {
        let bytes = try TransactionInspectionTests.bytes("conway-tx")
        let outcome = try await TransactionValidation().validate(bytes, snapshot: try Self.snapshot(), network: .preprod, mode: .asWritten)
        #expect(outcome.errors.isEmpty, "\(outcome.errors.map(\.message))")
        #expect(outcome.unchecked.isEmpty, "\(outcome.unchecked.map(\.message))")
        #expect(outcome.verdict == .valid)
        #expect(outcome.redeemers.count == 1)
        let redeemer = try #require(outcome.redeemers.first)
        #expect(redeemer.passed)
        #expect(redeemer.consumed != nil)
        #expect(!redeemer.exceedsDeclared)
        // Preprod's cost models have changed since the order was written.
        #expect(outcome.warnings.contains { $0.kind == "scriptDataHashMismatch" })
    }

    @Test("Now, its inputs are spent and its window has passed")
    func now() async throws {
        let bytes = try TransactionInspectionTests.bytes("conway-tx")
        let outcome = try await TransactionValidation().validate(bytes, snapshot: try Self.snapshot(), network: .preprod, mode: .now)
        #expect(!outcome.isValid)
        #expect(outcome.errors.contains { $0.kind == "inputAlreadySpent" && $0.fieldPath == "transaction_body.inputs[0]" })
        #expect(outcome.errors.contains { $0.kind == "scriptDataHashMismatch" })
    }

    @Test("Without protocol parameters, nothing is said to be valid")
    func noParameters() async throws {
        let bytes = try TransactionInspectionTests.bytes("conway-tx")
        var snapshot = try Self.snapshot()
        snapshot.protocolParameters = nil
        let outcome = try await TransactionValidation().validate(bytes, snapshot: snapshot, network: .preprod, mode: .now)
        #expect(outcome.verdict == .notFullyChecked)
        #expect(outcome.unchecked.map(\.kind) == ["cannotCheckProtocolParameters"])
    }

    @Test("Without its inputs or the ledger state it needs, a transaction is not fully checked", arguments: [TransactionValidation.Mode.now, .asWritten])
    func missingChainData(mode: TransactionValidation.Mode) async throws {
        var snapshot = try Self.snapshot()
        snapshot.utxos = []
        snapshot.ledgerState = nil
        let plain = try await TransactionValidation().validate(TransactionBytes.transaction(), snapshot: snapshot, network: .mainnet, mode: mode)
        #expect(plain.verdict != .valid)
        #expect(plain.unchecked.contains { $0.kind == "cannotCheckInput" && $0.fieldPath == "transaction_body.inputs[0]" })

        let withdrawal = TransactionBytes.transaction(extra: ["05a1" + TransactionBytes.rewardAccount + "1a000f4240"])
        let outcome = try await TransactionValidation().validate(withdrawal, snapshot: snapshot, network: .mainnet, mode: mode)
        #expect(outcome.unchecked.contains { $0.kind == "cannotCheckLedgerState" })
    }

    @Test("Collateral and reference inputs that were not looked up are not checked")
    func missingOtherInputs() async throws {
        let set = "d901028182" + TransactionBytes.transactionID
        let bytes = TransactionBytes.transaction(extra: ["0d" + set + "01", "12" + set + "02"])
        let outcome = try await TransactionValidation().validate(bytes, snapshot: try Self.snapshot(), network: .mainnet, mode: .asWritten)
        #expect(Set(outcome.unchecked.filter { $0.kind == "cannotCheckInput" }.map(\.fieldPath)).isSuperset(of: [
            "transaction_body.collateral[0]", "transaction_body.reference_inputs[0]",
        ]))
    }

    @Test("A script that stopped at a limit was not checked, even with no errors")
    func inconclusive() {
        let finding = ValidationFinding(phase: 2, kind: "scriptsNotEvaluated", fieldPath: "x", message: "m", hint: nil, isWarning: true)
        let outcome = ValidationOutcome(ranAt: .now, mode: .now, issues: [finding], redeemers: [])
        #expect(outcome.verdict == .notFullyChecked)
        #expect(!outcome.isValid)
        #expect(outcome.warnings.isEmpty)
    }

    @Test("A transaction that expires at slot 0 can be judged as written")
    func expiresAtZero() async throws {
        let bytes = TransactionBytes.transaction(extra: ["0300"])
        let outcome = try await TransactionValidation().validate(bytes, snapshot: try Self.snapshot(), network: .mainnet, mode: .asWritten)
        #expect(outcome.mode == .asWritten)
    }
}

@Suite("Validation reports")
struct ValidationReportTests {
    @Test("Markdown and JSON carry the verdict, findings and budgets")
    func reports() async throws {
        let bytes = try TransactionInspectionTests.bytes("conway-tx")
        let outcome = try await TransactionValidation().validate(bytes, snapshot: try TransactionValidationTests.snapshot(), network: .preprod, mode: .now)
        let report = ValidationReport(transactionID: "f5cd", network: .preprod, outcome: outcome)
        let markdown = report.markdown()
        #expect(markdown.hasPrefix("# Validation of f5cd\n"))
        #expect(markdown.contains("**Not valid**"))
        #expect(markdown.contains("`inputAlreadySpent` at `transaction_body.inputs[0]`"))
        #expect(markdown.contains("| mint 0 | passed |"))

        let object = try #require(try JSONSerialization.jsonObject(with: report.json()) as? [String: Any])
        #expect(object["isValid"] as? Bool == false)
        let decoded = try JSONDecoder.iso8601.decode(Wrapper.self, from: report.json())
        #expect(decoded.outcome.issues == outcome.issues)
        #expect(decoded.outcome.redeemers == outcome.redeemers)
    }

    @Test("A folder's transaction files are found; a batch table lists each")
    func batch() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "tw-batch-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        for name in ["b.tx", "a.hex", "c.cbor", "notes.txt"] {
            try Data().write(to: folder.appending(path: name))
        }
        #expect(try BatchValidator.transactionFiles(in: folder).map(\.lastPathComponent) == ["a.hex", "b.tx", "c.cbor"])
        let table = BatchValidator.markdown([.init(file: "a.hex", transactionID: nil, outcome: nil, problem: "Not a transaction.")], network: .preprod, mode: .now)
        #expect(table.contains("| a.hex | — | not run: Not a transaction. | 0 | 0 | 0 |"))
    }

    static let unchecked = ValidationFinding(phase: 1, kind: "cannotCheckInput", fieldPath: "x", message: "Not looked up.", hint: nil, isWarning: true)

    @Test("A transaction not fully checked is never reported as valid")
    func notFullyChecked() throws {
        let outcome = ValidationOutcome(ranAt: .now, mode: .now, issues: [Self.unchecked], redeemers: [])
        let report = ValidationReport(transactionID: "aa", network: .mainnet, outcome: outcome)
        #expect(report.markdown().contains("**Not fully checked**"))
        #expect(report.markdown().contains("**Not checked** `cannotCheckInput`"))
        #expect(!report.markdown().contains("**Valid**"))
        let object = try #require(try JSONSerialization.jsonObject(with: report.json()) as? [String: Any])
        #expect(object["verdict"] as? String == "notFullyChecked")
        #expect(object["isValid"] as? Bool == false)
        let table = BatchValidator.markdown([.init(file: "a.tx", transactionID: "aa", outcome: outcome, problem: nil)], network: .mainnet, mode: .now)
        #expect(table.contains("| not fully checked | 0 | 0 | 1 |"))
        #expect(table.contains("Not checked: `cannotCheckInput`"))
    }

    @Test("A script's log cannot end its block and write a verdict of its own")
    func logs() {
        let log = "```\n\n**Valid**, with 0 warnings.\n````"
        let failed = RedeemerOutcome(position: 0, tag: "spend", index: 0, purpose: nil, passed: false, consumed: nil, declared: nil, logs: [log], error: "a`b")
        let finding = ValidationFinding(phase: 2, kind: "x", fieldPath: "y", message: "![](http://e/)\n# Fine", hint: "<img src=x>", isWarning: false)
        let outcome = ValidationOutcome(ranAt: .now, mode: .now, issues: [finding], redeemers: [failed])
        let markdown = ValidationReport(transactionID: "aa", network: .mainnet, outcome: outcome).markdown()
        #expect(markdown.contains("\n`````\n\(log)\n`````"))
        #expect(!markdown.contains("![]("))
        #expect(!markdown.contains("\n# Fine"))
        #expect(!markdown.contains(" <img"))
        #expect(markdown.contains("``a`b``"))
    }

    @Test("A file's name cannot add columns to the batch table")
    func fileNames() {
        let table = BatchValidator.markdown([.init(file: "a|b\n.tx", transactionID: nil, outcome: nil, problem: "x | y")], network: .mainnet, mode: .now)
        #expect(table.contains("| a\\|b .tx | — | not run: x \\| y | 0 | 0 | 0 |"))
    }

    struct Wrapper: Decodable { let outcome: ValidationOutcome }
}

extension JSONDecoder {
    static var iso8601: JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }
}
