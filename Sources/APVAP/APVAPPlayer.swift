import Foundation
import APCore

/// VAP 格式适配器：从已就绪的本地文件创建单次消费渲染器。
/// 后台解析 mp4 中的 vapc 配置，主线程完成融合图准备与渲染器构建。
@MainActor
public final class APVAPPlayer: APFormatAdapter {

    public let format: APFormat = .vap
    /// AVFoundation 硬解 + Core Image 合成，成本中等。
    public let renderCost: Int = 2

    public init() {}

    public func prepare(fileURL: URL, request: APPlaybackRequest) async throws -> any APRenderer {
        // 解析与 JSON 反序列化放到后台，避免阻塞主线程。
        let config = try await Task.detached(priority: .userInitiated) { () -> APVAPConfig in
            guard let data = try APVAPMP4BoxParser.firstBox(named: "vapc", in: fileURL) else {
                throw APVAPError.configMissing
            }
            return try APVAPConfig.parse(data: data)
        }.value
        try Self.validate(replacements: request.replacements, config: config)
        // 渲染器必须持有 prepare 解析出的本地 fileURL：远程 request.url 会绕过
        // 集中下载与文件缓存，且缓存文件租约只在播放会话期间持有。
        return APVAPRenderer(config: config, request: request, mediaURL: fileURL)
    }

    /// 替换键校验：VAP 只接受素材声明的 `.tag`，且值类型需与槽类型一致。
    static func validate(replacements: [APResourceKey: APReplacement], config: APVAPConfig) throws {
        for (key, value) in replacements {
            guard case .tag(let tag) = key else {
                throw APVAPError.unsupportedReplacementKey
            }
            guard let source = config.source(withTag: tag) else {
                throw APVAPError.unknownTag(tag)
            }
            let needsImage: Bool
            switch source.kind {
            case .image, .legacyImageURL: needsImage = true
            case .text, .legacyTextString: needsImage = false
            }
            let isImage: Bool
            switch value {
            case .image: isImage = true
            case .text: isImage = false
            }
            if needsImage != isImage {
                let expected = needsImage ? "UIImage" : "String"
                let got = isImage ? "UIImage" : "String"
                throw APVAPError.replacementTypeMismatch(tag: tag, detail: "需要 \(expected)，传入 \(got)")
            }
        }
    }
}
