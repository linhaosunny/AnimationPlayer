import CoreGraphics
import Foundation

/// Parsed SVGA movie, shared by the 1.x (JSON `movie.spec`) and 2.x (`movie.binary`) loaders.
public struct APSVGATransform: Equatable, Sendable {
    public var a: CGFloat
    public var b: CGFloat
    public var c: CGFloat
    public var d: CGFloat
    public var tx: CGFloat
    public var ty: CGFloat

    public init(a: CGFloat = 1, b: CGFloat = 0, c: CGFloat = 0, d: CGFloat = 1, tx: CGFloat = 0, ty: CGFloat = 0) {
        self.a = a
        self.b = b
        self.c = c
        self.d = d
        self.tx = tx
        self.ty = ty
    }

    public var affine: CGAffineTransform {
        CGAffineTransform(a: a, b: b, c: c, d: d, tx: tx, ty: ty)
    }
}

public struct APSVGARect: Equatable, Sendable {
    public var x: CGFloat
    public var y: CGFloat
    public var width: CGFloat
    public var height: CGFloat

    public init(x: CGFloat = 0, y: CGFloat = 0, width: CGFloat = 0, height: CGFloat = 0) {
        self.x = x
        self.y = y
        self.width = width
        self.height = height
    }

    public var rect: CGRect { CGRect(x: x, y: y, width: width, height: height) }
}

/// RGBA components in 0...1, matching both the JSON array and the protobuf color message.
public struct APSVGAColor: Sendable {
    public var red: CGFloat
    public var green: CGFloat
    public var blue: CGFloat
    public var alpha: CGFloat

    public init(red: CGFloat, green: CGFloat, blue: CGFloat, alpha: CGFloat) {
        self.red = red
        self.green = green
        self.blue = blue
        self.alpha = alpha
    }
}

public enum APSVGALineCap: Int32, Sendable { case butt = 0, round = 1, square = 2 }
public enum APSVGALineJoin: Int32, Sendable { case miter = 0, round = 1, bevel = 2 }

public enum APSVGAShapeGeometry: Sendable {
    case path(String)
    case rect(x: CGFloat, y: CGFloat, width: CGFloat, height: CGFloat, cornerRadius: CGFloat)
    case ellipse(x: CGFloat, y: CGFloat, radiusX: CGFloat, radiusY: CGFloat)
    /// Reuse the previous rendered vector frame.
    case keep
}

public struct APSVGAShape: Sendable {
    public var geometry: APSVGAShapeGeometry
    public var fill: APSVGAColor?
    public var stroke: APSVGAColor?
    public var strokeWidth: CGFloat
    public var lineCap: APSVGALineCap
    public var lineJoin: APSVGALineJoin
    public var miterLimit: CGFloat
    public var lineDashI: CGFloat
    public var lineDashII: CGFloat
    public var lineDashIII: CGFloat
    public var transform: APSVGATransform?

    public init(
        geometry: APSVGAShapeGeometry,
        fill: APSVGAColor? = nil,
        stroke: APSVGAColor? = nil,
        strokeWidth: CGFloat = 0,
        lineCap: APSVGALineCap = .butt,
        lineJoin: APSVGALineJoin = .miter,
        miterLimit: CGFloat = 4,
        lineDashI: CGFloat = 0,
        lineDashII: CGFloat = 0,
        lineDashIII: CGFloat = 0,
        transform: APSVGATransform? = nil
    ) {
        self.geometry = geometry
        self.fill = fill
        self.stroke = stroke
        self.strokeWidth = strokeWidth
        self.lineCap = lineCap
        self.lineJoin = lineJoin
        self.miterLimit = miterLimit
        self.lineDashI = lineDashI
        self.lineDashII = lineDashII
        self.lineDashIII = lineDashIII
        self.transform = transform
    }
}

public struct APSVGAFrame: Sendable {
    public var alpha: CGFloat
    public var layout: APSVGARect
    public var transform: APSVGATransform
    public var clipPath: String?
    public var shapes: [APSVGAShape]

