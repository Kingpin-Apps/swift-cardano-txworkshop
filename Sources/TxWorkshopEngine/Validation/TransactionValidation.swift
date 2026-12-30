import Foundation
import SwiftCardanoCore
import SwiftCardanoTxValidator
import SwiftCardanoUPLC
import TxWorkshopCore

/// Validates a transaction from the chain data a document keeps, with no
/// connection: phase 1 through the validator's ledger rules, phase 2 by
/// running each script.
public struct TransactionValidation: Sendable {
    public init() {}

    /// The moment the transaction is judged at.
    public enum Mode: String, Sendable, Codable, CaseIterable {
        /// As if submitted now: at the tip the data was fetched at, with its
        /// inputs as spent as they were then.
        case now
        /// As the ledger saw it when it was written: inputs unspent, at a slot
        /// inside its validity window. For transactions already on chain.
        case asWritten
    }

    /// What the snapshot lacks for a full validation.
    public struct Requirements: Sendable, Equatable {
        public let needsProtocolParameters: Bool
        /// Inputs, as `<transaction id>#<index>`, the snapshot has no UTxO for.
        public let missingInputs: [String]
        /// Whether every input the snapshot knows is spent: the transaction
        /// is likely on chain already.
        public let allInputsSpent: Bool

        public var isComplete: Bool { !needsProtocolParameters && missingInputs.isEmpty }
    }

    public func requirements(for bytes: Data, snapshot: ChainContextSnapshot?) throws -> Requirements {
        let transaction = try Self.decode(bytes)
        let needed = TxValidator().necessaryData(transaction: transaction).inputs.map { "\($0.transactionId)#\($0.index)" }
        let known = Set(Self.utxos(snapshot).map { InputResolver.id($0.input) })
        let spent = Set(snapshot?.spentInputs ?? [])
        let spending = transaction.transactionBody.inputs.asArray.map(InputResolver.id)
        return Requirements(
            needsProtocolParameters: Self.protocolParameters(snapshot) == nil,
            missingInputs: needed.filter { !known.contains($0) },
            allInputsSpent: !spending.isEmpty && spending.allSatisfy(spent.contains)
        )
    }

    /// Runs both phases. Phase 2 runs only when the transaction has
    /// redeemers. What the snapshot lacks is reported as not checked, so an
    /// incomplete one never gives a valid verdict.
    @concurrent
    public func validate(
        _ bytes: Data, snapshot: ChainContextSnapshot, network: CardanoNetwork?, mode: Mode
    ) async throws -> ValidationOutcome {
        let transaction = try Self.decode(bytes)
        guard let parameters = Self.protocolParameters(snapshot) else {
            return ValidationOutcome(ranAt: .now, mode: mode, issues: [UncheckedRules.finding(
                "cannotCheckProtocolParameters", "transaction_body", "The chain data has no protocol parameters that can be read, so nothing was checked.",
                hint: "Fetch chain data, or paste the protocol parameters."
            )], redeemers: [])
        }
        // Only the UTxOs this transaction spends, references or puts up as
        // collateral: a snapshot may hold others.
        let needed = Set(TxValidator().necessaryData(transaction: transaction).inputs.map { "\($0.transactionId)#\($0.index)" })
        let utxos = Self.utxos(snapshot).filter { needed.contains(InputResolver.id($0.input)) }
        let ledger = LedgerState.decode(snapshot.ledgerState)
        let body = transaction.transactionBody

        let slot: UInt64? = switch mode {
        case .now: snapshot.tipSlot
        case .asWritten: body.validityStart.map { UInt64($0) } ?? body.ttl.map { UInt64($0 > 0 ? $0 - 1 : 0) } ?? snapshot.tipSlot
        }
        let spent: [TransactionInput] = mode == .asWritten ? [] : (snapshot.spentInputs ?? []).compactMap(Self.input)
        // As written, an input no longer on chain is most likely spent by this
        // very transaction, which says nothing against it.
        let absent = mode == .asWritten ? [] : (ledger.missingInputs ?? []).filter(needed.contains).compactMap(Self.input)
        let context = ValidationContext(
            resolvedInputs: utxos,
            spentInputRefs: spent,
            currentSlot: slot,
            network: network.map { $0 == .mainnet ? .mainnet : .testnet },
            accountContexts: ledger.accountContexts,
            poolContexts: ledger.poolContexts,
            drepContexts: ledger.drepContexts,
            govActionContexts: ledger.govActionContexts,
            lastEnactedGovAction: ledger.lastEnactedGovAction,
            currentCommitteeMembers: ledger.currentCommitteeMembers,
            potentialCommitteeMembers: ledger.potentialCommitteeMembers,
            treasuryValue: ledger.treasuryValue,
            currentEpoch: ledger.currentEpoch,
            era: ledger.era.flatMap(Era.init(rawValue:)).map { transaction.possibleEras.clamp($0) },
            lookupFailures: ledger.lookupFailures ?? [],
            missingInputRefs: absent,
            guardrailsScript: ledger.guardrailsScript,
            vrfKeysInUse: ledger.vrfKeysInUse,
            forecast: Self.forecast(network)
        )
        let unchecked = UncheckedRules(transaction: transaction, context: context, mode: mode, knowsSpentInputs: snapshot.spentInputs != nil)
        let phase1 = try await TxValidator().validatePhase1(transaction: transaction, protocolParams: parameters, context: context)
        let view = phase1.transactionView
        // The validator takes an input that was not looked up for one that does
        // not exist, once it was given any.
        let unknown = Set(unchecked.unknownInputs.map(\.path))
        var issues = phase1.phase1Result.allIssues.map { ValidationFinding($0, phase: 1) }
            .filter { $0.kind != "badInput" || !unknown.contains($0.fieldPath) }
        issues += unchecked.findings
        if mode == .asWritten {
            issues = issues.map(Self.asWritten)
        }

        var redeemers: [RedeemerOutcome] = []
        if transaction.transactionWitnessSet.redeemers != nil {
            // Scripts see what is spent and referred to, not the collateral.
            let visible = Set((body.inputs.asArray + (body.referenceInputs?.asList ?? [])).map(InputResolver.id))
            let run = try await PhaseTwoRun.evaluate(
                transaction: transaction, utxos: utxos.filter { visible.contains(InputResolver.id($0.input)) }, parameters: parameters, network: network, view: view
            )
            redeemers = run.redeemers
            issues += run.findings
        }
        return ValidationOutcome(ranAt: .now, mode: mode, issues: issues, redeemers: redeemers)
    }

