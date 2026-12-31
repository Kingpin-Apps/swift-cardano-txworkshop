import SwiftUI
import TxWorkshopCore
import TxWorkshopEngine
import UniformTypeIdentifiers

/// A form for a transaction, built with swift-cardano-txbuilder: coin
/// selection, change, min-ADA and the fee. The recipe is kept in the
/// document; the built transaction replaces the document's when asked.
struct BuildView: View {
    let document: TxWorkshopDocument
    @Environment(ProviderSettingsStore.self) private var providers
    @Environment(WorkshopSession.self) private var session
    @Environment(\.undoManager) private var undoManager
    @State private var recipe: BuildRecipe
    @State private var composition: LoadState<TransactionComposer.Composition> = .idle
    /// What the last build spent, kept while the next one runs.
    @State private var lastSpent: [TransactionComposer.SpentInput] = []
    @State private var usesProvider = true
    @State private var networkHints = BuildNetworkHints()
    /// What is wrong with the recipe, shown after Build is pressed and kept
    /// up to date as it is fixed.
    @State private var problems: [RecipeProblem] = []
    @State private var checksRecipe = false
    @State private var isImportingCertificates = false
    /// Certificate files that could not be read, by name, with why.
    @State private var certificateFileProblems: [String] = []
    @State private var isConfirmingReset = false
    /// Whether the form holds a signing key, from a document saved before the
    /// app stopped keeping them.
    @State private var holdsSigningKey = false
    /// The open governance actions, kept while the form is open.
    @State private var openActions = OpenActionsCache()

    init(document: TxWorkshopDocument) {
        self.document = document
        // No output to start with: a transaction may only register or
        // delegate, with what is left going back as change.
        recipe = document.content.recipe ?? BuildRecipe()
    }

    private var provider: ProviderConfiguration? {
        document.content.network.flatMap { providers.selectedProvider(for: $0) }
    }

