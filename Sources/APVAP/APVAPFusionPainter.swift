import UIKit
import APCore

/// 将宿主提供的替换值（UIImage / String）绘制为融合层源图。
@MainActor
enum APVAPFusionPainter {

    /// 为素材声明的每个融合槽准备源图；未提供替换值的槽返回 nil（该层不渲染）。
    static func sourceImages(config: APVAPConfig,
                             replacements: [APResourceKey: APReplacement]) -> [String: UIImage] {
        var images: [String: UIImage] = [:]
        for source in config.sources {
            guard let replacement = replacements[.tag(source.tag)] else { continue }
            switch (source.kind, replacement) {
            case (.image, .image(let uiImage)), (.legacyImageURL, .image(let uiImage)):
                images[source.id] = uiImage
            case (.text, .text(let text)), (.legacyTextString, .text(let text)):
                guard !text.isEmpty, source.size.width > 0, source.size.height > 0 else { continue }
                images[source.id] = textImage(
                    text: text,
                    colorHex: source.colorHex,
                    bold: source.style == "b",
                    canvasSize: source.size
                )
            default:
                // 类型不匹配在适配器 prepare 阶段已拒绝，此处不再处理。
                continue
            }
        }
        return images
    }

    /// 按素材声明的画布尺寸绘制文字，居中且自动缩字号适配宽度。
    static func textImage(text: String, colorHex: String?, bold: Bool, canvasSize: CGSize) -> UIImage {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 2
        format.opaque = false
        let renderer = UIGraphicsImageRenderer(size: canvasSize, format: format)
        return renderer.image { ctx in
            let color = Self.color(fromHex: colorHex) ?? .white
            let attributes: [NSAttributedString.Key: Any] = [
                .foregroundColor: color,
                .font: bold ? UIFont.boldSystemFont(ofSize: canvasSize.height * 0.62)
                            : UIFont.systemFont(ofSize: canvasSize.height * 0.62),
            ]
            var attributed = NSAttributedString(string: text, attributes: attributes)
            var bounds = attributed.boundingRect(
                with: CGSize(width: .greatestFiniteMagnitude, height: canvasSize.height),
                options: [.usesLineFragmentOrigin], context: nil
            )
            // 超宽时按比例缩小字号，保持单行完整。
            if bounds.width > canvasSize.width, bounds.width > 0 {
                let ratio = canvasSize.width / bounds.width
                let shrunk = NSAttributedString(string: text, attributes: attributes.merging([
                    .font: bold ? UIFont.boldSystemFont(ofSize: canvasSize.height * 0.62 * ratio)
                                : UIFont.systemFont(ofSize: canvasSize.height * 0.62 * ratio),
                ]) { _, new in new })
                attributed = shrunk
                bounds = shrunk.boundingRect(
                    with: CGSize(width: .greatestFiniteMagnitude, height: canvasSize.height),
                    options: [.usesLineFragmentOrigin], context: nil
                )
            }
            let drawRect = CGRect(
                x: (canvasSize.width - ceil(bounds.width)) / 2,
                y: (canvasSize.height - ceil(bounds.height)) / 2,
                width: ceil(bounds.width),
                height: ceil(bounds.height)
            )
            attributed.draw(in: drawRect)
        }
    }

    /// 解析 "#RRGGBB" / "RRGGBB" 颜色。
    static func color(fromHex hex: String?) -> UIColor? {
        guard var value = hex?.trimmingCharacters(in: .whitespaces) else { return nil }
        if value.hasPrefix("#") { value.removeFirst() }
        guard value.count == 6, let rgb = UInt64(value, radix: 16) else { return nil }
        return UIColor(
            red: CGFloat((rgb >> 16) & 0xFF) / 255.0,
            green: CGFloat((rgb >> 8) & 0xFF) / 255.0,
            blue: CGFloat(rgb & 0xFF) / 255.0,
            alpha: 1
        )
    }
}
