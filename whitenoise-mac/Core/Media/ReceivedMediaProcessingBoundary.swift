//
//  ReceivedMediaProcessingBoundary.swift
//  whitenoise-mac
//
//  Stage 1 XPC-ready processing boundary for untrusted received media (#1313).
//
//  All received image downsampling, video poster extraction, and audio-visual validation route
//  through `ReceivedMediaProcessor`. This establishes:
//  - Strict format allowlist pre-validation via `MediaContentSniffer` (with explicit ImageIO
//    type hints and format-family agreement).
//  - Bounded input/output dimensions, pixel area, and RGBA byte budgets.
//  - Cooperative cancellation and account/conversation scope fencing so stale results from an
//    earlier account or chat are rejected before reaching the caller.
//  - Bounded worker-restart recovery with a strict fail-closed guarantee: when configured for
//    `.requireOutOfProcessXPC`, worker crashes or unavailability NEVER silently fall back to
//    decoding peer bytes inside the account-owning app process.
//
//  Stage 2 (follow-up once embedded `.xpc` bundle IDs are provisioned across App Store, Staging,
//  and Direct flavors and `marmot-protocol/mdk#4227` settles) plugs an `NSXPCConnection`-backed
//  `ReceivedMediaWorkerTransport` into this boundary and flips the default policy to
//  `.requireOutOfProcessXPC`.
//

import AVFoundation
import CoreGraphics
import Foundation
import ImageIO
import OSLog

/// Failures produced by the received-media processing boundary.
nonisolated enum ReceivedMediaProcessingError: Error, Equatable, Sendable {
    /// Bytes did not match the `MediaContentSniffer` allowlist before any parser ran.
    case unsupportedFormat
    /// Input size, header dimensions, decoded bitmap dimensions, or pixel buffer exceeded bounds.
    case boundsExceeded
    /// Out-of-process isolation was required, but no healthy isolated worker was available.
    /// Never silently falls back to in-process decoding.
    case isolationUnavailable
    /// The isolated worker crashed, interrupted, or rejected the payload.
    case workerFailed
    /// Account or conversation scope changed while processing was suspended.
    case staleScope
    /// The caller's task was cancelled before a result was produced.
    case cancelled
}

/// Identifies the account and optional conversation that owns a received-media decode request.
nonisolated struct ReceivedMediaProcessingScope: Equatable, Hashable, Sendable {
    let accountID: String
    let conversationID: String?
    let generation: UInt64

    init(accountID: String, conversationID: String? = nil, generation: UInt64) {
        self.accountID = accountID.lowercased()
        self.conversationID = conversationID?.lowercased()
        self.generation = generation
    }
}

/// Whether received-media decoding requires an out-of-process XPC worker or may use the Stage 1
/// hardened in-process decoder.
nonisolated enum ReceivedMediaIsolationPolicy: Equatable, Sendable {
    /// Fail-closed out-of-process XPC mode: worker crashes or unavailability return an error and
    /// NEVER silently fall back to in-process ImageIO/AVFoundation decoding.
    case requireOutOfProcessXPC
    /// Stage 1 host mode until a signed embedded `.xpc` bundle target is provisioned. Enforces
    /// the identical allowlist, type hint, bounds, cancellation, and scope-fencing checks.
    case hardenedInProcess
}

/// Hard resource ceilings enforced on both untrusted inputs and decoded worker outputs.
nonisolated struct ReceivedMediaDecodeLimits: Equatable, Sendable {
    static let `default` = ReceivedMediaDecodeLimits()

    let maxInputImageBytes: Int
    let maxSourceImagePixels: Int
    let maxOutputPixelEdge: Int
    let maxOutputBitmapBytes: Int
    let maxAudioVisualBytes: Int

    init(
        maxInputImageBytes: Int = 50 * 1024 * 1024,
        maxSourceImagePixels: Int = 64_000_000,
        maxOutputPixelEdge: Int = 4096,
        maxOutputBitmapBytes: Int = 64 * 1024 * 1024,
        maxAudioVisualBytes: Int = 512 * 1024 * 1024
    ) {
        self.maxInputImageBytes = maxInputImageBytes
        self.maxSourceImagePixels = maxSourceImagePixels
        self.maxOutputPixelEdge = maxOutputPixelEdge
        self.maxOutputBitmapBytes = maxOutputBitmapBytes
        self.maxAudioVisualBytes = maxAudioVisualBytes
    }
}

