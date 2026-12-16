//
//  AttachmentRejectionTests.swift
//  whitenoise-macTests
//
//  A multi-file selection stages what it can and names every file it could not, each with its
//  own reason and, for size, the limit it broke.
//

import Foundation
import MarmotKit
import Testing

@testable import whitenoise_mac

struct AttachmentRejectionTests: WorkspaceTestSupport {
    @MainActor
    private static func bootstrappedState() async -> (WorkspaceState, FakeMarmotRuntime) {
        let account = AccountSummaryFfi(
            label: "Desktop Account",
            accountIdHex: "abcdef1234567890abcdef1234567890abcdef1234567890abcdef1234567890",
            localSigning: true,
            externalSigning: false,
            signedOut: false,
            running: true,
            unlinked: false
        )
        let runtime = FakeMarmotRuntime(accounts: [account])
        runtime.installDirectGroup(
            directGroup(),
            selfAccountIdHex: account.accountIdHex,
            otherAccountIdHex: "alice1234567890alice1234567890alice1234567890alice1234567890",
            otherDisplayName: "Alice",
            otherProfile: UserProfileMetadataFfi(
                name: "alice", displayName: "Alice", about: nil, picture: nil, nip05: nil, lud16: nil
            )
        )
        let state = WorkspaceState(clientFactory: { runtime })
        await state.bootstrap()
        return (state, runtime)
    }

    private static func temporaryDirectory() throws -> URL {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory
    }

    /// A file whose reported size is past the cap without writing 50 MB to disk.
    private static func sparseFile(at url: URL, byteCount: Int) throws {
        FileManager.default.createFile(atPath: url.path, contents: nil)
        let handle = try FileHandle(forWritingTo: url)
        defer { try? handle.close() }
        try handle.truncate(atOffset: UInt64(byteCount))
    }

    @MainActor
    @Test func mixedSelectionKeepsValidFilesAndNamesEachRejectedOne() async throws {
        let (state, runtime) = await Self.bootstrappedState()
        let directory = try Self.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }

        let notes = directory.appendingPathComponent("notes.txt")
        try Data("hello".utf8).write(to: notes)
        let huge = directory.appendingPathComponent("holiday-video.mov")
        try Self.sparseFile(at: huge, byteCount: OutgoingMediaDraftProcessor.maxAttachmentBytes + 1)
        let photo = directory.appendingPathComponent("photo.png")
        try Self.testPNGData(width: 20, height: 20).write(to: photo)
        let broken = directory.appendingPathComponent("broken.png")
        try Data("not an image".utf8).write(to: broken)

        let rejections = await state.addMediaAttachments(from: [notes, huge, photo, broken]).rejections

