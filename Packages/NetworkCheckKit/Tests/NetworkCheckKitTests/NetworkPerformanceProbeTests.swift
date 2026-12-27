import Foundation
import XCTest
@testable import NetworkCheckKit

final class NetworkPerformanceProbeTests: XCTestCase {
    func testCompletedModelRequiresEveryBoundedMetric() {
        let valid = NetworkPerformanceDiagnostic(
            execution: .completed,
            observedFamily: .ipv4,
            downloadMegabitsPerSecond: 64,
            uploadMegabitsPerSecond: 32,
            idleLatencyMilliseconds: 12,
            downloadLoadedLatencyMilliseconds: 31,
            uploadLoadedLatencyMilliseconds: 41,
            idleJitterMilliseconds: 3,
            downloadedBytes: 5_100_000,
            uploadedBytes: 3_100_000,
            durationMilliseconds: 2_800
        )
        let invalid = NetworkPerformanceDiagnostic(
            execution: .completed,
            observedFamily: .ipv4,
            downloadMegabitsPerSecond: .infinity
        )
        let invalidBudget = NetworkPerformanceDiagnostic(
            execution: .completed,
            observedFamily: .ipv4,
            downloadMegabitsPerSecond: 64,
            uploadMegabitsPerSecond: 32,
            idleLatencyMilliseconds: 12,
            downloadLoadedLatencyMilliseconds: 31,
            uploadLoadedLatencyMilliseconds: 41,
            idleJitterMilliseconds: 3,
            downloadedBytes: 5_000_000,
            uploadedBytes: 3_100_000,
            durationMilliseconds: 2_800
        )

        XCTAssertEqual(valid.execution, .completed)
        XCTAssertEqual(valid.downloadedBytes, 5_100_000)
        XCTAssertEqual(invalid.execution, .error)
        XCTAssertNil(invalid.downloadMegabitsPerSecond)
        XCTAssertEqual(invalidBudget.execution, .error)
    }

    func testQuickProbeUsesTheClosedProgressiveBudgetAndComputesLoadedLatency() async throws {
        let server = PerformanceTestServer()
        let transport = NetworkPerformanceHTTPTransport { request, body in
            try await server.perform(request: request, body: body)
        }
        let probe = NetworkPerformanceProbe(
            transport: transport,
            pathProvider: .fixed(basePath),
            timeout: .seconds(2)
        )

        let result = await probe.run(expectedPath: basePath)

        XCTAssertEqual(result.execution, .completed)
        XCTAssertEqual(result.observedFamily, .ipv4)
        XCTAssertEqual(result.downloadMegabitsPerSecond ?? 0, 64, accuracy: 0.000_001)
        XCTAssertEqual(
            result.uploadMegabitsPerSecond ?? 0,
            Double(2_000_000) * 8 / 550 / 1_000,
            accuracy: 0.000_001
        )
        XCTAssertEqual(result.idleLatencyMilliseconds, 12)
        XCTAssertEqual(result.downloadLoadedLatencyMilliseconds, 31)
        XCTAssertEqual(result.uploadLoadedLatencyMilliseconds, 41)
        XCTAssertEqual(result.idleJitterMilliseconds, 3)
        XCTAssertEqual(result.downloadedBytes, 5_100_000)
        XCTAssertEqual(result.uploadedBytes, 3_100_000)
        XCTAssertNotNil(result.durationMilliseconds)

        let observations = await server.observations
        XCTAssertEqual(observations.count, 15)
        XCTAssertEqual(
            observations.compactMap(\.uploadBytes),
            [100_000, 1_000_000, 2_000_000]
        )
        XCTAssertTrue(observations.filter { $0.kind == .upload }.allSatisfy {
            $0.requestedBytes == $0.uploadBytes
        })
        XCTAssertEqual(
            observations.filter { $0.kind == .download }.compactMap(\.requestedBytes),
            [100_000, 1_000_000, 4_000_000]
        )
        let measurementIDs = Set(observations.compactMap(\.measurementID))
        XCTAssertEqual(measurementIDs.count, 1)
        XCTAssertTrue(measurementIDs.first?.range(
            of: "^[a-f0-9]{32}$",
            options: .regularExpression
        ) != nil)
        XCTAssertTrue(observations.allSatisfy {
            $0.host == "speed.cloudflare.com"
                && $0.cacheControl == "no-store"
                && $0.acceptEncoding == "identity"
        })
    }

