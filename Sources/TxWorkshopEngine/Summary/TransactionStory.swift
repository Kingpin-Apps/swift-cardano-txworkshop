import BigInt
import Foundation
import SwiftCardanoCore
import TxWorkshopCore

/// What a transaction does, for a one-line summary: its actions, most telling
/// first, and whom it pays.
///
/// A protocol is named only from the hash of a script that runs or is paid,
/// never from the transaction's own message: that can say anything. And an
/// action never hides a payment: whatever goes to someone else is told too.
public struct TransactionStory: Sendable, Equatable {
    public enum Action: Sendable, Equatable {
        /// Marked as failing: only its collateral is taken.
        case fails
        /// Leaves an order with a protocol. `payee` is set when the result
        /// goes to an address the transaction does not spend from, and
        /// `canceller` when a key it does not spend with can take the order
        /// back.
        case placesOrder(protocolName: String, order: KnownContract.Order?, payee: String?, canceller: String?)
        case cancelsOrder(protocolName: String)
        /// Fills orders against pools.
        case fillsOrders(protocolName: String)
        /// Runs another script of a protocol.
        case uses(protocolName: String)
        case proposes(actionType: String)
        case votes(vote: String, role: String, action: String)
        case certificate(kind: String, pool: String?, drep: String?, account: String?)
        case mints(AssetDetail)
        case mintsSeveral(Int)
        case burns(AssetDetail)
        case burnsSeveral(Int)
        case donates(UInt64)
        case withdrawsRewards(UInt64, accounts: Int)
        case runsScripts(Int)
    }

    /// What goes to whom.
    public struct Payment: Sendable, Equatable {
        public enum Kind: Sendable, Equatable {
            /// From those who spend to others.
            case transfer
            /// All of it goes back to where it came from.
            case returnsToSender
            /// Several parties spend, and each both gives and gets.
            case exchange
            /// The inputs are not known, so what comes back can't be told from
            /// what is paid.
            case unknownChange
        }

        public let kind: Kind
        /// One address for each party that spends; empty when not known.
        public let senders: [String]
        /// One address for each party that is paid.
        public let receivers: [String]
        public let lovelace: UInt64
        public let assets: [AssetDetail]
    }

    public let actions: [Action]
    public let payment: Payment
    /// The ada that goes back to a payment key the inputs do not use, and is
    /// taken for change only because the stake key is the same. Anyone can
    /// make such an address.
    public let lovelaceToNewKeys: UInt64
}

extension TransactionInspection {
    public var story: TransactionStory { StoryBuilder(inspection: self).build() }
}

private struct StoryBuilder {
    let inspection: TransactionInspection
    /// Every spent output, or `nil` while one is not known.
    let spent: [OutputDetail]?
    /// The contracts of the scripts that run.
    let running: [KnownContract]

    init(inspection: TransactionInspection) {
        self.inspection = inspection
        let known = inspection.inputs.compactMap(\.output)
        spent = known.isEmpty || known.count != inspection.inputs.count ? nil : known
        running = inspection.redeemers.compactMap { Self.contract(of: $0.view.tag, purpose: $0.view.purpose, in: inspection) }
    }

    func build() -> TransactionStory {
        let (payment, toNewKeys) = payments()
        return TransactionStory(actions: inspection.view.isValid ? actions() : [.fails], payment: payment, lovelaceToNewKeys: toNewKeys)
    }

    // MARK: Actions

    private func actions() -> [TransactionStory.Action] {
        let view = inspection.view
        var actions = protocolActions()
        actions += view.proposals.map { .proposes(actionType: $0.actionType) }
        actions += view.votes.map { .votes(vote: $0.vote, role: $0.voterRole, action: $0.govActionId) }
        actions += certificates()
        let minted = inspection.mint.filter { $0.quantity > 0 }, burned = inspection.mint.filter { $0.quantity < 0 }
        // A protocol's tokens come and go with what it does.
        if let only = minted.first { actions.append(minted.count == 1 ? .mints(only) : .mintsSeveral(minted.count)) }
        if let only = burned.first { actions.append(burned.count == 1 ? .burns(only) : .burnsSeveral(burned.count)) }
        if let donation = view.treasuryDonation, donation > 0 { actions.append(.donates(donation)) }
        // A withdrawal of nothing only makes a script run.
        let rewards = view.withdrawals.filter { $0.lovelace > 0 }
        if !rewards.isEmpty {
            actions.append(.withdrawsRewards(Self.sum(rewards.map { BigInt($0.lovelace) }), accounts: rewards.count))
        }
        if running.isEmpty, !inspection.redeemers.isEmpty { actions.append(.runsScripts(inspection.redeemers.count)) }
        return actions
    }

