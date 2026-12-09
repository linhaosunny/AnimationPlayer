import Foundation

/// 极简 mp4 box 遍历器：在素材中定位 VAP 官方约定的 `vapc` 配置 box。
/// mp4 规范允许播放器忽略未知 box，vapc 即以此方式附带 JSON 配置。
enum APVAPMP4BoxParser {
    /// 会继续向下遍历的容器 box 类型。
    private static let containerTypes: Set<String> = ["moov", "trak", "mdia", "minf", "stbl", "udta"]
    private static let maxDepth = 8

    /// 返回第一个名为 `name` 的 box 载荷数据；文件中没有时返回 nil。
    /// - Note: 文件按需内存映射读取，不整段驻留内存。
    static func firstBox(named name: String, in url: URL) throws -> Data? {
        let data: Data
        do {
            data = try Data(contentsOf: url, options: .mappedIfSafe)
        } catch {
            throw APVAPError.fileUnreadable(underlying: error)
        }
        return search(named: name, in: data, start: 0, end: data.count, depth: 0)
    }

    private static func search(named name: String, in data: Data, start: Int, end: Int, depth: Int) -> Data? {
        guard depth <= maxDepth, end - start >= 8 else { return nil }
        var offset = start
        while offset + 8 <= end {
            let header = data.startIndex + offset
            let sizeField = Self.readUInt32(data, at: header)
            let type = Self.readType(data, at: header + 4)
            var headerLength = 8
            var boxLength: Int
            if sizeField == 1 {
                // 64 位扩展长度：先与容器剩余字节比较，再转 Int 或相加，
                // 超出剩余长度、非法或溢出的长度一律安全失败。
                guard end - offset >= 16 else { return nil }
                let extended = Self.readUInt64(data, at: header + 8)
                let remaining = UInt64(end - offset)
                guard extended >= 16, extended <= remaining else { return nil }
                boxLength = Int(extended)
                headerLength = 16
            } else if sizeField == 0 {
                boxLength = end - offset
            } else {
                boxLength = Int(sizeField)
            }
            guard boxLength >= headerLength, offset + boxLength <= end else { return nil }
            if type == name {
                return data.subdata(in: (header + headerLength)..<(header + boxLength))
            }
            if containerTypes.contains(type),
               let found = search(named: name, in: data, start: offset + headerLength, end: offset + boxLength, depth: depth + 1) {
                return found
            }
            if type == "meta" {
                // meta box 头部带 4 字节 version/flags。
                if let found = search(named: name, in: data, start: offset + headerLength + 4, end: offset + boxLength, depth: depth + 1) {
                    return found
                }
            }
            offset += boxLength
        }
        return nil
    }

    private static func readUInt32(_ data: Data, at index: Data.Index) -> UInt32 {
        var value: UInt32 = 0
        for i in 0..<4 {
            value = (value << 8) | UInt32(data[index + i])
        }
        return value
    }

    private static func readUInt64(_ data: Data, at index: Data.Index) -> UInt64 {
        var value: UInt64 = 0
        for i in 0..<8 {
            value = (value << 8) | UInt64(data[index + i])
        }
        return value
    }

    private static func readType(_ data: Data, at index: Data.Index) -> String {
        let bytes = [UInt8](data.subdata(in: index..<(index + 4)))
        return String(bytes: bytes, encoding: .ascii) ?? ""
    }
}
