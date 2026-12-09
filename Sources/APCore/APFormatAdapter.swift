import UIKit

public enum APRendererEvent {
    case firstFrame, finished
    case failed(any Error)
}

@MainActor
public protocol APRenderer: AnyObject {
    var view: UIView { get }
    func start(events: @escaping @MainActor (APRendererEvent) -> Void)
    func pause()
    func resume()
    func stop()
}

@MainActor
public protocol APFormatAdapter {
    var format: APFormat { get }
    var renderCost: Int { get }

    /// Cooperate with task cancellation and propagate it to underlying work when possible.
    /// If an SDK operation cannot be cancelled, await its completion before returning so
    /// the scene can account for the operation and retain its file lease.
    func prepare(fileURL: URL, request: APPlaybackRequest) async throws -> any APRenderer
}
