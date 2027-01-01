import Foundation
import TxWorkshopCore

extension ValueReader {
    /// Text whose signing keys were taken out.
    public struct WithoutSigningKeys: Sendable, Equatable {
        /// The text, each key replaced by the value it gives, or removed when
        /// it gives none.
        public let text: String
        /// What was done, for showing beside the field.
        public let note: String
        /// Whether every key gave a value.
        public let isReplaced: Bool
    }

    /// `text` with each signing key in it replaced by the value of `kind` it
    /// gives (an address, a key hash…); `nil` when it holds none. Pass a `nil`
    /// kind for text no key gives a value for.
    ///
    /// Hex as long as a key is taken out too where `kind` has no value of that
    /// length. Pass `false` for `hexKeys` where any bytes are a value, or
    /// while hex is being typed and passes that length on its way.
    public static func withoutSigningKeys(
        _ text: String, kind: ValueKind?, network: CardanoNetwork?, hexKeys: Bool = true
    ) -> WithoutSigningKeys? {
        guard SigningKeyText.isPresent(in: text) else {
            return hexKeys ? kind.flatMap { withoutHexKeys(text, kind: $0) } : nil
        }
        var result = ""
        var end = text.startIndex
        var form: String?
        var reason: String?
        for range in objects(in: text) {
            let object = String(text[range])
            guard SigningKeyText.isPresent(in: object) else { continue }
            var value = ""
            do {
                guard let kind else { throw ValueReadError("A signing key does not belong here.") }
                let read = try read(kind, text: object, network: network)
                (value, form) = (read.value, read.form)
            } catch {
                reason = String(describing: error)
            }
            result += text[end..<range.lowerBound] + value
            end = range.upperBound
        }
        result += text[end...]
        for range in SigningKeyText.bech32Keys(in: result).reversed() {
            result.removeSubrange(range)
            reason = "Give the verification key, its hash or an address instead."
        }
        for range in SigningKeyHex.provenKeys(in: result).reversed() {
            result.removeSubrange(range)
            reason = "Give the verification key, its hash or an address instead."
        }
        // A key cut short, or quoted inside other text.
        if SigningKeyText.isPresent(in: result) {
            result = ""
            reason = reason ?? "Give the verification key, its hash or an address instead."
        }
        if hexKeys, let kind, let without = withoutHexKeys(result, kind: kind) {
            result = without.text
            if !without.isReplaced { reason = reason ?? "Give the verification key, its hash or an address instead." }
        }
        result = result.trimmingCharacters(in: .whitespacesAndNewlines)
        if let reason {
            return WithoutSigningKeys(text: result, note: "That was a signing key, so it was removed and not kept. \(reason)", isReplaced: false)
        }
        return WithoutSigningKeys(text: result, note: "\(form ?? "Its public value"). The signing key was not kept.", isReplaced: true)
    }

    /// `text`, one value a line, without the lines that are hex as long as a
    /// key. A pool's public cold key becomes the pool's id, which also keeps
    /// out the few signing keys that pass for a public one.
    private static func withoutHexKeys(_ text: String, kind: ValueKind) -> WithoutSigningKeys? {
        let allowsAddress: Bool
        switch kind {
        case .address, .stakeAddress, .keyHash: allowsAddress = true
        case .pool, .drep, .drepKeyHash, .committeeHotKeyHash, .committeeColdKeyHash, .policyID: allowsAddress = false
        // A 32-byte hash or other bytes belong in these.
        case .vrfKeyHash, .govActionID, .anchorHash, .assetName, .plutusData, .plutusScript, .nativeScript, .transactionInput: return nil
        }
        var form: String?
        var isRemoved = false
        var kept: [String] = []
        // One key may be broken over the lines.
        let values = SigningKeyHex.couldBeKey(text, allowsAddress: allowsAddress) ? [text] : text.components(separatedBy: .newlines)
        for value in values {
            guard SigningKeyHex.couldBeKey(value, allowsAddress: allowsAddress) else { kept.append(value); continue }
            if kind == .pool, let read = try? pool(value.filter { !$0.isWhitespace }) {
                kept.append(read.value)
                form = read.form
            } else {
                isRemoved = true
            }
        }
        let result = kept.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        if isRemoved {
            let instead = kind == .policyID
                ? "A policy id is 56 hex characters." : "Give the key's hash, its verification key file or an address or id instead."
            return WithoutSigningKeys(text: result, note: "That could be a signing key, so it was removed and not kept. \(instead)", isReplaced: false)
        }
        return form.map { WithoutSigningKeys(text: result, note: $0, isReplaced: true) }
    }

