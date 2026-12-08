import CoreGraphics
import Foundation

/// Loads SVGA 1.x `movie.spec` JSON payloads.
/// The format is loosely typed (numbers may arrive as strings, keys may be absent),
/// so every accessor tolerates coercion instead of hard-failing on cosmetic variance.
enum APSVGAJSON {
    static func movie(from data: Data, zip: APSVGAZipArchive?) throws -> APSVGADocument {
        let root: Any
        do {
            root = try JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed])
        } catch {
            throw APSVGAError.corruptMovie("movie.spec JSON decode failed")
        }
        guard let object = root as? [String: Any] else {
            throw APSVGAError.corruptMovie("movie.spec root is not an object")
        }

        let movie = object["movie"] as? [String: Any] ?? [:]
        let viewBox = movie["viewBox"] as? [String: Any] ?? [:]
        let width = number(viewBox["width"]).map { CGFloat($0) } ?? 0
        let height = number(viewBox["height"]).map { CGFloat($0) } ?? 0
        // Int(Double) traps on NaN, infinity, and out-of-range magnitudes, so the
        // counts go through a checked conversion: non-representable values fall
        // through to the format-error throw below instead of killing the process.
        guard let fps = int(movie["fps"], fallback: 20),
              let frames = int(movie["frames"], fallback: 0),
              width > 0, height > 0, fps > 0, frames > 0 else {
            throw APSVGAError.corruptMovie("movie params missing (viewBox/fps/frames)")
        }

        var imageEntries: [String: APSVGAResource.Payload] = [:]
        if let images = object["images"] as? [String: Any] {
            for (key, value) in images {
                // 1.x entries map the sprite key to a bitmap file basename inside the zip.
                if let name = value as? String {
                    imageEntries[key] = .fileName(name)
                }
            }
        }

        var sprites: [APSVGASprite] = []
        if let rawSprites = object["sprites"] as? [[String: Any]] {
            for raw in rawSprites {
                sprites.append(readSprite(raw))
            }
        }

        let resources = APSVGAResource.resolve(imageEntries, zip: zip)
        return APSVGADocument(
            size: CGSize(width: width, height: height),
            fps: fps,
            frames: frames,
            images: resources.images,
            sprites: sprites,
            audios: [],
            audioData: [:]
        )
    }

    private static func readSprite(_ object: [String: Any]) -> APSVGASprite {
        let imageKey = object["imageKey"] as? String
        let matteKey = (object["matteKey"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        var frames: [APSVGAFrame] = []
        if let rawFrames = object["frames"] as? [[String: Any]] {
            for raw in rawFrames {
                frames.append(readFrame(raw))
            }
        }
        return APSVGASprite(imageKey: imageKey, matteKey: matteKey, frames: frames)
    }

    private static func readFrame(_ object: [String: Any]) -> APSVGAFrame {
        var alpha: CGFloat = 0
        if let raw = number(object["alpha"]) { alpha = CGFloat(raw) }

        var layout = APSVGARect()
        if let raw = object["layout"] as? [String: Any] {
            layout = APSVGARect(
                x: number(raw["x"]).map { CGFloat($0) } ?? 0,
                y: number(raw["y"]).map { CGFloat($0) } ?? 0,
                width: number(raw["width"]).map { CGFloat($0) } ?? 0,
                height: number(raw["height"]).map { CGFloat($0) } ?? 0
            )
        }

        var transform = APSVGATransform()
        if let raw = object["transform"] as? [String: Any] {
            transform = APSVGATransform(
                a: number(raw["a"]).map { CGFloat($0) } ?? 1,
                b: number(raw["b"]).map { CGFloat($0) } ?? 0,
                c: number(raw["c"]).map { CGFloat($0) } ?? 0,
                d: number(raw["d"]).map { CGFloat($0) } ?? 1,
                tx: number(raw["tx"]).map { CGFloat($0) } ?? 0,
                ty: number(raw["ty"]).map { CGFloat($0) } ?? 0
            )
        }

        let clipPath = (object["clipPath"] as? String).flatMap { $0.isEmpty ? nil : $0 }

        var shapes: [APSVGAShape] = []
        if let rawShapes = object["shapes"] as? [[String: Any]] {
            for raw in rawShapes {
                shapes.append(readShape(raw))
            }
        }

        return APSVGAFrame(alpha: alpha, layout: layout, transform: transform, clipPath: clipPath, shapes: shapes)
    }

    private static func readShape(_ object: [String: Any]) -> APSVGAShape {
        let args = object["args"] as? [String: Any] ?? [:]
        var geometry = APSVGAShapeGeometry.path("")
        switch object["type"] as? String {
        case "keep":
            geometry = .keep
        case "rect":
            geometry = .rect(
                x: number(args["x"]).map { CGFloat($0) } ?? 0,
                y: number(args["y"]).map { CGFloat($0) } ?? 0,
                width: number(args["width"]).map { CGFloat($0) } ?? 0,
                height: number(args["height"]).map { CGFloat($0) } ?? 0,
                cornerRadius: number(args["cornerRadius"]).map { CGFloat($0) } ?? 0
            )
        case "ellipse":
            geometry = .ellipse(
                x: number(args["x"]).map { CGFloat($0) } ?? 0,
                y: number(args["y"]).map { CGFloat($0) } ?? 0,
                radiusX: number(args["radiusX"]).map { CGFloat($0) } ?? 0,
                radiusY: number(args["radiusY"]).map { CGFloat($0) } ?? 0
            )
        default:
            geometry = .path(args["d"] as? String ?? "")
        }

        var shape = APSVGAShape(geometry: geometry)
        if let styles = object["styles"] as? [String: Any] {
            if let fill = color(styles["fill"]) { shape.fill = fill }
            if let stroke = color(styles["stroke"]) { shape.stroke = stroke }
            shape.strokeWidth = number(styles["strokeWidth"]).map { CGFloat($0) } ?? 0
            switch styles["lineCap"] as? String {
            case "round": shape.lineCap = .round
            case "square": shape.lineCap = .square
            default: shape.lineCap = .butt
            }
            switch styles["lineJoin"] as? String {
            case "round": shape.lineJoin = .round
            case "bevel": shape.lineJoin = .bevel
            default: shape.lineJoin = .miter
            }
            shape.miterLimit = number(styles["miterLimit"]).map { CGFloat($0) } ?? 4
            if let dash = styles["lineDash"] as? [Any], dash.count == 3 {
                shape.lineDashI = number(dash[0]).map { CGFloat($0) } ?? 0
                shape.lineDashII = number(dash[1]).map { CGFloat($0) } ?? 0
                shape.lineDashIII = number(dash[2]).map { CGFloat($0) } ?? 0
            }
        }
        if let raw = object["transform"] as? [String: Any] {
            shape.transform = APSVGATransform(
                a: number(raw["a"]).map { CGFloat($0) } ?? 1,
                b: number(raw["b"]).map { CGFloat($0) } ?? 0,
                c: number(raw["c"]).map { CGFloat($0) } ?? 0,
                d: number(raw["d"]).map { CGFloat($0) } ?? 1,
                tx: number(raw["tx"]).map { CGFloat($0) } ?? 0,
                ty: number(raw["ty"]).map { CGFloat($0) } ?? 0
            )
        }
        return shape
    }

    /// Accepts NSNumber and numeric strings; nil for anything else.
    private static func number(_ value: Any?) -> Double? {
        if let number = value as? NSNumber { return number.doubleValue }
        if let text = value as? String { return Double(text) }
        return nil
    }

    /// Truncating Double→Int conversion matching Int(Double) for finite in-range
    /// values. Returns the fallback when the field is absent or non-numeric, and
    /// nil when the value is non-finite or outside Int's representable range, so
    /// the caller treats it as a format error instead of trapping.
    private static func int(_ value: Any?, fallback: Int) -> Int? {
        guard let raw = number(value) else { return fallback }
        guard raw.isFinite, raw >= Double(Int.min), raw < Double(Int.max) else { return nil }
        return Int(raw)
    }

    /// JSON colors are 4-element [r, g, b, a] arrays in 0...1.
    private static func color(_ value: Any?) -> APSVGAColor? {
        guard let array = value as? [Any], array.count == 4,
              let r = number(array[0]), let g = number(array[1]),
              let b = number(array[2]), let a = number(array[3]) else { return nil }
        return APSVGAColor(red: CGFloat(r), green: CGFloat(g), blue: CGFloat(b), alpha: CGFloat(a))
    }
}
