import CryptoKit
import Foundation

final class APAssetFile: @unchecked Sendable {
    let url: URL
    private let isTemporary: Bool
    private let holdsSecurityScope: Bool

    init(url: URL, isTemporary: Bool = false, holdsSecurityScope: Bool = false) {
        self.url = url
        self.isTemporary = isTemporary
        self.holdsSecurityScope = holdsSecurityScope
    }

    deinit {
        if holdsSecurityScope { url.stopAccessingSecurityScopedResource() }
        guard isTemporary else { return }
        let url = url
        DispatchQueue.global(qos: .utility).async {
            try? FileManager.default.removeItem(at: url)
        }
    }
}

actor APAssetStore {
    static let shared = APAssetStore()
    private static let fileLimit = 96 * 1_024 * 1_024

    private struct Transfer {
        let id: UUID
        let task: Task<Void, Never>
        var subscribers: [UUID: CheckedContinuation<APAssetFile, Error>]
    }

    private var transfers: [URL: Transfer] = [:]
    private let session: URLSession
    private let directory: URL
    private let leases: URL

    init(session: URLSession? = nil, directory: URL? = nil) {
        let config = URLSessionConfiguration.ephemeral
        config.urlCache = nil
        config.timeoutIntervalForRequest = 20
        config.timeoutIntervalForResource = 55
        self.session = session ?? URLSession(configuration: config)
        self.directory = directory ?? FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("APAnimationAssets", isDirectory: true)
        leases = FileManager.default.temporaryDirectory
            .appendingPathComponent("APAnimationLeases-\(UUID())", isDirectory: true)
    }

    func resolve(_ url: URL) async throws -> APAssetFile {
        try Task.checkCancellation()
        if url.isFileURL {
            let resource = APAssetFile(url: url, holdsSecurityScope: url.startAccessingSecurityScopedResource())
            try Self.validateFile(resource.url)
            return resource
        }
        guard let scheme = url.scheme?.lowercased(),
              ["http", "https"].contains(scheme), url.host != nil else {
            throw APPlaybackError.unsupportedURL
        }

        let cached = cacheURL(for: url)
        if (try? Self.validateFile(cached)) != nil {
            try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: cached.path)
            return try lease(for: cached)
        }

        let subscriber = UUID()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                guard !Task.isCancelled else {
                    continuation.resume(throwing: CancellationError())
                    return
                }
                if transfers[url] != nil {
                    transfers[url]?.subscribers[subscriber] = continuation
                    return
                }
                let id = UUID()
                let task = Task {
                    let result: Result<URL, Error>
                    do {
                        let (temporary, response) = try await session.download(from: url)
                        do {
                            try Task.checkCancellation()
                            guard let http = response as? HTTPURLResponse,
                                  (200..<300).contains(http.statusCode) else {
                                throw APPlaybackError.httpStatus((response as? HTTPURLResponse)?.statusCode ?? 0)
                            }
                            try Self.validateFile(temporary)
                            result = .success(temporary)
                        } catch {
                            try? FileManager.default.removeItem(at: temporary)
                            throw error
                        }
                    } catch {
                        result = .failure(error)
                    }
                    self.complete(url, id: id, result: result)
                }
                transfers[url] = Transfer(id: id, task: task, subscribers: [subscriber: continuation])
            }
        } onCancel: {
            Task { await self.cancel(url, subscriber: subscriber) }
        }
    }

    private func cancel(_ url: URL, subscriber: UUID) {
        guard let continuation = transfers[url]?.subscribers.removeValue(forKey: subscriber) else { return }
        if transfers[url]?.subscribers.isEmpty == true {
            transfers.removeValue(forKey: url)?.task.cancel()
        }
        continuation.resume(throwing: CancellationError())
    }

    private func complete(_ url: URL, id: UUID, result: Result<URL, Error>) {
        defer {
            if case .success(let path) = result { try? FileManager.default.removeItem(at: path) }
        }
        guard let transfer = transfers[url], transfer.id == id else { return }
        transfers[url] = nil

        let resolved = result.flatMap { temporary in
            Result {
                let cached = cacheURL(for: url)
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                if (try? Self.validateFile(cached)) == nil {
                    try? FileManager.default.removeItem(at: cached)
                    try FileManager.default.moveItem(at: temporary, to: cached)
                }
                let file = try lease(for: cached)
                trim()
                return file
            }
        }
        for continuation in transfer.subscribers.values {
            continuation.resume(with: resolved)
        }
    }

    private func lease(for cached: URL) throws -> APAssetFile {
        try FileManager.default.createDirectory(at: leases, withIntermediateDirectories: true)
        let file = leases.appendingPathComponent("\(UUID())-\(cached.lastPathComponent)")
        try FileManager.default.linkItem(at: cached, to: file)
        return APAssetFile(url: file, isTemporary: true)
    }

    private func cacheURL(for url: URL) -> URL {
        let name = SHA256.hash(data: Data(url.absoluteString.utf8)).map { String(format: "%02x", $0) }.joined()
        let suffix = url.pathExtension
        let validExtension = suffix.count <= 12 && suffix.unicodeScalars.allSatisfy(CharacterSet.alphanumerics.contains)
        let path = directory.appendingPathComponent(name)
        return validExtension && !suffix.isEmpty ? path.appendingPathExtension(suffix) : path
    }

    private func trim() {
        let keys: [URLResourceKey] = [.fileSizeKey, .contentModificationDateKey, .isRegularFileKey]
        guard let urls = try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: keys) else {
            return
        }
        let files = urls.compactMap { url -> (url: URL, bytes: Int, lastUse: Date)? in
            guard let values = try? url.resourceValues(forKeys: Set(keys)), values.isRegularFile == true else { return nil }
            return (url, values.fileSize ?? 0, values.contentModificationDate ?? .distantPast)
        }.sorted { $0.lastUse < $1.lastUse }
        var bytes = files.reduce(0) { $0 + $1.bytes }
        var count = files.count
        for file in files {
            guard bytes > 192 * 1_024 * 1_024 || count > 256 else { break }
            if (try? FileManager.default.removeItem(at: file.url)) != nil {
                bytes -= file.bytes
                count -= 1
            }
        }
    }

    private static func validateFile(_ url: URL) throws {
        guard let values = try? url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey]),
              values.isRegularFile == true, let size = values.fileSize, size > 0 else {
            throw APPlaybackError.assetUnavailable
        }
        guard size <= fileLimit else { throw APPlaybackError.assetTooLarge }
    }
}
