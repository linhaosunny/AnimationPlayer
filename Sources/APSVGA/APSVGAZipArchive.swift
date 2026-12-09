import Compression
import Foundation

/// Minimal read-only ZIP reader for `.svga` archives: central directory + stored/deflate entries.
/// Enough for the format without pulling a third-party zip dependency into the manifest.
struct APSVGAZipArchive {
    struct Entry {
        let name: String
        let data: Data
    }

    private let entries: [Entry]
    private let lookup: [String: Int]

    var names: [String] { entries.map(\.name) }

    init(data: Data) throws {
        var entries: [Entry] = []
        var lookup: [String: Int] = [:]
        let bytes = [UInt8](data)

        func u16(_ offset: Int) -> Int {
            Int(bytes[offset]) | Int(bytes[offset + 1]) << 8
        }
        func u32(_ offset: Int) -> Int {
            u16(offset) | u16(offset + 2) << 16
        }

        // Locate the end-of-central-directory record by scanning back from the tail.
        guard bytes.count >= 22 else { throw APSVGAError.corruptContainer("zip shorter than EOCD") }
        var eocd = -1
        var index = bytes.count - 22
        while index >= 0 && index >= bytes.count - 22 - 0xFFFF {
            if u32(index) == 0x06054b50 {
                eocd = index
                break
            }
            index -= 1
        }
        guard eocd >= 0 else { throw APSVGAError.corruptContainer("zip EOCD signature missing") }

        let entryCount = u16(eocd + 10)
        var cursor = u32(eocd + 16)

        for _ in 0..<entryCount {
            guard cursor + 46 <= bytes.count, u32(cursor) == 0x02014b50 else {
                throw APSVGAError.corruptContainer("zip central directory truncated")
            }
            let flags = u16(cursor + 8)
            let method = u16(cursor + 10)
            let compressedSize = u32(cursor + 20)
            let uncompressedSize = u32(cursor + 24)
            let nameLength = u16(cursor + 28)
            let extraLength = u16(cursor + 30)
            let commentLength = u16(cursor + 32)
            let localOffset = u32(cursor + 42)
            guard cursor + 46 + nameLength <= bytes.count else {
                throw APSVGAError.corruptContainer("zip entry name truncated")
            }
            let nameData = bytes[(cursor + 46)..<(cursor + 46 + nameLength)]
            cursor += 46 + nameLength + extraLength + commentLength

            guard flags & 0x1 == 0 else { throw APSVGAError.corruptContainer("encrypted zip entry \(nameData)") }
            guard method == 0 || method == 8 else {
                throw APSVGAError.corruptContainer("unsupported zip compression method \(method)")
            }
            guard let name = String(bytes: nameData, encoding: .utf8), !name.hasSuffix("/"),
                !name.hasPrefix("__MACOSX/"), !name.contains("/__MACOSX/"), name != ".DS_Store" else { continue }

            // Read the local header to find where the entry bytes really start; data-descriptor
            // entries may repeat a zeroed local header, but central directory sizes stay correct.
            guard localOffset + 30 <= bytes.count, u32(localOffset) == 0x04034b50 else {
                throw APSVGAError.corruptContainer("zip local header missing for \(name)")
            }
            let localNameLength = u16(localOffset + 26)
            let localExtraLength = u16(localOffset + 28)
            let dataStart = localOffset + 30 + localNameLength + localExtraLength
            guard dataStart + compressedSize <= bytes.count else {
                throw APSVGAError.corruptContainer("zip entry data truncated for \(name)")
            }
            let raw = data.subdata(in: dataStart..<(dataStart + compressedSize))

            let payload: Data
            if method == 8 {
                payload = try APSVGAInflate.rawDeflate(raw)
            } else {
                payload = raw
            }
            guard uncompressedSize == 0 || payload.count == uncompressedSize else {
                throw APSVGAError.corruptContainer("zip entry size mismatch for \(name)")
            }
            lookup[name] = entries.count
            entries.append(Entry(name: name, data: payload))
        }

        self.entries = entries
        self.lookup = lookup
    }

    /// Exact entry by name, ignoring directory prefixes macOS zip tools sometimes add.
    func entry(named name: String) -> Data? {
        if let index = lookup[name] { return entries[index].data }
        let base = (name as NSString).lastPathComponent
        if let index = lookup[base] { return entries[index].data }
        return nil
    }
}
