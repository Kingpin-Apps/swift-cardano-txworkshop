import BigInt
import Foundation
import SwiftCardanoCore
import SwiftCardanoUPLC
import TxWorkshopCore

/// What a transaction costs, seen from outside its document: whether its fee
/// is out of the ordinary, and how much ada leaves with it.
public enum FeeCheck {
    /// A fee well above what a transaction like this costs.
    public struct UnusualFee: Sendable, Equatable {
        public let fee: UInt64
        /// About what it would cost on mainnet today.
        public let usual: UInt64
    }

    /// The fee of `bytes` when it is unusually high, else `nil`. Measured
    /// against mainnet's prices, not the document's protocol parameters, which
    /// may be wrong. `utxos` (CBOR hex) tell the size of reference scripts.
    public static func unusualFee(_ bytes: Data, utxos: [String] = []) -> UnusualFee? {
        guard let transaction = try? TransactionValidation.decode(bytes) else { return nil }
        let body = transaction.transactionBody
        // Capped at what one transaction may use, so units declared too high
        // don't make a high fee look usual.
        let units = PhaseTwo.redeemers(of: transaction).compactMap(\.exUnits)
        let memory = min(units.reduce(0.0) { $0 + Double($1.mem) }, 17_000_000)
        let steps = min(units.reduce(0.0) { $0 + Double($1.steps) }, 10_000_000_000)
        // With room for the signature an unsigned transaction still lacks.
        var usual = 155_381 + 44 * Double(bytes.count + 110)
        usual += 0.0577 * memory + 0.0000721 * steps
        let read = Set((body.inputs.asArray + (body.referenceInputs?.asList ?? [])).map(InputResolver.id))
        var seen: Set<String> = []
        let scriptBytes = utxos.compactMap { try? TransactionComposer.utxo($0) }
            .filter { read.contains(InputResolver.id($0.input)) && seen.insert(InputResolver.id($0.input)).inserted }
            .reduce(0.0) { $0 + Double(size($1.output.script)) }
        usual += referenceScriptFee(scriptBytes)
        let fee = Double(body.fee)
        // An ada of room: change too small for an output goes to the fee.
        guard fee > usual * 2, fee > usual + 1_000_000 else { return nil }
        return UnusualFee(fee: UInt64(body.fee), usual: UInt64(usual))
    }

    /// The ada that leaves the addresses a transaction spends from.
    public struct Outflow: Sendable, Equatable {
        public let lovelace: UInt64
        /// Whether every input is known. When not, change can't be told from
        /// a payment and `lovelace` counts every output and the fee.
        public let isExact: Bool
    }

    /// How much ada leaves: what the inputs hold less what returns to their
    /// addresses, so payments, the fee, deposits and donations.
    public static func outflow(_ bytes: Data, utxos: [String]) throws -> Outflow {
        let body = try TransactionValidation.decode(bytes).transactionBody
        let known = Dictionary(
            utxos.compactMap { hex in (try? TransactionComposer.utxo(hex)).map { (InputResolver.id($0.input), $0) } },
            uniquingKeysWith: { first, _ in first }
        )
        let spent = body.inputs.asArray.compactMap { known[InputResolver.id($0)] }
        guard spent.count == body.inputs.asArray.count else {
            let all = body.outputs.reduce(BigInt(body.fee)) { $0 + $1.amount.coin }
            return Outflow(lovelace: UInt64(clamping: all), isExact: false)
        }
        let own = Set(spent.map { $0.output.address.toBytes() })
        let brought = spent.reduce(BigInt(0)) { $0 + $1.output.amount.coin }
        let returned = body.outputs.filter { own.contains($0.address.toBytes()) }.reduce(BigInt(0)) { $0 + $1.amount.coin }
        return Outflow(lovelace: UInt64(clamping: max(brought - returned, 0)), isExact: true)
    }

    private static func size(_ script: ScriptType?) -> Int {
        switch script {
        case .plutusV1Script(let plutus)?: plutus.data.count
        case .plutusV2Script(let plutus)?: plutus.data.count
        case .plutusV3Script(let plutus)?: plutus.data.count
        case .nativeScript(let native)?: (try? native.toCBORData().count) ?? 0
        case nil: 0
        }
    }

    /// 15 lovelace a byte, a fifth more for each further 25,600 bytes.
    private static func referenceScriptFee(_ bytes: Double) -> Double {
        var (left, price, fee) = (min(bytes, 1_000_000), 15.0, 0.0)
        while left > 0 {
            fee += min(left, 25_600) * price
            left -= 25_600
            price *= 1.2
        }
        return fee
    }
}