    /// A witness the size of a real one: a 32-byte key and a 64-byte signature.
    static func placeholderWitness(_ index: UInt8) throws -> VerificationKeyWitness {
        VerificationKeyWitness(
            vkey: .verificationKey(try VerificationKey(payload: Data(repeating: index, count: 32))),
            signature: Data(repeating: index, count: 64)
        )
    }

    /// The script data hash covers the cost models, and only today's
    /// protocol parameters can be fetched: judged as written, a transaction
    /// from before a cost model change no longer matches. That is expected,
    /// so it is a warning here.
    static func asWritten(_ finding: ValidationFinding) -> ValidationFinding {
        guard finding.kind == "scriptDataHashMismatch", !finding.isWarning else { return finding }
        return ValidationFinding(
            phase: finding.phase, kind: finding.kind, fieldPath: finding.fieldPath,
            message: finding.message + " Judged as written, this is expected if the cost models have changed since: the check uses today's protocol parameters.",
            hint: finding.hint, isWarning: true
        )
    }

    static func decode(_ bytes: Data) throws -> Transaction {
        do {
            return try Transaction.fromCBOR(data: bytes)
        } catch {
            throw InspectionError.malformed(String(describing: error))
        }
    }

    static func utxos(_ snapshot: ChainContextSnapshot?) -> [UTxO] {
        (snapshot?.utxos ?? []).compactMap { hex in
            (try? TxDocumentCodec.bytes(fromHex: hex)).flatMap { try? UTxO.fromCBOR(data: $0) }
        }
    }

    static func protocolParameters(_ snapshot: ChainContextSnapshot?) -> ProtocolParameters? {
        snapshot?.protocolParameters.flatMap { try? JSONDecoder().decode(ProtocolParameters.self, from: $0) }
    }

    /// How far ahead the ledger knows when a slot happens, on the networks
    /// whose epochs are known.
    static func forecast(_ network: CardanoNetwork?) -> ForecastParameters? {
        switch network {
        case .mainnet: .mainnet
        case .preprod: .preprod
        case .preview: .preview
        default: nil
        }
    }

    static func input(_ id: String) -> TransactionInput? {
        let parts = id.split(separator: "#")
        guard parts.count == 2, let index = UInt16(parts[1]) else { return nil }
        return try? TransactionInput(from: String(parts[0]), index: index)
    }
}

public enum ValidationRunError: Error, Sendable, Equatable, CustomStringConvertible {
    case noProtocolParameters

    public var description: String {
        switch self {
        case .noProtocolParameters: "Validation needs the protocol parameters: fetch chain data, or paste them."
        }
    }
}

/// The verdict of one validation run.
public struct ValidationOutcome: Sendable, Equatable, Codable {
    public let ranAt: Date
    public let mode: TransactionValidation.Mode
    public let issues: [ValidationFinding]
    public let redeemers: [RedeemerOutcome]

    public var errors: [ValidationFinding] { issues.filter { !$0.isWarning } }
    /// What was left unchecked, for want of chain data or at a limit.
    public var unchecked: [ValidationFinding] { issues.filter(\.isUnchecked) }
    /// Advice about what was checked.
    public var warnings: [ValidationFinding] { issues.filter { $0.isWarning && !$0.isUnchecked } }

    public var verdict: ValidationVerdict {
        if !errors.isEmpty { return .notValid }
        return unchecked.isEmpty ? .valid : .notFullyChecked
    }

