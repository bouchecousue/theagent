import Foundation
import XCTest
@testable import NetworkCheckKit

final class AppleReportSharingTests: XCTestCase {
    func testPayloadUsesTheClosedAppleContractAndIncludesIdentifiers() throws {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let data = try encoder.encode(AppleDiagnosticPayload(
            report: report,
            client: client
        ))
        let object = try XCTUnwrap(
            JSONSerialization.jsonObject(with: data) as? [String: Any]
        )

        XCTAssertEqual(object["schema_version"] as? String, "apple-1.4.0")
        XCTAssertEqual(object["surface"] as? String, "apple_native")
        XCTAssertEqual(object["overall_status"] as? String, "healthy")
        XCTAssertEqual(object["primary_code"] as? String, "APPLE_INTERNET_OK")
        let platform = try XCTUnwrap(object["platform"] as? [String: Any])
        XCTAssertEqual(platform["device_family"] as? String, "ipad")
        let internet = try XCTUnwrap(object["internet"] as? [String: Any])
        let webSocket = try XCTUnwrap(internet["websocket"] as? [String: Any])
        XCTAssertEqual(webSocket["execution"] as? String, "completed")
        XCTAssertEqual(webSocket["round_trip_ms"] as? Int, 24)
        let dns = try XCTUnwrap(internet["application_dns"] as? [String: Any])
        XCTAssertEqual(dns["execution"] as? String, "completed")
        XCTAssertEqual(dns["hostname"] as? String, "diagnostic.example")
        XCTAssertEqual(dns["addresses"] as? [String], ["198.51.100.42", "2001:db8::42"])
        XCTAssertEqual(dns["duration_ms"] as? Int, 8)
        let captive = try XCTUnwrap(internet["captive_portal"] as? [String: Any])
        XCTAssertEqual(captive["execution"] as? String, "completed")
        XCTAssertEqual(captive["status"] as? String, "not_detected")
        XCTAssertEqual(captive["http_status"] as? Int, 204)
        XCTAssertEqual(captive["duration_ms"] as? Int, 11)
        let performance = try XCTUnwrap(internet["performance"] as? [String: Any])
        XCTAssertEqual(performance["execution"] as? String, "completed")
        XCTAssertEqual(performance["mode"] as? String, "quick")
        XCTAssertEqual(performance["target"] as? String, "cloudflare_speed")
        XCTAssertEqual(performance["observed_family"] as? String, "ipv4")
        XCTAssertEqual(performance["download_mbps"] as? Double, 64)
        XCTAssertEqual(performance["upload_mbps"] as? Double, 32)
        XCTAssertEqual(performance["downloaded_bytes"] as? Int, 5_100_000)
        XCTAssertEqual(performance["uploaded_bytes"] as? Int, 3_100_000)
        let families = try XCTUnwrap(internet["families"] as? [String: Any])
        let ipv4 = try XCTUnwrap(families["ipv4"] as? [String: Any])
        let ipv4Context = try XCTUnwrap(ipv4["context"] as? [String: Any])
        XCTAssertEqual(ipv4Context["ip"] as? String, "198.51.100.42")
        XCTAssertEqual(ipv4Context["as_organization"] as? String, "Example Network")
        let ipv6 = try XCTUnwrap(families["ipv6"] as? [String: Any])
        XCTAssertEqual(ipv6["status"] as? String, "unavailable")
        XCTAssertNil(ipv6["context"])
        let privacy = try XCTUnwrap(object["privacy"] as? [String: Any])
        XCTAssertEqual(privacy["profile"] as? String, "support_full")
        XCTAssertEqual(privacy["automatically_uploaded"] as? Bool, false)
        XCTAssertEqual(privacy["identifiers_included"] as? Bool, true)
    }

