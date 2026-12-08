import CoreMedia
import XCTest
@testable import APVAP

/// CHAR-37 定向证明：vapc 帧数的正常解析与非法拒绝，
/// 以及末帧计算先钳位再减后不再整数下溢。
/// CHAR-38 补充：帧数严格类型边界 —— 小数与 JSON 布尔不再被误桥接接受。
final class APVAPConfigValidationTests: XCTestCase {

    /// 构造最小合法 vapc JSON，info.f 可注入任意候选值。
    private func vapcData(f: Any? = nil) throws -> Data {
        var info: [String: Any] = ["v": 1, "w": 750, "h": 1334, "videoW": 750, "videoH": 1334]
        if let f { info["f"] = f }
        let config: [String: Any] = [
            "info": info,
            "src": [["srcId": "s1", "srcTag": "tag_img", "srcType": "img", "w": 100, "h": 100]],
            "frame": [["i": 0, "obj": [["srcId": "s1", "frame": [0, 0, 200, 100]]]]],
        ]
        return try JSONSerialization.data(withJSONObject: config)
    }

    private func assertConfigMalformed(_ data: Data, _ message: String,
                                       file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertThrowsError(try APVAPConfig.parse(data: data), message, file: file, line: line) { error in
            guard case APVAPError.configMalformed = error else {
                return XCTFail("期望 configMalformed，实际 \(error)", file: file, line: line)
            }
        }
    }

    // MARK: - 正常帧数

    func testNormalFrameCountParsesAndKeepsLookupBehavior() throws {
        let config = try APVAPConfig.parse(data: vapcData(f: 60))
        XCTAssertEqual(config.info.framesCount, 60)
        XCTAssertEqual(config.objects(atFrame: 0).count, 1)
        XCTAssertEqual(config.objects(atFrame: 59).count, 1)
        // 超出末帧与负序号均钳位后仍按“就近向前”命中声明的帧 0。
        XCTAssertEqual(config.objects(atFrame: 10_000).count, 1)
        XCTAssertEqual(config.objects(atFrame: -7).count, 1)
    }

    func testAbsentFrameCountStillDefaultsToZero() throws {
        let config = try APVAPConfig.parse(data: vapcData())
        XCTAssertEqual(config.info.framesCount, 0)
        XCTAssertEqual(config.objects(atFrame: 5).count, 1)
    }

    func testNumericStringFrameCountKeepsLenientLegacyBehavior() throws {
        let config = try APVAPConfig.parse(data: vapcData(f: "48"))
        XCTAssertEqual(config.info.framesCount, 48)
    }

    // MARK: - 非法帧数

    func testNegativeFrameCountIsRejected() throws {
        assertConfigMalformed(try vapcData(f: -1), "f 为 -1 应判 configMalformed")
        // Int.min 是旧实现先减后钳的唯一 trap 点，必须在解析期拦截。
        assertConfigMalformed(try vapcData(f: Int.min), "f 为 Int.min 应判 configMalformed")
    }

    func testNonLegalIntegerFrameCountIsRejected() throws {
        assertConfigMalformed(try vapcData(f: "abc"), "f 为非数字字符串应判 configMalformed")
        assertConfigMalformed(try vapcData(f: NSNull()), "f 为 null 应判 configMalformed")
    }

    func testNonFiniteFrameCountIsRejected() throws {
        // 1e999 无论被解析为 Inf 还是 JSON 解析失败，都必须以 configMalformed 拒绝。
        let json = #"{"info":{"v":1,"w":750,"h":1334,"f":1e999},"src":[],"frame":[]}"#
        assertConfigMalformed(Data(json.utf8), "f 溢出为 Inf 应判 configMalformed")
    }

    func testNonIntegralFrameCountIsRejected() throws {
        // 旧实现向零取整把 1.5 当 1、-0.5 当 0 误接受，必须精确拒绝小数。
        assertConfigMalformed(try vapcData(f: 1.5), "f 为 1.5 应判 configMalformed")
        assertConfigMalformed(try vapcData(f: -0.5), "f 为 -0.5 应判 configMalformed")
    }

    func testBooleanFrameCountIsRejected() throws {
        // 旧实现把 JSON true/false 桥接成 1/0 误接受，必须按 CFBoolean 类型拒绝。
        assertConfigMalformed(try vapcData(f: true), "f 为 true 应判 configMalformed")
        assertConfigMalformed(try vapcData(f: false), "f 为 false 应判 configMalformed")
    }

    // MARK: - 末帧计算先钳位再减

    func testFrameIndexClampsToDeclaredRangeForNormalInfo() throws {
        let info = try APVAPConfig.parse(data: vapcData(f: 60)).info
        XCTAssertEqual(APVAPRenderView.frameIndex(at: CMTime(seconds: 2, preferredTimescale: 600), info: info), 40)
        XCTAssertEqual(APVAPRenderView.frameIndex(at: CMTime(seconds: 99, preferredTimescale: 600), info: info), 59)
        XCTAssertEqual(APVAPRenderView.frameIndex(at: CMTime(seconds: -1, preferredTimescale: 600), info: info), 0)
    }

    func testFrameIndexSurvivesContextStrippedInfoWithExtremeFramesCount() throws {
        let parsed = try APVAPConfig.parse(data: vapcData(f: 60))
        // 剥离解析上下文直接构造 Info：framesCount 为 Int.min 时旧实现
        // max(framesCount - 1, 0) 整数下溢 trap，先钳位再减后应安全返回 0。
        let stripped = APVAPConfig.Info(
            version: parsed.info.version,
            framesCount: .min,
            designSize: parsed.info.designSize,
            videoSize: parsed.info.videoSize,
            orientation: parsed.info.orientation,
            fps: 20,
            isVapx: parsed.info.isVapx,
            alphaRect: parsed.info.alphaRect,
            rgbRect: parsed.info.rgbRect
        )
        XCTAssertEqual(APVAPRenderView.frameIndex(at: CMTime(seconds: 3, preferredTimescale: 600), info: stripped), 0)
        XCTAssertEqual(APVAPRenderView.frameIndex(at: CMTime(seconds: -3, preferredTimescale: 600), info: stripped), 0)
    }
}
