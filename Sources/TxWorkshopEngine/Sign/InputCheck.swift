import Foundation
import SwiftCardanoChain
import SwiftCardanoCore
import TxWorkshopCore

/// Looks up what a transaction spends, puts up as collateral and reads, just
/// before it is signed.
///
/// A document's chain data says whose inputs they are and what they hold, and
/// whoever made the document could have written anything there. So before a
/// signature the person's own provider is asked again, and what it says is
/// compared with what the document showed them.
public struct InputCheck: Sendable {
    public typealias ContextMaker = TransactionFetcher.ContextMaker

    public enum Outcome: Sendable, Equatable {
        /// The provider says what the document says.
        case confirmed(utxos: [String])
        /// The provider says something else, or knows an input the document
        /// did not. Do not sign: use `utxos` and show the changes.
        case changed(utxos: [String], changes: [Change])
        /// Some inputs, or all, could not be looked up. Sign only when the
        /// person says so, knowing that. `utxos` are those that were found.
        case unchecked(reason: Reason, inputs: [String], utxos: [String])
    }

    public enum Reason: Sendable, Equatable {
        case noProvider
        /// The provider could not be asked.
        case failed(String)
        /// The provider does not know these inputs. One that only sees
        /// unspent outputs says this of spent ones.
        case notFound
    }

    /// One input the document was wrong about.
    public struct Change: Sendable, Equatable, Identifiable {
        public enum Difference: Sendable, Equatable {
            case address(document: String, fetched: String)
            case lovelace(document: UInt64, fetched: UInt64)
            case assets
            case datum
            case script
            /// It is already spent, so the transaction can't be submitted.
            case spent
            /// The document did not hold it.
            case notInDocument(address: String, lovelace: UInt64)
        }

        /// `<transaction id>#<index>`.
        public let id: String
        public let differences: [Difference]
    }

    private let resolver: InputResolver

    public init(makeContext: @escaping ContextMaker = { try await ChainContextFactory().makeContext(for: $0, apiKey: $1) }) {
        resolver = InputResolver(makeContext: makeContext)
    }

    /// Checks `transaction`'s inputs against `known`, the document's UTxOs
    /// (CBOR hex). `spent` lists the inputs the document already shows as
    /// spent.
    public func check(
        _ transaction: Data, known: [String], spent: [String] = [], provider: ProviderConfiguration?, apiKey: String?
    ) async throws -> Outcome {
        let inputs = try Self.inputs(of: transaction)
        guard let provider else { return .unchecked(reason: .noProvider, inputs: inputs, utxos: []) }
        let resolved: ResolvedInputs
        do {
            resolved = try await resolver.resolve(transaction: transaction, provider: provider, apiKey: apiKey)
        } catch ResolveError.failed(let reason) {
            return .unchecked(reason: .failed(reason), inputs: inputs, utxos: [])
        }

        // Only the inputs asked about, whatever the provider sent.
        let asked = Set(inputs)
        let fetched = try resolved.utxos.map(TransactionComposer.utxo).filter { asked.contains(InputResolver.id($0.input)) }
        let documents = Dictionary(grouping: known.compactMap { try? TransactionComposer.utxo($0) }) { InputResolver.id($0.input) }
        let changes = fetched.compactMap { utxo -> Change? in
            let id = InputResolver.id(utxo.input)
            var differences: [Change.Difference] = []
            if let shown = documents[id] {
                // Every copy the document holds must be right.
                for copy in shown {
                    for difference in Self.differences(copy.output, utxo.output) where !differences.contains(difference) {
                        differences.append(difference)
                    }
                }
            } else {
                differences.append(.notInDocument(address: Self.text(utxo.output.address), lovelace: UInt64(clamping: utxo.output.amount.coin)))
            }
            if resolved.spent.contains(id), !spent.contains(id) { differences.append(.spent) }
            return differences.isEmpty ? nil : Change(id: id, differences: differences)
        }
        let utxos = try fetched.map { try $0.toCBORData().hex }
        guard changes.isEmpty else { return .changed(utxos: utxos, changes: changes) }
        let found = Set(fetched.map { InputResolver.id($0.input) })
        let missing = inputs.filter { !found.contains($0) }
        guard missing.isEmpty else { return .unchecked(reason: .notFound, inputs: missing, utxos: utxos) }
        return .confirmed(utxos: utxos)
    }

