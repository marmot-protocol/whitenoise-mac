//
//  NIP05Resolver.swift
//  whitenoise-mac
//
//  Resolve NIP-05 identifiers (name@example.com) into public-key references that
//  can then be normalized by MarmotKit's member-ref parser.
//

import Foundation

protocol NIP05Resolving {
    func accountReference(for identifier: String) async throws -> String
}

enum NIP05ResolutionError: Error {
    case invalidIdentifier
    case invalidURL
    case invalidResponse
    case requestFailed(statusCode: Int)
    case responseTooLarge
    case notFound
}

struct NIP05Resolver: NIP05Resolving {
    /// A well-known identity document is a small name map, anything past this is hostile.
    private static let maxResponseBytes = 256 * 1024

    private let session: URLSession

    init(
        session: URLSession = URLSession(
            configuration: Self.makeSessionConfiguration(),
            delegate: NIP05RedirectPolicy(),
            delegateQueue: nil
        )
    ) {
        self.session = session
    }

    func accountReference(for identifier: String) async throws -> String {
        guard let parsed = NIP05Identifier(identifier) else {
            throw NIP05ResolutionError.invalidIdentifier
        }

        guard let url = parsed.wellKnownRequestURL() else {
            throw NIP05ResolutionError.invalidURL
        }

        var request = URLRequest(url: url)
        request.setValue("WhiteNoiseMac/1.0", forHTTPHeaderField: "User-Agent")

        let data = try await fetchBoundedBody(for: request)

        let decoded = try JSONDecoder().decode(NIP05WellKnownResponse.self, from: data)
        guard let accountReference = decoded.names[parsed.name]?.trimmingCharacters(in: .whitespacesAndNewlines),
            !accountReference.isEmpty
        else {
            throw NIP05ResolutionError.notFound
        }
        return accountReference
    }

    /// Streams the response in whole `URLSessionDataDelegate` chunks rather than byte-by-byte
    /// `AsyncBytes` iteration, enforcing both the advertised Content-Length pre-check and the
    /// hard byte cap without per-byte async suspensions while preserving the session's redirect
    /// delegate (`NIP05RedirectPolicy`).
    private func fetchBoundedBody(for request: URLRequest) async throws -> Data {
        let delegate = NIP05BoundedDataDelegate(maxBytes: Self.maxResponseBytes)
        let task = session.dataTask(with: request)
        task.delegate = delegate
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                delegate.start(task: task, continuation: continuation)
            }
        } onCancel: {
            delegate.cancel(task: task)
        }
    }

    private static func makeSessionConfiguration() -> URLSessionConfiguration {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.urlCache = nil
        configuration.timeoutIntervalForRequest = 10
        configuration.timeoutIntervalForResource = 15
        return configuration
    }
}

private nonisolated final class NIP05BoundedDataDelegate: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    private let maxBytes: Int
    private let lock = NSLock()
    private var data = Data()
    private var continuation: CheckedContinuation<Data, Error>?
    private var failure: Error?
    private var started = false
    private var cancelled = false

    init(maxBytes: Int) {
        self.maxBytes = maxBytes
    }

    func start(task: URLSessionDataTask, continuation: CheckedContinuation<Data, Error>) {
        let shouldStart = lock.withLock { () -> Bool in
            if cancelled {
                return false
            }
            self.continuation = continuation
            self.started = true
            return true
        }
        if shouldStart {
            task.resume()
        } else {
            continuation.resume(throwing: CancellationError())
        }
    }

    func cancel(task: URLSessionDataTask) {
        let shouldCancel = lock.withLock { () -> Bool in
            cancelled = true
            return started
        }
        if shouldCancel {
            task.cancel()
        }
    }

    func urlSession(
        _ session: URLSession,
        dataTask: URLSessionDataTask,
        didReceive response: URLResponse,
        completionHandler: @escaping (URLSession.ResponseDisposition) -> Void
    ) {
        guard let http = response as? HTTPURLResponse else {
            recordFailure(NIP05ResolutionError.invalidResponse)
            completionHandler(.cancel)
            return
        }
        guard (200..<300).contains(http.statusCode) else {
            recordFailure(NIP05ResolutionError.requestFailed(statusCode: http.statusCode))
            completionHandler(.cancel)
            return
        }
        // Cheap pre-check only — the advertised length can be omitted or spoofed, so the
        // streaming cap below is the enforcement that actually bounds the allocation.
        guard http.expectedContentLength <= Int64(maxBytes) else {
            recordFailure(NIP05ResolutionError.responseTooLarge)
            completionHandler(.cancel)
            return
        }
        let expected = Int(max(http.expectedContentLength, 0))
        lock.withLock {
            data.reserveCapacity(min(expected, maxBytes))
        }
        completionHandler(.allow)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive chunk: Data) {
        let exceeded = lock.withLock { () -> Bool in
            if failure != nil {
                return false
            }
            if data.count + chunk.count > maxBytes {
                failure = NIP05ResolutionError.responseTooLarge
                data.removeAll(keepingCapacity: false)
                return true
            }
            data.append(chunk)
            return false
        }
        if exceeded {
            dataTask.cancel()
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        let outcome = lock.withLock { () -> (CheckedContinuation<Data, Error>?, Error?, Data, Bool) in
            let cont = continuation
            continuation = nil
            let err = failure
            let body = data
            data.removeAll(keepingCapacity: false)
            return (cont, err, body, cancelled)
        }
        guard let continuation = outcome.0 else { return }
        if let failure = outcome.1 {
            continuation.resume(throwing: failure)
        } else if let error {
            if outcome.3, (error as? URLError)?.code == .cancelled {
                continuation.resume(throwing: CancellationError())
            } else {
                continuation.resume(throwing: error)
            }
        } else {
            continuation.resume(returning: outcome.2)
        }
    }

    private func recordFailure(_ error: Error) {
        lock.withLock {
            if failure == nil {
                failure = error
            }
        }
    }
}

