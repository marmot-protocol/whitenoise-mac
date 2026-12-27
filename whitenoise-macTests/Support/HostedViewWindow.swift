import AppKit
import CoreML
import CryptoKit
import SwiftUI
import Synchronization
import Vision

@testable import whitenoise_mac

/// A SwiftUI view hosted in a real window placed far offscreen. Unlike `ImageRenderer`, hosting
/// runs the view's `.task`s, draws `ScrollView` content and images, and takes clicks, so a page
/// that loads its own data can be driven and drawn in the state those loads leave it in.
///
/// Main-actor only, like every AppKit drawing call.
@MainActor
final class HostedViewWindow {
    private var clickNumber = 0
    let window: NSWindow
    /// Snapshot pixels per point.
    nonisolated static let scale: CGFloat = 2

    init(_ view: some View, size: CGSize) {
        window = NSWindow(
            contentRect: CGRect(origin: CGPoint(x: -10_000, y: -10_000), size: size), styleMask: [.borderless],
            backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        // Ordering an offscreen window in and out runs AppKit's window animation on a worker thread
        // that never finishes, one per window. A full test run leaks enough of them to exhaust the
        // worker pool, and Vision's text recognition (`DrawnText`) then waits forever for a thread.
        window.animationBehavior = .none
        window.appearance = NSAppearance(named: .aqua)
        window.contentView = NSHostingView(
            rootView: view.background(WNColor.backgroundPrimary).environment(\.colorScheme, .light))
        // Ordered in, though offscreen: a window that was never ordered in delivers no clicks.
        window.orderFrontRegardless()
        window.contentView?.layoutSubtreeIfNeeded()
    }

    func close() {
        window.close()
    }

    /// Lays the view out until `predicate` holds or `timeout` passes. The views under test start
    /// their reads in their own `.task`s, which hand back no handle to await.
    func settle(timeout: Duration = .seconds(5), until predicate: () -> Bool) async -> Bool {
        let deadline = ContinuousClock.now + timeout
        while ContinuousClock.now < deadline {
            window.contentView?.layoutSubtreeIfNeeded()
            if predicate() { return true }
            try? await Task.sleep(for: .milliseconds(10))
        }
        window.contentView?.layoutSubtreeIfNeeded()
        return predicate()
    }

    /// Settles until what the window draws satisfies `predicate`, and returns that drawing.
    func settleDrawing(
        timeout: Duration = .seconds(5), until predicate: (NSBitmapImageRep) -> Bool
    ) async -> NSBitmapImageRep? {
        var latest: NSBitmapImageRep?
        let matched = await settle(timeout: timeout) {
            latest = snapshot()
            return latest.map(predicate) ?? false
        }
        return matched ? latest : nil
    }

    /// The drawing once it has stopped changing: the same inked rows and fixture pixels in five
    /// layouts in a row. For a state with no other signal, such as a list that has finished
    /// loading and now draws nothing new.
    func steadyDrawing(timeout: Duration = .seconds(5)) async -> NSBitmapImageRep? {
        var previous: (rows: Int, pixels: Int)?
        var unchanged = 0
        return await settleDrawing(timeout: timeout) { drawing in
            let current = DrawnPixels.inkedRowsAndFixturePixels(in: drawing)
            unchanged = previous.map { $0 == current } == true ? unchanged + 1 : 0
            previous = current
            return unchanged >= 4
        }
    }

    /// What the window draws now, read from its layer tree. `cacheDisplay` leaves SwiftUI's images
    /// out. `targetWindow` reads another window instead, such as the hosted view's attached sheet.
    func snapshot(of targetWindow: NSWindow? = nil) -> NSBitmapImageRep? {
        guard let view = (targetWindow ?? window).contentView, let layer = view.layer else { return nil }
        view.layoutSubtreeIfNeeded()
        view.displayIfNeeded()
        guard
            let rep = NSBitmapImageRep(
                bitmapDataPlanes: nil, pixelsWide: Int(view.bounds.width * Self.scale),
                pixelsHigh: Int(view.bounds.height * Self.scale), bitsPerSample: 8, samplesPerPixel: 4,
                hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0),
            let context = NSGraphicsContext(bitmapImageRep: rep)
        else { return nil }
        // Flipped, so row 0 of the bitmap is the top of the view, as `colorAt` reads it.
        context.cgContext.translateBy(x: 0, y: CGFloat(rep.pixelsHigh))
        context.cgContext.scaleBy(x: Self.scale, y: -Self.scale)
        // Liquid Glass draws through a backdrop layer and SDF layers, which `render(in:)` cannot
        // draw: with a backdrop in the tree the whole capture comes out blank. Those layers are
        // hidden for the capture, so everything around the glass (a list under a glass foot) is
        // still read. A tree with no backdrop is captured untouched.
        let glass = Self.containsBackdrop(layer) ? Self.glassLayers(in: layer).filter { !$0.isHidden } : []
        glass.forEach { $0.isHidden = true }
        layer.render(in: context.cgContext)
        glass.forEach { $0.isHidden = false }
        return rep
    }

    private static func glassLayers(in layer: CALayer) -> [CALayer] {
        let name = NSStringFromClass(type(of: layer))
        if name.contains("Backdrop") || name.contains("SDF") { return [layer] }
        return (layer.sublayers ?? []).flatMap(glassLayers(in:))
    }

    private static func containsBackdrop(_ layer: CALayer) -> Bool {
        NSStringFromClass(type(of: layer)).contains("Backdrop")
            || (layer.sublayers ?? []).contains(where: containsBackdrop)
    }

    /// A left click at `point`, in points from the window's top-left corner.
    func click(at point: CGPoint, in targetWindow: NSWindow? = nil) {
        let window = targetWindow ?? self.window
        guard let content = window.contentView else { return }
        let location = NSPoint(x: point.x, y: content.bounds.height - point.y)
        // Native buttons use the physical pointer position while tracking. A hit-tested button
        // in an offscreen test window can perform its normal action without moving the pointer.
        var hit = content.hitTest(content.superview?.convert(location, from: nil) ?? location)
        var tracksSynchronously = false
        while let view = hit {
            if let button = view as? NSButton {
                if button.isEnabled { button.performClick(nil) }
                return
            }
            // Stop at a SwiftUI hosting boundary (NSHostingView / CellHostingView): clicks inside
            // a SwiftUI List cell are handled by SwiftUI.AppKitGestureRecognizer rather than the
            // enclosing NSTableView's synchronous mouseDown tracking loop. Pre-posting leftMouseUp
            // to NSApp before sendEvent(down) leaves that gesture recognizer stuck in state=Began
            // on macOS 27 and drops the click.
            if NSStringFromClass(type(of: view)).contains("HostingView") {
                break
            }
            // A text view (SwiftUI's `TextEditor`) is no `NSControl`, but its mouse-down runs a
            // selection-tracking loop all the same, which waits for the release. Without the
            // pre-posted release it blocks until a real mouse event arrives: never, on a CI runner.
            if view is NSControl || view is NSText {
                tracksSynchronously = true
            }
            hit = view.superview
        }
        clickNumber += 1
        func mouseEvent(_ type: NSEvent.EventType) -> NSEvent? {
            NSEvent.mouseEvent(
                with: type, location: location, modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
                eventNumber: clickNumber, clickCount: 1, pressure: 1)
        }
        guard let down = mouseEvent(.leftMouseDown), let up = mouseEvent(.leftMouseUp) else { return }
        if tracksSynchronously {
            // Native controls may wait for the release inside their mouse-down handler. Controls
            // that don't track synchronously still need their release before the next test click.
            NSApp.postEvent(up, atStart: true)
            window.sendEvent(down)
            let peek = NSApp.nextEvent(matching: .leftMouseUp, until: .distantPast, inMode: .default, dequeue: false)
            if peek?.windowNumber == up.windowNumber, peek?.eventNumber == up.eventNumber {
                _ = NSApp.nextEvent(matching: .leftMouseUp, until: .distantPast, inMode: .default, dequeue: true)
                window.sendEvent(up)
            }
        } else {
            window.sendEvent(down)
            window.sendEvent(up)
        }
    }

    /// Moves the pointer onto `point`, in points from the window's top-left corner, for controls
    /// that a view shows only under the pointer.
    func hover(at point: CGPoint) {
        guard let content = window.contentView else { return }
        // SwiftUI answers only an event that names one of its tracking areas: by address, as AppKit does.
        for area in content.trackingAreas {
            guard
                let entered = NSEvent.enterExitEvent(
                    with: .mouseEntered, location: NSPoint(x: point.x, y: content.bounds.height - point.y),
                    modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                    windowNumber: window.windowNumber, context: nil, eventNumber: 0,
                    trackingNumber: Int(bitPattern: Unmanaged.passUnretained(area).toOpaque()), userData: nil)
            else { continue }
            content.mouseEntered(with: entered)
        }
    }

    /// Click the center of a visible label, including labels drawn by SwiftUI rather than AppKit.
    func clickLabel(_ label: String) async -> Bool {
        var point: CGPoint?
        let found = await settle {
            guard let drawing = snapshot(), let box = DrawnText.bounds(of: label, in: drawing),
                let size = window.contentView?.bounds.size
            else { return false }
            point = CGPoint(x: box.midX * size.width, y: (1 - box.midY) * size.height)
            return true
        }
        guard found, let point else { return false }
        click(at: point)
        return true
    }

    /// A click on the trailing control of a page header (`StickerPageHeader`): 14pt in from the
    /// trailing edge, centred in the header's 10pt-padded row.
    func clickHeaderTrailingControl() {
        click(at: CGPoint(x: window.frame.width - 14 - 12, y: 21))
    }

    /// A click on a page header's Back button, the leading control.
    func clickHeaderBack() {
        click(at: CGPoint(x: 14 + 11, y: 21))
    }
}

/// Pixel measures of a `HostedViewWindow` snapshot.
enum DrawnPixels {
    /// The pure magenta the render fixtures paint their images with: no chrome, text or system
    /// tint in the app draws it, so finding it means a fixture image was drawn.
    static let fixtureColor = NSColor(srgbRed: 1, green: 0, blue: 1, alpha: 1)

