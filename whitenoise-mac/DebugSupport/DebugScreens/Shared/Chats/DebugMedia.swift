// coverage:ignore-file
//
//  DebugMedia.swift
//
//  The photos, videos, voice messages and files in the made-up chats, made here and served by the
//  made-up runtime.
//

#if DEBUG
    import AVFoundation
    import MarmotKit

    nonisolated struct DebugMedia {
        let fileName: String
        let mediaType: String
        /// Made when a chat first needs it: the list of states names every one of them.
        private let bytes: Bytes
        var data: Data { bytes.value }
        /// What MarmotKit finds the bytes to be, whatever the sender said.
        let kind: AttachmentKindFfi
        let openClass: AttachmentOpenClassFfi
        var size: (width: Int, height: Int)?
        /// Tells apart two attachments with the same content.
        var copy = 0
        /// Whether its download works.
        var isAvailable = true
        var declaredMatch: AttachmentDeclaredMatchFfi?

        /// A picture, video or sound that can't be downloaded any more.
        var unavailable: DebugMedia {
            var media = self
            media.isAvailable = false
            media.copy += 1_000
            return media
        }

        init(
            fileName: String, mediaType: String, data: @autoclosure @escaping () -> Data, kind: AttachmentKindFfi,
            openClass: AttachmentOpenClassFfi, size: (width: Int, height: Int)? = nil,
            declaredMatch: AttachmentDeclaredMatchFfi? = nil
        ) {
            self.fileName = fileName
            self.mediaType = mediaType
            bytes = Bytes(make: data)
            self.kind = kind
            self.openClass = openClass
            self.size = size
            self.declaredMatch = declaredMatch
        }

        private final class Bytes: @unchecked Sendable {
            private let lock = NSLock()
            private var make: (() -> Data)?
            private var made = Data()

            init(make: @escaping () -> Data) { self.make = make }

            var value: Data {
                lock.withLock {
                    if let make {
                        made = make()
                        self.make = nil
                    }
                    return made
                }
            }
        }

        // MARK: - Kinds

        static func photo(_ scene: DebugPictures.Scene, _ width: Int = 1_200, _ height: Int = 900) -> DebugMedia {
            DebugMedia(
                fileName: "\(scene.rawValue)-\(width)x\(height).jpg", mediaType: "image/jpeg",
                data: DebugPictures.jpeg(scene, width: width, height: height), kind: .jpeg, openClass: .media,
                size: (width, height))
        }

        static func gif(_ scene: DebugPictures.Scene = .sunset) -> DebugMedia {
            DebugMedia(
                fileName: "\(scene.rawValue).gif", mediaType: "image/gif",
                data: DebugPictures.gif(scene, width: 360, height: 240), kind: .gif, openClass: .media,
                size: (360, 240))
        }

        static func video(
            _ scene: DebugPictures.Scene = .sea, _ width: Int = 640, _ height: Int = 360, seconds: Double = 4
        ) -> DebugMedia {
            DebugMedia(
                fileName: "\(scene.rawValue).mp4", mediaType: "video/mp4",
                data: DebugPictures.cache.value("video-\(scene.rawValue)-\(width)x\(height)-\(seconds)") {
                    film(scene, width: width, height: height, seconds: seconds) ?? Data()
                }, kind: .mp4, openClass: .media, size: (width, height))
        }

        static func voice(seconds: Double = 8) -> DebugMedia {
            DebugMedia(
                fileName: "voice-\(Int(1_700_000_000 + seconds * 10)).wav", mediaType: "audio/wav",
                data: DebugPictures.cache.value("sound-\(seconds)") { sound(seconds: seconds) }, kind: .wave,
                openClass: .media)
        }

        /// A voice message without a sound, for a state that plays it as it opens.
        static func silence(seconds: Double = 8) -> DebugMedia {
            let voice = voice(seconds: seconds)
            func quiet() -> Data {
                var data = voice.data
                // After the WAV header.
                data.resetBytes(in: 44..<data.count)
                return data
            }
            return DebugMedia(
                fileName: voice.fileName, mediaType: voice.mediaType, data: quiet(), kind: voice.kind,
                openClass: voice.openClass)
        }

        static func song(_ name: String = "Morning Tape 04.wav", seconds: Double = 63) -> DebugMedia {
            DebugMedia(
                fileName: name, mediaType: "audio/wav",
                data: DebugPictures.cache.value("sound-\(seconds)") { sound(seconds: seconds) }, kind: .wave,
                openClass: .media)
        }

        static func pdf(_ name: String = "Reading list.pdf") -> DebugMedia {
            DebugMedia(
                fileName: name, mediaType: "application/pdf",
                data: DebugPictures.cache.value("pdf") { page() }, kind: .pdf, openClass: .document)
        }

        static func text(_ name: String = "Packing list.txt") -> DebugMedia {
            DebugMedia(
                fileName: name, mediaType: "text/plain", data: Data("Tent\nRope\nTwo torches\nCoffee\n".utf8),
                kind: .plainText, openClass: .document)
        }

        static func zip(_ name: String = "Prints.zip") -> DebugMedia {
            DebugMedia(
                fileName: name, mediaType: "application/zip",
                data: Data([0x50, 0x4B, 0x05, 0x06] + [UInt8](repeating: 0, count: 18)), kind: .zip,
                openClass: .archive)
        }

        /// Any other file: the name, the type its sender gave it, and what it really is.
        static func file(
            _ name: String, _ mediaType: String, kind: AttachmentKindFfi = .unknown,
            openClass: AttachmentOpenClassFfi = .document,
            data: @autoclosure @escaping () -> Data = Data("White Noise".utf8)
        ) -> DebugMedia {
            DebugMedia(fileName: name, mediaType: mediaType, data: data(), kind: kind, openClass: openClass)
        }

        // MARK: - For the runtime

        var reference: MediaAttachmentReferenceFfi {
            let digest = MessageMediaDiskCacheKey.plaintextDigest(for: isAvailable ? data : data + Data([1]))
            let ciphertext = MessageMediaDiskCacheKey.plaintextDigest(for: Data("\(fileName)-\(copy)".utf8))
            return MediaAttachmentReferenceFfi(
                locators: [MediaLocatorFfi(kind: "blossom", value: "https://media.invalid/\(ciphertext)")],
                ciphertextSha256: ciphertext,
                plaintextSha256: digest,
                nonceHex: String(ciphertext.prefix(24)),
                fileName: fileName,
                mediaType: mediaType,
                version: .v1,
                sourceEpoch: 1,
                dim: size.map { "\($0.width)x\($0.height)" },
                thumbhash: nil)
        }

        /// What `downloadMedia` answers.
        var download: MediaDownloadResultFfi {
            MediaDownloadResultFfi(
                plaintext: data, fileName: fileName, mediaType: mediaType, sizeBytes: UInt64(data.count),
                verification: AttachmentVerificationFfi(
                    kind: kind, declaredMediaType: mediaType,
                    declaredMatch: declaredMatch ?? (kind == .unknown ? .unrecognized : .matches), openClass: openClass,
                    fileName: fileName))
        }

        // MARK: - Making them

        /// A voice-like hum as an uncompressed sound file.
        private static func sound(seconds: Double) -> Data {
            let rate = 16_000
            let count = Int(Double(rate) * seconds)
            var file = Data()
            func add<Value: FixedWidthInteger>(_ value: Value) {
                withUnsafeBytes(of: value.littleEndian) { file.append(contentsOf: $0) }
            }
            file.append(contentsOf: "RIFF".utf8)
            add(UInt32(36 + count * 2))
            file.append(contentsOf: "WAVEfmt ".utf8)
            add(UInt32(16))
            add(UInt16(1))
            add(UInt16(1))
            add(UInt32(rate))
            add(UInt32(rate * 2))
            add(UInt16(2))
            add(UInt16(16))
            file.append(contentsOf: "data".utf8)
            add(UInt32(count * 2))
            for index in 0..<count {
                let time = Double(index) / Double(rate)
                let syllable = abs(sin(8.2 * time) * cos(2.2 * time)) * (0.6 + 0.4 * sin(0.9 * time))
                let tone = 0.65 * sin(2 * .pi * 210 * time) + 0.35 * sin(2 * .pi * 315 * time)
                add(Int16(9_000 * max(0, syllable) * tone))
            }
            return file
        }

        private static func page() -> Data {
            let data = NSMutableData()
            var box = CGRect(x: 0, y: 0, width: 420, height: 595)
            guard let consumer = CGDataConsumer(data: data),
                let context = CGContext(consumer: consumer, mediaBox: &box, nil)
            else { return Data() }
            context.beginPDFPage(nil)
            context.setFillColor(gray: 0.15, alpha: 1)
            context.fill(CGRect(x: 40, y: 520, width: 200, height: 14))
            context.setFillColor(gray: 0.7, alpha: 1)
            for line in 0..<18 {
                context.fill(CGRect(x: 40, y: 480 - line * 22, width: line % 5 == 4 ? 180 : 340, height: 7))
            }
            context.endPDFPage()
            context.closePDF()
            return data as Data
        }

        /// A short clip: the sun crosses the sky. Waits for the encoder, which takes a moment the first time.
        private static func film(
            _ scene: DebugPictures.Scene, width: Int, height: Int, seconds: Double
        ) -> Data? {
            let url = FileManager.default.temporaryDirectory
                .appendingPathComponent("whitenoise-debug-\(UUID().uuidString).mp4")
            defer { try? FileManager.default.removeItem(at: url) }
            guard let writer = try? AVAssetWriter(outputURL: url, fileType: .mp4) else { return nil }
            let input = AVAssetWriterInput(
                mediaType: .video,
                outputSettings: [
                    AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: width, AVVideoHeightKey: height,
                ])
            input.expectsMediaDataInRealTime = false
            let frames = AVAssetWriterInputPixelBufferAdaptor(
                assetWriterInput: input,
                sourcePixelBufferAttributes: [
                    kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32ARGB,
                    kCVPixelBufferWidthKey as String: width, kCVPixelBufferHeightKey as String: height,
                ])
            writer.add(input)
            guard writer.startWriting() else { return nil }
            writer.startSession(atSourceTime: .zero)
            let count = Int(seconds * 12)
            for index in 0..<count {
                var waits = 0
                while !input.isReadyForMoreMediaData, waits < 400 {
                    usleep(5_000)
                    waits += 1
                }
                let sun = 0.1 + 0.8 * CGFloat(index) / CGFloat(max(1, count - 1))
                var buffer: CVPixelBuffer?
                CVPixelBufferCreate(nil, width, height, kCVPixelFormatType_32ARGB, nil, &buffer)
                guard input.isReadyForMoreMediaData, let buffer,
                    let picture = DebugPictures.image(scene, width: width, height: height, sun: sun)
                else { return nil }
                CVPixelBufferLockBaseAddress(buffer, [])
                CGContext(
                    data: CVPixelBufferGetBaseAddress(buffer), width: width, height: height, bitsPerComponent: 8,
                    bytesPerRow: CVPixelBufferGetBytesPerRow(buffer), space: CGColorSpaceCreateDeviceRGB(),
                    bitmapInfo: CGImageAlphaInfo.noneSkipFirst.rawValue
                )?.draw(picture, in: CGRect(x: 0, y: 0, width: width, height: height))
                CVPixelBufferUnlockBaseAddress(buffer, [])
                frames.append(buffer, withPresentationTime: CMTime(value: CMTimeValue(index), timescale: 12))
            }
            input.markAsFinished()
            let finished = DispatchSemaphore(value: 0)
            writer.finishWriting { finished.signal() }
            guard finished.wait(timeout: .now() + 5) == .success else { return nil }
            return try? Data(contentsOf: url)
        }
    }
#endif
