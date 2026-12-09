# 格式适配合约

模块 `import APCore`。格式适配器、渲染器和对外入口均主线程隔离。Swift tools 5.9，iOS 15。

```swift
public struct APFormat: Hashable, Sendable {
    public let rawValue: String
    public init(_ rawValue: String)
    public static let pag, vap, svga, gif: APFormat
}
public enum APResourceKey: Hashable, Sendable { case index(Int), textIndex(Int), imageIndex(Int), tag(String) }
public enum APReplacement { case image(UIImage), text(String) }
public enum APRepeat: Equatable, Sendable { case count(Int), forever }
public struct APPlaybackRequest {
    public let url: URL
    public let format: APFormat?
    public let replacements: [APResourceKey: APReplacement]
    public let repeatMode: APRepeat
    public let contentMode: UIView.ContentMode
    public let isMuted: Bool
    public let priority: APPlaybackPriority
    public init(url: URL, format: APFormat? = nil,
                replacements: [APResourceKey: APReplacement] = [:],
                repeatMode: APRepeat = .count(1),
                contentMode: UIView.ContentMode = .scaleAspectFit,
                isMuted: Bool = true, priority: APPlaybackPriority = .normal)
}
public enum APPlaybackPriority: Int, Sendable { case low, normal, high }
public enum APRendererEvent { case firstFrame, finished, failed(any Error) }
@MainActor public protocol APRenderer: AnyObject {
    var view: UIView { get }
    func start(events: @escaping @MainActor (APRendererEvent) -> Void)
    func pause()
    func resume()
    func stop()
}
@MainActor public protocol APFormatAdapter {
    var format: APFormat { get }
    var renderCost: Int { get }
    func prepare(fileURL: URL, request: APPlaybackRequest) async throws -> any APRenderer
}
public enum APPlaybackResult { case completed, stopped, replaced, failed(any Error) }
public enum APPlaybackEvent { case queued, preparing, ready, firstFrame, finished(APPlaybackResult) }
@MainActor public final class APPlayerView: UIView {
    public init(scene: APPlaybackScene)
    public func play(_ request: APPlaybackRequest, onEvent: (@MainActor (APPlaybackEvent) -> Void)? = nil)
    public func setVisible(_ visible: Bool)
    public func stop()
}
@MainActor public final class APPlaybackScene {
    public init(adapters: [any APFormatAdapter], configuration: APSceneConfiguration = .standard)
    public func stopAll()
    public var snapshot: APSceneSnapshot { get }
}
public struct APSceneSnapshot {
    public let pendingCount: Int
    public let preparingCount: Int
    public let playingCount: Int
}
public struct APSceneConfiguration {
    public static let standard: APSceneConfiguration
    public static let constrained: APSceneConfiguration
}
```

| 默认整合模块 AnimationPlayer | 签名 |
| --- | --- |
| 创建场景 | `APPlaybackScene.standard(configuration: APSceneConfiguration = .standard) -> APPlaybackScene` |
| 默认适配器 | APPAGPlayer、APVAPPlayer、APSVGAPlayer、APGIFPlayer，均公开无参初始化 |
| 安装 | `import AnimationPlayer` 可直接使用核心公开类型 |

适配器将 `.count(1)` 解释为播放一次，有限循环和无限循环都应正确处理。报告第一张实际出图，再报告唯一终态，stop 清除回调。无效素材 throw 或 failed。图文替换只在支持的格式处理，不支持的键或值返回错误。同数值文本与图片索引可通过键 `.textIndex(Int)` 和 `.imageIndex(Int)` 区分，`.index(Int)` 根据值类型推断。Demo 可用 `.textIndex(0)` 和 `.imageIndex(0)` 演示 PAG，用 `.tag("…")` 演示 VAP。
