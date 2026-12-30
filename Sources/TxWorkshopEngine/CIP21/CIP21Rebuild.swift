import BigInt
import Foundation
import SwiftCardanoChain
import SwiftCardanoCore
import SwiftCardanoTxBuilder
import TxWorkshopCore

/// Makes a transaction hardware wallets can sign (CIP-21) by building it
/// again, for hardware wallets.
///
/// Writing a body the way CIP-21 asks can change its length: sets gain a
/// tag, collections and lengths are written differently. The fee is charged
/// on those bytes, and the body is what is signed, so rewriting the bytes of
/// a built transaction would leave a fee sized for other bytes. Building
/// again sizes the fee from the bytes that will be signed, and the change
/// pays the difference.
///
/// - With the document's build form, the form is built again with
///   ``BuildRecipe/cip21Compatible`` on, spending the inputs the
///   transaction spends. The form may describe another transaction: when what
///   it builds differs in more than the change and the fee, it is not used,
///   and the transaction itself is built again.
/// - Without it, the transaction itself is built again: the same inputs and
///   outputs, certificates, withdrawals, mint, native scripts, metadata and
///   validity, with the change worked out anew. A transaction that runs
///   Plutus scripts, votes, proposes or uses reference inputs needs its build
///   form for that.
///
/// Either way the result is compared with the transaction, and refused when
/// anything but the change and the fee differs.
public enum CIP21Rebuild {
    public enum Source: String, Sendable, Equatable {
        case recipe, transaction
    }

    public struct Result: Sendable, Equatable {
        /// The rebuilt transaction, unsigned.
        public let transaction: Data
        public let id: String
        public let source: Source
        public let previousFee: UInt64
        public let fee: UInt64
        /// Signatures the old transaction carried: they signed its id, which
        /// has changed.
        public let droppedSignatures: Int
        /// The build form to keep: the document's, now building for hardware
        /// wallets. Nil when the transaction itself was rebuilt.
        public let recipe: BuildRecipe?
        /// How the document's build form differs from the transaction, when
        /// it describes another one and so was not used.
        public let formDifferences: [String]
        /// What CIP-21 says of the rebuilt transaction.
        public let report: CIP21Report
    }

    @concurrent
    public static func rebuild(
        _ bytes: Data, recipe: BuildRecipe?, snapshot: ChainContextSnapshot?, network: CardanoNetwork?,
        provider: ProviderConfiguration? = nil, apiKey: String? = nil,
        makeContext: @escaping TransactionFetcher.ContextMaker = { try await ChainContextFactory().makeContext(for: $0, apiKey: $1) }
    ) async throws -> Result {
        let old = try TransactionValidation.decode(bytes)
        let dropped = old.transactionWitnessSet.vkeyWitnesses?.count ?? 0
        var rebuilt: Data?
        var kept: BuildRecipe?
        var formDifferences: [String] = []
        if let recipe {
            var forHardware = recipe
            forHardware.cip21Compatible = true
            // The same inputs, so it is the same transaction, written anew.
            var building = forHardware
            for input in old.transactionBody.inputs.asArray.map(InputResolver.id)
            where !building.fixedInputs.contains(input) && !building.excludedInputs.contains(input) {
                building.fixedInputs.append(input)
            }
            // What the builder chose for itself then, it keeps now.
            building.validFrom = building.validFrom ?? old.transactionBody.validityStart.map { UInt64($0) }
            building.validUntil = building.validUntil ?? old.transactionBody.ttl.map { UInt64($0) }
            let built = try await TransactionComposer(makeContext: makeContext)
                .compose(building, snapshot: snapshot, network: network, provider: provider, apiKey: apiKey)
                .transaction
            let change = try ValueReader.$buildNetwork.withValue(network) {
                try TransactionComposer.address(recipe.changeAddress.isEmpty ? recipe.sourceAddresses.first { !$0.isEmpty } ?? "" : recipe.changeAddress)
            }
            formDifferences = try TransactionDifference.between(bytes, built, change: change)
            if formDifferences.isEmpty {
                rebuilt = built
                kept = forHardware
            }
        }
        let source: Source = rebuilt == nil ? .transaction : .recipe
        if rebuilt == nil {
            do {
                rebuilt = try await fromTransaction(
                    old, bytes: bytes, snapshot: snapshot, network: network, provider: provider, apiKey: apiKey, makeContext: makeContext
                )
            } catch let error as RebuildError where !formDifferences.isEmpty {
                throw RebuildError.formDiffers(formDifferences, error.description)
            }
        }
        guard let rebuilt else { throw RebuildError.noChange }
        let new = try TransactionValidation.decode(rebuilt)
        return Result(
            transaction: rebuilt, id: new.id?.payload.hex ?? "", source: source,
            previousFee: UInt64(old.transactionBody.fee), fee: UInt64(new.transactionBody.fee),
            droppedSignatures: dropped, recipe: kept, formDifferences: formDifferences, report: try CIP21Check.report(rebuilt)
        )
    }

