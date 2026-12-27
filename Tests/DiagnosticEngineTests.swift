import XCTest
@testable import TheAgent

final class DiagnosticEngineTests: XCTestCase {
    private let engine = LocalDiagnosticEngine()

    func testHealthyResultKeepsBoundedWordingAndNoSyntheticConfidence() {
        let assessment = engine.assess(current: snapshot(), history: [])

        XCTAssertEqual(assessment.finding.title, "Aucune anomalie détectée par les tests réalisés")
        XCTAssertNil(assessment.finding.confidence)
        XCTAssertGreaterThanOrEqual(assessment.score, 90)
    }

    func testWeakSignalAloneDoesNotClaimWiFiCause() {
        let current = snapshot(
            wifi: WiFiObservation(ssid: "Test", rssi: -82, noise: -95, transmitRateMbps: 72, channel: 44, band: "5 GHz"),
            gateway: .measured(3)
        )

        let assessment = engine.assess(current: current, history: [])

        XCTAssertNotEqual(assessment.finding.title, "Liaison Wi‑Fi probablement responsable")
    }

    func testWeakSignalAndBadLocalLatencyCorrelateToWiFi() {
        let current = snapshot(
            wifi: WiFiObservation(ssid: "Test", rssi: -82, noise: -95, transmitRateMbps: 72, channel: 44, band: "5 GHz"),
            gateway: .measured(48)
        )

        let assessment = engine.assess(current: current, history: [])

        XCTAssertEqual(assessment.finding.title, "Liaison Wi‑Fi probablement responsable")
        XCTAssertEqual(assessment.finding.confidence, 88)
        XCTAssertTrue(assessment.finding.evidence.contains { $0.label == "Signal Wi‑Fi" })
    }

    func testHealthyGatewayAndFailedHTTPSPointToWAN() {
        let current = snapshot(gateway: .measured(2), internet: .failed("timeout"))

        let assessment = engine.assess(current: current, history: [])

        XCTAssertEqual(assessment.finding.title, "Sortie Internet ou WAN probablement responsable")
        XCTAssertEqual(assessment.finding.confidence, 89)
    }

    func testFailedDNSAndWorkingHTTPSPointToDNS() {
        let current = snapshot(dns: .failed("timeout"), internet: .measured(40))

        let assessment = engine.assess(current: current, history: [])

        XCTAssertEqual(assessment.finding.title, "Résolution DNS probablement responsable")
    }

    func testWiFiScoreUsesSignalNoiseAndPhysicalRate() {
        let wifi = WiFiObservation(
            ssid: "Test",
            rssi: -55,
            noise: -92,
            transmitRateMbps: 866,
            channel: 44,
            band: "5 GHz"
        )

        let score = WiFiScoreBreakdown.calculate(wifi)

        XCTAssertEqual(score?.signalScore, 86)
        XCTAssertEqual(score?.signalToNoiseScore, 90)
        XCTAssertEqual(score?.physicalRateScore, 92)
        XCTAssertEqual(score?.score, 89)
        XCTAssertEqual(score?.level, .excellent)
    }

    func testWiFiScoreRenormalizesMissingPhysicalRate() {
        let wifi = WiFiObservation(
            ssid: "Test",
            rssi: -60,
            noise: -90,
            transmitRateMbps: nil,
            channel: 44,
            band: "5 GHz"
        )

        let score = WiFiScoreBreakdown.calculate(wifi)

        XCTAssertNil(score?.physicalRateScore)
        XCTAssertEqual(score?.score, 69)
        XCTAssertEqual(score?.level, .good)
    }

    private func snapshot(
        wifi: WiFiObservation? = WiFiObservation(ssid: "Test", rssi: -55, noise: -92, transmitRateMbps: 866, channel: 44, band: "5 GHz"),
        gateway: ProbeObservation = .measured(2),
        dns: ProbeObservation = .measured(18),
        internet: ProbeObservation = .measured(35)
    ) -> NetworkSnapshot {
        NetworkSnapshot(
            pathStatus: "satisfied",
            interface: InterfaceObservation(name: "en0", kind: "Wi‑Fi", ipv4Addresses: ["192.0.2.10"], ipv6Addresses: [], receivedBytes: 100, transmittedBytes: 50, vpnDetected: false),
            wifi: wifi,
            gatewayAddress: "192.0.2.1",
            gateway: gateway,
            dns: dns,
            internet: internet,
            proxyEnabled: false,
            constrained: false,
            expensive: false,
            thermalState: "nominal"
        )
    }
}
