import AnimationPlayer
import SwiftUI
import UIKit

enum APDemoFormat: String, CaseIterable, Identifiable {
    case pag = "PAG", vap = "VAP", svga = "SVGA", gif = "GIF"
    var id: Self { self }

    /// 仅 PAG 与 VAP 支持图文替换；GIF/SVGA 传入替换键会收到适配器错误反馈。
    var supportsReplacements: Bool { self == .pag || self == .vap }
    var format: APFormat { APFormat(rawValue) }
    var sampleName: String { "AP\(rawValue)Sample" }
    var fileExtension: String { self == .vap ? "mp4" : rawValue.lowercased() }

    var color: Color {
        switch self {
        case .pag: return Color(red: 0.71, green: 0.62, blue: 1.0)
        case .vap: return Color(red: 0.43, green: 0.89, blue: 0.70)
        case .svga: return Color(red: 0.49, green: 0.74, blue: 1.0)
        case .gif: return Color(red: 1.0, green: 0.70, blue: 0.45)
        }
    }

    var sample: URL? {
        Bundle.main.url(forResource: sampleName, withExtension: fileExtension, subdirectory: "APResources")
    }
}

enum APDemoMode: String, CaseIterable, Identifiable {
    case single = "单格式", mixed = "混合播放", sameSource = "同源多实例"
    var id: Self { self }
}

enum APDemoSource: String, CaseIterable, Identifiable {
    case bundled = "内置", file = "本地文件", remote = "网络 URL"
    var id: Self { self }
}

@MainActor
final class APDemoTile: ObservableObject, Identifiable {
    let id = UUID()
    let format: APDemoFormat
    let player: APPlayerView
    @Published private(set) var status = "就绪"
    @Published private(set) var isVisible = true
    @Published private(set) var observedFirstFrame = false
    @Published private(set) var result: String?

    init(_ format: APDemoFormat, scene: APPlaybackScene) {
        self.format = format
        player = APPlayerView(scene: scene)
        player.accessibilityIdentifier = format.rawValue + "Player"
    }

    /// 素材缺失等未发起播放的场景：在卡片上直接给出原因，而不是停留在“就绪”。
    func skip(_ reason: String) {
        status = reason
        result = "skipped: \(reason)"
    }

    func play(_ request: APPlaybackRequest, onEvent: @escaping () -> Void) {
        observedFirstFrame = false
        result = nil
        player.play(request) { [weak self] event in
            guard let self else { return }
            switch event {
            case .queued: self.status = "排队"
            case .preparing: self.status = "读取素材"
            case .ready: self.status = "等待播放许可"
            case .firstFrame:
                self.status = "播放中"
                self.observedFirstFrame = true
            case .finished(let result):
                switch result {
                case .completed:
                    self.status = "已播完"
                    self.result = "completed"
                case .stopped:
                    self.status = "已停止"
                    self.result = "stopped"
                case .replaced:
                    self.status = "已切换"
                    self.result = "replaced"
                case .failed(let error):
                    self.status = error.localizedDescription
                    self.result = "failed: \(error.localizedDescription)"
                }
            }
            onEvent()
        }
    }

    func toggleVisibility() {
        isVisible.toggle()
        player.setVisible(isVisible)
    }
}

@MainActor
final class APDemoModel: ObservableObject {
    @Published var mode: APDemoMode = .single {
        didSet { useReplacements = mode == .mixed || format.supportsReplacements }
    }
    @Published var format: APDemoFormat = .gif {
        didSet { useReplacements = format.supportsReplacements }
    }
    @Published var source: APDemoSource = .bundled
    @Published var remote = ""
    @Published var pickedFile: URL?
    /// 默认值与初始格式 GIF 保持一致（GIF 不支持替换）；切换格式/模式时按能力重置，用户仍可手动开启。
    @Published var useReplacements = false
    @Published var replacementText = "Hello, AP!"
    @Published var loops = false
    @Published var constrained = false
    @Published private(set) var tiles: [APDemoTile] = []
    @Published private(set) var snapshot: APSceneSnapshot
    @Published var message: String?

    private var scene = APPlaybackScene.standard()

    init() {
        snapshot = scene.snapshot
        rebuild()
    }

    func rebuild() {
        scene.stopAll()
        scene = APPlaybackScene.standard(configuration: constrained ? .constrained : .standard)
        let formats: [APDemoFormat]
        switch mode {
        case .single: formats = [format]
        case .mixed: formats = APDemoFormat.allCases
        case .sameSource: formats = Array(repeating: format, count: 4)
        }
        tiles = formats.map { APDemoTile($0, scene: scene) }
        message = nil
        refreshSnapshot()
    }

