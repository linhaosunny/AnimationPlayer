import Foundation

/// Container detection and dispatch for the three on-disk shapes an `.svga` file takes:
/// ZIP with `movie.spec` JSON (1.x), ZIP with `movie.binary` protobuf (2.x), and the
/// headerless zlib-compressed protobuf body some 2.x exporters emit.
enum APSVGAParser {
    static func parse(data: Data) throws -> APSVGADocument {
        guard data.count > 4 else { throw APSVGAError.unreadableFile }

        let isZip = data[data.startIndex] == 0x50 && data[data.startIndex + 1] == 0x4B
        if isZip {
            let zip = try APSVGAZipArchive(data: data)
            if let binary = zip.entry(named: "movie.binary") {
                return try APSVGAProtobuf.movie(from: binary, zip: zip)
            }
            if let spec = zip.entry(named: "movie.spec") {
                return try APSVGAJSON.movie(from: spec, zip: zip)
            }
            throw APSVGAError.corruptContainer("neither movie.binary nor movie.spec present")
        }

        let inflated = try APSVGAInflate.zlibStream(data)
        return try APSVGAProtobuf.movie(from: inflated, zip: nil)
    }

    static func parse(fileURL: URL) throws -> APSVGADocument {
        guard let data = try? Data(contentsOf: fileURL, options: .mappedIfSafe), !data.isEmpty else {
            throw APSVGAError.unreadableFile
        }
        return try parse(data: data)
    }
}
