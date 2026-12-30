import Foundation
import SwiftNaCl
import TxWorkshopCore

/// What fetching a governance anchor found.
public struct AnchorCheck: Sendable, Equatable {
    public enum Status: Sendable, Equatable {
        /// The content hashes to the anchor's hash.
        case matches
        /// The content hashes to something else.
        case mismatch(computed: String)
        /// The content could not be fetched.
        case unreachable(String)
    }

    public let status: Status
    public let byteCount: Int?
    /// The CIP-108 title, or the CIP-119 DRep name; `nil` unless the content
    /// matches its hash.
    public let title: String?
    /// The CIP-108 abstract, or the CIP-119 objectives; `nil` unless the
    /// content matches its hash.
    public let abstract: String?
}

/// Fetches governance anchors (CIP-100) and checks their content against the
/// hash the chain records: Blake2b-256 of the bytes, exactly as served.
public struct AnchorVerifier: Sendable {
    /// Where `ipfs://` anchors are fetched from.
    public static let ipfsGateway = URL(string: "https://ipfs.io/ipfs/")!
    /// Anchors larger than this are not fetched.
    public static let maximumSize = 5 * 1024 * 1024

    private let fetch: BoundedFetch

    public init() {
        self.init(fetch: BoundedFetch(maxBytes: Self.maximumSize))
    }

    init(fetch: BoundedFetch) {
        self.fetch = fetch
    }

    public func check(url: String, expectedHash: String) async -> AnchorCheck {
        let data: Data
        do {
            data = try await download(url)
        } catch {
            return AnchorCheck(status: .unreachable(DisplayText.visible("\(error)")), byteCount: nil, title: nil, abstract: nil)
        }
        let computed = Self.hash(data)
        guard computed == expectedHash.lowercased() else {
            // What it says is not what the chain recorded, so it is not shown.
            return AnchorCheck(status: .mismatch(computed: computed), byteCount: data.count, title: nil, abstract: nil)
        }
        let (title, abstract) = Self.describe(data)
        return AnchorCheck(status: .matches, byteCount: data.count, title: title, abstract: abstract)
    }

    /// The hash of the document at `url`, to write in an anchor.
    public func hash(downloading url: String) async throws -> String {
        Self.hash(try await download(url))
    }

    private func download(_ url: String) async throws -> Data {
        guard let resolved = Self.resolve(url) else { throw AnchorAddressError() }
        return try await fetch.data(from: resolved)
    }

    /// `https` and `http` addresses as they are; `ipfs://<cid>/<path>` through
    /// the gateway.
    static func resolve(_ url: String) -> URL? {
        let trimmed = url.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.lowercased().hasPrefix("ipfs://") {
            let steps = trimmed.dropFirst("ipfs://".count).split(separator: "/", omittingEmptySubsequences: false)
            guard let cid = steps.first, isCID(cid), !steps.dropFirst().contains(where: isUnsafe) else { return nil }
            return URL(string: ipfsGateway.absoluteString + steps.joined(separator: "/"))
        }
        guard let parsed = URL(string: trimmed), ["https", "http"].contains(parsed.scheme?.lowercased()), parsed.host() != nil else { return nil }
        return parsed
    }

    /// Whether `text` is a content identifier: version 0, or version 1 in base
    /// 32, 36, 58 or 16.
    private static func isCID(_ text: Substring) -> Bool {
        text.wholeMatch(of: /Qm[1-9A-HJ-NP-Za-km-z]{44}|b[a-z2-7]{50,120}|k[a-z0-9]{45,120}|z[1-9A-HJ-NP-Za-km-z]{40,120}|f[0-9a-f]{64,160}/) != nil
    }

    /// Whether a step of an IPFS path would leave its document.
    private static func isUnsafe(_ step: Substring) -> Bool {
        let plain = step.removingPercentEncoding ?? "."
        return plain == "." || plain == ".." || plain.contains(/[\/\\?#]/) || step.contains(/[?#]/)
    }

    static func hash(_ data: Data) -> String {
        let digest = (try? Hash().blake2b(data: data, digestSize: 32, encoder: RawEncoder.self)) ?? Data()
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    /// The title and abstract of a CIP-108 governance action, or the name and
    /// objectives of a CIP-119 DRep, from the anchor's JSON-LD `body`.
    static func describe(_ data: Data) -> (title: String?, abstract: String?) {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
            let body = object["body"] as? [String: Any]
        else { return (nil, nil) }
        func text(_ key: String) -> String? {
            if let value = body[key] as? String { return value }
            if let value = body[key] as? [String: Any], let inner = value["@value"] as? String { return inner }
            return nil
        }
        return (
            (text("title") ?? text("givenName")).map { DisplayText.visible($0) },
            (text("abstract") ?? text("objectives")).map { DisplayText.visible($0, keepsLineBreaks: true) }
        )
    }
}

/// An anchor's address is not one that can be fetched.
struct AnchorAddressError: Error, CustomStringConvertible {
    var description: String { "Not a web or IPFS address." }
}
