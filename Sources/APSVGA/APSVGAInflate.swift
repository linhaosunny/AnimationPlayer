import Compression
import Foundation

/// DEFLATE decoding for SVGA payloads, built on the one-shot Compression framework API.
///
/// The streaming `compression_stream` path returned inconsistent lengths for the
/// reference engine's own sample files on current SDKs, while `compression_decode_buffer`
/// decodes them byte-exactly, so this implementation decodes whole payloads in one call
/// with a growing output buffer. SVGA archives keep every member as one contiguous
/// payload, which is exactly the shape the one-shot API wants.
enum APSVGAInflate {
    private static let sizeLimit = 256 << 20

    /// Inflates a raw DEFLATE stream (no zlib header), as used inside ZIP entries.
    static func rawDeflate(_ data: Data) throws -> Data {
        try inflate([UInt8](data))
    }

    /// Inflates a zlib-wrapped stream (RFC 1950 header + deflate + adler32).
    static func zlibStream(_ data: Data) throws -> Data {
        let input = [UInt8](data)
        guard input.count > 2 else { throw APSVGAError.corruptContainer("zlib stream too short") }
        // The Compression framework's zlib scheme is headerless raw DEFLATE; drop the
        // 2-byte RFC 1950 header. The trailing adler32 needs no separate handling.
        guard input[0] & 0x0F == 8 else {
            throw APSVGAError.corruptContainer("unsupported zlib compression method \(input[0] & 0x0F)")
        }
        return try inflate(Array(input.dropFirst(2)))
    }

    private static func inflate(_ input: [UInt8]) throws -> Data {
        guard !input.isEmpty else { throw APSVGAError.corruptContainer("empty deflate stream") }
        var capacity = max(input.count * 8, 1 << 20)
        while true {
            var buffer = [UInt8](repeating: 0, count: capacity)
            let decoded = input.withUnsafeBufferPointer { source in
                buffer.withUnsafeMutableBufferPointer { destination in
                    compression_decode_buffer(
                        destination.baseAddress!, destination.count,
                        source.baseAddress!, source.count,
                        nil, COMPRESSION_ZLIB
                    )
                }
            }
            // A zero result means the stream could not be decoded at all.
            guard decoded > 0 else { throw APSVGAError.corruptContainer("deflate stream decode failed") }
            // A full buffer may mean truncation at the boundary; retry larger before trusting it.
            if decoded < capacity { return Data(buffer[0..<decoded]) }
            if capacity >= sizeLimit { throw APSVGAError.corruptContainer("deflate output exceeds size limit") }
            capacity = min(capacity * 2, sizeLimit)
        }
    }
}
