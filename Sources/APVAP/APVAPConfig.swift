import Foundation
import CoreGraphics
import APCore

/// VAP 适配过程中的错误类型。
public enum APVAPError: Error {
    /// 素材文件无法读取。
    case fileUnreadable(underlying: Error)
    /// mp4 中未找到 vapc 配置 box。
    case configMissing
    /// vapc JSON 结构不合法或缺少关键字段。
    case configMalformed(String)
    /// VAP 仅支持以 `.tag` 声明的融合替换键。
    case unsupportedReplacementKey
    /// 素材未声明该 tag。
    case unknownTag(String)
    /// 替换值类型与素材声明的槽类型不匹配。
    case replacementTypeMismatch(tag: String, detail: String)
}

extension APVAPError: LocalizedError {
    public var errorDescription: String? {
        switch self {
        case .fileUnreadable(let underlying):
            return "APVAP: 素材文件不可读 (\(underlying.localizedDescription))"
        case .configMissing:
            return "APVAP: mp4 中未找到 vapc 配置 box"
        case .configMalformed(let reason):
            return "APVAP: vapc 配置不合法 (\(reason))"
        case .unsupportedReplacementKey:
            return "APVAP: VAP 仅支持 .tag(String) 替换键"
        case .unknownTag(let tag):
            return "APVAP: 素材未声明 tag \"\(tag)\""
        case .replacementTypeMismatch(let tag, let detail):
            return "APVAP: tag \"\(tag)\" 替换值类型不匹配 (\(detail))"
        }
    }
}

/// 官方 vapc JSON 的 Swift 模型。坐标均为左上角原点：
/// `alphaRect` / `rgbRect` / `maskRect` 位于视频帧像素坐标系，
/// `renderRect` 位于设计稿（info.w × info.h）坐标系。
public struct APVAPConfig: Sendable {
    public struct Info: Sendable {
        public let version: Int
        public let framesCount: Int
        public let designSize: CGSize
        public let videoSize: CGSize
        /// 1 竖屏 / 2 横屏。
        public let orientation: Int
        public let fps: Int
        public let isVapx: Bool
        public let alphaRect: CGRect
        public let rgbRect: CGRect
    }

    public enum SourceKind: String, Sendable {
        case image = "img"
        case text = "txt"
        /// 旧版字段，按现代等价类型解释。
        case legacyImageURL = "imgUrl"
        case legacyTextString = "textStr"
    }

    public enum FitType: String, Sendable {
        case fitXY
        case centerFull
    }

    public struct Source: Sendable {
        public let id: String
        public let kind: SourceKind
        public let tag: String
        public let colorHex: String?
        public let style: String?
        public let size: CGSize
        public let fit: FitType
    }

    public struct FrameObject: Sendable {
        public let sourceID: String
        /// 设计坐标系中的渲染矩形。
        public let renderRect: CGRect
        /// 视频帧坐标系中的遮罩矩形；nil 表示无遮罩。
        public let maskRect: CGRect?
        public let z: Int
        /// 遮罩旋转角度（度）。
        public let maskRotation: Int
    }

    public let info: Info
    public let sources: [Source]
    private let framesByIndex: [Int: [FrameObject]]
    private let sortedFrameIndexes: [Int]

    public func source(withTag tag: String) -> Source? {
        sources.first { $0.tag == tag }
    }

    /// 取指定帧序号的融合对象；素材只声明部分帧时按“就近向前”取值。
    public func objects(atFrame index: Int) -> [FrameObject] {
        // 先钳位再减：绕过解析直接构造的 Info 可能带负 framesCount（含 Int.min），
        // 先减后钳会整数下溢 trap；钳到 ≥1 再减保证末帧序号恒 ≥0，正常素材结果不变。
        let last = max(info.framesCount, 1) - 1
        let clamped = min(max(index, 0), last)
        var candidate: Int?
        for i in sortedFrameIndexes {
            if i <= clamped { candidate = i } else { break }
        }
        guard let key = candidate else { return [] }
        return framesByIndex[key] ?? []
    }