/// Re-validates each redirect target against the SSRF host policy — URLSession auto-follows
/// redirects, so without this a public well-known host could 3xx the lookup to a private/
/// loopback/link-local address the up-front guard blocks. Also caps the redirect-hop count so a
/// malicious host cannot loop the lookup between public hosts until the resource timeout fires.
/// Each hop is checked with `RemoteImageURLPolicy` on the URL text only; unlike remote media
/// (`RemoteMediaTransport`), a NIP-05 lookup is not pinned to a resolved public address.
final class NIP05RedirectPolicy: NSObject, URLSessionTaskDelegate {
    private static let maxRedirectHops = 5

    // One instance serves every lookup on the session, so hop budgets are tracked per task.
    private let lock = NSLock()
    private var redirectHopCountsByTask: [Int: Int] = [:]

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        let hopCount = lock.withLock {
            let count = (redirectHopCountsByTask[task.taskIdentifier] ?? 0) + 1
            redirectHopCountsByTask[task.taskIdentifier] = count
            return count
        }
        if hopCount > Self.maxRedirectHops {
            completionHandler(nil)
            task.cancel()
            return
        }
        guard let url = request.url, RemoteImageURLPolicy.isAllowed(url) else {
            completionHandler(nil)
            task.cancel()
            return
        }
        completionHandler(request)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        lock.withLock { redirectHopCountsByTask[task.taskIdentifier] = nil }
    }
}