/// Bounded RGBA8 bitmap returned across the XPC boundary so the account-owning process reconstructs
/// a `CGImage` from raw pixels without invoking ImageIO parsers.
nonisolated struct ReceivedMediaDecodedBitmap: Equatable, Sendable {
    let width: Int
    let height: Int
    let bytesPerRow: Int
    let pixels: Data

    init?(width: Int, height: Int, bytesPerRow: Int, pixels: Data, limits: ReceivedMediaDecodeLimits = .default) {
        guard
            width > 0, height > 0,
            width <= limits.maxOutputPixelEdge,
            height <= limits.maxOutputPixelEdge,
            let minimumBytesPerRow = Self.checkedMultiply(width, 4),
            bytesPerRow >= minimumBytesPerRow,
            let expectedBytes = Self.checkedMultiply(bytesPerRow, height),
            expectedBytes <= limits.maxOutputBitmapBytes,
            pixels.count == expectedBytes
        else { return nil }
        self.width = width
        self.height = height
        self.bytesPerRow = bytesPerRow
        self.pixels = pixels
    }

    /// Reconstructs a `CGImage` from already-validated RGBA8 pixels without invoking ImageIO.
    func makeCGImage() -> CGImage? {
        guard let provider = CGDataProvider(data: pixels as CFData) else { return nil }
        let bitmapInfo = CGBitmapInfo.byteOrder32Big.union(
            CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue)
        )
        return CGImage(
            width: width,
            height: height,
            bitsPerComponent: 8,
            bitsPerPixel: 32,
            bytesPerRow: bytesPerRow,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: bitmapInfo,
            provider: provider,
            decode: nil,
            shouldInterpolate: true,
            intent: .defaultIntent
        )
    }

    /// Rasterizes a decoded `CGImage` into a bounded RGBA8 pixel buffer suitable for XPC reply.
    static func from(_ cgImage: CGImage, limits: ReceivedMediaDecodeLimits = .default) -> ReceivedMediaDecodedBitmap? {
        let width = cgImage.width
        let height = cgImage.height
        guard
            width > 0, height > 0,
            width <= limits.maxOutputPixelEdge,
            height <= limits.maxOutputPixelEdge,
            let bytesPerRow = checkedMultiply(width, 4),
            let byteCount = checkedMultiply(bytesPerRow, height),
            byteCount <= limits.maxOutputBitmapBytes
        else { return nil }

        var pixels = Data(count: byteCount)
        let rendered: Bool = pixels.withUnsafeMutableBytes { buffer in
            guard let baseAddress = buffer.baseAddress else { return false }
            let bitmapInfo = CGBitmapInfo.byteOrder32Big.union(
                CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue)
            )
            guard
                let context = CGContext(
                    data: baseAddress,
                    width: width,
                    height: height,
                    bitsPerComponent: 8,
                    bytesPerRow: bytesPerRow,
                    space: CGColorSpaceCreateDeviceRGB(),
                    bitmapInfo: bitmapInfo.rawValue
                )
            else { return false }
            context.draw(cgImage, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        guard rendered else { return nil }
        return ReceivedMediaDecodedBitmap(
            width: width,
            height: height,
            bytesPerRow: bytesPerRow,
            pixels: pixels,
            limits: limits
        )
    }

    private static func checkedMultiply(_ lhs: Int, _ rhs: Int) -> Int? {
        let (product, overflow) = lhs.multipliedReportingOverflow(by: rhs)
        return overflow ? nil : product
    }
}

