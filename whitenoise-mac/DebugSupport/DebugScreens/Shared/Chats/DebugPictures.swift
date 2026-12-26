// coverage:ignore-file
//
//  DebugPictures.swift
//
//  The pictures in the made-up chats, drawn here so that nothing is fetched and nobody real is in them.
//

#if DEBUG
    import AppKit
    import ImageIO
    import UniformTypeIdentifiers

    nonisolated enum DebugPictures {
        nonisolated enum Scene: String, CaseIterable, Sendable {
            case meadow, sunset, sea, desert, forest, night, snow, city, dawn

            /// Where it is said to be as someone's picture. Only the made-up runtime ever answers it.
            var profilePictureURL: String { "https://pictures.invalid/\(rawValue).jpg" }

            /// Top of the sky, its horizon, and the ground from far to near.
            fileprivate var colors: (sky: UInt32, horizon: UInt32, ground: [UInt32]) {
                switch self {
                case .meadow: (0x6FB7E9, 0xE4F3F7, [0x9CC49A, 0x6FA567, 0x47803F])
                case .sunset: (0x51447E, 0xF6A36B, [0x8C5470, 0x5E3857, 0x35223C])
                case .sea: (0x9AD0EA, 0xF2F6EE, [0x4F9FBF, 0x2F7FA3, 0xE5D3AC])
                case .desert: (0xF2C48F, 0xFBE7C8, [0xDDA15E, 0xC27C41, 0x9A5B2D])
                case .forest: (0xC9DDD6, 0xF0F4EC, [0x86A596, 0x4C7663, 0x23483B])
                case .night: (0x0C1230, 0x33417A, [0x222C55, 0x161D3D, 0x0B1026])
                case .snow: (0xA9C2DD, 0xF1F0F6, [0xD2DDEB, 0xE6EDF5, 0xFAFCFE])
                case .city: (0xE9B8A2, 0xF9E4D3, [0xA58A9B, 0x6B5D7B, 0x3B3650])
                case .dawn: (0xF3B4C1, 0xFFF0DD, [0xC79BB6, 0x9477A5, 0x5D5286])
                }
            }
        }

        /// A picture as a file, always the same for the same scene and size.
        static func jpeg(_ scene: Scene, width: Int, height: Int) -> Data {
            cache.value("\(scene.rawValue)-\(width)x\(height)") {
                image(scene, width: width, height: height).flatMap { encode([$0], as: .jpeg) } ?? Data()
            }
        }

        /// A picture that moves: the sun crosses the sky.
        static func gif(_ scene: Scene, width: Int, height: Int) -> Data {
            cache.value("gif-\(scene.rawValue)-\(width)x\(height)") {
                let frames = (0..<12).compactMap {
                    image(scene, width: width, height: height, sun: 0.1 + 0.8 * CGFloat($0) / 11)
                }
                return encode(frames, as: .gif) ?? Data()
            }
        }

        /// A sticker or custom emoji: a face on a see-through background.
        static func sticker(_ mood: Int, side: Int = 256) -> Data {
            cache.value("sticker-\(mood)-\(side)") {
                let colors: [UInt32] = [0xF7C948, 0xF28C6A, 0x8CC7A1, 0x8AB4F0, 0xC79BE0, 0xF2A7C3]
                let picture = draw(width: side, height: side) { context, rect in
                    let face = rect.insetBy(dx: rect.width * 0.06, dy: rect.width * 0.06)
                    context.setFillColor(color(colors[mood % colors.count]))
                    context.fillEllipse(in: face)
                    context.setFillColor(color(0x2B2B33))
                    for x in [0.34, 0.66] {
                        let eye = rect.width * 0.09
                        context.fillEllipse(
                            in: CGRect(
                                x: rect.width * x - eye / 2, y: rect.height * 0.56, width: eye,
                                height: mood.isMultiple(of: 2) ? eye * 1.4 : eye * 0.4))
                    }
                    context.setStrokeColor(color(0x2B2B33))
                    context.setLineWidth(rect.width * 0.045)
                    context.setLineCap(.round)
                    context.addArc(
                        center: CGPoint(x: rect.midX, y: rect.height * 0.5), radius: rect.width * 0.22,
                        startAngle: .pi * 1.15, endAngle: .pi * 1.85, clockwise: false)
                    context.strokePath()
                }
                return picture.flatMap { encode([$0], as: .png) } ?? Data()
            }
        }

        static func image(_ scene: Scene, width: Int, height: Int, sun: CGFloat = 0.68) -> CGImage? {
            draw(width: width, height: height) { context, rect in
                let colors = scene.colors
                let sky = CGGradient(
                    colorsSpace: CGColorSpace(name: CGColorSpace.sRGB),
                    colors: [color(colors.horizon), color(colors.sky)] as CFArray, locations: [0, 1])
                if let sky {
                    context.drawLinearGradient(
                        sky, start: CGPoint(x: 0, y: rect.height * 0.36), end: CGPoint(x: 0, y: rect.height),
                        options: [.drawsBeforeStartLocation])
                }
                let side = min(rect.width, rect.height)
                let disc = side * 0.17
                context.setFillColor(color(scene == .night ? 0xF3EFD9 : 0xFFF7DC, alpha: 0.95))
                context.fillEllipse(
                    in: CGRect(
                        x: rect.width * sun - disc / 2,
                        y: rect.height * (0.52 + 0.3 * sin(.pi * sun)) - disc / 2, width: disc, height: disc))
                var random = Steady(seed: UInt64(scene.colors.sky))
                if scene == .city {
                    context.setFillColor(color(colors.ground[0]))
                    var x: CGFloat = 0
                    while x < rect.width {
                        let width = side * (0.07 + 0.07 * random.next())
                        context.fill(
                            CGRect(x: x, y: 0, width: width - 1, height: rect.height * (0.3 + 0.28 * random.next())))
                        x += width
                    }
                }
                for (index, ground) in colors.ground.enumerated() {
                    let base = rect.height * (0.4 - 0.13 * CGFloat(index))
                    let swing = side * (scene == .sea ? 0.012 : 0.09)
                    let shift = 6.28 * random.next()
                    let path = CGMutablePath()
                    path.move(to: .zero)
                    for step in 0...60 {
                        let x = rect.width * CGFloat(step) / 60
                        let turn = x / side * (2.2 + CGFloat(index)) + shift
                        path.addLine(to: CGPoint(x: x, y: base + swing * (sin(turn) + 0.4 * sin(turn * 2.3))))
                    }
                    path.addLine(to: CGPoint(x: rect.width, y: 0))
                    path.closeSubpath()
                    context.addPath(path)
                    context.setFillColor(color(ground))
                    context.fillPath()
                }
                if scene == .forest {
                    context.setFillColor(color(0x1B3A2F))
                    for _ in 0..<Int(14 * rect.width / side) {
                        let x = rect.width * random.next()
                        let height = side * (0.16 + 0.16 * random.next())
                        context.move(to: CGPoint(x: x - height * 0.24, y: rect.height * 0.08))
                        context.addLine(to: CGPoint(x: x, y: rect.height * 0.08 + height))
                        context.addLine(to: CGPoint(x: x + height * 0.24, y: rect.height * 0.08))
                        context.fillPath()
                    }
                }
            }
        }

        private static func draw(width: Int, height: Int, _ body: (CGContext, CGRect) -> Void) -> CGImage? {
            guard let space = CGColorSpace(name: CGColorSpace.sRGB),
                let context = CGContext(
                    data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
            else { return nil }
            body(context, CGRect(x: 0, y: 0, width: width, height: height))
            return context.makeImage()
        }

        private static func color(_ hex: UInt32, alpha: CGFloat = 1) -> CGColor {
            CGColor(
                srgbRed: CGFloat(hex >> 16 & 0xFF) / 255, green: CGFloat(hex >> 8 & 0xFF) / 255,
                blue: CGFloat(hex & 0xFF) / 255, alpha: alpha)
        }

        private static func encode(_ frames: [CGImage], as type: UTType) -> Data? {
            let data = NSMutableData()
            guard
                let destination = CGImageDestinationCreateWithData(
                    data, type.identifier as CFString, frames.count, nil)
            else { return nil }
            var properties: [CFString: Any] = [kCGImageDestinationLossyCompressionQuality: 0.85]
            if type == .gif {
                CGImageDestinationSetProperties(
                    destination,
                    [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFLoopCount: 0]] as CFDictionary)
                properties = [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFDelayTime: 0.12]]
            }
            for frame in frames { CGImageDestinationAddImage(destination, frame, properties as CFDictionary) }
            return CGImageDestinationFinalize(destination) ? data as Data : nil
        }

        /// The same numbers every time.
        private struct Steady {
            var state: UInt64
            init(seed: UInt64) { state = seed &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407 }
            mutating func next() -> CGFloat {
                state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
                return CGFloat(state >> 40) / CGFloat(1 << 24)
            }
        }

        static let cache = DebugFileCache()
    }

    /// Files already made, so a state opens without drawing its pictures again.
    nonisolated final class DebugFileCache: @unchecked Sendable {
        private let lock = NSLock()
        private var files: [String: Data] = [:]

        func value(_ key: String, _ make: () -> Data) -> Data {
            if let file = lock.withLock({ files[key] }) { return file }
            let file = make()
            lock.withLock { files[key] = file }
            return file
        }
    }
#endif
