// coverage:ignore-file
#if DEBUG
    import AppKit
    import ScreenCaptureKit

    /// Only the fixture's own window tree. Never substitute a display crop or a different window.
    struct DebugWindowPicture {
        let png: Data
        /// In global AppKit points, bottom left origin.
        let frame: CGRect
        let windows: [Int: CGRect]

        enum Failure: LocalizedError {
            case changed, unavailable, empty
            var errorDescription: String? {
                switch self {
                case .changed: "The window changed. Try again."
                case .unavailable: "Couldn’t capture this window."
                case .empty: "Couldn’t save the picture."
                }
            }
        }

        static func layers(of root: NSWindow, excluding: Set<Int> = []) -> [NSWindow] {
            var result = [NSWindow]()
            func collect(_ window: NSWindow) {
                guard window.isVisible, !window.isMiniaturized, window.alphaValue > 0, !window.frame.isEmpty,
                    !excluding.contains(window.windowNumber), !result.contains(window)
                else { return }
                result.append(window)
                let children = window.childWindows ?? []
                for child in children where child !== window.attachedSheet { collect(child) }
                if let sheet = window.attachedSheet { collect(sheet) }
            }
            collect(root)
            return result
        }

        static func capture(_ root: NSWindow, excluding: Set<Int> = []) async throws -> Self {
            let layers = layers(of: root, excluding: excluding)
            guard !layers.isEmpty else { throw Failure.unavailable }
            let ids = layers.map(\.windowNumber)
            let frames = layers.map(\.frame)
            let area = frames.reduce(CGRect.null) { $0.union($1) }
            let scale = root.backingScaleFactor
            for window in layers where window.sharingType == .none { window.sharingType = .readOnly }
            let canvases = NSApp.windows.compactMap { window -> DebugMarkCanvas? in
                guard excluding.contains(window.windowNumber) else { return nil }
                return window.contentView as? DebugMarkCanvas
            }
            canvases.forEach { $0.suppressInk(true) }
            defer { canvases.forEach { $0.suppressInk(false) } }
            CATransaction.flush()
            let content = try await SCShareableContent.currentProcess
            guard
                let context = CGContext(
                    data: nil, width: Int(ceil(area.width * scale)), height: Int(ceil(area.height * scale)),
                    bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
            else { throw Failure.empty }
            context.scaleBy(x: scale, y: scale)
            // Glass needs its backdrop. Capture one tree, including sheets, on macOS 26.
            // Earlier releases composite each layer at its own offset.
            let together: Bool
            if #available(macOS 26, *) { together = true } else { together = false }
            for (id, frame) in zip(ids, together ? [area] : frames) {
                guard let window = content.windows.first(where: { Int($0.windowID) == id }) else {
                    throw Failure.unavailable
                }
                let filter = SCContentFilter(desktopIndependentWindow: window)
                let image: CGImage
                if #available(macOS 26, *) {
                    let config = SCScreenshotConfiguration()
                    config.ignoreShadows = true
                    config.includeChildWindows = true
                    config.showsCursor = false
                    config.dynamicRange = .sdr
                    config.width = Int(ceil(frame.width * scale))
                    config.height = Int(ceil(frame.height * scale))
                    let result = try await SCScreenshotManager.captureScreenshot(
                        contentFilter: filter, configuration: config)
                    guard let pixels = result.sdrImage else { throw Failure.empty }
                    image = pixels
                } else {
                    let config = SCStreamConfiguration()
                    config.ignoreShadowsSingleWindow = true
                    config.includeChildWindows = false
                    config.showsCursor = false
                    config.width = Int(ceil(frame.width * scale))
                    config.height = Int(ceil(frame.height * scale))
                    image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
                }
                context.draw(image, in: frame.offsetBy(dx: -area.minX, dy: -area.minY))
            }
            try Task.checkCancellation()
            let end = Self.layers(of: root, excluding: excluding)
            guard end == layers, end.map(\.frame) == frames, end.map(\.windowNumber) == ids else {
                throw Failure.changed
            }
            guard let image = context.makeImage(),
                let png = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])
            else { throw Failure.empty }
            return Self(png: png, frame: area, windows: Dictionary(uniqueKeysWithValues: zip(ids, frames)))
        }
    }
#endif
