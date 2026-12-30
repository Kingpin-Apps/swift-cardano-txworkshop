import SwiftUI
import TxWorkshopCore
import TxWorkshopEngine

/// What else signing the transaction agrees to: the collateral it can lose,
/// ada given to the treasury, the keys it asks for, and the flag that says
/// its scripts fail.
struct TermsSection: View {
    let inspection: TransactionInspection

    private var isEmpty: Bool {
        let view = inspection.view
        return view.isValid && view.networkId == nil && view.treasuryDonation == nil && inspection.collateralInputs.isEmpty
            && view.totalCollateral == nil && inspection.requiredSigners.isEmpty && inspection.outputsOnAnotherNetwork.isEmpty
    }

    var body: some View {
        if !isEmpty {
            Section {
                let view = inspection.view
                if !inspection.outputsOnAnotherNetwork.isEmpty {
                    warning(Text(AttributedString(localized: "^[\(inspection.outputsOnAnotherNetwork.count) output](inflect: true) on another network than the rest of the transaction.", bundle: #bundle)))
                }
                if !view.isValid {
                    warning(Text("Marked as failing: its collateral is taken, and nothing else in it happens.", bundle: #bundle))
                }
                if !inspection.collateralInputs.isEmpty || view.totalCollateral != nil {
                    TWFieldRow(LocalizedStringResource("Collateral at risk", bundle: #bundle)) {
                        if let risk = inspection.collateralAtRisk {
                            Text(verbatim: TWFormat.ada(risk)).font(TWFont.figure)
                        } else {
                            Text("Unknown until its inputs are looked up", bundle: #bundle)
                        }
                    }
                }
                if let donation = view.treasuryDonation {
                    TWFieldRow(LocalizedStringResource("Treasury donation", bundle: #bundle)) {
                        Text(verbatim: TWFormat.ada(donation)).font(TWFont.figure)
                    }
                }
                if let id = view.networkId {
                    TWFieldRow(LocalizedStringResource("Network id", bundle: #bundle)) {
                        Text(id == 1 ? "\(id) (mainnet)" : "\(id) (a test network)", bundle: #bundle)
                    }
                }
                if !inspection.requiredSigners.isEmpty {
                    TWFieldRow(LocalizedStringResource("Required signers", bundle: #bundle)) {
                        VStack(alignment: .trailing, spacing: TWSpacing.xxs) {
                            ForEach(inspection.requiredSigners, id: \.self) { CopyableBytes($0) }
                        }
                    }
                }
            } header: {
                Text("Also agreed to", bundle: #bundle)
            }
        }
    }

    private func warning(_ text: Text) -> some View {
        Label {
            text
        } icon: {
            Image(systemName: "exclamationmark.triangle")
        }
        .labelStyle(.status(TWColor.warning))
    }
}
