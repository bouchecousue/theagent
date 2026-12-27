import Foundation
import XCTest
@testable import NetworkCheckKit

final class DiagnosticEngineTests: XCTestCase {
    func testBuiltInCaptiveEndpointsUseOnlyDedicatedPlainHTTPHosts() {
        XCTAssertEqual(
            DiagnosticConfiguration.staging.captiveProbeURL.absoluteString,
            "http://connectivity.diagnostic-staging.bouchecousue.com/api/v1/probe/captive"
        )
        XCTAssertEqual(
            DiagnosticConfiguration.production.captiveProbeURL.absoluteString,
            "http://connectivity.diagnostic.bouchecousue.com/api/v1/probe/captive"
        )
        XCTAssertEqual(
            DiagnosticConfiguration.staging.captiveHTTPSProbeURL?.absoluteString,
            "https://connectivity.diagnostic-staging.bouchecousue.com/api/v1/probe/captive"
        )
        XCTAssertEqual(
            DiagnosticConfiguration.production.captiveHTTPSProbeURL?.absoluteString,
            "https://connectivity.diagnostic.bouchecousue.com/api/v1/probe/captive"
        )
    }

    func testPrivacyPolicyURLsStayOnTheirEnvironmentOrigin() {
        XCTAssertEqual(
            DiagnosticConfiguration.staging.privacyPolicyURL.absoluteString,
            "https://diagnostic-staging.bouchecousue.com/privacy"
        )
        XCTAssertEqual(
            DiagnosticConfiguration.production.privacyPolicyURL.absoluteString,
            "https://diagnostic.bouchecousue.com/privacy"
        )
    }

    func testBundleEnvironmentSelectionIsExplicitAndFailClosed() throws {
        XCTAssertEqual(
            try DiagnosticConfiguration.resolve(infoDictionary: [
                DiagnosticConfiguration.environmentInfoDictionaryKey: "staging",
            ]),
            .staging
        )
        XCTAssertEqual(
            try DiagnosticConfiguration.resolve(infoDictionary: [
                DiagnosticConfiguration.environmentInfoDictionaryKey: "production",
            ]),
            .production
        )
        XCTAssertThrowsError(try DiagnosticConfiguration.resolve(infoDictionary: [:])) { error in
            XCTAssertEqual(error as? DiagnosticConfigurationError, .missingEnvironment)
        }
        XCTAssertThrowsError(try DiagnosticConfiguration.resolve(infoDictionary: [
            DiagnosticConfiguration.environmentInfoDictionaryKey: "preview",
        ])) { error in
            XCTAssertEqual(
                error as? DiagnosticConfigurationError,
                .unsupportedEnvironment("preview")
            )
        }
    }

    func testEngineReturnsBothFamilies() async throws {
        let engine = DiagnosticEngine(
            configuration: configuration,
            transport: mockTransport(),
            pathProvider: .fixed(path),
            webSocketProbe: .fixed(webSocketResult),
            dnsProbe: .fixed(dnsResult),
            captivePortalProbe: .fixed(captivePortalResult)
        )

        let report = await engine.run()

        XCTAssertEqual(report.verdict, .healthy)
        XCTAssertEqual(report.path.interface, .wifi)
        XCTAssertEqual(report.ipv4.status, .success)
        XCTAssertEqual(report.ipv4.context?.ipAddress, "198.51.100.42")
        XCTAssertNil(report.ipv4.context?.organization)
        XCTAssertEqual(report.ipv6.status, .success)
        XCTAssertEqual(report.ipv6.context?.ipAddress, "2001:db8::42")
        XCTAssertNil(report.ipv6.context?.organization)
        XCTAssertEqual(report.ipv4.attempts, 3)
        XCTAssertEqual(report.ipv6.attempts, 3)
        XCTAssertEqual(report.webSocket, webSocketResult)
        XCTAssertEqual(report.applicationDNS, dnsResult)
        XCTAssertEqual(report.captivePortal, captivePortalResult)
    }

