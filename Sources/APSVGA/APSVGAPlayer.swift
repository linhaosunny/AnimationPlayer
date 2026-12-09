import APCore
import CoreGraphics
import UIKit

/// SVGA format adapter. Parsing and bitmap decoding run off the main thread;
/// the renderer itself stays main-actor isolated like the rest of the player stack.
@MainActor
public struct APSVGAPlayer: APFormatAdapter {
    public init() {}

    public var format: APFormat { .svga }

    /// Between GIF (1) and PAG (3): CALayer-backed vector + bitmap composition.
    public var renderCost: Int { 2 }

    public func prepare(fileURL: URL, request: APPlaybackRequest) async throws -> any APRenderer {
        let load = Task.detached(priority: .userInitiated) {
            try APSVGAParser.parse(fileURL: fileURL)
        }
        let document = try await withTaskCancellationHandler {
            try await load.value
        } onCancel: {
            load.cancel()
        }
        try Task.checkCancellation()
        let replacements = try Self.resolve(request.replacements, document: document)
        return APSVGARenderer(document: document, request: request, replacements: replacements)
    }

    /// SVGA supports bitmap swaps keyed by the movie's image keys. `.imageIndex` addresses
    /// the keys in sorted order, `.tag`/`.index` address them by name; text has no SVGA
    /// equivalent and is rejected per the adapter contract.
    nonisolated private static func resolve(
        _ replacements: [APResourceKey: APReplacement],
        document: APSVGADocument
    ) throws -> [String: CGImage] {
        guard !replacements.isEmpty else { return [:] }
        let keys = document.orderedImageKeys
        var mapped: [String: CGImage] = [:]

        for (key, value) in replacements {
            switch value {
            case .text:
                throw APSVGAError.unsupportedReplacement("SVGA movies expose no text slots (key \(key))")
            case .image(let image):
                guard let cgImage = image.cgImage else {
                    throw APSVGAError.unsupportedReplacement("replacement for \(key) is not a bitmap-backed image")
                }
                let target: String?
                switch key {
                case .imageIndex(let index), .index(let index):
                    target = keys.indices.contains(index) ? keys[index] : nil
                case .tag(let tag):
                    let stripped = (tag as NSString).deletingPathExtension
                    target = keys.first { $0 == stripped }
                case .textIndex:
                    throw APSVGAError.unsupportedReplacement("SVGA movies expose no text slots (key \(key))")
                }
                guard let target else {
                    throw APSVGAError.unsupportedReplacement("no SVGA bitmap matches \(key)")
                }
                mapped[target] = cgImage
            }
        }
        return mapped
    }
}
