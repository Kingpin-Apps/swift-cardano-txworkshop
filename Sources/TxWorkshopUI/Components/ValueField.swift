import SwiftUI
import TxWorkshopCore
import TxWorkshopEngine

/// A testnet named in the file an address was read from, such as
/// `alice.preview.addr`, to tell preprod from preview.
@MainActor @Observable
final class BuildNetworkHints {
    var fromFileName: CardanoNetwork?
}

extension EnvironmentValues {
    /// The network of the document being edited, for reading keys and key
    /// hashes as addresses and refusing addresses from another network.
    @Entry var documentNetwork: CardanoNetwork? = nil
}

/// A field for a value that can be given in several forms: pasted as
/// bech32, hex or a key file's JSON, or read from a file (`.addr`, `.vkey`,
/// `.skey`, id files, `pool.json`, scripts, datums). The line below says
/// what it was read as, or why it can't be. The label sits small above the
/// value, so a long one never squeezes or hides it.
struct ValueField: View {
    let kind: ValueKind
    @Binding var text: String
    let prompt: Text
    var axis: Axis = .horizontal
    @Environment(\.documentNetwork) private var network
    @Environment(BuildNetworkHints.self) private var networkHints: BuildNetworkHints?
    @State private var isImporting = false
    /// The form of the last file read, while the field still holds its value.
    @State private var loaded: ReadValue?
    @State private var fileProblem: String?
    /// What was typed for Plutus data, while the recipe keeps it in a form that
    /// reads one way only.
    @State private var typed: String?
    /// What was done with a signing key put in the field.
    @State private var removedKey: ValueReader.WithoutSigningKeys?
    @FocusState private var isFocused: Bool

