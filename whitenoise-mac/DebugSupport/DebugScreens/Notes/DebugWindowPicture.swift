// coverage:ignore-file
#if DEBUG
    import AppKit
    import ImageIO
    import ScreenCaptureKit
    import UniformTypeIdentifiers

    /// Only the fixture's own window tree. Never substitute a display crop or a different window.
    struct DebugWindowPicture {
        let png: Data
        /// In global AppKit points, bottom left origin.
        let frame: CGRect
        let windows: [Int: CGRect]

        nonisolated enum Failure: LocalizedError {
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
            try Task.checkCancellation()
            let layers = layers(of: root, excluding: excluding)
            guard !layers.isEmpty else { throw Failure.unavailable }
            let ids = layers.map(\.windowNumber)
            let frames = layers.map(\.frame)
            let area = frames.reduce(CGRect.null) { $0.union($1) }
            let scale = root.backingScaleFactor
            func validate() throws {
                try Task.checkCancellation()
                let current = Self.layers(of: root, excluding: excluding)
                guard current == layers, current.map(\.frame) == frames, current.map(\.windowNumber) == ids,
                    root.backingScaleFactor == scale
                else { throw Failure.changed }
            }
            for window in layers where window.sharingType == .none { window.sharingType = .readOnly }
            let content = try await SCShareableContent.currentProcess
            try validate()
            // Glass needs its backdrop. Capture one tree, including sheets, on macOS 26.
            // Earlier releases composite each layer at its own offset.
            let regions: [CGRect]
            if #available(macOS 26, *) { regions = [area] } else { regions = frames }
            let pixels = try await readPixels(content, ids: ids, regions: regions, scale: scale, excluding: excluding)
            try validate()
            let png = try await Layer.encode(pixels, in: area, scale: scale)
            try validate()
            return Self(png: png, frame: area, windows: Dictionary(uniqueKeysWithValues: zip(ids, frames)))
        }

        private static func readPixels(
            _ content: SCShareableContent, ids: [Int], regions: [CGRect], scale: CGFloat, excluding: Set<Int>
        ) async throws -> [Layer] {
            let canvases = NSApp.windows.compactMap { window -> DebugMarkCanvas? in
                guard excluding.contains(window.windowNumber) else { return nil }
                return window.contentView as? DebugMarkCanvas
            }
            canvases.forEach { $0.suppressInk(true) }
            // Show the drag again as soon as WindowServer delivers the pixels, including on failure.
            defer {
                canvases.forEach { $0.suppressInk(false) }
                CATransaction.flush()
            }
            CATransaction.flush()
            var pixels: [Layer] = []
            for (id, frame) in zip(ids, regions) {
                try Task.checkCancellation()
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
                    guard let captured = result.sdrImage else { throw Failure.empty }
                    image = captured
                } else {
                    let config = SCStreamConfiguration()
                    config.ignoreShadowsSingleWindow = true
                    config.includeChildWindows = false
                    config.showsCursor = false
                    config.width = Int(ceil(frame.width * scale))
                    config.height = Int(ceil(frame.height * scale))
                    image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
                }
                pixels.append(Layer(image: image, frame: frame))
            }
            return pixels
        }

        nonisolated private struct Layer: Sendable {
            let image: CGImage
            let frame: CGRect

            @concurrent
            static func encode(_ layers: [Layer], in area: CGRect, scale: CGFloat) async throws -> Data {
                try Task.checkCancellation()
                guard let space = CGColorSpace(name: CGColorSpace.sRGB),
                    let context = CGContext(
                        data: nil, width: Int(ceil(area.width * scale)), height: Int(ceil(area.height * scale)),
                        bitsPerComponent: 8, bytesPerRow: 0, space: space,
                        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
                else { throw Failure.empty }
                context.scaleBy(x: scale, y: scale)
                for layer in layers {
                    try Task.checkCancellation()
                    context.draw(layer.image, in: layer.frame.offsetBy(dx: -area.minX, dy: -area.minY))
                }
                try Task.checkCancellation()
                let data = NSMutableData()
                guard let image = context.makeImage(),
                    let destination = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil)
                else { throw Failure.empty }
                CGImageDestinationAddImage(destination, image, nil)
                guard CGImageDestinationFinalize(destination) else { throw Failure.empty }
                return data as Data
            }
        }
    }
#endif
