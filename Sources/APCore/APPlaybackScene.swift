import UIKit

@MainActor
public final class APPlaybackScene {
    @MainActor
    private final class Entry {
        enum Stage { case queued, preparing, ready, playing, paused }

        let id: UUID
        weak var host: APPlayerView?
        let request: APPlaybackRequest
        let adapter: any APFormatAdapter
        let cost: Int
        let onEvent: (@MainActor (APPlaybackEvent) -> Void)?
        var stage = Stage.queued
        var file: APAssetFile?
        var renderer: (any APRenderer)?
        var timeout: Task<Void, Never>?
        var preparationID: UUID?
        var frameWhilePaused = false
        var presentedFrame = false

        init(id: UUID, host: APPlayerView, request: APPlaybackRequest, adapter: any APFormatAdapter,
             onEvent: (@MainActor (APPlaybackEvent) -> Void)?) {
            self.id = id
            self.host = host
            self.request = request
            self.adapter = adapter
            self.cost = max(1, adapter.renderCost)
            self.onEvent = onEvent
        }
    }

    private struct Submission {
        let host: APPlayerView
        let onEvent: (@MainActor (APPlaybackEvent) -> Void)?
    }

    private let adapters: [APFormat: any APFormatAdapter]
    private let configuration: APSceneConfiguration
    private let assets: APAssetStore
    private var entries: [Entry] = []
    private var submissions: [UUID: Submission] = [:]
    private var preparations: [UUID: Task<Void, Never>] = [:]
    private var observers: [NSObjectProtocol] = []
    private let sceneVisibility = NSMapTable<UIWindowScene, NSNumber>.weakToStrongObjects()
    private var applicationVisible: Bool
    private var pumping = false

    public convenience init(adapters: [any APFormatAdapter], configuration: APSceneConfiguration = .standard) {
        self.init(adapters: adapters, configuration: configuration, assets: .shared)
    }

