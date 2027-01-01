import Foundation

/// A script of a well-known protocol, told by its hash. Nothing else says who
/// a script belongs to: a transaction's message or token names can claim
/// anything.
public struct KnownContract: Sendable, Equatable {
    public enum Order: Sendable, Equatable {
        case swap, limit, deposit, withdraw, zapOut, donate
    }

    public enum Role: Sendable, Equatable {
        /// Holds orders until they are filled: of one kind, or of several.
        case order(Order?)
        /// Holds orders whose datum says what they ask for.
        case minswapV1Order, minswapV2Order, sundaeV3Order
        /// A pool, or the script that fills orders against one.
        case pool
        case other
    }

    public let hash: String
    public let protocolName: String
    /// What the contract is, in English: `V2 Order Contract`.
    public let name: String
    public let role: Role

    /// `Minswap · V2 Order Contract`.
    public var title: String { "\(protocolName) · \(name)" }

    public var takesOrders: Bool {
        switch role {
        case .order, .minswapV1Order, .minswapV2Order, .sundaeV3Order: true
        case .pool, .other: false
        }
    }

    private static let byHash = Dictionary(all.map { ($0.hash, $0) }, uniquingKeysWith: { first, _ in first })

    /// The contract with `hash`, 56 hex digits.
    public static func named(_ hash: String) -> KnownContract? { byHash[hash] }

    /// The contract of a credential shown as `script:<hash>`.
    public static func named(credential: String?) -> KnownContract? {
        guard let credential, credential.hasPrefix("script:") else { return nil }
        return named(String(credential.dropFirst("script:".count)))
    }
}

/// What an order's datum asks for, and whom it pays.
struct OrderDatum: Equatable {
    var order: KnownContract.Order?
    /// The payment credential the result goes to, `key:<hash>` or
    /// `script:<hash>`, and its stake credential.
    var payee: (payment: String, stake: String?)?
    /// Who can cancel the order and take back what it holds, `key:<hash>` or
    /// `script:<hash>`, when it is a single one.
    var canceller: String?

    static func == (a: OrderDatum, b: OrderDatum) -> Bool {
        a.order == b.order && a.payee?.payment == b.payee?.payment && a.payee?.stake == b.payee?.stake && a.canceller == b.canceller
    }

    /// Reads `tree` as the order format of `role`; empty when it is not one.
    init(_ tree: DataNode?, role: KnownContract.Role) {
        guard let tree, tree.constructor == 0, let fields = tree.children else { return }
        func field(_ index: Int) -> DataNode? { fields.indices.contains(index) ? fields[index] : nil }
        switch role {
        case .minswapV1Order:
            // sender, receiver, receiver's datum hash, step, batcher fee, deposit
            order = field(3)?.constructor.flatMap { [0: .swap, 1: .swap, 2: .deposit, 3: .withdraw, 4: .deposit][$0] }
            payee = field(1).flatMap(Self.address)
            canceller = field(0).flatMap(Self.address)?.payment
        case .minswapV2Order:
            // canceller, refund receiver and datum, success receiver and datum, LP asset, step, fee, expiry
            order = field(6)?.constructor.flatMap {
                [0: .swap, 1: .limit, 2: .limit, 3: .swap, 4: .deposit, 5: .withdraw, 6: .zapOut, 7: .swap, 8: .withdraw, 9: .swap, 10: .donate][$0]
            }
            payee = field(3).flatMap(Self.address)
            canceller = field(0).flatMap { $0.constructor == 0 ? Self.credential($0) : nil }
        case .sundaeV3Order:
            // pool, owner, protocol fee, destination, details, extension
            order = field(4)?.constructor.flatMap { [1: .swap, 2: .deposit, 3: .withdraw, 4: .donate][$0] }
            canceller = field(1).flatMap { $0.constructor == 0 ? Self.credential($0) : nil }
            if let destination = field(3), destination.constructor == 0 { payee = destination.children?.first.flatMap(Self.address) }
        case .order(let kind):
            order = kind
        case .pool, .other:
            break
        }
    }

    /// An address as scripts see it: a payment credential and, maybe, a stake
    /// credential.
    private static func address(_ node: DataNode) -> (payment: String, stake: String?)? {
        guard node.constructor == 0, let fields = node.children, fields.count == 2, let payment = credential(fields[0]) else { return nil }
        // Some(Inline(credential)), or None.
        let stake = fields[1].constructor == 0 ? fields[1].children?.first?.children?.first.flatMap(credential) : nil
        return (payment, stake)
    }

    private static func credential(_ node: DataNode) -> String? {
        guard let hash = node.children?.first, hash.kind == .bytes, let hex = hash.value, hex.count == 56 else { return nil }
        switch node.constructor {
        case 0: return "key:\(hex)"
        case 1: return "script:\(hex)"
        default: return nil
        }
    }
}

extension DataNode {
    /// The constructor's number, for constructor data.
    var constructor: UInt64? {
        if case .constructor(let tag) = kind { tag } else { nil }
    }
}