    /// An opaque PNG filled with `fixtureColor`.
    static func fixturePNG(side: Int = 16) -> Data? {
        guard
            let bitmap = NSBitmapImageRep(
                bitmapDataPlanes: nil, pixelsWide: side, pixelsHigh: side, bitsPerSample: 8, samplesPerPixel: 4,
                hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)
        else { return nil }
        // `setColor(_:atX:y:)` silently writes nothing across colour spaces, so paint it.
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
        fixtureColor.setFill()
        NSRect(x: 0, y: 0, width: side, height: side).fill()
        NSGraphicsContext.restoreGraphicsState()
        return bitmap.representation(using: .png, properties: [:])
    }

    /// One pixel's 8-bit RGBA, read straight from a snapshot's bytes: `colorAt` with a colour
    /// space conversion is slow enough over a whole page to stretch a test by seconds. Snapshots
    /// are meshed 8-bit RGBA, so this is exact for them.
    private struct Pixel: Equatable {
        let red: UInt8
        let green: UInt8
        let blue: UInt8
        let alpha: UInt8

        init(_ rep: NSBitmapImageRep, x: Int, y: Int) {
            guard let data = rep.bitmapData, rep.samplesPerPixel == 4, !rep.isPlanar else {
                self.init(red: 0, green: 0, blue: 0, alpha: 0)
                return
            }
            let offset = y * rep.bytesPerRow + x * 4
            self.init(red: data[offset], green: data[offset + 1], blue: data[offset + 2], alpha: data[offset + 3])
        }