    /// The outermost `{…}` spans of `text`, ignoring braces in strings.
    private static func objects(in text: String) -> [Range<String.Index>] {
        var found: [Range<String.Index>] = []
        var depth = 0
        var start = text.startIndex
        var inString = false
        var escaped = false
        for index in text.indices {
            let character = text[index]
            if inString {
                if escaped { escaped = false } else if character == "\\" { escaped = true } else if character == "\"" { inString = false }
                continue
            }
            switch character {
            case "\"" where depth > 0: inString = true
            case "{":
                if depth == 0 { start = index }
                depth += 1
            case "}" where depth > 0:
                depth -= 1
                if depth == 0 { found.append(start..<text.index(after: index)) }
            default: break
            }
        }
        return found
    }
}

extension BuildRecipe {
    /// The recipe with every signing key in it replaced by the public value
    /// its field stands for, or removed when there is none. For documents
    /// saved before the app stopped keeping them.
    public func removingSigningKeys(network: CardanoNetwork?) -> BuildRecipe {
        guard holdsSigningKey else { return self }
        var r = self
        func clean(_ text: inout String, _ kind: ValueKind? = nil, hexKeys: Bool = true) {
            if let without = ValueReader.withoutSigningKeys(text, kind: kind, network: network, hexKeys: hexKeys) { text = without.text }
        }
        func clean(_ lines: inout [String], _ kind: ValueKind? = nil) {
            for index in lines.indices { clean(&lines[index], kind) }
            // A key file split over the lines.
            if let without = ValueReader.withoutSigningKeys(lines.joined(separator: "\n"), kind: kind, network: network) {
                lines = without.text.split(whereSeparator: \.isNewline).map(String.init)
            }
            lines.removeAll { $0.trimmingCharacters(in: .whitespaces).isEmpty }
        }
        func clean(_ value: BlueprintValue) -> BlueprintValue {
            switch value {
            case .integer(var text): clean(&text); return .integer(text)
            case .bytes(var text): clean(&text, .keyHash, hexKeys: false); return .bytes(text)
            case .data(var text): clean(&text); return .data(text)
            case .text(var text): clean(&text); return .text(text)
            case .list(let items): return .list(items.map(clean))
            case .map(let entries): return .map(entries.map { .init(key: clean($0.key), value: clean($0.value)) })
            case .constructor(let index, let fields): return .constructor(index: index, fields: fields.map(clean))
            case .pair(let first, let second): return .pair(clean(first), clean(second))
            case .unit, .boolean: return value
            }
        }
        func clean(_ form: inout BlueprintForm?) {
            if let value = form?.value { form?.value = clean(value) }
        }
        func clean(_ parameters: inout BlueprintParameters?) {
            if let values = parameters?.values { parameters?.values = values.map(clean) }
        }
        func clean(_ script: ScriptDraft) -> ScriptDraft {
            switch script {
            case .native(var json): clean(&json); return .native(json: json)
            case .plutus(let version, var hex): clean(&hex); return .plutus(version: version, cborHex: hex)
            case .reference(var input): clean(&input); return .reference(input: input)
            }
        }

        clean(&r.sourceAddresses, .address)
        clean(&r.utxos)
        clean(&r.fixedInputs)
        clean(&r.excludedInputs)
        clean(&r.collateral)
        clean(&r.referenceInputs)
        clean(&r.requiredSigners, .keyHash)
        clean(&r.changeAddress, .address)
        clean(&r.message)
        for i in r.outputs.indices {
            clean(&r.outputs[i].address, .address)
            for j in r.outputs[i].assets.indices {
                clean(&r.outputs[i].assets[j].policyID, .policyID)
                clean(&r.outputs[i].assets[j].assetNameHex)
            }
            switch r.outputs[i].datum {
            case .none: break
            case .hash(var text): clean(&text); r.outputs[i].datum = .hash(text)
            case .inline(var text): clean(&text); r.outputs[i].datum = .inline(text)
            case .hashed(var text): clean(&text); r.outputs[i].datum = .hashed(text)
            }
            if var script = r.outputs[i].referenceScript { clean(&script); r.outputs[i].referenceScript = script }
            clean(&r.outputs[i].datumForm)
        }
        for i in r.mints.indices {
            r.mints[i].script = clean(r.mints[i].script)
            for j in r.mints[i].assets.indices {
                clean(&r.mints[i].assets[j].policyID, .policyID)
                clean(&r.mints[i].assets[j].assetNameHex)
            }
            clean(&r.mints[i].redeemer)
            clean(&r.mints[i].redeemerForm)
            clean(&r.mints[i].scriptParameters)
        }
        for i in r.scriptInputs.indices {
            clean(&r.scriptInputs[i].input)
            r.scriptInputs[i].script = r.scriptInputs[i].script.map(clean)
            clean(&r.scriptInputs[i].datum)
            clean(&r.scriptInputs[i].redeemer)
            clean(&r.scriptInputs[i].datumForm)
            clean(&r.scriptInputs[i].redeemerForm)
            clean(&r.scriptInputs[i].scriptParameters)
        }
        for i in r.certificates.indices {
            r.certificates[i].certificate = r.certificates[i].certificate.mapText { text, kind in
                var text = text
                clean(&text, kind)
                return text
            }
        }
        for i in r.withdrawals.indices { clean(&r.withdrawals[i].stakeAddress, .stakeAddress) }
        for i in r.votes.indices {
            let kind: ValueKind = switch r.votes[i].voter {
            case .drep: .drepKeyHash
            case .stakePool: .pool
            case .committee: .committeeHotKeyHash
            }
            clean(&r.votes[i].voterID, kind)
            clean(&r.votes[i].action)
            clean(&r.votes[i].anchorURL)
            clean(&r.votes[i].anchorHash)
        }
        for i in r.proposals.indices {
            if case .treasuryWithdrawal(var address, let lovelace) = r.proposals[i].kind {
                clean(&address, .stakeAddress)
                r.proposals[i].kind = .treasuryWithdrawal(stakeAddress: address, lovelace: lovelace)
            }
            clean(&r.proposals[i].returnAddress, .stakeAddress)
            clean(&r.proposals[i].anchorURL)
            clean(&r.proposals[i].anchorHash)
        }
        r.blueprints.removeAll { SigningKeyText.isPresent(in: $0.json) }
        return r
    }
}

