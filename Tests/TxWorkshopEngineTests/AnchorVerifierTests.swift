import Foundation
import Synchronization
import Testing

@testable import TxWorkshopEngine

/// Serves canned anchors by URL.
final class AnchorURLProtocol: URLProtocol, @unchecked Sendable {
    nonisolated(unsafe) static var bodies: [String: Data] = [:]

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let body = Self.bodies[request.url!.absoluteString]
        let response = HTTPURLResponse(url: request.url!, statusCode: body == nil ? 404 : 200, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: body ?? Data())
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

@Suite("Governance anchors", .serialized)
struct AnchorVerifierTests {
    static let document = Data(#"{"@context": {}, "body": {"title": "Raise the fee", "abstract": {"@value": "Why and how."}}}"#.utf8)

    /// Requests answered by `answers`, with no network and no name lookups:
    /// `private.example` stands for a host on the local network.
    static func fetch(_ answers: URLProtocol.Type, maxBytes: Int = AnchorVerifier.maximumSize, timeout: TimeInterval = 30) -> BoundedFetch {
        let name = NSStringFromClass(answers)
        return BoundedFetch(maxBytes: maxBytes, timeout: timeout) {
            let configuration = URLSessionConfiguration.ephemeral
            configuration.protocolClasses = [NSClassFromString(name)!]
            return configuration
        } isPrivate: { $0 == "private.example" }
    }

    static let cid = "bafybeigdyrzt5sfp7udm7hu76uh7y26nf3efuylqabf3oclgtqy55fbzdi"

    func verifier() -> AnchorVerifier {
        AnchorURLProtocol.bodies = [
            "https://example.com/anchor.jsonld": Self.document,
            "https://ipfs.io/ipfs/\(Self.cid)": Self.document,
        ]
        return AnchorVerifier(fetch: Self.fetch(AnchorURLProtocol.self))
    }

    @Test("Content that hashes to the anchor matches, and its title is read")
    func matches() async {
        let check = await verifier().check(url: "https://example.com/anchor.jsonld", expectedHash: AnchorVerifier.hash(Self.document))
        #expect(check.status == .matches)
        #expect(check.title == "Raise the fee")
        #expect(check.abstract == "Why and how.")
        #expect(check.byteCount == Self.document.count)
    }

    @Test("Other content is a mismatch, with the hash it has")
    func mismatch() async {
        let check = await verifier().check(url: "https://example.com/anchor.jsonld", expectedHash: String(repeating: "0", count: 64))
        #expect(check.status == .mismatch(computed: AnchorVerifier.hash(Self.document)))
        // Its title is not the one the chain recorded.
        #expect(check.title == nil)
        #expect(check.abstract == nil)
    }

    @Test("IPFS anchors go through the gateway")
    func ipfs() async {
        let check = await verifier().check(url: "ipfs://\(Self.cid)", expectedHash: AnchorVerifier.hash(Self.document))
        #expect(check.status == .matches)
    }

    @Test("Missing and unsupported anchors are unreachable")
    func unreachable() async {
        guard case .unreachable = await verifier().check(url: "https://example.com/gone", expectedHash: "").status else {
            Issue.record("a 404 should be unreachable"); return
        }
        guard case .unreachable = await verifier().check(url: "ftp://example.com/x", expectedHash: "").status else {
            Issue.record("ftp should be unsupported"); return
        }
    }

    @Test("The hash is Blake2b-256 of the bytes")
    func knownHash() {
        // Blake2b-256 of the empty string.
        #expect(AnchorVerifier.hash(Data()) == "0e5751c026e543b2e8ab2eb06099daa1d1e5df47778f7787faab45cdf12fe3a8")
    }

    @Test("The hash for a new anchor comes from the same limited download")
    func hashForAnchor() async throws {
        #expect(try await verifier().hash(downloading: "https://example.com/anchor.jsonld") == AnchorVerifier.hash(Self.document))
        await #expect(throws: BoundedFetchError.privateHost("private.example")) { try await verifier().hash(downloading: "http://private.example/x") }
    }

    @Test("Only web addresses and IPFS paths resolve", arguments: [
        "ipfs:////evil.example/x", "ipfs://http://127.0.0.1:1/x", "ipfs://../../x", "ipfs://\(cid)/../../x", "ipfs://\(cid)/%2e%2e/x",
        "ipfs://\(cid)?x=1", "ipfs://\(cid)/a#b", "ipfs://", "file:///etc/passwd", "ftp://example.com/x", "https:", "javascript:alert(1)",
    ])
    func refusedAddresses(_ address: String) {
        #expect(AnchorVerifier.resolve(address) == nil)
    }

    @Test("An IPFS path keeps its folders")
    func ipfsPath() {
        #expect(AnchorVerifier.resolve("ipfs://\(Self.cid)/a/b.json")?.absoluteString == "https://ipfs.io/ipfs/\(Self.cid)/a/b.json")
        #expect(AnchorVerifier.resolve("HTTPS://example.com/x") != nil)
    }

    @Test("An anchor's title shows its hidden characters")
    func hiddenCharacters() {
        let (title, abstract) = AnchorVerifier.describe(Data(#"{"body": {"title": "a\u202Eb", "abstract": "one\ntwo\u200B"}}"#.utf8))
        #expect(title == #"a\u{202E}b"#)
        #expect(abstract == "one\ntwo\\u{200B}")
    }

    @Test("Addresses that are not public are refused", arguments: [
        "127.0.0.1", "10.1.2.3", "172.16.0.1", "192.168.1.1", "169.254.169.254", "100.64.0.1", "0.0.0.0", "224.0.0.1", "255.255.255.255",
        "127.1", "2130706433", "0x7f000001", "::1", "::", "fe80::1", "fc00::1", "fd12::1", "ff02::1", "::ffff:127.0.0.1", "::ffff:10.0.0.1",
        "64:ff9b::7f00:1", "2002:7f00:1::",
    ])
    func privateAddresses(_ address: String) throws {
        #expect(try BoundedFetch.isPrivate(host: address))
    }

    @Test("Public addresses are allowed", arguments: ["1.1.1.1", "172.32.0.1", "100.128.0.1", "::ffff:1.1.1.1", "2606:4700:4700::1111"])
    func publicAddresses(_ address: String) throws {
        #expect(try !BoundedFetch.isPrivate(host: address))
    }

    @Test("A download stops at its size limit, not at the end of the body")
    func sizeLimit() async {
        EndlessURLProtocol.sent.withLock { $0 = 0 }
        await #expect(throws: BoundedFetchError.tooLarge) {
            try await Self.fetch(EndlessURLProtocol.self, maxBytes: 1 << 20).data(from: URL(string: "https://example.com/endless")!)
        }
        #expect(EndlessURLProtocol.sent.withLock { $0 } < 100 << 20)
    }

    @Test("A download that never ends stops at its deadline")
    func deadline() async {
        await #expect(throws: BoundedFetchError.timedOut) {
            try await Self.fetch(EndlessURLProtocol.self, maxBytes: .max, timeout: 1).data(from: URL(string: "https://example.com/endless")!)
        }
    }

    @Test("Every redirect is checked", arguments: [
        ("https://private.example/x", BoundedFetchError.privateHost("private.example")), ("http://example.com/x", .insecureRedirect),
        ("file:///etc/passwd", .notAWebAddress), ("https://example.com/again", .tooManyRedirects),
    ])
    func redirects(target: String, error: BoundedFetchError) async {
        RedirectURLProtocol.target.withLock { $0 = target }
        await #expect(throws: error) {
            try await Self.fetch(RedirectURLProtocol.self).data(from: URL(string: "https://example.com/start")!)
        }
    }
}

/// Sends a body that goes on until the request is stopped.
@objc(TWEndlessURLProtocol)
final class EndlessURLProtocol: URLProtocol, @unchecked Sendable {
    static let sent = Mutex(0)
    private let isStopped = Mutex(false)

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!, cacheStoragePolicy: .notAllowed)
        Thread.detachNewThread { [self] in
            while !isStopped.withLock({ $0 }) {
                client?.urlProtocol(self, didLoad: Data(count: 64 << 10))
                Self.sent.withLock { $0 += 64 << 10 }
                Thread.sleep(forTimeInterval: 0.002)
            }
        }
    }
    override func stopLoading() { isStopped.withLock { $0 = true } }
}

/// Redirects every request to `target`.
@objc(TWRedirectURLProtocol)
final class RedirectURLProtocol: URLProtocol, @unchecked Sendable {
    static let target = Mutex("")

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        let target = Self.target.withLock { $0 }
        let response = HTTPURLResponse(url: request.url!, statusCode: 302, httpVersion: nil, headerFields: ["Location": target])!
        client?.urlProtocol(self, wasRedirectedTo: URLRequest(url: URL(string: target)!), redirectResponse: response)
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}
