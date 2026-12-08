import CoreGraphics
import Foundation

/// Wire-format reader for the SVGA 2.x `movie.binary` protobuf payload.
/// The schema (verified against the public 2.5.7 engine archive) uses proto2 optional
/// scalar fields, so absent entries simply keep their defaults.
enum APSVGAProtobuf {
    /// Protobuf ShapeType: shape=0, rect=1, ellipse=2, keep=3.
    private enum ShapeType: Int32 {
        case shape = 0, rect = 1, ellipse = 2, keep = 3
    }

    /// MovieEntity: version=1, params=2, images=3 (map), sprites=4, audios=5.
    static func movie(from data: Data, zip: APSVGAZipArchive?) throws -> APSVGADocument {
        var reader = Reader(data: data)
        var width: CGFloat?
        var height: CGFloat?
        var fps = 0
        var frames = 0
        var imageEntries: [String: APSVGAResource.Payload] = [:]
        var sprites: [APSVGASprite] = []
        var audios: [APSVGAAudio] = []

        while let field = reader.nextField() {
            switch field.number {
            case 1:
                _ = try reader.string() // version, informational only
            case 2:
                let payload = try reader.readLengthDelimited()
                let params = try readParams(payload)
                width = params.width
                height = params.height
                fps = params.fps
                frames = params.frames
            case 3:
                try readImageEntry(reader.readLengthDelimited()) { key, payload in
                    imageEntries[key] = payload
                }
            case 4:
                sprites.append(try readSprite(try reader.readLengthDelimited()))
            case 5:
                audios.append(try readAudio(try reader.readLengthDelimited()))
            default:
                reader.skip(wireType: field.wireType)
            }
        }

        guard let width, width > 0, let height, height > 0, fps > 0, frames > 0 else {
            throw APSVGAError.corruptMovie("params missing (viewBox/fps/frames)")
        }
        let resources = APSVGAResource.resolve(imageEntries, zip: zip)
        return APSVGADocument(
            size: CGSize(width: width, height: height),
            fps: fps,
            frames: frames,
            images: resources.images,
            sprites: sprites,
            audios: audios,
            audioData: resources.audioData
        )
    }

    /// MovieParams: viewBoxWidth=1, viewBoxHeight=2, fps=3, frames=4.
    private static func readParams(_ data: Data) throws -> (width: CGFloat, height: CGFloat, fps: Int, frames: Int) {
        var reader = Reader(data: data)
        var width: CGFloat = 0
        var height: CGFloat = 0
        var fps = 0
        var frames = 0
        while let field = reader.nextField() {
            switch field.number {
            case 1: width = CGFloat(try reader.float())
            case 2: height = CGFloat(try reader.float())
            case 3: fps = Int(try reader.int32())
            case 4: frames = Int(try reader.int32())
            default: reader.skip(wireType: field.wireType)
            }
        }
        return (width, height, fps, frames)
    }

    /// Map<string, bytes> entry: key=1, value=2.
    private static func readImageEntry(_ data: Data, apply: (String, APSVGAResource.Payload) -> Void) throws {
        var reader = Reader(data: data)
        var key = ""
        var value = Data()
        while let field = reader.nextField() {
            switch field.number {
            case 1: key = try reader.string()
            case 2: value = try reader.bytes()
            default: reader.skip(wireType: field.wireType)
            }
        }
        if let name = APSVGAResource.looksLikeTextFileName(value) {
            apply(key, .fileName(name))
        } else {
            apply(key, .bytes(value))
        }
    }

    /// SpriteEntity: imageKey=1, frames=2, matteKey=3.
    private static func readSprite(_ data: Data) throws -> APSVGASprite {
        var reader = Reader(data: data)
        var imageKey: String?
        var matteKey: String?
        var frames: [APSVGAFrame] = []
        while let field = reader.nextField() {
            switch field.number {
            case 1: imageKey = try reader.string()
            case 2: frames.append(try readFrame(try reader.readLengthDelimited()))
            case 3: matteKey = try reader.string()
            default: reader.skip(wireType: field.wireType)
            }
        }
        return APSVGASprite(imageKey: imageKey, matteKey: matteKey, frames: frames)
    }

    /// FrameEntity: alpha=1, layout=2, transform=3, clipPath=4, shapes=5.
    private static func readFrame(_ data: Data) throws -> APSVGAFrame {
        var reader = Reader(data: data)
        var alpha: CGFloat = 0
        var layout = APSVGARect()
        var transform = APSVGATransform()
        var clipPath: String?
        var shapes: [APSVGAShape] = []
        while let field = reader.nextField() {
            switch field.number {
            case 1: alpha = CGFloat(try reader.float())
            case 2: layout = try readLayout(try reader.readLengthDelimited())
            case 3: transform = try readTransform(try reader.readLengthDelimited())
            case 4: clipPath = try reader.string()
            case 5: shapes.append(try readShape(try reader.readLengthDelimited()))
            default: reader.skip(wireType: field.wireType)
            }
        }
        return APSVGAFrame(alpha: alpha, layout: layout, transform: transform, clipPath: clipPath, shapes: shapes)
    }

