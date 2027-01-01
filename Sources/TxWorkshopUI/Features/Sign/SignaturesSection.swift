import SwiftUI
import TxWorkshopCore
import TxWorkshopEngine

/// The signatures the transaction needs, which it has, and the stored keys
/// that can make the rest.
struct SignaturesSection: View {
    let needed: RequiredSignatures
    let keys: [StoredSigningKey]
    /// The inputs whose owner this app looked up itself; for the others the
    /// document's word is all there is.
    let fetchedInputs: Set<String>
    let isChecking: Bool
    let onSign: (StoredSigningKey, [String]) -> Void
    let onRemoveInvalid: () -> Void

    private var missing: [String] { needed.signers.filter { !$0.isSigned }.map(\.keyHash) }

    var body: some View {
        Section {
            ForEach(needed.signers) { signer in
                HStack(alignment: .firstTextBaseline) {
                    Image(systemName: signer.isSigned ? "checkmark.seal.fill" : "seal")
                        .foregroundStyle(signer.isSigned ? TWColor.success : TWColor.secondaryText)
                        .accessibilityLabel(signer.isSigned ? Text("Signed", bundle: #bundle) : Text("Not signed", bundle: #bundle))
                    VStack(alignment: .leading, spacing: TWSpacing.xxs) {
                        CopyableBytes(signer.keyHash)
                        Text(verbatim: signer.reasons.joined(separator: "; "))
                            .font(.caption)
                            .foregroundStyle(TWColor.secondaryText)
                        if !signer.inputs.isEmpty {
                            if fetchedInputs.isSuperset(of: signer.inputs) {
                                Text("Owner of the inputs fetched", bundle: #bundle)
                                    .font(.caption)
                                    .foregroundStyle(TWColor.secondaryText)
                            } else {
                                Text("Owner of the inputs from the document, not checked yet", bundle: #bundle)
                                    .font(.caption)
                                    .foregroundStyle(TWColor.warning)
                            }
                        }
                        if let key = keys.first(where: { $0.keyHashes.contains(signer.keyHash) }) {
                            Text("Held by \(key.name)", bundle: #bundle)
                                .font(.caption)
                        }
                    }
                }
                .accessibilityElement(children: .combine)
            }
            if !needed.unresolvedInputs.isEmpty {
                Label {
                    Text(AttributedString(localized: "^[\(needed.unresolvedInputs.count) input](inflect: true) not looked up, so some signers may be missing from this list. Fetch chain data in Validate.", bundle: #bundle))
                } icon: {
                    Image(systemName: "exclamationmark.triangle")
                }
                .labelStyle(.status(TWColor.warning))
            }
            if !needed.invalidWitnesses.isEmpty {
                ForEach(needed.invalidWitnesses.map(InvalidSignature.init)) { invalid in
                    Label {
                        VStack(alignment: .leading, spacing: TWSpacing.xxs) {
                            Text("Not a valid signature of this transaction", bundle: #bundle)
                            CopyableBytes(invalid.keyHash)
                        }
                    } icon: {
                        Image(systemName: "xmark.seal")
                    }
                    .labelStyle(.status(TWColor.failure))
                }
                Button(role: .destructive, action: onRemoveInvalid) {
                    Label {
                        Text("Remove Invalid Signatures", bundle: #bundle)
                    } icon: {
                        Image(systemName: "trash")
                    }
                    .contentShape(.rect)
                }
                .accessibilityIdentifier("removeInvalidSignatures")
            }
            ForEach(keys.filter { !Set(missing).isDisjoint(with: $0.keyHashes) }) { key in
                Button {
                    onSign(key, missing)
                } label: {
                    Label {
                        Text("Sign with \(key.name)", bundle: #bundle)
                    } icon: {
                        Image(systemName: "signature")
                    }
                    .contentShape(.rect)
                }
                .disabled(isChecking)
            }
        } header: {
            Text("Signatures", bundle: #bundle)
        } footer: {
            if needed.isComplete {
                Text("Every signature it needs is here.", bundle: #bundle)
            } else if !needed.extraWitnesses.isEmpty {
                Text("It also carries signatures nothing asks for.", bundle: #bundle)
            }
        }
    }
}

/// A signature that does not verify. Its key is often a signer's too, and the
/// Mac shows one row twice when two in a section share an identity.
private struct InvalidSignature: Identifiable {
    let keyHash: String
    var id: String { "invalid \(keyHash)" }
}
