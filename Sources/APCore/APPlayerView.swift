import UIKit

@MainActor
public final class APPlayerView: UIView {
    private let scene: APPlaybackScene
    private var activeID: UUID?
    private var sceneVisible = true

    public init(scene: APPlaybackScene) {
        self.scene = scene
        super.init(frame: .zero)
        clipsToBounds = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("Use init(scene:)") }

    deinit {
        guard let id = activeID else { return }
        let scene = scene
        Task { @MainActor in scene.finish(id, with: .stopped) }
    }

    public override var isHidden: Bool {
        didSet { updateVisibility() }
    }

    public override func didMoveToWindow() {
        super.didMoveToWindow()
        updateVisibility()
    }

    public func play(_ request: APPlaybackRequest, onEvent: (@MainActor (APPlaybackEvent) -> Void)? = nil) {
        let previous = activeID
        let id = UUID()
        activeID = id
        scene.submit(id, replacing: previous, host: self, request: request, onEvent: onEvent)
    }

    public func stop() {
        guard let id = activeID else { return }
        activeID = nil
        scene.finish(id, with: .stopped)
    }

    public func setVisible(_ visible: Bool) {
        sceneVisible = visible
        updateVisibility()
    }

    var isVisibleInWindow: Bool { sceneVisible && !isHidden && window != nil }

    func clear(_ id: UUID) {
        if activeID == id { activeID = nil }
    }

    func mount(_ view: UIView) {
        view.frame = bounds
        view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        addSubview(view)
    }

    private func updateVisibility() {
        guard let id = activeID else { return }
        scene.visibilityChanged(id)
    }
}
