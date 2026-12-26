import AppKit
import Testing

@testable import whitenoise_mac

@MainActor
struct DebugScreensEditorTests {
    @Test func pastedPicturesStayInOrderAndNeverReplaceSelectedText() throws {
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        let items = try [3, 5].map { width in
            let image = try #require(
                NSBitmapImageRep(
                    bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: 2, bitsPerSample: 8, samplesPerPixel: 4,
                    hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
            let item = NSPasteboardItem()
            item.setData(try #require(image.tiffRepresentation), forType: .tiff)
            return item
        }
        try #require(pasteboard.writeObjects(items))
        let editor = DebugCommentTextView()
        editor.isRichText = false
        editor.importsGraphics = false
        editor.string = "Keep this"
        editor.selectAll(nil)
        var pictures: [Data] = []
        editor.attach = { pictures.append(contentsOf: $0) }
        #expect(editor.readSelection(from: pasteboard))
        #expect(editor.string == "Keep this")
        #expect(pictures.compactMap { NSBitmapImageRep(data: $0)?.pixelsWide } == [3, 5])
        #expect(pictures.allSatisfy { $0.starts(with: [137, 80, 78, 71]) })
    }

    @Test func plainTextPasteReplacesSelectionAndUndoRestoresIt() throws {
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        pasteboard.setString("two\nlines", forType: .string)
        let editor = DebugCommentTextView()
        editor.isRichText = false
        editor.allowsUndo = true
        editor.string = "Replace this"
        editor.selectAll(nil)
        var draft = ""
        editor.change = { value, marked in
            if !marked { draft = value }
        }
        let undo = try #require(editor.undoManager)
        undo.groupsByEvent = false
        undo.beginUndoGrouping()
        #expect(editor.readSelection(from: pasteboard))
        undo.endUndoGrouping()
        #expect(editor.string == "two\nlines")
        #expect(draft == editor.string)
        undo.undo()
        #expect(editor.string == "Replace this")
        #expect(draft == editor.string)
        undo.redo()
        #expect(draft == "two\nlines")
    }
}
