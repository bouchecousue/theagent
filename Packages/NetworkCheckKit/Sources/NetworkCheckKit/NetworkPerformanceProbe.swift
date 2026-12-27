import Foundation
import Network
import Security

struct NetworkPerformanceHTTPResult: Sendable {
    let data: Data
    let response: HTTPURLResponse
    let durationMilliseconds: Double
}

struct NetworkPerformanceHTTPTransport: Sendable {
    typealias Operation = @Sendable (
        URLRequest,
        Data?
    ) async throws -> NetworkPerformanceHTTPResult

    let operation: Operation

    func perform(
        request: URLRequest,
        uploadBody: Data? = nil
    ) async throws -> NetworkPerformanceHTTPResult {
        try await operation(request, uploadBody)
    }

    static func live() -> NetworkPerformanceHTTPTransport {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.urlCache = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        configuration.timeoutIntervalForRequest = 20
        configuration.timeoutIntervalForResource = 20
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.httpMaximumConnectionsPerHost = 2
        let session = URLSession(configuration: configuration)
        let delegate = PerformanceRejectRedirectDelegate()
        return NetworkPerformanceHTTPTransport { request, uploadBody in
            let clock = ContinuousClock()
            let started = clock.now
            let output: (Data, URLResponse)
            if let uploadBody {
                output = try await session.upload(
                    for: request,
                    from: uploadBody,
                    delegate: delegate
                )
            } else {
                output = try await session.data(for: request, delegate: delegate)
            }
            guard let response = output.1 as? HTTPURLResponse else {
                throw NetworkPerformanceProbeError.invalidResponse
            }
            return NetworkPerformanceHTTPResult(
                data: output.0,
                response: response,
                durationMilliseconds: performanceMilliseconds(
                    started.duration(to: clock.now)
                )
            )
        }
    }
}

public struct NetworkPerformanceProbe: Sendable {
    private enum RunEvent: Sendable {
        case result(NetworkPerformanceDiagnostic)
        case pathChanged
        case monitoringEnded
    }

    private struct TransferSample: Sendable {
        let bytes: Int
        let durationMilliseconds: Double
        let megabitsPerSecond: Double
        let observedFamily: NetworkPerformanceDiagnostic.ObservedFamily
    }

    private struct Profile: Sendable {
        let mode: NetworkPerformanceDiagnostic.Mode
        let downloadSteps: [Int]
        let uploadSteps: [Int]
        let stopAfterMilliseconds: Double
        let idleSamples: Int
        let timeout: Duration

        static func profile(
            for mode: NetworkPerformanceDiagnostic.Mode
        ) -> Profile {
            switch mode {
            case .quick:
                Profile(
                    mode: mode,
                    downloadSteps: [100_000, 1_000_000, 4_000_000],
                    uploadSteps: [100_000, 1_000_000, 2_000_000],
                    stopAfterMilliseconds: 500,
                    idleSamples: 3,
                    timeout: .seconds(20)
                )
            case .full:
                Profile(
                    mode: mode,
                    downloadSteps: [100_000, 1_000_000, 10_000_000, 60_000_000],
                    uploadSteps: [100_000, 1_000_000, 5_000_000, 20_000_000],
                    stopAfterMilliseconds: 2_000,
                    idleSamples: 5,
                    timeout: .seconds(60)
                )
            }
        }
    }

    private static let downloadURL = URL(string: "https://speed.cloudflare.com/__down")!
    private static let uploadURL = URL(string: "https://speed.cloudflare.com/__up")!
    private let transport: NetworkPerformanceHTTPTransport
    private let pathProvider: NetworkPathProvider
    private let timeoutOverride: Duration?

    init(
        transport: NetworkPerformanceHTTPTransport,
        pathProvider: NetworkPathProvider,
        timeout: Duration? = nil
    ) {
        self.transport = transport
        self.pathProvider = pathProvider
        timeoutOverride = timeout
    }

    public static func live() -> NetworkPerformanceProbe {
        NetworkPerformanceProbe(
            transport: .live(),
            pathProvider: .live
        )
    }

    public func run(
        expectedPath: NetworkPathSnapshot,
        mode: NetworkPerformanceDiagnostic.Mode = .quick
    ) async -> NetworkPerformanceDiagnostic {
        let profile = Profile.profile(for: mode)
        if Task.isCancelled {
            return NetworkPerformanceDiagnostic(execution: .cancelled, mode: mode)
        }
        if expectedPath.isConstrained {
            return NetworkPerformanceDiagnostic(execution: .skippedConstrained, mode: mode)
        }
        if expectedPath.isExpensive {
            return NetworkPerformanceDiagnostic(execution: .skippedExpensive, mode: mode)
        }
        guard expectedPath.status == .satisfied else {
            return NetworkPerformanceDiagnostic(execution: .error, mode: mode)
        }

        return await runWithinDeadline(expectedPath: expectedPath, profile: profile)
    }