nonisolated struct NIP05Identifier: Equatable, Sendable {
    /// The spec-legal local part, accepted case-insensitively and stored lowercased. Anything
    /// wider (`:`, `/`, …) lets a full profile ref or URL masquerade as a name.
    private static let localPartAlphabet = Set("abcdefghijklmnopqrstuvwxyz0123456789-_.")
    private static let maxNameUTF8Bytes = 64
    private static let maxDomainLength = 253
    private static let maxDomainInputUTF8Bytes = maxDomainLength * 4
    private static let maxLabelLength = 63

    let name: String
    let domain: String

    /// An explicit on-demand NIP-05 lookup target parsed from a user-entered search query
    /// (`name@domain` or a bare domain interpreted as `_@domain`).
    nonisolated struct LookupCandidate: Equatable, Sendable {
        let identifier: NIP05Identifier
        let isBareDomain: Bool

        var displayAddress: String {
            isBareDomain ? identifier.domain : identifier.canonicalAddress
        }
    }

    var canonicalAddress: String {
        "\(name)@\(domain)"
    }

    /// Parses a search query for an explicit, user-initiated NIP-05 lookup (`name@domain` or a
    /// bare domain resolved as `_@domain`). Returns `nil` for Nostr references (`npub`,
    /// `nprofile`, `nostr:`, `marmot:`, 64-hex), invalid domains, schemes, ports, paths,
    /// `localhost`, and IP literals.
    static func explicitLookup(for rawValue: String) -> LookupCandidate? {
        let trimmed = rawValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if MarkdownLinkPolicy.containsNostrReferenceMarker(trimmed)
            || MarmotProfileLink.hasProfileLinkPrefix(trimmed)
            || (trimmed.count == 64 && trimmed.allSatisfy(\.isHexDigit))
        {
            return nil
        }
        if let explicit = NIP05Identifier(trimmed) {
            return LookupCandidate(identifier: explicit, isBareDomain: false)
        }
        guard !trimmed.contains("@"),
            let root = NIP05Identifier("_@\(trimmed)")
        else {
            return nil
        }
        return LookupCandidate(identifier: root, isBareDomain: true)
    }

    init?(_ rawValue: String) {
        let trimmed = rawValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
            trimmed.firstIndex(of: "@") == trimmed.lastIndex(of: "@"),
            let separator = trimmed.firstIndex(of: "@")
        else {
            return nil
        }

        let rawName = String(trimmed[..<separator])
        let rawDomain = String(trimmed[trimmed.index(after: separator)...])
        guard let name = Self.validatedName(rawName),
            let domain = Self.canonicalDomain(from: rawDomain),
            !RemoteImageURLPolicy.isDisallowedHost(domain)
        else {
            return nil
        }

        self.name = name
        self.domain = domain
    }

    func wellKnownRequestURL() -> URL? {
        var components = URLComponents()
        components.scheme = "https"
        components.host = domain
        components.path = "/.well-known/nostr.json"
        guard
            let encodedName = name.addingPercentEncoding(
                withAllowedCharacters: Self.wellKnownNameQueryAllowedCharacters
            )
        else {
            return nil
        }
        components.percentEncodedQuery = "name=\(encodedName)"
        guard let url = components.url, RemoteImageURLPolicy.isAllowed(url) else {
            return nil
        }
        return url
    }

    private static let domainDelimiterCharacters = CharacterSet(charactersIn: "/:?#[]@\\")
    private static let uts46LabelSeparators = CharacterSet(charactersIn: ".\u{3002}\u{FF0E}\u{FF61}")
    private static let wellKnownNameQueryAllowedCharacters = CharacterSet(
        charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~"
    )

    private static func validatedName(_ name: String) -> String? {
        let canonical = name.lowercased()
        guard !canonical.isEmpty,
            canonical.utf8.count <= maxNameUTF8Bytes,
            canonical.allSatisfy(localPartAlphabet.contains)
        else {
            return nil
        }
        return canonical
    }

    private static func canonicalDomain(from rawDomain: String) -> String? {
        let domain = rawDomain.lowercased()
        guard !domain.isEmpty,
            domain.utf8.count <= maxDomainInputUTF8Bytes,
            trailingLabelSeparatorCount(in: domain) <= 1,
            domain.rangeOfCharacter(from: .whitespacesAndNewlines) == nil,
            domain.rangeOfCharacter(from: domainDelimiterCharacters) == nil
        else {
            return nil
        }

        var components = URLComponents()
        components.scheme = "https"
        components.host = domain
        guard components.url != nil,
            let encodedHost = components.encodedHost?.lowercased(),
            !encodedHost.isEmpty,
            let decodedHost = components.host
        else {
            return nil
        }
        components.host = decodedHost
        guard let roundTrippedHost = components.encodedHost?.lowercased(),
            roundTrippedHost == encodedHost,
            !hasUndecodedALabel(encodedHost: encodedHost, decodedHost: decodedHost)
        else {
            return nil
        }

        var canonical = encodedHost
        if canonical.hasSuffix(".") {
            canonical.removeLast()
        }
        guard !canonical.isEmpty,
            !canonical.hasSuffix("."),
            canonical.contains("."),
            canonical.count <= maxDomainLength,
            isValidLDHHost(canonical)
        else {
            return nil
        }
        return canonical
    }

    private static func trailingLabelSeparatorCount(in domain: String) -> Int {
        var count = 0
        for scalar in domain.unicodeScalars.reversed() {
            guard uts46LabelSeparators.contains(scalar) else { break }
            count += 1
        }
        return count
    }

    private static func hasUndecodedALabel(encodedHost: String, decodedHost: String) -> Bool {
        let encodedLabels = encodedHost.split(separator: ".", omittingEmptySubsequences: false)
        let decodedLabels = decodedHost.split(separator: ".", omittingEmptySubsequences: false)
        guard encodedLabels.count == decodedLabels.count else {
            return true
        }
        return zip(encodedLabels, decodedLabels).contains { encoded, decoded in
            encoded.hasPrefix("xn--") && encoded == decoded
        }
    }

    private static func isValidLDHHost(_ host: String) -> Bool {
        guard host.unicodeScalars.allSatisfy(\.isASCII) else { return false }

        let labels = host.split(separator: ".", omittingEmptySubsequences: false)
        guard labels.count >= 2,
            let topLevelLabel = labels.last,
            !topLevelLabel.allSatisfy({ $0.isASCII && $0.isNumber })
        else { return false }
        for label in labels {
            guard !label.isEmpty, label.count <= maxLabelLength else { return false }
            guard label.first != "-", label.last != "-" else { return false }
            for scalar in label.unicodeScalars {
                let value = scalar.value
                let isLetter = (97...122).contains(value)
                let isDigit = (48...57).contains(value)
                guard isLetter || isDigit || value == 45 else { return false }
            }
        }
        return true
    }
}

private struct NIP05WellKnownResponse: Decodable {
    let names: [String: String]
}
