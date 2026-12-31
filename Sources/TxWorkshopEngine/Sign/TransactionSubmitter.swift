import Foundation
import SwiftCardanoChain
import SwiftCardanoCore
import TxWorkshopCore

/// Submits a signed transaction through a provider, and asks whether it is
/// on chain yet.
public struct TransactionSubmitter: Sendable {
    public typealias ContextMaker = TransactionFetcher.ContextMaker

    private let makeContext: ContextMaker

    public init(makeContext: @escaping ContextMaker = { try await ChainContextFactory().makeContext(for: $0, apiKey: $1) }) {
        self.makeContext = makeContext
    }

    /// Submits `bytes` exactly as they are, returning their transaction id.
    /// Throws ``SubmitError/differentID(expected:reported:)`` when the
    /// provider took them but reports another id.
    public func submit(_ bytes: Data, provider: ProviderConfiguration, apiKey: String?) async throws -> String {
        guard let id = try TransactionValidation.decode(bytes).id?.payload.hex else { throw WitnessError.notATransaction }
        let chain = try await makeContext(provider, apiKey)
        let reported: String
        do {
            reported = try await chain.submitTxCBOR(cbor: bytes).trimmingCharacters(in: CharacterSet(charactersIn: "\"").union(.whitespacesAndNewlines))
        } catch {
            throw SubmitError.refused(String(describing: error))
        }
        guard reported.lowercased() == id else { throw SubmitError.differentID(expected: id, reported: reported) }
        return id
    }

    /// Whether transaction `id` is on chain: its first output exists (spent
    /// or not), or the provider can look the transaction up.
    public func isOnChain(_ id: String, provider: ProviderConfiguration, apiKey: String?) async throws -> Bool {
        guard let input = TransactionValidation.input("\(id)#0") else { throw SubmitError.badID(id) }
        let chain = try await makeContext(provider, apiKey)
        if (try? await chain.utxo(input: input)) != nil { return true }
        return (try? await chain.transactionCBOR(hash: input.transactionId)) != nil
    }
}

public enum SubmitError: Error, Sendable, Equatable, CustomStringConvertible {
    case refused(String)
    case badID(String)
    /// The provider answered with an id that is not the transaction's own.
    case differentID(expected: String, reported: String)

    public var description: String {
        switch self {
        case .refused(let reason): "The provider did not accept it: \(reason) If the server or the connection failed, it may still have gone out: look for it on the chain before you build another."
        case .badID(let id): "\(id) is not a transaction id."
        case .differentID(let expected, let reported):
            "The provider answered with the id \(reported.prefix(80)), but this transaction's id is \(expected). It may have been submitted: look for \(expected) on the chain before you submit again."
        }
    }
}