        init(red: UInt8, green: UInt8, blue: UInt8, alpha: UInt8) {
            self.red = red
            self.green = green
            self.blue = blue
            self.alpha = alpha
        }

        /// The fixture's magenta at full strength. A faded (disabled) image's blend with the
        /// ground does not count.
        var isFixture: Bool { red > 216 && green < 51 && blue > 216 && alpha > 216 }

        var brightness: Int { Int(max(red, green, blue)) }

        /// Visibly different from `ground`: brighter or darker, or more or less opaque.
        func isInk(on ground: Pixel) -> Bool {
            abs(brightness - ground.brightness) > 20 || abs(Int(alpha) - Int(ground.alpha)) > 20
        }
    }

    /// How many pixels, sampling every other column and row, are the fixture's magenta.
    static func fixturePixels(in rep: NSBitmapImageRep) -> Int {
        var count = 0
        for y in stride(from: 0, to: rep.pixelsHigh, by: 2) {
            for x in stride(from: 0, to: rep.pixelsWide, by: 2) where Pixel(rep, x: x, y: y).isFixture { count += 1 }
        }
        return count
    }

    /// Where the topmost, then leftmost, fixture image at or below `top` (in points) was drawn,
    /// as a point from the top-left corner a few pixels inside the image, so a click there lands
    /// on it.
    static func firstFixturePoint(in rep: NSBitmapImageRep, below top: CGFloat = 0) -> CGPoint? {
        for y in stride(from: Int(top * HostedViewWindow.scale), to: rep.pixelsHigh, by: 2) {
            for x in stride(from: 0, to: rep.pixelsWide, by: 2) where Pixel(rep, x: x, y: y).isFixture {
                return CGPoint(
                    x: CGFloat(x + 8) / HostedViewWindow.scale, y: CGFloat(y + 8) / HostedViewWindow.scale)
            }
        }
        return nil
    }

