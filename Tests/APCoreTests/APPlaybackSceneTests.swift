import UIKit
import XCTest
@testable import APCore

final class APPlaybackSceneTests: XCTestCase {
    @MainActor
    func testStoppingActiveRequestStartsWaitingPlayer() async throws {
        let harness = try APSceneHarness()
        let first = harness.player()
        let second = harness.player()
        var ended: [String] = []

        first.play(harness.request) { event in
            if case .finished(.stopped) = event { ended.append("stopped") }
        }
        second.play(harness.request)
        let parked = await waitFor { harness.adapter.renderers.count == 2 }
        XCTAssertTrue(parked)
        XCTAssertEqual(harness.scene.snapshot.playingCount, 1)
        XCTAssertEqual(harness.scene.snapshot.pendingCount, 1)
        XCTAssertEqual(harness.adapter.renderers.map(\.starts), [1, 0])

        first.stop()
        XCTAssertEqual(ended, ["stopped"])
        XCTAssertEqual(harness.adapter.renderers.map(\.starts), [1, 1])
        harness.adapter.renderers[0].reportLateCompletion()
        XCTAssertEqual(ended, ["stopped"])
        XCTAssertEqual(harness.scene.snapshot.playingCount, 1)

        harness.scene.stopAll()
        XCTAssertEqual(harness.scene.snapshot.playingCount, 0)
    }

    @MainActor
    func testHiddenPlayerYieldsPermitAndResumesWhenAvailable() async throws {
        let harness = try APSceneHarness()
        let first = harness.player()
        let second = harness.player()

        first.play(harness.request)
        second.play(harness.request)
        let parked = await waitFor { harness.adapter.renderers.count == 2 }
        XCTAssertTrue(parked)
        first.setVisible(false)
        XCTAssertEqual(harness.adapter.renderers[0].pauses, 1)
        XCTAssertEqual(harness.adapter.renderers[1].starts, 1)
        first.setVisible(true)
        XCTAssertEqual(harness.adapter.renderers[0].resumes, 0)
        second.stop()
        XCTAssertEqual(harness.adapter.renderers[0].resumes, 1)
        harness.scene.stopAll()
    }

    @MainActor
    func testSupersededPreparationCannotMountARenderer() async throws {
        let harness = try APSceneHarness()
        let player = harness.player()
        var reasons: [String] = []
        player.play(harness.request) { event in
            if case .finished(.replaced) = event { reasons.append("replaced") }
        }
        player.play(harness.request) { event in
            if case .finished(.stopped) = event { reasons.append("stopped") }
        }
        let played = await waitFor { harness.scene.snapshot.playingCount == 1 }
        XCTAssertTrue(played)
        player.stop()
        XCTAssertEqual(reasons, ["replaced", "stopped"])
        XCTAssertEqual(harness.adapter.renderers.map(\.starts), [1])
    }

    @MainActor
    func testStopFromReplacementCallbackStopsNewRequestAndStartsWaitingPlayer() async throws {
        let harness = try APSceneHarness()
        let first = harness.player()
        let second = harness.player()
        var oldTerminals = 0
        var replacementTerminals = 0

        first.play(harness.request) { event in
            guard case .finished(let result) = event else { return }
            guard case .replaced = result else { return XCTFail("Expected replacement") }
            oldTerminals += 1
            first.stop()
        }
        second.play(harness.request)
        let parked = await waitFor { harness.adapter.renderers.count == 2 }
        XCTAssertTrue(parked)
        XCTAssertEqual(harness.adapter.renderers.map(\.starts), [1, 0])

        first.play(harness.request) { event in
            guard case .finished(.stopped) = event else { return XCTFail("Expected stop before submission") }
            replacementTerminals += 1
        }

        let previousRenderer = try XCTUnwrap(harness.adapter.renderers.first)
        previousRenderer.reportLateCompletion()
        XCTAssertEqual(oldTerminals, 1)
        XCTAssertEqual(replacementTerminals, 1)
        XCTAssertEqual(harness.adapter.renderers.map(\.starts), [1, 1])
        harness.scene.stopAll()
    }