    /// The inputs, collateral and reference inputs of a transaction, once each.
    static func inputs(of transaction: Data) throws -> [String] {
        let body = try TransactionValidation.decode(transaction).transactionBody
        var seen: Set<String> = []
        return (body.inputs.asArray + (body.collateral?.asList ?? []) + (body.referenceInputs?.asList ?? []))
            .map(InputResolver.id).filter { seen.insert($0).inserted }
    }

    private static func text(_ address: Address) -> String {
        (try? address.toBech32()) ?? address.toBytes().hex
    }

    /// What two outputs hold differently, whichever format each is written in.
    private static func differences(_ document: TransactionOutput, _ fetched: TransactionOutput) -> [Change.Difference] {
        var found: [Change.Difference] = []
        if document.address.toBytes() != fetched.address.toBytes() {
            found.append(.address(document: text(document.address), fetched: text(fetched.address)))
        }
        if document.amount.coin != fetched.amount.coin {
            found.append(.lovelace(document: UInt64(clamping: document.amount.coin), fetched: UInt64(clamping: fetched.amount.coin)))
        }
        if assets(document) != assets(fetched) { found.append(.assets) }
        if datum(document) != datum(fetched) { found.append(.datum) }
        if script(document) != script(fetched) { found.append(.script) }
        return found
    }

    private static func assets(_ output: TransactionOutput) -> [String: String] {
        var assets: [String: String] = [:]
        for (policy, names) in output.amount.multiAsset.data {
            for (name, quantity) in names.data where quantity != 0 {
                assets["\(policy.payload.hex).\(name.payload.hex)"] = String(quantity)
            }
        }
        return assets
    }

    /// `inline` or `hash` and the datum's hash, or `nil` without one.
    private static func datum(_ output: TransactionOutput) -> String? {
        if let hash = output.datumHash { return "hash \(hash.payload.hex)" }
        switch output.datumOption?.datum {
        case .datumHash(let hash)?: return "hash \(hash.payload.hex)"
        case .data(let data)?: return "inline \((try? datumHash(datum: .plutusData(data)).payload.hex) ?? "?")"
        case nil: return nil
        }
    }

    private static func script(_ output: TransactionOutput) -> String? {
        output.script.map { (try? scriptHash(script: $0).payload.hex) ?? "?" }
    }
}

extension TxDocumentContent {
    /// Puts `fetched` UTxOs (CBOR hex) in place of whatever the document held
    /// for the same outputs, in its chain data and its build form.
    public mutating func replaceUTxOs(with fetched: [String], spent: [String] = []) {
        func id(_ hex: String) -> String? { TransactionComposer.describe(utxoHex: hex)?.id }
        let ids = Set(fetched.compactMap(id))
        guard !ids.isEmpty else { return }
        var snapshot = chainContext ?? ChainContextSnapshot(fetchedAt: .now, utxos: [])
        snapshot.utxos = snapshot.utxos.filter { id($0).map(ids.contains) != true } + fetched
        snapshot.spentInputs = (snapshot.spentInputs ?? []).filter { !ids.contains($0) } + spent
        chainContext = snapshot
        if var recipe {
            let byID = Dictionary(fetched.compactMap { hex in id(hex).map { ($0, hex) } }, uniquingKeysWith: { first, _ in first })
            recipe.utxos = recipe.utxos.map { hex in id(hex).flatMap { byID[$0] } ?? hex }
            self.recipe = recipe
        }
    }
}
