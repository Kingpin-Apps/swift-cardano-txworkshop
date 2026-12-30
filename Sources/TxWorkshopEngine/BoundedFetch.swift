import Darwin
import Foundation

/// Why a document at an address from a transaction was not downloaded.
enum BoundedFetchError: Error, Equatable, CustomStringConvertible {
    case notAWebAddress
    case unknownHost(String)
    case privateHost(String)
    case insecureRedirect
    case tooManyRedirects
    case status(Int)
    case tooLarge
    case timedOut
    case failed(String)

    var description: String {
        switch self {
        case .notAWebAddress: "Not a web address."
        case .unknownHost(let host): "The host \(host) could not be found."
        case .privateHost(let host): "\(host) is on this device or its local network, where a public document cannot be."
        case .insecureRedirect: "The server redirects from https to http."
        case .tooManyRedirects: "The server redirects too often."
        case .status(let code): "HTTP \(code)"
        case .tooLarge: "Larger than 5 MB."
        case .timedOut: "The download took too long."
        case .failed(let reason): reason
        }
    }
}

/// Downloads a document whose address a stranger chose. Only http and https
/// are allowed, the size is limited while the body arrives, and the whole
/// transfer has a deadline. The address and every redirect are checked before
/// they are requested: a host that is, or resolves to, a loopback, private or
/// link-local address is refused. The host is resolved again for the request,
/// so a name server that changes its answer in between can get past the check.
struct BoundedFetch: Sendable {
    static let maxRedirects = 5

    var maxBytes: Int
    var timeout: TimeInterval = 30
    /// How requests are made; tests answer them without a network.
    var configuration: @Sendable () -> URLSessionConfiguration = { .ephemeral }
    /// Whether a host is, or resolves to, an address that is not public.
    var isPrivate: @Sendable (String) throws -> Bool = { try BoundedFetch.isPrivate(host: $0) }

    func data(from url: URL) async throws -> Data {
        // Resolving can block, so it stays off the cooperative threads.
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
            DispatchQueue.global().async { continuation.resume(with: Result { try check(url) }) }
        }
        return try await FetchDelegate(fetch: self).start(url)
    }

    /// Throws when `url` may not be requested at all.
    func check(_ url: URL?) throws {
        guard let url, ["https", "http"].contains(url.scheme?.lowercased()), let host = url.host(percentEncoded: false), !host.isEmpty else {
            throw BoundedFetchError.notAWebAddress
        }
        let name = host.trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
        if try isPrivate(name) { throw BoundedFetchError.privateHost(name) }
    }

    static func isPrivate(host: String) throws -> Bool {
        var hints = addrinfo()
        hints.ai_family = AF_UNSPEC
        hints.ai_socktype = SOCK_STREAM
        var list: UnsafeMutablePointer<addrinfo>?
        // Also reads numeric forms such as 127.1 and 2130706433.
        guard getaddrinfo(host, nil, &hints, &list) == 0, let first = list else { throw BoundedFetchError.unknownHost(host) }
        defer { freeaddrinfo(first) }
        return sequence(first: first, next: { $0.pointee.ai_next }).contains { entry in
            guard let address = entry.pointee.ai_addr else { return false }
            switch entry.pointee.ai_family {
            case AF_INET:
                return isPrivate(address.withMemoryRebound(to: sockaddr_in.self, capacity: 1) {
                    withUnsafeBytes(of: $0.pointee.sin_addr) { Array($0) }
                })
            case AF_INET6:
                return isPrivate(address.withMemoryRebound(to: sockaddr_in6.self, capacity: 1) {
                    withUnsafeBytes(of: $0.pointee.sin6_addr) { Array($0) }
                })
            default: return false
            }
        }
    }

    /// Whether an address of 4 or 16 bytes is anything but a public unicast one.
    static func isPrivate(_ bytes: [UInt8]) -> Bool {
        if bytes.count == 4 {
            switch (bytes[0], bytes[1]) {
            case (0, _), (10, _), (127, _), (169, 254), (172, 16...31), (192, 168): return true
            case (100, 64...127): return true  // carrier-grade NAT
            case (192, 0): return bytes[2] == 0
            case (198, 18...19): return true  // benchmarking
            case (224..., _): return true  // multicast, reserved, broadcast
            default: return false
            }
        }
        guard bytes.count == 16 else { return true }
        // Addresses that carry an IPv4 one: compatible, mapped, NAT64 and 6to4.
        if bytes[0..<10].allSatisfy({ $0 == 0 }), bytes[10] == bytes[11], bytes[10] == 0 || bytes[10] == 0xFF {
            return isPrivate(Array(bytes[12...]))
        }
        if bytes[0..<4].elementsEqual([0x00, 0x64, 0xFF, 0x9B]) {
            return !bytes[4..<12].allSatisfy { $0 == 0 } || isPrivate(Array(bytes[12...]))
        }
        if bytes[0] == 0x20, bytes[1] == 0x02 { return isPrivate(Array(bytes[2..<6])) }
        if bytes[0] & 0xFE == 0xFC { return true }  // unique local
        if bytes[0] == 0xFE, bytes[1] >= 0x80 { return true }  // link local, site local
        return bytes[0] == 0xFF  // multicast
    }
}

