import UIKit
import AVFoundation
import APCore

/// VAP 单次消费渲染器：驱动 AVPlayerItem 播放，处理重复、暂停恢复、
/// 停止与终态回调。stop 后撤销全部时钟与观察，回调清空。
@MainActor
public final class APVAPRenderer: NSObject, APRenderer {

    public let view: UIView

    private let renderView: APVAPRenderView
    private let config: APVAPConfig
    private let request: APPlaybackRequest
    /// prepare(fileURL:request:) 解析出的本地媒体文件，播放源必须是它而非 request.url。
    private let mediaURL: URL
    private var events: (@MainActor (APRendererEvent) -> Void)?
    private var loopsRemaining: Int
    private var finishedReported = false

    private var statusObserver: NSKeyValueObservation?
    private var endObserver: NSObjectProtocol?

    init(config: APVAPConfig, request: APPlaybackRequest, mediaURL: URL) {
        self.config = config
        self.request = request
        self.mediaURL = mediaURL
        switch request.repeatMode {
        case .count(let n): self.loopsRemaining = max(n, 1)
        case .forever: self.loopsRemaining = .max
        }
        let renderView = APVAPRenderView()
        self.renderView = renderView
        self.view = renderView
        super.init()
    }

    // MARK: - APRenderer

    public func start(events: @escaping @MainActor (APRendererEvent) -> Void) {
        self.events = events
        // 播放源使用 prepare 已解析的本地文件，保证远程素材也走集中下载与文件缓存。
        let item = AVPlayerItem(url: mediaURL)
        renderView.onFirstFrame = { [weak self] in
            self?.events?(.firstFrame)
        }
        renderView.onRenderFailure = { [weak self] error in
            self?.report(error: error)
        }
        renderView.configure(
            config: config,
            fusionImages: APVAPFusionPainter.sourceImages(config: config, replacements: request.replacements),
            contentMode: request.contentMode
        )
        renderView.attach(item: item, muted: request.isMuted)

        statusObserver = item.observe(\.status, options: [.new]) { [weak self] item, _ in
            Task { @MainActor in
                guard let self else { return }
                if item.status == .failed {
                    self.report(error: item.error ?? APVAPError.configMalformed("AVPlayerItem 状态失败"))
                }
            }
        }
        endObserver = NotificationCenter.default.addObserver(
            forName: .AVPlayerItemDidPlayToEndTime,
            object: item,
            queue: .main
        ) { [weak self] note in
            guard let self, note.object as? AVPlayerItem === item else { return }
            Task { @MainActor in
                self.handlePlayToEnd()
            }
        }
        renderView.beginPlayback()
    }

    public func pause() {
        renderView.pauseRendering()
    }

    public func resume() {
        guard !finishedReported else { return }
        renderView.resumeRendering()
    }

    public func stop() {
        statusObserver?.invalidate()
        statusObserver = nil
        if let endObserver {
            NotificationCenter.default.removeObserver(endObserver)
            self.endObserver = nil
        }
        renderView.onFirstFrame = nil
        renderView.onRenderFailure = nil
        renderView.teardown()
        events = nil
    }

    // MARK: - 内部

    private func handlePlayToEnd() {
        guard !finishedReported else { return }
        if loopsRemaining == .max {
            replay()
            return
        }
        loopsRemaining -= 1
        if loopsRemaining > 0 {
            replay()
        } else {
            finishedReported = true
            renderView.pauseRendering()
            events?(.finished)
        }
    }

    private func replay() {
        renderView.seekToZeroAndPlay()
    }

    private func report(error: Error) {
        guard !finishedReported else { return }
        finishedReported = true
        renderView.pauseRendering()
        events?(.failed(error))
    }
}
