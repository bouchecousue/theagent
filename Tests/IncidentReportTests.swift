import Foundation
import XCTest
@testable import TheAgent

final class IncidentReportTests: XCTestCase {
    private let start = Date(timeIntervalSince1970: 1_800_000_000)
    private let secret = "PRIVATE-NAME"
    private let ip = "192.0.2.173"
    private let mac = "01:23:45:67:89:ab"
    private var english: Bool { Bundle.main.preferredLocalizations.first == "en" }

    private func sample(_ offset: Double, gateway: ProbeObservation = .measured(2),
                        dns: ProbeObservation = .measured(12), https: ProbeObservation = .measured(35),
                        rssi: Int = -50) -> NetworkSnapshot {
        NetworkSnapshot(
            capturedAt: start.addingTimeInterval(offset), pathStatus: secret,
            interface: InterfaceObservation(name: secret, kind: "Wi-Fi", hardwareAddress: mac,
                ipv4Addresses: [ip], ipv6Addresses: [], receivedBytes: nil, transmittedBytes: nil, vpnDetected: false),
            wifi: WiFiObservation(ssid: secret, bssid: mac, rssi: rssi, noise: -95,
                                  transmitRateMbps: nil, channel: nil, band: secret),
            gatewayAddress: ip, gateway: gateway, dns: dns, internet: https, proxyEnabled: false,
            constrained: false, expensive: false, thermalState: secret
        )
    }

    private func incident(_ samples: [NetworkSnapshot], level: HealthLevel = .excellent) -> IncidentRecord {
        let finding = DiagnosticFinding(title: secret, explanation: ip, confidence: nil, severity: .information,
            evidence: [DiagnosticEvidence(label: secret, value: mac, interpretation: ip)], nextAction: secret)
        return IncidentRecord(id: UUID(), startedAt: start, endedAt: start.addingTimeInterval(60),
                              snapshotIDs: samples.map(\.id), finalAssessment: HealthAssessment(
                                score: 100, level: level, components: [], finding: finding))
    }

    func testReportFiltersIdentifiersAndNeverCopiesPrivateText() {
        let own = sample(10, gateway: .measured(17, detail: secret), dns: .failed(ip), https: .unavailable(mac))
        let unrelated = sample(20, dns: .measured(9696))
        let after = sample(120, gateway: .measured(8787))
        let record = incident([own, after, own])
        let report = IncidentReport.text(incident: record, measurements: [unrelated, after, own, own])
        XCTAssertEqual(report, IncidentReport.text(incident: record, measurements: [own]))
        for token in [secret, ip, mac, own.id.uuidString, record.id.uuidString, "9696", "8787"] {
            XCTAssertFalse(report.contains(token), token)
        }
        XCTAssertTrue(report.contains("17 ms"))
        XCTAssertTrue(report.contains(english ? "1 measurement" : "1 mesure"))
        XCTAssertTrue(report.contains(english ? "1 failure" : "1 échec"))
        XCTAssertTrue(report.contains(english ? "1 reading without a result" : "1 mesure sans résultat"))
    }

    func testTemporaryIssuesRemainVisibleAfterRecovery() throws {
        let partial = ProbeObservation(state: .measured, latencyMilliseconds: 120, detail: secret,
                                       ping: PingStatistics(sent: 3, received: 2, jitterMilliseconds: 4))
        let before = sample(-120, gateway: partial, rssi: -84)
        let during = sample(0, dns: .failed(secret), https: .measured(850))
        let last = sample(60)
        let samples = [last, before, during]
        let report = IncidentReport.text(incident: incident(samples), measurements: samples)
        let pre = try XCTUnwrap(report.range(of: english ? "Before the report" : "Avant le signalement"))
        let capture = try XCTUnwrap(report.range(of: english ? "During capture" : "Pendant la capture"))
        XCTAssertTrue(report[..<pre.lowerBound].contains("100/100"))
        XCTAssertTrue(report[..<pre.lowerBound].contains(english ? "Earlier issues" : "Écarts antérieurs"))
        XCTAssertTrue(report[..<pre.lowerBound].contains("DNS 12 ms"))
        XCTAssertTrue(report[pre.upperBound..<capture.lowerBound].contains("120 ms"))
        XCTAssertTrue(report[pre.upperBound..<capture.lowerBound].contains("-84 dBm"))
        XCTAssertTrue(report[pre.upperBound..<capture.lowerBound].contains("1/3"))
        XCTAssertTrue(report[capture.upperBound...].contains("35…850 ms"))
        XCTAssertTrue(report[capture.upperBound...].contains(english ? "1 degraded reading" : "1 mesure dégradée"))
        XCTAssertTrue(report.contains(english ? "3 measurements" : "3 mesures"))
    }

    func testMissingAndUnusableReadingsDoNotSuggestSuccess() {
        let invalid = sample(5, gateway: .measured(.nan), dns: .measured(-2), https: .measured(.infinity))
        var record = incident([invalid], level: .unknown)
        let report = IncidentReport.text(incident: record, measurements: [invalid])
        XCTAssertFalse(report.contains("100/100"))
        XCTAssertFalse(report.contains(" ms"))
        XCTAssertTrue(report.contains(english ? "inconclusive" : "non concluant"))
        record.endedAt = nil
        let active = IncidentReport.text(incident: record, measurements: [])
        XCTAssertTrue(active.contains(english ? "in progress" : "en cours"))
        XCTAssertFalse(active.contains(english ? "Final assessment" : "Bilan à la clôture"))
        XCTAssertFalse(active.contains(english ? "Latest reading" : "Dernier relevé"))
    }

    func testReportTranslationsMatch() throws {
        func catalog(_ language: String) throws -> [String: String] {
            let url = try XCTUnwrap(Bundle.main.resourceURL).appending(path: "\(language).lproj/Report.strings")
            let data = try Data(contentsOf: url)
            return try XCTUnwrap(PropertyListSerialization.propertyList(from: data, format: nil) as? [String: String])
        }
        let french = try catalog("fr")
        let english = try catalog("en")
        XCTAssertEqual(Set(french.keys), Set(english.keys))
        XCTAssertEqual(french["closing"], "Bilan à la clôture")
        XCTAssertEqual(english["closing"], "Final assessment")
        for table in [french, english] {
            XCTAssertTrue(table.values.allSatisfy { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty })
        }
    }
}
