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

        let (bytes, response) = try await session.bytes(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw NIP05ResolutionError.invalidResponse
        }
        guard (200..<300).contains(http.statusCode) else {
            throw NIP05ResolutionError.requestFailed(statusCode: http.statusCode)
        }
        // Cheap pre-check only — the advertised length can be omitted or spoofed, so the
        // streaming cap below is the enforcement that actually bounds the allocation.
        guard http.expectedContentLength <= Int64(Self.maxResponseBytes) else {
            throw NIP05ResolutionError.responseTooLarge
        }

        // Byte-granular iteration is fine here, the cap bounds it to a trivial step count.
        var data = Data()
        data.reserveCapacity(min(Int(max(http.expectedContentLength, 0)), Self.maxResponseBytes))
        for try await byte in bytes {
            data.append(byte)
            guard data.count <= Self.maxResponseBytes else {
                throw NIP05ResolutionError.responseTooLarge
            }
        }

        let decoded = try JSONDecoder().decode(NIP05WellKnownResponse.self, from: data)
        guard let accountReference = decoded.names[parsed.name]?.trimmingCharacters(in: .whitespacesAndNewlines),
            !accountReference.isEmpty
        else {
            throw NIP05ResolutionError.notFound
        }
        return accountReference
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

    /// The local part of a domain's root address: `_@example.com`, which NIP-05 lets a client show
    /// as just `example.com`.
    static let rootName = "_"

    let name: String
    let domain: String

    /// Accepts `name@domain`, and a bare public hostname (`example.com`) as the root address
    /// `_@example.com`.
    init?(_ rawValue: String) {
        let trimmed = rawValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        let rawName: String
        let rawDomain: String
        let isBareDomain: Bool
        if let separator = trimmed.firstIndex(of: "@") {
            guard separator == trimmed.lastIndex(of: "@") else { return nil }
            rawName = String(trimmed[..<separator])
            rawDomain = String(trimmed[trimmed.index(after: separator)...])
            isBareDomain = false
        } else {
            rawName = Self.rootName
            rawDomain = trimmed
            isBareDomain = true
        }
        guard let name = Self.validatedName(rawName),
            let domain = Self.canonicalDomain(from: rawDomain),
            !isBareDomain || Self.hasAlphabeticTopLevelLabel(domain),
            !RemoteImageURLPolicy.isDisallowedHost(domain)
        else {
            return nil
        }

        self.name = name
        self.domain = domain
    }

    /// Whether `value` is a bare hostname such as `example.com`: no `@`, and it parses as the root
    /// address. It names a person through that address, but it is also text someone may search by
    /// name (`john.dev`), so callers keep the name matches beside the person it resolves to.
    static func isBareDomain(_ value: String) -> Bool {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return !trimmed.contains("@") && NIP05Identifier(trimmed) != nil
    }

    /// Whether two typed addresses are the same address. When both parse, they are the same when
    /// they have the same name and domain (`example.com` is `_@example.com`); text folding is not
    /// enough, since `straße.de` and `strasse.de` fold to the same text and are two hosts. Text that
    /// does not parse is compared as text, ignoring case.
    static func isSameAddress(_ lhs: String, _ rhs: String) -> Bool {
        let left = lhs.trimmingCharacters(in: .whitespacesAndNewlines)
        let right = rhs.trimmingCharacters(in: .whitespacesAndNewlines)
        if let leftAddress = NIP05Identifier(left), let rightAddress = NIP05Identifier(right) {
            return leftAddress == rightAddress
        }
        return left.caseInsensitiveCompare(right) == .orderedSame
    }

    /// A bare input only counts as a hostname when it ends in a real-looking top-level label, which
    /// keeps `127.0.0.1`, `8.8.8.8` and `example.123` from starting a lookup. `canonicalDomain`
    /// already requires two labels and rejects schemes, paths, ports and a label that claims to be
    /// punycode but does not decode. It does not reject an IP literal, this check does. An
    /// internationalized top-level domain (`example.рф`) arrives here as `xn--p1ai` and counts.
    private static func hasAlphabeticTopLevelLabel(_ domain: String) -> Bool {
        guard let label = domain.split(separator: ".").last, label.count >= 2 else { return false }
        if label.hasPrefix("xn--") { return label.count > "xn--".count }
        return label.unicodeScalars.allSatisfy { (97...122).contains($0.value) }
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
        guard labels.count >= 2 else { return false }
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
