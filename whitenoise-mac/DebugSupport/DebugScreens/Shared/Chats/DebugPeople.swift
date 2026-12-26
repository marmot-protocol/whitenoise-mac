// coverage:ignore-file
//
//  DebugPeople.swift
//
//  The made-up people in the chats. Some have a picture, some don't, and a few have names that are
//  long or written in another script.
//

#if DEBUG
    import Foundation
    import MarmotKit

    nonisolated extension DebugChats {
        nonisolated struct Person: Equatable {
            let id: String
            let name: String
            var about: String?
            /// The scene in the person's picture. Nil shows their initials.
            var picture: DebugPictures.Scene?
            var nostrAddress: String?

            /// Whoever is signed in.
            static let me = Person(id: "", name: "")
            static let carol = Person(
                id: String(repeating: "ca40", count: 16), name: "Carol", about: "Books, bread and bad puns.",
                picture: .meadow)
            static let dan = Person(id: String(repeating: "da40", count: 16), name: "Dan")
            static let erin = Person(
                id: String(repeating: "e414", count: 16), name: "Erin", about: "Bakes on Sundays.", picture: .sunset,
                nostrAddress: "erin@example.com")
            static let farid = Person(id: String(repeating: "fa41", count: 16), name: "Farid")
            static let hana = Person(id: String(repeating: "4a4a", count: 16), name: "林 花", picture: .sea)
            static let layla = Person(id: String(repeating: "1a71", count: 16), name: "ليلى حداد", picture: .desert)
            static let priya = Person(id: String(repeating: "9417", count: 16), name: "Priya Raman", picture: .forest)
            static let longName = Person(
                id: String(repeating: "7e0d", count: 16),
                name: "Maximiliana Theodora von Hohenberg-Lichtenstein", picture: .night)
            /// Has never published a profile, so there is only an id to show.
            static let nameless = Person(id: String(repeating: "0dd0", count: 16), name: "")

            static let named: [Person] = [
                .carol, .dan, .erin, .farid, .hana, .layla, .priya, .longName,
            ]

            /// As many people as asked for, the named ones first.
            static func crowd(_ count: Int) -> [Person] {
                let first = [
                    "Ada", "Bruno", "Chloe", "Diego", "Elif", "Finn", "Greta", "Hugo", "Iris", "Jonas", "Kaia", "Leo",
                    "Mina", "Nico", "Olga", "Pavel", "Quinn", "Rosa", "Sami", "Tess", "Uma", "Vera", "Wim", "Yara",
                ]
                let extra = max(0, count - named.count)
                let others = (0..<extra).map { index in
                    let name = first[index % first.count]
                    let initial = String(UnicodeScalar(UInt8(65 + index / first.count)))
                    return Person(
                        id: String(format: "%08x", 0xc000 + index).padding(toLength: 64, withPad: "c", startingAt: 0),
                        name: index < first.count ? name : "\(name) \(initial).",
                        picture: index.isMultiple(of: 3)
                            ? DebugPictures.Scene.allCases[index % DebugPictures.Scene.allCases.count] : nil)
                }
                return Array((named + others).prefix(count))
            }

            var pictureURL: String? { picture?.profilePictureURL }

            var profile: UserProfileMetadataFfi {
                UserProfileMetadataFfi(
                    name: name.isEmpty ? nil : name, displayName: name.isEmpty ? nil : name, about: about,
                    picture: pictureURL, nip05: nostrAddress, lud16: nil)
            }

            var avatar: SelectedAvatarFfi {
                pictureURL.map { .remoteImage(url: $0, cacheKey: "debug-\(id.prefix(8))") }
                    ?? .placeholder(stableSeed: id, source: .peerProfile)
            }
        }
    }
#endif
