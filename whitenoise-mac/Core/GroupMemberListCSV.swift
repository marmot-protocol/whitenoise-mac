//
//  GroupMemberListCSV.swift
//  whitenoise-mac
//
//  The member list a developer copies from group info, as the CSV every White Noise client shares.
//

import Foundation
import MarmotKit

/// One member's row: the npub, the stored kind 0 `name` and `display_name`, and whether they are a
/// group admin. Never carries a private nickname.
nonisolated struct GroupMemberListEntry: Equatable, Sendable {
    let npub: String
    let name: String?
    let displayName: String?
    let admin: Bool
}

/// A roster member as the snapshot holds them, reduced to what the CSV needs. A plain value so it
/// can cross to the background queue; `GroupMemberItem.displayName` is deliberately absent because
/// it can be a private nickname.
nonisolated struct GroupMemberListMember: Equatable, Sendable {
    let id: String
    let npub: String
    let isAdmin: Bool
}

/// Builds the member list CSV: the `header` line, then one `\n`-terminated row per member with
/// `true` or `false` in the admin column. A missing name is an empty field. Names come from other
/// people, so control and bidirectional formatting characters are removed, runs of whitespace
/// collapse to one space, and a name a spreadsheet would read as a formula gets a leading
/// apostrophe. Fields containing a comma or quote are quoted as in RFC 4180.
///
/// Mirrors Android's `groupMemberListCsv`; the two must stay byte-identical.
nonisolated enum GroupMemberListCSV {
    static let header = "npub,name,display_name,admin"

    static func csv(for entries: [GroupMemberListEntry]) -> String {
        var text = header + "\n"
        for entry in entries {
            text += csvField(entry.npub) + ","
            text += csvField(nameField(entry.name)) + ","
            text += csvField(nameField(entry.displayName)) + ","
            text += (entry.admin ? "true" : "false") + "\n"
        }
        return text
    }

    /// The CSV for `members`, built off the main actor: one row per distinct member (by id,
    /// ignoring case; the first occurrence wins), in the given order, with `name` and
    /// `display_name` read through `loadProfile` once per member. A member without a stored
    /// profile gets empty names; a failed read or cancellation throws, so a partial list is
    /// never returned.
    @concurrent
    static func csv(
        members: [GroupMemberListMember],
        loadProfile: @Sendable (String) async throws -> UserProfileMetadataFfi?
    ) async throws -> String {
        var seen = Set<String>()
        var entries: [GroupMemberListEntry] = []
        for member in members {
            guard seen.insert(member.id.lowercased()).inserted else { continue }
            try Task.checkCancellation()
            let profile = try await loadProfile(member.id)
            entries.append(
                GroupMemberListEntry(
                    npub: member.npub,
                    name: profile?.name,
                    displayName: profile?.displayName,
                    admin: member.isAdmin
                ))
        }
        return csv(for: entries)
    }

    private static let formulaPrefixes: Set<Unicode.Scalar> = ["=", "+", "-", "@"]

    private static func nameField(_ value: String?) -> String {
        let plain = value.map(plainLine) ?? ""
        if let first = plain.unicodeScalars.first, formulaPrefixes.contains(first) {
            return "'" + plain
        }
        return plain
    }

    private static func csvField(_ value: String) -> String {
        guard value.unicodeScalars.contains(where: { $0 == "," || $0 == "\"" }) else { return value }
        // Scalar by scalar, so a quote followed by a combining mark is still doubled.
        var quoted = String.UnicodeScalarView()
        quoted.append("\"")
        for scalar in value.unicodeScalars {
            if scalar == "\"" { quoted.append("\"") }
            quoted.append(scalar)
        }
        quoted.append("\"")
        return String(quoted)
    }

    /// Drops bidirectional formatting characters, turns every control or whitespace scalar into a
    /// space, collapses runs of spaces to one and trims. Works on scalars so `\r\n` is two
    /// characters, as it is on Android.
    private static func plainLine(_ value: String) -> String {
        var result = String.UnicodeScalarView()
        var pendingSpace = false
        for scalar in value.unicodeScalars {
            if isBidiFormatting(scalar) { continue }
            if isControlOrWhitespace(scalar) {
                pendingSpace = true
                continue
            }
            if pendingSpace && !result.isEmpty { result.append(" ") }
            pendingSpace = false
            result.append(scalar)
        }
        return String(result)
    }

    /// Kotlin's `Char.isISOControl()` (U+0000–U+001F, U+007F–U+009F) or `Char.isWhitespace()`
    /// (the Unicode space, line and paragraph separators, plus the ASCII and C0 whitespace that
    /// are controls anyway).
    private static func isControlOrWhitespace(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.value {
        case 0x00...0x1F, 0x7F...0x9F:
            return true
        default:
            switch scalar.properties.generalCategory {
            case .spaceSeparator, .lineSeparator, .paragraphSeparator:
                return true
            default:
                return false
            }
        }
    }

    private static func isBidiFormatting(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.value {
        case 0x061C, 0x200E...0x200F, 0x202A...0x202E, 0x2066...0x2069:
            return true
        default:
            return false
        }
    }
}
