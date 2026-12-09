import APCore
import UIKit

@MainActor
public struct APGIFPlayer: APFormatAdapter {
    public init() {}
    public var format: APFormat { .gif }
    public var renderCost: Int { 1 }

    public func prepare(fileURL: URL, request: APPlaybackRequest) async throws -> any APRenderer {
        guard request.replacements.isEmpty else { throw APGIFError.unsupportedReplacement }
        let load = Task.detached(priority: .userInitiated) { try APGIFFrameSource(fileURL: fileURL) }
        let source = try await withTaskCancellationHandler {
            try await load.value
        } onCancel: {
            load.cancel()
        }
        let firstFrame = try await source.frame(at: 0)
        return APGIFRenderer(source: source, firstFrame: firstFrame, request: request)
    }
}

@MainActor
private final class APGIFRenderer: APRenderer {
    private let imageView = UIImageView()
    private let source: APGIFFrameSource
    private let firstFrame: CGImage
    private let endTimes: [TimeInterval]
    private let duration: TimeInterval
    private let repeatMode: APRepeat
    private var events: (@MainActor (APRendererEvent) -> Void)?
    private var clockID: UUID?
    private var decode: Task<Void, Never>?
    private var elapsed: TimeInterval = 0
    private var runningSince: CFTimeInterval?
    private var frame = 0
    private var generation = UUID()

    var view: UIView { imageView }

    init(source: APGIFFrameSource, firstFrame: CGImage, request: APPlaybackRequest) {
        self.source = source
        self.firstFrame = firstFrame
        endTimes = source.endTimes
        duration = source.endTimes[source.endTimes.count - 1]
        repeatMode = request.repeatMode
        imageView.contentMode = request.contentMode
    }

    func start(events: @escaping @MainActor (APRendererEvent) -> Void) {
        self.events = events
        imageView.image = UIImage(cgImage: firstFrame)
        resume()
        events(.firstFrame)
    }

    func pause() {
        if let runningSince { elapsed += max(0, CACurrentMediaTime() - runningSince) }
        runningSince = nil
        if let clockID { APDisplayClock.shared.unsubscribe(clockID) }
        clockID = nil
        generation = UUID()
        decode?.cancel()
        decode = nil
    }

    func resume() {
        guard clockID == nil, events != nil else { return }
        runningSince = CACurrentMediaTime()
        clockID = APDisplayClock.shared.subscribe { [weak self] in self?.advance(at: $0) }
    }

    func stop() {
        pause()
        events = nil
        imageView.image = nil
    }

    private func advance(at timestamp: CFTimeInterval) {
        guard let runningSince else { return }
        let position = elapsed + max(0, timestamp - runningSince)
        if case .count(let count) = repeatMode, position >= Double(count) * duration {
            let finish = events
            stop()
            finish?(.finished)
            return
        }

        guard decode == nil else { return }
        let newFrame = frameIndex(at: position.truncatingRemainder(dividingBy: duration))
        guard newFrame != frame else { return }
        let generation = generation
        let source = source
        decode = Task { [weak self] in
            do {
                let image = try await source.frame(at: newFrame)
                guard let self, self.generation == generation, !Task.isCancelled else { return }
                self.decode = nil
                self.frame = newFrame
                self.imageView.image = UIImage(cgImage: image)
            } catch {
                guard let self, self.generation == generation, !Task.isCancelled else { return }
                let failure = self.events
                self.stop()
                failure?(.failed(error))
            }
        }
    }

    private func frameIndex(at seconds: TimeInterval) -> Int {
        var lower = 0
        var upper = endTimes.count - 1
        while lower < upper {
            let middle = lower + (upper - lower) / 2
            if seconds < endTimes[middle] {
                upper = middle
            } else {
                lower = middle + 1
            }
        }
        return lower
    }
}