extension CertificateDraft {
    /// The certificate with each text field changed by `change`, given what
    /// kind of value the field holds.
    fileprivate func mapText(_ change: (String, ValueKind?) -> String) -> CertificateDraft {
        func stake(_ text: String) -> String { change(text, .stakeAddress) }
        func pool(_ text: String) -> String { change(text, .pool) }
        func drep(_ text: String) -> String { change(text, .drep) }
        func other(_ text: String) -> String { change(text, nil) }
        switch self {
        case .registerStake(let address): return .registerStake(stakeAddress: stake(address))
        case .deregisterStake(let address): return .deregisterStake(stakeAddress: stake(address))
        case .registerStakeLegacy(let address): return .registerStakeLegacy(stakeAddress: stake(address))
        case .deregisterStakeLegacy(let address): return .deregisterStakeLegacy(stakeAddress: stake(address))
        case .delegateStake(let address, let id): return .delegateStake(stakeAddress: stake(address), pool: pool(id))
        case .delegateVote(let address, let to): return .delegateVote(stakeAddress: stake(address), drep: drep(to))
        case .delegateStakeAndVote(let address, let id, let to):
            return .delegateStakeAndVote(stakeAddress: stake(address), pool: pool(id), drep: drep(to))
        case .registerAndDelegateStake(let address, let id): return .registerAndDelegateStake(stakeAddress: stake(address), pool: pool(id))
        case .registerAndDelegateVote(let address, let to): return .registerAndDelegateVote(stakeAddress: stake(address), drep: drep(to))
        case .registerAndDelegateStakeAndVote(let address, let id, let to):
            return .registerAndDelegateStakeAndVote(stakeAddress: stake(address), pool: pool(id), drep: drep(to))
        case .registerPool(var draft):
            draft.pool = pool(draft.pool)
            draft.vrfKey = change(draft.vrfKey, .vrfKeyHash)
            draft.margin = other(draft.margin)
            draft.rewardAccount = stake(draft.rewardAccount)
            draft.owners = draft.owners.map(stake)
            for index in draft.relays.indices { draft.relays[index].host = other(draft.relays[index].host) }
            draft.metadataURL = other(draft.metadataURL)
            draft.metadataHash = other(draft.metadataHash)
            return .registerPool(draft)
        case .retirePool(let id, let epoch): return .retirePool(pool: pool(id), epoch: epoch)
        case .registerDRep(let key, let url, let hash):
            return .registerDRep(keyHash: change(key, .drepKeyHash), anchorURL: other(url), anchorHash: other(hash))
        case .unregisterDRep(let key): return .unregisterDRep(keyHash: change(key, .drepKeyHash))
        case .updateDRep(let key, let url, let hash):
            return .updateDRep(keyHash: change(key, .drepKeyHash), anchorURL: other(url), anchorHash: other(hash))
        case .authorizeCommitteeHot(let cold, let hot):
            return .authorizeCommitteeHot(coldKey: change(cold, .committeeColdKeyHash), hotKey: change(hot, .committeeHotKeyHash))
        case .resignCommitteeCold(let cold, let url, let hash):
            return .resignCommitteeCold(coldKey: change(cold, .committeeColdKeyHash), anchorURL: other(url), anchorHash: other(hash))
        }
    }
}
