import Foundation
import Testing
import TxWorkshopCore

@testable import TxWorkshopEngine
@testable import TxWorkshopUI

@Suite("The Overview's one line")
struct TransactionDescriptionTests {
    static let a = "addr1q" + String(repeating: "a", count: 90) + "sender01"
    static let b = "addr1q" + String(repeating: "b", count: 90) + "payee001"

    static func story(
        _ actions: [TransactionStory.Action] = [], _ kind: TransactionStory.Payment.Kind = .transfer, from: [String] = [a], to: [String] = [b],
        lovelace: UInt64 = 10_500_000, assets: [AssetDetail] = [], newKeys: UInt64 = 0
    ) -> TransactionStory {
        TransactionStory(
            actions: actions, payment: .init(kind: kind, senders: from, receivers: to, lovelace: lovelace, assets: assets), lovelaceToNewKeys: newKeys
        )
    }

    static func headline(_ story: TransactionStory) -> String {
        TransactionDescription.headline(for: story).replacing("\u{00A0}", with: " ")
    }

    @Test("A transfer names both ends and the amount")
    func transfer() {
        #expect(Self.headline(Self.story()) == "Transfers ₳ 10.5 from addr1qaaaaaa…sender01 to addr1qbbbbbb…payee001")
        #expect(Self.headline(Self.story(to: [Self.b, "addr1x"])) == "Transfers ₳ 10.5 from addr1qaaaaaa…sender01 to 2 addresses")
    }

    @Test("A protocol's order is a title")
    func order() {
        let order = TransactionStory.Action.placesOrder(protocolName: "Minswap", order: .withdraw, payee: nil, canceller: nil)
        #expect(Self.headline(Self.story([order], .returnsToSender, to: [])) == "Minswap LP withdraw order")
        #expect(Self.headline(Self.story([order])) == "Minswap LP withdraw order; also sends ₳ 10.5 to addr1qbbbbbb…payee001")
        let strangers = TransactionStory.Action.placesOrder(protocolName: "Minswap", order: .swap, payee: Self.b, canceller: nil)
        #expect(Self.headline(Self.story([strangers], .returnsToSender, to: [])) == "Minswap swap order that pays addr1qbbbbbb…payee001")
    }

    @Test("However much it does, a payment to someone else is named, and the rest counted")
    func manyActions() {
        let many: [TransactionStory.Action] = [
            .votes(vote: "yes", role: "drep", action: "aa#0"), .donates(1_000_000), .withdrawsRewards(2_000_000, accounts: 1), .runsScripts(2),
        ]
        #expect(Self.headline(Self.story(many)) == "Votes Yes on aa#0, gives ₳ 1 to the treasury, sends ₳ 10.5 to addr1qbbbbbb…payee001, and does 2 more things")
    }

    @Test("What can't be known is said")
    func caveats() throws {
        let order = TransactionStory.Action.placesOrder(protocolName: "Minswap", order: .swap, payee: nil, canceller: nil)
        let unknown = Self.story([order], .unknownChange, from: [], lovelace: 95_000_000)
        let caveat = try #require(TransactionDescription.caveat(for: unknown, isLookedUp: false)).replacing("\u{00A0}", with: " ")
        #expect(caveat.hasPrefix("It also sends ₳ 95 to 1 address. Its inputs are not looked up"))
        #expect(TransactionDescription.caveat(for: Self.story(), isLookedUp: true) == nil)
        #expect(TransactionDescription.caveat(for: Self.story(), isLookedUp: false)?.contains("not checked yet") == true)
        #expect(TransactionDescription.caveat(for: Self.story(newKeys: 5_000_000), isLookedUp: true)?.contains("another payment key") == true)
    }
}
