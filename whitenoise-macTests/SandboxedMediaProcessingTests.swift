//
//  SandboxedMediaProcessingTests.swift
//  whitenoise-macTests
//
//  Deterministic tests for Stage 1 received-media hardening and Lockdown Mode (#1313):
//  - MediaContentSniffer type-hinted allowlist and exact format-family agreement
//  - RetainedVideoPoster pre-AVFoundation container sniffing
//  - Lockdown Mode detection, isolated deinit observer teardown, auto-download / MDK policy
//    suppression, session-only avatar reveals, and explicit gallery Download affordance
//

import AppKit
import CoreGraphics
import Foundation
import ImageIO
import MarmotKit
import SwiftUI
import Testing
import UniformTypeIdentifiers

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
}

@MainActor
@Observable
private final class SpyRetainedAttachmentProvider: RetainedAttachmentProviding {
    var isLoading = false
    var hasMore = false
    var error: AttachmentFeatureError?
    var items: [RetainedAttachmentItem] = []
    var assetsByID: [String: AttachmentLocalAssetFfi] = [:]
    var bytesByReference: [String: Data] = [:]
    private(set) var readAssetCalls: [String] = []
    private(set) var automaticRequestCalls: [String] = []

    func localAsset(for item: RetainedAttachmentItem) -> AttachmentLocalAssetFfi? {
        assetsByID[item.id]
    }

    func transferStatus(for item: RetainedAttachmentItem) -> AttachmentTransferStatusFfi? { nil }

    func assetForViewer(for item: RetainedAttachmentItem) async throws -> AttachmentLocalAssetFfi {
        assetsByID[item.id] ?? AttachmentLocalAssetFfi(reference: nil, byteCount: 0, verification: nil)
    }

    func requestAutomatically(for item: RetainedAttachmentItem) async throws -> AutomaticAttachmentRequestFfi {
        automaticRequestCalls.append(item.id)
        return AutomaticAttachmentRequestFfi(
            status: AttachmentTransferStatusFfi(
                reference: nil,
                state: .notRequested,
                policyBlockReason: nil,
                attempt: 0,
                received: 0,
                total: nil,
                retryAt: nil
            ),
            newlyQueued: false
        )
    }

    func downloadExplicitly(for item: RetainedAttachmentItem) async throws -> String? { nil }
    func control(for item: RetainedAttachmentItem, reference: String, _ control: AttachmentControlFfi)
        async throws -> Bool
    { false }
    func openHandoff(for item: RetainedAttachmentItem, control: MediaFileTransferControlFfi) async throws
        -> AttachmentHandoffLease?
    { nil }

    func readRetainedAsset(reference: String, byteCount: UInt64) async throws -> Data {
        readAssetCalls.append(reference)
        return bytesByReference[reference] ?? Data()
    }

    func refreshHistory(limit: UInt32) async {}
    func loadMore(limit: UInt32) async {}
    func beginTransferObservation() -> UUID { UUID() }
    func endTransferObservation(_ token: UUID) {}
    func refreshLocalAssets() async {}
}

@MainActor
@Observable
private final class LockdownPolicyBox {
    var policy: MediaAutoDownloadPolicy
    init(policy: MediaAutoDownloadPolicy) { self.policy = policy }
}

private struct RetainedMediaTileTestHarness: View {
    let box: LockdownPolicyBox
    let imageItem: RetainedAttachmentItem
    let absentItem: RetainedAttachmentItem
    let provider: SpyRetainedAttachmentProvider
    let onOpen: (RetainedAttachmentItem) -> Void

    var body: some View {
        HStack(spacing: 12) {
            RetainedMediaTile(
                item: imageItem,
                model: provider,
                sideLength: 72,
                onOpen: onOpen
            )
            RetainedMediaTile(
                item: absentItem,
                model: provider,
                sideLength: 72,
                onOpen: onOpen
            )
        }
        .padding(16)
        .environment(\.mediaAutoDownloadPolicy, box.policy)
    }
}

