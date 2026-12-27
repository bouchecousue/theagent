import Foundation

public struct AppleWebSocketProbe: Sendable {
    public typealias Operation = @Sendable (URL, String) async -> WebSocketDiagnostic

    private let operation: Operation

    public init(operation: @escaping Operation) {
        self.operation = operation
    }

    public func run(publicBaseURL: URL) async -> WebSocketDiagnostic {
        let nonce = UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
        guard var components = URLComponents(
            url: publicBaseURL,
            resolvingAgainstBaseURL: false
        ), components.user == nil, components.password == nil else {
            return WebSocketDiagnostic(execution: .error)
        }
        switch components.scheme {
        case "https": components.scheme = "wss"
        case "http": components.scheme = "ws"
        default: return WebSocketDiagnostic(execution: .error)
        }
        components.path = "/api/v1/probe/websocket"
        components.queryItems = [URLQueryItem(name: "nonce", value: nonce)]
        components.fragment = nil
        guard let url = components.url else {
            return WebSocketDiagnostic(execution: .error)
        }
        return await operation(url, nonce)
    }

    public static func live(timeout: Duration = .seconds(4)) -> AppleWebSocketProbe {
        AppleWebSocketProbe { url, nonce in
            await withTaskGroup(of: WebSocketDiagnostic.self) { group in
                group.addTask {
                    await performExchange(url: url, nonce: nonce)
                }
                group.addTask {
                    do {
                        try await Task.sleep(for: timeout)
                        return WebSocketDiagnostic(execution: .timeout)
                    } catch {
                        return .notRun
                    }
                }
                let result = await group.next() ?? WebSocketDiagnostic(execution: .error)
                group.cancelAll()
                return result
            }
        }
    }

    public static func fixed(_ result: WebSocketDiagnostic) -> AppleWebSocketProbe {
        AppleWebSocketProbe { _, _ in result }
    }

    private static func performExchange(
        url: URL,
        nonce: String
    ) async -> WebSocketDiagnostic {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.urlCache = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        configuration.timeoutIntervalForRequest = 4
        configuration.timeoutIntervalForResource = 5
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        let session = URLSession(configuration: configuration)
        let task = session.webSocketTask(with: url)
        task.maximumMessageSize = 512
        let clock = ContinuousClock()
        let started = clock.now

        do {
            return try await withTaskCancellationHandler {
                defer {
                    task.cancel(with: .normalClosure, reason: nil)
                    session.invalidateAndCancel()
                }
                task.resume()
                try await task.send(.string(nonce))
                let message = try await task.receive()
                guard validHandshakeURL(task.originalRequest?.url, websocketURL: url),
                      validHandshakeURL(task.currentRequest?.url, websocketURL: url),
                      validHandshakeURL(task.response?.url, websocketURL: url),
                      case .string(let text) = message,
                      Data(text.utf8).count <= 512,
                      validResponse(text, nonce: nonce) else {
                    return WebSocketDiagnostic(execution: .error)
                }
                let duration = started.duration(to: clock.now)
                let components = duration.components
                let milliseconds = Double(components.seconds) * 1_000
                    + Double(components.attoseconds) / 1_000_000_000_000_000
                return WebSocketDiagnostic(
                    execution: .completed,
                    roundTripMilliseconds: milliseconds
                )
            } onCancel: {
                task.cancel(with: .goingAway, reason: nil)
                session.invalidateAndCancel()
            }
        } catch is CancellationError {
            return .notRun
        } catch {
            return WebSocketDiagnostic(execution: .error)
        }
    }

    static func validHandshakeURL(_ observedURL: URL?, websocketURL: URL) -> Bool {
        guard let observedURL,
              var components = URLComponents(url: websocketURL, resolvingAgainstBaseURL: false) else {
            return false
        }
        switch components.scheme {
        case "wss": components.scheme = "https"
        case "ws": components.scheme = "http"
        default: return false
        }
        return components.url == observedURL
    }

    private static func validResponse(_ text: String, nonce: String) -> Bool {
        guard let data = text.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data),
              let payload = object as? [String: Any],
              Set(payload.keys) == Set(["probe", "nonce"]),
              payload["probe"] as? String == "bc-websocket-1",
              payload["nonce"] as? String == nonce else {
            return false
        }
        return true
    }
}
