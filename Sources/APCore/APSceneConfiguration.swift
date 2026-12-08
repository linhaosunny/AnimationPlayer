import Foundation

public struct APSceneConfiguration: Sendable {
    /// Active preparation and ready-renderer limit. One additional in-flight slot
    /// lets the queue recover while a cancelled operation is still winding down.
    public let preparationLimit: Int
    public let renderBudget: Int
    public let requestLimit: Int
    public let preparationTimeout: TimeInterval
    public let firstFrameTimeout: TimeInterval

    public init(
        preparationLimit: Int = 2,
        renderBudget: Int = 8,
        requestLimit: Int = 24,
        preparationTimeout: TimeInterval = 60,
        firstFrameTimeout: TimeInterval = 8
    ) {
        self.preparationLimit = max(1, preparationLimit)
        self.renderBudget = max(1, renderBudget)
        self.requestLimit = max(1, requestLimit)
        self.preparationTimeout = Self.validTimeout(preparationTimeout, fallback: 60)
        self.firstFrameTimeout = Self.validTimeout(firstFrameTimeout, fallback: 8)
    }

    public static let standard = Self()
    public static let constrained = Self(preparationLimit: 1, renderBudget: 4, requestLimit: 12)

    private static func validTimeout(_ seconds: TimeInterval, fallback: TimeInterval) -> TimeInterval {
        seconds.isFinite && seconds > 0 ? min(seconds, 3_600) : fallback
    }
}

public struct APSceneSnapshot: Equatable, Sendable {
    public let pendingCount: Int
    public let preparingCount: Int
    public let playingCount: Int
}