/// One download, and the delegate of its own session.
private final class FetchDelegate: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    private let fetch: BoundedFetch
    // Used on the delegate queue only, except `continuation`, which is set
    // before the task starts.
    private var body = Data()
    private var redirects = 0
    private var continuation: CheckedContinuation<Data, any Error>?
    // The first reason to stop is also set by the deadline, so it needs the lock.
    private let lock = NSLock()
    private var failure: (any Error)?
    private var isAnsweringRedirect = false

    init(fetch: BoundedFetch) {
        self.fetch = fetch
    }

    func start(_ url: URL) async throws -> Data {
        let configuration = fetch.configuration()
        configuration.timeoutIntervalForRequest = fetch.timeout
        configuration.timeoutIntervalForResource = fetch.timeout
        configuration.httpShouldSetCookies = false
        let queue = OperationQueue()
        queue.maxConcurrentOperationCount = 1
        let session = URLSession(configuration: configuration, delegate: self, delegateQueue: queue)
        defer { session.finishTasksAndInvalidate() }

        let task = session.dataTask(with: url)
        let deadline = DispatchWorkItem { [weak self] in self?.stop(task, BoundedFetchError.timedOut) }
        defer { deadline.cancel() }
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                self.continuation = continuation
                DispatchQueue.global().asyncAfter(deadline: .now() + fetch.timeout, execute: deadline)
                task.resume()
            }
        } onCancel: {
            self.stop(task, CancellationError())
        }
    }

    private func stop(_ task: URLSessionTask, _ error: any Error) {
        // A redirect must be answered before its task is cancelled: outside
        // Apple's Foundation the program crashes otherwise.
        let mustWait = lock.withLock {
            if failure == nil { failure = error }
            return isAnsweringRedirect
        }
        if !mustWait { task.cancel() }
    }

    func urlSession(
        _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
        completionHandler: @escaping @Sendable (URLRequest?) -> Void
    ) {
        redirects += 1
        lock.withLock { isAnsweringRedirect = true }
        do {
            guard redirects <= BoundedFetch.maxRedirects else { throw BoundedFetchError.tooManyRedirects }
            if response.url?.scheme?.lowercased() == "https", request.url?.scheme?.lowercased() == "http" {
                throw BoundedFetchError.insecureRedirect
            }
            try fetch.check(request.url)
        } catch {
            stop(task, error)
        }
        // The deadline or a cancelled caller may have stopped it meanwhile.
        completionHandler(lock.withLock { failure == nil } ? request : nil)
        let isStopped = lock.withLock {
            isAnsweringRedirect = false
            return failure != nil
        }
        if isStopped { task.cancel() }
    }

    func urlSession(
        _ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
        completionHandler: @escaping @Sendable (URLSession.ResponseDisposition) -> Void
    ) {
        do {
            guard let http = response as? HTTPURLResponse else { throw BoundedFetchError.notAWebAddress }
            guard (200..<300).contains(http.statusCode) else { throw BoundedFetchError.status(http.statusCode) }
            guard response.expectedContentLength <= Int64(fetch.maxBytes) else { throw BoundedFetchError.tooLarge }
            completionHandler(.allow)
        } catch {
            stop(dataTask, error)
            completionHandler(.cancel)
        }
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        guard lock.withLock({ failure == nil }) else { return }
        guard data.count <= fetch.maxBytes - body.count else {
            stop(dataTask, BoundedFetchError.tooLarge)
            return
        }
        body.append(data)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: (any Error)?) {
        let reason = lock.withLock { failure } ?? error.map {
            ($0 as? URLError)?.code == .timedOut ? BoundedFetchError.timedOut : .failed($0.localizedDescription)
        }
        continuation?.resume(with: reason.map { .failure($0) } ?? .success(body))
        continuation = nil
    }
}
