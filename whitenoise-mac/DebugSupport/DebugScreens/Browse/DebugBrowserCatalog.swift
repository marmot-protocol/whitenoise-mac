// coverage:ignore-file
#if DEBUG
    import Foundation

    /// Display order belongs to the browser. Fixture names and the original registry stay intact.
    struct DebugBrowserCatalog {
        struct Entry {
            let name: String
            let title: String
            let screen: String
            let search: String
        }

        struct Group {
            let area: String
            let title: String
            let entries: [Entry]
        }

        static let missing = "Not in This Version"
        let groups: [Group]

        init(parts: [DebugPart]) {
            groups = parts.flatMap { part in
                let byGroup = Dictionary(grouping: part.sections) { Self.group(for: $0.title) }
                var seen: Set<String> = []
                return part.sections.compactMap { section -> Group? in
                    let title = Self.group(for: section.title)
                    guard seen.insert(title).inserted, let sections = byGroup[title] else { return nil }
                    let entries = sections.flatMap { section in
                        let ranked = section.screens.map { (Self.rank($0, in: section.title), $0) }
                        return ranked.sorted { $0.0 < $1.0 }.map { _, state in
                            Entry(
                                name: state.name, title: state.title, screen: section.title,
                                search: "\(part.title) \(title) \(state.name) \(state.councilID ?? "") \(state.note)")
                        }
                    }
                    return Group(area: part.title, title: title, entries: entries)
                }
            }
        }

        func including(_ missing: [String]) -> [Group] {
            guard !missing.isEmpty else { return groups }
            let entries = Set(missing).sorted().map {
                Entry(name: $0, title: $0, screen: "Saved Notes", search: $0)
            }
            return groups + [Group(area: Self.missing, title: "Earlier States", entries: entries)]
        }

        /// A new task's screens still appear before they're assigned a permanent home.
        private static func group(for section: String) -> String {
            switch section {
            case "Onboarding Flow", "Launch", "Welcome": "Getting Started"
            case "Sign In", "Remote Signer", "Create Profile": "Profiles"
            case "Setup", "Setup Profile", "Setup Relays", "Setup Message Inbox", "Setup Secure Messaging",
                "Setup Devices", "Setup Follows":
                "Profile Setup"
            case "Chat List Rows", "Chat List Filters", "First Chats on This Mac", "Chat List Notices",
                "Chat List Window", "Chat List Previews":
                "Chat List"
            case "Sidebar Search", "Matching Chats", "Matching Messages", "Older Sidebar Results": "Search"
            case "Selecting Chats", "Sidebar Profiles": "Chats and Profiles"
            case "Settings Window", "Settings Profile Card", "Searching Settings": "Navigation"
            case "Profile Settings", "Profile Addresses", "Profile QR Codes", "Deleting a Profile",
                "Signing Out in Settings":
                "Profile"
            case "Keys on This Mac", "Private Key Backup", "Remote Signer Settings", "Privacy Settings",
                "Blocked People in Settings", "Diagnostic Log Settings", "Sharing Diagnostics":
                "Privacy & Security"
            case "Notification Settings", "General Preferences", "Appearance Settings", "Translation Preferences",
                "Dictation Preferences", "Agent Settings":
                "Preferences"
            case "Download Settings", "Storage by Chat", "Stored Attachments", "Removing Stored Files": "Storage"
            case "Settings Relays", "Settings Relay Details", "Adding a Relay": "Relays"
            case "Donation Settings", "Support Settings", "Developer Settings", "Settings Key Packages",
                "Group Recovery Settings":
                "Support and Development"
            case "New Chat", "New Chat Search": "Start a Chat"
            case "New Group", "Set Up Group", "Edit Group", "Add Members", "Add to Group", "Group Image Search",
                "Crop Image":
                "Groups"
            case "Report Message", "Group Reports": "Reports"
            case "Shared Media Viewer", "Shared Media Library", "Media and Files": "Shared Media"
            case "Chat Window", "Opening a Chat", "Whole Chats", "Notices in Chat", "Find in Chat": "Conversation"
            case "Sending Messages", "Links in Chat", "Message Edit History", "Message Actions", "Selecting Messages",
                "Forwarding Messages", "Hovering in Chat":
                "Messages"
            case "Translating Messages", "Reading Messages Aloud", "Voice Message Transcripts": "Language"
            case "Receiving Attachments", "Chat Downloads", "Photos in Chat", "GIFs in Chat", "Playback in Chat":
                "Media"
            case "Chat Stickers and Emoji", "Message Reactions": "Reactions and Stickers"
            case "New Poll in Chat", "Chat Poll Votes", "Voting in Chat": "Polls"
            case "Direct Chat Info", "Group Chat Info", "Chat Info Shared Media", "Chat Info Actions",
                "Chat Info Invitations and Devices":
                "Details"
            case "Group Member List", "Member Profiles", "Contact Nicknames", "Contact Details in Chat Info": "People"
            case "Chat Info Blocking", "Profile Security Keys", "Chat Info Encryption", "Chat Info Diagnostics":
                "Security"
            case "Leaving as Admin", "Leaving a Group", "Removing a Group", "Ending a Group",
                "Group Ending Status":
                "Leave or End"
            case "Setup Recovery", "Missing History", "Catching Up": "History"
            case "Broken Chat", "Chat Recovery", "Group Changes", "Quarantined Groups": "Chats and Groups"
            case "Composer Buttons", "Message Field", "Replies and Edits", "Long Drafts", "Mentions and Commands",
                "Draft Language", "Translated Drafts":
                "Writing"
            case "Draft Attachments", "Dropping Files": "Attachments"
            case "Voice Recording", "Voice Drafts", "Message Dictation": "Voice"
            case "Composer Stickers", "Browse Sticker Packs", "Sticker Pack Details", "GIF Search",
                "Browse Emoji Sets", "Emoji Set Details":
                "Stickers, GIFs and Emoji"
            case "Chat Invitations", "Read-only Conversations", "Leaving as Last Admin": "Availability"
            case "White Noise Locked", "App Lock Settings": "Lock and Unlock"
            case "Agent Activity", "Agent Session", "Agent Plans", "Agent Tools", "Agent Tasks",
                "Subagent Threads":
                "Activity and Tasks"
            case "Agent Approvals", "Agent Questions", "Agent Messages": "Requests and Messages"
            case "Linking Flow", "Link This Mac", "Linking This Mac", "Approve a Device", "Device Requests",
                "Link Warnings":
                "Link a Device"
            case "Devices Settings", "Device Details", "Device Sign-Ins", "Chats on Linked Devices",
                "Device Repair", "Unlink and Sign Out":
                "Manage Devices"
            case "Sidebar Notices", "Chats After Linking", "Linked Devices in Chat Info": "Linked Chats"
            default: "Other Screens"
            }
        }

        private enum Kind: Int { case normal, empty, loading, error }
        private static let busy: Set<String> = [
            "loading", "saving", "checking", "waiting", "sending", "trying", "searching", "busy",
            "removing", "finishing", "adding", "cancelling", "exporting", "refreshing", "clearing",
            "deleting", "downloading", "updating", "erasing", "syncing", "uploading", "publishing",
            "retrying", "connecting", "creating", "joining", "recovering", "working", "preparing",
            "fetching", "translating", "transcribing", "installing", "pending", "reconnecting",
        ]

        private static func rank(_ state: DebugScreen, in section: String) -> Int {
            if section.hasSuffix(" Flow") { return Kind.normal.rawValue }
            switch state.name {
            case "Launch: Keychain locked", "Launch: no storage left",
                "Sign In: this Mac was removed", "Remote Signer: this Mac was removed",
                "Remote Signer: private key, not a link", "Remote Signer: link refused",
                "Create Profile: created, but not finished", "Setup: relays need fixing",
                "Setup: message inbox needs fixing", "Setup: secure messaging needs fixing",
                "Setup Profile: unreadable photo", "Setup Profile: service too slow",
                "Setup Relays: save anyway", "Setup Secure Messaging: signer declined":
                return Kind.error.rawValue
            case "Launch: starting", "Sign In: signing in", "Setup: step skipped",
                "Setup: opening chats", "Setup: closing sign-in", "Setup Profile: skipping",
                "Setup Profile: discarding changes", "Setup Relays: discarding changes",
                "Setup Relays: using the default relays", "Setup Relays: reviewing changes",
                "Setup Relays: reviewing again", "Setup Profile: signer connected again",
                "Setup Secure Messaging: signer connected again":
                return Kind.loading.rawValue
            case "Welcome: adding another profile", "Setup Relays: searching another relay",
                "Setup Message Inbox: searching another relay":
                return Kind.normal.rawValue
            default: break
            }
            if section.hasPrefix("Setup ") {
                switch state.title {
                case "list needs attention", "only Try Again", "review with a warning", "every problem",
                    "nothing to press":
                    return Kind.error.rawValue
                default: break
                }
            }
            let title = state.title.lowercased()
            let words = title.split { !$0.isLetter }.map(String.init)
            if [
                "error", "failed", "failure", "couldn’t", "can’t", "offline", "unavailable", "invalid", "wrong",
                "timed out", "expired", "denied", "not found", "didn’t", "too long", "too large",
                "unsupported", "too many words", "refused", "not responding", "no retry available",
                "not delivered", "missing", "device removed", "no longer", "timeout", "out of space",
                "unreachable", "interrupted", "rejected", "disconnected", "couldn't", "can't", "didn't",
            ]
            .contains(where: title.contains) {
                return Kind.error.rawValue
            }
            if title == "before searching" || title == "before checking" { return Kind.empty.rawValue }
            if words.contains(where: busy.contains) || title.contains("signing ") || title.contains("in progress") {
                return Kind.loading.rawValue
            }
            if words.contains("empty") || title.hasPrefix("no ") || title.hasPrefix("nothing ") {
                return Kind.empty.rawValue
            }
            return Kind.normal.rawValue
        }
    }
#endif