    private func runWithinDeadline(
        expectedPath: NetworkPathSnapshot,
        profile: Profile
    ) async -> NetworkPerformanceDiagnostic {
        await withTaskGroup(of: NetworkPerformanceDiagnostic.self) { group in
            group.addTask {
                await validatePathAndRun(expectedPath: expectedPath, profile: profile)
            }
            group.addTask {
                do {
                    try await Task.sleep(for: timeoutOverride ?? profile.timeout)
                    return NetworkPerformanceDiagnostic(execution: .timeout, mode: profile.mode)
                } catch {
                    return NetworkPerformanceDiagnostic(execution: .cancelled, mode: profile.mode)
                }
            }
            let result = await group.next()
                ?? NetworkPerformanceDiagnostic(execution: .error, mode: profile.mode)
            group.cancelAll()
            return result
        }
    }

    private func validatePathAndRun(
        expectedPath: NetworkPathSnapshot,
        profile: Profile
    ) async -> NetworkPerformanceDiagnostic {
        let currentPath = await pathProvider.snapshot()
        if Task.isCancelled {
            return NetworkPerformanceDiagnostic(execution: .cancelled, mode: profile.mode)
        }
        guard currentPath == expectedPath else {
            return NetworkPerformanceDiagnostic(execution: .pathChanged, mode: profile.mode)
        }
        guard pathProvider.observesChanges else {
            return await performTest(profile: profile)
        }

        return await withTaskGroup(of: RunEvent.self) { group in
            group.addTask { .result(await performTest(profile: profile)) }
            group.addTask {
                if await pathProvider.firstChange(after: currentPath) != nil {
                    return .pathChanged
                }
                return .monitoringEnded
            }
            while let event = await group.next() {
                switch event {
                case .result(let result):
                    group.cancelAll()
                    return result
                case .pathChanged:
                    group.cancelAll()
                    return NetworkPerformanceDiagnostic(execution: .pathChanged, mode: profile.mode)
                case .monitoringEnded:
                    continue
                }
            }
            return NetworkPerformanceDiagnostic(execution: .error, mode: profile.mode)
        }
    }

    private func performTest(profile: Profile) async -> NetworkPerformanceDiagnostic {
        let clock = ContinuousClock()
        let started = clock.now
        let measurementID = UUID().uuidString
            .replacingOccurrences(of: "-", with: "")
            .lowercased()
        do {
            let idleLatencies = try await latencySamples(
                count: profile.idleSamples,
                measurementID: measurementID,
                during: "idle"
            )
            let download = try await progressiveTransfers(
                direction: .download,
                steps: profile.downloadSteps,
                measurementID: measurementID,
                stopAfterMilliseconds: profile.stopAfterMilliseconds
            )
            let upload = try await progressiveTransfers(
                direction: .upload,
                steps: profile.uploadSteps,
                measurementID: measurementID,
                stopAfterMilliseconds: profile.stopAfterMilliseconds
            )
            let observedFamilies = Set(
                (download.samples + upload.samples)
                    .map(\.observedFamily)
                    .filter { $0 != .unknown }
            )
            let observedFamily = observedFamilies.count == 1
                ? observedFamilies.first ?? .unknown
                : .unknown
            guard let downloadSample = download.samples.last,
                  let uploadSample = upload.samples.last,
                  let idleLatency = median(idleLatencies),
                  let downloadLoadedLatency = median(download.loadedLatencies),
                  let uploadLoadedLatency = median(upload.loadedLatencies) else {
                return NetworkPerformanceDiagnostic(execution: .error, mode: profile.mode)
            }
            return NetworkPerformanceDiagnostic(
                execution: .completed,
                mode: profile.mode,
                observedFamily: observedFamily,
                downloadMegabitsPerSecond: downloadSample.megabitsPerSecond,
                uploadMegabitsPerSecond: uploadSample.megabitsPerSecond,
                idleLatencyMilliseconds: idleLatency,
                downloadLoadedLatencyMilliseconds: downloadLoadedLatency,
                uploadLoadedLatencyMilliseconds: uploadLoadedLatency,
                idleJitterMilliseconds: successiveJitter(idleLatencies),
                downloadedBytes: download.samples.reduce(0) { $0 + $1.bytes },
                uploadedBytes: upload.samples.reduce(0) { $0 + $1.bytes },
                durationMilliseconds: performanceMilliseconds(
                    started.duration(to: clock.now)
                )
            )
        } catch is CancellationError {
            return NetworkPerformanceDiagnostic(execution: .cancelled, mode: profile.mode)
        } catch {
            return NetworkPerformanceDiagnostic(execution: .error, mode: profile.mode)
        }
    }

