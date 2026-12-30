import Foundation
import SwiftCardanoCore
import SwiftCDDL
import SwiftCardanoUPLC
import TxWorkshopCore

/// What two transactions do differently, beyond the fee and the change that
/// pays it. Written differently is not a difference: sets with or without
/// their tag, outputs as arrays or maps, entries in another order.
enum TransactionDifference {
    /// What differs, named; empty when `new` does what `old` does. `change` is
    /// the address the change goes to.
    static func between(_ old: Data, _ new: Data, change: Address) throws -> [String] {
        let (before, after) = (try Parts(old), try Parts(new))
        var differences: [String] = []
        for (key, name) in fields where before.body[key].map(Self.text) != after.body[key].map(Self.text) {
            differences.append(name)
        }
        if !sameOutputs(before, after, change: change) { differences.append("the outputs") }
        if before.redeemers != after.redeemers { differences.append("the redeemers") }
        for (key, name) in witnessFields where before.witnesses[key].map(Self.text) != after.witnesses[key].map(Self.text) {
            differences.append(name)
        }
        if before.isValid != after.isValid { differences.append("the mark that its scripts fail") }
        if before.metadata != after.metadata { differences.append("the metadata") }
        // The collateral that comes back follows the fee; where it goes does not.
        if let (first, second) = Optional.both(before.collateralReturn, after.collateralReturn), first != second {
            differences.append("where collateral returns")
        }
        var seen: Set<String> = []
        return differences.filter { seen.insert($0).inserted }
    }

    /// Body entries that must not change. Left out: outputs (1, compared
    /// apart), the fee (2), hashes of what is compared itself (7, 11), and
    /// the collateral return and total (16, 17), which follow the fee.
    private static let fields: [(UInt64, String)] = [
        (0, "the inputs"), (3, "how long it is valid"), (4, "the certificates"), (5, "the withdrawals"), (6, "the protocol update"),
        (8, "when it becomes valid"), (9, "the mint"), (13, "the collateral"), (14, "the required signers"), (15, "the network id"),
        (18, "the reference inputs"), (19, "the votes"), (20, "the proposals"), (21, "the treasury amount"), (22, "the donation"),
    ]

    private static let witnessFields: [(UInt64, String)] = [
        (1, "the native scripts"), (3, "the Plutus scripts"), (4, "the datums"), (6, "the Plutus scripts"), (7, "the Plutus scripts"),
    ]

    /// Whether the outputs agree but for the coin of one output to `change`.
    private static func sameOutputs(_ before: Parts, _ after: Parts, change: Address) -> Bool {
        var left = before.outputs
        var right: [CBORNode] = []
        for output in after.outputs {
            if let index = left.firstIndex(where: { text($0) == text(output) }) { left.remove(at: index) } else { right.append(output) }
        }
        if left.isEmpty, right.isEmpty { return true }
        guard left.count == 1, right.count == 1, let old = Output(left[0]), let new = Output(right[0]) else { return false }
        return old.address == [UInt8](change.toBytes()) && old == new
    }

    /// An output without its coin.
    private struct Output: Equatable {
        let address: [UInt8]
        let rest: String

        init?(_ node: CBORNode) {
            guard let entries = node.mapEntries, let first = entries.first(where: { key($0.key) == 0 })?.value,
                case .byteString(let address, _) = first
            else { return nil }
            self.address = address
            rest = text(.map(entries.filter { key($0.key) != 0 }.map { entry in
                guard key(entry.key) == 1 else { return entry }
                // [coin, assets], or the coin alone.
                return (entry.key, entry.value.arrayItems.flatMap { $0.count == 2 ? $0[1] : nil } ?? .map([]))
            }))
        }
    }

    private struct Parts {
        var body: [UInt64: CBORNode] = [:]
        var outputs: [CBORNode] = []
        var witnesses: [UInt64: CBORNode] = [:]
        var redeemers: [String]
        var isValid = true
        var metadata = ""
        var collateralReturn: [UInt8]?