    func testLightweightInternetProbeUsesOneIndependentRequestPerFamily() async throws {
        let recorder = TraceRequestRecorder()
        let live = mockTransport()
        let transport = ProbeHTTPTransport { request in
            await recorder.record(request.url)
            if request.url?.host?.contains(":") == true {
                throw URLError(.cannotConnectToHost)
            }
            return try await live.data(for: request)
        }
        let engine = DiagnosticEngine(
            configuration: configuration,
            transport: transport,
            pathProvider: .fixed(path),
            webSocketProbe: .fixed(webSocketResult),
            dnsProbe: .fixed(dnsResult),
            captivePortalProbe: .fixed(captivePortalResult)
        )

        let diagnostics = await engine.probeInternetFamiliesOnce()
        let requestCount = await recorder.count

        XCTAssertEqual(requestCount, 2)
        XCTAssertEqual(diagnostics.first(where: { $0.family == .ipv4 })?.status, .success)
        XCTAssertEqual(diagnostics.first(where: { $0.family == .ipv4 })?.attempts, 1)
        XCTAssertEqual(diagnostics.first(where: { $0.family == .ipv6 })?.status, .unavailable)
        XCTAssertEqual(diagnostics.first(where: { $0.family == .ipv6 })?.attempts, 0)
    }

    func testUnavailableIPv6RemainsNonBlocking() async throws {
        let live = mockTransport()
        let transport = ProbeHTTPTransport { request in
            if request.url?.host?.contains(":") == true {
                throw URLError(.cannotConnectToHost)
            }
            return try await live.data(for: request)
        }
        let engine = DiagnosticEngine(
            configuration: configuration,
            transport: transport,
            pathProvider: .fixed(path),
            webSocketProbe: .fixed(webSocketResult),
            dnsProbe: .fixed(dnsResult),
            captivePortalProbe: .fixed(captivePortalResult)
        )

        let report = await engine.run()

        XCTAssertEqual(report.verdict, .healthy)
        XCTAssertEqual(report.ipv4.status, .success)
        XCTAssertEqual(report.ipv6.status, .unavailable)
        XCTAssertEqual(report.ipv6.attempts, 0)
    }

    func testPathChangeCancelsStaleProbesAndRestartsOnTheNewPath() async throws {
        let updatedPath = NetworkPathSnapshot(
            status: .satisfied,
            interface: .cellular,
            interfaceNames: ["pdp_ip0"],
            supportsIPv4: true,
            supportsIPv6: false,
            supportsDNS: true,
            isExpensive: true,
            isConstrained: false
        )
        let initialPath = path
        let coordinator = PathChangeCoordinator(updatedPath: updatedPath)
        let live = mockTransport()
        let transport = ProbeHTTPTransport { request in
            try await coordinator.waitForPathChangeIfNeeded()
            return try await live.data(for: request)
        }
        let pathProvider = NetworkPathProvider(
            operation: { initialPath },
            firstChange: { initialPath in
                await coordinator.firstChange(after: initialPath)
            }
        )
        let engine = DiagnosticEngine(
            configuration: configuration,
            transport: transport,
            pathProvider: pathProvider,
            webSocketProbe: .fixed(webSocketResult),
            dnsProbe: .fixed(dnsResult),
            captivePortalProbe: .fixed(captivePortalResult)
        )

        let report = await engine.run()

        XCTAssertEqual(report.path, updatedPath)
        XCTAssertEqual(report.path.interface, .cellular)
        XCTAssertEqual(report.verdict, .healthy)
        let cancellationCount = await coordinator.cancellationCount
        XCTAssertGreaterThanOrEqual(cancellationCount, 1)
        let changeRequestCount = await coordinator.changeRequestCount
        XCTAssertEqual(changeRequestCount, 2)
    }