    public init(
        alpha: CGFloat = 0,
        layout: APSVGARect = APSVGARect(),
        transform: APSVGATransform = APSVGATransform(),
        clipPath: String? = nil,
        shapes: [APSVGAShape] = []
    ) {
        self.alpha = alpha
        self.layout = layout
        self.transform = transform
        self.clipPath = clipPath
        self.shapes = shapes
    }

    public var isKeepFrame: Bool {
        if case .keep = shapes.first?.geometry { return true }
        return false
    }

    /// Minimum x/y of the layout rect transformed by the frame transform, used for layer positioning.
    public var transformedMinimum: CGPoint {
        let transform = transform.affine
        let origin = layout.rect.origin
        let size = layout.rect.size
        let corners = [
            CGPoint(x: origin.x, y: origin.y).applying(transform),
            CGPoint(x: origin.x + size.width, y: origin.y).applying(transform),
            CGPoint(x: origin.x, y: origin.y + size.height).applying(transform),
            CGPoint(x: origin.x + size.width, y: origin.y + size.height).applying(transform),
        ]
        let x = corners.reduce(CGFloat.greatestFiniteMagnitude) { min($0, $1.x) }
        let y = corners.reduce(CGFloat.greatestFiniteMagnitude) { min($0, $1.y) }
        return CGPoint(x: x, y: y)
    }
}

public struct APSVGASprite: Sendable {
    public var imageKey: String?
    public var matteKey: String?
    public var frames: [APSVGAFrame]

    public init(imageKey: String? = nil, matteKey: String? = nil, frames: [APSVGAFrame] = []) {
        self.imageKey = imageKey
        self.matteKey = matteKey
        self.frames = frames
    }
}

public struct APSVGAAudio: Sendable {
    public var audioKey: String
    public var startFrame: Int
    public var endFrame: Int
    /// Milliseconds into the audio byte stream.
    public var startTime: Int
    public var totalTime: Int

    public init(audioKey: String, startFrame: Int, endFrame: Int, startTime: Int, totalTime: Int) {
        self.audioKey = audioKey
        self.startFrame = startFrame
        self.endFrame = endFrame
        self.startTime = startTime
        self.totalTime = totalTime
    }
}

/// Decoded, render-ready movie. Image keys are stored with the file extension removed,
/// which is how sprites reference bitmaps in both file versions.
public final class APSVGADocument: @unchecked Sendable {
    public let size: CGSize
    public let fps: Int
    public let frames: Int
    public let images: [String: CGImage]
    public let sprites: [APSVGASprite]
    public let audios: [APSVGAAudio]
    public let audioData: [String: Data]

    public init(
        size: CGSize,
        fps: Int,
        frames: Int,
        images: [String: CGImage],
        sprites: [APSVGASprite],
        audios: [APSVGAAudio],
        audioData: [String: Data]
    ) {
        self.size = size
        self.fps = fps
        self.frames = frames
        self.images = images
        self.sprites = sprites
        self.audios = audios
        self.audioData = audioData
    }

    public var duration: TimeInterval {
        guard fps > 0, frames > 0 else { return 0 }
        return TimeInterval(frames) / TimeInterval(fps)
    }

    /// Bitmap keys ordered deterministically for `.imageIndex` replacements.
    public var orderedImageKeys: [String] {
        images.keys.sorted()
    }
}

public enum APSVGAError: Error, LocalizedError, Sendable {
    case unreadableFile
    case corruptContainer(String)
    case corruptMovie(String)
    case unsupportedReplacement(String)
    case undecodableImage(String)

    public var errorDescription: String? {
        switch self {
        case .unreadableFile: return "The SVGA file could not be read."
        case .corruptContainer(let detail): return "The SVGA container is corrupt: \(detail)"
        case .corruptMovie(let detail): return "The SVGA movie payload is corrupt: \(detail)"
        case .unsupportedReplacement(let detail): return "Unsupported SVGA replacement: \(detail)"
        case .undecodableImage(let key): return "The SVGA bitmap \"\(key)\" could not be decoded."
        }
    }
}
