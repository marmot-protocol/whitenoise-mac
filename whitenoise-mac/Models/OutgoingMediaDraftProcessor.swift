import AVFoundation
import AppKit
import Foundation
import ImageIO
import MarmotKit
import UniformTypeIdentifiers

nonisolated enum OutgoingMediaDraftProcessor {
    static let maxAttachmentCount = 10
    static let maxLongEdge: CGFloat = 2048
    static let maxImageAttachmentBytes = 10 * 1024 * 1024
    /// Images are decoded into a resident bitmap before they are re-encoded, so their source stays
    /// under this bound whatever the attachment cap.
    static let maxImageSourceBytes = 50 * 1024 * 1024
    /// MDK's largest encrypted media blob (512 MiB) less the AEAD tag encryption adds to it.
    static let maxAttachmentBytes = 512 * 1024 * 1024 - Int(MediaFileUploadLimit.aeadTagBytes)
    /// The largest attachment whose bytes cross the FFI as one array: it is saved into the draft
    /// inline, sent through the byte upload and kept in the host media cache. A larger one is held
    /// in the draft as a file MDK copies (`ComposerDraftStore`) and streams to MDK from files on
    /// Send. It is also the old attachment cap, so everything it admits keeps the byte path.
    static let maxInlineAttachmentBytes = 50 * 1024 * 1024

    /// Whether a picked file of `kind` is sent as its own bytes. Images are decoded and re-encoded,
    /// so their source size is neither the upload size nor bound by the attachment cap.
    static func sendsSourceBytes(_ kind: MessageMediaKind?) -> Bool {
        kind != .image
    }

    /// The size a picked file may have before it is read: images are refused at their decode
    /// limit, everything else at the attachment cap.
    static func maxSourceBytes(for kind: MessageMediaKind?) -> Int {
        sendsSourceBytes(kind) ? maxAttachmentBytes : maxImageSourceBytes
    }

    /// Whether `attachment` is small enough for its bytes to cross the FFI as one array.
    static func isInline(_ attachment: PendingMediaAttachment) -> Bool {
        attachment.data.count <= maxInlineAttachmentBytes
    }

    /// The composer's attachments once `added` is staged: a recording is sent on its own, and new
    /// audio replaces the previous audio attachment.
    static func attachmentsKept(
        _ attachments: [PendingMediaAttachment],
        adding added: PendingMediaAttachment
    ) -> [PendingMediaAttachment] {
        if added.isVoiceMessage { return [] }
        if added.kind == .audio { return attachments.filter { $0.kind != .audio } }
        return attachments
    }

    /// Whether `attachment` still fits in one send beside `kept`, against MDK's per-send bound.
    static func fitsInOneSend(
        _ attachment: PendingMediaAttachment,
        alongside kept: [PendingMediaAttachment],
        limit: UInt64 = maxFileMediaCiphertextBytes()
    ) -> Bool {
        MediaFileUploadLimit.fits(attachment.data.count, alongside: kept.map(\.data.count), limit: limit)
    }

    enum Failure: LocalizedError {
        case unsupportedImage
        case unsupportedAttachment
        case encodingFailed
        /// The attachment's size and the cap it broke. Images have two caps — the raw file, and
        /// the re-encoded JPEG — so the limit travels with the failure rather than being assumed.
        case attachmentTooLarge(Int, limit: Int = OutgoingMediaDraftProcessor.maxAttachmentBytes)

        var errorDescription: String? {
            switch self {
            case .unsupportedImage:
                return L10n.string("That image could not be opened.")
            case .unsupportedAttachment:
                return L10n.string("That file type is not supported.")
            case .encodingFailed:
                return L10n.string("That attachment could not be prepared.")
            case .attachmentTooLarge(_, let limit):
                return String(
                    format: L10n.string("That attachment is too large to send. The limit is %@."),
                    AttachmentRejection.formattedLimit(limit, locale: AppLanguage.currentLocale)
                )
            }
        }
    }

    private struct SendableAttachment: @unchecked Sendable {
        let attachment: PendingMediaAttachment
    }

    static func preparedAttachment(fromFileURL url: URL) async throws -> PendingMediaAttachment {
        let prepared = try await Task.detached(priority: .userInitiated) { () async throws -> SendableAttachment in
            // A dropped symlink stands for its target: measure and read the target, since the
            // clone `PickedMediaFile` maps would otherwise be the link itself. A no-op for a
            // regular file.
            let target = url.resolvingSymlinksInPath()
            let resourceValues = try target.resourceValues(forKeys: [
                .contentTypeKey, .nameKey, .fileSizeKey, .isDirectoryKey,
            ])
            guard resourceValues.isDirectory != true else {
                throw Failure.unsupportedAttachment
            }
            let fileName = resourceValues.name ?? target.lastPathComponent
            let sourceLimit = maxSourceBytes(
                for: kind(for: resourceValues.contentType?.identifier, fileName: fileName)
            )
            if let fileSize = resourceValues.fileSize, fileSize > sourceLimit {
                throw Failure.attachmentTooLarge(fileSize, limit: sourceLimit)
            }
            let data = try readAttachmentData(from: target)
            return try await SendableAttachment(
                attachment: preparedAttachmentValue(
                    from: data,
                    fileName: fileName,
                    typeIdentifier: resourceValues.contentType?.identifier
                ))
        }.value
        return prepared.attachment
    }

    static func preparedAttachment(
        fromPastedImageData data: Data,
        typeIdentifier: String?
    ) async throws -> PendingMediaAttachment {
        let prepared = try await Task.detached(priority: .userInitiated) { () async throws -> SendableAttachment in
            let attachment = try await preparedAttachmentValue(
                from: data,
                fileName: "pasted-image-\(Int(Date().timeIntervalSince1970)).jpg",
                typeIdentifier: typeIdentifier
            )
            return SendableAttachment(attachment: attachment)
        }.value
        return prepared.attachment
    }

    /// Maps the file rather than reading it into resident memory: an attachment may be hundreds of
    /// megabytes. The mapping is of a private, already-unlinked clone (`PickedMediaFile`), so the
    /// picked file changing or vanishing afterwards cannot fault the mapped pages.
    private static func readAttachmentData(from url: URL) throws -> Data {
        let data = try PickedMediaFile.mappedData(from: url)
        try enforceRawAttachmentSize(data)
        return data
    }

    static func preparedVoiceAttachment(from recording: VoiceRecordingResult) async throws -> PendingMediaAttachment {
        let prepared = try await Task.detached(priority: .userInitiated) { () throws -> SendableAttachment in
            defer { try? FileManager.default.removeItem(at: recording.url) }
            let data = try Data(contentsOf: recording.url)
            guard data.count <= maxAttachmentBytes else {
                throw Failure.attachmentTooLarge(data.count)
            }
            return SendableAttachment(
                attachment: PendingMediaAttachment(
                    fileName: sanitizedFileName(
                        recording.fileName,
                        fallbackStem: "voice-\(Int(Date().timeIntervalSince1970))",
                        fallbackExtension: "m4a"
                    ),
                    mediaType: "audio/mp4",
                    data: data,
                    dim: nil,
                    durationSeconds: recording.durationSeconds,
                    // Kept at the resolution the meter recorded it at, not folded down to the
                    // playback waveform's buckets: the staged recording draws one bar per 40 ms of
                    // sound, and it has to have a level per bar to draw.
                    waveformSamples: MediaWaveformAnalyzer.normalized(
                        recording.waveformSamples,
                        count: VoiceRecordingWaveform.storedSampleCount(
                            forMeteredCount: recording.waveformSamples.count
                        )
                    ),
                    isVoiceMessage: true
                ))
        }.value
        return prepared.attachment
    }

    private static func preparedAttachmentValue(
        from data: Data,
        fileName: String?,
        typeIdentifier: String?
    ) async throws -> PendingMediaAttachment {
        // Keep the raw-size invariant in the common funnel too, so no caller can
        // branch into image decoding with unbounded data.
        try enforceRawAttachmentSize(data)
        let kind = kind(for: typeIdentifier, fileName: fileName)
        if kind == .image {
            guard data.count <= maxImageSourceBytes else {
                throw Failure.attachmentTooLarge(data.count, limit: maxImageSourceBytes)
            }
            return try imageAttachment(from: data, fileName: fileName)
        }
        guard
            let mediaType = OutgoingMediaAttachmentPolicy.mediaType(
                typeIdentifier: typeIdentifier,
                fileName: fileName,
                fallbackKind: kind
            ),
            OutgoingMediaAttachmentPolicy.isSupported(mediaType: mediaType, fileName: fileName)
        else {
            throw Failure.unsupportedAttachment
        }
        let videoDim = kind == .video ? await MediaVideoMetadata.dim(from: data, mediaType: mediaType) : nil
        return try genericAttachment(
            from: data,
            fileName: fileName,
            mediaType: mediaType,
            kind: kind,
            videoDim: videoDim
        )
    }

    private static func enforceRawAttachmentSize(_ data: Data) throws {
        guard data.count <= maxAttachmentBytes else {
            throw Failure.attachmentTooLarge(data.count)
        }
    }

    static func kind(for typeIdentifier: String?, fileName: String?) -> MessageMediaKind? {
        if let typeIdentifier, let type = UTType(typeIdentifier) {
            if type.conforms(to: .image) { return .image }
            if type.conforms(to: .movie) { return .video }
            if type.conforms(to: .audio) { return .audio }
            if type.conforms(to: .pdf) || type.conforms(to: .text) {
                return .file
            }
        }
        if let fileName,
            case let fileExtension = (fileName as NSString).pathExtension, !fileExtension.isEmpty,
            let mediaType = OutgoingMediaAttachmentPolicy.mediaType(forFileExtension: fileExtension)
        {
            return OutgoingMediaAttachmentPolicy.kind(mediaType: mediaType, fileName: fileName)
        }
        return nil
    }

    private static func genericAttachment(
        from data: Data,
        fileName: String?,
        mediaType: String,
        kind: MessageMediaKind?,
        videoDim: String?
    ) throws -> PendingMediaAttachment {
        let sanitizedName = sanitizedFileName(
            fileName,
            fallbackStem: kind == .audio
                ? "audio-\(Int(Date().timeIntervalSince1970))" : "attachment-\(Int(Date().timeIntervalSince1970))",
            fallbackExtension: OutgoingMediaAttachmentPolicy.fileExtension(for: mediaType, fileName: fileName)
        )
        let audioMetadata = kind == .audio ? MediaWaveformAnalyzer.metadata(from: data, mediaType: mediaType) : nil
        return PendingMediaAttachment(
            fileName: sanitizedName,
            mediaType: mediaType,
            data: data,
            dim: videoDim,
            durationSeconds: audioMetadata?.durationSeconds,
            waveformSamples: audioMetadata?.samples ?? []
        )
    }

    private static func imageAttachment(from data: Data, fileName: String?) throws -> PendingMediaAttachment {
        if let gif = gifAttachment(from: data, fileName: fileName) {
            return gif
        }
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else {
            throw Failure.unsupportedImage
        }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: Int(maxLongEdge),
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
            throw Failure.unsupportedImage
        }
        let encoded = try encodeJPEG(image)
        guard encoded.count <= maxImageAttachmentBytes else {
            throw Failure.attachmentTooLarge(encoded.count, limit: maxImageAttachmentBytes)
        }
        return PendingMediaAttachment(
            fileName: sanitizedImageFileName(fileName),
            mediaType: "image/jpeg",
            data: encoded,
            dim: "\(image.width)x\(image.height)"
        )
    }

    /// A GIF stays a GIF: flattening it to a JPEG kept only its first frame. One that is
    /// malformed, out of bounds, or still over the byte cap once re-encoded falls back to the
    /// still-image path, so the user gets a photo rather than an error.
    private static func gifAttachment(from data: Data, fileName: String?) -> PendingMediaAttachment? {
        guard AttachmentGIF.hasSignature(data),
            let encoded = AttachmentGIF.reencoded(data, maxPixelEdge: Int(maxLongEdge)),
            encoded.data.count <= maxImageAttachmentBytes
        else { return nil }
        var name = sanitizedFileName(
            fileName,
            fallbackStem: "animation-\(Int(Date().timeIntervalSince1970))",
            fallbackExtension: "gif"
        )
        if !name.lowercased().hasSuffix(".gif") {
            name = "\((name as NSString).deletingPathExtension).gif"
        }
        return PendingMediaAttachment(
            fileName: name,
            mediaType: AttachmentGIF.mediaType,
            data: encoded.data,
            dim: "\(encoded.width)x\(encoded.height)"
        )
    }

    private static func encodeJPEG(_ image: CGImage) throws -> Data {
        for quality in [0.86, 0.74, 0.62, 0.52] as [CGFloat] {
            if let data = jpegData(from: image, quality: quality), data.count <= maxImageAttachmentBytes {
                return data
            }
        }
        throw Failure.encodingFailed
    }

    private static func jpegData(from image: CGImage, quality: CGFloat) -> Data? {
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil)
        else {
            return nil
        }
        CGImageDestinationAddImage(
            destination,
            image,
            [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary
        )
        guard CGImageDestinationFinalize(destination) else { return nil }
        return data as Data
    }

    private static func sanitizedImageFileName(_ fileName: String?) -> String {
        let name = sanitizedFileName(
            fileName,
            fallbackStem: "photo-\(Int(Date().timeIntervalSince1970))",
            fallbackExtension: "jpg"
        )
        let lower = name.lowercased()
        if lower.hasSuffix(".jpg") || lower.hasSuffix(".jpeg") {
            return name
        }
        return "\(name).jpg"
    }

    /// The attachment's own name, kept as the user sees it in Finder — spaces, accents and all.
    ///
    /// Only what could mislead a receiver is removed: any directory part, control and bidi characters,
    /// the HFS `:` separator, and leading dots (`MediaFileDownloader.sanitizedFileName`, the rule
    /// the receiving side applies when it saves). A name without an extension keeps none: the
    /// receiver types the attachment by its media type, not by its name. The fallback name is
    /// only for an attachment that arrived with no usable name at all.
    /// C0/C1 controls and the bidi controls that can make `fdp.exe` read as `exe.pdf`.
    ///
    /// Not all of `Cf` (`CharacterSet.controlCharacters`): that also holds U+200C ZWNJ, which
    /// Persian spelling depends on, and U+200D ZWJ, which joins emoji sequences like 👨‍👩‍👧.
    private static let strippedFormatScalars: Set<Unicode.Scalar> = {
        let values: [UInt32] = [0x061C, 0x200E, 0x200F] + Array(0x202A...0x202E) + Array(0x2066...0x2069)
        return Set(values.compactMap(Unicode.Scalar.init))
    }()

    private static func isStrippedFromAttachmentNames(_ scalar: Unicode.Scalar) -> Bool {
        scalar.properties.generalCategory == .control || strippedFormatScalars.contains(scalar)
    }

    static func sanitizedFileName(
        _ fileName: String?,
        fallbackStem: String,
        fallbackExtension: String
    ) -> String {
        let scalars = (fileName ?? "").unicodeScalars.filter { !isStrippedFromAttachmentNames($0) }
        let withoutControls = String(String.UnicodeScalarView(scalars))
        guard let sanitized = MediaFileDownloader.sanitizedFileNameIfUsable(withoutControls) else {
            return "\(fallbackStem).\(fallbackExtension)"
        }
        return sanitized
    }
}

