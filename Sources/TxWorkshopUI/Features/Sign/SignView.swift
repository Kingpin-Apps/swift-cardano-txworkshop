import SwiftUI
import TxWorkshopCore
import TxWorkshopEngine

/// Who must sign, signing with stored keys, collecting co-signers'
/// witnesses, and submitting.
struct SignView: View {
    let document: TxWorkshopDocument
    @Environment(SigningKeyStore.self) private var keys
    @Environment(ProviderSettingsStore.self) private var providers
    @Environment(\.undoManager) private var undoManager
    @State private var gate = SigningGate()
    /// The inputs whose owner this app looked up itself.
    @State private var fetchedInputs: Set<String> = []
    @State private var analysis: LoadState<RequiredSignatures> = .idle
    @State private var problem: String?
    @State private var isAddingKey = false
    @State private var isImporting = false

    private struct AnalysisKey: Equatable {
        let transaction: Data?
        let utxos: [String]
        let fetched: FetchedChainData
    }

    private var knownUTxOs: [String] { document.knownUTxOs }

    var body: some View {
        ScrollViewReader { proxy in
            Form {
                if let transaction = document.content.transaction {
                    switch analysis {
                    case .idle, .loading:
                        Section { ProgressView() }
                    case .failed(let message):
                        Section { TWErrorText(message) }
                    case .loaded(let needed):
                        SigningGateSection(gate: gate, transaction: transaction)
                        SignaturesSection(
                            needed: needed, keys: keys.keys, fetchedInputs: fetchedInputs, isChecking: gate.isChecking,
                            onSign: sign, onRemoveInvalid: { removeInvalid(needed.invalidWitnesses) }
                        )
                        if FeeCheck.unusualFee(transaction, utxos: knownUTxOs) != nil {
                            Section { UnusualFeeNotice(transaction: transaction, utxos: knownUTxOs) }
                        }
                        if let problem {
                            Section { TWErrorText(problem) }
                        }
                        HardwareSection(
                            document: document, missing: Set(needed.signers.filter { !$0.isSigned }.map(\.keyHash)), gate: gate
                        )
                        WitnessesSection(document: document, onImport: { isImporting = true })
                        SubmitSection(document: document, isComplete: needed.isComplete)
                    }
                } else {
                    Section { Text("Add or build a transaction first.", bundle: #bundle) }
                }
                KeysSection(onAdd: { isAddingKey = true })
            }
            .formStyle(.grouped)
            .onChange(of: gate.changes) { _, changes in
                guard let first = changes.first else { return }
                show(first.id, with: proxy)
                AccessibilityNotification.Announcement(
                    String(localized: "Not signed: the inputs are not what the document said", bundle: #bundle)
                ).post()
            }
            .onChange(of: gate.problem) { _, problem in
                if problem != nil { show(SigningGateSection.problemID, with: proxy) }
            }
        }
        .navigationTitle(Text("Sign & Submit", bundle: #bundle))
        .signingQuestion(gate)
        .onChange(of: AnalysisKey(transaction: document.content.transaction, utxos: knownUTxOs, fetched: document.fetched), initial: true) {
            fetchedInputs = document.fetched.fetchedInputs(among: knownUTxOs, network: document.content.network)
            guard let bytes = document.content.transaction else { return }
            do {
                analysis = .loaded(try RequiredSignatures.analyze(bytes, utxos: knownUTxOs))
            } catch {
                analysis = .failed(String(describing: error))
            }
        }
        .sheet(isPresented: $isAddingKey) { AddKeySheet() }
        .sheet(isPresented: $isImporting) { ImportWitnessSheet(document: document, undoManager: undoManager) }
    }

    /// Brings a row into view: what stopped a signature is above the button
    /// that was pressed, and on iPhone off the screen.
    private func show(_ row: String, with proxy: ScrollViewProxy) {
        withAnimation { proxy.scrollTo(row, anchor: .center) }
    }

    /// Signs with `key` for every unsigned signature it can make, once the
    /// inputs are checked and the person confirms who they are.
    private func sign(with key: StoredSigningKey, for needed: [String]) {
        problem = nil
        let provider = ChainDataFetch.provider(for: document, in: providers)
        let apiKey = provider.flatMap { providers.apiKey(for: $0) }
        Task {
            await gate.check(document, provider: provider, apiKey: apiKey, undoManager: undoManager) { bytes in
                sign(bytes, with: key, for: needed)
            }
        }
    }

    private func sign(_ bytes: Data, with key: StoredSigningKey, for needed: [String]) {
        Task {
            do {
                guard try await OwnerCheck.confirm(String(localized: "Sign the transaction with \(key.name)", bundle: #bundle)) else { return }
                guard let secret = try keys.secret(for: key) else { throw KeyRingError.badEnvelope("The key's secret is missing from the Keychain.") }
                let ring = try KeyRing(try StoredKeyMaterial.decode(secret, kind: key.kind))
                let witnesses = try ring.witnesses(for: bytes, needed: Set(needed))
                let signed = try WitnessAssembler.merge(bytes, adding: witnesses)
                let records = try witnesses.map { witness in
                    CollectedWitness(
                        label: key.name, keyHash: try WitnessAssembler.keyHash(witness),
                        witnessCBOR: try WitnessAssembler.cborHex(witness), addedAt: .now
                    )
                }
                try document.addSignatures(
                    signed, to: bytes, records: records, actionName: LocalizedStringResource("Sign", bundle: #bundle), undoManager: undoManager
                )
            } catch {
                problem = String(describing: error)
            }
        }
    }

    /// Takes out the witnesses that sign something else: the chain refuses the
    /// transaction with them.
    private func removeInvalid(_ keyHashes: [String]) {
        guard let bytes = document.content.transaction else { return }
        do {
            let cleaned = try WitnessAssembler.remove(bytes, keyHashes: Set(keyHashes))
            document.update({ content in
                content.transaction = cleaned
                content.envelope = nil
                content.witnesses.removeAll { keyHashes.contains($0.keyHash) }
            }, actionName: LocalizedStringResource("Remove Invalid Signatures", bundle: #bundle), undoManager: undoManager)
            problem = nil
        } catch {
            problem = String(describing: error)
        }
    }
}

extension TxWorkshopDocument {
    /// The transaction changed while it was being signed.
    struct ChangedWhileSigning: Error, CustomStringConvertible {
        var description: String {
            String(localized: "The document's transaction changed while it was being signed, so the signature was not added. Sign it again.", bundle: #bundle)
        }
    }

    /// Makes `signed` the document's transaction, only while the document
    /// still holds `original`, which the signatures are for.
    func addSignatures(
        _ signed: Data, to original: Data, records: [CollectedWitness], actionName: LocalizedStringResource, undoManager: UndoManager?
    ) throws {
        guard content.transaction == original else { throw ChangedWhileSigning() }
        update({ content in
            content.transaction = signed
            content.envelope = nil
            content.witnesses += records
        }, actionName: actionName, undoManager: undoManager)
    }
}

/// The key material a stored key's Keychain secret holds.
enum StoredKeyMaterial {
    struct Mnemonic: Codable {
        let words: String
        let passphrase: String
    }

    static func encode(_ material: SigningKeyMaterial) throws -> String {
        switch material {
        case .mnemonic(let words, let passphrase):
            String(decoding: try JSONEncoder().encode(Mnemonic(words: words, passphrase: passphrase)), as: UTF8.self)
        case .envelope(let json):
            json
        }
    }

    static func decode(_ secret: String, kind: StoredSigningKey.Kind) throws -> SigningKeyMaterial {
        switch kind {
        case .mnemonic:
            let mnemonic = try JSONDecoder().decode(Mnemonic.self, from: Data(secret.utf8))
            return .mnemonic(words: mnemonic.words, passphrase: mnemonic.passphrase)
        case .keyFile:
            return .envelope(json: secret)
        }
    }
}
