import Foundation
import OrderedCollections
import SwiftCardanoCore
import TxWorkshopCore

/// One governance proposal, field by field: what the action does if it is
/// enacted, and its deposit. Its anchor is in the validator's view of it.
public struct ProposalDetail: Sendable, Equatable, Identifiable {
    /// 1-based, as the proposal list counts them.
    public let index: Int
    public let fields: [CertificateDetail.Field]
    public var id: Int { index }
}

extension ProposalDetail {
    static func of(_ proposal: ProposalProcedure, index: Int, network: CardanoNetwork?) -> ProposalDetail {
        var fields: [CertificateDetail.Field] = []
        func add(_ label: String, _ value: String, _ kind: CertificateDetail.Kind = .text) {
            fields.append(.init(id: fields.count, label: label, value: DisplayText.visible(value), kind: kind))
        }
        func coin(_ label: String, _ coin: Coin) { add(label, TWFormat.ada(coin), .lovelace(coin)) }
        func account(_ label: String, _ bytes: Data) {
            add(label, CertificateDetail.rewardAccount(bytes, network: network) ?? bytes.hex, .stakeAddress)
        }
        func previous(_ id: GovActionID?) {
            if let id {
                add("Follows action", "\(id.transactionID.payload.hex)#\(id.govActionIndex)", .identifier)
            } else {
                add("Follows action", "None")
            }
        }
        func guardrails(_ hash: Data?) {
            if let hash { add("Guardrails script", hash.hex, .identifier) } else { add("Guardrails script", "None") }
        }

        switch proposal.govAction {
        case .parameterChangeAction(let action):
            for (label, value) in Self.changes(action.protocolParamUpdate) { add(label, value) }
            guardrails(action.policyHash?.payload)
            previous(action.id)
        case .hardForkInitiationAction(let action):
            add("New protocol version", Self.describe(action.protocolVersion))
            previous(action.id)
        case .treasuryWithdrawalsAction(let action):
            let withdrawals = action.withdrawals.sorted { $0.key.lexicographicallyPrecedes($1.key) }
            let total = withdrawals.reduce(into: (sum: UInt64(0), overflows: false)) { total, withdrawal in
                let (sum, overflow) = total.sum.addingReportingOverflow(withdrawal.value)
                total = (sum, total.overflows || overflow)
            }
            if total.overflows { add("Taken from the treasury", "More ada than exists") } else { coin("Taken from the treasury", total.sum) }
            for (position, (receiver, amount)) in withdrawals.enumerated() {
                let number = withdrawals.count == 1 ? "" : " \(position + 1)"
                account("Paid to\(number)", receiver)
                coin("Amount\(number)", amount)
            }
            guardrails(action.policyHash?.payload)
        case .noConfidence(let action):
            add("Effect", "Removes the whole constitutional committee")
            previous(action.id)
        case .updateCommittee(let action):
            for member in action.coldCredentials.map({ CertificateDetail.describe($0.credential) }).sorted() {
                add("Removes member", member, .identifier)
            }
            let added = action.credentialEpochs.map { (CertificateDetail.describe($0.key.credential), $0.value) }.sorted { $0.0 < $1.0 }
            for (member, epoch) in added {
                add("Adds member", member, .identifier)
                add("Member's last epoch", String(epoch))
            }
            add("Votes needed", CertificateDetail.percent(action.interval))
            previous(action.id)
        case .newConstitution(let action):
            add("Constitution URL", action.constitution.anchor.anchorUrl.absoluteString, .url)
            add("Constitution hash", action.constitution.anchor.anchorDataHash.payload.hex, .identifier)
            guardrails(action.constitution.scriptHash?.payload)
            previous(action.id)
        case .infoAction:
            add("Effect", "None: the vote only records an opinion")
        }

        coin("Deposit", proposal.deposit)
        account("Deposit returns to", proposal.rewardAccount)
        return ProposalDetail(index: index, fields: fields)
    }

    private static func describe(_ version: ProtocolVersion) -> String {
        "\(version.major.map(String.init) ?? "?").\(version.minor.map(String.init) ?? "?")"
    }

