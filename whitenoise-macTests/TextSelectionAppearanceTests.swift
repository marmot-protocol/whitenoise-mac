import AppKit
import Testing

@testable import whitenoise_mac

@MainActor
struct TextSelectionAppearanceTests {
    @Test func selectingStyledTextKeepsItsContentAndInvertsTheColorPairWithAppearance() throws {
        let window = ShellTestWindow(
            contentRect: NSRect(x: 0, y: 0, width: 240, height: 60),
            styleMask: .borderless, backing: .buffered, defer: true)
        let editor = NSTextView(frame: window.frame)
        window.contentView = editor
        let original = NSAttributedString(string: "A draft", attributes: [.foregroundColor: NSColor.systemRed])
        editor.textStorage?.setAttributedString(original)
        editor.selectedTextAttributes = [.underlineStyle: NSUnderlineStyle.single.rawValue]
        let range = NSRange(location: 2, length: 5)
        let style = TextSelectionAppearance()
        defer { withExtendedLifetime(style) {} }
        window.key = true
        style.register(window)
        #expect(window.makeFirstResponder(editor))
        let attributes = editor.selectedTextAttributes
        editor.setSelectedRange(range)

        #expect(editor.selectedRange() == range)
        #expect(editor.attributedString().isEqual(to: original))
        #expect(attributes[.underlineStyle] as? Int == NSUnderlineStyle.single.rawValue)
        let ink = try #require(attributes[.foregroundColor] as? NSColor)
        let fill = try #require(attributes[.backgroundColor] as? NSColor)
        for name in [NSAppearance.Name.aqua, .darkAqua] {
            let appearance = try #require(NSAppearance(named: name))
            appearance.performAsCurrentDrawingAppearance {
                let light = name == .aqua
                #expect(ink.usingColorSpace(.sRGB)?.brightnessComponent == (light ? 1 : 0))
                #expect(fill.usingColorSpace(.sRGB)?.brightnessComponent == (light ? 0 : 1))
            }
        }

        editor.isEditable = false
        #expect(editor.selectedTextAttributes[.backgroundColor] == nil)
        editor.isEditable = true
        #expect(editor.selectedTextAttributes[.backgroundColor] as? NSColor == fill)

        window.key = false
        NotificationCenter.default.post(name: NSWindow.didResignKeyNotification, object: window)
        #expect(editor.selectedTextAttributes[.foregroundColor] == nil)
        window.key = true
        NotificationCenter.default.post(name: NSWindow.didBecomeKeyNotification, object: window)
        #expect(editor.selectedTextAttributes[.foregroundColor] as? NSColor == ink)

        let preview = NSTextView(frame: .zero)
        preview.isEditable = false
        let native = preview.selectedTextAttributes
        editor.addSubview(preview)
        #expect(window.makeFirstResponder(preview))
        #expect(editor.selectedTextAttributes[.foregroundColor] == nil)
        #expect(editor.selectedTextAttributes[.backgroundColor] == nil)
        #expect(preview.selectedTextAttributes[.backgroundColor] as? NSColor == native[.backgroundColor] as? NSColor)
    }

    @Test func aNonFocusableChildDoesNotTakeSelectionFromTheActiveWindow() throws {
        let window = ShellTestWindow(
            contentRect: NSRect(x: 0, y: 0, width: 240, height: 80), styleMask: .borderless,
            backing: .buffered, defer: true)
        let style = TextSelectionAppearance()
        defer { withExtendedLifetime(style) {} }
        window.key = true
        style.register(window)
        let child = NSWindow(contentRect: window.frame, styleMask: .borderless, backing: .buffered, defer: true)
        child.parent = window
        try #require(!child.canBecomeKey)
        NotificationCenter.default.post(name: NSWindow.didBecomeKeyNotification, object: child)

        let field = NSTextField(string: "Alice")
        window.contentView?.addSubview(field)
        #expect(window.makeFirstResponder(field))
        let editor = try #require(field.currentEditor() as? NSTextView)
        #expect(editor.selectedTextAttributes[.foregroundColor] as? NSColor == WNNSColor.textSelectionForeground)
        #expect(editor.selectedTextAttributes[.backgroundColor] as? NSColor == WNNSColor.textSelectionBackground)
    }

    @Test func movingBetweenSecureAndPlainFieldsStylesBothWithoutChangingTheValue() throws {
        let window = ShellTestWindow(
            contentRect: NSRect(x: 0, y: 0, width: 240, height: 80), styleMask: .borderless,
            backing: .buffered, defer: true)
        let style = TextSelectionAppearance()
        defer { withExtendedLifetime(style) {} }
        window.key = true
        style.register(window)
        for field in [NSSecureTextField(), NSTextField()] {
            field.stringValue = "Fixture"
            window.contentView?.addSubview(field)
            #expect(window.makeFirstResponder(field))
            let editor = try #require(field.currentEditor() as? NSTextView)
            #expect(editor.selectedTextAttributes[.foregroundColor] as? NSColor == WNNSColor.textSelectionForeground)
            #expect(editor.selectedTextAttributes[.backgroundColor] as? NSColor == WNNSColor.textSelectionBackground)
            #expect(field.stringValue == "Fixture")
        }
    }
}