    /// Whether everything was checked and no error was found.
    public var isValid: Bool { verdict == .valid }
}

/// One thing validation found.
public struct ValidationFinding: Sendable, Equatable, Identifiable, Codable {
    /// 1 for the ledger rules, 2 for scripts.
    public let phase: Int
    /// The validator's name for it, e.g. `feeTooSmall`.
    public let kind: String
    /// Where in the transaction, as the validator writes it:
    /// `transaction_body.outputs[1].address`.
    public let fieldPath: String
    public let message: String
    public let hint: String?
    public let isWarning: Bool
    /// Whether this says that a check was not made, rather than what one found.
    public var isUnchecked: Bool {
        guard isWarning else { return false }
        return kind.hasPrefix("cannotCheck")
            || ["chainLookupFailed", "scriptsNotEvaluated", "missingScript", "missingRedeemer", "unknown"].contains(kind)
    }
    public var id: String { "\(phase)|\(kind)|\(fieldPath)|\(message)" }

    private enum CodingKeys: String, CodingKey {
        case phase, kind, fieldPath, message, hint, isWarning
    }

    init(_ error: ValidationError, phase: Int) {
        self.phase = phase
        kind = error.kind.rawValue
        fieldPath = error.fieldPath
        message = error.message
        hint = error.hint
        isWarning = error.isWarning
    }

    init(phase: Int, kind: String, fieldPath: String, message: String, hint: String?, isWarning: Bool) {
        self.phase = phase
        self.kind = kind
        self.fieldPath = fieldPath
        self.message = message
        self.hint = hint
        self.isWarning = isWarning
    }
}

/// How one redeemer's script ran.
public struct RedeemerOutcome: Sendable, Equatable, Identifiable, Codable {
    /// The redeemer's position in the witness set.
    public let position: Int
    public let tag: String
    public let index: Int
    public let purpose: String?
    public let passed: Bool
    /// What the script spent, when it ran with a real cost model.
    public let consumed: Budget?
    /// What the redeemer declares.
    public let declared: Budget?
    public let logs: [String]
    public let error: String?
    /// Whether the script did not run, or was stopped, through no fault of its
    /// own, so that ``passed`` being `false` says nothing about it.
    public private(set) var isInconclusive = false
    public var id: Int { position }

    public struct Budget: Sendable, Equatable, Codable {
        public let memory: Int64
        public let steps: Int64
    }

    /// Whether the script needs more than its redeemer declares; the ledger
    /// stops it at the declared units.
    public var exceedsDeclared: Bool {
        guard let consumed, let declared else { return false }
        return consumed.memory > declared.memory || consumed.steps > declared.steps
    }
}

/// Chain data typed in by hand, for validating offline.
public enum ManualChainData {
    /// A UTxO for input `id` (`<transaction id>#<index>`), from the CBOR of
    /// either the whole UTxO or just its output, as hex.
    public static func utxoHex(for id: String, cborHex: String) throws -> String {
        let bytes = try TxDocumentCodec.bytes(fromHex: cborHex)
        if let utxo = try? UTxO.fromCBOR(data: bytes) {
            guard InputResolver.id(utxo.input) == id else { throw ManualChainDataError.wrongInput(InputResolver.id(utxo.input)) }
            return bytes.hex
        }
        guard let input = TransactionValidation.input(id) else { throw ManualChainDataError.notAnInput(id) }
        do {
            let output = try TransactionOutput.fromCBOR(data: bytes)
            return try UTxO(input: input, output: output).toCBORData().hex
        } catch {
            throw ManualChainDataError.notAnOutput
        }
    }

    /// Protocol parameters as JSON (the Blockfrost / Ogmios field names),
    /// checked and written back the way the snapshot keeps them.
    public static func protocolParameters(json: String) throws -> Data {
        do {
            let parameters = try JSONDecoder().decode(ProtocolParameters.self, from: Data(json.utf8))
            return try JSONEncoder().encode(parameters)
        } catch {
            throw ManualChainDataError.notProtocolParameters(String(describing: error))
        }
    }

    /// The saved protocol parameters as readable JSON, for editing.
    public static func protocolParametersText(_ data: Data?) -> String {
        guard let data, let object = try? JSONSerialization.jsonObject(with: data),
            let pretty = try? JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys])
        else { return "" }
        return String(decoding: pretty, as: UTF8.self)
    }
}

public enum ManualChainDataError: Error, Sendable, Equatable, CustomStringConvertible {
    case wrongInput(String)
    case notAnInput(String)
    case notAnOutput
    case notProtocolParameters(String)

    public var description: String {
        switch self {
        case .wrongInput(let found): "That UTxO is \(found), not this input."
        case .notAnInput(let id): "\(id) is not an input reference."
        case .notAnOutput: "That is neither a UTxO nor a transaction output in CBOR."
        case .notProtocolParameters(let reason): "Those are not protocol parameters: \(reason)"
        }
    }
}
