import XCTest
@testable import NetworkCheckKit

final class DiagnosticModelsTests: XCTestCase {
    func testLatencyStatisticsUseMedianAndSuccessiveJitter() throws {
        let statistics = try XCTUnwrap(LatencyStatistics(samples: [20, 10, 14, 16]))

        XCTAssertEqual(statistics.minimumMilliseconds, 10)
        XCTAssertEqual(statistics.medianMilliseconds, 15)
        XCTAssertEqual(statistics.maximumMilliseconds, 20)
        XCTAssertEqual(statistics.jitterMilliseconds, 16.0 / 3.0, accuracy: 0.000_001)
    }

    func testUnavailableIPv6DoesNotDegradeAWorkingIPv4Connection() {
        let report = NativeDiagnosticReport(
            durationMilliseconds: 10,
            path: .unavailable,
            ipv4: family(.ipv4, status: .success),
            ipv6: family(.ipv6, status: .unavailable)
        )

        XCTAssertEqual(report.verdict, .healthy)
    }

    func testAProbeFailureDegradesButDoesNotHideWorkingInternet() {
        let report = NativeDiagnosticReport(
            durationMilliseconds: 10,
            path: .unavailable,
            ipv4: family(.ipv4, status: .success),
            ipv6: family(.ipv6, status: .failed)
        )

        XCTAssertEqual(report.verdict, .degraded)
    }

    func testDNSResultCanonicalizesAndBoundsUntrustedValues() {
        let addresses = (0..<20).map { "198.51.100.\($0 + 1)" }
            + ["2001:0DB8:0:0:0:0:0:42", "198.51.100.1", "not-an-ip"]
        let result = ApplicationDNSDiagnostic(
            execution: .completed,
            hostname: "Diagnostic.Example",
            resolvedAddresses: addresses,
            durationMilliseconds: 12
        )

        XCTAssertEqual(result.execution, .completed)
        XCTAssertEqual(result.hostname, "diagnostic.example")
        XCTAssertEqual(result.resolvedAddresses.count, 16)
        XCTAssertEqual(Set(result.resolvedAddresses).count, 16)
        XCTAssertFalse(result.resolvedAddresses.contains("not-an-ip"))
    }

    func testInvalidCompletedInformationalResultsBecomeErrorsWithoutChangingVerdict() {
        let report = NativeDiagnosticReport(
            durationMilliseconds: 10,
            path: .unavailable,
            ipv4: family(.ipv4, status: .success),
            ipv6: family(.ipv6, status: .unavailable),
            applicationDNS: ApplicationDNSDiagnostic(
                execution: .completed,
                hostname: "bad host",
                resolvedAddresses: ["attacker.example"],
                durationMilliseconds: .infinity
            ),
            captivePortal: CaptivePortalDiagnostic(
                execution: .completed,
                status: .detected,
                httpStatusCode: 204,
                durationMilliseconds: 4
            )
        )

        XCTAssertEqual(report.applicationDNS.execution, .error)
        XCTAssertEqual(report.captivePortal.execution, .error)
        XCTAssertEqual(report.captivePortal.status, .unknown)
        XCTAssertEqual(report.verdict, .healthy)
    }

    func testPairedCaptiveProbeRequiresAConsistentHTTPSControl() {
        let healthy = CaptivePortalDiagnostic(
            execution: .completed,
            status: .notDetected,
            httpStatusCode: 204,
            durationMilliseconds: 4,
            httpsExecution: .completed,
            httpsStatusCode: 204,
            httpsDurationMilliseconds: 6
        )
        let contradictory = CaptivePortalDiagnostic(
            execution: .completed,
            status: .notDetected,
            httpStatusCode: 204,
            durationMilliseconds: 4,
            httpsExecution: .completed,
            httpsStatusCode: 404,
            httpsDurationMilliseconds: 6
        )

        XCTAssertEqual(healthy.execution, .completed)
        XCTAssertEqual(healthy.httpsStatusCode, 204)
        XCTAssertEqual(contradictory.execution, .error)
        XCTAssertEqual(contradictory.status, .unknown)
    }

    func testPathMetadataIsBoundedAndLegacyReportsRemainDecodable() throws {
        let snapshot = NetworkPathSnapshot(
            status: .unsatisfied,
            interface: .wifi,
            supportsIPv4: true,
            supportsIPv6: true,
            supportsDNS: false,
            isExpensive: false,
            isConstrained: true,
            gatewayEndpoints: [
                "192.168.1.1",
                "192.168.1.1",
                "fe80::1%en0",
                "bad gateway",
                "attacker.example\nignored",
            ] + (2...12).map { "192.168.1.\($0)" },
            unsatisfiedReason: .wifiDenied,
            linkQuality: .minimal,
            isUltraConstrained: false
        )

        XCTAssertEqual(snapshot.gatewayEndpoints?.count, 8)
        XCTAssertTrue(snapshot.gatewayEndpoints?.contains("192.168.1.1") == true)
        XCTAssertTrue(snapshot.gatewayEndpoints?.contains("fe80::1%en0") == true)
        XCTAssertFalse(snapshot.gatewayEndpoints?.contains("bad gateway") == true)
        XCTAssertEqual(snapshot.unsatisfiedReason, .wifiDenied)
        XCTAssertEqual(snapshot.linkQuality, .minimal)

        let legacyJSON = Data(#"""
        {
          "status":"satisfied",
          "interface":"wifi",
          "interfaceNames":["en0"],
          "supportsIPv4":true,
          "supportsIPv6":false,
          "supportsDNS":true,
          "isExpensive":false,
          "isConstrained":false
        }
        """#.utf8)
        let legacy = try JSONDecoder().decode(NetworkPathSnapshot.self, from: legacyJSON)

        XCTAssertNil(legacy.gatewayEndpoints)
        XCTAssertNil(legacy.unsatisfiedReason)
        XCTAssertNil(legacy.linkQuality)
        XCTAssertNil(legacy.isUltraConstrained)
    }

    private func family(_ family: AddressFamily, status: ProbeStatus) -> FamilyDiagnostic {
        FamilyDiagnostic(
            family: family,
            status: status,
            attempts: 0,
            failures: 0,
            latency: nil,
            context: nil,
            message: "test"
        )
    }
}