    func testPayloadEncodesFullAndTerminalModesWithoutPartialMetrics() throws {
        let fullReport = report.replacingNetworkPerformance(
            NetworkPerformanceDiagnostic(
                execution: .completed,
                mode: .full,
                observedFamily: .ipv4,
                downloadMegabitsPerSecond: 640,
                uploadMegabitsPerSecond: 320,
                idleLatencyMilliseconds: 12,
                downloadLoadedLatencyMilliseconds: 31,
                uploadLoadedLatencyMilliseconds: 41,
                idleJitterMilliseconds: 3,
                downloadedBytes: 71_100_000,
                uploadedBytes: 26_100_000,
                durationMilliseconds: 12_000
            )
        )
        let full = try performancePayload(report: fullReport)
        XCTAssertEqual(full["mode"] as? String, "full")
        XCTAssertEqual(full["downloaded_bytes"] as? Int, 71_100_000)
        XCTAssertEqual(full["uploaded_bytes"] as? Int, 26_100_000)

        let timeoutReport = report.replacingNetworkPerformance(
            NetworkPerformanceDiagnostic(execution: .timeout, mode: .full)
        )
        let timeout = try performancePayload(report: timeoutReport)
        XCTAssertEqual(timeout as NSDictionary, [
            "execution": "timeout",
            "mode": "full",
        ] as NSDictionary)
    }

    func testUploaderPostsOnlyOnCallAndValidatesThePrivateReceipt() async throws {
        let recorder = RequestRecorder()
        let token = String(repeating: "a", count: 43)
        let endpoint = URL(string: "https://diagnostic.example/api/v1/diagnostics/apple")!
        let expiration = Date(timeIntervalSinceNow: 86_400)
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let receipt = [
            "id": report.reportID.uuidString.lowercased(),
            "access_token": token,
            "view_url": "https://diagnostic.example/d/\(report.reportID.uuidString.lowercased())#\(token)",
            "expires_at": formatter.string(from: expiration),
        ]
        let receiptData = try JSONSerialization.data(withJSONObject: receipt)
        let uploader = AppleReportUploader(
            publicBaseURL: URL(string: "https://diagnostic.example")!,
            transport: AppleUploadTransport { request in
                await recorder.record(request)
                return (
                    receiptData,
                    Self.response(url: endpoint, status: 201)
                )
            }
        )

        let initialRequestCount = await recorder.count
        XCTAssertEqual(initialRequestCount, 0)
        let link = try await uploader.upload(
            report: report,
            client: client,
            accessToken: token
        )

        XCTAssertEqual(link.id, report.reportID.uuidString.lowercased())
        XCTAssertEqual(link.accessToken, token)
        XCTAssertEqual(link.viewURL.fragment, token)
        XCTAssertEqual(link.expiresAt.timeIntervalSince1970, expiration.timeIntervalSince1970, accuracy: 0.001)
        let recordedRequest = await recorder.lastRequest
        let request = try XCTUnwrap(recordedRequest)
        XCTAssertEqual(request.url, endpoint)
        XCTAssertEqual(request.httpMethod, "POST")
        XCTAssertEqual(request.value(forHTTPHeaderField: "content-type"), "application/json")
        let body = try XCTUnwrap(request.httpBody)
        let envelope = try XCTUnwrap(
            JSONSerialization.jsonObject(with: body) as? [String: Any]
        )
        XCTAssertEqual(envelope["source"] as? String, "mobile_apple")
        XCTAssertEqual(envelope["access_token"] as? String, token)
    }

    func testUploaderRejectsAReceiptWithAnExtraFieldOrWrongFragment() async throws {
        let token = String(repeating: "b", count: 43)
        let endpoint = URL(string: "https://diagnostic.example/api/v1/diagnostics/apple")!
        let receipt: [String: Any] = [
            "id": report.reportID.uuidString.lowercased(),
            "access_token": token,
            "view_url": "https://diagnostic.example/d/\(report.reportID.uuidString.lowercased())#wrong",
            "expires_at": ISO8601DateFormatter().string(from: Date(timeIntervalSinceNow: 86_400)),
            "unexpected": true,
        ]
        let data = try JSONSerialization.data(withJSONObject: receipt)
        let uploader = AppleReportUploader(
            publicBaseURL: URL(string: "https://diagnostic.example")!,
            transport: AppleUploadTransport { _ in
                (data, Self.response(url: endpoint, status: 200))
            }
        )

        await XCTAssertThrowsErrorAsync {
            _ = try await uploader.upload(
                report: self.report,
                client: self.client,
                accessToken: token
            )
        } validate: { error in
            XCTAssertEqual(error as? AppleReportSharingError, .invalidReceipt)
        }
    }