    @MainActor
    func testNestedPlayReplacesUnsubmittedRequestAndStopAllSeesNewestSubmission() async throws {
        let harness = try APSceneHarness()
        let player = harness.player()
        var terminals: [String] = []

        player.play(harness.request) { event in
            guard case .finished(.replaced) = event else { return }
            terminals.append("original replaced")
            player.play(harness.request) { event in
                guard case .finished(.stopped) = event else { return XCTFail("Expected newest request to stop") }
                terminals.append("nested stopped")
            }
        }
        player.play(harness.request) { event in
            guard case .finished(.replaced) = event else { return XCTFail("Expected only a replacement") }
            terminals.append("outer replaced")
            harness.scene.stopAll()
        }

        XCTAssertEqual(terminals, ["original replaced", "outer replaced", "nested stopped"])
        XCTAssertEqual(harness.scene.snapshot.pendingCount, 0)
        XCTAssertEqual(harness.scene.snapshot.preparingCount, 0)
    }

    @MainActor
    func testCompletionWithoutFirstFrameFailsAndReleasesPermit() async throws {
        let harness = try APSceneHarness()
        harness.adapter.reportsFrames = false
        let first = harness.player()
        let second = harness.player()
        var failures = 0

        first.play(harness.request) { event in
            guard case .finished(let result) = event else { return }
            guard case .failed(APPlaybackError.finishedWithoutFirstFrame) = result else {
                return XCTFail("Expected a missing-frame failure")
            }
            failures += 1
        }
        second.play(harness.request)
        let parked = await waitFor { harness.adapter.renderers.count == 2 }
        XCTAssertTrue(parked)
        let firstRenderer = try XCTUnwrap(harness.adapter.renderers.first)
        firstRenderer.reportLateCompletion()
        firstRenderer.reportLateCompletion()
        XCTAssertEqual(failures, 1)
        XCTAssertEqual(harness.adapter.renderers.map(\.starts), [1, 1])
        harness.scene.stopAll()
    }

    @MainActor
    func testNonCooperativeTimeoutReleasesLogicalSlotWithBoundedInFlightWork() async throws {
        let harness = try APSceneHarness(preparationTimeout: 0.2)
        harness.adapter.holdCalls = [1, 2]
        defer {
            harness.scene.stopAll()
            harness.adapter.release(call: 1)
            harness.adapter.release(call: 2)
        }
        let first = harness.player()
        let second = harness.player()
        let third = harness.player()
        var timeouts = 0
        let onEvent: @MainActor (APPlaybackEvent) -> Void = { event in
            guard case .finished(let result) = event else { return }
            guard case .failed(APPlaybackError.preparationTimedOut) = result else { return }
            timeouts += 1
        }
        first.play(harness.request, onEvent: onEvent)
        second.play(harness.request, onEvent: onEvent)
        third.play(harness.request)

        let secondStarted = await waitFor { harness.adapter.callCount == 2 }
        XCTAssertTrue(secondStarted)
        XCTAssertEqual(timeouts, 1)
        XCTAssertEqual(harness.scene.snapshot.preparingCount, 1)
        let bothTimedOut = await waitFor { timeouts == 2 }
        XCTAssertTrue(bothTimedOut)
        XCTAssertEqual(harness.adapter.callCount, 2)
        XCTAssertEqual(harness.scene.snapshot.pendingCount, 1)
        XCTAssertEqual(harness.scene.snapshot.preparingCount, 0)

        harness.adapter.release(call: 1)
        let thirdPlaying = await waitFor { harness.scene.snapshot.playingCount == 1 }
        XCTAssertTrue(thirdPlaying)
        XCTAssertEqual(harness.adapter.callCount, 3)
        XCTAssertEqual(harness.adapter.renderers.map(\.starts), [0, 1])
        XCTAssertEqual(harness.adapter.renderers.first?.stops, 1)
    }

    @MainActor
    func testHiddenPreparationRestartsAndDiscardsItsStaleRenderer() async throws {
        let harness = try APSceneHarness()
        harness.adapter.holdCalls = [1]
        defer {
            harness.scene.stopAll()
            harness.adapter.release(call: 1)
        }
        let player = harness.player()
        player.play(harness.request)
        let started = await waitFor { harness.adapter.callCount == 1 }
        XCTAssertTrue(started)

        player.removeFromSuperview()
        XCTAssertEqual(harness.scene.snapshot.preparingCount, 0)
        XCTAssertEqual(harness.scene.snapshot.pendingCount, 1)
        harness.window.rootViewController?.view.addSubview(player)
        let restarted = await waitFor { harness.scene.snapshot.playingCount == 1 }
        XCTAssertTrue(restarted)
        XCTAssertEqual(harness.adapter.callCount, 2)

        harness.adapter.release(call: 1)
        let discarded = await waitFor { harness.adapter.renderers.count == 2 }
        XCTAssertTrue(discarded)
        XCTAssertEqual(harness.adapter.renderers.map(\.starts), [1, 0])
        XCTAssertEqual(harness.adapter.renderers.last?.stops, 1)
        XCTAssertEqual(harness.scene.snapshot.playingCount, 1)
    }

