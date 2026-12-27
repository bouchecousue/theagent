import Foundation

public struct AppleCaptivePortalProbe: Sendable {
    public typealias Operation = @Sendable (URL) async -> CaptivePortalDiagnostic
    private typealias PairedOperation = @Sendable (URL, URL?) async -> CaptivePortalDiagnostic

    private let operation: PairedOperation

    /// Compatibility initializer for callers that provide a single, already-classified probe.
    public init(operation: @escaping Operation) {
        self.operation = { url, _ in await operation(url) }
    }

    private init(pairedOperation: @escaping PairedOperation) {
        operation = pairedOperation
    }

    public func run(probeURL: URL) async -> CaptivePortalDiagnostic {
        guard Self.isValidProbeURL(probeURL) else {
            return CaptivePortalDiagnostic(execution: .error)
        }
        return await operation(probeURL, nil)
    }

    public func run(
        httpProbeURL: URL,
        httpsProbeURL: URL?
    ) async -> CaptivePortalDiagnostic {
        guard Self.isValidProbeURL(httpProbeURL, requiredScheme: "http"),
              httpsProbeURL.map({
                  Self.isValidProbeURL($0, requiredScheme: "https")
                      && $0.host?.lowercased() == httpProbeURL.host?.lowercased()
              }) ?? true else {
            return CaptivePortalDiagnostic(execution: .error)
        }
        return await operation(httpProbeURL, httpsProbeURL)
    }

    public static func live(timeout: Duration = .seconds(4)) -> AppleCaptivePortalProbe {
        AppleCaptivePortalProbe(pairedOperation: { httpURL, httpsURL in
            async let httpMeasurement = measure(url: httpURL, timeout: timeout)
            if let httpsURL {
                async let httpsMeasurement = measure(url: httpsURL, timeout: timeout)
                return makeDiagnostic(
                    http: await httpMeasurement,
                    https: await httpsMeasurement
                )
            }
            return makeDiagnostic(http: await httpMeasurement, https: nil)
        })
    }

    public static func fixed(_ result: CaptivePortalDiagnostic) -> AppleCaptivePortalProbe {
        AppleCaptivePortalProbe { _ in result }
    }

    static func classify(_ statusCode: Int) -> CaptivePortalDiagnostic.Status {
        classify(
            httpStatusCode: statusCode,
            httpsExecution: nil,
            httpsStatusCode: nil
        )
    }

    static func classify(
        httpStatusCode: Int,
        httpsExecution: CaptivePortalDiagnostic.Execution?,
        httpsStatusCode: Int?
    ) -> CaptivePortalDiagnostic.Status {
        expectedCaptivePortalStatus(
            for: httpStatusCode,
            httpsExecution: httpsExecution,
            httpsStatusCode: httpsStatusCode
        )
    }

    private static func isValidProbeURL(
        _ url: URL,
        requiredScheme: String? = nil
    ) -> Bool {
        guard let scheme = url.scheme?.lowercased(),
              ["http", "https"].contains(scheme),
              requiredScheme == nil || scheme == requiredScheme,
              url.user == nil,
              url.password == nil,
              url.host != nil,
              url.path == "/api/v1/probe/captive",
              url.query == nil,
              url.fragment == nil else {
            return false
        }
        return true
    }

    private static func measure(
        url: URL,
        timeout: Duration
    ) async -> CaptiveMeasurement {
        let clock = ContinuousClock()
        let started = clock.now
        let outcome = await withTaskGroup(of: CaptiveHTTPOutcome.self) { group in
            group.addTask {
                await performRequest(url: url)
            }
            group.addTask {
                do {
                    try await Task.sleep(for: timeout)
                    return .timeout
                } catch {
                    return .cancelled
                }
            }
            let first = await group.next() ?? .error
            group.cancelAll()
            return first
        }
        let elapsed = captiveDurationMilliseconds(started.duration(to: clock.now))
        switch outcome {
        case .response(let statusCode):
            return CaptiveMeasurement(
                execution: .completed,
                statusCode: statusCode,
                durationMilliseconds: elapsed
            )
        case .timeout:
            return CaptiveMeasurement(
                execution: .timeout,
                statusCode: nil,
                durationMilliseconds: elapsed
            )
        case .error:
            return CaptiveMeasurement(
                execution: .error,
                statusCode: nil,
                durationMilliseconds: elapsed
            )
        case .cancelled:
            return CaptiveMeasurement(
                execution: .notRun,
                statusCode: nil,
                durationMilliseconds: nil
            )
        }
    }

    private static func makeDiagnostic(
        http: CaptiveMeasurement,
        https: CaptiveMeasurement?
    ) -> CaptivePortalDiagnostic {
        guard !Task.isCancelled else { return .notRun }
        guard http.execution == .completed, let httpStatusCode = http.statusCode else {
            return CaptivePortalDiagnostic(
                execution: http.execution,
                durationMilliseconds: http.durationMilliseconds,
                httpsExecution: https?.execution,
                httpsStatusCode: https?.statusCode,
                httpsDurationMilliseconds: https?.durationMilliseconds
            )
        }
        return CaptivePortalDiagnostic(
            execution: .completed,
            status: classify(
                httpStatusCode: httpStatusCode,
                httpsExecution: https?.execution,
                httpsStatusCode: https?.statusCode
            ),
            httpStatusCode: httpStatusCode,
            durationMilliseconds: http.durationMilliseconds,
            httpsExecution: https?.execution,
            httpsStatusCode: https?.statusCode,
            httpsDurationMilliseconds: https?.durationMilliseconds
        )
    }

    private static func performRequest(url: URL) async -> CaptiveHTTPOutcome {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.urlCache = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        configuration.timeoutIntervalForRequest = 4
        configuration.timeoutIntervalForResource = 4
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.httpMaximumConnectionsPerHost = 1
        let session = URLSession(configuration: configuration)
        let redirectDelegate = RejectRedirectDelegate()
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.timeoutInterval = 4
        request.cachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        request.setValue("no-store", forHTTPHeaderField: "Cache-Control")
        request.setValue("text/plain, */*;q=0.1", forHTTPHeaderField: "Accept")

        return await withTaskCancellationHandler {
            defer { session.invalidateAndCancel() }
            do {
                let (_, response) = try await session.bytes(
                    for: request,
                    delegate: redirectDelegate
                )
                guard let httpResponse = response as? HTTPURLResponse,
                      httpResponse.url == url else {
                    return .error
                }
                return .response(httpResponse.statusCode)
            } catch is CancellationError {
                return .cancelled
            } catch let error as URLError where error.code == .timedOut {
                return .timeout
            } catch {
                return .error
            }
        } onCancel: {
            session.invalidateAndCancel()
        }
    }
}

private struct CaptiveMeasurement: Sendable {
    let execution: CaptivePortalDiagnostic.Execution
    let statusCode: Int?
    let durationMilliseconds: Double?
}

private enum CaptiveHTTPOutcome: Sendable {
    case response(Int)
    case timeout
    case error
    case cancelled
}

private final class RejectRedirectDelegate: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        completionHandler(nil)
    }
}

private func captiveDurationMilliseconds(_ duration: Duration) -> Double {
    let components = duration.components
    return Double(components.seconds) * 1_000
        + Double(components.attoseconds) / 1_000_000_000_000_000
}
