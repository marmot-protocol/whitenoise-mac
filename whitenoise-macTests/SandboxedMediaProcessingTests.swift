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
        var observedChanges: [Bool] = []
        var monitor: LockdownModeMonitor? = LockdownModeMonitor(
            detect: { simulatedLockdown },
            observeAppActivation: true
        )
        let observerID = try #require(monitor).observeChanges { observedChanges.append($0) }
        #expect(monitor?.isEnabled == true)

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
            lockdownMode: try #require(monitor)
        )
        await controller.refresh(connectivityAvailable: true)
        #expect(!controller.effectivePermission.images)
        #expect(!controller.effectivePermission.videos)
        #expect(!controller.effectivePermission.audio)
        #expect(!controller.effectivePermission.files)

        // Turning Lockdown Mode off fires observer and restores automatic permission on refresh.
        simulatedLockdown = false
        #expect(monitor?.refresh() == true)
        #expect(observedChanges == [false])
        await controller.refresh(connectivityAvailable: true)
        #expect(controller.effectivePermission.images)
        #expect(controller.effectivePermission.videos)
        #expect(controller.effectivePermission.audio)
        #expect(controller.effectivePermission.files)

        // Removing the observer and releasing the monitor cleanly exercises `isolated deinit`.
        monitor?.removeObserver(observerID)
        monitor = nil
        NotificationCenter.default.post(name: NSApplication.didBecomeActiveNotification, object: nil)
        #expect(observedChanges == [false])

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
