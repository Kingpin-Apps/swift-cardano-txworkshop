import Foundation
import Testing
import TxWorkshopCore
@testable import TxWorkshopEngine
@testable import TxWorkshopUI

/// A verdict is shown only for what it judged.
@MainActor
@Suite("Validation in a window")
struct ValidationSessionTests {
    static let outcome = ValidationOutcome(ranAt: .now, mode: .now, issues: [], redeemers: [])
    static let content = TxDocumentContent(
        transaction: Data([1]), network: .preprod, chainContext: ChainContextSnapshot(fetchedAt: Date(timeIntervalSince1970: 1), utxos: ["00"])
    )

    @Test("A verdict is dropped when the transaction, chain data or network changes")
    func subject() {
        let session = WorkshopSession()
        #expect(session.validation(for: Self.content) == nil)
        session.record(Self.outcome, for: .init(Self.content))
        #expect(session.validation(for: Self.content) == Self.outcome)

        var other = Self.content
        other.transaction = Data([2])
        #expect(session.validation(for: other) == nil)
        other = Self.content
        other.chainContext?.utxos = []
        #expect(session.validation(for: other) == nil)
        other = Self.content
        other.network = .mainnet
        #expect(session.validation(for: other) == nil)
        // Notes are not part of what was judged.
        other = Self.content
        other.notes = "x"
        #expect(session.validation(for: other) == Self.outcome)
    }
}