    var body: some View {
        Form {
            if holdsSigningKey {
                Section {
                    SigningKeyWarning(onRemove: removeSigningKeys)
                }
            }
            if !session.importNotes.isEmpty {
                Section {
                    ForEach(session.importNotes) { note in
                        Label {
                            Text(verbatim: note.message)
                        } icon: {
                            Image(systemName: note.kind == .dropped ? "minus.circle" : "arrow.triangle.2.circlepath")
                        }
                    }
                    Button {
                        session.importNotes = []
                    } label: {
                        Text("Dismiss", bundle: #bundle)
                    }
                } header: {
                    Text("Read from the transaction", bundle: #bundle)
                } footer: {
                    Text("Change what you need, then Build: it is built again from this form, and replaces the transaction when you use it.", bundle: #bundle)
                }
            }
            // The network is chosen in the toolbar; here it only speaks up
            // when the addresses point elsewhere.
            if let hint = recipeHint, !hint.fits(document.content.network) {
                Section {
                    NetworkSuggestion(document: document, hint: hint, source: Text("The addresses here", bundle: #bundle))
                }
            }
            SourcesSection(recipe: $recipe, provider: provider, document: document, spent: lastSpent)
            ForEach($recipe.outputs) { $output in
                OutputDraftSection(output: $output, blueprints: $recipe.blueprints, applied: BlueprintCatalog.appliedScripts(in: recipe)) {
                    recipe.outputs.removeAll { $0.id == output.id }
                }
            }
            ForEach($recipe.mints) { $mint in
                MintDraftSection(mint: $mint, blueprints: $recipe.blueprints, applied: BlueprintCatalog.appliedScripts(in: recipe)) {
                    recipe.mints.removeAll { $0.id == mint.id }
                }
            }
            ForEach($recipe.scriptInputs) { $input in
                ScriptInputSection(input: $input, blueprints: $recipe.blueprints, applied: BlueprintCatalog.appliedScripts(in: recipe)) {
                    recipe.scriptInputs.removeAll { $0.id == input.id }
                }
            }
            ForEach($recipe.certificates) { $item in
                CertificateDraftSection(item: $item, onRemove: {
                    recipe.certificates.removeAll { $0.id == item.id }
                }, onWithdraw: withdraw)
            }
            ForEach($recipe.withdrawals) { $withdrawal in
                WithdrawalDraftSection(withdrawal: $withdrawal) {
                    recipe.withdrawals.removeAll { $0.id == withdrawal.id }
                }
            }
            ForEach($recipe.votes) { $vote in
                VoteDraftSection(vote: $vote) {
                    recipe.votes.removeAll { $0.id == vote.id }
                }
            }
            ForEach($recipe.proposals) { $proposal in
                ProposalDraftSection(proposal: $proposal) {
                    recipe.proposals.removeAll { $0.id == proposal.id }
                }
            }
            Section {
                Button {
                    recipe.outputs.append(OutputDraft())
                } label: {
                    Label {
                        Text("Add Output", bundle: #bundle)
                    } icon: {
                        Image(systemName: "plus")
                    }
                }
                Button {
                    recipe.mints.append(MintDraft(assets: [AssetDraft()]))
                } label: {
                    Label {
                        Text("Add Mint or Burn", bundle: #bundle)
                    } icon: {
                        Image(systemName: "sparkles")
                    }
                }
                Button {
                    recipe.scriptInputs.append(ScriptInputDraft())
                } label: {
                    Label {
                        Text("Add Script Input", bundle: #bundle)
                    } icon: {
                        Image(systemName: "lock.open")
                    }
                }
                Menu {
                    Button {
                        recipe.certificates.append(CertificateItem(certificate: .registerStake(stakeAddress: "")))
                    } label: { Text("Certificate", bundle: #bundle) }
                    Button {
                        isImportingCertificates = true
                    } label: { Text("Certificate from File…", bundle: #bundle) }
                    .accessibilityIdentifier("certificateFromFile")
                    Button {
                        recipe.withdrawals.append(WithdrawalDraft())
                    } label: { Text("Withdrawal", bundle: #bundle) }
                    Button {
                        recipe.votes.append(VoteDraft())
                    } label: { Text("Vote", bundle: #bundle) }
                    Button {
                        recipe.proposals.append(ProposalDraft())
                    } label: { Text("Proposal", bundle: #bundle) }
                } label: {
                    Label {
                        Text("Add Staking or Governance", bundle: #bundle)
                    } icon: {
                        Image(systemName: "building.columns")
                    }
                    .twMenuRowLabel()
                }
                .twMenuRow()
                .fileImporter(
                    isPresented: $isImportingCertificates, allowedContentTypes: [.data, .json, .plainText], allowsMultipleSelection: true
                ) { result in
                    if case .success(let urls) = result { addCertificates(from: urls) }
                }
                ForEach(certificateFileProblems, id: \.self) { problem in
                    TWErrorText(problem)
                }
                TWLabeledField(Text("Treasury donation (lovelace)", bundle: #bundle), value: $recipe.donation, format: .number)
                .font(TWFont.figure)
            }
            BuildOptionsSection(recipe: $recipe, document: document)
            DocumentBlueprintsSection(recipe: $recipe)
            Section {
                if provider != nil {
                    Toggle(isOn: $usesProvider) {
                        Text("Use the provider for address UTxOs and the tip", bundle: #bundle)
                    }
                }
                // Beside Build, so a transaction for a hardware wallet is built
                // for it the first time, with its fee sized for those bytes.
                Toggle(isOn: $recipe.cip21Compatible) {
                    Text("For hardware wallets (CIP-21)", bundle: #bundle)
                }
                .accessibilityIdentifier("buildCIP21")
                Button(action: build) {
                    Text("Build", bundle: #bundle)
                        .opacity(composition.isLoading ? 0 : 1)
                        .overlay { if composition.isLoading { ProgressView() } }
                }
                .disabled(composition.isLoading || document.content.network == nil)
                .accessibilityIdentifier("buildRecipe")
                Button(role: .destructive) {
                    isConfirmingReset = true
                } label: {
                    Label {
                        Text("Start Over…", bundle: #bundle)
                    } icon: {
                        Image(systemName: "arrow.counterclockwise")
                    }
                }
                .disabled(composition.isLoading || (recipe == BuildRecipe() && document.content.recipe == nil))
                .accessibilityIdentifier("resetRecipe")
            } footer: {
                if document.content.network == nil {
                    Text("Set the network in Overview first.", bundle: #bundle)
                } else {
                    VStack(alignment: .leading, spacing: TWSpacing.xs) {
                        Text("Protocol parameters come from the provider, or without one from the document's chain data. Without a provider, only pasted UTxOs are spent.", bundle: #bundle)
                        Text("For hardware wallets, the transaction is written the way Ledger, Trezor and Keystone ask, and the fee is worked out from those bytes.", bundle: #bundle)
                    }
                }
            }
            if !problems.isEmpty {
                Section {
                    ForEach(problems) { problem in
                        Label {
                            VStack(alignment: .leading, spacing: TWSpacing.xxs) {
                                Text(verbatim: "\(problem.place) · \(problem.field)").font(.subheadline.weight(.semibold))
                                Text(verbatim: problem.message)
                            }
                        } icon: {
                            Image(systemName: "exclamationmark.triangle")
                        }
                        .labelStyle(.status(TWColor.failure))
                    }
                } header: {
                    Text("Fix before building", bundle: #bundle)
                }
            }
            switch composition {
            case .idle, .loading:
                EmptyView()
            case .failed(let message):
                Section {
                    Label {
                        Text(verbatim: message)
                    } icon: {
                        Image(systemName: "xmark.octagon")
                    }
                    .labelStyle(.status(TWColor.failure))
                }
            case .loaded(let built):
                CompositionSections(composition: built, utxos: document.knownUTxOs, onUse: { use(built) })
            }
        }
        .formStyle(.grouped)
        .environment(\.documentNetwork, document.content.network)
        .environment(\.buildChainSource, BuildChainSource(provider: usesProvider ? provider : nil, snapshot: document.content.chainContext))
        .environment(networkHints)
        .environment(openActions)
        .onChange(of: recipeHint, initial: true) { _, hint in
            // An unknown network is taken from the addresses when they say
            // which one it is.
            if document.content.network == nil, case .network(let network)? = hint {
                document.setNetwork(network, undoManager: undoManager)
            }
        }
        // Undoing Start Over, or a build, brings its recipe back to the form.
        .onChange(of: document.content.recipe) { _, saved in
            if let saved, saved != recipe { recipe = saved }
        }
        .onChange(of: recipe, initial: true) { old, new in
            holdsSigningKey = new.holdsSigningKey
            if checksRecipe { problems = RecipeCheck.problems(new, network: document.content.network) }
            guard old != new else { return }
            // The result shown is always for the form as it is: choosing which
            // UTxOs to spend builds again at once, and any other change takes
            // the old result away.
            switch composition {
            case .loaded, .failed:
                if [old.fixedInputs, old.excludedInputs] != [new.fixedInputs, new.excludedInputs] { build() } else { composition = .idle }
            case .idle, .loading: break
            }
        }
        .onChange(of: document.content.network) { composition = .idle }
        .confirmationDialog(String(localized: "Start over?", bundle: #bundle), isPresented: $isConfirmingReset) {
            Button(role: .destructive, action: reset) { Text("Start Over", bundle: #bundle) }
        } message: {
            Text("Everything in this form is cleared. The document's transaction stays as it is.", bundle: #bundle)
        }
        .navigationTitle(Text("Build", bundle: #bundle))
    }

    /// Clears the form and what the last build made, for a new recipe. Undo
    /// brings the saved recipe back.
    private func reset() {
        recipe = BuildRecipe()
        composition = .idle
        lastSpent = []
        problems = []
        checksRecipe = false
        certificateFileProblems = []
        session.importNotes = []
        document.update({ $0.recipe = nil }, actionName: LocalizedStringResource("Start Over", bundle: #bundle), undoManager: undoManager)
    }

    /// Replaces each signing key by the public value it stands for, here and in
    /// the document.
    private func removeSigningKeys() {
        let cleaned = recipe.removingSigningKeys(network: document.content.network)
        recipe = cleaned
        if document.content.recipe?.holdsSigningKey == true {
            document.update({ $0.recipe = cleaned }, actionName: LocalizedStringResource("Remove Signing Keys", bundle: #bundle), undoManager: undoManager)
        }
    }

    /// What the recipe's addresses say about its network.
    private var recipeHint: NetworkHint? {
        let values: [(ValueKind, String)] =
            recipe.outputs.map { (.address, $0.address) } + recipe.sourceAddresses.map { (.address, $0) }
            + [(.address, recipe.changeAddress)]
            + recipe.withdrawals.map { (.stakeAddress, $0.stakeAddress) }
            + recipe.proposals.map { (.stakeAddress, $0.returnAddress) }
        let hints = values.compactMap { NetworkGuess.hint(for: $0.0, text: $0.1) }
        if hints.contains(.network(.mainnet)) {
            return hints.allSatisfy { $0 == .network(.mainnet) } ? .network(.mainnet) : nil
        }
        guard !hints.isEmpty else { return nil }
        return networkHints.fromFileName.map { .network($0) } ?? .testnet
    }

    private func build() {
        let recipe = recipe
        let snapshot = document.content.chainContext
        let network = document.content.network
        let provider = usesProvider ? provider : nil
        let apiKey = provider.flatMap { providers.apiKey(for: $0) }
        checksRecipe = true
        problems = RecipeCheck.problems(recipe, network: network)
        guard problems.isEmpty else {
            composition = .idle
            return
        }
        composition = .loading
        document.update({ $0.recipe = recipe }, actionName: LocalizedStringResource("Edit Recipe", bundle: #bundle), undoManager: undoManager)
        Task {
            do {
                let built = try await TransactionComposer().compose(recipe, snapshot: snapshot, network: network, provider: provider, apiKey: apiKey)
                // Changed meanwhile: this is not what the form says now.
                guard self.recipe == recipe, document.content.network == network else {
                    composition = .idle
                    return
                }
                composition = .loaded(built)
                lastSpent = built.spent
            } catch {
                composition = .failed(String(describing: error))
            }
        }
    }

    /// Adds the certificate each file holds, a cardano-cli certificate file
    /// or its CBOR, as a certificate the form edits. Files that cannot be read
    /// say why, and the others are still added.
    private func addCertificates(from urls: [URL]) {
        certificateFileProblems = []
        for url in urls {
            let accessing = url.startAccessingSecurityScopedResource()
            defer { if accessing { url.stopAccessingSecurityScopedResource() } }
            do {
                let draft = try CertificateFile.draft(from: try Data(contentsOf: url), network: document.content.network)
                recipe.certificates.append(CertificateItem(certificate: draft))
            } catch {
                certificateFileProblems.append("\(url.lastPathComponent): \(error)")
            }
        }
    }

    /// Withdraws `lovelace` from `stakeAddress`, updating the recipe's
    /// withdrawal from it when there is one.
    private func withdraw(_ stakeAddress: String, _ lovelace: UInt64) {
        let network = document.content.network
        let same = { (text: String) in (try? ChainLookup.stakeAddress(text, network: network)) == stakeAddress }
        if let index = recipe.withdrawals.firstIndex(where: { same($0.stakeAddress) }) {
            recipe.withdrawals[index].lovelace = lovelace
        } else {
            recipe.withdrawals.append(WithdrawalDraft(stakeAddress: stakeAddress, lovelace: lovelace))
        }
    }

    /// Makes the built transaction the document's, to inspect, validate and
    /// sign.
    private func use(_ built: TransactionComposer.Composition) {
        document.update({ content in
            content.transaction = built.transaction
            content.envelope = nil
        }, actionName: LocalizedStringResource("Use Built Transaction", bundle: #bundle), undoManager: undoManager)
        session.selection = .overview
    }
}