    func testCompletedRunCancelsTheOutstandingPathMonitor() async {
        let initialPath = path
        let recorder = PathMonitorCancellationRecorder()
        let pathProvider = NetworkPathProvider(
            operation: { initialPath },
            firstChange: { _ in await recorder.waitForCancellation() }
        )
        let engine = DiagnosticEngine(
            configuration: configuration,
            transport: mockTransport(),
            pathProvider: pathProvider,
            webSocketProbe: .fixed(webSocketResult),
            dnsProbe: .fixed(dnsResult),
            captivePortalProbe: .fixed(captivePortalResult)
        )

        let report = await engine.run()

        XCTAssertEqual(report.path, initialPath)
        let cancellationCount = await recorder.cancellationCount
        XCTAssertEqual(cancellationCount, 1)
    }

    func testTraceBoundToAnotherHostIsRejected() async throws {
        let transport = ProbeHTTPTransport { request in
            let data = Data("""
            h=attacker.example
            ip=198.51.100.42
            """.utf8)
            return (data, Self.response(for: try XCTUnwrap(request.url), contentType: "text/plain"))
        }
        let engine = DiagnosticEngine(
            configuration: configuration,
            transport: transport,
            pathProvider: .fixed(path),
            webSocketProbe: .fixed(webSocketResult),
            dnsProbe: .fixed(dnsResult),
            captivePortalProbe: .fixed(captivePortalResult)
        )

        let report = await engine.run()

        XCTAssertEqual(report.ipv4.status, .unavailable)
        XCTAssertNil(report.ipv4.context)
    }

    func testTunnelAssessmentUsesOnlyBoundedSanitizedInterfaceNames() {
        let snapshot = NetworkPathSnapshot(
            status: .satisfied,
            interface: .wifi,
            interfaceNames: [" en0 ", "utun7\n", "\u{202E}ipsec0"]
                + (0..<20).map { "bridge\($0)" },
            supportsIPv4: true,
            supportsIPv6: true,
            supportsDNS: true,
            isExpensive: false,
            isConstrained: false
        )

        XCTAssertEqual(snapshot.displayInterfaceNames.count, 16)
        XCTAssertEqual(Array(snapshot.displayInterfaceNames.prefix(3)), ["en0", "utun7", "ipsec0"])
        XCTAssertEqual(
            snapshot.tunnelAssessment,
            .possible(interfaceNames: ["utun7", "ipsec0"])
        )
    }

    func testPathAndProbeDivergencesStayInformational() {
        let ipv4 = FamilyDiagnostic(
            family: .ipv4,
            status: .success,
            attempts: 1,
            failures: 0,
            latency: LatencyStatistics(samples: [12]),
            context: EdgeContext(
                ipAddress: "198.51.100.42",
                observedFamily: .ipv4
            ),
            message: "Cible IPv4 accessible"
        )
        let ipv6 = FamilyDiagnostic(
            family: .ipv6,
            status: .unavailable,
            attempts: 0,
            failures: 0,
            latency: nil,
            context: nil,
            message: "IPv6 indisponible"
        )
        let report = NativeDiagnosticReport(
            durationMilliseconds: 25,
            path: NetworkPathSnapshot(
                status: .satisfied,
                interface: .wifi,
                interfaceNames: ["en0"],
                supportsIPv4: false,
                supportsIPv6: true,
                supportsDNS: true,
                isExpensive: false,
                isConstrained: false
            ),
            ipv4: ipv4,
            ipv6: ipv6
        )

        XCTAssertEqual(report.verdict, .healthy)
        XCTAssertEqual(report.pathConsistencyNotes, [
            PathConsistencyNote(
                family: .ipv4,
                kind: .probeSucceededWithoutPathSupport
            ),
            PathConsistencyNote(
                family: .ipv6,
                kind: .pathSupportWithoutProbe
            ),
        ])
    }