    private func protocolActions() -> [TransactionStory.Action] {
        var actions: [TransactionStory.Action] = []
        func add(_ action: TransactionStory.Action) { if !actions.contains(action) { actions.append(action) } }
        let filling = Set(running.filter { $0.role == .pool }.map(\.protocolName))
        for name in running.map(\.protocolName) where filling.contains(name) { add(.fillsOrders(protocolName: name)) }
        for input in cancelled() where !filling.contains(input) { add(.cancelsOrder(protocolName: input)) }
        for output in inspection.outputs {
            guard let contract = KnownContract.named(credential: output.address.payment), contract.takesOrders,
                !filling.contains(contract.protocolName) else { continue }
            let datum = OrderDatum(tree(of: output), role: contract.role)
            add(.placesOrder(protocolName: contract.protocolName, order: datum.order, payee: stranger(datum.payee), canceller: stranger(canceller: datum.canceller)))
        }
        for contract in running where !actions.contains(where: { $0.protocolName == contract.protocolName }) {
            add(.uses(protocolName: contract.protocolName))
        }
        return actions
    }

    /// The protocols whose orders are spent to cancel them.
    private func cancelled() -> [String] {
        inspection.redeemers.compactMap { redeemer in
            guard redeemer.view.tag == "spend", let contract = Self.contract(of: "spend", purpose: redeemer.view.purpose, in: inspection) else { return nil }
            let tag = redeemer.tree.constructor
            switch contract.role {
            case .minswapV1Order, .sundaeV3Order: return tag == 1 ? contract.protocolName : nil
            case .minswapV2Order: return tag == 1 || tag == 2 ? contract.protocolName : nil
            case .order, .pool, .other: return nil
            }
        }
    }

    /// The contract a redeemer runs, when its script is known.
    private static func contract(of tag: String, purpose: String?, in inspection: TransactionInspection) -> KnownContract? {
        guard let purpose else { return nil }
        switch tag {
        case "spend":
            return KnownContract.named(credential: inspection.inputs.first { $0.id == purpose }?.output?.address.payment)
        case "mint":
            return KnownContract.named(purpose)
        case "reward":
            guard let account = try? Address(from: .string(purpose)), case .scriptHash(let hash)? = account.stakingPart else { return nil }
            return KnownContract.named(hash.payload.hex)
        default:
            return nil
        }
    }

    private func tree(of output: OutputDetail) -> DataNode? {
        switch output.datum {
        case .inline(_, let tree, _)?: tree
        case .hash(let hash)?: inspection.datums.first { $0.hash == hash }?.tree
        case nil: nil
        }
    }

    private func certificates() -> [TransactionStory.Action] {
        inspection.view.certificates.enumerated().map { position, certificate in
            let fields = inspection.certificates.indices.contains(position) ? inspection.certificates[position].fields : []
            return .certificate(
                kind: certificate.kind, pool: fields.first { $0.kind == .pool }?.value ?? certificate.pool,
                drep: fields.first { $0.label == "DRep" }?.value ?? certificate.drep,
                account: fields.first { $0.kind == .stakeAddress }?.value ?? certificate.credential
            )
        }
    }

    // MARK: Payments

    /// Whose an address is: its stake key's, when a key spends from it, so a
    /// wallet's many addresses count as one.
    private static func party(_ address: AddressDetail) -> String {
        if address.kind == .base, address.payment?.hasPrefix("key:") == true, let stake = address.stake { return "stake \(stake)" }
        return address.payment ?? address.text
    }

    /// Who can cancel an order, when it is none of those who spend.
    private func stranger(canceller: String?) -> String? {
        guard let canceller, let spent else { return nil }
        return spent.contains { $0.address.payment == canceller || $0.address.stake == canceller } ? nil : canceller
    }

    /// The address of an order's payee when the transaction does not spend
    /// from it. `nil` when it does, or when that can't be told.
    private func stranger(_ payee: (payment: String, stake: String?)?) -> String? {
        guard let payee, let spent else { return nil }
        if spent.contains(where: { $0.address.payment == payee.payment }) { return nil }
        if payee.payment.hasPrefix("key:"), let stake = payee.stake, spent.contains(where: { $0.address.stake == stake && $0.address.payment?.hasPrefix("key:") == true }) {
            return nil
        }
        func part(_ text: String) -> (isScript: Bool, bytes: Data)? {
            let parts = text.split(separator: ":")
            guard parts.count == 2, let bytes = try? TxDocumentCodec.bytes(fromHex: String(parts[1])) else { return nil }
            return (parts[0] == "script", bytes)
        }
        guard let payment = part(payee.payment) else { return payee.payment }
        let stake: StakingPart? = payee.stake.flatMap(part).map {
            $0.isScript ? .scriptHash(ScriptHash(payload: $0.bytes)) : .verificationKeyHash(VerificationKeyHash(payload: $0.bytes))
        }
        let isMainnet = spent.contains { $0.address.isMainnet }
        let address = try? Address(
            paymentPart: payment.isScript ? .scriptHash(ScriptHash(payload: payment.bytes)) : .verificationKeyHash(VerificationKeyHash(payload: payment.bytes)),
            stakingPart: stake, network: isMainnet ? .mainnet : .testnet
        )
        return (try? address?.toBech32()) ?? payee.payment
    }

