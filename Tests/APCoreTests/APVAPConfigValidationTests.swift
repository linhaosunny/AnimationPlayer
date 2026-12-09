import CoreMedia
import XCTest
@testable import APVAP

/// 验证原始 vapc 帧数和播放端末帧钳位。
final class APVAPConfigValidationTests: XCTestCase {

    /// 直接拼入 JSON 词法，避免测试数据在序列化时丢失精度。
    private func vapcData(f: String? = nil) -> Data {
        let field = f.map { ", \"f\": \($0)" } ?? ""
        let json = """
        {
          "info": {"v": 1, "w": 750, "h": 1334, "videoW": 750, "videoH": 1334\(field)},
          "src": [{"srcId": "s1", "srcTag": "tag_img", "srcType": "img", "w": 100, "h": 100}],
          "frame": [{"i": 0, "obj": [{"srcId": "s1", "frame": [0, 0, 200, 100]}]}]
        }
        """
        return Data(json.utf8)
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
        let config = try APVAPConfig.parse(data: vapcData(f: "60"))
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
        for token in [#""48""#, #""4\u0038""#] {
            XCTAssertEqual(try APVAPConfig.parse(data: vapcData(f: token)).info.framesCount, 48)
        }
    }

    func testIntegralNumberFormsKeepTheirExactValues() throws {
        let cases = [
            ("0", 0), ("-0.0", 0), ("60.0", 60), ("6e1", 60),
            ("6000e-2", 60), ("0.00600E+4", 60), ("6e0001", 60),
            ("9007199254740993.0", 9_007_199_254_740_993),
            ("\(Int.max)", Int.max), ("\(Int.max)00e-2", Int.max),
            ("1\(String(repeating: "0", count: 400))e-400", 1),
            ("0e999999999999999999999", 0),
        ]
        for (token, expected) in cases {
            XCTAssertEqual(try APVAPConfig.parse(data: vapcData(f: token)).info.framesCount, expected, token)
        }
    }

    func testFrameCountUsesOnlyTopLevelInfoAndDecodesEscapedKeys() throws {
        let json = #"""
        {
          "f": true,
          "other": [{"info": {"f": null}}],
          "in\u0066o": {
            "w": 750, "h": 1334,
            "note": "quote: \" brace: } comma: , fake key: \"f\": 1 \\",
            "other": {"f": "bad"},
            "\u0066": 9007199254740993.0
          }
        }
        """#
        XCTAssertEqual(try APVAPConfig.parse(data: Data(json.utf8)).info.framesCount, 9_007_199_254_740_993)
        let absent = #"{"other":{"info":{"f":-5}},"f":true,"info":{"w":750,"h":1334,"other":{"f":null}}}"#
        XCTAssertEqual(try APVAPConfig.parse(data: Data(absent.utf8)).info.framesCount, 0)
    }

    func testFrameCountSupportsUnicodeJSONEncodings() throws {
        let json = #"{"info":{"w":750,"h":1334,"f":9007199254740993.0}}"#
        let encodings: [String.Encoding] = [.utf8, .utf16, .utf16BigEndian, .utf16LittleEndian,
                                            .utf32, .utf32BigEndian, .utf32LittleEndian]
        for encoding in encodings {
            let data = try XCTUnwrap(json.data(using: encoding))
            XCTAssertEqual(try APVAPConfig.parse(data: data).info.framesCount, 9_007_199_254_740_993)
        }
        XCTAssertEqual(try APVAPConfig.parse(data: Data(("\u{FEFF}" + json).utf8)).info.framesCount, 9_007_199_254_740_993)
    }

    // MARK: - 非法帧数

    func testNegativeAndOutOfRangeFrameCountsAreRejected() {
        for token in ["-1", "\(Int.min)", "-9223372036854775809", "9223372036854775808",
                      "9223372036854775808.0", "92233720368547758080e-1", "1e999"] {
            assertConfigMalformed(vapcData(f: token), token)
        }
    }

    func testNonLegalIntegerFrameCountIsRejected() {
        for token in [#""abc""#, #""48.0""#, "null", "[]", "{}", "01", "-00", "1.", "1e+", "1 0"] {
            assertConfigMalformed(vapcData(f: token), token)
        }
    }

    func testNonIntegralFrameCountIsRejected() {
        let cases = ["1.5", "-0.5", "1.00000000000000001", "9007199254740992.5",
                     "1e-324", "-1e-324", "1001e-3", "1e-999999999999999999999"]
        for token in cases {
            assertConfigMalformed(vapcData(f: token), token)
        }
    }

    func testBooleanFrameCountIsRejected() {
        assertConfigMalformed(vapcData(f: "true"), "f 为 true 应判 configMalformed")
        assertConfigMalformed(vapcData(f: "false"), "f 为 false 应判 configMalformed")
    }

    func testDuplicateInfoAndFrameCountKeysAreRejected() {
        let cases = [
            #"{"info":{"w":750,"h":1334,"f":1},"info":{"w":750,"h":1334,"f":2}}"#,
            #"{"info":{"w":750,"h":1334,"f":1},"in\u0066o":{"w":750,"h":1334}}"#,
            #"{"info":{"w":750,"h":1334,"f":1,"f":2}}"#,
            #"{"info":{"w":750,"h":1334,"\u0066":1,"f":2}}"#,
        ]
        for json in cases {
            assertConfigMalformed(Data(json.utf8), json)
        }
    }

    func testMalformedJSONOutsideFrameCountIsRejected() {
        let json = #"{"info":{"w":750,"h":1334,"f":60.0},"other":[1}}"#
        assertConfigMalformed(Data(json.utf8), json)
    }

    // MARK: - 末帧计算先钳位再减

    func testFrameIndexClampsToDeclaredRangeForNormalInfo() throws {
        let info = try APVAPConfig.parse(data: vapcData(f: "60")).info
        XCTAssertEqual(APVAPRenderView.frameIndex(at: CMTime(seconds: 2, preferredTimescale: 600), info: info), 40)
        XCTAssertEqual(APVAPRenderView.frameIndex(at: CMTime(seconds: 99, preferredTimescale: 600), info: info), 59)
        XCTAssertEqual(APVAPRenderView.frameIndex(at: CMTime(seconds: -1, preferredTimescale: 600), info: info), 0)
    }

    func testFrameIndexSurvivesContextStrippedInfoWithExtremeFramesCount() throws {
        let parsed = try APVAPConfig.parse(data: vapcData(f: "60"))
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