        #expect(state.pendingMediaAttachments.count == 2)
        #expect(state.pendingMediaAttachments.first?.fileName == "notes.txt")
        #expect(
            rejections == [
                AttachmentRejection(
                    fileURL: huge,
                    reason: .tooLarge(limitBytes: OutgoingMediaDraftProcessor.maxAttachmentBytes)
                ),
                AttachmentRejection(fileURL: broken, reason: .unreadableImage),
            ])
        // Failures are the notice's to show; they no longer collapse into the global error.
        #expect(state.lastError == nil)
        #expect(runtime.uploadMediaCallCount == 0)
    }

    @MainActor
    @Test func selectionPastTheCapNamesEveryFileThatGotNoSlot() async throws {
        let (state, _) = await Self.bootstrappedState()
        let directory = try Self.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }

        let max = OutgoingMediaDraftProcessor.maxAttachmentCount
        let urls = try (0..<(max + 2)).map { index in
            let url = directory.appendingPathComponent("file-\(index).txt")
            try Data("file \(index)".utf8).write(to: url)
            return url
        }

        let rejections = await state.addMediaAttachments(from: urls).rejections

        #expect(state.pendingMediaAttachments.count == max)
        let capped = AttachmentRejection.Reason.attachmentLimitReached(maxCount: max)
        #expect(
            rejections == [
                AttachmentRejection(fileURL: urls[max], reason: capped),
                AttachmentRejection(fileURL: urls[max + 1], reason: capped),
            ])
    }

    @MainActor
    @Test func fullComposerNamesEveryPickedFileAndStagesNone() async throws {
        let (state, _) = await Self.bootstrappedState()
        let directory = try Self.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }

        let max = OutgoingMediaDraftProcessor.maxAttachmentCount
        let filling = try (0..<max).map { index in
            let url = directory.appendingPathComponent("file-\(index).txt")
            try Data("file \(index)".utf8).write(to: url)
            return url
        }
        #expect(await state.addMediaAttachments(from: filling).rejections.isEmpty)
        #expect(state.pendingMediaAttachments.count == max)

        let extra = directory.appendingPathComponent("extra.txt")
        try Data("extra".utf8).write(to: extra)
        let another = directory.appendingPathComponent("another.txt")
        try Data("another".utf8).write(to: another)
        let capped = AttachmentRejection.Reason.attachmentLimitReached(maxCount: max)

        let fileRejections = await state.addMediaAttachments(from: [extra, another]).rejections
        let pasteRejections = await state.addPastedMediaAttachments([
            OutgoingMediaPasteboardAttachment(payload: .fileURL(extra)),
            OutgoingMediaPasteboardAttachment(
                payload: .imageData(try Self.testPNGData(width: 4, height: 4), typeIdentifier: nil)),
        ]).rejections

        #expect(
            fileRejections == [
                AttachmentRejection(fileURL: extra, reason: capped),
                AttachmentRejection(fileURL: another, reason: capped),
            ])
        // A pasted file is the same file as a picked one; pasted bytes are nobody in particular.
        #expect(
            pasteRejections == [
                AttachmentRejection(fileURL: extra, reason: capped),
                AttachmentRejection(source: .pastedImage, reason: capped),
            ])
        #expect(state.pendingMediaAttachments.count == max)
        // The notice names them; the global warning would only say the same thing again.
        #expect(state.lastError == nil)
    }

    @MainActor
    @Test func failedPreparationHandsItsSlotToTheNextPickedFile() async throws {
        let (state, _) = await Self.bootstrappedState()
        let directory = try Self.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }

        let max = OutgoingMediaDraftProcessor.maxAttachmentCount
        let filling = try (0..<(max - 1)).map { index in
            let url = directory.appendingPathComponent("file-\(index).txt")
            try Data("file \(index)".utf8).write(to: url)
            return url
        }
        #expect(await state.addMediaAttachments(from: filling).rejections.isEmpty)

        let broken = directory.appendingPathComponent("broken.png")
        try Data("not an image".utf8).write(to: broken)
        let notes = directory.appendingPathComponent("notes.txt")
        try Data("notes".utf8).write(to: notes)
        let later = directory.appendingPathComponent("later.txt")
        try Data("later".utf8).write(to: later)

        let rejections = await state.addMediaAttachments(from: [broken, notes, later]).rejections

        #expect(state.pendingMediaAttachments.count == max)
        #expect(state.pendingMediaAttachments.last?.fileName == "notes.txt")
        #expect(
            rejections == [
                AttachmentRejection(fileURL: broken, reason: .unreadableImage),
                AttachmentRejection(fileURL: later, reason: .attachmentLimitReached(maxCount: max)),
            ])
    }

    @MainActor
    @Test func capReachedWhilePreparingIsReportedOnlyInTheNotice() async throws {
        let (state, _) = await Self.bootstrappedState()
        let draftKey = try #require(state.selectedComposerDraftKey)
        let directory = try Self.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }

        let late = directory.appendingPathComponent("late.txt")
        try Data("late".utf8).write(to: late)

        let staging = Task { await state.addMediaAttachments(from: [late]) }
        // The batch passes the gate with every slot open and suspends in preparation; the
        // composer fills before it gets back to the main actor to stage.
        await Task.yield()
        for index in 0..<OutgoingMediaDraftProcessor.maxAttachmentCount {
            state.appendPendingMediaAttachment(
                PendingMediaAttachment(
                    fileName: "filler-\(index).txt",
                    mediaType: "text/plain",
                    data: Data("filler \(index)".utf8),
                    dim: nil
                ),
                for: draftKey
            )
        }
        let rejections = await staging.value.rejections

        #expect(
            rejections == [
                AttachmentRejection(
                    fileURL: late,
                    reason: .attachmentLimitReached(maxCount: OutgoingMediaDraftProcessor.maxAttachmentCount)
                )
            ])
        #expect(!state.pendingMediaAttachments.contains { $0.fileName == "late.txt" })
        #expect(state.lastError == nil)
    }

    @MainActor
    @Test func batchThatOnlyFailedNamesNothingAfterAChatSwitch() async throws {
        let (state, _) = await Self.bootstrappedState()
        let directory = try Self.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }

        let broken = try ["broken-1.png", "broken-2.png"].map { name in
            let url = directory.appendingPathComponent(name)
            try Data("not an image".utf8).write(to: url)
            return url
        }

        let staging = Task { await state.addMediaAttachments(from: broken) }
        // The batch suspends in preparation for the chat it started in; by the time its failures
        // come back the user is somewhere else, and they belong to a composer no longer on screen.
        await Task.yield()
        state.selection = .settings(.profile)

        #expect(await staging.value == .empty)
    }

    @Test func tooLargeReasonStatesTheLimit() {
        let english = Locale(identifier: "en")
        let rejection = AttachmentRejection(
            source: .file(name: "holiday-video.mov"),
            reason: .tooLarge(limitBytes: OutgoingMediaDraftProcessor.maxAttachmentBytes)
        )

        let limit = AttachmentRejection.formattedLimit(OutgoingMediaDraftProcessor.maxAttachmentBytes, locale: english)
        #expect(limit == "512 MB")
        #expect(rejection.displayName(locale: english) == "holiday-video.mov")
        #expect(
            rejection.reasonDescription(locale: english)
                == String(
                    format: L10n.string("That attachment is too large to send. The limit is %@.", locale: english),
                    limit
                ))
        #expect(rejection.reasonDescription(locale: english).contains(limit))
    }

    @Test func processorFailuresMapToTheirReasons() {
        typealias Failure = OutgoingMediaDraftProcessor.Failure
        #expect(
            AttachmentRejection.Reason(Failure.attachmentTooLarge(1))
                == .tooLarge(limitBytes: OutgoingMediaDraftProcessor.maxAttachmentBytes))
        #expect(
            AttachmentRejection.Reason(
                Failure.attachmentTooLarge(1, limit: OutgoingMediaDraftProcessor.maxImageAttachmentBytes))
                == .tooLarge(limitBytes: OutgoingMediaDraftProcessor.maxImageAttachmentBytes))
        #expect(AttachmentRejection.Reason(Failure.unsupportedAttachment) == .unsupportedType)
        #expect(AttachmentRejection.Reason(Failure.unsupportedImage) == .unreadableImage)
        #expect(AttachmentRejection.Reason(Failure.encodingFailed) == .preparationFailed)
        let ioError = CocoaError(.fileReadNoPermission)
        #expect(AttachmentRejection.Reason(ioError) == .other(ioError.localizedDescription))
    }

    /// A refused file's tile draws the glyph a staged file of the same kind would, read from the
    /// name alone because its bytes were never taken.
    @Test func rejectedTilesTakeTheirGlyphFromTheFileName() {
        func kind(_ source: AttachmentRejection.Source) -> MessageMediaKind {
            AttachmentRejection(source: source, reason: .unsupportedType).mediaKind
        }
        #expect(kind(.file(name: "holiday-video.mov")) == .video)
        #expect(kind(.file(name: "photo.jpg")) == .image)
        #expect(kind(.file(name: "memo.m4a")) == .audio)
        #expect(kind(.file(name: "installer.exe")) == .file)
        #expect(kind(.file(name: "no-extension")) == .file)
        #expect(kind(.pastedImage) == .image)
    }

    /// Dismissing one failed tile leaves its neighbors, in order.
    @Test func dismissingOneRejectionKeepsTheOthers() {
        var rejections = ComposerAttachmentRejections(
            chatId: "chat",
            rejections: [
                AttachmentRejection(source: .file(name: "a.exe"), reason: .unsupportedType),
                AttachmentRejection(source: .file(name: "b.exe"), reason: .unsupportedType),
                AttachmentRejection(source: .file(name: "c.exe"), reason: .unsupportedType),
            ]
        )
        rejections.remove(rejections.items[1].id)
        #expect(rejections.items.map(\.rejection.source) == [.file(name: "a.exe"), .file(name: "c.exe")])
    }

    /// Files left out at the attachment cap are not failures: they leave the red tiles for the one
    /// limit note, and dismissing that note forgets them without touching the failed tiles.
    @Test func filesOverTheCapAreReportedApartFromFailedOnes() {
        let broken = AttachmentRejection(source: .file(name: "a.exe"), reason: .unsupportedType)
        let extra = AttachmentRejection(source: .file(name: "b.jpg"), reason: .perMessageLimitReached)
        let another = AttachmentRejection(source: .pastedImage, reason: .perMessageLimitReached)
        var rejections = ComposerAttachmentRejections(chatId: "chat", rejections: [extra, broken, another])

        #expect(!broken.isOverAttachmentLimit)
        #expect(extra.isOverAttachmentLimit)
        #expect(rejections.failedItems.map(\.rejection) == [broken])
        #expect(rejections.overLimitItems.map(\.rejection) == [extra, another])

        rejections.removeOverLimitItems()
        #expect(rejections.items.map(\.rejection) == [broken])
        #expect(rejections.overLimitItems.isEmpty)
    }

    /// The limit note counts the files it stands for, in the singular for one.
    @Test func limitNoteCountsTheFilesLeftOut() {
        let english = Locale(identifier: "en")
        #expect(L10n.plural("%lld files weren’t attached", Int64(1), locale: english) == "1 file wasn’t attached")
        #expect(L10n.plural("%lld files weren’t attached", Int64(3), locale: english) == "3 files weren’t attached")
    }

    /// A later batch adds its refusals after the ones already shown for the chat, keeping their
    /// ids, and a batch that refused nothing changes nothing.
    @Test func mergingAccumulatesRefusalsForTheSameChat() throws {
        let first = AttachmentRejection(source: .file(name: "a.exe"), reason: .unsupportedType)
        let second = AttachmentRejection(source: .file(name: "b.exe"), reason: .unsupportedType)
        let shown = try #require(
            ComposerAttachmentRejections.merging(.init(rejections: [first]), forChat: "chat", into: nil))
        let firstID = try #require(shown.items.first?.id)

        #expect(ComposerAttachmentRejections.merging(.init(rejections: []), forChat: "chat", into: shown) == shown)
        #expect(ComposerAttachmentRejections.merging(.init(rejections: []), forChat: "chat", into: nil) == nil)

        let merged = try #require(
            ComposerAttachmentRejections.merging(.init(rejections: [second]), forChat: "chat", into: shown))
        #expect(merged.chatId == "chat")
        #expect(merged.items.map(\.rejection) == [first, second])
        #expect(merged.items.first?.id == firstID)
    }

    /// Refusing the same file for the same reason again keeps the one tile it already has.
    @Test func mergingDoesNotDuplicateARefusalAlreadyShown() throws {
        let refused = AttachmentRejection(fileURL: URL(fileURLWithPath: "/x/a.exe"), reason: .unsupportedType)
        let shown = try #require(
            ComposerAttachmentRejections.merging(.init(rejections: [refused]), forChat: "chat", into: nil))
        #expect(
            ComposerAttachmentRejections.merging(.init(rejections: [refused]), forChat: "chat", into: shown) == shown)
    }

    /// Two files that share only a name are two refusals; the tile names them alike, but they
    /// are different files the user has to deal with separately.
    @Test func filesThatOnlyShareANameKeepATileEach() throws {
        let one = AttachmentRejection(fileURL: URL(fileURLWithPath: "/one/report.pdf"), reason: .perMessageLimitReached)
        let two = AttachmentRejection(fileURL: URL(fileURLWithPath: "/two/report.pdf"), reason: .perMessageLimitReached)

        let shown = try #require(
            ComposerAttachmentRejections.merging(.init(rejections: [one]), forChat: "chat", into: nil))
        let merged = try #require(
            ComposerAttachmentRejections.merging(.init(rejections: [two]), forChat: "chat", into: shown))
        #expect(merged.items.map(\.rejection) == [one, two])

        // One batch carrying both gives what two batches did.
        let together = try #require(
            ComposerAttachmentRejections.merging(.init(rejections: [one, two]), forChat: "chat", into: nil))
        #expect(together.items.map(\.rejection) == merged.items.map(\.rejection))
    }

    /// The same URL refused twice keeps its one tile, with the id it was first given, whether the
    /// second refusal comes in a later batch or in the same one.
    @Test func theSameFileRefusedTwiceKeepsOneTile() throws {
        let url = URL(fileURLWithPath: "/x/report.pdf")
        let refused = AttachmentRejection(fileURL: url, reason: .perMessageLimitReached)
        let shown = try #require(
            ComposerAttachmentRejections.merging(.init(rejections: [refused]), forChat: "chat", into: nil))
        let id = try #require(shown.items.first?.id)

        let again = AttachmentRejection(
            fileURL: URL(fileURLWithPath: "/x/./report.pdf"), reason: .perMessageLimitReached)
        let merged = try #require(
            ComposerAttachmentRejections.merging(.init(rejections: [again]), forChat: "chat", into: shown))
        #expect(merged.items.map(\.id) == [id])

        let oneBatch = ComposerAttachmentRejections(chatId: "chat", rejections: [refused, again])
        #expect(oneBatch.items.count == 1)
    }

    /// Pasted image bytes have nothing to tell two pastes apart by, so each refusal keeps its own
    /// tile rather than being taken for an earlier one.
    @Test func pastedImageRefusalsAreNeverMerged() throws {
        let pasted = AttachmentRejection(source: .pastedImage, reason: .perMessageLimitReached)
        let shown = try #require(
            ComposerAttachmentRejections.merging(.init(rejections: [pasted]), forChat: "chat", into: nil))
        let merged = try #require(
            ComposerAttachmentRejections.merging(.init(rejections: [pasted]), forChat: "chat", into: shown))
        #expect(merged.items.count == 2)
    }

    /// The set holds one chat's refusals: another chat's batch replaces them only when it has
    /// some of its own.
    @Test func mergingForAnotherChatReplacesOnlyWhenItRefusedSomething() throws {
        let old = AttachmentRejection(source: .file(name: "a.exe"), reason: .unsupportedType)
        let new = AttachmentRejection(source: .file(name: "b.exe"), reason: .unsupportedType)
        let shown = try #require(
            ComposerAttachmentRejections.merging(.init(rejections: [old]), forChat: "chat-a", into: nil))

        #expect(ComposerAttachmentRejections.merging(.init(rejections: []), forChat: "chat-b", into: shown) == shown)
        let replaced = try #require(
            ComposerAttachmentRejections.merging(.init(rejections: [new]), forChat: "chat-b", into: shown))
        #expect(replaced.chatId == "chat-b")
        #expect(replaced.items.map(\.rejection) == [new])
    }

    /// The workspace and `merging` agree on the reported scenario: pick a file the composer
    /// refuses, then one it accepts, and merging both batches keeps the refused file's tile. This
    /// calls `merging` itself; that `ConversationView.stageMediaAttachments` does the same is not
    /// covered here, since the test host builds no accessibility tree to drive the view through.
    @MainActor
    @Test func mergingKeepsARefusedFileExplainedAfterAValidPick() async throws {
        let (state, _) = await Self.bootstrappedState()
        let chatId = try #require(state.selectedChat?.id)
        let directory = try Self.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let broken = directory.appendingPathComponent("broken.png")
        try Data("not an image".utf8).write(to: broken)
        let notes = directory.appendingPathComponent("notes.txt")
        try Data("hello".utf8).write(to: notes)

        var shown: ComposerAttachmentRejections?
        shown = ComposerAttachmentRejections.merging(
            await state.addMediaAttachments(from: [broken]), forChat: chatId, into: shown)
        let refusedTile = try #require(shown?.items.first)
        #expect(
            refusedTile.rejection == AttachmentRejection(fileURL: broken, reason: .unreadableImage))

        let validPick = await state.addMediaAttachments(from: [notes])
        #expect(validPick.rejections.isEmpty)
        shown = ComposerAttachmentRejections.merging(validPick, forChat: chatId, into: shown)

        #expect(state.pendingMediaAttachments.map(\.fileName) == ["notes.txt"])
        #expect(shown?.items == [refusedTile])
    }

    /// A batch that stages a file takes away the tile an earlier batch gave that same file, and
    /// only that one; when it was the last tile, nothing is left to show.
    @Test func mergingDropsTheTileOfAFileStagedSince() throws {
        let report = URL(fileURLWithPath: "/x/report.pdf")
        let other = URL(fileURLWithPath: "/x/other.pdf")
        let refusedReport = AttachmentRejection(fileURL: report, reason: .perMessageLimitReached)
        let refusedOther = AttachmentRejection(fileURL: other, reason: .perMessageLimitReached)
        let shown = try #require(
            ComposerAttachmentRejections.merging(
                .init(rejections: [refusedReport, refusedOther]), forChat: "chat", into: nil))
        let staged = AttachmentStagingResult(stagedIdentities: [AttachmentRejection.Identity(fileURL: report)])

        let merged = try #require(ComposerAttachmentRejections.merging(staged, forChat: "chat", into: shown))
        #expect(merged.items.map(\.rejection) == [refusedOther])
        #expect(merged.items.first?.id == shown.items.last?.id)

        let onlyReport = try #require(
            ComposerAttachmentRejections.merging(.init(rejections: [refusedReport]), forChat: "chat", into: nil))
        #expect(ComposerAttachmentRejections.merging(staged, forChat: "chat", into: onlyReport) == nil)
        // Another chat's tiles are not this batch's to clear.
        #expect(ComposerAttachmentRejections.merging(staged, forChat: "chat-b", into: onlyReport) == onlyReport)
    }

    /// The composer is full, so `report.pdf` is refused; the user removes one staged attachment and
    /// picks `report.pdf` again. It stages, and its red tile goes, while another file's stays.
    @MainActor
    @Test func aFileStagedOnceThereIsRoomLosesItsRefusedTile() async throws {
        let (state, _) = await Self.bootstrappedState()
        let chatId = try #require(state.selectedChat?.id)
        let directory = try Self.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }

        let max = OutgoingMediaDraftProcessor.maxAttachmentCount
        let filling = try (0..<max).map { index in
            let url = directory.appendingPathComponent("file-\(index).txt")
            try Data("file \(index)".utf8).write(to: url)
            return url
        }
        #expect(await state.addMediaAttachments(from: filling).rejections.isEmpty)
        let report = directory.appendingPathComponent("report.pdf")
        try Data("%PDF-1.4".utf8).write(to: report)
        let other = directory.appendingPathComponent("other.txt")
        try Data("other".utf8).write(to: other)

        var shown: ComposerAttachmentRejections?
        shown = ComposerAttachmentRejections.merging(
            await state.addMediaAttachments(from: [report, other]), forChat: chatId, into: shown)
        #expect(shown?.items.count == 2)

        let removed = try #require(state.pendingMediaAttachments.first)
        state.removePendingMediaAttachment(removed.id)
        let retry = await state.addMediaAttachments(from: [report])
        #expect(retry.rejections.isEmpty)
        #expect(retry.stagedIdentities == [AttachmentRejection.Identity(fileURL: report)])
        shown = ComposerAttachmentRejections.merging(retry, forChat: chatId, into: shown)

        #expect(state.pendingMediaAttachments.contains { $0.fileName == "report.pdf" })
        #expect(
            shown?.items.map(\.rejection) == [AttachmentRejection(fileURL: other, reason: .perMessageLimitReached)])
    }
}
