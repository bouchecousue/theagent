import Foundation
import XCTest
@testable import TheAgent

final class EnglishJSONExportTests: XCTestCase {
    private let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    private var file: URL { directory.appending(path: "history.json") }

    override func tearDownWithError() throws {
        if FileManager.default.fileExists(atPath: directory.path) {
            try FileManager.default.removeItem(at: directory)
        }
    }

    // Seed the on-disk format directly so future changes to collection cannot
    // silently turn this into a test of English-only input.
    private func saveFrenchHistory() throws -> LocalArchive {
        let now = Date(timeIntervalSince1970: floor(Date().timeIntervalSince1970))
        let then = now.addingTimeInterval(-7 * 86_400)
        let neighbor = NetworkNeighborObservation(
            id: "fixture-switch", discoveryProtocol: .lldp, systemName: "Réseau local", chassisID: "test-chassis",
            portID: "port-3", platform: "Équipement de test", managementAddress: "192.0.2.3",
            sourceMAC: "02:00:00:00:00:03", vendor: "Passerelle", capturedAt: then
        )
        let network = NetworkIdentityObservation(
            id: "fixture-network", displayName: "Passerelle", connectionKind: "Wi‑Fi", interfaceName: "en0",
            localMAC: nil, wifiSSID: "Passerelle", wifiBSSID: "02:00:00:00:00:04", wifiVendor: "Réseau local",
            gatewayAddress: "192.0.2.1", gatewayMAC: nil, gatewayVendor: "Passerelle",
            neighbors: [neighbor], observedAt: then
        )
        let ipv4 = InternetFamilyObservation(
            state: .measured, publicAddress: "198.51.100.15", latencyMilliseconds: 37.5,
            asn: 64496, operatorName: "Réseau local", routedPrefix: "198.51.100.0/24", detail: "Cible IPv4 accessible"
        )
        let ipv6 = InternetFamilyObservation(
            state: .failed, publicAddress: nil, latencyMilliseconds: nil, asn: nil,
            operatorName: nil, routedPrefix: nil, detail: "Délai HTTPS dépassé"
        )
        let sample = NetworkSnapshot(
            capturedAt: then, pathStatus: "satisfied",
            interface: InterfaceObservation(name: "en0", kind: "Wi‑Fi", ipv4Addresses: ["192.0.2.25"],
                ipv6Addresses: [], receivedBytes: 123, transmittedBytes: 456, vpnDetected: false),
            wifi: WiFiObservation(ssid: "Passerelle", rssi: -58, noise: -92,
                                  transmitRateMbps: 300, channel: 44, band: "Bande inconnue"),
            networkIdentity: network, gatewayAddress: "192.0.2.1",
            gateway: ProbeObservation(state: .measured, latencyMilliseconds: 2.5, detail: "Réponses ICMP partielles",
                ping: PingStatistics(sent: 3, received: 2, jitterMilliseconds: 0.25)),
            dns: .failed("Délai DNS dépassé"), internet: .measured(37.5, detail: "HTTPS IPv4"),
            publicInternet: PublicInternetObservation(ipv4: ipv4, ipv6: ipv6),
            proxyEnabled: false, constrained: false, expensive: false, thermalState: "critical"
        )
        let finding = DiagnosticFinding(
            title: "Résolution DNS probablement responsable",
            explanation: "La destination HTTPS répond, tandis que la résolution de nom échoue ou devient anormalement lente.",
            confidence: 84, severity: .warning, evidence: [
                DiagnosticEvidence(label: "DNS", value: "Échec", interpretation: "Délai DNS dépassé"),
                DiagnosticEvidence(label: "Passerelle", value: "2,5 ms", interpretation: "Médiane récente : 3 ms")
            ],
            nextAction: "Testez un autre résolveur DNS ou désactivez temporairement le VPN/proxy, sans modifier la configuration si elle est gérée par votre entreprise."
        )
        // Old assessments lack per-component deductions and path metadata.
        let component = ComponentHealth(id: "gateway", title: "Réseau local", score: 60,
                                        level: .degraded, summary: "Réponses ICMP partielles")
        let incident = IncidentRecord(id: UUID(), startedAt: then, endedAt: then.addingTimeInterval(60),
            snapshotIDs: [sample.id], finalAssessment: HealthAssessment(
                score: 63, level: .degraded, components: [component], finding: finding))
        let separate = NetworkSnapshot(
            capturedAt: now, pathStatus: "satisfied",
            interface: InterfaceObservation(name: "en1", kind: "Cellulaire", ipv4Addresses: [],
                ipv6Addresses: [], receivedBytes: nil, transmittedBytes: nil, vpnDetected: false),
            wifi: nil, gatewayAddress: nil, gateway: .unavailable("Passerelle non déterminée"),
            dns: .measured(6, detail: "resolver.example"), internet: .failed("Connexion HTTPS IPv4 impossible"),
            proxyEnabled: false, constrained: false, expensive: true, thermalState: "nominal"
        )
        let archive = LocalArchive(snapshots: [sample, separate], incidents: [incident])
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try encoder.encode(archive).write(to: file)
        return archive
    }

