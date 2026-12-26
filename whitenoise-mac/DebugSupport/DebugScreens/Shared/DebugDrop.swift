// coverage:ignore-file
//
//  DebugDrop.swift
//
//  A local file drag with a private pasteboard. No system drag session or pointer movement.
//

#if DEBUG
    import AppKit

    final class DebugDrop: NSObject, NSDraggingInfo {
        weak var draggingDestinationWindow: NSWindow?
        let draggingLocation: NSPoint
        let draggingPasteboard = NSPasteboard.withUniqueName()
        let draggingSourceOperationMask: NSDragOperation = .copy
        let draggingSequenceNumber = Int.random(in: 1...Int(Int32.max))
        var draggedImageLocation: NSPoint { draggingLocation }
        nonisolated var draggedImage: NSImage? { nil }
        var draggingSource: Any? { nil }
        var draggingFormation: NSDraggingFormation = .default
        var animatesToDestination = false
        var numberOfValidItemsForDrop: Int
        var springLoadingHighlight: NSSpringLoadingHighlight { .none }

        init(_ urls: [URL], window: NSWindow, point: NSPoint) {
            draggingDestinationWindow = window
            draggingLocation = point
            numberOfValidItemsForDrop = urls.count
            super.init()
            draggingPasteboard.writeObjects(urls as [NSURL])
        }

        func slideDraggedImage(to screenPoint: NSPoint) {}
        nonisolated override func namesOfPromisedFilesDropped(atDestination dropDestination: URL) -> [String]? { nil }
        func resetSpringLoading() {}

        func enumerateDraggingItems(
            options: NSDraggingItemEnumerationOptions = [], for view: NSView?,
            classes: [AnyClass], searchOptions: [NSPasteboard.ReadingOptionKey: Any] = [:],
            using block: (NSDraggingItem, Int, UnsafeMutablePointer<ObjCBool>) -> Void
        ) {
            var stop: ObjCBool = false
            let values = draggingPasteboard.readObjects(forClasses: classes, options: searchOptions) ?? []
            for (index, value) in values.enumerated() {
                guard let writer = value as? NSPasteboardWriting else { continue }
                block(NSDraggingItem(pasteboardWriter: writer), index, &stop)
                if stop.boolValue { break }
            }
        }
    }
#endif
