//
//  PostQuantumPresentation.swift
//  whitenoise-mac
//
//  Presentation helpers for post-quantum readiness, MLS ciphersuites,
//  required app components, and chat encryption status.
//

import Foundation
import MarmotKit

nonisolated enum PostQuantumPresentation {
    /// Fallback byte threshold for classifying historical/other-device KeyPackage events
    /// when no local slot ciphersuite is available.
    static let keyPackageByteThreshold: UInt64 = 4_096

    /// Required app component ID for Identity Proof v3 (PQ).
    static let pqIdentityProofComponentID: UInt16 = 0x8011

    /// Required app component ID for Group ReInit.
    static let groupReInitComponentID: UInt16 = 0x8010

    /// Translates an MLS required app component ID to a readable shorthand name.
    static func appComponentName(for id: UInt16) -> String {
        switch id {
        case 0x0001: "App Components"
        case 0x0002: "Safe AAD"
        case 0x8001: "Group Profile"
        case 0x8002: "Blossom Image"
        case 0x8003: "Admin Policy"
        case 0x8004: "Nostr Routing"
        case 0x8005: "Message Retention"
        case 0x8006: "Agent Text Stream (QUIC)"
        case 0x8007: "Group Avatar URL"
        case 0x8008: "Encrypted Media v1"
        case 0x8009: "Identity Proof v2"
        case 0x800b: "Encrypted Media v2"
        case 0x800c: "Group Lifecycle"
        case 0x800d: "Account Devices"
        case 0x800e: "Device Roster"
        case 0x800f: "Device Tag"
        case 0x8010: "Group ReInit"
        case 0x8011: "Identity Proof v3 (PQ)"
        case 0x8013: "Leaf Instance"
        case 0x8014: "Welcome Wrap Key (PQ)"
        case 0xf2e1: "Ratchet Tree Reference"
        case 0xf2e3: "Push Notifications v2"
        case 0xf2f1: "Legacy Identity Proof"
        default: "Unknown"
        }
    }

    static func hexID(_ id: UInt16) -> String {
        String(format: "0x%04x", id)
    }

    static func isPostQuantumCiphersuite(_ ciphersuite: UInt16) -> Bool {
        switch ciphersuite {
        case 0x0020, 0x0021, 0x0022:
            true
        default:
            false
        }
    }

    static func ciphersuiteSummary(_ ciphersuite: UInt16) -> String {
        switch ciphersuite {
        case 0x0001: "0x0001 · X25519 + Ed25519"
        case 0x0020: "0x0020 · X-Wing + ML-DSA-44"
        case 0x0021: "0x0021 · X-Wing + ML-DSA-65"
        case 0x0022: "0x0022 · X-Wing + ML-DSA-87"
        default: hexID(ciphersuite)
        }
    }

    /// True when at least one post-quantum KeyPackage slot is published and carries
    /// a non-empty account PQ key hash (on the slot or the overall device status).
    static func isDevicePostQuantumReady(_ status: DeviceSecurityStatusFfi) -> Bool {
        let statusPqKey = status.accountPqKeyHashHex?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return status.keyPackageSlots.contains { slot in
            guard isPostQuantumCiphersuite(slot.ciphersuite), slot.published else { return false }
            let slotPqKey = slot.accountPqKeyHashHex?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return !slotPqKey.isEmpty || !statusPqKey.isEmpty
        }
    }

    nonisolated enum ChatEncryptionStatus: Equatable, Sendable {
        case postQuantum(upgraded: Bool)
        case upgrading
        case standard

        static func resolve(
            mlsState: AppGroupMlsStateFfi?,
            reinitialized: Bool,
            successorStatus: ReInitSuccessorStatusFfi?
        ) -> ChatEncryptionStatus? {
            if let mlsState {
                switch mlsState.encryptionStatus {
                case .postQuantum:
                    let upgraded = mlsState.requiredAppComponents.contains(
                        PostQuantumPresentation.groupReInitComponentID)
                    return .postQuantum(upgraded: upgraded)
                case .classical:
                    if reinitialized && successorStatus == .awaiting {
                        return .upgrading
                    }
                    return .standard
                case .unavailable:
                    if reinitialized && successorStatus == .awaiting {
                        return .upgrading
                    }
                    return nil
                }
            }
            if reinitialized && successorStatus == .awaiting {
                return .upgrading
            }
            return nil
        }

        var symbolName: String {
            switch self {
            case .postQuantum: "lock.circle.fill"
            case .upgrading: "arrow.triangle.2.circlepath"
            case .standard: "lock.circle.dotted"
            }
        }
    }
}