    private func decode<T: Decodable>(_ type: T.Type, data: Data, keys: Set<String>) throws -> T {
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertTrue(keys.isSubset(of: json.keys))
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try decoder.decode(type, from: data)
    }

    private func checkEnglish(_ incident: IncidentRecord, sample: NetworkSnapshot, original: LocalArchive) throws {
        let saved = try XCTUnwrap(original.incidents.first)
        XCTAssertEqual(incident.id, saved.id)
        XCTAssertEqual(incident.snapshotIDs, [sample.id])
        XCTAssertEqual(sample.id, original.snapshots.first?.id)
        XCTAssertEqual(sample.capturedAt, original.snapshots.first?.capturedAt)
        XCTAssertEqual(sample.pathStatus, "satisfied")
        XCTAssertEqual(sample.thermalState, "critical")
        XCTAssertEqual(sample.gateway.detail, "Partial ICMP replies")
        XCTAssertEqual(sample.gateway.ping, original.snapshots.first?.gateway.ping)
        XCTAssertEqual(sample.dns.state, .failed)
        XCTAssertEqual(sample.dns.detail, "DNS timed out")
        XCTAssertEqual(sample.publicInternet?.ipv6.detail, "HTTPS timed out")
        XCTAssertEqual(sample.wifi?.band, "Unknown Band")
        XCTAssertEqual(sample.wifi?.ssid, "Passerelle")
        XCTAssertEqual(sample.networkIdentity?.displayName, "Passerelle")
        XCTAssertEqual(sample.networkIdentity?.wifiSSID, "Passerelle")
        XCTAssertEqual(sample.networkIdentity?.wifiVendor, "Réseau local")
        XCTAssertEqual(sample.networkIdentity?.neighbors, original.snapshots.first?.networkIdentity?.neighbors)
        XCTAssertEqual(sample.publicInternet?.ipv4.operatorName, "Réseau local")
        XCTAssertEqual(sample.publicInternet?.ipv4.detail, "IPv4 target reachable")
        XCTAssertEqual(sample.publicInternet?.ipv4.publicAddress, "198.51.100.15")
        XCTAssertEqual(sample.publicInternet?.ipv4.asn, 64496)

        let assessment = try XCTUnwrap(incident.finalAssessment)
        XCTAssertEqual(assessment.score, 63)
        XCTAssertEqual(assessment.level, .degraded)
        XCTAssertEqual(assessment.components.first?.id, "gateway")
        XCTAssertEqual(assessment.components.first?.title, "Local Network")
        XCTAssertEqual(assessment.components.first?.summary, "Partial ICMP replies")
        XCTAssertNil(assessment.components.first?.deduction)
        let finding = assessment.finding
        XCTAssertEqual(finding.title, "DNS Resolution Is the Likely Cause")
        XCTAssertTrue(finding.explanation.contains("The HTTPS destination"))
        XCTAssertTrue(finding.nextAction.contains("another DNS resolver"))
        XCTAssertEqual(finding.evidence.first?.id, saved.finalAssessment?.finding.evidence.first?.id)
        XCTAssertEqual(finding.evidence.first?.value, "Failed")
        XCTAssertEqual(finding.evidence.first?.interpretation, "DNS timed out")
        XCTAssertEqual(finding.evidence.last?.label, "Gateway")
        XCTAssertEqual(finding.evidence.last?.value, "2.5 ms")
        XCTAssertEqual(finding.evidence.last?.interpretation, "Recent median: 3 ms")
    }

    func testIncidentJSONTranslatesOldMeasurementsAndPreservesNetworkNames() async throws {
        let original = try saveFrenchHistory()
        let id = try XCTUnwrap(original.incidents.first?.id)
        let data = try await LocalHistoryStore(directory: directory).exportData(incidentID: id)
        let payload = try decode(IncidentDiagnosticExport.self, data: data,
                                 keys: ["generatedAt", "product", "incident", "measurements"])
        XCTAssertEqual(payload.measurements.count, 1)
        try checkEnglish(payload.incident, sample: XCTUnwrap(payload.measurements.first), original: original)
    }