    /// Whether `count` is `expected` give or take 10%, for fixture pixels lost to an image's
    /// anti-aliased edges.
    static func isAbout(_ count: Int, _ expected: Int) -> Bool {
        abs(count - expected) <= expected / 10
    }

    /// Whether row `y` carries anything besides the ground, read at the bottom-left corner.
    private static func isInked(_ rep: NSBitmapImageRep, row y: Int) -> Bool {
        let ground = Pixel(rep, x: 1, y: rep.pixelsHigh - 2)
        return stride(from: 0, to: rep.pixelsWide, by: 3).contains { Pixel(rep, x: $0, y: y).isInk(on: ground) }
    }

    /// The lowest pixel row carrying anything besides the ground: where a page's content ends.
    static func lastInkedRow(_ rep: NSBitmapImageRep) -> Int {
        (0..<rep.pixelsHigh).last { isInked(rep, row: $0) } ?? 0
    }

    /// Pixel rows carrying anything besides the ground, a measure of how much a view drew.
    static func inkedRows(_ rep: NSBitmapImageRep) -> Int {
        (0..<rep.pixelsHigh).count { isInked(rep, row: $0) }
    }

    /// Computes both `inkedRows` and `fixturePixels` in a single pass over the bitmap buffer so
    /// `steadyDrawing` does not scan the RGBA backing store twice per layout tick.
    static func inkedRowsAndFixturePixels(in rep: NSBitmapImageRep) -> (rows: Int, pixels: Int) {
        guard let data = rep.bitmapData, rep.samplesPerPixel == 4, !rep.isPlanar, rep.pixelsHigh > 0,
            rep.pixelsWide > 0
        else {
            return (0, 0)
        }
        let width = rep.pixelsWide
        let height = rep.pixelsHigh
        let strideBytes = rep.bytesPerRow
        let ground = Pixel(rep, x: min(1, width - 1), y: max(0, height - 2))
        var rows = 0
        var fixtureCount = 0

        for y in 0..<height {
            let rowBase = y * strideBytes
            let sampleFixtures = (y & 1) == 0
            var rowInked = false

            if sampleFixtures {
                for x in stride(from: 0, to: width, by: 2) {
                    let offset = rowBase + x * 4
                    let pixel = Pixel(
                        red: data[offset], green: data[offset + 1], blue: data[offset + 2], alpha: data[offset + 3])
                    if pixel.isFixture { fixtureCount += 1 }
                }
            }
            for x in stride(from: 0, to: width, by: 3) {
                let offset = rowBase + x * 4
                let pixel = Pixel(
                    red: data[offset], green: data[offset + 1], blue: data[offset + 2], alpha: data[offset + 3])
                if pixel.isInk(on: ground) {
                    rowInked = true
                    break
                }
            }
            if rowInked { rows += 1 }
        }
        return (rows, fixtureCount)
    }
}

/// Text read back out of a `HostedViewWindow` snapshot. For copy that must be on screen, such as a
/// privacy disclosure, where how much a view drew cannot tell one sentence from another.
enum DrawnText {
    /// A single Vision-recognized line and its normalized bounding box (origin at lower left).
    struct PositionedLine: Equatable, Sendable {
        let text: String
        let box: CGRect
    }

    /// Whether `phrase` was drawn, ignoring case, spacing (Vision can join adjacent words), whether its
    /// apostrophes are typographic, and the narrow glyphs recognition confuses in small type.
    ///
    /// Runs Vision's `.fast` level first (~5x faster on CPU than `.accurate`) and falls back to
    /// `.accurate` only on a miss, keeping full accuracy while avoiding `.accurate` on matches.
    static func contains(_ phrase: String, in rep: NSBitmapImageRep) -> Bool {
        let target = normalized(phrase)
        return entry(in: rep, level: .fast).contains(target)
            || entry(in: rep, level: .accurate).contains(target)
    }

    static func contains(_ phrase: String, in lines: [PositionedLine]) -> Bool {
        makeReading(observations: [], lines: lines).contains(normalized(phrase))
    }

