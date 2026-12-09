import UIKit

/// Shared for adapters that present frames on a timestamp-driven timeline.
@MainActor
public final class APDisplayClock: NSObject {
    public static let shared = APDisplayClock()
    private var callbacks: [UUID: @MainActor (CFTimeInterval) -> Void] = [:]
    private var link: CADisplayLink?

    private override init() {}

    public func subscribe(_ update: @escaping @MainActor (CFTimeInterval) -> Void) -> UUID {
        let id = UUID()
        callbacks[id] = update
        if link == nil {
            let displayLink = CADisplayLink(target: self, selector: #selector(tick(_:)))
            displayLink.preferredFramesPerSecond = 60
            displayLink.add(to: .main, forMode: .common)
            link = displayLink
        }
        return id
    }

    public func unsubscribe(_ id: UUID) {
        callbacks[id] = nil
        if callbacks.isEmpty {
            link?.invalidate()
            link = nil
        }
    }

    @objc private func tick(_ displayLink: CADisplayLink) {
        for id in Array(callbacks.keys) {
            callbacks[id]?(displayLink.timestamp)
        }
    }
}
