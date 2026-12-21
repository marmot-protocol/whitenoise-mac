//
//  SandboxedMediaProcessingTests.swift
//  whitenoise-macTests
//
//  Deterministic tests for Stage 1 of sandboxed received-media processing (#1313):
//  - MediaContentSniffer type-hinted allowlist and exact format-family agreement
//  - Lockdown Mode detection, auto-download / MDK policy suppression, and session-only avatar reveals
//  - ReceivedMediaProcessor fail-closed XPC policy (no silent in-process fallback), worker restart
//    recovery, bounded outputs, cooperative cancellation, and account/conversation scope fencing
//

import CoreGraphics
import Foundation
import ImageIO
import MarmotKit
import SwiftUI
import Testing
import UniformTypeIdentifiers
import os

@testable import whitenoise_mac

private nonisolated enum MediaProcessingTestFixtures {
    static func makePNG(width: Int = 8, height: Int = 6) -> Data {
        let output = NSMutableData()
        guard
            let context = CGContext(
                data: nil,
                width: width,
                height: height,
                bitsPerComponent: 8,
                bytesPerRow: 0,
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ),
            let image = context.makeImage(),
            let destination = CGImageDestinationCreateWithData(output, UTType.png.identifier as CFString, 1, nil)
        else { return Data() }
        CGImageDestinationAddImage(destination, image, nil)
        CGImageDestinationFinalize(destination)
        return output as Data
    }

    static func makeGIF(width: Int = 8, height: Int = 8, frames: Int = 2) -> Data {
        let output = NSMutableData()
        guard
            let destination = CGImageDestinationCreateWithData(output, UTType.gif.identifier as CFString, frames, nil)
        else { return Data() }
        for _ in 0..<frames {
            guard
                let context = CGContext(
                    data: nil,
                    width: width,
                    height: height,
                    bitsPerComponent: 8,
                    bytesPerRow: 0,
                    space: CGColorSpaceCreateDeviceRGB(),
                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
                ),
                let image = context.makeImage()
            else { continue }
            CGImageDestinationAddImage(
                destination,
                image,
                [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFDelayTime: 0.1]] as CFDictionary
            )
        }
        CGImageDestinationFinalize(destination)
        return output as Data
    }

    static func makeBitmap(width: Int = 4, height: Int = 4) -> ReceivedMediaDecodedBitmap {
        let bytesPerRow = width * 4
        let pixels = Data(repeating: 0xFF, count: bytesPerRow * height)
        return ReceivedMediaDecodedBitmap(width: width, height: height, bytesPerRow: bytesPerRow, pixels: pixels)!
    }
}

private nonisolated final class ScriptedReceivedMediaWorker: ReceivedMediaWorkerTransport, @unchecked Sendable {
    struct CallLog {
        var decodeFormats: [MediaContentSniffer.ImageFormat] = []
        var posterURLs: [URL] = []
        var invalidatedCount = 0
    }

    private let state: OSAllocatedUnfairLock<CallLog>
    private let onDecode:
        @Sendable (Data, MediaContentSniffer.ImageFormat, Int, Bool) async -> ReceivedMediaWorkerResult<
            ReceivedMediaDecodedBitmap
        >
    private let onPoster: @Sendable (URL, Int) async -> ReceivedMediaWorkerResult<ReceivedMediaDecodedBitmap>

    init(
        onDecode:
            @escaping @Sendable (Data, MediaContentSniffer.ImageFormat, Int, Bool) async -> ReceivedMediaWorkerResult<
                ReceivedMediaDecodedBitmap
            > = { _, _, _, _ in .success(MediaProcessingTestFixtures.makeBitmap()) },
        onPoster: @escaping @Sendable (URL, Int) async -> ReceivedMediaWorkerResult<ReceivedMediaDecodedBitmap> = {
            _, _ in .success(MediaProcessingTestFixtures.makeBitmap())
        }
    ) {
        self.state = OSAllocatedUnfairLock(initialState: CallLog())
        self.onDecode = onDecode
        self.onPoster = onPoster
    }

    var callLog: CallLog { state.withLock { $0 } }

    func decodeImageThumbnail(
        data: Data,
        format: MediaContentSniffer.ImageFormat,
        maxPixelSize: Int,
        capToSource: Bool
    ) async -> ReceivedMediaWorkerResult<ReceivedMediaDecodedBitmap> {
        state.withLock { $0.decodeFormats.append(format) }
        return await onDecode(data, format, maxPixelSize, capToSource)
    }

    func extractVideoPoster(
        url: URL,
        maxPixelSize: Int
    ) async -> ReceivedMediaWorkerResult<ReceivedMediaDecodedBitmap> {
        state.withLock { $0.posterURLs.append(url) }
        return await onPoster(url, maxPixelSize)
    }

    func invalidate() {
        state.withLock { $0.invalidatedCount += 1 }
    }
}

