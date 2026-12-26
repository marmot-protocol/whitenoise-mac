// coverage:ignore-file
//
//  DebugScenario+Chats.swift
//
//  Short ways to open the app on a chat with the messages a state is about.
//

#if DEBUG
    import MarmotKit
    import SwiftUI

    extension DebugScenario {
        /// The app with this chat open, in place of Book Club.
        static func chat(
            _ name: String, with people: [DebugChats.Person] = [.carol, .dan, .erin],
            _ messages: [DebugMessage], change: (inout DebugChat) -> Void = { _ in }
        ) -> DebugScenario {
            var chat = DebugChat(0, name, people, messages)
            chat.picture = name.isEmpty ? nil : .dawn
            change(&chat)
            return .chats(chat)
        }

        /// Book Club with these messages instead.
        static func chat(_ messages: [DebugMessage], change: (inout DebugChat) -> Void = { _ in }) -> DebugScenario {
            chat("Book Club", messages, change: change)
        }

        /// The app with these chats added to the usual ones, or in place of those with the same number.
        /// The one with number 0 is open.
        static func chats(_ chats: DebugChat...) -> DebugScenario {
            DebugScenario(
                prepare: { app in for chat in chats { app.add(chat) } },
                // The app opens on the newest chat, which this may not be.
                arrange: { app in await app.selectChat() })
        }

        /// The same, and then something the user does.
        func then(_ act: @escaping @MainActor (DebugApp) async -> Void) -> DebugScenario {
            var scenario = self
            scenario.act = act
            return scenario
        }

        /// The same, in this language.
        func speaking(_ language: AppLanguage) -> DebugScenario {
            var scenario = self
            scenario.language = language
            return scenario
        }

        /// The same, with something else changed before the app reads it.
        func preparing(_ prepare: @escaping @MainActor (DebugApp) -> Void) -> DebugScenario {
            var scenario = self
            scenario.prepare = { [earlier = self.prepare] app in
                earlier(app)
                prepare(app)
            }
            return scenario
        }
    }
#endif
