import Foundation
import Network
import XCTest
@testable import NetworkCheckKit

final class ProbeHTTPTransportTests: XCTestCase {
    override func tearDown() {
        ProbeTransportURLProtocol.reset()
        super.tearDown()
    }

    func testLiveTransportRejectsRedirectBeforeFollowingIt() async throws {
        let server = try await LocalRedirectServer.start()
        defer { server.stop() }
        let transport = ProbeHTTPTransport.live()
        let startURL = try XCTUnwrap(server.startURL)

        let (data, response) = try await transport.data(for: URLRequest(url: startURL))

        XCTAssertTrue(data.isEmpty)
        XCTAssertEqual(response.statusCode, 302)
        XCTAssertEqual(response.url, startURL)
        XCTAssertEqual(server.requestCount, 1)
    }

    func testLiveTransportStopsAccumulatingAtTheConfiguredByteLimit() async throws {
        ProbeTransportURLProtocol.install(.body(Data(repeating: 0x61, count: 17)))
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [ProbeTransportURLProtocol.self]
        let transport = ProbeHTTPTransport.live(
            configuration: configuration,
            maximumResponseBytes: 16
        )

        do {
            _ = try await transport.data(for: URLRequest(
                url: URL(string: "https://rest.db.ripe.net/ripe/aut-num/AS3333.json")!
            ))
            XCTFail("The stream must stop at its byte budget")
        } catch {
            XCTAssertEqual(error as? ProbeTransportError, .responseTooLarge)
        }
    }
}

private enum ProbeTransportStub: Sendable {
    case body(Data)
}

private final class ProbeTransportURLProtocol: URLProtocol, @unchecked Sendable {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var stub: ProbeTransportStub?
    nonisolated(unsafe) private static var urls: [URL] = []

    static func install(_ stub: ProbeTransportStub) {
        lock.lock()
        self.stub = stub
        urls = []
        lock.unlock()
    }

    static func recordedURLs() -> [URL] {
        lock.lock()
        defer { lock.unlock() }
        return urls
    }

    static func reset() {
        lock.lock()
        stub = nil
        urls = []
        lock.unlock()
    }

    override class func canInit(with request: URLRequest) -> Bool { true }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        Self.lock.lock()
        let stub = Self.stub
        if let url = request.url {
            Self.urls.append(url)
        }
        Self.lock.unlock()

        guard let stub, let url = request.url else {
            client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
            return
        }
        switch stub {
        case .body(let data):
            let response = HTTPURLResponse(
                url: url,
                statusCode: 200,
                httpVersion: "HTTP/1.1",
                headerFields: ["Content-Type": "application/json"]
            )!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
        }
    }

    override func stopLoading() {}
}

private final class LocalRedirectServer: @unchecked Sendable {
    private let listener: NWListener
    private let queue = DispatchQueue(label: "fr.bouchecousue.tests.redirect-server")
    private let lock = NSLock()
    private var count = 0

    var requestCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return count
    }

    var startURL: URL? {
        guard let port = listener.port else { return nil }
        return URL(string: "http://127.0.0.1:\(port.rawValue)/start")
    }

    private init(listener: NWListener) {
        self.listener = listener
    }

    static func start() async throws -> LocalRedirectServer {
        let listener = try NWListener(using: .tcp, on: .any)
        let server = LocalRedirectServer(listener: listener)
        listener.newConnectionHandler = { [weak server] connection in
            server?.handle(connection)
        }
        try await withCheckedThrowingContinuation { continuation in
            let stateLock = NSLock()
            nonisolated(unsafe) var didResume = false
            listener.stateUpdateHandler = { state in
                stateLock.lock()
                defer { stateLock.unlock() }
                guard !didResume else { return }
                switch state {
                case .ready:
                    didResume = true
                    continuation.resume()
                case .failed(let error):
                    didResume = true
                    continuation.resume(throwing: error)
                default:
                    break
                }
            }
            listener.start(queue: server.queue)
        }
        return server
    }

    func stop() {
        listener.cancel()
    }

    private func handle(_ connection: NWConnection) {
        lock.lock()
        count += 1
        lock.unlock()
        connection.start(queue: queue)
        connection.receive(minimumIncompleteLength: 1, maximumLength: 8_192) {
            [weak self] _, _, _, _ in
            guard let self, let port = self.listener.port else {
                connection.cancel()
                return
            }
            let response = """
            HTTP/1.1 302 Found\r
            Location: http://127.0.0.1:\(port.rawValue)/target\r
            Content-Length: 0\r
            Connection: close\r
            \r

            """
            connection.send(
                content: Data(response.utf8),
                completion: .contentProcessed { _ in connection.cancel() }
            )
        }
    }
}
