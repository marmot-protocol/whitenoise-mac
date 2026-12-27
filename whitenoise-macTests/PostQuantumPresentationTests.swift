//
//  PostQuantumPresentationTests.swift
//  whitenoise-macTests
//
//  Unit tests for post-quantum readiness, required app component labels,
//  KeyPackage slot presentation, and chat encryption status resolution.
//

import MarmotKit
import Testing

@testable import whitenoise_mac

@Suite("PostQuantumPresentation")
struct PostQuantumPresentationTests {
    @Test func appComponentNamesAndHexFormatting() {
        #expect(PostQuantumPresentation.appComponentName(for: 0x0001) == "App Components")
        #expect(PostQuantumPresentation.appComponentName(for: 0x8010) == "Group ReInit")
        #expect(PostQuantumPresentation.appComponentName(for: 0x8011) == "Identity Proof v3 (PQ)")
        #expect(PostQuantumPresentation.appComponentName(for: 0x8014) == "Welcome Wrap Key (PQ)")
        #expect(PostQuantumPresentation.appComponentName(for: 0xf2f1) == "Legacy Identity Proof")
        #expect(PostQuantumPresentation.appComponentName(for: 0x9999) == "Unknown")
        #expect(PostQuantumPresentation.hexID(0x0001) == "0x0001")
        #expect(PostQuantumPresentation.hexID(0x8011) == "0x8011")
    }

    @Test func devicePostQuantumReadinessRequiresPublishedPqSlotAndKeyHash() {
        let publishedPqSlot = KeyPackageSlotStatusFfi(
            ciphersuite: 0x0020,
            primary: false,
            slotIdHex: "pq-slot",
            published: true,
            eventIdHex: "pq-event",
            publishedAt: 1_700_000_000,
            replacementPending: false,
            accountPqKeyHashHex: "abcd1234"
        )
        let readyStatus = DeviceSecurityStatusFfi(
            deviceGroup: nil,
            accountPqKeyHashHex: nil,
            keyPackageSlots: [publishedPqSlot]
        )
        #expect(PostQuantumPresentation.isDevicePostQuantumReady(readyStatus))

        // Ready when key hash is on the overall status even if nil on slot.
        let slotWithoutHash = KeyPackageSlotStatusFfi(
            ciphersuite: 0x0021,
            primary: false,
            slotIdHex: "pq-slot",
            published: true,
            eventIdHex: "pq-event",
            publishedAt: 1_700_000_000,
            replacementPending: false,
            accountPqKeyHashHex: nil
        )
        let readyViaStatusHash = DeviceSecurityStatusFfi(
            deviceGroup: nil,
            accountPqKeyHashHex: "deadbeef",
            keyPackageSlots: [slotWithoutHash]
        )
        #expect(PostQuantumPresentation.isDevicePostQuantumReady(readyViaStatusHash))

        // Not ready when unpublished.
        let unpublishedPqSlot = KeyPackageSlotStatusFfi(
            ciphersuite: 0x0020,
            primary: false,
            slotIdHex: "pq-slot",
            published: false,
            eventIdHex: "pq-event",
            publishedAt: nil,
            replacementPending: false,
            accountPqKeyHashHex: "abcd1234"
        )
        #expect(
            !PostQuantumPresentation.isDevicePostQuantumReady(
                DeviceSecurityStatusFfi(
                    deviceGroup: nil,
                    accountPqKeyHashHex: "abcd1234",
                    keyPackageSlots: [unpublishedPqSlot]
                )))