    /// Layout: x=1, y=2, width=3, height=4.
    private static func readLayout(_ data: Data) throws -> APSVGARect {
        var reader = Reader(data: data)
        var rect = APSVGARect()
        while let field = reader.nextField() {
            switch field.number {
            case 1: rect.x = CGFloat(try reader.float())
            case 2: rect.y = CGFloat(try reader.float())
            case 3: rect.width = CGFloat(try reader.float())
            case 4: rect.height = CGFloat(try reader.float())
            default: reader.skip(wireType: field.wireType)
            }
        }
        return rect
    }

    /// Transform: a=1, b=2, c=3, d=4, tx=5, ty=6.
    private static func readTransform(_ data: Data) throws -> APSVGATransform {
        var reader = Reader(data: data)
        var transform = APSVGATransform()
        while let field = reader.nextField() {
            switch field.number {
            case 1: transform.a = CGFloat(try reader.float())
            case 2: transform.b = CGFloat(try reader.float())
            case 3: transform.c = CGFloat(try reader.float())
            case 4: transform.d = CGFloat(try reader.float())
            case 5: transform.tx = CGFloat(try reader.float())
            case 6: transform.ty = CGFloat(try reader.float())
            default: reader.skip(wireType: field.wireType)
            }
        }
        return transform
    }

    /// ShapeEntity: type=1, shape=2, rect=3, ellipse=4, styles=10, transform=11.
    private static func readShape(_ data: Data) throws -> APSVGAShape {
        var reader = Reader(data: data)
        var type = ShapeType.shape
        var pathData: String?
        var rectArgs: APSVGAShapeGeometry?
        var ellipseArgs: APSVGAShapeGeometry?
        var shape = APSVGAShape(geometry: .path(""))

        while let field = reader.nextField() {
            switch field.number {
            case 1:
                type = ShapeType(rawValue: try reader.int32()) ?? .shape
            case 2:
                var payload = Reader(data: try reader.readLengthDelimited())
                while let inner = payload.nextField() {
                    if inner.number == 1 { pathData = try payload.string() } else { payload.skip(wireType: inner.wireType) }
                }
            case 3:
                var payload = Reader(data: try reader.readLengthDelimited())
                var rect = APSVGARect()
                var corner: CGFloat = 0
                while let inner = payload.nextField() {
                    switch inner.number {
                    case 1: rect.x = CGFloat(try payload.float())
                    case 2: rect.y = CGFloat(try payload.float())
                    case 3: rect.width = CGFloat(try payload.float())
                    case 4: rect.height = CGFloat(try payload.float())
                    case 5: corner = CGFloat(try payload.float())
                    default: payload.skip(wireType: inner.wireType)
                    }
                }
                rectArgs = .rect(x: rect.x, y: rect.y, width: rect.width, height: rect.height, cornerRadius: corner)
            case 4:
                var payload = Reader(data: try reader.readLengthDelimited())
                var x: CGFloat = 0, y: CGFloat = 0, radiusX: CGFloat = 0, radiusY: CGFloat = 0
                while let inner = payload.nextField() {
                    switch inner.number {
                    case 1: x = CGFloat(try payload.float())
                    case 2: y = CGFloat(try payload.float())
                    case 3: radiusX = CGFloat(try payload.float())
                    case 4: radiusY = CGFloat(try payload.float())
                    default: payload.skip(wireType: inner.wireType)
                    }
                }
                ellipseArgs = .ellipse(x: x, y: y, radiusX: radiusX, radiusY: radiusY)
            case 10:
                shape = try readStyles(try reader.readLengthDelimited(), into: shape)
            case 11:
                shape.transform = try readTransform(try reader.readLengthDelimited())
            default:
                reader.skip(wireType: field.wireType)
            }
        }

        switch type {
        case .keep:
            shape.geometry = .keep
        case .rect:
            shape.geometry = rectArgs ?? .path("")
        case .ellipse:
            shape.geometry = ellipseArgs ?? .path("")
        case .shape:
            shape.geometry = .path(pathData ?? "")
        }
        return shape
    }