    /// Every line Vision recognizes in reading order, grouped into visually separated columns so a
    /// neighboring pane (for example "No Chat Selected" beside a narrow sidebar) cannot splice into
    /// a wrapped sentence.
    static func recognized(in rep: NSBitmapImageRep, level: VNRequestTextRecognitionLevel = .accurate) -> String {
        entry(in: rep, level: level).joinedText
    }

    static func recognized(from lines: [PositionedLine]) -> String {
        makeReading(observations: [], lines: lines).joinedText
    }

    /// Partitions recognized lines along clear vertical column gutters so each pane's wrapped lines
    /// stay contiguous. When a full-width bar (such as a toolbar) bridges columns below it, splits
    /// horizontal bands separated by more than `1.2x` line height only if doing so uncovers a
    /// vertical column split underneath.
    static func readingOrderBlocks(from lines: [PositionedLine]) -> [[PositionedLine]] {
        guard lines.count > 1 else { return lines.isEmpty ? [] : [lines] }

        let columns = splitVerticalColumns(lines)
        if columns.count > 1 {
            return columns.flatMap { readingOrderBlocks(from: $0) }
        }

        let bands = splitHorizontalBands(lines)
        if bands.count > 1 {
            let subBlocks = bands.flatMap { readingOrderBlocks(from: $0) }
            if subBlocks.count > bands.count {
                return subBlocks
            }
        }

        return [lines]
    }

    /// The center of a recognized line containing the word, in the window's top-left coordinate space.
    static func center(of word: String, in rep: NSBitmapImageRep) -> CGPoint? {
        let target = normalized(word)
        for level in [VNRequestTextRecognitionLevel.fast, .accurate] {
            let hit = observations(in: rep, level: level).first { line in
                line.topCandidates(1).first.map { normalized($0.string).contains(target) } == true
            }
            if let box = hit?.boundingBox {
                return CGPoint(
                    x: box.midX * CGFloat(rep.pixelsWide) / HostedViewWindow.scale,
                    y: (1 - box.midY) * CGFloat(rep.pixelsHigh) / HostedViewWindow.scale)
            }
        }
        return nil
    }

    /// Vision reports normalized rectangles with the origin at the image’s lower left.
    static func bounds(of label: String, in rep: NSBitmapImageRep) -> CGRect? {
        let target = normalized(label)
        for level: VNRequestTextRecognitionLevel in [.fast, .accurate] {
            if let observation = observations(in: rep, level: level).first(where: {
                $0.topCandidates(1).first.map { normalized($0.string) == target } == true
            }) {
                return observation.boundingBox
            }
        }
        return nil
    }

    /// What was read in the pictures seen so far. Tests look for several phrases in one drawing and wait
    /// by drawing until something changes, so about half of all pictures come up again. Vision finds the
    /// same text in one each time and takes as long as the first time.
    private static let readings = Mutex<[Picture: Reading]>([:])

    private struct Reading {
        let observations: [VNRecognizedTextObservation]
        let joinedText: String
        let normalizedBlocks: [String]

        func contains(_ normalizedTarget: String) -> Bool {
            normalizedBlocks.contains { $0.contains(normalizedTarget) }
        }
    }

    private struct Picture: Hashable {
        let pixels: SHA256Digest
        let width: Int
        let level: VNRequestTextRecognitionLevel
    }

    private static func makeReading(
        observations: [VNRecognizedTextObservation], lines: [PositionedLine]
    ) -> Reading {
        let blockTexts = readingOrderBlocks(from: lines)
            .map(rowMajorText(from:))
            .filter { !$0.isEmpty }
        return Reading(
            observations: observations,
            joinedText: blockTexts.joined(separator: " "),
            normalizedBlocks: blockTexts.map(normalized))
    }

    private static func rowMajorText(from lines: [PositionedLine]) -> String {
        // Vision's boxes are normalized with the origin at the bottom left; a row is the band of
        // height one hundredth of the image its line's middle falls in.
        let ordered = lines.sorted { lhs, rhs in
            let lhsRow = Int((1 - lhs.box.midY) * 100)
            let rhsRow = Int((1 - rhs.box.midY) * 100)
            return lhsRow != rhsRow ? lhsRow < rhsRow : lhs.box.minX < rhs.box.minX
        }
        return ordered.map(\.text).joined(separator: " ")
    }