        init(_ bytes: Data) throws {
            let decoding = CBORNode.decodeAnnotated([UInt8](bytes))
            guard decoding.error == nil, let items = decoding.root?.node?.arrayItems, items.count >= 3,
                let body = items[0].mapEntries, let witnesses = items[1].mapEntries
            else { throw WitnessError.notATransaction }
            for (name, value) in body {
                guard let name = key(name) else { continue }
                self.body[name] = normalized(value, isSet: [0, 13, 14, 18].contains(name))
            }
            outputs = (self.body[1]?.arrayItems ?? []).map(output)
            if let returned = self.body[16].map(output)?.mapEntries?.first(where: { key($0.key) == 0 })?.value, case .byteString(let address, _) = returned {
                collateralReturn = address
            }
            for (name, value) in witnesses {
                guard let name = key(name), name != 5 else { continue }
                self.witnesses[name] = normalized(value, isSet: true)
            }
            // Their execution units are worked out again.
            redeemers = try TransactionValidation.redeemerData(bytes)
            if items.count >= 4 {
                if case .bool(let flag) = items[2] { isValid = flag }
                metadata = text(normalized(items[3], isSet: false))
            } else {
                metadata = text(normalized(items[2], isSet: false))
            }
        }
    }

    private static func key(_ node: CBORNode) -> UInt64? {
        if case .unsigned(let value) = node { return value }
        return nil
    }

    /// An output as a map, whichever way it is written.
    private static func output(_ node: CBORNode) -> CBORNode {
        guard let items = node.arrayItems, items.count >= 2 else { return node }
        var entries: [(key: CBORNode, value: CBORNode)] = [(.unsigned(0), items[0]), (.unsigned(1), items[1])]
        if items.count > 2 { entries.append((.unsigned(2), .array([.unsigned(0), items[2]]))) }
        return .map(entries)
    }

    /// `node` without set tags, with definite lengths and ordered maps. A set
    /// is ordered too.
    private static func normalized(_ node: CBORNode, isSet: Bool) -> CBORNode {
        switch node {
        case .tagged(let item) where item.tag == 258:
            return normalized(item.content, isSet: isSet)
        case .tagged(let item):
            return .tagged(item.tag, normalized(item.content, isSet: false))
        case .array(let array):
            let items = array.items.map { normalized($0, isSet: false) }
            return .array(isSet ? items.sorted { text($0) < text($1) } : items)
        case .map(let map):
            let entries = map.entries.map { (key: normalized($0.key, isSet: false), value: normalized($0.value, isSet: false)) }
            return .map(entries.sorted { text($0.key) < text($1.key) })
        case .byteString(let bytes, _): return .bytes(bytes)
        case .textString(let string, _): return .text(string)
        default: return node
        }
    }

    /// A text that is equal exactly when two nodes are.
    private static func text(_ node: CBORNode) -> String {
        switch node {
        case .unsigned(let value): "u\(value)"
        case .negative(let value): "n\(value)"
        case .byteString(let bytes, _): "h" + TxDocumentCodec.hex(Data(bytes))
        case .textString(let string, _): "t\(string.utf8.count):\(string)"
        case .array(let array): "[" + array.items.map(text).joined(separator: ",") + "]"
        case .map(let map): "{" + map.entries.map { text($0.key) + ":" + text($0.value) }.joined(separator: ",") + "}"
        case .tagged(let item): "#\(item.tag)(\(text(item.content)))"
        case .float(let value, _): "f\(value.bitPattern)"
        case .simple(let value): "s\(value)"
        case .bool(let flag): flag ? "true" : "false"
        case .null: "null"
        case .undefined: "undefined"
        }
    }
}

extension Optional {
    static func both<A, B>(_ first: A?, _ second: B?) -> (A, B)? where Wrapped == (A, B) {
        guard let first, let second else { return nil }
        return (first, second)
    }
}

extension TransactionValidation {
    /// Each redeemer's purpose and data, without its execution units.
    static func redeemerData(_ bytes: Data) throws -> [String] {
        try PhaseTwo.redeemers(of: decode(bytes)).map { "\($0.tag.map { $0.description() } ?? "?") \($0.index) \(try $0.data.toCBORData().hex)" }.sorted()
    }
}