    // MARK: - From the transaction

    /// `transaction` built again for hardware wallets, from what it holds.
    static func fromTransaction(
        _ transaction: Transaction, bytes: Data, snapshot: ChainContextSnapshot?, network: CardanoNetwork?,
        provider: ProviderConfiguration?, apiKey: String?, makeContext: TransactionFetcher.ContextMaker
    ) async throws -> Data {
        let parameters: ProtocolParameters
        do {
            // The fee follows them, so the provider's own come first.
            let live = if let provider { try await makeContext(provider, apiKey) } else { nil as (any ChainContext)? }
            parameters = try await TransactionComposer.protocolParameters(live: live, snapshot: snapshot)
        } catch ComposeError.noProtocolParameters {
            throw RebuildError.noProtocolParameters
        } catch {
            throw RebuildError.builder(String(describing: error))
        }
        let body = transaction.transactionBody
        let witnesses = transaction.transactionWitnessSet
        var needsForm: [String] = []
        if body.scriptDataHash != nil || witnesses.redeemers != nil || body.collateral != nil {
            needsForm.append("it runs Plutus scripts")
        }
        if body.referenceInputs != nil { needsForm.append("it uses reference inputs") }
        if body.votingProcedures != nil { needsForm.append("it votes") }
        if body.proposalProcedures != nil { needsForm.append("it proposes") }
        if body.currentTreasuryAmount != nil { needsForm.append("it states the treasury amount") }
        if witnesses.bootstrapWitness != nil { needsForm.append("it spends from Byron addresses") }
        guard needsForm.isEmpty else { throw RebuildError.needsBuildForm(needsForm) }

        let known = Dictionary(
            TransactionValidation.utxos(snapshot).map { (InputResolver.id($0.input), $0) },
            uniquingKeysWith: { first, _ in first }
        )
        let inputs = body.inputs.asArray
        let missing = inputs.map(InputResolver.id).filter { known[$0] == nil }
        guard missing.isEmpty else { throw RebuildError.missingInputs(missing) }
        let spent = inputs.compactMap { known[InputResolver.id($0)] }
        guard let changeIndex = changeOutput(of: body, spending: spent) else { throw RebuildError.noChange }
        let change = body.outputs[changeIndex].address

        let context = WorkshopChainContext(
            network: network, parameters: parameters, known: spent, resolvable: [], tipSlot: snapshot?.tipSlot, live: nil
        )
        let builder = TxBuilder(context: context)
        builder.cip21Compatible = true
        for utxo in spent { builder.addInput(utxo) }
        for (index, output) in body.outputs.enumerated() where index != changeIndex {
            try builder.addOutput(output)
        }
        builder.certificates = body.certificates?.asList
        builder.withdrawals = body.withdrawals
        builder.mint = body.mint
        builder.nativeScripts = witnesses.nativeScripts?.asList
        builder.auxiliaryData = transaction.auxiliaryData
        builder.ttl = body.ttl
        builder.validityStart = body.validityStart
        builder.requiredSigners = body.requiredSigners?.asList
        if let donation = body.treasuryDonation {
            try builder.addTreasuryDonation(try TransactionComposer.fits(UInt64(donation.value), "The donation"))
        }
        // A pool registration pays the pool deposit only the first time: the
        // old transaction paid it if what it spent leaves room for it.
        if body.certificates?.asList.contains(where: { if case .poolRegistration = $0 { true } else { false } }) == true {
            builder.initialStakePoolRegistration = lovelaceLeftOver(body, spending: spent) >= BigInt(parameters.stakePoolDeposit)
        }

        let built: TransactionBody
        do {
            built = try await builder.build(changeAddress: change)
        } catch {
            throw RebuildError.builder(String(describing: error))
        }
        let rebuilt = Transaction(
            transactionBody: built, transactionWitnessSet: try builder.buildWitnessSet(), valid: true,
            auxiliaryData: builder.auxiliaryData
        )
        let result = try rebuilt.toCBORData()
        // The builder carries over what it knows of: the network id, a datum
        // or script on the change, or the phase-2 mark would go missing.
        let lost = try TransactionDifference.between(bytes, result, change: change)
        guard lost.isEmpty else { throw RebuildError.wouldChange(lost) }
        return result
    }

