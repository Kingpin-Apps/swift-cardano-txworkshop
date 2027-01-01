import SwiftCardanoExplorers
import SwiftCardanoTxValidator
import SwiftUI
import TxWorkshopCore
import TxWorkshopEngine

/// What is in the transaction, field by field: every hash, address and id,
/// with the amounts that go with them. The other sections say more of each.
struct SummaryRows: View {
    let inspection: TransactionInspection

    private var view: TransactionView { inspection.view }

    var body: some View {
        TWFieldRow(LocalizedStringResource("ID", bundle: #bundle)) {
            CopyableBytes(inspection.summary.id, font: TWFont.bytes, item: ExplorerItem.transaction(inspection.summary.id))
        }
        TWFieldRow(LocalizedStringResource("Fee", bundle: #bundle)) {
            Text(verbatim: TWFormat.ada(view.fee)).font(TWFont.figure)
        }
        SummaryField(title: LocalizedStringResource("Inputs", bundle: #bundle), items: Array(inspection.inputs.enumerated()), isSeparated: inspection.inputs.contains { $0.output != nil }) { position, input in
            SummaryInputLine(input: input, number: position)
        }
        SummaryField(title: LocalizedStringResource("Outputs", bundle: #bundle), items: Array(inspection.outputs.enumerated()), isSeparated: true) { position, output in
            SummaryOutputLine(output: output, number: position)
        }
        SummaryField(title: LocalizedStringResource("Minted & Burned", bundle: #bundle), items: inspection.mint, isSeparated: true, line: SummaryAssetLine.init)
        SummaryBodyRows(inspection: inspection)
        SummaryField(title: LocalizedStringResource("Reference Inputs", bundle: #bundle), items: Array(inspection.referenceInputs.enumerated()), isSeparated: inspection.referenceInputs.contains { $0.output != nil }) { position, input in
            SummaryInputLine(input: input, number: position)
        }
        SummaryField(title: LocalizedStringResource("Collateral", bundle: #bundle), items: Array(inspection.collateralInputs.enumerated()), isSeparated: inspection.collateralInputs.contains { $0.output != nil }) { position, input in
            SummaryInputLine(input: input, number: position)
        }
        SummaryField(
            title: LocalizedStringResource("Collateral Return", bundle: #bundle), items: inspection.collateralReturn.map { [$0] } ?? []
        ) { output in
            SummaryOutputLine(output: output)
        }
        SummaryScriptRows(inspection: inspection)
        SummaryField(title: LocalizedStringResource("Metadata", bundle: #bundle), items: inspection.metadata, isSeparated: true, line: SummaryMetadataLine.init)
        SummarySignatures(inspection: inspection)
        TWFieldRow(LocalizedStringResource("Era", bundle: #bundle)) {
            Text(verbatim: inspection.summary.possibleEras)
        }
        TWFieldRow(LocalizedStringResource("Size", bundle: #bundle)) {
            Text(Int64(inspection.summary.byteCount), format: .byteCount(style: .memory)).font(TWFont.figure)
        }
    }
}

/// Withdrawals, certificates, votes and proposals.
private struct SummaryBodyRows: View {
    let inspection: TransactionInspection
    @Environment(\.documentNetwork) private var network

    var body: some View {
        let view = inspection.view
        SummaryField(title: LocalizedStringResource("Withdrawals", bundle: #bundle), items: view.withdrawals, isSeparated: true) { withdrawal in
            SummaryLine(withdrawal.rewardAddress, item: ExplorerItem.account(withdrawal.rewardAddress), amount: TWFormat.ada(withdrawal.lovelace), title: String(localized: "Reward account", bundle: #bundle))
        }
        SummaryField(title: LocalizedStringResource("Certificates", bundle: #bundle), items: Array(view.certificates.enumerated()), isSeparated: true) { position, certificate in
            SummaryCertificateLine(
                certificate: certificate,
                fields: inspection.certificates.indices.contains(position) ? inspection.certificates[position].fields : []
            )
        }
        SummaryField(title: LocalizedStringResource("Votes", bundle: #bundle), items: view.votes, isSeparated: true) { vote in
            SummaryLine(
                vote.govActionId, item: ExplorerItem.governanceAction(vote.govActionId), amount: vote.vote.capitalized,
                title: String(localized: "Governance action", bundle: #bundle)
            ) {
                SummaryLine(vote.voter, item: ExplorerItem.voter(role: vote.voterRole, credential: vote.voter), title: Self.voter(vote.voterRole))
            }
        }
        SummaryField(title: LocalizedStringResource("Proposals", bundle: #bundle), items: view.proposals, isSeparated: true) { proposal in
            let fields = inspection.proposals.first { $0.index == proposal.index }?.fields ?? []
            VStack(alignment: .leading, spacing: TWSpacing.xs) {
                SummaryHeading(title: proposal.actionType, amount: TWFormat.ada(proposal.deposit))
                SummaryFieldLines(fields: fields.filter { $0.kind != .text })
            }
        }
    }

    private static func voter(_ role: String) -> String {
        switch role {
        case "drep": String(localized: "DRep", bundle: #bundle)
        case "spo": String(localized: "Pool", bundle: #bundle)
        default: String(localized: "Committee member", bundle: #bundle)
        }
    }
}

/// The scripts a transaction carries and runs.
private struct SummaryScriptRows: View {
    let inspection: TransactionInspection

    var body: some View {
        SummaryField(title: LocalizedStringResource("Scripts", bundle: #bundle), items: inspection.scripts, isSeparated: true) { script in
            SummaryLine(script.hash, title: [KnownContract.named(script.hash)?.title, script.language].compactMap(\.self).joined(separator: " · "))
        }
        SummaryField(title: LocalizedStringResource("Redeemers", bundle: #bundle), items: inspection.redeemers, isSeparated: true) { redeemer in
            SummaryLine(redeemer.view.purpose ?? "\(redeemer.view.index)", item: Self.item(redeemer.view), title: redeemer.view.tag.capitalized)
        }
        if let hash = inspection.view.scriptDataHash {
            TWFieldRow(LocalizedStringResource("Script data hash", bundle: #bundle)) { CopyableBytes(hash) }
        }
        if let hash = inspection.view.auxiliaryDataHash {
            TWFieldRow(LocalizedStringResource("Metadata hash", bundle: #bundle)) { CopyableBytes(hash) }
        }
    }

    private static func item(_ redeemer: RedeemerView) -> ExplorerItem? {
        guard let purpose = redeemer.purpose else { return nil }
        return switch redeemer.tag {
        case "spend": ExplorerItem.transaction(purpose)
        case "mint": ExplorerItem.policy(purpose)
        case "reward": ExplorerItem.account(purpose)
        default: nil
        }
    }
}

private struct SummaryInputLine: View {
    let input: InputDetail
    /// Its place among the inputs, which is how redeemers refer to it.
    let number: Int

    var body: some View {
        if let output = input.output {
            SummaryLine(
                input.id, item: ExplorerItem.transaction(input.transactionID), amount: TWFormat.ada(output.lovelace),
                title: SummaryOutputLine.title(number: number, address: output.address)
            ) {
                CopyableBytes(output.address.text, item: ExplorerItem.address(output.address.text))
                SummaryAssets(assets: output.assets)
            }
        } else {
            SummaryLine(input.id, item: ExplorerItem.transaction(input.transactionID))
        }
    }
}

private struct SummaryOutputLine: View {
    let output: OutputDetail
    /// Its place among the outputs, which is how others refer to it.
    var number: Int?

    var body: some View {
        SummaryLine(output.address.text, item: ExplorerItem.address(output.address.text), amount: TWFormat.ada(output.lovelace), title: title) {
            SummaryAssets(assets: output.assets)
        }
    }

    private var title: String { Self.title(number: number, address: output.address) }

    /// `#0 · Minswap · V2 Order Contract`.
    static func title(number: Int?, address: AddressDetail) -> String {
        [number.map { "#\($0)" }, KnownContract.named(credential: address.payment)?.title].compactMap(\.self).joined(separator: " · ")
    }
}

/// The tokens in an input or output, set in from it: names and quantities,
/// for the first few.
private struct SummaryAssets: View {
    let assets: [AssetDetail]

    private static let limit = 3

    var body: some View {
        if !assets.isEmpty {
            VStack(alignment: .leading, spacing: TWSpacing.s) {
                ForEach(assets.prefix(Self.limit)) { asset in
                    SummaryAssetLine(asset: asset)
                }
                if assets.count > Self.limit {
                    Text("^[\(assets.count - Self.limit) more token](inflect: true) in Inputs & Outputs", bundle: #bundle)
                        .font(.caption)
                        .foregroundStyle(TWColor.secondaryText)
                }
            }
            .padding(.leading, TWSpacing.m)
            .overlay(alignment: .leading) {
                Rectangle().fill(.separator).frame(width: 1).accessibilityHidden(true)
            }
            .padding(.top, TWSpacing.xs)
        }
    }
}

private struct SummaryCertificateLine: View {
    let certificate: CertificateView
    let fields: [CertificateDetail.Field]
    @Environment(\.documentNetwork) private var network

    var body: some View {
        VStack(alignment: .leading, spacing: TWSpacing.xs) {
            SummaryHeading(title: certificate.summary, amount: certificate.deposit.map { TWFormat.ada($0) })
            let named = fields.filter { [.pool, .stakeAddress, .drep].contains($0.kind) || $0.label == "DRep" }
            if named.isEmpty, let credential = certificate.credential {
                SummaryLine(credential, item: ExplorerItem.account(credential: credential, network: network))
            } else {
                SummaryFieldLines(fields: named)
            }
        }
    }
}

/// The pools, accounts, DReps, hashes and amounts of a certificate or
/// proposal.
private struct SummaryFieldLines: View {
    let fields: [CertificateDetail.Field]

    private static let limit = 6

    var body: some View {
        ForEach(fields.prefix(Self.limit)) { field in
            switch field.kind {
            case .text: Text(verbatim: field.value)
            case .lovelace:
                SummaryHeading(title: field.label, amount: field.value)
            case .pool: SummaryLine(field.value, item: ExplorerItem.pool(field.value), title: field.label)
            case .stakeAddress: SummaryLine(field.value, item: ExplorerItem.account(field.value), title: field.label)
            case .drep: SummaryLine(field.value, item: ExplorerItem.drep(field.value), title: field.label)
            case .identifier, .url: SummaryLine(field.value, title: field.label)
            }
        }
        if fields.count > Self.limit {
            Text("^[\(fields.count - Self.limit) more field](inflect: true) in Certificates & Governance", bundle: #bundle)
                .font(.caption)
                .foregroundStyle(TWColor.secondaryText)
        }
    }
}

private struct SummaryMetadataLine: View {
    let entry: MetadataEntry

    var body: some View {
        VStack(alignment: .leading, spacing: TWSpacing.xs) {
            Text(verbatim: [String(entry.label), entry.registeredAs].compactMap(\.self).joined(separator: " · "))
                .font(.caption)
                .foregroundStyle(TWColor.secondaryText)
            Text(verbatim: entry.message ?? entry.tree.summary)
                .lineLimit(3)
                .textSelection(.enabled)
        }
        .accessibilityElement(children: .combine)
    }
}

/// Who signed, and whose signature is not valid.
private struct SummarySignatures: View {
    let inspection: TransactionInspection

    var body: some View {
        if inspection.signers.isEmpty && inspection.invalidSigners.isEmpty {
            TWFieldRow(LocalizedStringResource("Signatures", bundle: #bundle)) {
                Text("None yet", bundle: #bundle).foregroundStyle(TWColor.secondaryText)
            }
        } else {
            SummaryField(
                title: LocalizedStringResource("Signatures", bundle: #bundle),
                items: inspection.invalidSigners.map { ($0, false) } + inspection.signers.map { ($0, true) }
            ) { signer, isValid in
                if isValid {
                    SummaryLine(signer)
                } else {
                    Label {
                        SummaryLine(signer, title: String(localized: "Not a valid signature of this transaction", bundle: #bundle))
                    } icon: {
                        Image(systemName: "xmark.seal")
                    }
                    .labelStyle(.status(TWColor.failure))
                }
            }
        }
    }
}