    /// The text to edit. Digits typed as Plutus data are a number, and are kept
    /// as one.
    private var editedText: Binding<String> {
        guard kind == .plutusData else { return $text }
        return Binding {
            if let typed, ValueReader.stored(typed: typed) == text { typed } else { ValueReader.typed(stored: text) }
        } set: { new in
            // Fields write back what they show; that is not typing.
            guard new != ValueReader.typed(stored: text) || typed != nil else { return }
            typed = new
            text = ValueReader.stored(typed: new)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: TWSpacing.xxs) {
            prompt
                .font(.caption)
                .foregroundStyle(TWColor.secondaryText)
                .accessibilityHidden(true)
            HStack(alignment: .firstTextBaseline) {
                TextField(text: editedText, axis: axis) { prompt }
                    .labelsHidden()
                    .focused($isFocused)
                    .font(TWFont.bytesSmall)
                    .autocorrectionDisabled()
                    #if os(iOS) || os(visionOS)
                    .textInputAutocapitalization(.never)
                    #endif
                Button {
                    isImporting = true
                } label: {
                    Label {
                        Text("Choose File…", bundle: #bundle)
                    } icon: {
                        Image(systemName: "doc.badge.plus")
                    }
                    .labelStyle(.iconOnly)
                    .twHitTarget()
                }
                .buttonStyle(.borderless)
                .help(Text("Read it from a file", bundle: #bundle))
            }
            status
        }
        .fileImporter(isPresented: $isImporting, allowedContentTypes: [.data]) { result in
            if case .success(let url) = result { load(url) }
        }
        // A file that couldn't be read says so only until the field changes:
        // a value typed or pasted after it is judged on its own.
        .onChange(of: text) { old, new in
            fileProblem = nil
            // Hex typed a digit at a time passes the length of a key, so it is
            // judged when the field is left.
            let isTyped = isFocused && abs(new.count - old.count) == 1
            removeSigningKeys(hexKeys: !isTyped)
        }
        .onChange(of: isFocused) { _, isFocused in
            if !isFocused { removeSigningKeys(hexKeys: true) }
        }
    }

    /// Takes signing keys out before anything can save them.
    private func removeSigningKeys(hexKeys: Bool) {
        guard let without = ValueReader.withoutSigningKeys(text, kind: kind, network: network, hexKeys: hexKeys) else { return }
        removedKey = without
        typed = nil
        text = without.text
    }

    @ViewBuilder private var status: some View {
        if let fileProblem {
            caption(fileProblem, systemImage: "exclamationmark.triangle", color: TWColor.warning)
        } else if let removedKey, removedKey.text == text {
            caption(
                removedKey.note, systemImage: removedKey.isReplaced ? "checkmark.circle" : "exclamationmark.triangle",
                color: removedKey.isReplaced ? TWColor.success : TWColor.warning
            )
        } else if kind == .plutusData, let both = ValueReader.ambiguous(text) {
            AmbiguousDataChoice(both: both) { chosen in
                typed = nil
                text = chosen
            }
        } else if let loaded, loaded.value == text {
            caption(loaded.form, systemImage: "checkmark.circle", color: TWColor.success)
        } else if !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            switch Result(catching: { try ValueReader.read(kind, text: text, network: network) }) {
            case .success(let read):
                caption(read.form, systemImage: "checkmark.circle", color: TWColor.success)
            case .failure(let error):
                caption(String(describing: error), systemImage: "exclamationmark.triangle", color: TWColor.warning)
            }
        }
    }

    private func caption(_ message: String, systemImage: String, color: Color) -> some View {
        Label {
            Text(verbatim: message)
        } icon: {
            Image(systemName: systemImage)
        }
        .labelStyle(.status(color))
        .font(.caption)
        .foregroundStyle(TWColor.secondaryText)
    }

    private func load(_ url: URL) {
        let accessing = url.startAccessingSecurityScopedResource()
        defer { if accessing { url.stopAccessingSecurityScopedResource() } }
        let data = (try? Data(contentsOf: url)) ?? Data()
        if let named = NetworkGuess.network(inFileName: url.lastPathComponent), let text = String(data: data, encoding: .utf8),
            NetworkGuess.hint(for: kind, text: text) != nil {
            networkHints?.fromFileName = named
        }
        do {
            let read = try ValueReader.read(kind, file: data, name: url.lastPathComponent, network: network, folder: url.deletingLastPathComponent())
            loaded = read
            fileProblem = nil
            text = read.value
        } catch {
            fileProblem = "\(url.lastPathComponent): \(error)"
        }
    }
}

/// Asks which of two readings digits kept by an earlier version of the app
/// have. The app does not guess: one is not the other.
struct AmbiguousDataChoice: View {
    let both: ValueReader.AmbiguousData
    let onChoose: (String) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: TWSpacing.xs) {
            Label {
                Text("These digits can be a number or CBOR. Choose which was meant.", bundle: #bundle)
            } icon: {
                Image(systemName: "exclamationmark.triangle")
            }
            .labelStyle(.status(TWColor.warning))
            .font(.caption)
            Button {
                onChoose(both.asNumber)
            } label: {
                Text("The number \(both.number)", bundle: #bundle).contentShape(.rect)
            }
            .buttonStyle(.bordered)
            .accessibilityIdentifier("dataAsNumber")
            Button {
                onChoose(both.asCBOR)
            } label: {
                Text("CBOR for \(both.meaning)", bundle: #bundle).contentShape(.rect)
            }
            .buttonStyle(.bordered)
            .accessibilityIdentifier("dataAsCBOR")
        }
    }
}

/// Says that the build form holds a signing key, with a way to take it out.
struct SigningKeyWarning: View {
    let onRemove: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: TWSpacing.s) {
            Label {
                Text("The build form holds a signing key, or hex that could be one. Anyone who gets this document can use it, and the document is not saved while it is there. If you shared the document, move what the key controls to a new one.", bundle: #bundle)
            } icon: {
                Image(systemName: "key.slash")
            }
            .labelStyle(.status(TWColor.failure))
            Button(action: onRemove) {
                Text("Remove Signing Keys", bundle: #bundle).contentShape(.rect)
            }
            .buttonStyle(.bordered)
            .accessibilityIdentifier("removeSigningKeys")
        }
    }
}

/// An anchor hash: typed, read from the anchor's file, or computed by
/// downloading the anchor URL.
struct AnchorHashField: View {
    @Binding var hash: String
    let url: String
    let prompt: Text
    @State private var isHashing = false
    @State private var problem: String?

    var body: some View {
        ValueField(kind: .anchorHash, text: $hash, prompt: prompt)
        if !url.trimmingCharacters(in: .whitespaces).isEmpty {
            Button(action: hashURL) {
                Text("Hash the Anchor URL", bundle: #bundle)
                    .opacity(isHashing ? 0 : 1)
                    .overlay { if isHashing { ProgressView() } }
            }
            .buttonStyle(.borderless)
            .disabled(isHashing)
            if let problem {
                TWErrorText(problem)
            }
        }
    }

    private func hashURL() {
        isHashing = true
        problem = nil
        let url = url
        Task {
            defer { isHashing = false }
            do {
                hash = try await AnchorVerifier().hash(downloading: url)
            } catch {
                problem = String(describing: error)
            }
        }
    }
}