    func testWebSocketProbeBuildsTheClosedSameOriginURL() async throws {
        let recorder = WebSocketProbeRecorder()
        let probe = AppleWebSocketProbe { url, nonce in
            await recorder.record(url: url, nonce: nonce)
            return WebSocketDiagnostic(
                execution: .completed,
                roundTripMilliseconds: 18
            )
        }

        let result = await probe.run(
            publicBaseURL: URL(string: "https://diagnostic.example/base?ignored=yes")!
        )
        let captured = await recorder.value

        XCTAssertEqual(result.execution, .completed)
        XCTAssertEqual(captured?.url.scheme, "wss")
        XCTAssertEqual(captured?.url.host, "diagnostic.example")
        XCTAssertEqual(captured?.url.path, "/api/v1/probe/websocket")
        XCTAssertEqual(captured?.nonce.count, 32)
        XCTAssertEqual(
            URLComponents(url: try XCTUnwrap(captured?.url), resolvingAgainstBaseURL: false)?
                .queryItems?.first?.value,
            captured?.nonce
        )
    }

    func testWebSocketHandshakeURLMappingRejectsRedirects() throws {
        let websocketURL = try XCTUnwrap(
            URL(string: "wss://diagnostic.example/api/v1/probe/websocket?nonce=nonce-12345678")
        )

        XCTAssertTrue(AppleWebSocketProbe.validHandshakeURL(
            URL(string: "https://diagnostic.example/api/v1/probe/websocket?nonce=nonce-12345678"),
            websocketURL: websocketURL
        ))
        XCTAssertFalse(AppleWebSocketProbe.validHandshakeURL(
            URL(string: "https://redirect.example/api/v1/probe/websocket?nonce=nonce-12345678"),
            websocketURL: websocketURL
        ))
    }

    func testInvalidCompletedWebSocketTimingBecomesAnInformationalError() {
        let invalid = WebSocketDiagnostic(
            execution: .completed,
            roundTripMilliseconds: .infinity
        )
        let report = NativeDiagnosticReport(
            durationMilliseconds: 25,
            path: path,
            ipv4: FamilyDiagnostic(
                family: .ipv4,
                status: .success,
                attempts: 1,
                failures: 0,
                latency: LatencyStatistics(samples: [12]),
                context: nil,
                message: "Cible IPv4 accessible"
            ),
            ipv6: FamilyDiagnostic(
                family: .ipv6,
                status: .unavailable,
                attempts: 0,
                failures: 0,
                latency: nil,
                context: nil,
                message: "IPv6 indisponible"
            ),
            webSocket: invalid
        )

        XCTAssertEqual(report.webSocket.execution, .error)
        XCTAssertNil(report.webSocket.roundTripMilliseconds)
        XCTAssertEqual(report.verdict, .healthy)
    }

    func testDNSProbeUsesOnlyThePublicBaseHostname() async throws {
        let recorder = DNSProbeRecorder()
        let expectedResult = dnsResult
        let probe = AppleDNSProbe { hostname in
            await recorder.record(hostname)
            return expectedResult
        }

        let result = await probe.run(
            publicBaseURL: URL(string: "https://diagnostic.example/ignored?value=1")!
        )

        XCTAssertEqual(result, expectedResult)
        let recordedHostname = await recorder.hostname
        XCTAssertEqual(recordedHostname, "diagnostic.example")
    }