@MainActor
struct SandboxedMediaProcessingTests {

    @Test func contentSnifferPassesTypeHintAndEnforcesExactFormatAgreement() {
        let png = MediaProcessingTestFixtures.makePNG(width: 12, height: 8)
        let gif = MediaProcessingTestFixtures.makeGIF(width: 10, height: 10, frames: 2)

        #expect(MediaContentSniffer.imageFormat(of: png) == .png)
        #expect(MediaContentSniffer.imageFormat(of: png)?.typeIdentifierHint == UTType.png.identifier)
        #expect(MediaContentSniffer.imageSource(for: png) != nil)
        #expect(MediaContentSniffer.gifSource(for: png) == nil)

        #expect(MediaContentSniffer.imageFormat(of: gif) == .gif)
        #expect(MediaContentSniffer.gifSource(for: gif) != nil)

        // SVG, PDF, and arbitrary garbage are rejected before ImageIO runs.
        let svg = Data("<svg xmlns='http://www.w3.org/2000/svg'></svg>".utf8)
        let pdf = Data("%PDF-1.7\n1 0 obj\n<<>>\nendobj\n".utf8)
        #expect(MediaContentSniffer.imageFormat(of: svg) == nil)
        #expect(MediaContentSniffer.imageSource(for: svg) == nil)
        #expect(MediaContentSniffer.imageFormat(of: pdf) == nil)
        #expect(MediaContentSniffer.imageSource(for: pdf) == nil)
    }

    @Test func requireOutOfProcessXPCNeverSilentlyFallsBackInProcess() async {
        let png = MediaProcessingTestFixtures.makePNG()

        // No worker factory installed -> strictly fails closed, never decodes in-process.
        let noWorkerProcessor = ReceivedMediaProcessor(policy: .requireOutOfProcessXPC, makeWorker: nil)
        #expect(noWorkerProcessor.decodeImageThumbnailSync(data: png, maxPixelSize: 64) == nil)
        let missingResult = await noWorkerProcessor.decodeImageThumbnail(data: png, maxPixelSize: 64)
        #expect(missingResult == .failure(.isolationUnavailable))

        // Worker crashes continuously past maxWorkerRestarts -> still fails closed with no fallback.
        let createdWorkers = OSAllocatedUnfairLock(initialState: [ScriptedReceivedMediaWorker]())
        let crashingProcessor = ReceivedMediaProcessor(
            policy: .requireOutOfProcessXPC,
            maxWorkerRestarts: 1,
            makeWorker: {
                let worker = ScriptedReceivedMediaWorker(onDecode: { _, _, _, _ in .interrupted })
                createdWorkers.withLock { $0.append(worker) }
                return worker
            }
        )
        let crashResult = await crashingProcessor.decodeImageThumbnail(data: png, maxPixelSize: 64)
        #expect(crashResult == .failure(.isolationUnavailable))
        let workers = createdWorkers.withLock { $0 }
        #expect(workers.count == 2)
        #expect(workers.allSatisfy { $0.callLog.invalidatedCount >= 1 })
    }