    func testGeneratedAccessTokensAreBase64URLAndHave256Bits() {
        let tokens = (0..<16).map { _ in AppleReportUploader.makeAccessToken() }
        XCTAssertEqual(Set(tokens).count, tokens.count)
        XCTAssertTrue(tokens.allSatisfy {
            $0.count == 43
                && $0.range(of: "^[A-Za-z0-9_-]{43}$", options: .regularExpression) != nil
        })
    }

    func testPayloadBoundsInterfaceNamesToTheWorkerContract() throws {
        let longName = String(repeating: "x", count: 160)
        let boundedReport = NativeDiagnosticReport(
            reportID: report.reportID,
            generatedAt: report.generatedAt,
            durationMilliseconds: report.durationMilliseconds,
            path: NetworkPathSnapshot(
                status: report.path.status,
                interface: report.path.interface,
                interfaceNames: (0..<20).map { "\($0)-\(longName)" },
                supportsIPv4: report.path.supportsIPv4,
                supportsIPv6: report.path.supportsIPv6,
                supportsDNS: report.path.supportsDNS,
                isExpensive: report.path.isExpensive,
                isConstrained: report.path.isConstrained
            ),
            ipv4: report.ipv4,
            ipv6: report.ipv6,
            webSocket: report.webSocket,
            applicationDNS: report.applicationDNS,
            captivePortal: report.captivePortal,
            networkPerformance: report.networkPerformance
        )
        let data = try JSONEncoder().encode(AppleDiagnosticPayload(
            report: boundedReport,
            client: client
        ))
        let object = try XCTUnwrap(
            JSONSerialization.jsonObject(with: data) as? [String: Any]
        )
        let path = try XCTUnwrap(object["path"] as? [String: Any])
        let names = try XCTUnwrap(path["interface_names"] as? [String])

        XCTAssertEqual(names.count, 16)
        XCTAssertTrue(names.allSatisfy { $0.count <= 128 })
    }

    func testCompleteLocalExportContainsTheReportButNoPrivateCapability() throws {
        let exported = try AppleDiagnosticExport(report: report, client: client)
        let object = try XCTUnwrap(
            JSONSerialization.jsonObject(with: exported.data) as? [String: Any]
        )
        let internet = try XCTUnwrap(object["internet"] as? [String: Any])
        let families = try XCTUnwrap(internet["families"] as? [String: Any])
        let ipv4 = try XCTUnwrap(families["ipv4"] as? [String: Any])
        let context = try XCTUnwrap(ipv4["context"] as? [String: Any])

        XCTAssertEqual(exported.filename, "diagnostic-bouchecousue-8b44fbc6-2692-42d6-a3e2-c0f444dbcaf8.json")
        XCTAssertEqual(object["schema_version"] as? String, "apple-1.4.0")
        XCTAssertEqual(context["ip"] as? String, "198.51.100.42")
        XCTAssertEqual(context["as_organization"] as? String, "Example Network")
        XCTAssertEqual(exported.data.last, 0x0A)
        let text = try XCTUnwrap(String(data: exported.data, encoding: .utf8))
        XCTAssertFalse(text.contains("access_token"))
        XCTAssertFalse(text.contains("view_url"))
    }

    func testCurrentUploadContractDoesNotMisrepresentAnUncorroboratedRedirect() throws {
        let pairedReport = NativeDiagnosticReport(
            reportID: report.reportID,
            generatedAt: report.generatedAt,
            durationMilliseconds: report.durationMilliseconds,
            path: report.path,
            ipv4: report.ipv4,
            ipv6: report.ipv6,
            webSocket: report.webSocket,
            applicationDNS: report.applicationDNS,
            captivePortal: CaptivePortalDiagnostic(
                execution: .completed,
                status: .suspected,
                httpStatusCode: 302,
                durationMilliseconds: 11,
                httpsExecution: .error,
                httpsDurationMilliseconds: 12
            ),
            networkPerformance: report.networkPerformance
        )
        let data = try JSONEncoder().encode(AppleDiagnosticPayload(
            report: pairedReport,
            client: client
        ))
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let internet = try XCTUnwrap(object["internet"] as? [String: Any])
        let captive = try XCTUnwrap(internet["captive_portal"] as? [String: Any])

        XCTAssertEqual(captive["execution"] as? String, "error")
        XCTAssertNil(captive["status"])
        XCTAssertNil(captive["http_status"])
        XCTAssertEqual(captive["duration_ms"] as? Int, 11)
    }