    func testFullProbeUsesItsDistinctClosedProfile() async throws {
        let server = PerformanceTestServer()
        let transport = NetworkPerformanceHTTPTransport { request, body in
            try await server.perform(request: request, body: body)
        }
        let probe = NetworkPerformanceProbe(
            transport: transport,
            pathProvider: .fixed(basePath),
            timeout: .seconds(3)
        )

        let result = await probe.run(expectedPath: basePath, mode: .full)

        XCTAssertEqual(result.execution, .completed)
        XCTAssertEqual(result.mode, .full)
        XCTAssertEqual(result.downloadedBytes, 11_100_000)
        XCTAssertEqual(result.uploadedBytes, 6_100_000)
        let observations = await server.observations
        XCTAssertEqual(
            observations.filter { $0.kind == .download }.compactMap(\.requestedBytes),
            [100_000, 1_000_000, 10_000_000]
        )
        XCTAssertEqual(
            observations.compactMap(\.uploadBytes),
            [100_000, 1_000_000, 5_000_000]
        )
        XCTAssertEqual(observations.filter { $0.kind == .idleLatency }.count, 5)
    }

    func testProbeRefusesExpensiveAndConstrainedPathsWithoutARequest() async {
        let counter = PerformanceRequestCounter()
        let transport = NetworkPerformanceHTTPTransport { _, _ in
            await counter.increment()
            throw URLError(.badServerResponse)
        }
        let expensive = pathWith(isExpensive: true)
        let constrained = pathWith(isConstrained: true)

        let expensiveResult = await NetworkPerformanceProbe(
            transport: transport,
            pathProvider: .fixed(expensive)
        ).run(expectedPath: expensive)
        let constrainedResult = await NetworkPerformanceProbe(
            transport: transport,
            pathProvider: .fixed(constrained)
        ).run(expectedPath: constrained)

        XCTAssertEqual(expensiveResult.execution, .skippedExpensive)
        XCTAssertEqual(constrainedResult.execution, .skippedConstrained)
        let requestCount = await counter.count
        XCTAssertEqual(requestCount, 0)
    }

    func testProbeRejectsAChangedPathBeforeTransferringData() async {
        let counter = PerformanceRequestCounter()
        let transport = NetworkPerformanceHTTPTransport { _, _ in
            await counter.increment()
            throw URLError(.badServerResponse)
        }
        let changed = NetworkPathSnapshot(
            status: .satisfied,
            interface: .cellular,
            interfaceNames: ["pdp_ip0"],
            supportsIPv4: true,
            supportsIPv6: false,
            supportsDNS: true,
            isExpensive: false,
            isConstrained: false
        )
        let result = await NetworkPerformanceProbe(
            transport: transport,
            pathProvider: .fixed(changed)
        ).run(expectedPath: basePath)

        XCTAssertEqual(result.execution, .pathChanged)
        let requestCount = await counter.count
        XCTAssertEqual(requestCount, 0)
    }

    func testCancellationStopsTheOutstandingTransfer() async {
        let started = PerformanceRequestCounter()
        let transport = NetworkPerformanceHTTPTransport { _, _ in
            await started.increment()
            try await Task.sleep(for: .seconds(5))
            throw URLError(.timedOut)
        }
        let probe = NetworkPerformanceProbe(
            transport: transport,
            pathProvider: .fixed(basePath),
            timeout: .seconds(10)
        )
        let expectedPath = basePath
        let task = Task { await probe.run(expectedPath: expectedPath) }
        try? await Task.sleep(for: .milliseconds(20))
        task.cancel()

        let result = await task.value

        XCTAssertEqual(result.execution, .cancelled)
        let requestCount = await started.count
        XCTAssertEqual(requestCount, 1)
    }

    func testGlobalTimeoutDoesNotPublishPartialMetrics() async {
        let transport = NetworkPerformanceHTTPTransport { _, _ in
            try await Task.sleep(for: .seconds(5))
            throw URLError(.timedOut)
        }
        let result = await NetworkPerformanceProbe(
            transport: transport,
            pathProvider: .fixed(basePath),
            timeout: .milliseconds(20)
        ).run(expectedPath: basePath)

        XCTAssertEqual(result.execution, .timeout)
        XCTAssertNil(result.downloadMegabitsPerSecond)
        XCTAssertNil(result.downloadedBytes)
    }

    func testGlobalTimeoutAlsoBoundsThePathRefresh() async {
        let counter = PerformanceRequestCounter()
        let expectedPath = basePath
        let provider = NetworkPathProvider {
            try? await Task.sleep(for: .seconds(5))
            return expectedPath
        }
        let transport = NetworkPerformanceHTTPTransport { _, _ in
            await counter.increment()
            throw URLError(.badServerResponse)
        }
        let result = await NetworkPerformanceProbe(
            transport: transport,
            pathProvider: provider,
            timeout: .milliseconds(20)
        ).run(expectedPath: expectedPath)

        XCTAssertEqual(result.execution, .timeout)
        let requestCount = await counter.count
        XCTAssertEqual(requestCount, 0)
    }