nonisolated enum MediaWaveformAnalyzer {
    struct Metadata: Equatable, Sendable {
        let durationSeconds: Double?
        let samples: [CGFloat]
    }

    static let sampleCount = 36
    static let fallbackSamples: [CGFloat] = fallback()
    static let chunkFrameCapacityCeiling: AVAudioFrameCount = 65_536
    static let maxChunkBytes: Int = 4 * 1024 * 1024
    static let maxChannelCount: AVAudioChannelCount = 32
    static let maxAnalyzedFrames: AVAudioFramePosition = 48_000 * 60 * 30

    static func normalized(_ values: [CGFloat], count: Int = sampleCount) -> [CGFloat] {
        let bounded = values.map { min(1, max(0.05, $0)) }
        guard !bounded.isEmpty else { return fallback(count: count) }
        if bounded.count == count { return bounded }
        let bucketSize = Double(bounded.count) / Double(count)
        return (0..<count).map { index in
            let start = Int((Double(index) * bucketSize).rounded(.down))
            let end = min(bounded.count, Int((Double(index + 1) * bucketSize).rounded(.up)))
            let slice = bounded[max(0, start)..<max(start + 1, end)]
            return max(0.08, slice.reduce(0, +) / CGFloat(slice.count))
        }
    }

    static func fallback(count: Int = sampleCount) -> [CGFloat] {
        (0..<count).map { index in
            let phase = CGFloat(index % 9) / 8
            return 0.24 + sin(phase * .pi) * 0.48
        }
    }

    static func chunkFrameCapacity(
        channelCount: AVAudioChannelCount,
        bytesPerSample: Int
    ) -> AVAudioFrameCount {
        let channels = max(1, Int(channelCount))
        let sampleBytes = max(1, bytesPerSample)
        let perFrameBytes = channels * sampleBytes
        let framesInBudget = max(1, maxChunkBytes / perFrameBytes)
        return AVAudioFrameCount(min(framesInBudget, Int(chunkFrameCapacityCeiling)))
    }

    static func analyzedFrameCount(totalFrames: AVAudioFramePosition) -> AVAudioFramePosition {
        guard totalFrames > 0 else { return 0 }
        return min(totalFrames, maxAnalyzedFrames)
    }

    static func nextChunkFrameCount(
        analyzedFrames: AVAudioFramePosition,
        framesProcessed: AVAudioFramePosition,
        chunkCapacity: AVAudioFrameCount
    ) -> AVAudioFrameCount {
        let remaining = analyzedFrames - framesProcessed
        guard remaining > 0 else { return 0 }
        return AVAudioFrameCount(min(AVAudioFramePosition(chunkCapacity), remaining))
    }

    static func bucketIndex(
        forFrame frame: AVAudioFramePosition,
        analyzedFrames: AVAudioFramePosition,
        bucketCount: Int = sampleCount
    ) -> Int {
        guard analyzedFrames > 0, bucketCount > 0 else { return 0 }
        let index = Int(frame * AVAudioFramePosition(bucketCount) / analyzedFrames)
        return min(bucketCount - 1, max(0, index))
    }

    static func metadata(from data: Data, mediaType: String) -> Metadata {
        // A received voice note's bytes choose AudioToolbox's parser; only the containers the app
        // plays reach it, and anything else keeps the flat waveform.
        guard MediaContentSniffer.audioVisualFormat(of: data) != nil else {
            return Metadata(durationSeconds: nil, samples: fallback())
        }
        return TemporaryOutgoingMediaFile.withURL(
            data: data,
            fileExtension: OutgoingMediaAttachmentPolicy.fileExtension(for: mediaType),
            fallback: Metadata(durationSeconds: nil, samples: fallback())
        ) { url in
            do {
                let file = try AVAudioFile(forReading: url)
                let format = file.processingFormat
                let sampleRate = format.sampleRate
                let totalFrames = file.length
                let duration = sampleRate > 0 ? Double(totalFrames) / sampleRate : nil

                let analyzedFrames = analyzedFrameCount(totalFrames: totalFrames)
                guard analyzedFrames > 0 else {
                    return Metadata(durationSeconds: duration, samples: fallback())
                }

                let channelCount = format.channelCount
                guard channelCount > 0, channelCount <= maxChannelCount else {
                    return Metadata(durationSeconds: duration, samples: fallback())
                }

                let bitsPerChannel = Int(format.streamDescription.pointee.mBitsPerChannel)
                let bytesPerSample =
                    bitsPerChannel > 0
                    ? (bitsPerChannel + 7) / 8
                    : MemoryLayout<Float>.size
                let chunkCapacity = chunkFrameCapacity(
                    channelCount: channelCount,
                    bytesPerSample: bytesPerSample
                )

                guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: chunkCapacity) else {
                    return Metadata(durationSeconds: duration, samples: fallback())
                }

                var peaks = [Float](repeating: 0, count: sampleCount)
                var counts = [Int](repeating: 0, count: sampleCount)
                var framesProcessed: AVAudioFramePosition = 0

                while true {
                    let toRead = nextChunkFrameCount(
                        analyzedFrames: analyzedFrames,
                        framesProcessed: framesProcessed,
                        chunkCapacity: chunkCapacity
                    )
                    guard toRead > 0 else { break }
                    buffer.frameLength = 0
                    try file.read(into: buffer, frameCount: toRead)
                    let read = Int(buffer.frameLength)
                    guard read > 0, let channel = buffer.floatChannelData?[0] else { break }
                    for offset in 0..<read {
                        let bucket = bucketIndex(
                            forFrame: framesProcessed + AVAudioFramePosition(offset),
                            analyzedFrames: analyzedFrames
                        )
                        let value = abs(channel[offset])
                        if value > peaks[bucket] { peaks[bucket] = value }
                        counts[bucket] += 1
                    }
                    framesProcessed += AVAudioFramePosition(read)
                }

                guard framesProcessed > 0 else {
                    return Metadata(durationSeconds: duration, samples: fallback())
                }

                let samples = (0..<sampleCount).map { index -> CGFloat in
                    guard counts[index] > 0 else { return 0.08 }
                    return CGFloat(min(1, max(0.05, sqrt(peaks[index]))))
                }
                return Metadata(durationSeconds: duration, samples: normalized(samples))
            } catch {
                return Metadata(durationSeconds: nil, samples: fallback())
            }
        }
    }
}

