// coverage:ignore-file
//
//  DebugFixtures+Onboarding.swift
//
//  Made-up keys, signers and a photo for signing in and signing up.
//

#if DEBUG
    import AppKit
    import Foundation
    import MarmotKit

    nonisolated extension DebugFixtures {
        static let privateKey = "nsec1faketestkeyfaketestkeyfaketestkeyfaketestkeyfaketest"
        static let publicKey = "npub1faketestkeyfaketestkeyfaketestkeyfaketestkeyfaketest"
        static let signerLink =
            "bunker://\(String(repeating: "5e", count: 32))?relay=wss%3A%2F%2Frelay.example.com&secret=token"
        static let invalidSignerLink = "bunker://5e5e?relay=wss%3A%2F%2Frelay.example.com"

        // MARK: - Remote signer

        /// A signer that connects after a moment, as one that is online does.
        static func signer(answersAfter delay: Duration) -> FakeNip46SessionHandle {
            let handle = FakeNip46SessionHandle(connectedPublicKeyHex: accountIdHex)
            handle.onConnect = { _ in
                try await Task.sleep(for: delay)
                return accountIdHex
            }
            return handle
        }

        /// A signer that wants the connection approved in the browser first.
        static func signerWantingApproval() -> FakeNip46SessionHandle {
            let handle = FakeNip46SessionHandle(connectedPublicKeyHex: accountIdHex)
            handle.onConnect = { handle in
                handle.currentStatus = approvalStatus
                while handle.completedAuthRequestIds.isEmpty {
                    if !handle.cancelledRequestIds.isEmpty { throw Nip46ErrorFfi.Rejected }
                    try await Task.sleep(for: .milliseconds(200))
                }
                try await Task.sleep(for: .seconds(1.5))
                return accountIdHex
            }
            return handle
        }

        static let approvalStatus = Nip46StatusFfi(
            state: .approval,
            lastError: nil,
            authUrl: "https://signer.example.com/approve",
            requestId: "debug-request",
            generation: 7
        )

        static func failingSigner(_ error: Nip46ErrorFfi) -> FakeNip46SessionHandle {
            let handle = FakeNip46SessionHandle(connectedPublicKeyHex: accountIdHex)
            handle.onConnect = { _ in
                try await Task.sleep(for: .milliseconds(600))
                throw error
            }
            return handle
        }

        /// A plain square photo, so the sign-up picture can be shown without choosing a file.
        @MainActor
        static func photo() -> SignUpProfileImage? {
            let side = 256
            guard
                let bitmap = NSBitmapImageRep(
                    bitmapDataPlanes: nil, pixelsWide: side, pixelsHigh: side, bitsPerSample: 8, samplesPerPixel: 4,
                    hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0),
                let context = NSGraphicsContext(bitmapImageRep: bitmap)
            else { return nil }
            let bounds = NSRect(x: 0, y: 0, width: side, height: side)
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = context
            NSGradient(starting: .systemOrange, ending: .systemPurple)?.draw(in: bounds, angle: 60)
            NSGraphicsContext.restoreGraphicsState()
            guard let data = bitmap.representation(using: .png, properties: [:]) else { return nil }
            return SignUpProfileImage(
                attachment: PendingMediaAttachment(
                    fileName: "photo.png", mediaType: "image/png", data: data, dim: "\(side)x\(side)"))
        }
    }
#endif
