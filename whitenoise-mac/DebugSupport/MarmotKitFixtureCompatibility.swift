// coverage:ignore-file
//  Convenience initialisers for MarmotKit records, used by `FakeMarmotRuntime` and the tests.
//  Compiled into DEBUG app builds alongside the fake; ignored by coverage.

#if DEBUG
    import Foundation
    import MarmotKit

    nonisolated extension UserDirectorySearchResultFfi {
        init(
            accountIdHex: String,
            npub: String,
            radius: UInt8,
            matchedField: MatchedFieldFfi,
            matchQuality: MatchQualityFfi,
            providerRank: Double?,
            profile: UserProfileMetadataFfi?
        ) {
            self.init(
                accountIdHex: accountIdHex,
                npub: npub,
                radius: radius,
                isFollowedBySearcher: false,
                matchedField: matchedField,
                matchQuality: matchQuality,
                providerRank: providerRank,
                profile: profile
            )
        }
    }

    nonisolated extension UserSearchUpdateFfi {
        init(
            trigger: SearchUpdateTriggerFfi,
            newResults: [UserDirectorySearchResultFfi],
            totalResultCount: UInt32
        ) {
            self.init(
                trigger: trigger,
                newResults: newResults,
                updatedResults: [],
                totalResultCount: totalResultCount
            )
        }
    }

    nonisolated extension SendSummaryFfi {
        /// Test convenience for fixtures that do not exercise maintenance deferral.
        /// These fixtures all report a published count, so the accept disposition
        /// is `.published` rather than `.acceptedPending`.
        init(published: UInt32, messageIds: [String]) {
            self.init(
                published: published,
                messageIds: messageIds,
                acceptDisposition: .published,
                maintenanceDisposition: .ready
            )
        }
    }

    nonisolated extension AccountUnreadFfi {
        /// Test convenience for fixtures predating `attentionOnlyConversations`.
        /// These fixtures model conversations with real unread messages, so none of
        /// them draws badge attention from a manual-unread or pending-invite row
        /// alone — which is exactly what a zero here means.
        init(accountIdHex: String, unreadCount: UInt64, unreadConversations: UInt64, hasUnread: Bool) {
            self.init(
                accountIdHex: accountIdHex,
                unreadCount: unreadCount,
                unreadConversations: unreadConversations,
                attentionOnlyConversations: 0,
                hasUnread: hasUnread
            )
        }
    }

    nonisolated extension AppGroupEncryptedMediaComponentFfi {
        /// Test convenience for older fixture shapes. Required media components model v1 explicitly.
        init(
            componentId: UInt32,
            component: String,
            required: Bool,
            mediaFormat: String,
            allowedLocatorKinds: [String],
            defaultBlobEndpoints: [AppBlobEndpointFfi]
        ) {
            self.init(
                componentId: componentId,
                component: component,
                required: required,
                version: required ? .v1 : nil,
                mediaFormat: mediaFormat,
                allowedLocatorKinds: allowedLocatorKinds,
                defaultBlobEndpoints: defaultBlobEndpoints
            )
        }
    }

    nonisolated extension AppGroupRecordFfi {
        /// Test convenience for current-profile, recoverable group fixtures.
        init(
            groupIdHex: String,
            endpoint: String,
            name: String,
            description: String,
            admins: [String],
            relays: [String],
            nostrGroupIdHex: String,
            avatarUrl: String?,
            avatarDim: String?,
            avatarThumbhash: String?,
            imageHashHex: String?,
            encryptedMedia: AppGroupEncryptedMediaComponentFfi,
            disappearingMessageSecs: UInt64,
            archived: Bool,
            pendingConfirmation: Bool,
            selfMembership: SelfMembershipFfi,
            welcomerAccountIdHex: String?,
            viaWelcomeMessageIdHex: String?
        ) {
            self.init(
                groupIdHex: groupIdHex,
                protocolProfile: .current,
                endpoint: endpoint,
                profilePresent: true,
                name: name,
                description: description,
                admins: admins,
                relays: relays,
                nostrGroupIdHex: nostrGroupIdHex,
                avatarUrl: avatarUrl,
                avatarDim: avatarDim,
                avatarThumbhash: avatarThumbhash,
                imageHashHex: imageHashHex,
                encryptedMedia: encryptedMedia,
                disappearingMessageSecs: disappearingMessageSecs,
                archived: archived,
                pendingConfirmation: pendingConfirmation,
                unrecoverable: false,
                selfMembership: selfMembership,
                leaveRequestPending: false,
                leaveRequestedAtMs: nil,
                leaveBlocked: false,
                disbanding: false,
                disbandRequest: nil,
                disbanded: false,
                reinitialized: false,
                successorGroupIdHex: nil,
                successorStatus: nil,
                welcomerAccountIdHex: welcomerAccountIdHex,
                viaWelcomeMessageIdHex: viaWelcomeMessageIdHex
            )
        }
    }

    nonisolated extension AttachmentVerificationFfi {
        static func fixtureDefault(
            mediaType: String,
            fileName: String
        ) -> AttachmentVerificationFfi {
            let lower = mediaType.lowercased()
            let (kind, openClass): (AttachmentKindFfi, AttachmentOpenClassFfi) =
                switch lower {
                case "image/jpeg", "image/jpg": (.jpeg, .media)
                case "image/png": (.png, .media)
                case "image/gif": (.gif, .media)
                case "image/webp": (.webp, .media)
                case "image/heic": (.heic, .media)
                case "image/avif": (.avif, .media)
                case "video/mp4": (.mp4, .media)
                case "audio/mp4", "audio/m4a", "audio/x-m4a": (.m4a, .media)
                case "audio/mpeg": (.mp3, .media)
                case "audio/ogg": (.ogg, .media)
                case "audio/wav", "audio/x-wav": (.wave, .media)
                case "application/pdf": (.pdf, .document)
                case "text/plain": (.plainText, .document)
                case "application/zip": (.zip, .archive)
                default: (.unknown, .document)
                }
            return AttachmentVerificationFfi(
                kind: kind,
                declaredMediaType: mediaType,
                declaredMatch: kind == .unknown ? .unrecognized : .matches,
                openClass: openClass,
                fileName: fileName
            )
        }
    }

    nonisolated extension AttachmentLocalAssetFfi {
        init(reference: String?, byteCount: UInt64) {
            self.init(reference: reference, byteCount: byteCount, verification: nil)
        }
    }

    nonisolated extension AttachmentHandoffFfi {
        init(lease: String, path: String, byteCount: UInt64, mediaType: String, fileName: String) {
            self.init(
                lease: lease,
                path: path,
                byteCount: byteCount,
                mediaType: mediaType,
                fileName: fileName,
                verification: AttachmentVerificationFfi.fixtureDefault(mediaType: mediaType, fileName: fileName)
            )
        }
    }

    nonisolated extension MediaDownloadResultFfi {
        init(plaintext: Data, fileName: String, mediaType: String, sizeBytes: UInt64) {
            self.init(
                plaintext: plaintext,
                fileName: fileName,
                mediaType: mediaType,
                sizeBytes: sizeBytes,
                verification: AttachmentVerificationFfi.fixtureDefault(mediaType: mediaType, fileName: fileName)
            )
        }
    }

    nonisolated extension UnrecognizedSignInFfi {
        init(
            slotIdHex: String,
            client: String,
            appearedAt: UInt64,
            lastSeenAt: UInt64,
            beforeThisDevice: Bool,
            signedIn: Bool,
            state: UnrecognizedSignInStateFfi,
            linkedBySlotIdHex: String?,
            previouslyLinkedHere: Bool
        ) {
            self.init(
                slotIdHex: slotIdHex,
                client: client,
                appearedAt: appearedAt,
                lastSeenAt: lastSeenAt,
                beforeThisDevice: beforeThisDevice,
                signedIn: signedIn,
                state: state,
                linkedBySlotIdHex: linkedBySlotIdHex,
                previouslyLinkedHere: previouslyLinkedHere,
                otherPqKey: false
            )
        }
    }

    nonisolated extension GroupDetailsFfi {
        init(group: AppGroupRecordFfi, members: [GroupMemberDetailsFfi]) {
            let lifecycleState: GroupLifecycleStateFfi =
                if group.reinitialized {
                    .reinitialized
                } else if group.disbanded {
                    .disbanded
                } else if group.unrecoverable {
                    .unrecoverable
                } else {
                    .stable
                }
            self.init(
                group: group,
                members: members,
                mlsState: AppGroupMlsStateFfi(
                    groupIdHex: group.groupIdHex,
                    protocolProfile: group.protocolProfile,
                    lifecycleState: lifecycleState,
                    epoch: 0,
                    memberCount: UInt32(members.count),
                    unrecoverable: group.unrecoverable,
                    requiredAppComponents: [],
                    disbandingEnabled: false,
                    disbanding: group.disbanding,
                    disbandingBlockers: [],
                    disbandRequest: group.disbandRequest,
                    encryptionStatus: (lifecycleState == .stable && group.selfMembership == .member)
                        ? .classical : .unavailable
                )
            )
        }
    }

    nonisolated extension ChatListMessagePreviewFfi {
        init(
            messageIdHex: String,
            sender: String,
            senderDisplayName: String?,
            plaintext: String,
            contentTokens: MarkdownDocumentFfi,
            kind: UInt64,
            timelineAt: UInt64,
            deleted: Bool,
            attachmentKind: ChatListAttachmentKindFfi?,
            attachmentCount: UInt32,
            deliveryState: ChatListMessageDeliveryStateFfi
        ) {
            self.init(
                groupSystem: nil,
                messageIdHex: messageIdHex,
                sender: sender,
                senderDisplayName: senderDisplayName,
                plaintext: plaintext,
                contentTokens: contentTokens,
                kind: kind,
                sticker: nil,
                timelineAt: timelineAt,
                retentionSeconds: nil,
                retentionExpiresAt: nil,
                deleted: deleted,
                deletionSource: .unknown,
                attachmentKind: attachmentKind,
                attachmentCount: attachmentCount,
                deliveryState: deliveryState
            )
        }

        init(
            messageIdHex: String,
            sender: String,
            senderDisplayName: String?,
            plaintext: String,
            contentTokens: MarkdownDocumentFfi,
            kind: UInt64,
            timelineAt: UInt64,
            deleted: Bool
        ) {
            self.init(
                messageIdHex: messageIdHex,
                sender: sender,
                senderDisplayName: senderDisplayName,
                plaintext: plaintext,
                contentTokens: contentTokens,
                kind: kind,
                timelineAt: timelineAt,
                deleted: deleted,
                attachmentKind: nil,
                attachmentCount: 0,
                deliveryState: .notApplicable
            )
        }
    }

    nonisolated extension ChatListRowFfi {
        init(
            groupIdHex: String,
            archived: Bool,
            pendingConfirmation: Bool,
            title: String,
            groupName: String,
            avatarUrl: String?,
            avatar: ChatListAvatarFfi?,
            lastMessage: ChatListMessagePreviewFfi?,
            unreadCount: UInt64,
            hasUnread: Bool,
            unreadMentionCount: UInt64,
            unreadMention: Bool,
            firstUnreadMessageIdHex: String?,
            lastReadMessageIdHex: String?,
            lastReadTimelineAt: UInt64?,
            updatedAt: UInt64,
            selfMembership: SelfMembershipFfi,
            leaveRequestPending: Bool = false,
            conversationKind: ChatConversationKindFfi? = nil,
            pinned: Bool = false,
            pinnedPosition: UInt32? = nil,
            lifecycleState: GroupLifecycleStateFfi = .stable,
            disbanding: Bool = false,
            disbandRequest: DisbandRequestFfi? = nil
        ) {
            let previewTimelineAt = lastMessage?.timelineAt ?? 0
            let activitySortAt = previewTimelineAt > 0 ? previewTimelineAt : updatedAt
            self.init(
                groupIdHex: groupIdHex,
                pinned: pinned,
                pinnedPosition: pinnedPosition,
                archived: archived,
                pendingConfirmation: pendingConfirmation,
                lifecycleState: lifecycleState,
                disbanding: disbanding,
                disbandRequest: disbandRequest,
                title: title,
                groupName: groupName,
                avatarUrl: avatarUrl,
                avatar: avatar,
                lastMessage: lastMessage,
                unreadCount: unreadCount,
                hasUnread: hasUnread,
                manuallyMarkedUnread: hasUnread && unreadCount == 0,
                unreadMentionCount: unreadMentionCount,
                unreadMention: unreadMention,
                firstUnreadMessageIdHex: firstUnreadMessageIdHex,
                lastReadMessageIdHex: lastReadMessageIdHex,
                lastReadTimelineAt: lastReadTimelineAt,
                conversationCreatedAt: activitySortAt,
                activitySortAt: activitySortAt,
                updatedAt: updatedAt,
                selfMembership: selfMembership,
                // Mirrors mdk's `conversation_kind`: a non-blank group name is a group before the
                // member count is even consulted. A blank name stays `.unknown` here because this
                // shim carries no member count — which is what mdk returns in that case too.
                conversationKind: conversationKind
                    ?? (groupName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? .unknown : .group),
                muted: false,
                mutedUntilMs: nil,
                leaveRequestPending: leaveRequestPending,
                leaveRequestedAtMs: leaveRequestPending ? 1_700_000_000_000 : nil,
                leaveBlocked: false
            )
        }
    }

    nonisolated extension GroupManagementStateFfi {
        init(
            myAccountIdHex: String,
            isSelfAdmin: Bool,
            isLastAdmin: Bool,
            canInvite: Bool,
            canLeave: Bool,
            requiresSelfDemoteBeforeLeave: Bool,
            leaveRequestPending: Bool = false,
            leaveRequestedAtMs: UInt64? = nil,
            memberActions: [GroupMemberActionStateFfi]
        ) {
            self.init(
                myAccountIdHex: myAccountIdHex,
                isSelfAdmin: isSelfAdmin,
                isLastAdmin: isLastAdmin,
                canInvite: canInvite,
                canLeave: canLeave,
                requiresSelfDemoteBeforeLeave: requiresSelfDemoteBeforeLeave,
                leaveRequestPending: leaveRequestPending,
                leaveRequestedAtMs: leaveRequestedAtMs,
                leaveBlocked: false,
                canCancelLeave: false,
                lifecycleState: .stable,
                disbandingEnabled: false,
                disbanding: false,
                canEnableDisbanding: false,
                canDisband: false,
                disbandingBlockers: [],
                disbandRequest: nil,
                memberActions: memberActions
            )
        }
    }

    nonisolated extension TimelineMessageRecordFfi {
        init(
            clientToken: String? = nil,
            messageIdHex: String,
            sourceMessageIdHex: String?,
            direction: String,
            groupIdHex: String,
            sender: String,
            plaintext: String,
            contentTokens: MarkdownDocumentFfi,
            kind: UInt64,
            tags: [MessageTagFfi],
            timelineAt: UInt64,
            receivedAt: UInt64,
            replyToMessageIdHex: String?,
            replyPreview: TimelineReplyPreviewFfi?,
            mediaJson: String?,
            media: [MediaAttachmentReferenceFfi],
            thread: TimelineThreadRefFfi? = nil,
            groupSystem: GroupSystemEventFfi?,
            reactions: TimelineReactionSummaryFfi,
            deleted: Bool,
            deletedByMessageIdHex: String?,
            invalidationStatus: String?,
            poll: PollProjectionFfi? = nil,
            agentItem: AgentItemFfi? = nil,
            agentItemFirstEventMissing: Bool = false
        ) {
            self.init(
                clientToken: clientToken,
                hasReports: false,
                poll: poll,
                messageIdHex: messageIdHex,
                sourceMessageIdHex: sourceMessageIdHex,
                sourceEpoch: nil,
                retentionSeconds: nil,
                retentionExpiresAt: nil,
                direction: direction,
                groupIdHex: groupIdHex,
                sender: sender,
                plaintext: plaintext,
                contentTokens: contentTokens,
                kind: kind,
                tags: tags,
                sticker: nil,
                timelineAt: timelineAt,
                receivedAt: receivedAt,
                replyToMessageIdHex: replyToMessageIdHex,
                replyPreview: replyPreview,
                thread: thread,
                mediaJson: mediaJson,
                media: media.enumerated().map {
                    .accepted(attachmentIndex: UInt32(clamping: $0.offset), reference: $0.element)
                },
                groupSystem: groupSystem,
                agentItem: agentItem,
                agentItemFirstEventMissing: agentItemFirstEventMissing,
                reactions: reactions,
                edit: nil,
                deleted: deleted,
                deletionSource: .unknown,
                deletedByMessageIdHex: deletedByMessageIdHex,
                invalidationStatus: invalidationStatus,
                recipientConfirmed: false,
                importedFrom: nil,
                historyImportProvenance: nil
            )
        }
    }

    nonisolated extension TimelineReplyPreviewFfi {
        init(
            messageIdHex: String,
            sender: String,
            plaintext: String,
            contentTokens: MarkdownDocumentFfi,
            kind: UInt64,
            mediaJson: String?,
            media: [MediaAttachmentReferenceFfi],
            replyToMessageIdHex: String? = nil,
            thread: TimelineThreadRefFfi? = nil,
            deleted: Bool,
            invalidationStatus: String?
        ) {
            self.init(
                messageIdHex: messageIdHex,
                replyToMessageIdHex: replyToMessageIdHex,
                sender: sender,
                plaintext: plaintext,
                contentTokens: contentTokens,
                kind: kind,
                sticker: nil,
                mediaJson: mediaJson,
                media: media.enumerated().map {
                    .accepted(attachmentIndex: UInt32(clamping: $0.offset), reference: $0.element)
                },
                deleted: deleted,
                deletionSource: .unknown,
                invalidationStatus: invalidationStatus,
                thread: thread,
                retentionSeconds: nil,
                retentionExpiresAt: nil
            )
        }
    }

    nonisolated extension MarkdownDocumentFfi {
        init(blocks: [MarkdownBlockFfi], truncated: Bool) {
            self.init(
                blocks: blocks,
                truncated: truncated,
                blankLinesBefore: Data(repeating: 0, count: blocks.count)
            )
        }
    }

    nonisolated extension MarkdownListItemFfi {
        init(blocks: [MarkdownBlockFfi], checked: Bool?) {
            self.init(
                blocks: blocks,
                checked: checked,
                blankLinesBefore: Data(repeating: 0, count: blocks.count)
            )
        }
    }
#endif