    /// ShapeStyle: fill=1, stroke=2, strokeWidth=3, lineCap=4, lineJoin=5, miterLimit=6,
    /// lineDashI=7, lineDashII=8, lineDashIII=9. RGBAColor: r=1, g=2, b=3, a=4.
    private static func readStyles(_ data: Data, into shape: APSVGAShape) throws -> APSVGAShape {
        var reader = Reader(data: data)
        var result = shape
        while let field = reader.nextField() {
            switch field.number {
            case 1: result.fill = try readColor(try reader.readLengthDelimited())
            case 2: result.stroke = try readColor(try reader.readLengthDelimited())
            case 3: result.strokeWidth = CGFloat(try reader.float())
            case 4: result.lineCap = APSVGALineCap(rawValue: try reader.int32()) ?? .butt
            case 5: result.lineJoin = APSVGALineJoin(rawValue: try reader.int32()) ?? .miter
            case 6: result.miterLimit = CGFloat(try reader.float())
            case 7: result.lineDashI = CGFloat(try reader.float())
            case 8: result.lineDashII = CGFloat(try reader.float())
            case 9: result.lineDashIII = CGFloat(try reader.float())
            default: reader.skip(wireType: field.wireType)
            }
        }
        return result
    }

    private static func readColor(_ data: Data) throws -> APSVGAColor {
        var reader = Reader(data: data)
        var color = APSVGAColor(red: 0, green: 0, blue: 0, alpha: 0)
        while let field = reader.nextField() {
            switch field.number {
            case 1: color.red = CGFloat(try reader.float())
            case 2: color.green = CGFloat(try reader.float())
            case 3: color.blue = CGFloat(try reader.float())
            case 4: color.alpha = CGFloat(try reader.float())
            default: reader.skip(wireType: field.wireType)
            }
        }
        return color
    }

    /// AudioEntity: audioKey=1, startFrame=2, endFrame=3, startTime=4, totalTime=5.
    private static func readAudio(_ data: Data) throws -> APSVGAAudio {
        var reader = Reader(data: data)
        var key = ""
        var startFrame = 0, endFrame = 0, startTime = 0, totalTime = 0
        while let field = reader.nextField() {
            switch field.number {
            case 1: key = try reader.string()
            case 2: startFrame = Int(try reader.int32())
            case 3: endFrame = Int(try reader.int32())
            case 4: startTime = Int(try reader.int32())
            case 5: totalTime = Int(try reader.int32())
            default: reader.skip(wireType: field.wireType)
            }
        }
        return APSVGAAudio(audioKey: key, startFrame: startFrame, endFrame: endFrame,
                           startTime: startTime, totalTime: totalTime)
    }
}

extension APSVGAProtobuf {
    /// Minimal varint/length-delimited cursor over one message body.
    struct Reader {
        private let data: [UInt8]
        private var position = 0

        init(data: Data) {
            self.data = [UInt8](data)
        }

        struct Field {
            let number: Int
            let wireType: Int
        }

        mutating func nextField() -> Field? {
            guard position < data.count else { return nil }
            let tag = readVarint()
            return Field(number: Int(tag >> 3), wireType: Int(tag & 7))
        }

        mutating func skip(wireType: Int) {
            switch wireType {
            case 0: _ = readVarint()
            case 1: position += 8
            case 2: position += Int(readVarint())
            case 5: position += 4
            default: break // unknown wire types cannot be skipped safely; parsing stops soon after
            }
        }

        mutating func readVarint() -> UInt64 {
            var result: UInt64 = 0
            var shift: UInt64 = 0
            while position < data.count {
                let byte = data[position]
                position += 1
                result |= UInt64(byte & 0x7F) << shift
                if byte & 0x80 == 0 { break }
                shift += 7
            }
            return result
        }

        mutating func int32() throws -> Int32 {
            let raw = readVarint()
            return Int32(bitPattern: UInt32(truncatingIfNeeded: raw))
        }

        mutating func float() throws -> Float {
            guard position + 4 <= data.count else { throw APSVGAError.corruptMovie("truncated float") }
            let bits = UInt32(data[position]) | UInt32(data[position + 1]) << 8
                | UInt32(data[position + 2]) << 16 | UInt32(data[position + 3]) << 24
            position += 4
            return Float(bitPattern: bits)
        }

        mutating func readLengthDelimited() throws -> Data {
            guard position < data.count else { throw APSVGAError.corruptMovie("truncated length") }
            let length = Int(readVarint())
            guard position + length <= data.count else { throw APSVGAError.corruptMovie("truncated payload") }
            defer { position += length }
            return Data(data[position..<(position + length)])
        }

        mutating func bytes() throws -> Data { try readLengthDelimited() }

        mutating func string() throws -> String {
            String(data: try readLengthDelimited(), encoding: .utf8) ?? ""
        }
    }
}