    private let basePath = NetworkPathSnapshot(
        status: .satisfied,
        interface: .wifi,
        interfaceNames: ["en0"],
        supportsIPv4: true,
        supportsIPv6: true,
        supportsDNS: true,
        isExpensive: false,
        isConstrained: false
    )

    private func pathWith(
        isExpensive: Bool = false,
        isConstrained: Bool = false
    ) -> NetworkPathSnapshot {
        NetworkPathSnapshot(
            status: basePath.status,
            interface: basePath.interface,
            interfaceNames: basePath.interfaceNames,
            supportsIPv4: basePath.supportsIPv4,
            supportsIPv6: basePath.supportsIPv6,
            supportsDNS: basePath.supportsDNS,
            isExpensive: isExpensive,
            isConstrained: isConstrained
        )
    }
}

private actor PerformanceTestServer {
    enum Kind: Equatable, Sendable {
        case idleLatency
        case loadedLatency
        case download
        case upload
    }

    struct Observation: Sendable {
        let kind: Kind
        let host: String?
        let requestedBytes: Int?
        let uploadBytes: Int?
        let measurementID: String?
        let cacheControl: String?
        let acceptEncoding: String?
    }

    private(set) var observations: [Observation] = []
    private var idleIndex = 0
    private var downloadLoadedIndex = 0
    private var uploadLoadedIndex = 0

    func perform(
        request: URLRequest,
        body: Data?
    ) throws -> NetworkPerformanceHTTPResult {
        let url = try XCTUnwrap(request.url)
        let components = try XCTUnwrap(URLComponents(
            url: url,
            resolvingAgainstBaseURL: false
        ))
        let items = Dictionary(uniqueKeysWithValues: (components.queryItems ?? []).map {
            ($0.name, $0.value ?? "")
        })
        let requestedBytes = items["bytes"].flatMap(Int.init)
        let during = items["during"]
        let kind: Kind
        if request.httpMethod == "POST" {
            kind = .upload
        } else if during == "download" || during == "upload" {
            kind = .loadedLatency
        } else if requestedBytes == 0, during == "idle" {
            kind = .idleLatency
        } else {
            kind = .download
        }
        observations.append(Observation(
            kind: kind,
            host: url.host,
            requestedBytes: kind == .download || kind == .upload ? requestedBytes : nil,
            uploadBytes: body?.count,
            measurementID: items["measId"],
            cacheControl: request.value(forHTTPHeaderField: "cache-control"),
            acceptEncoding: request.value(forHTTPHeaderField: "accept-encoding")
        ))

        let duration: Double
        let serverDuration: Double
        let responseData: Data
        var headers = [
            "Cache-Control": "no-store, no-transform",
            "Content-Type": "application/octet-stream",
            "cf-meta-ip": "198.51.100.42",
        ]
        switch kind {
        case .idleLatency:
            duration = [10.0, 14.0, 12.0, 11.0, 13.0][idleIndex]
            idleIndex += 1
            serverDuration = 0
            responseData = Data(count: 67)
        case .loadedLatency:
            if during == "download" {
                duration = [31.0, 30.0, 32.0, 33.0][downloadLoadedIndex]
                downloadLoadedIndex += 1
            } else {
                duration = [41.0, 40.0, 42.0, 43.0][uploadLoadedIndex]
                uploadLoadedIndex += 1
            }
            serverDuration = 0
            responseData = Data(count: 67)
        case .download:
            let values: [Int: (Double, Double)] = [
                100_000: (100, 10),
                1_000_000: (200, 20),
                4_000_000: (600, 100),
                10_000_000: (2_500, 100),
            ]
            (duration, serverDuration) = try XCTUnwrap(values[requestedBytes ?? -1])
            responseData = Data(count: requestedBytes ?? 0)
        case .upload:
            let values: [Int: (Double, Double)] = [
                100_000: (100, 10),
                1_000_000: (200, 20),
                2_000_000: (550, 50),
                5_000_000: (2_500, 50),
            ]
            (duration, serverDuration) = try XCTUnwrap(values[body?.count ?? -1])
            responseData = Data("ok".utf8)
            headers["cf-meta-upload-bytes"] = String(body?.count ?? -1)
        }
        if serverDuration > 0 {
            headers["Server-Timing"] = "cfSpeedTransfer;dur=\(serverDuration), ignored;dur=999"
        }
        let response = try XCTUnwrap(HTTPURLResponse(
            url: url,
            statusCode: 200,
            httpVersion: "HTTP/2",
            headerFields: headers
        ))
        return NetworkPerformanceHTTPResult(
            data: responseData,
            response: response,
            durationMilliseconds: duration
        )
    }
}

private actor PerformanceRequestCounter {
    private(set) var count = 0

    func increment() {
        count += 1
    }
}