/// Native `NSXPCInterface` contract for a least-privilege embedded macOS XPC media helper
/// (App Sandbox enabled, zero network, zero keychain, zero filesystem access beyond passed bytes
/// or read-only file handles).
@objc protocol ReceivedMediaXPCServiceProtocol {
    func decodeImageThumbnail(
        _ data: NSData,
        maxPixelSize: NSNumber,
        capToSource: Bool,
        typeIdentifierHint: NSString,
        reply: @escaping (NSData?, NSNumber?, NSNumber?, NSNumber?, NSError?) -> Void
    )

    func extractVideoPoster(
        _ fileHandle: FileHandle,
        fileExtension: NSString,
        maxPixelSize: NSNumber,
        reply: @escaping (NSData?, NSNumber?, NSNumber?, NSNumber?, NSError?) -> Void
    )
}

/// Outcomes returned by an out-of-process worker transport.
nonisolated enum ReceivedMediaWorkerResult<Value: Sendable>: Sendable {
    case success(Value)
    /// Worker process crashed or XPC connection was interrupted; eligible for bounded restart.
    case interrupted
    /// Worker rejected the payload or failed to decode; not retryable.
    case failed(ReceivedMediaProcessingError)
}

/// Transport abstraction for an isolated received-media worker (backed by `NSXPCConnection` in
/// Stage 2 or deterministic fakes in unit tests).
nonisolated protocol ReceivedMediaWorkerTransport: Sendable {
    func decodeImageThumbnail(
        data: Data,
        format: MediaContentSniffer.ImageFormat,
        maxPixelSize: Int,
        capToSource: Bool
    ) async -> ReceivedMediaWorkerResult<ReceivedMediaDecodedBitmap>

    func extractVideoPoster(
        url: URL,
        maxPixelSize: Int
    ) async -> ReceivedMediaWorkerResult<ReceivedMediaDecodedBitmap>

    func invalidate()
}