    private let client = AppleClientMetadata(
        operatingSystem: .ios,
        operatingSystemVersion: "26.5",
        deviceFamily: .ipad,
        appVersion: "0.1.0"
    )

    private let report = NativeDiagnosticReport(
        reportID: UUID(uuidString: "8B44FBC6-2692-42D6-A3E2-C0F444DBCAF8")!,
        generatedAt: Date(timeIntervalSince1970: 1_786_435_200),
        durationMilliseconds: 412,
        path: NetworkPathSnapshot(
            status: .satisfied,
            interface: .wifi,
            interfaceNames: ["en0"],
            supportsIPv4: true,
            supportsIPv6: false,
            supportsDNS: true,
            isExpensive: false,
            isConstrained: false
        ),
        ipv4: FamilyDiagnostic(
            family: .ipv4,
            status: .success,
            attempts: 3,
            failures: 0,
            latency: LatencyStatistics(samples: [8, 9, 10]),
            context: EdgeContext(
                ipAddress: "198.51.100.42",
                observedFamily: .ipv4,
                asn: 64_500,
                organization: "Example Network",
                pointOfPresence: "CDG",
                httpProtocol: "HTTP/2",
                tlsVersion: "TLSv1.3",
                routedPrefix: "198.51.100.0/24",
                asnSource: "Team Cymru DNS",
                organizationSource: "RIPE Database"
            ),
            message: "Cible IPv4 accessible"
        ),
        ipv6: FamilyDiagnostic(
            family: .ipv6,
            status: .unavailable,
            attempts: 0,
            failures: 0,
            latency: nil,
            context: nil,
            message: "IPv6 indisponible sur ce réseau"
        ),
        webSocket: WebSocketDiagnostic(
            execution: .completed,
            roundTripMilliseconds: 24
        ),
        applicationDNS: ApplicationDNSDiagnostic(
            execution: .completed,
            hostname: "diagnostic.example",
            resolvedAddresses: ["198.51.100.42", "2001:db8::42"],
            durationMilliseconds: 8
        ),
        captivePortal: CaptivePortalDiagnostic(
            execution: .completed,
            status: .notDetected,
            httpStatusCode: 204,
            durationMilliseconds: 11
        ),
        networkPerformance: NetworkPerformanceDiagnostic(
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
    )

    private static func response(url: URL, status: Int) -> HTTPURLResponse {
        HTTPURLResponse(
            url: url,
            statusCode: status,
            httpVersion: "HTTP/2",
            headerFields: ["content-type": "application/json; charset=utf-8"]
        )!
    }

    private func performancePayload(
        report: NativeDiagnosticReport
    ) throws -> [String: Any] {
        let data = try JSONEncoder().encode(AppleDiagnosticPayload(
            report: report,
            client: client
        ))
        let object = try XCTUnwrap(
            JSONSerialization.jsonObject(with: data) as? [String: Any]
        )
        let internet = try XCTUnwrap(object["internet"] as? [String: Any])
        return try XCTUnwrap(internet["performance"] as? [String: Any])
    }
}

private actor RequestRecorder {
    private(set) var requests: [URLRequest] = []

    var count: Int { requests.count }
    var lastRequest: URLRequest? { requests.last }

    func record(_ request: URLRequest) {
        requests.append(request)
    }
}

private func XCTAssertThrowsErrorAsync<T>(
    _ expression: () async throws -> T,
    validate: (Error) -> Void,
    file: StaticString = #filePath,
    line: UInt = #line
) async {
    do {
        _ = try await expression()
        XCTFail("Expected an error", file: file, line: line)
    } catch {
        validate(error)
    }
}
