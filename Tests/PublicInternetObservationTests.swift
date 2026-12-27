import Foundation
import NetworkCheckKit
import XCTest
@testable import TheAgent

final class PublicInternetObservationTests: XCTestCase {
    func testFamiliesKeepSeparatePublicAddressesAndOperators() {
        let observation = ProbeCoordinator.publicInternetObservation([
            diagnostic(
                family: .ipv4,
                address: "198.51.100.42",
                asn: 64_500,
                operatorName: "IPv4 Operator"
            ),
            diagnostic(
                family: .ipv6,
                address: "2001:db8::42",
                asn: 64_501,
                operatorName: "IPv6 Operator"
            ),
        ])

        XCTAssertEqual(observation.ipv4.publicAddress, "198.51.100.42")
        XCTAssertEqual(observation.ipv4.operatorSummary, "IPv4 Operator · AS64500")
        XCTAssertEqual(observation.ipv6.publicAddress, "2001:db8::42")
        XCTAssertEqual(observation.ipv6.operatorSummary, "IPv6 Operator · AS64501")
    }

    func testUnavailableIPv6IsInformationalAndDoesNotAffectHealthScore() {
        let publicInternet = ProbeCoordinator.publicInternetObservation([
            diagnostic(
                family: .ipv4,
                address: "198.51.100.42",
                asn: 64_500,
                operatorName: "IPv4 Operator"
            ),
            FamilyDiagnostic(
                family: .ipv6,
                status: .unavailable,
                attempts: 0,
                failures: 0,
                latency: nil,
                context: nil,
                message: "IPv6 unavailable"
            ),
        ])
        let snapshot = NetworkSnapshot(
            pathStatus: "satisfied",
            interface: InterfaceObservation(
                name: "en0",
                kind: "Wi‑Fi",
                hardwareAddress: "00:11:22:33:44:55",
                ipv4Addresses: ["192.0.2.10"],
                ipv6Addresses: [],
                receivedBytes: 100,
                transmittedBytes: 50,
                vpnDetected: false
            ),
            wifi: nil,
            gatewayAddress: "192.0.2.1",
            gateway: .measured(2),
            dns: .measured(10),
            internet: .measured(20),
            publicInternet: publicInternet,
            proxyEnabled: false,
            constrained: false,
            expensive: false,
            thermalState: "nominal"
        )

        XCTAssertEqual(publicInternet.ipv6.state, .notApplicable)
        XCTAssertGreaterThanOrEqual(
            LocalDiagnosticEngine().assess(current: snapshot, history: []).score,
            90
        )
    }

    func testOlderSnapshotWithoutPublicInternetStillDecodes() throws {
        let snapshot = NetworkSnapshot(
            pathStatus: "satisfied",
            interface: InterfaceObservation(
                name: "en0",
                kind: "Ethernet",
                hardwareAddress: "00:11:22:33:44:55",
                ipv4Addresses: ["192.0.2.10"],
                ipv6Addresses: [],
                receivedBytes: nil,
                transmittedBytes: nil,
                vpnDetected: false
            ),
            wifi: nil,
            gatewayAddress: "192.0.2.1",
            gateway: .measured(1),
            dns: .measured(2),
            internet: .measured(3),
            proxyEnabled: false,
            constrained: false,
            expensive: false,
            thermalState: "nominal"
        )
        let encoded = try JSONEncoder().encode(snapshot)
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        object.removeValue(forKey: "publicInternet")
        let legacyData = try JSONSerialization.data(withJSONObject: object)

        let decoded = try JSONDecoder().decode(NetworkSnapshot.self, from: legacyData)

        XCTAssertNil(decoded.publicInternet)
        XCTAssertEqual(decoded.interface.ipv4Addresses, ["192.0.2.10"])
    }

    private func diagnostic(
        family: AddressFamily,
        address: String,
        asn: Int,
        operatorName: String
    ) -> FamilyDiagnostic {
        FamilyDiagnostic(
            family: family,
            status: .success,
            attempts: 1,
            failures: 0,
            latency: LatencyStatistics(samples: [12]),
            context: EdgeContext(
                ipAddress: address,
                observedFamily: family,
                asn: asn,
                organization: operatorName,
                routedPrefix: family == .ipv4 ? "198.51.100.0/24" : "2001:db8::/32"
            ),
            message: "reachable"
        )
    }
}