nonisolated final class MessageAudioMetadataCache: @unchecked Sendable {
    typealias Analyzer = @Sendable (DownloadedMediaPayload, String) -> MediaWaveformAnalyzer.Metadata

    static let shared = MessageAudioMetadataCache()

    private let lock = NSLock()
    private let entryLimit: Int
    private let analyzer: Analyzer
    private var cached: [String: MediaWaveformAnalyzer.Metadata] = [:]
    private var accessOrder: [String] = []
    private var inFlight: [String: Task<MediaWaveformAnalyzer.Metadata, Never>] = [:]
    private var generation = 0

    init(
        entryLimit: Int = 128,
        analyzer: @escaping Analyzer = { payload, mediaType in
            MediaWaveformAnalyzer.metadata(from: payload.data, mediaType: mediaType)
        }
    ) {
        self.entryLimit = max(1, entryLimit)
        self.analyzer = analyzer
    }

    func metadata(for download: MessageMediaDownload) async -> MediaWaveformAnalyzer.Metadata {
        await metadata(for: download.payload, mediaType: download.mediaType)
    }

    func metadata(
        for payload: DownloadedMediaPayload,
        mediaType: String
    ) async -> MediaWaveformAnalyzer.Metadata {
        let key = payload.id
        let task: Task<MediaWaveformAnalyzer.Metadata, Never>
        let taskGeneration: Int

        // Scoped `withLock` rather than manual lock/unlock: `lock()`/`unlock()` are unavailable
        // from async contexts (a lock must not be held across a suspension). The critical
        // sections here are fully synchronous — the `await`s happen *outside* the lock — so the
        // behavior is unchanged; resolve what to do under the lock, then suspend without it.
        enum Lookup {
            case cached(MediaWaveformAnalyzer.Metadata)
            case awaitInFlight(Task<MediaWaveformAnalyzer.Metadata, Never>)
            case started(Task<MediaWaveformAnalyzer.Metadata, Never>, generation: Int)
        }

        let lookup: Lookup = lock.withLock {
            if let value = cached[key] {
                markRecentlyUsed(key)
                return .cached(value)
            }
            if let existing = inFlight[key] {
                return .awaitInFlight(existing)
            }
            let started = Task.detached(priority: .utility) { [analyzer] in
                analyzer(payload, mediaType)
            }
            inFlight[key] = started
            return .started(started, generation: generation)
        }

        switch lookup {
        case .cached(let value):
            return value
        case .awaitInFlight(let existing):
            return await existing.value
        case .started(let started, let gen):
            task = started
            taskGeneration = gen
        }

        let value = await task.value

        lock.withLock {
            if generation == taskGeneration {
                inFlight[key] = nil
                cached[key] = value
                markRecentlyUsed(key)
                trimIfNeeded()
            }
        }

        return value
    }

    func clear() {
        let tasks: [Task<MediaWaveformAnalyzer.Metadata, Never>]
        lock.lock()
        generation += 1
        cached.removeAll()
        accessOrder.removeAll()
        tasks = Array(inFlight.values)
        inFlight.removeAll()
        lock.unlock()
        tasks.forEach { $0.cancel() }
    }

    #if DEBUG
        var cachedEntryCount: Int {
            lock.lock()
            defer { lock.unlock() }
            return cached.count
        }
    #endif

    private func markRecentlyUsed(_ key: String) {
        accessOrder.removeAll { $0 == key }
        accessOrder.append(key)
    }

    private func trimIfNeeded() {
        while cached.count > entryLimit, let oldest = accessOrder.first {
            accessOrder.removeFirst()
            cached[oldest] = nil
        }
    }
}

nonisolated private enum MediaVideoMetadata {
    static func dim(from data: Data, mediaType: String) async -> String? {
        await TemporaryOutgoingMediaFile.withURL(
            data: data,
            fileExtension: OutgoingMediaAttachmentPolicy.fileExtension(for: mediaType),
            fallback: nil as String?
        ) { url in
            let asset = AVURLAsset(url: url)
            do {
                guard let track = try await asset.loadTracks(withMediaType: .video).first else {
                    return nil
                }
                async let naturalSize = track.load(.naturalSize)
                async let preferredTransform = track.load(.preferredTransform)
                let (size, transform) = try await (naturalSize, preferredTransform)
                let transformed = size.applying(transform)
                let width = max(1, Int(abs(transformed.width).rounded()))
                let height = max(1, Int(abs(transformed.height).rounded()))
                return "\(width)x\(height)"
            } catch {
                return nil
            }
        }
    }
}