        // Not ready when only classical slot is published.
        let classicalSlot = KeyPackageSlotStatusFfi(
            ciphersuite: 0x0001,
            primary: true,
            slotIdHex: "classic-slot",
            published: true,
            eventIdHex: "classic-event",
            publishedAt: 1_700_000_000,
            replacementPending: false,
            accountPqKeyHashHex: "abcd1234"
        )
        #expect(
            !PostQuantumPresentation.isDevicePostQuantumReady(
                DeviceSecurityStatusFfi(
                    deviceGroup: nil,
                    accountPqKeyHashHex: "abcd1234",
                    keyPackageSlots: [classicalSlot]
                )))

        // Not ready when PQ key hash is empty on both slot and status.
        #expect(
            !PostQuantumPresentation.isDevicePostQuantumReady(
                DeviceSecurityStatusFfi(
                    deviceGroup: nil,
                    accountPqKeyHashHex: "   ",
                    keyPackageSlots: [slotWithoutHash]
                )))
    }

    @Test func chatEncryptionStatusResolution() {
        let pqMls = Self.makeMlsState(requiredAppComponents: [0x0001], encryptionStatus: .postQuantum)
        #expect(
            PostQuantumPresentation.ChatEncryptionStatus.resolve(
                mlsState: pqMls, reinitialized: false, successorStatus: nil)
                == .postQuantum(upgraded: false))
        #expect(
            PostQuantumPresentation.ChatEncryptionStatus.postQuantum(upgraded: false).symbolName
                == "lock.circle.fill")

        let upgradedPqMls = Self.makeMlsState(
            requiredAppComponents: [0x0001, 0x8010, 0x8011], encryptionStatus: .postQuantum)
        #expect(
            PostQuantumPresentation.ChatEncryptionStatus.resolve(
                mlsState: upgradedPqMls, reinitialized: false, successorStatus: nil)
                == .postQuantum(upgraded: true))
        #expect(
            PostQuantumPresentation.ChatEncryptionStatus.postQuantum(upgraded: true).symbolName
                == "lock.circle.fill")

        let unavailableMls = Self.makeMlsState(
            requiredAppComponents: [0x0001, 0x8009], encryptionStatus: .unavailable)
        #expect(
            PostQuantumPresentation.ChatEncryptionStatus.resolve(
                mlsState: unavailableMls, reinitialized: true, successorStatus: .awaiting)
                == .upgrading)
        #expect(
            PostQuantumPresentation.ChatEncryptionStatus.resolve(
                mlsState: unavailableMls, reinitialized: false, successorStatus: nil)
                == nil)

        let standardMls = Self.makeMlsState(requiredAppComponents: [0x0001, 0x8009], encryptionStatus: .classical)
        #expect(
            PostQuantumPresentation.ChatEncryptionStatus.resolve(
                mlsState: standardMls, reinitialized: true, successorStatus: .awaiting)
                == .upgrading)

        #expect(
            PostQuantumPresentation.ChatEncryptionStatus.resolve(
                mlsState: standardMls, reinitialized: false, successorStatus: nil)
                == .standard)
        #expect(PostQuantumPresentation.ChatEncryptionStatus.standard.symbolName == "lock.circle.dotted")

        #expect(
            PostQuantumPresentation.ChatEncryptionStatus.resolve(
                mlsState: nil, reinitialized: false, successorStatus: nil)
                == nil)
        #expect(
            PostQuantumPresentation.ChatEncryptionStatus.resolve(
                mlsState: nil, reinitialized: true, successorStatus: .awaiting)
                == .upgrading)

        let removedGroup = AppGroupRecordFfi(
            groupIdHex: String(repeating: "b", count: 64),
            endpoint: "wss://relay.example.com",
            name: "Removed Group",
            description: "",
            admins: [],
            relays: ["wss://relay.example.com"],
            nostrGroupIdHex: String(repeating: "b", count: 64),
            avatarUrl: nil,
            avatarDim: nil,
            avatarThumbhash: nil,
            imageHashHex: nil,
            encryptedMedia: AppGroupEncryptedMediaComponentFfi(
                componentId: 0x8004,
                component: "encrypted_media",
                required: false,
                mediaFormat: "mip04",
                allowedLocatorKinds: [],
                defaultBlobEndpoints: []
            ),
            disappearingMessageSecs: 0,
            archived: false,
            pendingConfirmation: false,
            selfMembership: .removed,
            welcomerAccountIdHex: nil,
            viaWelcomeMessageIdHex: nil
        )
        let removedDetails = GroupDetailsFfi(group: removedGroup, members: [])
        #expect(removedDetails.mlsState.encryptionStatus == .unavailable)
        #expect(
            PostQuantumPresentation.ChatEncryptionStatus.resolve(
                mlsState: removedDetails.mlsState, reinitialized: false, successorStatus: nil)
                == nil)
    }

    @MainActor
    @Test func keyPackageViewModelOrdersPqSlotsFirstExcludesActiveFromOtherAndClassifies() async {
        let runtime = FakeMarmotRuntime(accounts: [])
        let classicalSlot = KeyPackageSlotStatusFfi(
            ciphersuite: 0x0001,
            primary: true,
            slotIdHex: "slot-classic",
            published: true,
            eventIdHex: "event-classic",
            publishedAt: 1_700_000_000,
            replacementPending: false,
            accountPqKeyHashHex: nil
        )
        let pqSlot = KeyPackageSlotStatusFfi(
            ciphersuite: 0x0020,
            primary: false,
            slotIdHex: "slot-pq",
            published: true,
            eventIdHex: "event-pq",
            publishedAt: 1_700_000_100,
            replacementPending: false,
            accountPqKeyHashHex: "pqhash"
        )
        runtime.deviceSecurityStatusByAccountRef["account-1"] = DeviceSecurityStatusFfi(
            deviceGroup: nil,
            accountPqKeyHashHex: "pqhash",
            keyPackageSlots: [classicalSlot, pqSlot]
        )
        runtime.keyPackages = [
            AccountKeyPackageFfi(
                accountRef: "account-1",
                accountIdHex: "acct",
                keyPackageId: "slot-classic",
                keyPackageRefHex: "ref-classic",
                eventIdHex: "event-classic",
                publishedAt: 1_700_000_000,
                keyPackageBytes: 600,
                sourceRelays: ["wss://relay.example.com"],
                local: true,
                relay: true
            ),
            AccountKeyPackageFfi(
                accountRef: "account-1",
                accountIdHex: "acct",
                keyPackageId: "slot-pq",
                keyPackageRefHex: "ref-pq",
                eventIdHex: "event-pq",
                publishedAt: 1_700_000_100,
                keyPackageBytes: 5_200,
                sourceRelays: ["wss://relay.example.com"],
                local: true,
                relay: true
            ),
            AccountKeyPackageFfi(
                accountRef: "account-1",
                accountIdHex: "acct",
                keyPackageId: "other-device-slot",
                keyPackageRefHex: "ref-other",
                eventIdHex: "event-other",
                publishedAt: 1_700_000_200,
                keyPackageBytes: 4_500,
                sourceRelays: ["wss://relay.example.com"],
                local: false,
                relay: true
            ),
        ]

        let model = KeyPackageSettingsViewModel(accountRef: "account-1", runtime: runtime)
        await model.loadLocalInventory()

        #expect(model.activeSlots.map(\.ciphersuite) == [0x0020, 0x0001])
        #expect(model.otherRelayInventory.map(\.record.eventIdHex) == ["event-other"])
        #expect(model.isPostQuantum(eventIdHex: "event-pq", keyPackageId: "slot-pq", keyPackageBytes: 100))
        #expect(!model.isPostQuantum(eventIdHex: "event-classic", keyPackageId: "slot-classic", keyPackageBytes: 9_000))
        #expect(
            model.isPostQuantum(eventIdHex: "event-other", keyPackageId: "other-device-slot", keyPackageBytes: 4_500))
        #expect(
            !model.isPostQuantum(eventIdHex: "event-unknown", keyPackageId: "unknown-slot", keyPackageBytes: 1_024))
    }

    @MainActor
    @Test func matchingInventoryEntryDoesNotAttachOlderEventMetadataWhenSameDTagHasNewEventId() async {
        let runtime = FakeMarmotRuntime(accounts: [])
        let rotatedSlot = KeyPackageSlotStatusFfi(
            ciphersuite: 0x0020,
            primary: false,
            slotIdHex: "shared-d-tag",
            published: true,
            eventIdHex: "new-event-id",
            publishedAt: 1_700_000_500,
            replacementPending: false,
            accountPqKeyHashHex: "pqhash"
        )
        let unattributedSlot = KeyPackageSlotStatusFfi(
            ciphersuite: 0x0001,
            primary: true,
            slotIdHex: "shared-d-tag",
            published: false,
            eventIdHex: nil,
            publishedAt: nil,
            replacementPending: false,
            accountPqKeyHashHex: nil
        )
        runtime.deviceSecurityStatusByAccountRef["account-1"] = DeviceSecurityStatusFfi(
            deviceGroup: nil,
            accountPqKeyHashHex: "pqhash",
            keyPackageSlots: [rotatedSlot]
        )
        runtime.keyPackages = [
            AccountKeyPackageFfi(
                accountRef: "account-1",
                accountIdHex: "acct",
                keyPackageId: "shared-d-tag",
                keyPackageRefHex: "ref-old",
                eventIdHex: "old-event-id",
                publishedAt: 1_700_000_100,
                keyPackageBytes: 5_200,
                sourceRelays: ["wss://old-relay.example.com"],
                local: false,
                relay: true
            )
        ]

        let model = KeyPackageSettingsViewModel(accountRef: "account-1", runtime: runtime)
        await model.loadLocalInventory()

        // Must NOT cross-match old-event-id's metadata onto new-event-id just because d-tag matches.
        #expect(model.matchingInventoryEntry(for: rotatedSlot) == nil)
        // When the slot has no eventIdHex, falling back to d-tag is allowed.
        #expect(model.matchingInventoryEntry(for: unattributedSlot)?.record.eventIdHex == "old-event-id")
    }

    private static func makeMlsState(
        requiredAppComponents: [UInt16],
        encryptionStatus: GroupEncryptionStatusFfi = .classical
    ) -> AppGroupMlsStateFfi {
        AppGroupMlsStateFfi(
            groupIdHex: String(repeating: "a", count: 64),
            protocolProfile: .current,
            lifecycleState: .stable,
            epoch: 3,
            memberCount: 2,
            unrecoverable: false,
            requiredAppComponents: requiredAppComponents,
            disbandingEnabled: false,
            disbanding: false,
            disbandingBlockers: [],
            disbandRequest: nil,
            encryptionStatus: encryptionStatus
        )
    }
}
