import SwiftCardanoExplorers
import SwiftUI
import TxWorkshopCore
import TxWorkshopEngine

extension EnvironmentValues {
    /// The assets (policy and name, hex) the token registry named here, rather
    /// than the document's chain data.
    @Entry var fetchedTokens: Set<String> = []
}

/// A native asset: its readable name, fingerprint and quantity.
struct AssetRow: View {
    let asset: AssetDetail
    @Environment(\.horizontalSizeClass) private var sizeClass
    @Environment(\.fetchedTokens) private var fetchedTokens

    var body: some View {
        Group {
            if sizeClass == .compact {
                // A large quantity beside the ids would break mid-number: it
                // gets a line of its own.
                VStack(alignment: .leading, spacing: TWSpacing.xxs) {
                    HStack(alignment: .firstTextBaseline) {
                        names
                        Spacer()
                        explorerLink
                    }
                    amount.frame(maxWidth: .infinity, alignment: .trailing)
                    identifiers
                }
            } else {
                HStack(alignment: .firstTextBaseline) {
                    VStack(alignment: .leading, spacing: TWSpacing.xxs) {
                        names
                        identifiers
                    }
                    Spacer()
                    explorerLink
                    amount
                }
            }
        }
        .accessibilityElement(children: .contain)
    }

    private var names: some View {
        VStack(alignment: .leading, spacing: TWSpacing.xxs) {
            Text(verbatim: title)
                .lineLimit(1)
                .truncationMode(.middle)
            if let caption {
                Text(caption)
                    .font(.caption)
                    .foregroundStyle(TWColor.secondaryText)
            }
        }
    }

    @ViewBuilder private var identifiers: some View {
        if let fingerprint = asset.fingerprint {
            CopyableBytes(fingerprint)
                .foregroundStyle(TWColor.secondaryText)
        }
        CopyableBytes(asset.policyID)
            .foregroundStyle(TWColor.secondaryText)
    }

    private var explorerLink: some View {
        ExplorerLinkButton(item: ExplorerItem.asset(policy: asset.policyID, name: asset.assetNameHex))
    }

    private var amount: some View {
        quantity
            .font(TWFont.figure)
            .lineLimit(1)
            .minimumScaleFactor(0.75)
            .foregroundStyle(asset.quantityValue < 0 ? TWColor.failure : Color.primary)
    }

    private var title: String {
        asset.displayName ?? asset.assetName ?? (asset.assetNameHex.isEmpty ? "—" : asset.assetNameHex)
    }

    /// Where the name came from, and what a CIP-67 label says the asset is.
    private var caption: AttributedString? {
        var parts: [String] = []
        if let label = asset.cip67Label { parts.append(Self.meaning(ofLabel: label)) }
        switch asset.nameSource {
        case .cip25?: parts.append(String(localized: "Named in the transaction (CIP-25)", bundle: #bundle))
        case .registry? where fetchedTokens.contains(asset.registrySubject):
            parts.append(String(localized: "Named by the token registry", bundle: #bundle))
        case .registry?:
            parts.append(String(localized: "Named by the document, not looked up here", bundle: #bundle))
        case nil: break
        }
        return parts.isEmpty ? nil : AttributedString(parts.joined(separator: " · "))
    }

    @ViewBuilder private var quantity: some View {
        let ticker = asset.ticker.map { " \($0)" } ?? ""
        if let decimals = asset.decimals, decimals > 0 {
            let quantity = asset.quantityValue
            let value = Decimal(sign: quantity < 0 ? .minus : .plus, exponent: -decimals, significand: quantity.magnitude)
            Text("\(value, format: .number.precision(.fractionLength(decimals)))\(ticker)", bundle: #bundle)
        } else {
            Text("\(asset.quantityValue, format: .number)\(ticker)", bundle: #bundle)
        }
    }

    /// What CIP-68 says an asset with this CIP-67 label is.
    static func meaning(ofLabel label: Int) -> String {
        switch label {
        case 100: String(localized: "Reference NFT (CIP-68)", bundle: #bundle)
        case 222: String(localized: "NFT (CIP-68)", bundle: #bundle)
        case 333: String(localized: "Fungible token (CIP-68)", bundle: #bundle)
        case 444: String(localized: "Rich fungible token (CIP-68)", bundle: #bundle)
        default: String(localized: "CIP-67 label \(label)", bundle: #bundle)
        }
    }
}