    private enum TransferDirection: String, Sendable {
        case download
        case upload
    }

    private func progressiveTransfers(
        direction: TransferDirection,
        steps: [Int],
        measurementID: String,
        stopAfterMilliseconds: Double
    ) async throws -> (samples: [TransferSample], loadedLatencies: [Double]) {
        var samples: [TransferSample] = []
        var loadedLatencies: [Double] = []
        for bytes in steps {
            try Task.checkCancellation()
            async let transfer = transferSample(
                direction: direction,
                bytes: bytes,
                measurementID: measurementID
            )
            async let loadedLatency = delayedLatencySample(
                measurementID: measurementID,
                during: direction.rawValue
            )
            let (resolvedTransfer, resolvedLatency) = try await (
                transfer,
                loadedLatency
            )
            samples.append(resolvedTransfer)
            loadedLatencies.append(resolvedLatency)
            if resolvedTransfer.durationMilliseconds >= stopAfterMilliseconds {
                break
            }
        }
        return (samples, loadedLatencies)
    }

    private func delayedLatencySample(
        measurementID: String,
        during: String
    ) async throws -> Double {
        try await Task.sleep(for: .milliseconds(20))
        return try await latencySample(
            measurementID: measurementID,
            during: during
        )
    }

    private func latencySamples(
        count: Int,
        measurementID: String,
        during: String?
    ) async throws -> [Double] {
        var samples: [Double] = []
        for _ in 0..<count {
            try Task.checkCancellation()
            samples.append(try await latencySample(
                measurementID: measurementID,
                during: during
            ))
        }
        return samples
    }

    private func latencySample(
        measurementID: String,
        during: String?
    ) async throws -> Double {
        let url = try performanceURL(
            baseURL: Self.downloadURL,
            bytes: 0,
            measurementID: measurementID,
            during: during
        )
        let result = try await transport.perform(request: request(url: url, method: "GET"))
        try validateDownload(result, requestedBytes: 0, requestURL: url)
        return effectiveDuration(result)
    }

    private func transferSample(
        direction: TransferDirection,
        bytes: Int,
        measurementID: String
    ) async throws -> TransferSample {
        switch direction {
        case .download:
            let url = try performanceURL(
                baseURL: Self.downloadURL,
                bytes: bytes,
                measurementID: measurementID,
                during: nil
            )
            let result = try await transport.perform(
                request: request(url: url, method: "GET")
            )
            try validateDownload(result, requestedBytes: bytes, requestURL: url)
            return makeTransferSample(result: result, bytes: bytes)
        case .upload:
            let url = try performanceURL(
                baseURL: Self.uploadURL,
                bytes: bytes,
                measurementID: measurementID,
                during: nil
            )
            let body = try randomData(count: bytes)
            var uploadRequest = request(url: url, method: "POST")
            uploadRequest.setValue(
                "application/octet-stream",
                forHTTPHeaderField: "Content-Type"
            )
            let result = try await transport.perform(
                request: uploadRequest,
                uploadBody: body
            )
            try validateUpload(result, uploadedBytes: bytes, requestURL: url)
            return makeTransferSample(
                result: result,
                bytes: bytes,
                subtractServerTime: false
            )
        }
    }

    private func makeTransferSample(
        result: NetworkPerformanceHTTPResult,
        bytes: Int,
        subtractServerTime: Bool = true
    ) -> TransferSample {
        let duration = subtractServerTime
            ? effectiveDuration(result)
            : max(1, result.durationMilliseconds)
        return TransferSample(
            bytes: bytes,
            durationMilliseconds: duration,
            megabitsPerSecond: Double(bytes) * 8 / duration / 1_000,
            observedFamily: observedFamily(result.response)
        )
    }

    private func request(url: URL, method: String) -> URLRequest {
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.timeoutInterval = 20
        request.cachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        request.setValue("no-store", forHTTPHeaderField: "Cache-Control")
        request.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
        request.setValue("application/octet-stream", forHTTPHeaderField: "Accept")
        return request
    }

    private func performanceURL(
        baseURL: URL,
        bytes: Int?,
        measurementID: String,
        during: String?
    ) throws -> URL {
        guard var components = URLComponents(
            url: baseURL,
            resolvingAgainstBaseURL: false
        ) else {
            throw NetworkPerformanceProbeError.invalidURL
        }
        var queryItems: [URLQueryItem] = []
        if let bytes {
            queryItems.append(URLQueryItem(name: "bytes", value: String(bytes)))
        }
        queryItems.append(URLQueryItem(name: "measId", value: measurementID))
        if let during {
            queryItems.append(URLQueryItem(name: "during", value: during))
        }
        components.queryItems = queryItems
        guard components.scheme == "https",
              components.host == "speed.cloudflare.com",
              components.user == nil,
              components.password == nil,
              let url = components.url else {
            throw NetworkPerformanceProbeError.invalidURL
        }
        return url
    }