    private static func splitVerticalColumns(_ lines: [PositionedLine]) -> [[PositionedLine]] {
        let byX = lines.sorted { lhs, rhs in
            lhs.box.minX != rhs.box.minX ? lhs.box.minX < rhs.box.minX : lhs.box.midY > rhs.box.midY
        }
        var columns: [[PositionedLine]] = []
        var current: [PositionedLine] = [byX[0]]
        var currentMaxX = byX[0].box.maxX
        for line in byX.dropFirst() {
            if line.box.minX - currentMaxX >= 0.04 {
                columns.append(current)
                current = [line]
                currentMaxX = line.box.maxX
            } else {
                current.append(line)
                currentMaxX = max(currentMaxX, line.box.maxX)
            }
        }
        columns.append(current)
        return columns
    }

    private static func splitHorizontalBands(_ lines: [PositionedLine]) -> [[PositionedLine]] {
        let byTop = lines.sorted { lhs, rhs in
            lhs.box.maxY != rhs.box.maxY ? lhs.box.maxY > rhs.box.maxY : lhs.box.minX < rhs.box.minX
        }
        var bands: [[PositionedLine]] = []
        var current: [PositionedLine] = [byTop[0]]
        var lowestMinY = byTop[0].box.minY
        var maxLineHeight = byTop[0].box.height
        for line in byTop.dropFirst() {
            let verticalGap = lowestMinY - line.box.maxY
            if verticalGap > max(maxLineHeight, line.box.height) * 1.2 {
                bands.append(current)
                current = [line]
                lowestMinY = line.box.minY
                maxLineHeight = line.box.height
            } else {
                current.append(line)
                lowestMinY = min(lowestMinY, line.box.minY)
                maxLineHeight = max(maxLineHeight, line.box.height)
            }
        }
        bands.append(current)
        return bands
    }

    private static func entry(
        in rep: NSBitmapImageRep, level: VNRequestTextRecognitionLevel
    ) -> Reading {
        guard let bytes = rep.bitmapData else {
            return Reading(observations: [], joinedText: "", normalizedBlocks: [])
        }
        let pixels = UnsafeRawBufferPointer(start: bytes, count: rep.bytesPerRow * rep.pixelsHigh)
        let picture = Picture(pixels: SHA256.hash(data: pixels), width: rep.pixelsWide, level: level)
        if let known = readings.withLock({ $0[picture] }) { return known }
        // A pass that failed is not remembered: the next look tries again.
        guard let found = read(rep, level: level) else {
            return Reading(observations: [], joinedText: "", normalizedBlocks: [])
        }
        let lines = found.compactMap { observation -> PositionedLine? in
            guard let text = observation.topCandidates(1).first?.string else { return nil }
            return PositionedLine(text: text, box: observation.boundingBox)
        }
        let reading = makeReading(observations: found, lines: lines)
        readings.withLock { $0[picture] = reading }
        return reading
    }

    static func observations(
        in rep: NSBitmapImageRep, level: VNRequestTextRecognitionLevel = .accurate
    ) -> [VNRecognizedTextObservation] {
        entry(in: rep, level: level).observations
    }

    private static func read(
        _ rep: NSBitmapImageRep, level: VNRequestTextRecognitionLevel
    ) -> [VNRecognizedTextObservation]? {
        guard let image = rep.cgImage else { return nil }
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = level
        request.usesLanguageCorrection = false
        // Virtualized macOS 27 runners expose no Apple Neural Engine; pinning compute stages to CPU
        // avoids Vision's E5RT text detector failing with CRImageReaderError 1.
        if let stageDevices = try? request.supportedComputeStageDevices {
            for (stage, devices) in stageDevices {
                if let cpu = devices.first(where: {
                    if case .cpu = $0 { return true }
                    return false
                }) {
                    request.setComputeDevice(cpu, for: stage)
                }
            }
        }
        try? VNImageRequestHandler(cgImage: image).perform([request])
        return request.results
    }

    /// Vertical strokes that recognition swaps in 10-point type: CI's runner read "reviewed by
    /// White Noise" as "revlewed by White Nolse". Folded to one letter on both sides of a match.
    private static let narrowGlyphs: Set<Character> = ["i", "l", "1", "|"]

    private static func normalized(_ text: String) -> String {
        let folded = text.lowercased().replacingOccurrences(of: "…", with: "...")
            .replacingOccurrences(of: "\u{2019}", with: "'")
            .replacingOccurrences(of: "\u{2018}", with: "'")
            .map { narrowGlyphs.contains($0) ? "i" : $0 }
        return String(folded).split(whereSeparator: \.isWhitespace).joined()
    }
}