    init(adapters: [any APFormatAdapter], configuration: APSceneConfiguration, assets: APAssetStore) {
        self.adapters = Dictionary(adapters.map { ($0.format, $0) }, uniquingKeysWith: { _, latest in latest })
        self.configuration = configuration
        self.assets = assets
        applicationVisible = UIApplication.shared.applicationState != .background
        let center = NotificationCenter.default
        observers.append(center.addObserver(forName: UIApplication.didEnterBackgroundNotification,
                                            object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.setApplicationVisible(false) }
        })
        observers.append(center.addObserver(forName: UIApplication.willEnterForegroundNotification,
                                            object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.setApplicationVisible(true) }
        })
        let visibilityNotifications: [(Notification.Name, Bool)] = [
            (UIScene.didActivateNotification, true),
            (UIScene.willDeactivateNotification, false),
            (UIScene.didEnterBackgroundNotification, false),
            (UIScene.didDisconnectNotification, false)
        ]
        for (name, visible) in visibilityNotifications {
            observers.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] note in
                MainActor.assumeIsolated {
                    guard let windowScene = note.object as? UIWindowScene else { return }
                    self?.setWindowScene(windowScene, visible: visible)
                }
            })
        }
    }

    deinit {
        for observer in observers { NotificationCenter.default.removeObserver(observer) }
        for preparation in preparations.values { preparation.cancel() }
    }

    public var snapshot: APSceneSnapshot {
        APSceneSnapshot(
            pendingCount: entries.lazy.filter { $0.stage == .queued || $0.stage == .ready || $0.stage == .paused }.count,
            preparingCount: entries.lazy.filter { $0.stage == .preparing }.count,
            playingCount: entries.lazy.filter { $0.stage == .playing }.count
        )
    }

    public func stopAll() {
        let requests = entries.map(\.id) + Array(submissions.keys)
        for id in requests { finish(id, with: .stopped, schedule: false) }
        pump()
    }

    func submit(_ id: UUID, replacing previous: UUID?, host: APPlayerView, request: APPlaybackRequest,
                onEvent: (@MainActor (APPlaybackEvent) -> Void)?) {
        // Register before calling out: a replacement callback can stop or replace this request.
        submissions[id] = Submission(host: host, onEvent: onEvent)
        defer { pump() }
        if let previous { finish(previous, with: .replaced, schedule: false) }
        guard submissions.removeValue(forKey: id) != nil else { return }

        let format = request.format ?? APFormat.infer(from: request.url)
        do {
            guard let adapter = adapters[format] else { throw APPlaybackError.unsupportedFormat(format.rawValue) }
            if case .count(let count) = request.repeatMode, count < 1 {
                throw APPlaybackError.invalidRepeatCount
            }
            guard entries.count < configuration.requestLimit else { throw APPlaybackError.sceneAtCapacity }
            let entry = Entry(id: id, host: host, request: request, adapter: adapter, onEvent: onEvent)
            guard entry.cost <= configuration.renderBudget else { throw APPlaybackError.costExceedsBudget }
            entries.append(entry)
            onEvent?(.queued)
        } catch {
            host.clear(id)
            onEvent?(.finished(.failed(error)))
        }
    }

    func visibilityChanged(_ id: UUID) {
        guard let entry = find(id) else { return }
        suspendIfHidden(entry)
        pump()
    }

    private func suspendIfHidden(_ entry: Entry) {
        guard !canPresent(entry) else { return }
        switch entry.stage {
        case .playing:
            entry.stage = .paused
            entry.timeout?.cancel()
            entry.timeout = nil
            entry.renderer?.pause()
        case .preparing:
            entry.stage = .queued
            entry.timeout?.cancel()
            entry.timeout = nil
            cancelPreparation(for: entry)
        case .ready:
            entry.stage = .queued
            let renderer = entry.renderer
            entry.renderer = nil
            let file = entry.file
            entry.file = nil
            withExtendedLifetime(file) { renderer?.stop() }
        case .queued, .paused:
            break
        }
    }

    func finish(_ id: UUID, with result: APPlaybackResult, schedule: Bool = true) {
        if let submission = submissions.removeValue(forKey: id) {
            submission.host.clear(id)
            submission.onEvent?(.finished(result))
            if schedule { pump() }
            return
        }
        guard let index = entries.firstIndex(where: { $0.id == id }) else { return }
        let entry = entries.remove(at: index)
        cancelPreparation(for: entry)
        entry.timeout?.cancel()
        entry.host?.clear(id)
        entry.renderer?.stop()
        entry.renderer?.view.removeFromSuperview()
        entry.renderer = nil
        entry.file = nil
        entry.onEvent?(.finished(result))
        if schedule { pump() }
    }

    private func setApplicationVisible(_ visible: Bool) {
        applicationVisible = visible
        for entry in entries where entry.host?.window?.windowScene == nil {
            suspendIfHidden(entry)
        }
        pump()
    }

    private func setWindowScene(_ windowScene: UIWindowScene, visible: Bool) {
        sceneVisibility.setObject(NSNumber(value: visible), forKey: windowScene)
        for entry in entries where entry.host?.window?.windowScene === windowScene {
            suspendIfHidden(entry)
        }
        pump()
    }

    private func find(_ id: UUID) -> Entry? {
        entries.first { $0.id == id }
    }

    private func canPresent(_ entry: Entry) -> Bool {
        guard let host = entry.host, host.isVisibleInWindow else { return false }
        guard let windowScene = host.window?.windowScene else { return applicationVisible }
        return sceneVisibility.object(forKey: windowScene)?.boolValue
            ?? (windowScene.activationState == .foregroundActive)
    }

    private func orderedEntries() -> [Entry] {
        entries.enumerated().sorted { left, right in
            let first = left.element.request.priority.rawValue
            let second = right.element.request.priority.rawValue
            return first == second ? left.offset < right.offset : first > second
        }.map(\.element)
    }

    private func pump() {
        guard !pumping else { return }
        pumping = true
        defer { pumping = false }

        // Recompute after callbacks, which can submit, cancel, or hide any request.
        while true {
            let ordered = orderedEntries()
            let available = configuration.renderBudget
                - entries.lazy.filter { $0.stage == .playing }.reduce(0) { $0 + $1.cost }
            if let next = ordered.first(where: {
                ($0.stage == .ready || $0.stage == .paused) && $0.cost <= available && canPresent($0)
            }) {
                present(next)
                continue
            }

            let occupied = entries.lazy.filter { $0.stage == .preparing || $0.stage == .ready }.count
            // Cancelled SDK work may still run. Keep counting it against the hard cap
            // while allowing one additional operation to use a freed logical slot.
            guard occupied < configuration.preparationLimit,
                  preparations.count <= configuration.preparationLimit,
                  let next = ordered.first(where: { $0.stage == .queued && canPresent($0) }) else { break }
            prepare(next)
        }
    }

    private func prepare(_ entry: Entry) {
        entry.stage = .preparing
        let attempt = UUID()
        entry.preparationID = attempt
        let id = entry.id
        let request = entry.request
        let adapter = entry.adapter
        let assets = assets
        preparations[attempt] = Task { [weak self] in
            defer {
                self?.preparations[attempt] = nil
                self?.pump()
            }
            do {
                try Task.checkCancellation()
                let file = try await assets.resolve(request.url)
                try Task.checkCancellation()
                let renderer = try await adapter.prepare(fileURL: file.url, request: request)
                guard let self, !Task.isCancelled, let entry = self.find(id),
                      entry.preparationID == attempt else {
                    withExtendedLifetime(file) { renderer.stop() }
                    return
                }
                entry.preparationID = nil
                entry.timeout?.cancel()
                entry.timeout = nil
                guard self.canPresent(entry) else {
                    entry.stage = .queued
                    withExtendedLifetime(file) { renderer.stop() }
                    return
                }
                entry.file = file
                entry.renderer = renderer
                entry.stage = .ready
                entry.onEvent?(.ready)
            } catch {
                guard let self, self.find(id)?.preparationID == attempt else { return }
                self.finish(id, with: .failed(error))
            }
        }
        armTimeout(entry, seconds: configuration.preparationTimeout, error: .preparationTimedOut)
        entry.onEvent?(.preparing)
    }

    private func cancelPreparation(for entry: Entry) {
        guard let attempt = entry.preparationID else { return }
        entry.preparationID = nil
        preparations[attempt]?.cancel()
    }

    private func present(_ entry: Entry) {
        let resume = entry.stage == .paused
        guard let renderer = entry.renderer, let host = entry.host else {
            finish(entry.id, with: .stopped)
            return
        }
        let id = entry.id
        entry.stage = .playing
        if !entry.presentedFrame {
            armTimeout(entry, seconds: configuration.firstFrameTimeout, error: .firstFrameTimedOut)
        }
        if resume {
            if entry.frameWhilePaused {
                receive(.firstFrame, for: id)
                guard find(id)?.stage == .playing else { return }
            }
            renderer.resume()
            return
        }
        host.mount(renderer.view)
        renderer.start { [weak self] event in self?.receive(event, for: id) }
    }

    private func receive(_ event: APRendererEvent, for id: UUID) {
        guard let entry = find(id) else { return }
        switch event {
        case .firstFrame:
            guard !entry.presentedFrame else { return }
            guard entry.stage == .playing, canPresent(entry) else {
                entry.frameWhilePaused = true
                return
            }
            entry.frameWhilePaused = false
            entry.presentedFrame = true
            entry.timeout?.cancel()
            entry.timeout = nil
            entry.onEvent?(.firstFrame)
        case .finished:
            finish(id, with: entry.presentedFrame ? .completed : .failed(APPlaybackError.finishedWithoutFirstFrame))
        case .failed(let error):
            finish(id, with: .failed(error))
        }
    }

    private func armTimeout(_ entry: Entry, seconds: TimeInterval, error: APPlaybackError) {
        entry.timeout?.cancel()
        let id = entry.id
        entry.timeout = Task { [weak self] in
            do {
                try await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
                try Task.checkCancellation()
                self?.finish(id, with: .failed(error))
            } catch {
                // A state transition cancelled this deadline.
            }
        }
    }
}