@MainActor
struct SandboxedMediaProcessingTests {
    @Test func mediaContentSnifferProvidesTypeHintsAndEnforcesExactFormatAgreement() throws {
        let png = MediaProcessingTestFixtures.makePNG()
        let gif = MediaProcessingTestFixtures.makeGIF()
        #expect(!png.isEmpty)
        #expect(!gif.isEmpty)

        // Valid PNG and GIF carry exact type hints and pass strict agreement.
        #expect(MediaContentSniffer.imageFormat(of: png) == .png)
        #expect(MediaContentSniffer.imageFormat(of: gif) == .gif)
        #expect(MediaContentSniffer.imageSource(for: png) != nil)
        #expect(MediaContentSniffer.gifSource(for: gif) != nil)
        #expect(MediaContentSniffer.gifSource(for: png) == nil)

        // RemoteImageLoader downsampling and AttachmentGIF use the hinted allowlist.
        let downsampled = try #require(RemoteImageLoader.downsampleCGImage(data: png, maxPixelSize: 32))
        #expect(downsampled.width <= 32 && downsampled.height <= 32)
        #expect(AttachmentGIF.validatedSource(from: gif) != nil)
        #expect(AttachmentGIF.validatedSource(from: png) == nil)

        // Crafted SVG/TIFF/random bytes are rejected before ImageIO touches them.
        let svg = Data("<svg xmlns=\"http://www.w3.org/2000/svg\"></svg>".utf8)
        let tiff = Data([0x49, 0x49, 0x2A, 0x00, 0x08, 0x00, 0x00, 0x00])
        #expect(MediaContentSniffer.imageSource(for: svg) == nil)
        #expect(MediaContentSniffer.imageSource(for: tiff) == nil)
        #expect(RemoteImageLoader.downsampleCGImage(data: svg, maxPixelSize: 32) == nil)
    }

    @Test func retainedVideoPosterRejectsSpoofedNonAudioVisualFiles() async throws {
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent(
            "wn-video-poster-sniff-\(UUID().uuidString)", isDirectory: true
        )
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        // A PNG pretending to be a video must be rejected before AVFoundation sees it.
        let fakeVideoURL = tempDir.appendingPathComponent("spoof.mp4")
        try MediaProcessingTestFixtures.makePNG().write(to: fakeVideoURL)
        let poster = await RetainedVideoPoster.firstFrame(of: fakeVideoURL, maxPixelSize: 128)
        #expect(poster == nil)
    }

