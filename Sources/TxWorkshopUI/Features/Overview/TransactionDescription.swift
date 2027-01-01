import Foundation
import TxWorkshopCore
import TxWorkshopEngine

/// One line that says what a transaction does, such as "Transfers ₳ 10 from
/// addr1… to addr1…" or "Minswap LP withdraw order", and what that line could
/// not be sure of.
enum TransactionDescription {
    /// How many things the line names before it counts the rest.
    static let clauseLimit = 3

    /// A localized clause with its counts inflected. `String(localized:)`
    /// leaves the `^[…](inflect: true)` markup as it is; an attributed string
    /// applies it.
    private static func inflected(_ value: String.LocalizationValue) -> String {
        String(AttributedString(localized: value, bundle: #bundle).characters)
    }

    static func headline(for story: TransactionStory) -> String {
        if story.actions == [.fails] {
            return String(localized: "Gives up its collateral: marked as failing", bundle: #bundle)
        }
        let payment = paymentClause(story)
        var titles: [String] = [], clauses: [String] = []
        for action in story.actions {
            if let title = title(of: action) { titles.append(title) } else { clauses.append(clause(for: action)) }
        }
        // A payment is always named: it is never among those only counted.
        let room = max(clauseLimit - titles.count - (payment == nil ? 0 : 1), 0)
        let hidden = clauses.count - room
        if hidden > 0 { clauses = Array(clauses.prefix(room)) }
        if let payment { clauses.append(payment) }
        if hidden > 0 { clauses.append(inflected("does ^[\(hidden) more thing](inflect: true)")) }

        let title = titles.formatted(.list(type: .and)), rest = clauses.formatted(.list(type: .and))
        if titles.isEmpty { return rest.prefix(1).uppercased() + rest.dropFirst() }
        return clauses.isEmpty ? title : String(localized: "\(title); also \(rest)", bundle: #bundle)
    }

    /// What the headline leaves open, in a sentence or two; `nil` when
    /// nothing. `isLookedUp` says whether this app looked up the inputs
    /// itself, rather than take the document's word for them.
    static func caveat(for story: TransactionStory, isLookedUp: Bool) -> String? {
        var lines: [String] = []
        switch story.payment.kind {
        case .unknownChange:
            if story.actions.isEmpty || story.payment.receivers.isEmpty {
                lines.append(String(localized: "Its inputs are not looked up, so what comes back can't be told from what is paid.", bundle: #bundle))
            } else {
                lines.append(inflected("It also sends \(TWFormat.adaInText(story.payment.lovelace)) to ^[\(story.payment.receivers.count) address](inflect: true). Its inputs are not looked up, so what comes back can't be told from what is paid."))
            }
        case .transfer, .returnsToSender, .exchange:
            if !isLookedUp {
                lines.append(String(localized: "Who spends is taken from the document, and not checked yet.", bundle: #bundle))
            }
        }
        if story.lovelaceToNewKeys > 0 {
            lines.append(String(localized: "\(TWFormat.adaInText(story.lovelaceToNewKeys)) goes to an address with the sender's stake key but another payment key. Check that it is yours.", bundle: #bundle))
        }
        return lines.isEmpty ? nil : lines.joined(separator: " ")
    }

    // MARK: Actions

    /// What a protocol does, as a title rather than a clause.
    private static func title(of action: TransactionStory.Action) -> String? {
        switch action {
        case .placesOrder(let name, let order, let payee, let canceller):
            let title = switch order {
            case .swap?: String(localized: "\(name) swap order", bundle: #bundle)
            case .limit?: String(localized: "\(name) stop or limit order", bundle: #bundle)
            case .deposit?: String(localized: "\(name) LP deposit order", bundle: #bundle)
            case .withdraw?: String(localized: "\(name) LP withdraw order", bundle: #bundle)
            case .zapOut?: String(localized: "\(name) LP withdraw order, into one asset", bundle: #bundle)
            case .donate?: String(localized: "\(name) pool donation order", bundle: #bundle)
            case nil: String(localized: "\(name) order", bundle: #bundle)
            }
            if let payee { return String(localized: "\(title) that pays \(TWFormat.shortID(payee))", bundle: #bundle) }
            if let canceller { return String(localized: "\(title) that \(TWFormat.shortID(canceller)) can cancel", bundle: #bundle) }
            return title
        case .cancelsOrder(let name): return String(localized: "\(name) order cancelled", bundle: #bundle)
        case .fillsOrders(let name): return String(localized: "\(name) batch that fills orders", bundle: #bundle)
        case .uses(let name): return String(localized: "\(name) transaction", bundle: #bundle)
        default: return nil
        }
    }

    private static func clause(for action: TransactionStory.Action) -> String {
        switch action {
        case .fails, .placesOrder, .cancelsOrder, .fillsOrders, .uses:
            return title(of: action) ?? ""
        case .proposes(let type):
            return switch type {
            case "parameterChange": String(localized: "proposes a parameter change", bundle: #bundle)
            case "hardForkInitiation": String(localized: "proposes a hard fork", bundle: #bundle)
            case "treasuryWithdrawals": String(localized: "proposes a treasury withdrawal", bundle: #bundle)
            case "noConfidence": String(localized: "proposes no confidence in the committee", bundle: #bundle)
            case "updateCommittee": String(localized: "proposes a change of the committee", bundle: #bundle)
            case "newConstitution": String(localized: "proposes a new constitution", bundle: #bundle)
            default: String(localized: "makes an info proposal", bundle: #bundle)
            }
        case .votes(let vote, _, let action):
            let id = TWFormat.shortID(action)
            return switch vote {
            case "yes": String(localized: "votes Yes on \(id)", bundle: #bundle)
            case "no": String(localized: "votes No on \(id)", bundle: #bundle)
            default: String(localized: "abstains on \(id)", bundle: #bundle)
            }
        case .certificate(let kind, let pool, let drep, _):
            return certificate(kind, pool: TWFormat.shortID(pool ?? "?"), drep: TWFormat.shortID(drep ?? "?"))
        case .mints(let asset): return String(localized: "mints \(name(asset))", bundle: #bundle)
        case .mintsSeveral(let count): return inflected("mints ^[\(count) token](inflect: true)")
        case .burns(let asset): return String(localized: "burns \(name(asset.magnitude))", bundle: #bundle)
        case .burnsSeveral(let count): return inflected("burns ^[\(count) token](inflect: true)")
        case .donates(let lovelace): return String(localized: "gives \(TWFormat.adaInText(lovelace)) to the treasury", bundle: #bundle)
        case .withdrawsRewards(let lovelace, _): return String(localized: "withdraws \(TWFormat.adaInText(lovelace)) in rewards", bundle: #bundle)
        case .runsScripts(let count): return inflected("runs ^[\(count) script](inflect: true)")
        }
    }

    private static func certificate(_ kind: String, pool: String, drep: String) -> String {
        switch kind {
        case "stakeRegistration", "register": String(localized: "registers a stake key", bundle: #bundle)
        case "stakeDeregistration", "unregister": String(localized: "retires a stake key", bundle: #bundle)
        case "stakeDelegation": String(localized: "delegates stake to \(pool)", bundle: #bundle)
        case "voteDelegate": String(localized: "delegates votes to \(drep)", bundle: #bundle)
        case "stakeVoteDelegate": String(localized: "delegates stake to \(pool) and votes to \(drep)", bundle: #bundle)
        case "stakeRegisterDelegate": String(localized: "registers a stake key and delegates it to \(pool)", bundle: #bundle)
        case "voteRegisterDelegate": String(localized: "registers a stake key and delegates its votes to \(drep)", bundle: #bundle)
        case "stakeVoteRegisterDelegate": String(localized: "registers a stake key and delegates it to \(pool), and its votes to \(drep)", bundle: #bundle)
        case "poolRegistration": String(localized: "registers or updates \(pool)", bundle: #bundle)
        case "poolRetirement": String(localized: "retires \(pool)", bundle: #bundle)
        case "registerDRep": String(localized: "registers a DRep", bundle: #bundle)
        case "unRegisterDRep": String(localized: "retires a DRep", bundle: #bundle)
        case "updateDRep": String(localized: "updates a DRep", bundle: #bundle)
        case "authCommitteeHot": String(localized: "authorizes a committee hot key", bundle: #bundle)
        case "resignCommitteeCold": String(localized: "resigns from the committee", bundle: #bundle)
        default: String(localized: "carries a certificate", bundle: #bundle)
        }
    }

    // MARK: Payments

    private static func paymentClause(_ story: TransactionStory) -> String? {
        let payment = story.payment
        let amount = amount(payment)
        switch payment.kind {
        case .transfer:
            let to = payment.receivers.count == 1
                ? TWFormat.shortID(payment.receivers[0]) : inflected("^[\(payment.receivers.count) address](inflect: true)")
            guard story.actions.isEmpty, !payment.senders.isEmpty else { return String(localized: "sends \(amount) to \(to)", bundle: #bundle) }
            let from = payment.senders.count == 1
                ? TWFormat.shortID(payment.senders[0]) : inflected("^[\(payment.senders.count) address](inflect: true)")
            return String(localized: "transfers \(amount) from \(from) to \(to)", bundle: #bundle)
        case .returnsToSender:
            guard story.actions.isEmpty else { return nil }
            return payment.senders.count == 1
                ? String(localized: "moves funds within \(TWFormat.shortID(payment.senders[0]))", bundle: #bundle)
                : inflected("moves funds within ^[\(payment.senders.count) address](inflect: true)")
        case .exchange:
            return inflected("exchanges assets between ^[\(payment.senders.count) address](inflect: true)")
        case .unknownChange:
            // Next to an action, the caveat tells of it.
            guard story.actions.isEmpty else { return nil }
            return payment.receivers.count == 1
                ? String(localized: "sends \(amount) to \(TWFormat.shortID(payment.receivers[0]))", bundle: #bundle)
                : inflected("sends \(amount) to ^[\(payment.receivers.count) address](inflect: true)")
        }
    }

    private static func amount(_ payment: TransactionStory.Payment) -> String {
        let ada = TWFormat.adaInText(payment.lovelace)
        switch payment.assets.count {
        case 0: return ada
        case 1:
            let token = name(payment.assets[0])
            return payment.lovelace == 0 ? token : String(localized: "\(ada) and \(token)", bundle: #bundle)
        default:
            return payment.lovelace == 0
                ? inflected("^[\(payment.assets.count) token](inflect: true)")
                : inflected("\(ada) and ^[\(payment.assets.count) token](inflect: true)")
        }
    }

    /// `1,000 HOSKY`. The name is the token maker's own, so it is kept short.
    private static func name(_ asset: AssetDetail) -> String {
        let title = asset.title
        let name = title.count > 24 ? "\(title.prefix(23))…" : title
        // The quantity ends in the ticker when there is one.
        return asset.ticker == nil ? "\(asset.quantityText) \(name)" : asset.quantityText
    }
}