/// Single auditable boundary for decoding untrusted received media on macOS.
nonisolated final class ReceivedMediaProcessor: @unchecked Sendable {
    static let shared = ReceivedMediaProcessor(policy: .hardenedInProcess)

    private static let log = Logger(subsystem: "dev.ipf.whitenoise.mac", category: "received-media-processor")

    private let lock = NSLock()
    let policy: ReceivedMediaIsolationPolicy
    let limits: ReceivedMediaDecodeLimits
    let maxWorkerRestarts: Int
    private let makeWorker: (@Sendable () -> (any ReceivedMediaWorkerTransport)?)?
    private var activeWorker: (any ReceivedMediaWorkerTransport)?
    // Task cancellation cannot retract an already-running synchronous ImageIO/AVFoundation decode
    // or a dispatched XPC request before it replies. Account and conversation generations reject
    // those late completions even if the same account or chat has reopened while work was in flight.
    private var accountGenerations: [String: UInt64] = [:]
    private var conversationGenerations: [String: UInt64] = [:]

    init(
        policy: ReceivedMediaIsolationPolicy,
        limits: ReceivedMediaDecodeLimits = .default,
        maxWorkerRestarts: Int = 1,
        makeWorker: (@Sendable () -> (any ReceivedMediaWorkerTransport)?)? = nil
    ) {
        self.policy = policy
        self.limits = limits
        self.maxWorkerRestarts = max(0, maxWorkerRestarts)
        self.makeWorker = makeWorker
    }

    // MARK: - Scope Fencing

    /// Captures a scope token for the current generation of `accountID` (and optional `conversationID`).
    func currentScope(accountID: String, conversationID: String? = nil) -> ReceivedMediaProcessingScope {
        let normalizedAccount = accountID.lowercased()
        let normalizedConversation = conversationID?.lowercased()
        lock.lock()
        defer { lock.unlock() }
        let accountGen = accountGenerations[normalizedAccount, default: 0]
        if let normalizedConversation {
            let key = "\(normalizedAccount)|\(normalizedConversation)"
            let convGen = conversationGenerations[key, default: 0]
            return ReceivedMediaProcessingScope(
                accountID: normalizedAccount,
                conversationID: normalizedConversation,
                generation: accountGen &+ convGen
            )
        }
        return ReceivedMediaProcessingScope(accountID: normalizedAccount, generation: accountGen)
    }

    /// Invalidates all in-flight work associated with `accountID` (on account switch, sign-out,
    /// unlink, or deletion) and tears down any warm worker connection so no residual state remains.
    func invalidateAccountScope(_ accountID: String) {
        let normalizedAccount = accountID.lowercased()
        lock.lock()
        accountGenerations[normalizedAccount, default: 0] &+= 1
        let worker = activeWorker
        activeWorker = nil
        lock.unlock()
        worker?.invalidate()
    }

    /// Invalidates all in-flight work associated with one conversation when switching chats.
    func invalidateConversationScope(accountID: String, conversationID: String) {
        let key = "\(accountID.lowercased())|\(conversationID.lowercased())"
        lock.lock()
        conversationGenerations[key, default: 0] &+= 1
        lock.unlock()
    }

    func isScopeCurrent(_ scope: ReceivedMediaProcessingScope) -> Bool {
        currentScope(accountID: scope.accountID, conversationID: scope.conversationID) == scope
    }

    // MARK: - Image Thumbnail Decoding

    /// Synchronous hardened image downsample for callers that already run on a background utility
    /// queue (`RemoteImageLoader`). Strictly fails closed (`nil`) under `.requireOutOfProcessXPC`.
    func decodeImageThumbnailSync(
        data: Data,
        maxPixelSize: CGFloat,
        capToSource: Bool = false
    ) -> CGImage? {
        guard policy == .hardenedInProcess else {
            Self.log.error("sync_decode_refused reason=xpc_isolation_required")
            return nil
        }
        guard
            case .success(let image) = decodeImageInProcess(
                data: data,
                maxPixelSize: clampedPixelEdge(maxPixelSize),
                capToSource: capToSource
            )
        else {
            return nil
        }
        return image
    }

    /// Decodes a bounded thumbnail of untrusted image bytes, enforcing allowlist pre-validation,
    /// cooperative cancellation, bounded worker restart, scope fencing, and fail-closed isolation.
    func decodeImageThumbnail(
        data: Data,
        maxPixelSize: CGFloat,
        capToSource: Bool = false,
        scope: ReceivedMediaProcessingScope? = nil
    ) async -> Result<CGImage, ReceivedMediaProcessingError> {
        guard !Task.isCancelled else { return .failure(.cancelled) }
        if let scope, !isScopeCurrent(scope) { return .failure(.staleScope) }
        guard !data.isEmpty, data.count <= limits.maxInputImageBytes else {
            return .failure(data.isEmpty ? .unsupportedFormat : .boundsExceeded)
        }
        guard let format = MediaContentSniffer.imageFormat(of: data) else {
            return .failure(.unsupportedFormat)
        }
        let targetEdge = clampedPixelEdge(maxPixelSize)

        switch policy {
        case .requireOutOfProcessXPC:
            let bitmapResult = await runOnIsolatedWorker(scope: scope) { worker in
                await worker.decodeImageThumbnail(
                    data: data,
                    format: format,
                    maxPixelSize: targetEdge,
                    capToSource: capToSource
                )
            }
            switch bitmapResult {
            case .success(let bitmap):
                guard !Task.isCancelled else { return .failure(.cancelled) }
                if let scope, !isScopeCurrent(scope) { return .failure(.staleScope) }
                guard let cgImage = bitmap.makeCGImage() else { return .failure(.workerFailed) }
                return .success(cgImage)
            case .failure(let error):
                return .failure(error)
            }

        case .hardenedInProcess:
            let result = await Task.detached(priority: .utility) { [self] in
                self.decodeImageInProcess(data: data, maxPixelSize: targetEdge, capToSource: capToSource)
            }.value
            guard !Task.isCancelled else { return .failure(.cancelled) }
            if let scope, !isScopeCurrent(scope) { return .failure(.staleScope) }
            return result
        }
    }

    // MARK: - Video Poster Extraction

    /// Extracts a bounded first-frame video poster after verifying the file's signature against
    /// `MediaContentSniffer.audioVisualFormat`. Never silently falls back to in-process AVFoundation
    /// when `.requireOutOfProcessXPC` is active.
    func extractVideoPoster(
        at url: URL,
        maxPixelSize: CGFloat,
        scope: ReceivedMediaProcessingScope? = nil
    ) async -> Result<CGImage, ReceivedMediaProcessingError> {
        guard !Task.isCancelled else { return .failure(.cancelled) }
        if let scope, !isScopeCurrent(scope) { return .failure(.staleScope) }
        guard Self.validateAudioVisualFileHeader(at: url, maxBytes: limits.maxAudioVisualBytes) else {
            return .failure(.unsupportedFormat)
        }
        let targetEdge = clampedPixelEdge(maxPixelSize)

        switch policy {
        case .requireOutOfProcessXPC:
            let bitmapResult = await runOnIsolatedWorker(scope: scope) { worker in
                await worker.extractVideoPoster(url: url, maxPixelSize: targetEdge)
            }
            switch bitmapResult {
            case .success(let bitmap):
                guard !Task.isCancelled else { return .failure(.cancelled) }
                if let scope, !isScopeCurrent(scope) { return .failure(.staleScope) }
                guard let cgImage = bitmap.makeCGImage() else { return .failure(.workerFailed) }
                return .success(cgImage)
            case .failure(let error):
                return .failure(error)
            }

        case .hardenedInProcess:
            let generator = AVAssetImageGenerator(asset: AVURLAsset(url: url))
            generator.appliesPreferredTrackTransform = true
            generator.maximumSize = CGSize(width: targetEdge, height: targetEdge)
            guard let (frame, _) = try? await generator.image(at: .zero) else {
                return Task.isCancelled ? .failure(.cancelled) : .failure(.workerFailed)
            }
            guard !Task.isCancelled else { return .failure(.cancelled) }
            if let scope, !isScopeCurrent(scope) { return .failure(.staleScope) }
            guard frame.width > 0, frame.height > 0,
                frame.width <= limits.maxOutputPixelEdge,
                frame.height <= limits.maxOutputPixelEdge
            else {
                return .failure(.boundsExceeded)
            }
            return .success(frame)
        }
    }

    // MARK: - Audio / Visual Validation

    /// Validates peer audio/visual bytes against the container allowlist and size ceiling before
    /// any playback surface touches AVFoundation.
    func validateAudioVisualPayload(_ data: Data) -> Result<
        MediaContentSniffer.AudioVisualFormat, ReceivedMediaProcessingError
    > {
        guard !data.isEmpty else { return .failure(.unsupportedFormat) }
        guard data.count <= limits.maxAudioVisualBytes else { return .failure(.boundsExceeded) }
        guard let format = MediaContentSniffer.audioVisualFormat(of: data) else {
            return .failure(.unsupportedFormat)
        }
        return .success(format)
    }

    // MARK: - Private Helpers

    private func clampedPixelEdge(_ requested: CGFloat) -> Int {
        let rounded = Int(max(1, requested.rounded(.up)))
        return min(rounded, limits.maxOutputPixelEdge)
    }

    private func runOnIsolatedWorker(
        scope: ReceivedMediaProcessingScope?,
        operation: (any ReceivedMediaWorkerTransport) async -> ReceivedMediaWorkerResult<ReceivedMediaDecodedBitmap>
    ) async -> Result<ReceivedMediaDecodedBitmap, ReceivedMediaProcessingError> {
        for attempt in 0...maxWorkerRestarts {
            guard !Task.isCancelled else { return .failure(.cancelled) }
            if let scope, !isScopeCurrent(scope) { return .failure(.staleScope) }
            guard let worker = acquireWorker() else {
                return .failure(.isolationUnavailable)
            }
            let outcome = await operation(worker)
            guard !Task.isCancelled else { return .failure(.cancelled) }
            if let scope, !isScopeCurrent(scope) { return .failure(.staleScope) }
            switch outcome {
            case .success(let bitmap):
                guard
                    bitmap.width <= limits.maxOutputPixelEdge,
                    bitmap.height <= limits.maxOutputPixelEdge,
                    bitmap.pixels.count <= limits.maxOutputBitmapBytes
                else {
                    return .failure(.boundsExceeded)
                }
                return .success(bitmap)
            case .interrupted:
                discardWorker(worker)
                Self.log.warning(
                    "xpc_worker_interrupted attempt=\(attempt, privacy: .public) max_restarts=\(self.maxWorkerRestarts, privacy: .public)"
                )
                if attempt == maxWorkerRestarts {
                    return .failure(.isolationUnavailable)
                }
            case .failed(let error):
                return .failure(error)
            }
        }
        return .failure(.isolationUnavailable)
    }

    private func acquireWorker() -> (any ReceivedMediaWorkerTransport)? {
        lock.lock()
        defer { lock.unlock() }
        if let activeWorker {
            return activeWorker
        }
        guard let created = makeWorker?() else { return nil }
        activeWorker = created
        return created
    }

    private func discardWorker(_ worker: any ReceivedMediaWorkerTransport) {
        lock.lock()
        let isSame = (activeWorker as AnyObject?) === (worker as AnyObject)
        if isSame {
            activeWorker = nil
        }
        lock.unlock()
        worker.invalidate()
    }

    private func decodeImageInProcess(
        data: Data,
        maxPixelSize: Int,
        capToSource: Bool
    ) -> Result<CGImage, ReceivedMediaProcessingError> {
        guard !data.isEmpty else { return .failure(.unsupportedFormat) }
        guard data.count <= limits.maxInputImageBytes else { return .failure(.boundsExceeded) }
        let sourceOptions = [kCGImageSourceShouldCache: false] as CFDictionary
        guard let source = MediaContentSniffer.imageSource(for: data, options: sourceOptions) else {
            return .failure(.unsupportedFormat)
        }
        guard
            let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, sourceOptions) as? [CFString: Any],
            let width = properties[kCGImagePropertyPixelWidth] as? Int,
            let height = properties[kCGImagePropertyPixelHeight] as? Int,
            width > 0, height > 0,
            height <= limits.maxSourceImagePixels / width
        else {
            return .failure(.boundsExceeded)
        }
        let targetMaxPixel = capToSource ? min(max(width, height), maxPixelSize) : maxPixelSize
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: max(1, targetMaxPixel),
        ]
        guard let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
            return .failure(.workerFailed)
        }
        guard cgImage.width <= limits.maxOutputPixelEdge, cgImage.height <= limits.maxOutputPixelEdge else {
            return .failure(.boundsExceeded)
        }
        return .success(cgImage)
    }

    private static func validateAudioVisualFileHeader(at url: URL, maxBytes: Int) -> Bool {
        guard
            let values = try? url.resourceValues(forKeys: [.fileSizeKey]),
            let fileSize = values.fileSize,
            fileSize > 0,
            fileSize <= maxBytes,
            let handle = try? FileHandle(forReadingFrom: url)
        else { return false }
        defer { try? handle.close() }
        guard let header = try? handle.read(upToCount: 32), !header.isEmpty else { return false }
        return MediaContentSniffer.audioVisualFormat(of: header) != nil
    }
}
