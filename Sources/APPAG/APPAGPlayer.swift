import APCore
import libpag
import UIKit

public enum APPAGError: LocalizedError {
    case invalidComposition
    case invalidReplacement(APResourceKey)
    case duplicateReplacement(APResourceKey)
    case repeatCountTooLarge
    case renderingFailed

    public var errorDescription: String? {
        switch self {
        case .invalidComposition: return "The PAG composition could not be loaded."
        case .invalidReplacement(let key): return "Invalid PAG replacement slot: \(key)."
        case .duplicateReplacement(let key): return "Duplicate PAG replacement for slot: \(key)."
        case .repeatCountTooLarge: return "The repeat count exceeds the PAG engine limit."
        case .renderingFailed: return "The PAG composition ended without rendering a frame."
        }
    }
}

@MainActor
public struct APPAGPlayer: APFormatAdapter {
    public init() {}
    public var format: APFormat { .pag }
    public var renderCost: Int { 3 }

    public func prepare(fileURL: URL, request: APPlaybackRequest) async throws -> any APRenderer {
        let composition: PAGFile? = await withCheckedContinuation { continuation in
            PAGFile.loadAsync(fileURL.path) { file in
                continuation.resume(returning: file)
            }
        }
        try Task.checkCancellation()
        guard let composition, composition.width() > 0, composition.height() > 0,
              composition.duration() > 0 else {
            throw APPAGError.invalidComposition
        }
        try apply(request.replacements, to: composition)

        let repeatCount: Int32
        switch request.repeatMode {
        case .forever: repeatCount = 0
        case .count(let count):
            guard let validCount = Int32(exactly: count), validCount > 0 else { throw APPAGError.repeatCountTooLarge }
            repeatCount = validCount
        }
        return APPAGRenderer(composition: composition, contentMode: request.contentMode, repeatCount: repeatCount)
    }

    private func apply(_ replacements: [APResourceKey: APReplacement], to file: PAGFile) throws {
        var used = Set<APResourceKey>()

        for (key, value) in replacements {
            switch (key, value) {
            case (.textIndex(let index), .text(let text)), (.index(let index), .text(let text)):
                guard index >= 0, index < file.numTexts(), let data = file.getTextData(Int32(index)) else {
                    throw APPAGError.invalidReplacement(key)
                }
                guard used.insert(.textIndex(index)).inserted else { throw APPAGError.duplicateReplacement(key) }
                data.text = text
                file.replaceText(Int32(index), data: data)

            case (.imageIndex(let index), .image(let image)), (.index(let index), .image(let image)):
                guard index >= 0, index < file.numImages(), image.size.width > 0, image.size.height > 0 else {
                    throw APPAGError.invalidReplacement(key)
                }
                let graphic: CGImage?
                if image.imageOrientation == .up, let cgImage = image.cgImage {
                    graphic = cgImage
                } else {
                    graphic = UIGraphicsImageRenderer(size: image.size).image { _ in
                        image.draw(in: CGRect(origin: .zero, size: image.size))
                    }.cgImage
                }
                guard let graphic, let replacement = PAGImage.fromCGImage(graphic) else {
                    throw APPAGError.invalidReplacement(key)
                }
                guard used.insert(.imageIndex(index)).inserted else { throw APPAGError.duplicateReplacement(key) }
                file.replaceImage(Int32(index), data: replacement)

            default:
                throw APPAGError.invalidReplacement(key)
            }
        }
    }
}

@MainActor
private final class APPAGRenderer: NSObject, APRenderer, PAGImageViewListener {
    private let pag = PAGImageView()
    private var events: (@MainActor (APRendererEvent) -> Void)?
    private var reportedFrame = false

    var view: UIView { pag }

    init(composition: PAGFile, contentMode: UIView.ContentMode, repeatCount: Int32) {
        super.init()
        pag.contentMode = contentMode
        pag.setCacheAllFramesInMemory(false)
        pag.setRepeatCount(repeatCount)
        pag.setComposition(composition)
    }

    func start(events: @escaping @MainActor (APRendererEvent) -> Void) {
        self.events = events
        pag.add(self)
        pag.play()
    }

    func pause() {
        pag.pause()
    }

    func resume() {
        pag.play()
    }

    func stop() {
        events = nil
        pag.remove(self)
        pag.pause()
        pag.setComposition(nil)
    }

    nonisolated func onAnimationUpdate(_ pagView: PAGImageView) {
        MainActor.assumeIsolated { self.reportFirstFrame() }
    }

    nonisolated func onAnimationEnd(_ pagView: PAGImageView) {
        MainActor.assumeIsolated {
            self.reportFirstFrame()
            guard let events = self.events else { return }
            self.events = nil
            events(self.reportedFrame ? .finished : .failed(APPAGError.renderingFailed))
        }
    }

    private func reportFirstFrame() {
        guard let events, !reportedFrame, pag.image != nil, !pag.bounds.isEmpty else { return }
        reportedFrame = true
        events(.firstFrame)
    }
}
