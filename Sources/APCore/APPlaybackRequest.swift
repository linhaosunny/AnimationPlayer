import UIKit

public struct APFormat: Hashable, Sendable {
    public let rawValue: String

    public init(_ rawValue: String) {
        self.rawValue = rawValue.lowercased()
    }

    public static let pag = Self("pag")
    public static let vap = Self("vap")
    public static let svga = Self("svga")
    public static let gif = Self("gif")

    static func infer(from url: URL) -> Self {
        let fileExtension = url.pathExtension.lowercased()
        return fileExtension == "mp4" ? .vap : Self(fileExtension)
    }
}

public enum APResourceKey: Hashable, Sendable {
    case index(Int)
    case textIndex(Int)
    case imageIndex(Int)
    case tag(String)
}

public enum APReplacement {
    case image(UIImage)
    case text(String)
}

public enum APRepeat: Equatable, Sendable {
    case count(Int)
    case forever
}

public enum APPlaybackPriority: Int, Sendable {
    case low, normal, high
}

public struct APPlaybackRequest {
    public let url: URL
    public let format: APFormat?
    public let replacements: [APResourceKey: APReplacement]
    public let repeatMode: APRepeat
    public let contentMode: UIView.ContentMode
    public let isMuted: Bool
    public let priority: APPlaybackPriority

    public init(
        url: URL,
        format: APFormat? = nil,
        replacements: [APResourceKey: APReplacement] = [:],
        repeatMode: APRepeat = .count(1),
        contentMode: UIView.ContentMode = .scaleAspectFit,
        isMuted: Bool = true,
        priority: APPlaybackPriority = .normal
    ) {
        self.url = url
        self.format = format
        self.replacements = replacements
        self.repeatMode = repeatMode
        self.contentMode = contentMode
        self.isMuted = isMuted
        self.priority = priority
    }
}

public enum APPlaybackResult {
    case completed, stopped, replaced
    case failed(any Error)
}

public enum APPlaybackEvent {
    case queued, preparing, ready, firstFrame
    case finished(APPlaybackResult)
}

public enum APPlaybackError: LocalizedError {
    case unsupportedFormat(String)
    case unsupportedURL
    case invalidRepeatCount
    case assetUnavailable
    case assetTooLarge
    case httpStatus(Int)
    case sceneAtCapacity
    case costExceedsBudget
    case preparationTimedOut
    case firstFrameTimedOut
    case finishedWithoutFirstFrame

    public var errorDescription: String? {
        switch self {
        case .unsupportedFormat(let format): return "Unsupported animation format: \(format)"
        case .unsupportedURL: return "Expected a file, HTTP, or HTTPS URL."
        case .invalidRepeatCount: return "A finite repeat count must be at least one."
        case .assetUnavailable: return "The animation file is empty or unavailable."
        case .assetTooLarge: return "The animation file exceeds the resource size limit."
        case .httpStatus(let code): return "The server returned HTTP \(code)."
        case .sceneAtCapacity: return "The scene playback queue is full."
        case .costExceedsBudget: return "The adapter costs more than the scene's rendering budget."
        case .preparationTimedOut: return "Animation preparation timed out."
        case .firstFrameTimedOut: return "The animation did not present its first frame in time."
        case .finishedWithoutFirstFrame: return "The animation finished without presenting a frame."
        }
    }
}