    /// The output the change went to: the last one paying the one address,
    /// among those the inputs come from, that any output pays.
    static func changeOutput(of body: TransactionBody, spending spent: [UTxO]) -> Int? {
        let sources = Set(spent.map(\.output.address))
        let paid = Set(body.outputs.map(\.address)).intersection(sources)
        guard paid.count == 1, let address = paid.first else { return nil }
        return body.outputs.lastIndex { $0.address == address }
    }

    /// Lovelace the inputs and withdrawals bring that the outputs, fee and
    /// donation do not take: what deposits took.
    static func lovelaceLeftOver(_ body: TransactionBody, spending spent: [UTxO]) -> BigInt {
        let inputs = spent.reduce(BigInt(0)) { $0 + $1.output.amount.coin }
        let withdrawn = body.withdrawals?.data.values.reduce(BigInt(0)) { $0 + BigInt($1) } ?? 0
        let outputs = body.outputs.reduce(BigInt(0)) { $0 + $1.amount.coin }
        let donation = body.treasuryDonation.map { BigInt($0.value) } ?? 0
        return inputs + withdrawn - outputs - BigInt(body.fee) - donation
    }
}

public enum RebuildError: Error, Sendable, Equatable, CustomStringConvertible {
    case noProtocolParameters
    case missingInputs([String])
    case noChange
    case needsBuildForm([String])
    /// Rebuilding would change these, which are not the change or the fee.
    case wouldChange([String])
    /// The build form describes another transaction, and the transaction
    /// itself can't be built again.
    case formDiffers([String], String)
    case builder(String)

    public var description: String {
        switch self {
        case .noProtocolParameters:
            "Rebuilding needs the protocol parameters: fetch chain data first."
        case .missingInputs(let inputs):
            "Rebuilding needs the UTxOs the transaction spends: fetch chain data first. Missing: \(inputs.joined(separator: ", "))."
        case .noChange:
            "The fee is paid from the change, and no output is plainly the change: none, or more than one, of the addresses the inputs come from is paid. Build it in Build, for hardware wallets."
        case .needsBuildForm(let reasons):
            "This transaction is rebuilt from its build form, as \(reasons.joined(separator: ", ")). Build it in Build, for hardware wallets."
        case .wouldChange(let parts):
            "Rebuilding would change more than the change and the fee: \(parts.joined(separator: ", ")). Nothing was changed. Build it for hardware wallets with the tool that made it."
        case .formDiffers(let parts, let reason):
            "The build form describes another transaction: \(parts.joined(separator: ", ")) differ. It was not used, and nothing was changed. The transaction itself can't be rebuilt either: \(reason)"
        case .builder(let message):
            message
        }
    }
}
