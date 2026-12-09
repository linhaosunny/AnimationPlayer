import CoreGraphics
import Foundation
import ImageIO

/// Shared resource resolution for both loaders: byte-vs-filename image entries,
/// embedded MP3 detection, and bitmap decoding off the main thread.
enum APSVGAResource {
    enum Payload {
        case fileName(String)
        case bytes(Data)
    }

    static func looksLikeTextFileName(_ data: Data) -> String? {
        guard !data.isEmpty, data.count <= 512 else { return nil }
        guard let text = String(data: data, encoding: .utf8) else { return nil }
        // Filename entries are short printable names; bitmap/audio bytes almost never decode
        // to clean UTF-8, but a magic-byte pre-check keeps the heuristic honest.
        guard let first = data.first, first != 0x89, first != 0xFF, first != 0x78, first != 0x52 else { return nil }
        guard text.allSatisfy({ $0 != "\0" && !$0.isNewline && ($0 == " " || !$0.isWhitespace) }) else { return nil }
        return text
    }

    static func isMP3(_ data: Data) -> Bool {
        guard data.count >= 3 else { return false }
        if data.prefix(3) == Data("ID3".utf8) { return true }
        let second = data[data.startIndex + 1]
        return data[data.startIndex] == 0xFF && (second & 0xE0) == 0xE0
    }

    static func decodeImage(_ data: Data) -> CGImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        return CGImageSourceCreateImageAtIndex(source, 0, [
            kCGImageSourceShouldCache: false,
        ] as CFDictionary)
    }

    /// Resolves the images map into decoded bitmaps and raw audio payloads.
    /// Keys are normalized by dropping the file extension, matching how sprites reference bitmaps.
    static func resolve(
        _ entries: [String: Payload],
        zip: APSVGAZipArchive?
    ) -> (images: [String: CGImage], audioData: [String: Data], missing: [String]) {
        var images: [String: CGImage] = [:]
        var audioData: [String: Data] = [:]
        var missing: [String] = []

        for (rawKey, payload) in entries {
            let key = (rawKey as NSString).deletingPathExtension
            let bytes: Data
            switch payload {
            case .fileName(let name):
                let candidates = [name, name + ".png", (name as NSString).deletingPathExtension,
                                  (name as NSString).deletingPathExtension + ".png"]
                var found: Data?
                for candidate in candidates where found == nil {
                    if let zip { found = zip.entry(named: candidate) }
                }
                guard let data = found else {
                    missing.append(name)
                    continue
                }
                bytes = data
            case .bytes(let data):
                bytes = data
            }

            if isMP3(bytes) {
                audioData[key] = bytes
            } else if let image = decodeImage(bytes) {
                images[key] = image
            } else if case .bytes = payload {
                // Embedded bytes that are neither audio nor a decodable image are skipped,
                // matching the reference engine's tolerant behaviour.
                missing.append(rawKey)
            } else {
                missing.append(rawKey)
            }
        }
        return (images, audioData, missing)
    }
}