    @Test func isolatedWorkerRecoversAfterSingleCrashAndDeliversBoundedBitmap() async throws {
        let png = MediaProcessingTestFixtures.makePNG(width: 16, height: 12)
        let workerIndex = OSAllocatedUnfairLock(initialState: 0)
        let spawned = OSAllocatedUnfairLock(initialState: [ScriptedReceivedMediaWorker]())

        let processor = ReceivedMediaProcessor(
            policy: .requireOutOfProcessXPC,
            maxWorkerRestarts: 1,
            makeWorker: {
                let index = workerIndex.withLock { value -> Int in
                    defer { value += 1 }
                    return value
                }
                let worker: ScriptedReceivedMediaWorker
                if index == 0 {
                    worker = ScriptedReceivedMediaWorker(onDecode: { _, _, _, _ in .interrupted })
                } else {
                    worker = ScriptedReceivedMediaWorker(onDecode: { _, _, _, _ in
                        .success(MediaProcessingTestFixtures.makeBitmap(width: 6, height: 4))
                    })
                }
                spawned.withLock { $0.append(worker) }
                return worker
            }
        )

        let result = await processor.decodeImageThumbnail(data: png, maxPixelSize: 64)
        let image = try result.get()
        #expect(image.width == 6)
        #expect(image.height == 4)

        let workers = spawned.withLock { $0 }
        #expect(workers.count == 2)
        #expect(workers[0].callLog.invalidatedCount == 1)
        #expect(workers[1].callLog.decodeFormats == [.png])
    }

