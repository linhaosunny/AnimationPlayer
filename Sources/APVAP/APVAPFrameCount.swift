import Foundation

enum APVAPFrameCount {
    private static let maxDigits = String(Int.max).utf8.count

    static func prepareJSON(_ data: Data) throws -> (data: Data, numericCount: Int?) {
        var scanner = try APVAPJSONMemberScanner(data)
        guard let info = try scanner.member("info", inObjectAt: scanner.rootStart),
              let frameCount = try scanner.member("f", inObjectAt: info.lowerBound),
              let first = scanner.bytes[frameCount].first,
              first == UInt8(ascii: "-") || isDigit(first) else {
            return (data, nil)
        }
        guard let count = exactInteger(scanner.bytes[frameCount]) else {
            throw APVAPError.configMalformed("info.f 帧数非法或为负")
        }
        // 已校验的帧数单独传递，避免 Foundation 将原始系数和指数转换成 NSNumber 时发生舍入。
        scanner.bytes.replaceSubrange(frameCount, with: [UInt8(ascii: "0")])
        return (Data(scanner.bytes), count)
    }

    private static func isDigit(_ byte: UInt8) -> Bool {
        (UInt8(ascii: "0")...UInt8(ascii: "9")).contains(byte)
    }

    private static func exactInteger(_ token: ArraySlice<UInt8>) -> Int? {
        let zero = UInt8(ascii: "0")
        var index = token.startIndex
        var significantDigits = 0
        var trailingZeros = 0
        var prefix: [UInt8] = []

        func consume(_ byte: UInt8) -> Bool {
            guard index < token.endIndex, token[index] == byte else { return false }
            index += 1
            return true
        }

        func scanDigits() -> Int {
            let start = index
            while index < token.endIndex, isDigit(token[index]) {
                let digit = token[index]
                index += 1
                if significantDigits == 0, digit == zero { continue }
                significantDigits += 1
                trailingZeros = digit == zero ? trailingZeros + 1 : 0
                if prefix.count < maxDigits { prefix.append(digit) }
            }
            return index - start
        }

        let negative = consume(UInt8(ascii: "-"))
        // JSON 的整数部分只有在单独为零时才允许前导零。
        guard consume(zero) || scanDigits() > 0 else { return nil }
        var fractionDigits = 0
        if consume(UInt8(ascii: ".")) {
            fractionDigits = scanDigits()
            guard fractionDigits > 0 else { return nil }
        }

        var exponent = 0
        if consume(UInt8(ascii: "e")) || consume(UInt8(ascii: "E")) {
            let negativeExponent = consume(UInt8(ascii: "-"))
            if !negativeExponent { _ = consume(UInt8(ascii: "+")) }
            let digits = token[index...]
            guard !digits.isEmpty, digits.allSatisfy(isDigit) else { return nil }
            if significantDigits == 0 { return 0 }
            let magnitude = digits.drop(while: { $0 == zero })
            if !magnitude.isEmpty {
                guard magnitude.count <= maxDigits,
                      let value = Int(String(decoding: magnitude, as: UTF8.self)) else { return nil }
                exponent = negativeExponent ? -value : value
            }
            index = token.endIndex
        }
        guard index == token.endIndex else { return nil }
        if significantDigits == 0 { return 0 }
        guard !negative else { return nil }

        // 缩小数值只能舍去末尾的零。先限制最终位数，再构造整数文本。
        let (shift, overflow) = exponent.subtractingReportingOverflow(fractionDigits)
        guard !overflow, shift >= -trailingZeros, shift <= maxDigits - significantDigits else { return nil }
        let count = significantDigits + shift
        var integer = Array(prefix.prefix(count))
        integer.append(contentsOf: repeatElement(zero, count: count - integer.count))
        return Int(String(decoding: integer, as: UTF8.self))
    }
}

/// 定位当前 JSON 对象的成员并跳过无关值。完整 JSON 由 Foundation 校验。
private struct APVAPJSONMemberScanner {
    var bytes: [UInt8]
    private var index = 0

    var rootStart: Int { bytes.starts(with: [0xEF, 0xBB, 0xBF]) ? 3 : 0 }

