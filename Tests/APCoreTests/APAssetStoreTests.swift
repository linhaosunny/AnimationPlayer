import Foundation
import Network
import XCTest
@testable import APCore

final class APAssetStoreTests: XCTestCase {
    func testSharedDownloadSurvivesIndependentCancellationAndThenHitsDisk() async throws {
        let server = try APTestHTTPServer()
        defer { server.stop() }
        let url = try await server.start()
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let assets = APAssetStore(directory: directory)

        let cancelled = Task { try await assets.resolve(url) }
        let remaining = Task { try await assets.resolve(url) }
        try await Task.sleep(nanoseconds: 150_000_000)
        cancelled.cancel()
        do {
            _ = try await cancelled.value
            XCTFail("The cancelled subscriber received a file.")
        } catch is CancellationError {
            // Its peer is still waiting for the same HTTP response.
        }

        let result = try await remaining.value
        let cached = try await assets.resolve(url)
        XCTAssertEqual(try Data(contentsOf: result.url), Data("animation".utf8))
        XCTAssertEqual(try Data(contentsOf: cached.url), Data("animation".utf8))
        XCTAssertEqual(server.requestCount, 1)
    }
}

private final class APTestHTTPServer {
    private let listener: NWListener
    private let queue = DispatchQueue(label: "APAssetStoreTests.HTTP")
    private let lock = NSLock()
    private var requests = 0
    private var connections: [NWConnection] = []

    init() throws {
        let options = NWParameters.tcp
        options.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        listener = try NWListener(using: options)
    }

    var requestCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return requests
    }

    func start() async throws -> URL {
        try await withCheckedThrowingContinuation { continuation in
            listener.stateUpdateHandler = { [weak self] state in
                guard let listener = self?.listener else { return }
                switch state {
                case .ready:
                    listener.stateUpdateHandler = nil
                    let url = listener.port.flatMap { URL(string: "http://127.0.0.1:\($0.rawValue)/asset.gif") }
                    continuation.resume(with: Result { try XCTUnwrap(url) })
                case .failed(let error):
                    listener.stateUpdateHandler = nil
                    continuation.resume(throwing: error)
                default:
                    break
                }
            }
            listener.newConnectionHandler = { [weak self] connection in self?.serve(connection) }
            listener.start(queue: queue)
        }
    }

    private func serve(_ connection: NWConnection) {
        connections.append(connection)
        connection.start(queue: queue)
        connection.receive(minimumIncompleteLength: 1, maximumLength: 4_096) { [weak self] bytes, _, _, _ in
            guard let self, bytes?.isEmpty == false else {
                connection.cancel()
                return
            }
            self.lock.lock()
            self.requests += 1
            self.lock.unlock()
            self.queue.asyncAfter(deadline: .now() + 0.6) {
                let response = "HTTP/1.1 200 OK\r\nContent-Length: 9\r\nConnection: close\r\n\r\nanimation"
                connection.send(content: Data(response.utf8), completion: .contentProcessed { _ in
                    connection.cancel()
                })
            }
        }
    }

    func stop() {
        queue.sync {
            listener.cancel()
            connections.forEach { $0.cancel() }
            connections.removeAll()
        }
    }
}
