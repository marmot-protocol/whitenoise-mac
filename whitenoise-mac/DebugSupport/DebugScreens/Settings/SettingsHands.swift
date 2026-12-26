// coverage:ignore-file
//
//  SettingsHands.swift
//
//  Settings has its own field editor. The password and relay fields have no spoken label.
//

#if DEBUG
    import AppKit

    extension DebugSettingsPart {
        static func descendants(_ root: NSView?) -> [NSView] {
            guard let root else { return [] }
            return [root] + root.subviews.flatMap { descendants($0) }
        }
        static func fields(_ window: NSWindow?) -> [NSTextField] {
            descendants(window?.contentView).compactMap { $0 as? NSTextField }.filter {
                $0.isEditable && !$0.isHiddenOrHasHiddenAncestor
            }.sorted {
                $0.convert($0.bounds, to: nil).midY > $1.convert($1.bounds, to: nil).midY
            }
        }
        static func enter(_ text: String, in field: String, on app: DebugApp) async {
            let index = field == "Confirm Password" ? 1 : 0
            for _ in 0..<40 {
                guard !Task.isCancelled else { return }
                let window = field == "Search" ? app.settingsWindow : app.settingsWindow?.attachedSheet
                let editors = fields(window)
                if let window, editors.count > index {
                    let target = editors[index]
                    window.makeFirstResponder(target)
                    if let editor = target.currentEditor() as? NSTextView {
                        editor.insertText(
                            text, replacementRange: NSRange(location: 0, length: editor.string.utf16.count))
                        return
                    }
                }
                try? await Task.sleep(for: .milliseconds(70))
            }
        }

        static func sidebarAction(_ name: String, on app: DebugApp) async {
            try? await Task.sleep(for: .milliseconds(450))
            guard let root = app.settingsWindow?.contentView else { return }
            let views = descendants(root)
            guard let table = views.compactMap({ $0 as? NSOutlineView }).first else {
                await app.press(name)
                return
            }
            if name == "settings.sidebar.sign-out" {
                table.scrollRowToVisible(max(0, table.numberOfRows - 1))
            } else {
                table.scrollRowToVisible(0)
            }
            try? await Task.sleep(for: .milliseconds(140))
            for row in 0..<table.numberOfRows {
                guard let view = table.view(atColumn: 0, row: row, makeIfNecessary: false) else { continue }
                for child in descendants(view) {
                    if press(name, in: child) { return }
                }
            }
            await app.press(name)
        }

        static func press(_ name: String, in element: AnyObject) -> Bool {
            if element.accessibilityIdentifier?() == name, element.accessibilityPerformPress?() == true { return true }
            for child in element.accessibilityChildren?() ?? [] {
                if press(name, in: child as AnyObject) { return true }
            }
            return false
        }
    }
#endif