    /// 从 vapc box 数据解析配置。
    public static func parse(data: Data) throws -> APVAPConfig {
        let raw: Any
        do {
            raw = try JSONSerialization.jsonObject(with: data)
        } catch {
            throw APVAPError.configMalformed("JSON 解析失败: \(error.localizedDescription)")
        }
        guard let root = raw as? [String: Any] else {
            throw APVAPError.configMalformed("根节点不是对象")
        }
        guard let infoDic = root["info"] as? [String: Any] else {
            throw APVAPError.configMalformed("缺少 info")
        }
        let videoW = Self.double(infoDic, "videoW")
        let videoH = Self.double(infoDic, "videoH")
        guard let w = Self.double(infoDic, "w"), let h = Self.double(infoDic, "h"),
              w > 0, h > 0 else {
            throw APVAPError.configMalformed("info.w / info.h 非法")
        }
        // 兼容旧版素材：未声明区域时按左右对分的经典布局处理。
        let fallbackHalfW = (videoW ?? w * 2) / 2
        let videoSize = CGSize(width: videoW ?? w * 2, height: videoH ?? h)
        let rgbRect = Self.rect(infoDic, "rgbFrame")
            ?? CGRect(x: 0, y: 0, width: fallbackHalfW, height: videoSize.height)
        let alphaRect = Self.rect(infoDic, "aFrame")
            ?? CGRect(x: fallbackHalfW, y: 0, width: max(videoSize.width - fallbackHalfW, 0), height: videoSize.height)
        // f 是两处末帧计算的上界，负数会使其下溢：存在但非合法非负整数时
        // 在解析期拒绝，缺省沿用 0。走专用严格解析，不与 v/orien 等宽容字段
        // 共用 int：那会把 JSON 布尔桥接成 0/1、把小数向零取整后误接受。
        let framesCount: Int
        if infoDic.keys.contains("f") {
            guard let declared = Self.frameCount(infoDic, "f"), declared >= 0 else {
                throw APVAPError.configMalformed("info.f 帧数非法或为负")
            }
            framesCount = declared
        } else {
            framesCount = 0
        }
        let info = Info(
            version: Self.int(infoDic, "v") ?? 1,
            framesCount: framesCount,
            designSize: CGSize(width: w, height: h),
            videoSize: videoSize,
            orientation: Self.int(infoDic, "orien") ?? 1,
            fps: max(Self.int(infoDic, "fps") ?? 20, 1),
            isVapx: Self.int(infoDic, "isVapx") == 1,
            alphaRect: alphaRect,
            rgbRect: rgbRect
        )

        var sources: [Source] = []
        // srcId 是渲染层的唯一键，重复会让下游字典构建崩溃，必须在解析期拒绝。
        var seenSourceIDs = Set<String>()
        for srcDic in root["src"] as? [[String: Any]] ?? [] {
            guard let id = srcDic["srcId"] as? String,
                  let tag = srcDic["srcTag"] as? String,
                  let kindRaw = srcDic["srcType"] as? String,
                  let kind = SourceKind(rawValue: kindRaw) else { continue }
            guard seenSourceIDs.insert(id).inserted else {
                throw APVAPError.configMalformed("src 存在重复的 srcId \"\(id)\"")
            }
            sources.append(Source(
                id: id,
                kind: kind,
                tag: tag,
                colorHex: srcDic["color"] as? String,
                style: srcDic["style"] as? String,
                size: CGSize(width: Self.double(srcDic, "w") ?? 0, height: Self.double(srcDic, "h") ?? 0),
                fit: (srcDic["fitType"] as? String).flatMap(FitType.init(rawValue:)) ?? .fitXY
            ))
        }

        var framesByIndex: [Int: [FrameObject]] = [:]
        for frameDic in root["frame"] as? [[String: Any]] ?? [] {
            guard let index = frameDic["i"] as? Int else { continue }
            var objects: [FrameObject] = []
            for objDic in frameDic["obj"] as? [[String: Any]] ?? [] {
                guard let sourceID = objDic["srcId"] as? String else { continue }
                let renderRect = Self.rect(objDic, "frame") ?? .zero
                objects.append(FrameObject(
                    sourceID: sourceID,
                    renderRect: renderRect,
                    maskRect: Self.rect(objDic, "mFrame"),
                    z: objDic["z"] as? Int ?? 0,
                    maskRotation: objDic["mt"] as? Int ?? 0
                ))
            }
            framesByIndex[index] = objects.sorted { $0.z < $1.z }
        }
        guard !framesByIndex.isEmpty || sources.isEmpty else {
            throw APVAPError.configMalformed("缺少 frame 声明")
        }
        return APVAPConfig(
            info: info,
            sources: sources,
            framesByIndex: framesByIndex,
            sortedFrameIndexes: framesByIndex.keys.sorted()
        )
    }

    // MARK: - JSON 宽容取值

    private static func int(_ dic: [String: Any], _ key: String) -> Int? {
        if let v = dic[key] as? Int { return v }
        // JSON 大数（如 1e999 解析为 Inf）或 NaN 直接 Int(v) 会 trap，必须走安全转换。
        if let v = dic[key] as? Double { return Int(exactly: v.rounded(.towardZero)) }
        if let v = dic[key] as? String { return Int(v) }
        return nil
    }

    /// f 专用严格整数解析。JSON 布尔经 JSONSerialization 产出 CFBoolean 包装的
    /// NSNumber，`as? Int` 会静默桥接成 0/1，必须先按 CoreFoundation 类型排除；
    /// 数值仅接受精确整数（小数、NaN/Inf、越界一律拒绝），字符串保留正整数兼容。
    private static func frameCount(_ dic: [String: Any], _ key: String) -> Int? {
        if let number = dic[key] as? NSNumber, CFGetTypeID(number) == CFBooleanGetTypeID() {
            return nil
        }
        if let v = dic[key] as? Int { return v }
        if let v = dic[key] as? Double { return Int(exactly: v) }
        if let v = dic[key] as? String { return Int(v) }
        return nil
    }

    private static func double(_ dic: [String: Any], _ key: String) -> Double? {
        if let v = dic[key] as? Double { return v }
        if let v = dic[key] as? Int { return Double(v) }
        if let v = dic[key] as? String { return Double(v) }
        return nil
    }

    /// [x, y, w, h] 四元数组 → CGRect。
    private static func rect(_ dic: [String: Any], _ key: String) -> CGRect? {
        guard let arr = dic[key] as? [Any], arr.count == 4,
              let x = arr[0] as? NSNumber, let y = arr[1] as? NSNumber,
              let w = arr[2] as? NSNumber, let h = arr[3] as? NSNumber else { return nil }
        return CGRect(x: x.doubleValue, y: y.doubleValue, width: w.doubleValue, height: h.doubleValue)
    }
}