    @Test func lockdownModeSuppressesAutomaticMediaDownloadsMDKFenceAndAvatars() async throws {
        var simulatedLockdown = true
        var detectCalls = 0
        var observedChanges: [Bool] = []
        let activationCenter = NotificationCenter()
        var monitor: LockdownModeMonitor? = LockdownModeMonitor(
            detect: {
                detectCalls += 1
                return simulatedLockdown
            },
            observeAppActivation: true,
            notificationCenter: activationCenter
        )
        _ = try #require(monitor).observeChanges { observedChanges.append($0) }
        #expect(monitor?.isEnabled == true)
        #expect(detectCalls == 1)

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
        var controller: AttachmentPolicyController? = AttachmentPolicyController(
            accountRef: account.accountIdHex,
            runtime: runtime,
            lockdownMode: try #require(monitor)
        )
        await controller?.refresh(connectivityAvailable: true)
        #expect(controller?.effectivePermission.images == false)
        #expect(controller?.effectivePermission.videos == false)
        #expect(controller?.effectivePermission.audio == false)
        #expect(controller?.effectivePermission.files == false)

        // Posting app activation while the monitor is alive re-detects Lockdown Mode and notifies observers.
        simulatedLockdown = false
        activationCenter.post(name: NSApplication.didBecomeActiveNotification, object: nil)
        #expect(detectCalls == 2)
        #expect(monitor?.isEnabled == false)
        #expect(observedChanges == [false])
        await controller?.refresh(connectivityAvailable: true)
        #expect(controller?.effectivePermission.images == true)
        #expect(controller?.effectivePermission.videos == true)
        #expect(controller?.effectivePermission.audio == true)
        #expect(controller?.effectivePermission.files == true)

        // Releasing all strong references to the monitor while its change observer is still
        // registered must deallocate it and unregister the activation observer in `isolated deinit`,
        // so subsequent notifications do not call `detect` or deliver state changes.
        weak var weakMonitor = monitor
        controller = nil
        monitor = nil
        #expect(weakMonitor == nil)
        simulatedLockdown = true
        let callsBeforePost = detectCalls
        activationCenter.post(name: NSApplication.didBecomeActiveNotification, object: nil)
        #expect(detectCalls == callsBeforePost)
        #expect(observedChanges == [false])

        // Signed-out ContentView fallback preserves Lockdown Mode protection on ProfileChooserView.
        #expect(
            ContentView.resolvedMediaAutoDownloadPolicy(scopePolicy: nil, lockdownEnabled: true)
                .isLockdownModeEnabled == true
        )
        #expect(
            ContentView.resolvedMediaAutoDownloadPolicy(scopePolicy: nil, lockdownEnabled: false)
                == .unrestricted
        )

        // Session-only LockdownAvatarReveals normalizes seeds and clears on reset/account exit.
        let reveals = LockdownAvatarReveals()
        #expect(!reveals.isRevealed("Peer-ABC"))
        reveals.reveal("  Peer-ABC ")
        #expect(reveals.isRevealed("peer-abc"))
        reveals.reset()
        #expect(!reveals.isRevealed("peer-abc"))
    }

    @Test func retainedMediaTileSuppressesAutomaticDecodeUnderLockdownAndRestoresWhenDisabled() async throws {
        let png = MediaProcessingTestFixtures.makePNG(width: 24, height: 24)
        let retainedItem = RetainedAttachmentItem(
            entry: AttachmentEntryFfi(
                messageIdHex: String(repeating: "a", count: 64),
                sourceMessageIdHex: String(repeating: "a", count: 64),
                sender: String(repeating: "b", count: 64),
                timelineAt: 1_700_000_000,
                receivedAt: 1_700_000_000,
                sourceEpoch: 1,
                category: .image,
                role: .shared,
                attachment: .accepted(
                    attachmentIndex: 0,
                    reference: MediaAttachmentReferenceFfi(
                        locators: [],
                        ciphertextSha256: String(repeating: "c", count: 64),
                        plaintextSha256: String(repeating: "d", count: 64),
                        nonceHex: String(repeating: "e", count: 24),
                        fileName: "photo.png",
                        mediaType: "image/png",
                        version: .v2,
                        sourceEpoch: 1,
                        dim: "24x24",
                        thumbhash: nil
                    )
                )
            )
        )
        let absentVideoItem = RetainedAttachmentItem(
            entry: AttachmentEntryFfi(
                messageIdHex: String(repeating: "1", count: 64),
                sourceMessageIdHex: String(repeating: "1", count: 64),
                sender: String(repeating: "b", count: 64),
                timelineAt: 1_700_000_001,
                receivedAt: 1_700_000_001,
                sourceEpoch: 1,
                category: .video,
                role: .shared,
                attachment: .accepted(
                    attachmentIndex: 0,
                    reference: MediaAttachmentReferenceFfi(
                        locators: [],
                        ciphertextSha256: String(repeating: "2", count: 64),
                        plaintextSha256: String(repeating: "3", count: 64),
                        nonceHex: String(repeating: "4", count: 24),
                        fileName: "clip.mp4",
                        mediaType: "video/mp4",
                        version: .v2,
                        sourceEpoch: 1,
                        dim: "320x240",
                        thumbhash: nil
                    )
                )
            )
        )

        let provider = SpyRetainedAttachmentProvider()
        provider.items = [retainedItem, absentVideoItem]
        provider.assetsByID[retainedItem.id] = AttachmentLocalAssetFfi(
            reference: "slot-photo-1",
            byteCount: UInt64(png.count),
            verification: nil
        )
        provider.assetsByID[absentVideoItem.id] = AttachmentLocalAssetFfi(
            reference: nil,
            byteCount: 0,
            verification: nil
        )
        provider.bytesByReference["slot-photo-1"] = png

        let policyBox = LockdownPolicyBox(
            policy: MediaAutoDownloadPolicy(
                isPendingInvitation: false,
                blockedAccountIDs: [],
                isBlockListKnown: true,
                isLockdownModeEnabled: true
            )
        )
        var openedIDs: [String] = []
        let host = HostedViewWindow(
            RetainedMediaTileTestHarness(
                box: policyBox,
                imageItem: retainedItem,
                absentItem: absentVideoItem,
                provider: provider,
                onOpen: { openedIDs.append($0.id) }
            ),
            size: CGSize(width: 240, height: 120)
        )
        defer { host.close() }

        // Allow SwiftUI `.task` scheduling to settle while Lockdown Mode is active.
        try await Task.sleep(for: .milliseconds(150))
        #expect(provider.readAssetCalls.isEmpty)
        #expect(provider.automaticRequestCalls.isEmpty)

        // Clicking the tile explicitly still opens the viewer even under Lockdown Mode.
        // First 72x72 tile sits inside 16pt padding at (16..88, 24..96) -> center (52, 60).
        host.click(at: CGPoint(x: 52, y: 60))
        let opened = await Self.waitForCondition { openedIDs == [retainedItem.id] }
        #expect(opened)

        // Turning Lockdown Mode off restores automatic preview decoding and background requests.
        policyBox.policy.isLockdownModeEnabled = false
        let decoded = await Self.waitForCondition {
            provider.readAssetCalls == ["slot-photo-1"] && provider.automaticRequestCalls == [absentVideoItem.id]
        }
        #expect(decoded)

        // Turning Lockdown Mode back on clears the preview and triggers no additional decodes.
        policyBox.policy.isLockdownModeEnabled = true
        try await Task.sleep(for: .milliseconds(100))
        #expect(provider.readAssetCalls == ["slot-photo-1"])
    }

    @Test func lockdownHeldAvatarUsesGeneralTooltipAndRevealsOnExplicitClick() async throws {
        let png = MediaProcessingTestFixtures.makePNG(width: 16, height: 16)
        let reveals = LockdownAvatarReveals()
        let lockdownPolicy = MediaAutoDownloadPolicy(
            isPendingInvitation: false,
            blockedAccountIDs: [],
            isBlockListKnown: true,
            isLockdownModeEnabled: true
        )
        let peerSeed = String(repeating: "c", count: 64)

        let host = HostedViewWindow(
            ProfileImageAvatarView(
                seed: peerSeed,
                initials: "AL",
                sanitizedPictureURL: nil,
                localImagePayload: DownloadedMediaPayload(id: "avatar-local-1", data: png),
                size: 40,
                isSelected: false
            )
            .frame(width: 120, height: 120)
            .environment(\.mediaAutoDownloadPolicy, lockdownPolicy)
            .environment(\.lockdownAvatarReveals, reveals),
            size: CGSize(width: 120, height: 120)
        )
        defer { host.close() }

        // Verify invitation vs Lockdown Mode tooltip/accessibility copy differentiation.
        let invitationButton = HeldAvatarImageButton(seed: peerSeed, size: 40, isSelected: false, reveal: {})
        #expect(invitationButton.resolvedHelpText(locale: Locale(identifier: "en")) == "Load photos in this invitation")
        let lockdownLabel = L10n.string("Load profile photo", locale: Locale(identifier: "en"))
        let lockdownButton = HeldAvatarImageButton(
            seed: peerSeed,
            size: 40,
            isSelected: false,
            helpText: lockdownLabel,
            accessibilityLabelText: lockdownLabel,
            reveal: {}
        )
        #expect(lockdownButton.resolvedHelpText(locale: Locale(identifier: "en")) == "Load profile photo")
        #expect(lockdownButton.resolvedHelpText(locale: Locale(identifier: "en")) != "Load photos in this invitation")
        #expect(lockdownButton.resolvedAccessibilityLabel(locale: Locale(identifier: "en")) == "Load profile photo")

        // Clicking the hosted Lockdown-held avatar explicitly reveals it in the session-only reveal store.
        _ = await host.steadyDrawing()
        #expect(!reveals.isRevealed(peerSeed))
        host.click(at: CGPoint(x: 60, y: 60))
        let revealed = await Self.waitForCondition { reveals.isRevealed(peerSeed) }
        #expect(revealed)
    }

    private static func waitForCondition(
        timeout: Duration = .seconds(3),
        condition: @escaping @MainActor () -> Bool
    ) async -> Bool {
        let deadline = ContinuousClock.now + timeout
        while ContinuousClock.now < deadline {
            if condition() { return true }
            try? await Task.sleep(for: .milliseconds(10))
        }
        return condition()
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
