//
//  WorkspaceTestSupport.swift
//  whitenoise-macTests
//
//  Helpers the split suites reach for through `Self.` — settling detached send and upload
//  tasks, waiting on real async work, and building image bytes. They were `private static`
//  members of the one big suite; a protocol extension keeps every call site exactly as it
//  was written (`Self.settleOutgoingSends(state)`) while letting each suite conform.
//
//  Not free functions: several of these names are also file-private helpers in other test
//  files, and a module-scope twin of one of those is a redeclaration error.
//

import AppKit
import Combine
import CryptoKit
import Darwin
import Foundation
import ImageIO
import MarmotKit
import Observation
import SwiftUI
import Testing
import UniformTypeIdentifiers
import UserNotifications

@testable import whitenoise_mac

enum ImageFixtureError: Error {
    case failedToCreateContext
    case failedToCreateImage
    case failedToCreateDestination
    case failedToFinalize
}

protocol WorkspaceTestSupport {}

extension WorkspaceTestSupport {
    /// Send never waits: it hands the message over and returns. Anything asserting on the runtime, the
    /// transcript, or the disk cache therefore has to let the sends finish. A failed message stays in
    /// its chat, which counts as finished.
    ///
    /// Awaits the tasks themselves rather than yield-polling: a send does real async work (a
    /// disk-cache store, and the Keychain read behind it) that no number of cooperative yields will
    /// advance.
    @MainActor
    static func settleOutgoingSends(_ state: WorkspaceState) async {
        for attempt in state.outgoingMessages.attempts.values {
            await attempt.value
        }
    }

    /// Real-time counterpart of `yieldUntil`, for conditions a detached task only reaches after
    /// actual async work rather than after a cooperative hop.
    @MainActor
    static func waitUntil(timeout: Duration = .seconds(10), _ condition: () -> Bool) async {
        let deadline = ContinuousClock.now + timeout
        while !condition() && ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(2))
        }
    }

    /// Yields until `condition` holds or `yields` cooperative hops pass.
    @MainActor
    static func yieldUntil(yields: Int = 1_000, _ condition: () -> Bool) async {
        for _ in 0..<yields where !condition() {
            await Task.yield()
        }
    }

    static func testPNGData(width: Int, height: Int) throws -> Data {
        let bytesPerPixel = 4
        let bytesPerRow = width * bytesPerPixel
        var pixels = [UInt8](repeating: 0xFF, count: height * bytesPerRow)

        return try pixels.withUnsafeMutableBytes { buffer in
            guard
                let context = CGContext(
                    data: buffer.baseAddress,
                    width: width,
                    height: height,
                    bitsPerComponent: 8,
                    bytesPerRow: bytesPerRow,
                    space: CGColorSpaceCreateDeviceRGB(),
                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
                )
            else {
                throw ImageFixtureError.failedToCreateContext
            }
            guard let image = context.makeImage() else {
                throw ImageFixtureError.failedToCreateImage
            }

            let data = NSMutableData()
            guard
                let destination = CGImageDestinationCreateWithData(
                    data,
                    UTType.png.identifier as CFString,
                    1,
                    nil
                )
            else {
                throw ImageFixtureError.failedToCreateDestination
            }
            CGImageDestinationAddImage(destination, image, nil)
            guard CGImageDestinationFinalize(destination) else {
                throw ImageFixtureError.failedToFinalize
            }
            return data as Data
        }
    }

    /// Puts `state` into an in-progress voice-recording state (mic "hot", metering task running,
    /// plaintext temp file on disk) without needing real mic hardware, mirroring what
    /// `startVoiceRecording()` sets up. Returns the temp file URL so tests can assert the
    /// recording was torn down and the plaintext audio purged. See #311.
    @MainActor
    func armInProgressVoiceRecording(on state: WorkspaceState) throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("whitenoise-recording-teardown-\(UUID().uuidString).m4a")
        try Data("plaintext audio".utf8).write(to: url)

        state.voiceRecordingURL = url
        state.isRecordingVoiceMessage = true
        state.voiceRecordingSamples = [0.4, 0.6]
        state.voiceRecordingDurationSeconds = 1.5
        state.startVoiceRecordingMetering()
        #expect(state.voiceRecordingMeterTask != nil)
        return url
    }
}

extension WorkspaceState {
    /// Applies the chat list MDK would make of these rows, given what the test's fake runtime has installed.
    @MainActor
    func applyChatRows(_ rows: [ChatListRowFfi], account: AccountItem) async {
        let runtime = client as? FakeMarmotRuntime ?? FakeMarmotRuntime(accounts: [])
        await applyPresentedChatListSnapshot(
            runtime.makePresentedChatListSnapshot(rows: rows, includeArchived: true), account: account)
    }

    /// Puts `chat` among the account's chats, in place of the one with its id.
    @MainActor
    func setChat(_ chat: ChatItem, forAccountId accountId: String) {
        let others = (chatsByAccount[accountId] ?? []).filter { $0.id != chat.id }
        setChats(sortedActiveChatItems(others + [chat], forAccountId: accountId), forAccountId: accountId)
    }

    /// Settles every queued relay profile refresh, including a drain already in flight, by
    /// awaiting the drain task the workspace keeps — never by starting a second drain, which would
    /// race the live one: that pass may already have popped the ids under test and still be
    /// suspended in `refreshProfile`, so a fresh drain finds an empty queue and returns early.
    /// A finished drain re-arms itself when ids arrived late, so loop until none is left.
    func settlePeerProfileRefreshQueue() async {
        while let task = peerProfileRefreshTask {
            await task.value
        }
    }
}
