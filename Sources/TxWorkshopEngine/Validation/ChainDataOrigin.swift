import Foundation
import TxWorkshopCore

/// Which chain data this app fetched itself since the window opened.
///
/// Chain data that came with a document is only what the document says: its
/// maker could have written anything, a recent date included. So what was
/// fetched is remembered here, in memory, by its content, and never written
/// to the document, which could claim it falsely.
public struct FetchedChainData: Sendable, Equatable {
    public enum Origin: Sendable, Equatable {
        /// Fetched here, from the person's provider.
        case fetched
        /// Came with the document, or was entered by hand.
        case document
    }

    private var utxos: Set<String> = []
    private var parameters: Set<String> = []
    private var ledgerStates: Set<String> = []
    private var slots: Set<String> = []
    private var tokens: Set<String> = []

    public init() {}

    /// Remembers what ``ChainDataFetcher/fetch(transaction:provider:apiKey:keeping:)``
    /// returned: all of it but the token names, which it only kept.
    public mutating func record(fetched snapshot: ChainContextSnapshot, network: CardanoNetwork?) {
        record(utxos: snapshot.utxos, network: network)
        recordChain(snapshot, keptLedgerState: false, network: network)
    }

    /// Remembers what ``ChainDataFetcher/fetchChain(provider:apiKey:keeping:)``
    /// returned: the parameters and the tip. The UTxOs and token names of
    /// `previous` were only kept, and so was its ledger state but for the epoch
    /// and era.
    public mutating func record(chain snapshot: ChainContextSnapshot, keeping previous: ChainContextSnapshot?, network: CardanoNetwork?) {
        let kept = previous?.ledgerState.map { !ledgerStates.contains(Self.key($0.base64EncodedString(), network)) } ?? false
        recordChain(snapshot, keptLedgerState: kept, network: network)
    }

    private mutating func recordChain(_ snapshot: ChainContextSnapshot, keptLedgerState: Bool, network: CardanoNetwork?) {
        if let data = snapshot.protocolParameters { parameters.insert(Self.key(data.base64EncodedString(), network)) }
        if let slot = snapshot.tipSlot { slots.insert(Self.key(String(slot), network)) }
        if !keptLedgerState, let data = snapshot.ledgerState { ledgerStates.insert(Self.key(data.base64EncodedString(), network)) }
    }

    public mutating func record(utxos hexes: [String], network: CardanoNetwork?) {
        for hex in hexes { utxos.insert(Self.key(hex.lowercased(), network)) }
    }

    public mutating func record(tokens infos: [TokenInfo], network: CardanoNetwork?) {
        for info in infos { tokens.insert(Self.key(Self.text(info), network)) }
    }

    public func origin(ofUTxO hex: String, network: CardanoNetwork?) -> Origin {
        utxos.contains(Self.key(hex.lowercased(), network)) ? .fetched : .document
    }

    public func origin(ofToken info: TokenInfo, network: CardanoNetwork?) -> Origin {
        tokens.contains(Self.key(Self.text(info), network)) ? .fetched : .document
    }

    public func origin(ofParameters data: Data, network: CardanoNetwork?) -> Origin {
        parameters.contains(Self.key(data.base64EncodedString(), network)) ? .fetched : .document
    }

    /// `.fetched` only when every part of `snapshot` was fetched here.
    public func origin(of snapshot: ChainContextSnapshot, network: CardanoNetwork?) -> Origin {
        let all = snapshot.utxos.allSatisfy { origin(ofUTxO: $0, network: network) == .fetched }
            && (snapshot.tokens ?? []).allSatisfy { origin(ofToken: $0, network: network) == .fetched }
            && snapshot.protocolParameters.map { origin(ofParameters: $0, network: network) == .fetched } ?? true
            && snapshot.ledgerState.map { ledgerStates.contains(Self.key($0.base64EncodedString(), network)) } ?? true
            && snapshot.tipSlot.map { slots.contains(Self.key(String($0), network)) } ?? true
        return all ? .fetched : .document
    }

    /// The inputs (`<transaction id>#<index>`) whose every UTxO in `known`
    /// was fetched here.
    public func fetchedInputs(among known: [String], network: CardanoNetwork?) -> Set<String> {
        var fetched: Set<String> = []
        var others: Set<String> = []
        for hex in known {
            guard let id = TransactionComposer.describe(utxoHex: hex)?.id else { continue }
            if origin(ofUTxO: hex, network: network) == .fetched { fetched.insert(id) } else { others.insert(id) }
        }
        return fetched.subtracting(others)
    }

    /// The subjects (policy and asset name, hex) among `tokens` whose every
    /// name came from the token registry here.
    public func fetchedTokens(among tokens: [TokenInfo], network: CardanoNetwork?) -> Set<String> {
        let others = tokens.filter { origin(ofToken: $0, network: network) == .document }.map(\.subject)
        return Set(tokens.map(\.subject)).subtracting(others)
    }

    private static func key(_ value: String, _ network: CardanoNetwork?) -> String { "\(network?.id ?? "-")|\(value)" }

    private static func text(_ info: TokenInfo) -> String {
        [info.subject, info.name ?? "", info.ticker ?? "", info.decimals.map(String.init) ?? ""].joined(separator: "\u{1f}")
    }
}