    /// What one party gains, or loses when negative.
    private struct Balance {
        let address: String
        var lovelace: BigInt = 0
        var assets: [String: (detail: AssetDetail, quantity: BigInt)] = [:]

        mutating func add(_ output: OutputDetail, sign: BigInt) {
            lovelace += sign * BigInt(output.lovelace)
            for asset in output.assets {
                assets[asset.id, default: (asset, 0)].quantity += sign * asset.quantity
            }
        }

        var gains: Bool { lovelace > 0 || assets.values.contains { $0.quantity > 0 } }
        var loses: Bool { lovelace < 0 || assets.values.contains { $0.quantity < 0 } }
    }

    private func payments() -> (TransactionStory.Payment, toNewKeys: UInt64) {
        var balances: [String: Balance] = [:]
        var order: [String] = []
        func add(_ output: OutputDetail, sign: BigInt) {
            let party = Self.party(output.address)
            if balances[party] == nil {
                balances[party] = Balance(address: output.address.text)
                order.append(party)
            }
            balances[party]!.add(output, sign: sign)
        }
        for output in spent ?? [] { add(output, sign: -1) }
        let spending = order
        // An order or a pool is told of as an action, not as a payment.
        let protocols = Set(protocolActions().compactMap(\.protocolName))
        for output in inspection.outputs {
            if let contract = KnownContract.named(credential: output.address.payment), protocols.contains(contract.protocolName) { continue }
            add(output, sign: 1)
        }

        guard let spent else {
            return (payment(.unknownChange, from: [], to: order.compactMap { balances[$0] }), 0)
        }
        let keys = Set(spent.compactMap(\.address.payment)), addresses = Set(spent.map(\.address.text))
        let toNewKeys = inspection.outputs.filter {
            spending.contains(Self.party($0.address)) && !addresses.contains($0.address.text) && !keys.contains($0.address.payment ?? "")
        }
        let newKeys = Self.sum(toNewKeys.map { BigInt($0.lovelace) })

        // A script that is spent from and paid keeps what it holds.
        let parties = order.compactMap { balances[$0] }
        let senders = spending.count == 1 ? spending.compactMap { balances[$0] } : spending.compactMap { balances[$0] }.filter(\.loses)
        let receivers = order.filter { spending.count == 1 ? !spending.contains($0) : true }
            .compactMap { balances[$0] }.filter { $0.gains && !$0.loses }
        if !receivers.isEmpty { return (payment(.transfer, from: senders, to: receivers), newKeys) }
        if spending.count > 1, parties.contains(where: { $0.gains && $0.loses }) {
            return (payment(.exchange, from: parties, to: []), newKeys)
        }
        return (payment(.returnsToSender, from: spending.compactMap { balances[$0] }, to: []), newKeys)
    }

    private func payment(_ kind: TransactionStory.Payment.Kind, from senders: [Balance], to receivers: [Balance]) -> TransactionStory.Payment {
        var assets: [String: (detail: AssetDetail, quantity: BigInt)] = [:]
        for (id, asset) in receivers.flatMap({ $0.assets }) where asset.quantity > 0 {
            assets[id, default: (asset.detail, 0)].quantity += asset.quantity
        }
        return TransactionStory.Payment(
            kind: kind, senders: senders.map(\.address), receivers: receivers.map(\.address),
            lovelace: Self.sum(receivers.map(\.lovelace)),
            assets: assets.sorted { $0.key < $1.key }.map { $0.value.detail.with(quantity: $0.value.quantity) }
        )
    }

    private static func sum(_ amounts: [BigInt]) -> UInt64 { UInt64(clamping: amounts.reduce(0, +)) }
}

extension TransactionStory.Action {
    var protocolName: String? {
        switch self {
        case .placesOrder(let name, _, _, _), .cancelsOrder(let name), .fillsOrders(let name), .uses(let name): name
        default: nil
        }
    }
}

extension AssetDetail {
    /// The same asset, with its quantity above zero.
    public var magnitude: AssetDetail { with(quantity: BigInt(quantity.magnitude)) }

    func with(quantity: BigInt) -> AssetDetail {
        AssetDetail(
            policyID: policyID, assetNameHex: assetNameHex, assetName: assetName, fingerprint: fingerprint, quantity: quantity,
            displayName: displayName, nameSource: nameSource, ticker: ticker, decimals: decimals
        )
    }
}