    /// Every parameter `update` sets, by name, with its new value.
    private static func changes(_ update: ProtocolParamUpdate) -> [(String, String)] {
        var changes: [(String, String)] = []
        func coin(_ label: String, _ value: Coin?) { if let value { changes.append((label, TWFormat.ada(value))) } }
        func number(_ label: String, _ value: (some BinaryInteger)?) { if let value { changes.append((label, String(value))) } }
        func ratio(_ label: String, _ numerator: UInt64?, _ denominator: UInt64?) {
            if let numerator, let denominator { changes.append((label, "\(numerator)/\(denominator)")) }
        }
        func percent(_ label: String, _ value: UnitInterval?) { if let value { changes.append((label, CertificateDetail.percent(value))) } }
        func units(_ label: String, _ value: ExUnits?) {
            if let value { changes.append((label, "\(value.mem) memory, \(value.steps) steps")) }
        }
        func thresholds(_ label: String, _ values: [UnitInterval]?, _ names: [String]) {
            for (position, value) in (values ?? []).enumerated() {
                percent("\(label), \(names.indices.contains(position) ? names[position] : "\(position + 1)")", value)
            }
        }

        coin("Fee per byte", update.minFeeA)
        coin("Fixed fee", update.minFeeB)
        number("Maximum block body size", update.maxBlockBodySize)
        number("Maximum transaction size", update.maxTransactionSize)
        number("Maximum block header size", update.maxBlockHeaderSize)
        coin("Stake key deposit", update.keyDeposit)
        coin("Pool deposit", update.poolDeposit)
        number("Pool retirement limit in epochs", update.maximumEpoch)
        number("Target number of pools", update.nOpt)
        ratio("Pledge influence", update.poolPledgeInfluence?.numerator, update.poolPledgeInfluence?.denominator)
        percent("Monetary expansion", update.expansionRate)
        percent("Treasury growth", update.treasuryGrowthRate)
        percent("Decentralization", update.decentralizationConstant)
        if let entropy = update.extraEntropy { changes.append(("Extra entropy", entropy.description)) }
        if let version = update.protocolVersion { changes.append(("Protocol version", describe(version))) }
        coin("Minimum UTxO value", update.minUtxoValue)
        coin("Minimum pool cost", update.minPoolCost)
        coin("Ada per UTxO byte", update.adaPerUtxoByte)
        if let models = update.costModels {
            func model(_ language: String, _ values: [Int64]?) {
                if let values { changes.append(("\(language) cost model", values.map(String.init).joined(separator: ", "))) }
            }
            model("Plutus V1", models.plutusV1.map { Array($0.values) })
            model("Plutus V2", models.plutusV2.map { Array($0.values) })
            model("Plutus V3", models.plutusV3.map { Array($0.values) })
            for (language, values) in models.otherLanguages { model("Language \(language)", values) }
        }
        ratio("Memory price", update.executionCosts?.memPrice.numerator, update.executionCosts?.memPrice.denominator)
        ratio("Step price", update.executionCosts?.stepPrice.numerator, update.executionCosts?.stepPrice.denominator)
        units("Maximum units per transaction", update.maxTxExUnits)
        units("Maximum units per block", update.maxBlockExUnits)
        number("Maximum value size", update.maxValueSize)
        number("Collateral percentage", update.collateralPercentage)
        number("Maximum collateral inputs", update.maxCollateralInputs)
        thresholds("Pool threshold", update.poolVotingThresholds?.thresholds, [
            "no confidence", "committee", "committee after no confidence", "hard fork", "security parameters",
        ])
        thresholds("DRep threshold", update.drepVotingThresholds?.thresholds, [
            "no confidence", "committee", "committee after no confidence", "constitution", "hard fork",
            "network parameters", "economic parameters", "technical parameters", "governance parameters", "treasury withdrawal",
        ])
        number("Minimum committee size", update.minCommitteeSize)
        number("Committee term limit in epochs", update.committeeTermLimit)
        number("Governance action lifetime in epochs", update.governanceActionValidityPeriod)
        coin("Governance action deposit", update.governanceActionDeposit)
        coin("DRep deposit", update.drepDeposit)
        number("DRep inactivity limit in epochs", update.drepInactivityPeriod)
        ratio("Fee per reference script byte", update.minFeeRefScriptCoinsPerByte?.numerator, update.minFeeRefScriptCoinsPerByte?.denominator)
        return changes
    }
}