    private func validateDownload(
        _ result: NetworkPerformanceHTTPResult,
        requestedBytes: Int,
        requestURL: URL
    ) throws {
        let bodyLengthIsValid = requestedBytes == 0
            ? result.data.count <= 256
            : result.data.count == requestedBytes
        let contentEncoding = result.response.value(
            forHTTPHeaderField: "content-encoding"
        )?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let cacheDirectives = result.response.value(
            forHTTPHeaderField: "cache-control"
        )?.split(separator: ",").map {
            $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        } ?? []
        guard result.response.statusCode == 200,
              result.response.url == requestURL,
              result.durationMilliseconds.isFinite,
              (0...120_000).contains(result.durationMilliseconds),
              bodyLengthIsValid,
              result.response.mimeType?.lowercased() == "application/octet-stream",
              contentEncoding == nil || contentEncoding == "identity",
              cacheDirectives.contains("no-store") else {
            throw NetworkPerformanceProbeError.invalidResponse
        }
    }

    private func validateUpload(
        _ result: NetworkPerformanceHTTPResult,
        uploadedBytes: Int,
        requestURL: URL
    ) throws {
        guard result.response.statusCode == 200,
              result.response.url == requestURL,
              result.durationMilliseconds.isFinite,
              (0...120_000).contains(result.durationMilliseconds),
              result.data.count <= 256,
              result.response.value(forHTTPHeaderField: "cf-meta-upload-bytes")
                == String(uploadedBytes) else {
            throw NetworkPerformanceProbeError.invalidResponse
        }
    }

    private func effectiveDuration(_ result: NetworkPerformanceHTTPResult) -> Double {
        let server = min(serverDuration(result.response), result.durationMilliseconds)
        return max(1, result.durationMilliseconds - server)
    }

    private func serverDuration(_ response: HTTPURLResponse) -> Double {
        guard let value = response.value(forHTTPHeaderField: "server-timing") else {
            return 0
        }
        let duration = value.split(separator: ",").reduce(0.0) { total, metric in
            let fields = metric.split(separator: ";")
            guard fields.first?.trimmingCharacters(in: .whitespacesAndNewlines)
                .lowercased().hasPrefix("cfspeed") == true,
                  let durationField = fields.dropFirst().first(where: {
                      $0.trimmingCharacters(in: .whitespacesAndNewlines)
                          .lowercased().hasPrefix("dur=")
                  }),
                  let duration = Double(
                      durationField.split(separator: "=", maxSplits: 1).last ?? ""
                  ),
                  duration.isFinite,
                  duration >= 0 else {
                return total
            }
            return total + duration
        }
        return min(duration, 120_000)
    }

    private func observedFamily(
        _ response: HTTPURLResponse
    ) -> NetworkPerformanceDiagnostic.ObservedFamily {
        guard let ip = response.value(forHTTPHeaderField: "cf-meta-ip") else {
            return .unknown
        }
        if IPv4Address(ip) != nil { return .ipv4 }
        if IPv6Address(ip) != nil { return .ipv6 }
        return .unknown
    }

    private func randomData(count: Int) throws -> Data {
        var data = Data(count: count)
        let status = data.withUnsafeMutableBytes { buffer in
            SecRandomCopyBytes(kSecRandomDefault, count, buffer.baseAddress!)
        }
        guard status == errSecSuccess else {
            throw NetworkPerformanceProbeError.randomGenerationFailed
        }
        return data
    }

    private func median(_ samples: [Double]) -> Double? {
        guard !samples.isEmpty else { return nil }
        let sorted = samples.sorted()
        if sorted.count.isMultiple(of: 2) {
            return (sorted[sorted.count / 2 - 1] + sorted[sorted.count / 2]) / 2
        }
        return sorted[sorted.count / 2]
    }

    private func successiveJitter(_ samples: [Double]) -> Double {
        let differences = zip(samples, samples.dropFirst()).map { abs($1 - $0) }
        return differences.isEmpty ? 0 : differences.reduce(0, +) / Double(differences.count)
    }
}

private enum NetworkPerformanceProbeError: Error {
    case invalidURL
    case invalidResponse
    case randomGenerationFailed
}

private final class PerformanceRejectRedirectDelegate: NSObject,
    URLSessionTaskDelegate,
    @unchecked Sendable {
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

private func performanceMilliseconds(_ duration: Duration) -> Double {
    let components = duration.components
    return Double(components.seconds) * 1_000
        + Double(components.attoseconds) / 1_000_000_000_000_000
}