    func testFullJSONTranslatesPrivacyLimitsAndMeasurementsOutsideIncidents() async throws {
        let original = try saveFrenchHistory()
        let data = try await LocalHistoryStore(directory: directory).exportData()
        let payload = try decode(DiagnosticExport.self, data: data,
            keys: ["generatedAt", "product", "privacy", "probeEndpoints", "coverageLimits", "archive"])
        XCTAssertTrue(payload.privacy.contains("History is stored only on this Mac"))
        XCTAssertEqual(payload.coverageLimits.count, 4)
        for phrase in ["tests performed", "tested separately", "passive listening", "does not guarantee"] {
            XCTAssertTrue(payload.coverageLimits.contains { $0.contains(phrase) }, phrase)
        }
        let archive = payload.archive
        XCTAssertEqual(archive.snapshots.map(\.id), original.snapshots.map(\.id))
        try checkEnglish(XCTUnwrap(archive.incidents.first), sample: XCTUnwrap(archive.snapshots.first), original: original)
        let other = try XCTUnwrap(archive.snapshots.last)
        XCTAssertEqual(other.interface.kind, "Cellular")
        XCTAssertEqual(other.gateway.detail, "Gateway could not be determined")
        XCTAssertEqual(other.dns.detail, "resolver.example")
        XCTAssertEqual(other.internet.detail, "Unable to Connect over IPv4 HTTPS")
    }

    func testLegacyGatewayDetailsAndGeneratedNetworkNames() throws {
        let network = NetworkIdentityObservation(
            id: "fixture", displayName: "Réseau Cellulaire · 192.0.2.0/24", connectionKind: "Cellulaire",
            interfaceName: "en1", localMAC: nil, wifiSSID: nil, wifiBSSID: nil, wifiVendor: nil,
            gatewayAddress: "192.0.2.1", gatewayMAC: nil, gatewayVendor: nil, neighbors: [], observedAt: Date()
        )
        let sample = NetworkSnapshot(
            pathStatus: "satisfied",
            interface: InterfaceObservation(name: "en1", kind: "Cellulaire", ipv4Addresses: [], ipv6Addresses: [],
                                            receivedBytes: UInt64.max, transmittedBytes: nil, vpnDetected: false),
            wifi: nil, networkIdentity: network, gatewayAddress: "192.0.2.1",
            gateway: .measured(2.5, detail: "ICMP vers 192.0.2.1"),
            dns: .measured(3, detail: "Passerelle"), internet: .measured(48),
            proxyEnabled: false, constrained: false, expensive: true, thermalState: "critical"
        )
        let english = try EnglishJSONExport()
        let result = english.snapshot(sample)
        XCTAssertEqual(result.gateway.detail, "ICMP to 192.0.2.1")
        XCTAssertEqual(result.dns.detail, "Passerelle")
        XCTAssertEqual(result.networkIdentity?.displayName, "Cellular Network · 192.0.2.0/24")
        XCTAssertEqual(result.networkIdentity?.connectionKind, "Cellular")
        XCTAssertEqual(result.interface.receivedBytes, UInt64.max)
        XCTAssertEqual(english.strings.diagnostic("Baseline locale : 25 ms"), "Local baseline: 25 ms")
        XCTAssertEqual(english.strings.diagnostic("1/3 sondes"), "1/3 probes")
        XCTAssertEqual(english.strings.text("IPv6 indisponible sur ce réseau"), "IPv6 unavailable on this network")
        XCTAssertEqual(english.strings.text("2,4 GHz"), "2.4 GHz")
    }

    func testRepeatedExportsDoNotRewriteTheArchiveInMemoryOrOnDisk() async throws {
        let original = try saveFrenchHistory()
        let bytes = try Data(contentsOf: file)
        let id = try XCTUnwrap(original.incidents.first?.id)
        let store = LocalHistoryStore(directory: directory)
        let loaded = try await store.load()
        XCTAssertEqual(loaded, original)
        for _ in 0..<2 {
            _ = try await store.exportData(incidentID: id)
            let afterIncident = try await store.load()
            XCTAssertEqual(afterIncident, original)
            _ = try await store.exportData()
            let afterFull = try await store.load()
            XCTAssertEqual(afterFull, original)
            XCTAssertEqual(try Data(contentsOf: file), bytes)
        }
        let reloaded = try await LocalHistoryStore(directory: directory).load()
        XCTAssertEqual(reloaded, original)
    }
}