    @Test func processorRejectsDisallowedFormatsBeforeSpawningWorkerAndEnforcesOutputBounds() async {
        let spawnCount = OSAllocatedUnfairLock(initialState: 0)
        let limits = ReceivedMediaDecodeLimits(
            maxInputImageBytes: 1024,
            maxSourceImagePixels: 1024,
            maxOutputPixelEdge: 8,
            maxOutputBitmapBytes: 256,
            maxAudioVisualBytes: 1024
        )
        let processor = ReceivedMediaProcessor(
            policy: .requireOutOfProcessXPC,
            limits: limits,
            makeWorker: {
                spawnCount.withLock { $0 += 1 }
                return ScriptedReceivedMediaWorker(onDecode: { _, _, _, _ in
                    // Worker attempts to return a bitmap exceeding processor output bounds.
                    .success(MediaProcessingTestFixtures.makeBitmap(width: 16, height: 16))
                })
            }
        )

        // Disallowed bytes never even spawn a worker.
        let svgResult = await processor.decodeImageThumbnail(
            data: Data("<svg></svg>".utf8),
            maxPixelSize: 8
        )
        #expect(svgResult == .failure(.unsupportedFormat))
        #expect(spawnCount.withLock { $0 } == 0)

        // Oversized input bytes rejected before spawning a worker.
        var oversizedPNG = MediaProcessingTestFixtures.makePNG(width: 4, height: 4)
        oversizedPNG.append(Data(repeating: 0, count: 2048))
        let oversizedResult = await processor.decodeImageThumbnail(data: oversizedPNG, maxPixelSize: 8)
        #expect(oversizedResult == .failure(.boundsExceeded))
        #expect(spawnCount.withLock { $0 } == 0)

        // Worker output exceeding processor pixel/byte ceilings is rejected.
        let smallPNG = MediaProcessingTestFixtures.makePNG(width: 4, height: 4)
        let boundedResult = await processor.decodeImageThumbnail(data: smallPNG, maxPixelSize: 8)
        #expect(boundedResult == .failure(.boundsExceeded))
        #expect(spawnCount.withLock { $0 } == 1)

        // Bitmap initializer itself rejects mismatched or overflowing pixel buffers.
        #expect(
            ReceivedMediaDecodedBitmap(
                width: 4, height: 4, bytesPerRow: 16, pixels: Data(count: 10), limits: limits
            ) == nil)
        #expect(
            ReceivedMediaDecodedBitmap(
                width: 16, height: 16, bytesPerRow: 64, pixels: Data(count: 1024), limits: limits
            ) == nil)
    }

    @Test func scopeInvalidationRejectsStaleResultsOnAccountOrConversationSwitch() async {
        let png = MediaProcessingTestFixtures.makePNG(width: 4, height: 4)
        let gate = AsyncFfiGate()
        gate.isEnabled = true
        let worker = ScriptedReceivedMediaWorker(onDecode: { _, _, _, _ in
            await gate.passIfArmed()
            return .success(MediaProcessingTestFixtures.makeBitmap(width: 4, height: 4))
        })
        let processor = ReceivedMediaProcessor(
            policy: .requireOutOfProcessXPC,
            makeWorker: { worker }
        )

        let accountScope = processor.currentScope(accountID: "acct-a", conversationID: "chat-1")
        let pendingTask = Task {
            await processor.decodeImageThumbnail(data: png, maxPixelSize: 32, scope: accountScope)
        }
        await gate.waitUntilReached()

        // Switching accounts invalidates the scope and active worker before the suspended decode completes.
        processor.invalidateAccountScope("acct-a")
        #expect(worker.callLog.invalidatedCount == 1)
        gate.release()

        let outcome = await pendingTask.value
        #expect(outcome == .failure(.staleScope))

        // Conversation switch also invalidates in-flight results for that chat without breaking other chats.
        let chat1 = processor.currentScope(accountID: "acct-b", conversationID: "chat-1")
        let chat2 = processor.currentScope(accountID: "acct-b", conversationID: "chat-2")
        processor.invalidateConversationScope(accountID: "acct-b", conversationID: "chat-1")
        #expect(!processor.isScopeCurrent(chat1))
        #expect(processor.isScopeCurrent(chat2))
    }

    @Test func cooperativeCancellationAbortsSuspendedDecode() async {
        let png = MediaProcessingTestFixtures.makePNG(width: 4, height: 4)
        let gate = AsyncFfiGate()
        gate.isEnabled = true
        let processor = ReceivedMediaProcessor(
            policy: .requireOutOfProcessXPC,
            makeWorker: {
                ScriptedReceivedMediaWorker(onDecode: { _, _, _, _ in
                    await gate.passIfArmed()
                    return .success(MediaProcessingTestFixtures.makeBitmap(width: 4, height: 4))
                })
            }
        )

        let task = Task {
            await processor.decodeImageThumbnail(data: png, maxPixelSize: 32)
        }
        await gate.waitUntilReached()
        task.cancel()
        gate.release()

        let outcome = await task.value
        #expect(outcome == .failure(.cancelled))
    }

    @Test func videoPosterAndAudioValidationRejectNonAudioVisualPayloads() async throws {
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent(
            "wn-media-boundary-\(UUID().uuidString)", isDirectory: true
        )
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        // A PNG pretending to be a video must be rejected before AVFoundation or the worker sees it.
        let fakeVideoURL = tempDir.appendingPathComponent("spoof.mp4")
        try MediaProcessingTestFixtures.makePNG().write(to: fakeVideoURL)

        let worker = ScriptedReceivedMediaWorker()
        let processor = ReceivedMediaProcessor(policy: .requireOutOfProcessXPC, makeWorker: { worker })
        let posterResult = await processor.extractVideoPoster(at: fakeVideoURL, maxPixelSize: 128)
        #expect(posterResult == .failure(.unsupportedFormat))
        #expect(worker.callLog.posterURLs.isEmpty)

        // Valid MP4 header reaches the isolated worker; invalid payload is blocked by audio validator.
        let mp4Header = Data([0x00, 0x00, 0x00, 0x18]) + Data("ftypisom".utf8) + Data(repeating: 0, count: 16)
        let validVideoURL = tempDir.appendingPathComponent("valid.mp4")
        try mp4Header.write(to: validVideoURL)
        let validPoster = await processor.extractVideoPoster(at: validVideoURL, maxPixelSize: 128)
        #expect((try? validPoster.get()) != nil)
        #expect(worker.callLog.posterURLs == [validVideoURL])

        #expect(processor.validateAudioVisualPayload(mp4Header) == .success(.isoBaseMedia))
        #expect(
            processor.validateAudioVisualPayload(MediaProcessingTestFixtures.makePNG()) == .failure(.unsupportedFormat))
    }

    @Test func lockdownModeSuppressesAutomaticMediaDownloadsMDKFenceAndAvatars() async throws {
        var simulatedLockdown = true
        var observedChanges: [Bool] = []
        let monitor = LockdownModeMonitor(
            detect: { simulatedLockdown },
            observeAppActivation: false
        )
        let observerID = monitor.observeChanges { observedChanges.append($0) }
        defer { monitor.removeObserver(observerID) }
        #expect(monitor.isEnabled)

        // MediaAutoDownloadPolicy blocks automatic download for every message when Lockdown Mode is on.
        let lockdownPolicy = MediaAutoDownloadPolicy(
            isPendingInvitation: false,
            blockedAccountIDs: [],
            isBlockListKnown: true,
            isLockdownModeEnabled: true
        )
        #expect(!lockdownPolicy.allowsAutomaticDownload(senderAccountIdHex: "peer", isOutgoing: false))
        #expect(!lockdownPolicy.allowsAutomaticDownload(senderAccountIdHex: "self", isOutgoing: true))

        // AttachmentPolicyController denies MDK's automatic attachment permission while Lockdown Mode is on,
        // and grants it once Lockdown Mode turns off and refreshes.
        let account = AccountSummaryFfi(
            label: "Alice",
            accountIdHex: String(repeating: "a", count: 64),
            localSigning: true,
            externalSigning: false,
            signedOut: false,
            running: true,
            unlinked: false
        )
        let runtime = FakeMarmotRuntime(accounts: [account])
        runtime.attachmentPolicy = AttachmentDownloadPolicyFfi(
            automatic: true,
            retainedBytes: 512 * 1024 * 1024,
            diskReserve: 1024 * 1024 * 1024,
            transferLimit: 5 * 1024 * 1024
        )
        let controller = AttachmentPolicyController(
            accountRef: account.accountIdHex,
            runtime: runtime,
            lockdownMode: monitor
        )
        await controller.refresh(connectivityAvailable: true)
        #expect(!controller.effectivePermission.images)
        #expect(!controller.effectivePermission.videos)
        #expect(!controller.effectivePermission.audio)
        #expect(!controller.effectivePermission.files)

        // Turning Lockdown Mode off fires observer and restores automatic permission on refresh.
        simulatedLockdown = false
        #expect(monitor.refresh())
        #expect(observedChanges == [false])
        await controller.refresh(connectivityAvailable: true)
        #expect(controller.effectivePermission.images)
        #expect(controller.effectivePermission.videos)
        #expect(controller.effectivePermission.audio)
        #expect(controller.effectivePermission.files)

        // Session-only LockdownAvatarReveals normalizes seeds and clears on reset/account exit.
        let reveals = LockdownAvatarReveals()
        #expect(!reveals.isRevealed("Peer-ABC"))
        reveals.reveal("  Peer-ABC ")
        #expect(reveals.isRevealed("peer-abc"))
        reveals.reset()
        #expect(!reveals.isRevealed("peer-abc"))
    }

    @Test func lockdownModeGalleryShowsExplicitDownloadButtonWithoutAutoFetching() async throws {
        let account = AccountSummaryFfi(
            label: "Alice",
            accountIdHex: String(repeating: "a", count: 64),
            localSigning: true,
            externalSigning: false,
            signedOut: false,
            running: true,
            unlinked: false
        )
        let runtime = FakeMarmotRuntime(accounts: [account])
        let workspace = WorkspaceState(clientFactory: { runtime })
        await workspace.bootstrap()

        let reference = MediaAttachmentReferenceFfi(
            locators: [],
            ciphertextSha256: String(repeating: "1", count: 64),
            plaintextSha256: String(repeating: "2", count: 64),
            nonceHex: String(repeating: "3", count: 24),
            fileName: "photo.png",
            mediaType: "image/png",
            version: .v2,
            sourceEpoch: 0,
            dim: "800x600",
            thumbhash: nil
        )
        let attachment = MessageMediaAttachment(id: "att-1", reference: reference)
        let message = MessageItem(
            id: String(repeating: "4", count: 64),
            senderAccountIdHex: String(repeating: "b", count: 64),
            senderName: "Bob",
            body: "",
            sentAt: Date(),
            isOutgoing: false,
            mediaAttachments: [attachment]
        )
        let store = MediaDownloadStateStore()
        let lockdownPolicy = MediaAutoDownloadPolicy(
            isPendingInvitation: false,
            blockedAccountIDs: [],
            isBlockListKnown: true,
            isLockdownModeEnabled: true
        )

        let host = HostedViewWindow(
            MessageImageGalleryContent(
                downloadState: store,
                message: message,
                attachment: attachment,
                zoom: .constant(ImageZoomState())
            )
            .environment(workspace)
            .environment(\.mediaAutoDownloadPolicy, lockdownPolicy)
            .frame(width: 480, height: 360)
            .background(WNColor.shadow),
            size: CGSize(width: 480, height: 360)
        )
        defer { host.close() }

        let showedDownload = await host.settleDrawing { rep in
            DrawnText.contains("Download", in: rep)
        }
        #expect(showedDownload != nil)
        // Automatic acquisition must stay idle under Lockdown Mode until the user explicitly clicks Download.
        if case .idle = store.state {
            // Expected
        } else {
            Issue.record("Expected gallery download state to remain idle under Lockdown Mode, got \(store.state)")
        }
    }
}
