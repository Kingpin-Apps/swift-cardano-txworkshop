import SwiftUI
import TxWorkshopCore
import TxWorkshopEngine

/// The window of an open document: a sidebar of sections beside the selected
/// section. Collapses to a navigation stack on iPhone.
struct DocumentShell: View {
    let document: TxWorkshopDocument
    @State private var session = WorkshopSession()
    @State private var showsSettings = false
    /// Whether the document's build form holds a signing key. Such a document
    /// opens, but is not saved until the key is gone.
    @State private var holdsSigningKey = false
    @Environment(\.undoManager) private var undoManager
    @State private var inspection: LoadState<TransactionInspection> = .idle
    /// The inspection read through the blueprints, with the inspection it was
    /// made from; `nil` until done.
    @State private var labelled: (source: TransactionInspection, result: TransactionInspection)?
    @Environment(\.horizontalSizeClass) private var sizeClass
    @Environment(BlueprintLibrary.self) private var library
    @Environment(ProviderSettingsStore.self) private var providers
    @AppStorage(ChainDataRefresh.onOpenKey) private var fetchesOnOpen = true

    var body: some View {
        @Bindable var session = session
        NavigationSplitView {
            List(selection: $session.selection) {
                Section {
                    ForEach(WorkshopSection.inspect) { section in
                        SectionLink(section: section)
                    }
                } header: {
                    Text("Inspect", bundle: #bundle)
                }
                Section {
                    ForEach(WorkshopSection.act) { section in
                        SectionLink(section: section)
                    }
                } header: {
                    Text("Work", bundle: #bundle)
                }
            }
            .navigationTitle(Text("TxWorkshop", bundle: #bundle))
            .navigationSplitViewColumnWidth(min: 200, ideal: 230)
            // On iPhone the sidebar is a full page; elsewhere it keeps the
            // system's sidebar material.
            .modifier(CompactScreenBackground(isCompact: sizeClass == .compact))
            #if !os(macOS)
            .toolbar {
                ToolbarItem {
                    Button {
                        showsSettings = true
                    } label: {
                        Label {
                            Text("Settings", bundle: #bundle)
                        } icon: {
                            Image(systemName: "gearshape")
                        }
                    }
                }
            }
            #endif
        } detail: {
            SectionDetail(section: session.selection ?? .overview, document: document, inspection: labelledInspection)
                .safeAreaInset(edge: .top, spacing: 0) {
                    // Build shows its own, for the form as it is being edited.
                    if holdsSigningKey, session.selection != .build {
                        SigningKeyWarning(onRemove: removeSigningKeys)
                            .padding(TWSpacing.m)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(.bar)
                    }
                }
        }
        .environment(session)
        .onChange(of: document.content.recipe, initial: true) { _, recipe in
            holdsSigningKey = recipe?.holdsSigningKey ?? false
        }
        .modifier(ProviderOnboardingPresenter())
        .task(id: currentKey) {
            await inspect()
        }
        .task(id: ChainDataRefresh.Trigger(
            isOn: fetchesOnOpen, transaction: document.content.transaction, network: document.content.network,
            provider: ChainDataFetch.provider(for: document, in: providers)
        )) {
            if fetchesOnOpen { await session.chainData.fetchIfNone(document, providers: providers) }
        }
        .task(id: LabelKey(inspection: inspection.value, blueprints: blueprintSources.map(\.id) + (document.content.recipe.map { BlueprintCatalog.appliedScripts(in: $0).keys.sorted() } ?? []))) {
            guard let value = inspection.value else { labelled = nil; return }
            let applied = document.content.recipe.map(BlueprintCatalog.appliedScripts(in:)) ?? [:]
            let result = await value.labelling(with: blueprintSources, applied: applied)
            guard !Task.isCancelled else { return }
            labelled = (value, result)
        }
        #if !os(macOS)
        .sheet(isPresented: $showsSettings) {
            SettingsView()
                .twWindowStyle()
        }
        #endif
    }
}

#Preview {
    DocumentShell(document: .preview)
        .environment(ProviderSettingsStore.preview)
        .environment(SigningKeyStore.inMemory())
        .environment(BlueprintLibrary.inMemory())
        .environment(SubmissionTracker(defaults: UserDefaults(suiteName: "preview")!))
        .environment(HardwareAccountStore(defaults: UserDefaults(suiteName: "preview")!))
}

extension DocumentShell {
    private func removeSigningKeys() {
        document.update(
            { $0.recipe = $0.recipe?.removingSigningKeys(network: $0.network) },
            actionName: LocalizedStringResource("Remove Signing Keys", bundle: #bundle), undoManager: undoManager
        )
    }

    /// What an inspection depends on; a change to any of it runs it again.
    struct InspectionKey: Equatable {
        let transaction: Data?
        let network: CardanoNetwork?
        let chainContext: ChainContextSnapshot?
    }

    /// The inspection with datums and redeemers read through the document's
    /// and the library's blueprints.
    private var labelledInspection: LoadState<TransactionInspection> {
        guard case .loaded(let value) = inspection, let labelled, labelled.source == value else { return inspection }
        return .loaded(labelled.result)
    }

    /// The document's blueprints, then the library's.
    private var blueprintSources: [StoredBlueprint] {
        let kept = document.content.recipe?.blueprints ?? []
        return kept + library.blueprints.filter { stored in !kept.contains { $0.id == stored.id } }
    }

    /// What labelling depends on.
    struct LabelKey: Equatable {
        let inspection: TransactionInspection?
        let blueprints: [String]
    }

    private var currentKey: InspectionKey {
        InspectionKey(
            transaction: document.content.transaction,
            network: document.content.network,
            chainContext: document.content.chainContext
        )
    }

    /// Decodes and inspects the document's transaction once, for every section.
    private func inspect() async {
        guard let transaction = document.content.transaction else {
            inspection = .idle
            return
        }
        // Keep showing the last inspection while chain data or the network
        // changes; it is replaced in place.
        if case .loaded = inspection {} else { inspection = .loading }
        let key = currentKey
        do {
            let result = try await TransactionInspector().inspection(
                of: transaction, network: document.content.network, chainContext: document.content.chainContext
            )
            // Stale if the document changed meanwhile. Cancellation alone is
            // not enough: a cancelled task is not always restarted.
            guard currentKey == key else { return }
            inspection = .loaded(result)
        } catch is CancellationError {
        } catch {
            guard currentKey == key else { return }
            inspection = .failed(String(describing: error))
        }
    }
}

/// The Workbench background, only when the view fills the screen.
private struct CompactScreenBackground: ViewModifier {
    let isCompact: Bool

    func body(content: Content) -> some View {
        if isCompact {
            content.twScreenBackground()
        } else {
            content
        }
    }
}
