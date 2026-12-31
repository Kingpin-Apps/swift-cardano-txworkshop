import SwiftUI
import TxWorkshopCore
import TxWorkshopEngine

/// Stands before every signature, whatever makes it: looks the transaction's
/// inputs up again and signs only when the document told the truth about them,
/// or when the person signs knowing that could not be checked.
@MainActor
@Observable
final class SigningGate {
    /// Waiting for the person to say whether to sign unchecked inputs.
    struct Question: Identifiable {
        let id = UUID()
        let reason: InputCheck.Reason
        let inputs: [String]
        let proceed: @MainActor () -> Void
    }

    private(set) var isChecking = false
    var question: Question?
    /// What the document had wrong about ``changedTransaction``'s inputs.
    private(set) var changes: [InputCheck.Change] = []
    private(set) var changedTransaction: Data?
    private(set) var problem: String?

    private let inputCheck: InputCheck

    init(inputCheck: InputCheck = InputCheck()) {
        self.inputCheck = inputCheck
    }

    /// Checks the document's transaction, then calls `sign` with its bytes.
    /// When the document was wrong, puts the fetched UTxOs in it and lists the
    /// changes instead.
    func check(
        _ document: TxWorkshopDocument, provider: ProviderConfiguration?, apiKey: String?, undoManager: UndoManager?,
        then sign: @escaping @MainActor (Data) -> Void
    ) async {
        guard !isChecking, let bytes = document.content.transaction else { return }
        let network = document.content.network
        let known = document.knownUTxOs
        isChecking = true
        problem = nil
        changes = []
        question = nil
        defer { isChecking = false }
        do {
            let outcome = try await inputCheck.check(
                bytes, known: known, spent: document.content.chainContext?.spentInputs ?? [], provider: provider, apiKey: apiKey
            )
            guard document.content.transaction == bytes, document.content.network == network, document.knownUTxOs == known else {
                problem = String(localized: "The document changed while its inputs were checked. Nothing was signed; sign again.", bundle: #bundle)
                return
            }
            switch outcome {
            case .confirmed(let utxos):
                document.recordConfirmed(utxos)
                sign(bytes)
            case .unchecked(let reason, let inputs, let utxos):
                document.recordConfirmed(utxos)
                question = Question(reason: reason, inputs: inputs) {
                    guard document.content.transaction == bytes else { return }
                    sign(bytes)
                }
            case .changed(let utxos, let found):
                document.fetched.record(utxos: utxos, network: network)
                let spent = found.filter { $0.differences.contains(.spent) }.map(\.id)
                document.update(
                    { $0.replaceUTxOs(with: utxos, spent: spent) },
                    actionName: LocalizedStringResource("Update Inputs", bundle: #bundle), undoManager: undoManager
                )
                changes = found
                changedTransaction = bytes
            }
        } catch {
            problem = String(describing: error)
        }
    }
}

extension TxWorkshopDocument {
    /// The UTxOs the document holds, in its chain data and its build form.
    var knownUTxOs: [String] {
        (content.chainContext?.utxos ?? []) + (content.recipe?.utxos ?? [])
    }

    /// Remembers that the document's UTxOs for the same outputs as `utxos` say
    /// what the provider says, however each is written.
    func recordConfirmed(_ utxos: [String]) {
        let ids = Set(utxos.compactMap { TransactionComposer.describe(utxoHex: $0)?.id })
        let same = knownUTxOs.filter { hex in TransactionComposer.describe(utxoHex: hex).map { ids.contains($0.id) } ?? false }
        fetched.record(utxos: utxos + same, network: content.network)
    }
}

/// What the check before signing found: that it is running, that it failed,
/// or what the document had wrong.
struct SigningGateSection: View {
    /// The row that says the check itself went wrong, to scroll to.
    static let problemID = "signingGateProblem"

    let gate: SigningGate
    let transaction: Data?

    var body: some View {
        if gate.isChecking {
            Section {
                Label {
                    Text("Looking the inputs up again before signing…", bundle: #bundle)
                } icon: {
                    ProgressView()
                }
            }
        }
        if let problem = gate.problem {
            Section { TWErrorText(problem).id(Self.problemID) }
        }
        if !gate.changes.isEmpty, gate.changedTransaction == transaction {
            Section {
                ForEach(gate.changes) { change in
                    VStack(alignment: .leading, spacing: TWSpacing.xxs) {
                        CopyableBytes(change.id)
                        ForEach(change.differences.indices, id: \.self) { index in
                            Label {
                                Text(Self.text(change.differences[index]))
                            } icon: {
                                Image(systemName: "exclamationmark.triangle")
                            }
                            .labelStyle(.status(TWColor.warning))
                        }
                    }
                }
            } header: {
                Text("Not signed: the inputs are not what the document said", bundle: #bundle)
            } footer: {
                Text("The document now holds what the provider says. Look the transaction over again, then sign if it is still what you want.", bundle: #bundle)
            }
            .accessibilityIdentifier("inputChanges")
        }
    }

    static func text(_ difference: InputCheck.Change.Difference) -> String {
        switch difference {
        case .address(let document, let fetched):
            String(localized: "It belongs to \(fetched), not to \(document).", bundle: #bundle)
        case .lovelace(let document, let fetched):
            String(localized: "It holds \(TWFormat.ada(fetched)), not \(TWFormat.ada(document)).", bundle: #bundle)
        case .assets: String(localized: "It holds other tokens than the document said.", bundle: #bundle)
        case .datum: String(localized: "Its datum is not the one in the document.", bundle: #bundle)
        case .script: String(localized: "Its script is not the one in the document.", bundle: #bundle)
        case .spent: String(localized: "It is already spent, so this transaction cannot go on chain.", bundle: #bundle)
        case .notInDocument(let address, let lovelace):
            String(localized: "The document did not have it. It belongs to \(address) and holds \(TWFormat.ada(lovelace)).", bundle: #bundle)
        }
    }

    /// What signing now would risk, before the reason the check failed: that
    /// reason can hold whatever a server sent.
    static func message(_ question: SigningGate.Question) -> String {
        let why = switch question.reason {
        case .noProvider: String(localized: "There is no provider for the document's network.", bundle: #bundle)
        case .failed(let reason): String(localized: "The provider could not be asked: \(short(reason))", bundle: #bundle)
        case .notFound: String(localized: "The provider does not know them; they may be spent.", bundle: #bundle)
        }
        let count = question.inputs.count
        let what = String(AttributedString(localized: "Who owns ^[\(count) input](inflect: true) of this transaction, and what they hold, could not be checked.", bundle: #bundle).characters)
        return what + " "
            + String(localized: "The document may be wrong about them, so more could leave your wallet than it shows. Sign only if you know where it came from.", bundle: #bundle)
            + "\n\n" + why
    }

    /// A reason on one line, and no longer than fits beside the warning.
    static func short(_ reason: String, limit: Int = 120) -> String {
        let line = reason.split(whereSeparator: { $0.isWhitespace || $0.isNewline }).joined(separator: " ")
        return line.count > limit ? line.prefix(limit).trimmingCharacters(in: .whitespaces) + "…" : line
    }
}

extension View {
    /// Asks whether to sign when `gate` could not check the inputs. An alert,
    /// as a confirmation dialog on iPhone leaves out its Cancel button.
    func signingQuestion(_ gate: SigningGate) -> some View {
        alert(
            Text("Sign without checking the inputs?", bundle: #bundle),
            isPresented: Binding { gate.question != nil } set: { if !$0 { gate.question = nil } },
            presenting: gate.question
        ) { question in
            Button(role: .destructive) {
                question.proceed()
            } label: {
                Text("Sign Anyway", bundle: #bundle)
            }
            .accessibilityIdentifier("signUnchecked")
            Button(role: .cancel) {} label: { Text("Cancel", bundle: #bundle) }
        } message: { question in
            Text(verbatim: SigningGateSection.message(question))
        }
    }
}

/// Says so when a transaction's fee is far above what one like it costs.
struct UnusualFeeNotice: View {
    let transaction: Data
    let utxos: [String]

    var body: some View {
        if let unusual = FeeCheck.unusualFee(transaction, utxos: utxos) {
            Label {
                Text(verbatim: Self.message(unusual))
            } icon: {
                Image(systemName: "exclamationmark.triangle")
            }
            .labelStyle(.status(TWColor.warning))
            .accessibilityIdentifier("unusualFee")
        }
    }

    static func message(_ unusual: FeeCheck.UnusualFee) -> String {
        String(localized: "The fee is \(TWFormat.ada(unusual.fee)). A transaction like this usually costs about \(TWFormat.ada(unusual.usual)).", bundle: #bundle)
    }
}
