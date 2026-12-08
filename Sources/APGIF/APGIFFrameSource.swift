import ImageIO
import UniformTypeIdentifiers

enum APGIFError: LocalizedError {
    case invalidGIF, unsupportedReplacement, frameDecodeFailed

    var errorDescription: String? {
        switch self {
        case .invalidGIF: return "The GIF has an invalid header, canvas, or frame timeline."
        case .unsupportedReplacement: return "GIF does not expose replacement resources."
        case .frameDecodeFailed: return "An image in the GIF timeline could not be decoded."
        }
    }
}

actor APGIFFrameSource {
    let endTimes: [TimeInterval]
    private let source: CGImageSource

    init(fileURL: URL) throws {
        let options = [kCGImageSourceShouldCache: false] as CFDictionary
        guard let source = CGImageSourceCreateWithURL(fileURL as CFURL, options),
              CGImageSourceGetType(source) as String? == UTType.gif.identifier else {
            throw APGIFError.invalidGIF
        }
        let count = CGImageSourceGetCount(source)
        guard (1...20_000).contains(count) else { throw APGIFError.invalidGIF }
        // A partial first frame can be smaller than the logical screen. Check the
        // GIF header even when ImageIO supplies dimensions for that frame.
        let header = try FileHandle(forReadingFrom: fileURL)
        defer { try? header.close() }
        guard let bytes = try header.read(upToCount: 10).map(Array.init), bytes.count == 10,
              Self.validSize(width: Int(bytes[6]) | Int(bytes[7]) << 8,
                             height: Int(bytes[8]) | Int(bytes[9]) << 8) else {
            throw APGIFError.invalidGIF
        }

        let canvas = CGImageSourceCopyProperties(source, nil) as? [CFString: Any]
        let firstFrame = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        guard let width = (canvas?[kCGImagePropertyPixelWidth] as? Int)
                  ?? (firstFrame?[kCGImagePropertyPixelWidth] as? Int),
              let height = (canvas?[kCGImagePropertyPixelHeight] as? Int)
                  ?? (firstFrame?[kCGImagePropertyPixelHeight] as? Int),
              Self.validSize(width: width, height: height) else { throw APGIFError.invalidGIF }

        var endTimes: [TimeInterval] = []
        endTimes.reserveCapacity(count)
        var elapsed: TimeInterval = 0
        for index in 0..<count {
            try Task.checkCancellation()
            let properties = index == 0 ? firstFrame
                : CGImageSourceCopyPropertiesAtIndex(source, index, nil) as? [CFString: Any]
            let gif = properties?[kCGImagePropertyGIFDictionary] as? [CFString: Any]
            let time = (gif?[kCGImagePropertyGIFUnclampedDelayTime] as? Double)
                ?? (gif?[kCGImagePropertyGIFDelayTime] as? Double) ?? 0.1
            elapsed += time.isFinite && time >= 0.02 ? time : 0.1
            endTimes.append(elapsed)
        }
        self.source = source
        self.endTimes = endTimes
    }

    private static func validSize(width: Int, height: Int) -> Bool {
        (1...8_192).contains(width) && (1...8_192).contains(height) && width * height <= 16_777_216
    }

    func frame(at index: Int) throws -> CGImage {
        try Task.checkCancellation()
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceThumbnailMaxPixelSize: 2_048,
            kCGImageSourceShouldCacheImmediately: true
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, index, options as CFDictionary) else {
            throw APGIFError.frameDecodeFailed
        }
        return image
    }
}