    func testCaptiveClassificationIsConservativeAndRejectsInvalidEndpoints() async {
        XCTAssertEqual(AppleCaptivePortalProbe.classify(204), .notDetected)
        XCTAssertEqual(AppleCaptivePortalProbe.classify(302), .detected)
        XCTAssertEqual(AppleCaptivePortalProbe.classify(511), .detected)
        XCTAssertEqual(AppleCaptivePortalProbe.classify(200), .suspected)
        XCTAssertEqual(AppleCaptivePortalProbe.classify(503), .unknown)
        XCTAssertEqual(
            AppleCaptivePortalProbe.classify(
                httpStatusCode: 204,
                httpsExecution: .completed,
                httpsStatusCode: 204
            ),
            .notDetected
        )
        XCTAssertEqual(
            AppleCaptivePortalProbe.classify(
                httpStatusCode: 302,
                httpsExecution: .completed,
                httpsStatusCode: 204
            ),
            .detected
        )
        XCTAssertEqual(
            AppleCaptivePortalProbe.classify(
                httpStatusCode: 302,
                httpsExecution: .error,
                httpsStatusCode: nil
            ),
            .suspected
        )
        XCTAssertEqual(
            AppleCaptivePortalProbe.classify(
                httpStatusCode: 204,
                httpsExecution: .timeout,
                httpsStatusCode: nil
            ),
            .unknown
        )
        XCTAssertEqual(
            AppleCaptivePortalProbe.classify(
                httpStatusCode: 200,
                httpsExecution: .completed,
                httpsStatusCode: 404
            ),
            .unknown
        )

        let recorder = CaptiveProbeRecorder()
        let expectedResult = captivePortalResult
        let probe = AppleCaptivePortalProbe { _ in
            await recorder.recordCall()
            return expectedResult
        }
        let result = await probe.run(
            probeURL: URL(string: "http://connectivity.diagnostic.example/private")!
        )
        let crossOriginControl = await probe.run(
            httpProbeURL: URL(
                string: "http://connectivity.diagnostic.example/api/v1/probe/captive"
            )!,
            httpsProbeURL: URL(
                string: "https://different.example/api/v1/probe/captive"
            )!
        )

        XCTAssertEqual(result.execution, .error)
        XCTAssertEqual(crossOriginControl.execution, .error)
        let callCount = await recorder.callCount
        XCTAssertEqual(callCount, 0)
    }

    func testOscillatingPathUsesABoundedNumberOfRestarts() async throws {
        let alternatePath = NetworkPathSnapshot(
            status: .satisfied,
            interface: .ethernet,
            interfaceNames: ["en7"],
            supportsIPv4: true,
            supportsIPv6: false,
            supportsDNS: true,
            isExpensive: false,
            isConstrained: false
        )
        let coordinator = OscillatingPathCoordinator(
            first: path,
            second: alternatePath
        )
        let initialPath = path
        let live = mockTransport()
        let transport = ProbeHTTPTransport { request in
            try await Task.sleep(for: .milliseconds(20))
            return try await live.data(for: request)
        }
        let engine = DiagnosticEngine(
            configuration: configuration,
            transport: transport,
            pathProvider: NetworkPathProvider(
                operation: { initialPath },
                firstChange: { current in
                    await coordinator.next(after: current)
                }
            ),
            webSocketProbe: .fixed(webSocketResult),
            dnsProbe: .fixed(dnsResult),
            captivePortalProbe: .fixed(captivePortalResult),
            asnEnrichmentStrategy: .disabled
        )

        let report = await engine.run()

        let changeCount = await coordinator.changeCount
        XCTAssertEqual(changeCount, 3)
        XCTAssertEqual(report.path, alternatePath)
    }

    private let configuration = DiagnosticConfiguration(
        environment: "tests",
        publicBaseURL: URL(string: "https://diagnostic.example")!,
        ipv4TraceURL: URL(string: "https://1.1.1.1/cdn-cgi/trace")!,
        ipv6TraceURL: URL(string: "https://[2606:4700:4700::1111]/cdn-cgi/trace")!,
        captiveProbeURL: URL(string: "http://connectivity.diagnostic.example/api/v1/probe/captive")!,
        sampleCount: 3
    )

    private let path = NetworkPathSnapshot(
        status: .satisfied,
        interface: .wifi,
        interfaceNames: ["en0"],
        supportsIPv4: true,
        supportsIPv6: true,
        supportsDNS: true,
        isExpensive: false,
        isConstrained: false
    )

    private let webSocketResult = WebSocketDiagnostic(
        execution: .completed,
        roundTripMilliseconds: 24
    )