    @MainActor
    func testMissingFirstFrameReleasesPermit() async throws {
        let harness = try APSceneHarness(firstFrameTimeout: 0.08)
        harness.adapter.reportsFrames = false
        let player = harness.player()
        var failed = false
        player.play(harness.request) { event in
            if case .finished(.failed(let error as APPlaybackError)) = event,
               case .firstFrameTimedOut = error {
                failed = true
            }
        }
        let timedOut = await waitFor { failed }
        XCTAssertTrue(timedOut)
        XCTAssertEqual(harness.scene.snapshot.playingCount, 0)
        XCTAssertEqual(harness.adapter.renderers.first?.stops, 1)
    }

    @MainActor
    func testFrameDeliveredWhilePausedIsReportedAfterResume() async throws {
        let harness = try APSceneHarness()
        harness.adapter.reportsFrames = false
        let player = harness.player()
        var events: [String] = []
        player.play(harness.request) { event in
            if case .firstFrame = event { events.append("frame") }
            if case .finished(.completed) = event { events.append("completed") }
        }
        let started = await waitFor { harness.scene.snapshot.playingCount == 1 }
        XCTAssertTrue(started)
        let renderer = try XCTUnwrap(harness.adapter.renderers.first)

        player.setVisible(false)
        renderer.reportFrame()
        XCTAssertTrue(events.isEmpty)
        player.setVisible(true)
        renderer.reportFrame()
        renderer.reportLateCompletion()
        XCTAssertEqual(events, ["frame", "completed"])
    }

    @MainActor
    private func waitFor(_ condition: () -> Bool) async -> Bool {
        for _ in 0..<150 {
            if condition() { return true }
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
        return condition()
    }
}

@MainActor
private final class APSceneHarness {
    let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 100, height: 100))
    let adapter = APSceneTestAdapter()
    let scene: APPlaybackScene
    let request: APPlaybackRequest

    init(preparationTimeout: TimeInterval = 5, firstFrameTimeout: TimeInterval = 2) throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID()).gif")
        try Data([1]).write(to: file)
        request = APPlaybackRequest(url: file)
        scene = APPlaybackScene(adapters: [adapter], configuration: APSceneConfiguration(
            preparationLimit: 1, renderBudget: 1, preparationTimeout: preparationTimeout,
            firstFrameTimeout: firstFrameTimeout
        ))
        window.rootViewController = UIViewController()
        window.isHidden = false
    }

    deinit {
        try? FileManager.default.removeItem(at: request.url)
    }

    func player() -> APPlayerView {
        let player = APPlayerView(scene: scene)
        window.rootViewController?.view.addSubview(player)
        return player
    }
}

@MainActor
private final class APSceneTestAdapter: APFormatAdapter {
    var format: APFormat { .gif }
    var renderCost: Int { 1 }
    var reportsFrames = true
    var renderers: [APSceneTestRenderer] = []
    var holdCalls: Set<Int> = []
    private(set) var callCount = 0
    private var suspended: [Int: CheckedContinuation<Void, Never>] = [:]

    func prepare(fileURL: URL, request: APPlaybackRequest) async throws -> any APRenderer {
        callCount += 1
        let call = callCount
        if holdCalls.contains(call) {
            await withCheckedContinuation { suspended[call] = $0 }
        }
        let renderer = APSceneTestRenderer(reportsFrames: reportsFrames)
        renderers.append(renderer)
        return renderer
    }

    func release(call: Int) {
        suspended.removeValue(forKey: call)?.resume()
    }
}

@MainActor
private final class APSceneTestRenderer: APRenderer {
    let view = UIView()
    let reportsFrames: Bool
    private var events: (@MainActor (APRendererEvent) -> Void)?
    private(set) var starts = 0
    private(set) var pauses = 0
    private(set) var resumes = 0
    private(set) var stops = 0

    init(reportsFrames: Bool) {
        self.reportsFrames = reportsFrames
    }

    func start(events: @escaping @MainActor (APRendererEvent) -> Void) {
        starts += 1
        self.events = events
        if reportsFrames { events(.firstFrame) }
    }

    func pause() { pauses += 1 }
    func resume() { resumes += 1 }
    func stop() { stops += 1 }

    func reportFrame() { events?(.firstFrame) }
    func reportLateCompletion() { events?(.finished) }
}