    init(_ data: Data) throws {
        // 兼容 Foundation 支持的 UTF-8、UTF-16 和 UTF-32，包含有无 BOM 的输入。
        let prefix = Array(data.prefix(4))
        let encoding: String.Encoding?
        if prefix.count < 4 {
            encoding = nil
        } else {
            switch (prefix[0], prefix[1], prefix[2], prefix[3]) {
            case (0, 0, 0xFE, 0xFF), (0xFF, 0xFE, 0, 0): encoding = .utf32
            case (0xFE, 0xFF, _, _), (0xFF, 0xFE, _, _): encoding = .utf16
            case (0, 0, 0, _): encoding = .utf32BigEndian
            case (_, 0, 0, 0): encoding = .utf32LittleEndian
            case (0, _, 0, _): encoding = .utf16BigEndian
            case (_, 0, _, 0): encoding = .utf16LittleEndian
            default: encoding = nil
            }
        }
        if let encoding {
            guard let json = String(data: data, encoding: encoding) else {
                throw APVAPError.configMalformed("JSON 编码非法")
            }
            bytes = Array(json.utf8)
        } else {
            bytes = Array(data)
        }
    }

    mutating func member(_ name: String, inObjectAt start: Int) throws -> Range<Int>? {
        index = start
        guard consume(UInt8(ascii: "{")) else { return nil }
        var match: Range<Int>?
        while !consume(UInt8(ascii: "}")) {
            let keyStart = index
            try skipString()
            let key = bytes[keyStart..<index]
            // 对转义键名先解码，再检查是否为目标键或重复键。
            let matches: Bool
            if key.contains(UInt8(ascii: "\\")) {
                matches = (try? JSONSerialization.jsonObject(with: Data(key), options: .fragmentsAllowed) as? String) == name
            } else {
                matches = key.dropFirst().dropLast().elementsEqual(name.utf8)
            }
            guard consume(UInt8(ascii: ":")) else { throw malformed }
            skipWhitespace()
            let valueStart = index
            try skipValue()
            if matches {
                guard match == nil else { throw APVAPError.configMalformed("JSON 键 \(name) 重复") }
                match = valueStart..<index
            }
            if consume(UInt8(ascii: "}")) { break }
            guard consume(UInt8(ascii: ",")) else { throw malformed }
        }
        return match
    }

    private var byte: UInt8? { index < bytes.count ? bytes[index] : nil }
    private var malformed: APVAPError { .configMalformed("JSON 结构非法") }

    private mutating func consume(_ expected: UInt8) -> Bool {
        skipWhitespace()
        guard byte == expected else { return false }
        index += 1
        return true
    }

    private mutating func skipWhitespace() {
        while let byte, Self.isWhitespace(byte) { index += 1 }
    }

    private static func isWhitespace(_ byte: UInt8) -> Bool {
        byte == 0x20 || byte == 0x09 || byte == 0x0A || byte == 0x0D
    }

    private mutating func skipString() throws {
        guard byte == UInt8(ascii: "\"") else { throw malformed }
        index += 1
        while let current = byte {
            index += 1
            if current == UInt8(ascii: "\"") { return }
            if current == UInt8(ascii: "\\"), byte != nil { index += 1 }
        }
        throw malformed
    }

    private mutating func skipValue() throws {
        switch byte {
        case UInt8(ascii: "\""):
            try skipString()
        case UInt8(ascii: "{"), UInt8(ascii: "["):
            // 嵌套深度只用于定位值的结束位置。括号配对由 Foundation 校验。
            var depth = 0
            repeat {
                switch byte {
                case UInt8(ascii: "\""):
                    try skipString()
                    continue
                case UInt8(ascii: "{"), UInt8(ascii: "["): depth += 1
                case UInt8(ascii: "}"), UInt8(ascii: "]"): depth -= 1
                case nil: throw malformed
                default: break
                }
                index += 1
            } while depth > 0
        default:
            let start = index
            while let byte, !Self.isWhitespace(byte),
                  byte != UInt8(ascii: ","), byte != UInt8(ascii: "}"), byte != UInt8(ascii: "]") {
                index += 1
            }
            guard start < index else { throw malformed }
        }
    }
}