    private let dnsResult = ApplicationDNSDiagnostic(
        execution: .completed,
        hostname: "diagnostic.example",
        resolvedAddresses: ["198.51.100.42", "2001:db8::42"],
        durationMilliseconds: 8
    )

    private let captivePortalResult = CaptivePortalDiagnostic(
        execution: .completed,
        status: .notDetected,
        httpStatusCode: 204,
        durationMilliseconds: 11
    )

    private func mockTransport() -> ProbeHTTPTransport {
        ProbeHTTPTransport { request in
            let url = try XCTUnwrap(request.url)
            let isIPv6 = url.host?.contains(":") == true
            let body = """
            h=\(isIPv6 ? "[2606:4700:4700::1111]" : "1.1.1.1")
            ip=\(isIPv6 ? "2001:db8::42" : "198.51.100.42")
            colo=CDG
            http=http/2
            tls=TLSv1.3
            """
            return (Data(body.utf8), Self.response(for: url, contentType: "text/plain"))
        }
    }

    private static func response(for url: URL, contentType: String) -> HTTPURLResponse {
        HTTPURLResponse(
            url: url,
            statusCode: 200,
            httpVersion: "HTTP/2",
            headerFields: ["content-type": "\(contentType); charset=utf-8"]
        )!
    }
}

private actor WebSocketProbeRecorder {
    private(set) var value: (url: URL, nonce: String)?

    func record(url: URL, nonce: String) {
        value = (url, nonce)
    }
}

private actor TraceRequestRecorder {
    private(set) var count = 0

    func record(_ url: URL?) {
        if url != nil { count += 1 }
    }
}

private actor DNSProbeRecorder {
    private(set) var hostname: String?

    func record(_ hostname: String) {
        self.hostname = hostname
    }
}

private actor CaptiveProbeRecorder {
    private(set) var callCount = 0

    func recordCall() {
        callCount += 1
    }
}

private actor PathChangeCoordinator {
    let updatedPath: NetworkPathSnapshot
    private var didEmitChange = false
    private var firstProbeStarted = false
    private var firstProbeWaiters: [CheckedContinuation<Void, Never>] = []
    private(set) var cancellationCount = 0
    private(set) var changeRequestCount = 0

    init(updatedPath: NetworkPathSnapshot) {
        self.updatedPath = updatedPath
    }

    func waitForPathChangeIfNeeded() async throws {
        guard !didEmitChange else { return }
        firstProbeStarted = true
        let waiters = firstProbeWaiters
        firstProbeWaiters.removeAll()
        waiters.forEach { $0.resume() }
        do {
            try await Task.sleep(for: .seconds(60))
        } catch {
            cancellationCount += 1
            throw error
        }
    }

    func firstChange(after initialPath: NetworkPathSnapshot) async -> NetworkPathSnapshot? {
        changeRequestCount += 1
        guard !didEmitChange else { return nil }
        if !firstProbeStarted {
            await withCheckedContinuation { continuation in
                firstProbeWaiters.append(continuation)
            }
        }
        guard !Task.isCancelled else { return nil }
        didEmitChange = true
        return initialPath == updatedPath ? nil : updatedPath
    }
}

private actor PathMonitorCancellationRecorder {
    private(set) var cancellationCount = 0

    func waitForCancellation() async -> NetworkPathSnapshot? {
        do {
            try await Task.sleep(for: .seconds(60))
            return nil
        } catch {
            cancellationCount += 1
            return nil
        }
    }
}

private actor OscillatingPathCoordinator {
    let first: NetworkPathSnapshot
    let second: NetworkPathSnapshot
    private(set) var changeCount = 0

    init(first: NetworkPathSnapshot, second: NetworkPathSnapshot) {
        self.first = first
        self.second = second
    }

    func next(after current: NetworkPathSnapshot) -> NetworkPathSnapshot? {
        changeCount += 1
        return current == first ? second : first
    }
}
