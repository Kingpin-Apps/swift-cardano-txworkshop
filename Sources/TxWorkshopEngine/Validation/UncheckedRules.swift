import Foundation
import SwiftCardanoCore
import SwiftCardanoTxValidator
import TxWorkshopCore

/// What the chain data lacks to judge a transaction fully. The validator
/// leaves a check out when it is not given what the check reads, and does not
/// always say so; each gap found here is a finding of its own, so that the
/// verdict never calls an unchecked transaction valid.
struct UncheckedRules {
    let transaction: Transaction
    let context: ValidationContext
    let mode: TransactionValidation.Mode
    /// Whether the chain data says which inputs are spent.
    let knowsSpentInputs: Bool

    private var body: TransactionBody { transaction.transactionBody }

    /// Where each input that was not looked up is named, with its set's name.
    /// One that was looked up and is not on chain is the validator's to report.
    var unknownInputs: [(path: String, set: String, id: String)] {
        let missing = Set(context.missingInputRefs.map(InputResolver.id))
        let sets: [(String, String, [TransactionInput])] = [
            ("inputs", "input", body.inputs.asArray),
            ("collateral", "collateral input", body.collateral?.asList ?? []),
            ("reference_inputs", "reference input", body.referenceInputs?.asList ?? []),
        ]
        return sets.flatMap { key, name, inputs in
            var seen = Set<String>()
            return inputs.enumerated().compactMap { index, input -> (path: String, set: String, id: String)? in
                let id = InputResolver.id(input)
                guard seen.insert(id).inserted, context.output(of: input) == nil, !missing.contains(id) else { return nil }
                return ("transaction_body.\(key)[\(index)]", name, id)
            }
        }
    }

    var findings: [ValidationFinding] {
        inputFindings + ledgerFindings + settingFindings
    }

    private var inputFindings: [ValidationFinding] {
        var found = unknownInputs.map { path, name, id in
            Self.finding(
                "cannotCheckInput", path, "The \(name) \(id) is not in the chain data, so what it holds and who may spend it were not checked.",
                hint: "Fetch chain data, or add the UTxO by hand."
            )
        }
        if mode == .now, !knowsSpentInputs {
            found.append(Self.finding(
                "cannotCheckSpentInputs", "transaction_body.inputs", "The chain data does not say whether the inputs are still unspent.",
                hint: "Fetch chain data."
            ))
        }
        return found
    }

    /// The accounts, pools, DReps, committee members and governance actions
    /// the transaction names, whose state is not known.
    private var ledgerFindings: [ValidationFinding] {
        let needed = TxValidator().necessaryData(transaction: transaction, network: context.network)
        // Authorizing a hot credential needs only the member's cold one.
        let authorized = Set((body.certificates?.asList ?? []).compactMap { certificate -> String? in
            if case .authCommitteeHot(let found) = certificate { "\(found.committeeHotCredential)" } else { nil }
        })
        var missing: [(what: String, path: String)] = []
        missing += needed.rewardAccounts.filter { context.findAccountContext(rewardAddress: $0) == nil }.map { ("stake account \($0)", "transaction_body") }
        missing += needed.stakePools.filter { context.findPoolContext(poolId: $0) == nil }.map { ("stake pool \($0)", "transaction_body") }
        missing += needed.dReps.filter { context.findDRepContext(drepId: $0) == nil }.map { ("DRep \($0)", "transaction_body") }
        missing += needed.committeeMembersCold.filter {
            context.findCurrentCommitteeMember(coldCredential: $0) == nil && context.findPotentialCommitteeMember(coldCredential: $0) == nil
        }.map { ("committee member \($0)", "transaction_body") }
        missing += needed.committeeMembersHot.filter {
            !authorized.contains($0) && context.findCurrentCommitteeMemberByHot(hotCredential: $0) == nil
                && context.findPotentialCommitteeMemberByHot(hotCredential: $0) == nil
        }.map { ("committee voter \($0)", "transaction_body.voting_procedures") }
        missing += needed.govActionIds.filter {
            context.findGovActionContext(transactionId: $0.transactionId, govActionIndex: $0.govActionIndex) == nil
        }.map { ("governance action \($0.transactionId)#\($0.govActionIndex)", "transaction_body") }
        missing += needed.lastEnactedGovActionTypes.filter {
            // Treasury withdrawals and info actions follow no earlier action.
            $0 != .treasuryWithdrawals && $0 != .info && context.findLastEnactedGovAction(actionType: $0) == nil
        }.map { ("last enacted \($0.rawValue) action", "transaction_body.proposal_procedures") }
        if body.currentTreasuryAmount != nil, context.treasuryValue == nil {
            missing.append(("treasury", "transaction_body.current_treasury_value"))
        }
        if context.currentEpoch == nil, needsEpoch { missing.append(("current epoch", "transaction_body")) }
        return missing.map { what, path in
            Self.finding(
                "cannotCheckLedgerState", path, "The state of the \(what) is not in the chain data, so what depends on it was not checked.",
                hint: "Fetch chain data. Some providers do not report this."
            )
        }
    }

    private var needsEpoch: Bool {
        let retires = (body.certificates?.asList ?? []).contains { if case .poolRetirement = $0 { true } else { false } }
        let seats = (body.proposalProcedures?.elementsOrdered ?? []).contains { if case .updateCommittee = $0.govAction { true } else { false } }
        return retires || seats
    }

    private var settingFindings: [ValidationFinding] {
        var found: [ValidationFinding] = []
        if context.currentSlot == nil, body.validityStart != nil || body.ttl != nil {
            found.append(Self.finding(
                "cannotCheckValidityInterval", "transaction_body", "The chain data has no tip, so the validity interval was not checked.",
                hint: "Fetch chain data."
            ))
        }
        if context.network == nil {
            found.append(Self.finding(
                "cannotCheckNetwork", "transaction_body.outputs", "The document has no network, so the addresses were not checked against one.",
                hint: "Choose the network in Overview."
            ))
        }
        return found
    }

    static func finding(_ kind: String, _ path: String, _ message: String, hint: String?, phase: Int = 1) -> ValidationFinding {
        ValidationFinding(phase: phase, kind: kind, fieldPath: path, message: message, hint: hint, isWarning: true)
    }
}