    func play() {
        var reasons: [String] = []
        for tile in tiles {
            let outcome = url(for: tile.format)
            guard let url = outcome.url else {
                let reason = outcome.reason ?? "素材不可用"
                tile.skip(reason)
                reasons.append("\(tile.format.rawValue)：\(reason)")
                continue
            }
            // 仅 PAG/VAP 支持图文替换；其余格式一律传空字典，避免替换键触发适配器错误。
            let wantsReplacements = useReplacements && tile.format.supportsReplacements
            let request = APPlaybackRequest(
                url: url, format: tile.format.format,
                replacements: wantsReplacements ? replacements(for: tile.format) : [:],
                repeatMode: loops ? .forever : .count(1)
            )
            tile.play(request) { [weak self] in self?.refreshSnapshot() }
        }
        message = reasons.isEmpty ? nil : reasons.joined(separator: "；")
        refreshSnapshot()
    }

    func stop() {
        scene.stopAll()
        refreshSnapshot()
    }

    func refreshSnapshot() {
        snapshot = scene.snapshot
        // 失败路径的结束事件先于场景清理计数触发，补一次延迟刷新让指标归零。
        trailingRefresh?.cancel()
        trailingRefresh = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 200_000_000)
            guard let self, !Task.isCancelled else { return }
            self.snapshot = self.scene.snapshot
        }
    }

    private var trailingRefresh: Task<Void, Never>?

    /// 返回素材地址；不可用时附带面向用户的原因（缺少内置样例 / 未选文件 / URL 不合法）。
    private func url(for format: APDemoFormat) -> (url: URL?, reason: String?) {
        if mode == .mixed || source == .bundled {
            guard let sample = format.sample else {
                return (nil, "缺少内置 \(format.rawValue) 示例素材")
            }
            return (sample, nil)
        }
        if source == .file {
            guard let pickedFile else { return (nil, "请先选择本地文件") }
            return (pickedFile, nil)
        }
        let text = remote.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: text),
              ["http", "https"].contains(url.scheme?.lowercased() ?? ""), url.host != nil else {
            return (nil, "请输入完整的 HTTP(S) URL")
        }
        return (url, nil)
    }

    private func replacements(for format: APDemoFormat) -> [APResourceKey: APReplacement] {
        let badge = UIGraphicsImageRenderer(size: CGSize(width: 120, height: 120)).image { context in
            let square = CGRect(x: 0, y: 0, width: 120, height: 120)
            let colors = [UIColor(red: 0.18, green: 0.28, blue: 0.58, alpha: 1).cgColor,
                          UIColor(red: 0.35, green: 0.87, blue: 0.67, alpha: 1).cgColor]
            if let gradient = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors as CFArray, locations: nil) {
                context.cgContext.clip(to: square)
                context.cgContext.drawLinearGradient(gradient, start: .zero, end: CGPoint(x: 120, y: 120), options: [])
            }
            let text = "AP" as NSString
            let attributes: [NSAttributedString.Key: Any] = [
                .font: UIFont.systemFont(ofSize: 47, weight: .heavy), .foregroundColor: UIColor.white
            ]
            let size = text.size(withAttributes: attributes)
            text.draw(at: CGPoint(x: (120 - size.width) / 2, y: (120 - size.height) / 2), withAttributes: attributes)
        }
        // GIF/SVGA 不支持替换，仍按原样传入，由适配器返回错误反馈。
        return format == .vap
            ? [.tag("icon"): .image(badge), .tag("text"): .text(replacementText)]
            : [.imageIndex(0): .image(badge), .textIndex(0): .text(replacementText)]
    }

    #if DEBUG
    func runSmokeTest() async {
        guard ProcessInfo.processInfo.arguments.contains("-ap-smoke") else { return }
        mode = .mixed
        useReplacements = true
        loops = false
        rebuild()
        try? await Task.sleep(nanoseconds: 400_000_000)
        play()
        var peak = 0
        for _ in 0..<300 {
            refreshSnapshot()
            peak = max(peak, snapshot.playingCount)
            if tiles.allSatisfy({ $0.result != nil }) { break }
            try? await Task.sleep(nanoseconds: 100_000_000)
        }
        let results = tiles.map { ["format": $0.format.rawValue,
                                   "firstFrame": $0.observedFirstFrame,
                                   "result": $0.result ?? "timed out"] }
        let evidence: [String: Any] = ["results": results, "peakConcurrent": peak, "activeAfter": snapshot.playingCount]
        if let url = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first,
           let data = try? JSONSerialization.data(withJSONObject: evidence, options: [.prettyPrinted, .sortedKeys]) {
            try? data.write(to: url.appendingPathComponent("APSmokeResult.json"), options: .atomic)
        }
        loops = true
        play()
    }
    #endif
}
