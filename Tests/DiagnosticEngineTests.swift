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
            gateway: .measured(58)
        )

        let assessment = engine.assess(current: current, history: [snapshot(gateway: .measured(53), secondsAgo: 30)])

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

    func testGatewayThresholdsAndConfirmedDeductions() {
        let levels: [HealthLevel] = [.excellent, .good, .acceptable, .degraded, .critical]
        for (kind, limits) in [("Wi‑Fi", [10.0, 20, 50, 100]), ("Ethernet", [2.0, 5, 10, 30])] {
            for (index, limit) in limits.enumerated() {
                for (value, band) in [(limit - 0.001, index), (limit, index + 1)] {
                    let before = snapshot(gateway: .measured(value), secondsAgo: 30, kind: kind)
                    let now = snapshot(gateway: .measured(value), kind: kind)
                    let result = engine.assess(current: now, history: [before])
                    XCTAssertEqual(result.components[1].level, levels[band], "\(kind) · \(value)")
                    XCTAssertEqual(result.score, [100, 100, 95, 82, 68][band])
                }
            }
        }
        let hidden = snapshot(wifi: nil, gateway: .measured(19), kind: "Wi-Fi")
        XCTAssertEqual(engine.assess(current: hidden, history: []).score, 100)
    }

    func testNoDoubleDeductionForWeakRadioAndGateway() {
        let weak = WiFiObservation(ssid: "Test", rssi: -82, noise: -95, transmitRateMbps: 72, channel: 44, band: "5 GHz")
        for ms in [31.0, 48, 102] {
            let one = engine.assess(current: snapshot(wifi: weak, gateway: .measured(ms)), history: [])
            XCTAssertNotEqual(one.finding.title, "Liaison Wi‑Fi probablement responsable")
            XCTAssertEqual(one.score, 68)
            XCTAssertEqual(one.components[1].deduction, 0)
        }
        let recent = snapshot(wifi: weak, gateway: .measured(120), secondsAgo: 30)
        let both = engine.assess(current: snapshot(wifi: weak, gateway: .measured(110)), history: [recent])
        XCTAssertEqual(both.score, 68)
        XCTAssertEqual(both.components.compactMap(\.deduction).reduce(0, +), 32)
        XCTAssertEqual(both.finding.title, "Liaison Wi‑Fi probablement responsable")
    }

    func testThreeObservationWindowRequiresSameSymptomAndCurrentImpairment() {
        let bad = snapshot(gateway: .measured(108))
        let earlier = snapshot(gateway: .measured(111), secondsAgo: 62)
        let normal = snapshot(secondsAgo: 31)
        let isolated = engine.assess(current: bad, history: [normal])
        XCTAssertEqual(isolated.score, 95)
        XCTAssertEqual(isolated.components[1].awaitingConfirmation, true)
        XCTAssertEqual(isolated.finding.title, "Variation à confirmer")
        let repeated = engine.assess(current: bad, history: [earlier, normal])
        XCTAssertEqual(repeated.score, 68)
        XCTAssertEqual(repeated.finding.title, "Ralentissement détecté, cause indéterminée")
        XCTAssertEqual(engine.assess(current: snapshot(), history: [earlier, bad]).score, 100)
        XCTAssertEqual(engine.assess(current: bad, history: [earlier, normal, normal]).score, 95)
        XCTAssertEqual(engine.assess(current: bad, history: [snapshot(dns: .measured(1600))]).score, 95)
    }

    func testLossAndJitterNeedIndependentConfirmation() {
        func probe(_ ms: Double, _ replies: Int, _ jitter: Double?) -> ProbeObservation {
            ProbeObservation(state: .measured, latencyMilliseconds: ms, detail: nil,
                             ping: PingStatistics(sent: 3, received: replies, jitterMilliseconds: jitter))
        }
        for (p, penalty) in [(probe(7, 2, 1), 18), (probe(5, 1, nil), 32),
                             (probe(18, 3, 15), 18), (probe(35, 3, 30), 32)] {
            let first = snapshot(gateway: p, secondsAgo: 30)
            let current = snapshot(gateway: p)
            XCTAssertEqual(engine.assess(current: current, history: []).score, 95)
            let repeated = engine.assess(current: current, history: [first])
            XCTAssertEqual(repeated.score, 100 - penalty)
            XCTAssertTrue(repeated.finding.evidence.contains { ["Gigue", "Réponses ICMP"].contains($0.label) })
        }
        let slow = snapshot(gateway: .measured(53), secondsAgo: 30)
        let combined = snapshot(gateway: probe(52, 1, nil))
        XCTAssertEqual(engine.assess(current: combined, history: [slow]).score, 82)
        let jitter = snapshot(gateway: probe(18, 3, 15), secondsAgo: 30)
        let loss = snapshot(gateway: probe(8, 2, 0))
        XCTAssertEqual(engine.assess(current: loss, history: [jitter]).score, 95)
    }

    func testPreviousContradictionAndSustainedSlowness() {
        let current = snapshot(gateway: .measured(21.142), dns: .measured(3.536), internet: .measured(616.626))
        let one = engine.assess(current: current, history: [])
        XCTAssertEqual(one.score, 90)
        XCTAssertEqual(one.finding.title, "Variation à confirmer")
        let past = snapshot(gateway: .measured(21), internet: .measured(620), secondsAgo: 30)
        let repeated = engine.assess(current: current, history: [past])
        XCTAssertEqual(repeated.score, 63)
        XCTAssertEqual(repeated.finding.title, "Ralentissement détecté, cause indéterminée")
        XCTAssertNil(repeated.finding.confidence)
    }

    func testWiFiLearnsAReferenceWithoutNormalizingAnOutage() {
        let history = (1...10).reversed().map { snapshot(gateway: .measured(11), secondsAgo: Double($0 * 30)) }
        let now = snapshot(gateway: .measured(29))
        let learned = engine.assess(current: now, history: history)
        XCTAssertEqual(learned.gatewayReferenceMilliseconds, 11)
        XCTAssertEqual(learned.finding.title, "Passerelle plus lente que d’habitude")
        XCTAssertNil(engine.assess(current: now, history: Array(history.dropFirst())).gatewayReferenceMilliseconds)
        let slow = (1...12).reversed().map { snapshot(gateway: .measured(110), secondsAgo: Double($0 * 30)) }
        XCTAssertEqual(engine.assess(current: snapshot(gateway: .measured(110)), history: slow).score, 68)
    }

    func testInconclusiveReadingsAndImmediateFailures() {
        let unknown = snapshot(gateway: .measured(.nan), dns: .measured(-1))
        let result = engine.assess(current: unknown, history: [])
        XCTAssertEqual(result.level, .unknown)
        XCTAssertEqual(result.finding.evidence.first?.value, "1/3 sondes")
        let offline = snapshot(gateway: .failed("ping"), dns: .failed("DNS"), internet: .failed("HTTPS"), path: "unsatisfied")
        XCTAssertEqual(engine.assess(current: offline, history: []).score, 0)
        let filtered = engine.assess(current: snapshot(gateway: .failed("ICMP")), history: [])
        XCTAssertEqual(filtered.score, 68)
        XCTAssertEqual(filtered.finding.title, "La passerelle ne répond pas au ping")
        let both = engine.assess(current: snapshot(dns: .failed("DNS"), internet: .failed("HTTPS")), history: [])
        XCTAssertEqual(both.finding.title, "Échec de sonde, cause indéterminée")
        XCTAssertEqual(both.level, .critical)
    }

    func testHealthyMessageNeverAccompaniesImpairedProbesOrGlobalScore() {
        let probes: [ProbeObservation] = [.measured(1), .measured(35), .measured(170), .measured(420),
                                           .measured(1_200), .failed("timeout"), .unavailable("missing")]
        for gateway in probes {
            for dns in probes {
                for internet in probes {
                    let now = snapshot(gateway: gateway, dns: dns, internet: internet)
                    let past = snapshot(gateway: gateway, dns: dns, internet: internet, secondsAgo: 30)
                    for history in [[], [past]] {
                        let rating = engine.assess(current: now, history: history)
                        if rating.finding.title.hasPrefix("Aucune anomalie") {
                            XCTAssertFalse(rating.components.contains { $0.level.isImpaired })
                            XCTAssertGreaterThanOrEqual(rating.score, 75)
                            XCTAssertNotEqual(rating.level, .unknown)
                        }
                    }
                }
            }
        }
    }

    func testLegacyAssessmentAndPingRoundTrip() throws {
        let ping = PingStatistics(sent: 3, received: 2, jitterMilliseconds: 1.5)
        let probe = ProbeObservation(state: .measured, latencyMilliseconds: 4, detail: nil, ping: ping)
        let data = try JSONEncoder().encode(probe)
        XCTAssertEqual(try JSONDecoder().decode(ProbeObservation.self, from: data), probe)
        let oldProbe = Data(#"{"state":"measured","latencyMilliseconds":14}"#.utf8)
        XCTAssertNil(try JSONDecoder().decode(ProbeObservation.self, from: oldProbe).ping)
        let current = engine.assess(current: snapshot(), history: [])
        let encoded = try JSONEncoder().encode(current)
        var legacy = try XCTUnwrap(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        legacy.removeValue(forKey: "thermalDeduction")
        legacy.removeValue(forKey: "pathDeduction")
        var cards = try XCTUnwrap(legacy["components"] as? [[String: Any]])
        for i in cards.indices { cards[i].removeValue(forKey: "deduction") }
        legacy["components"] = cards
        let old = try JSONDecoder().decode(HealthAssessment.self, from: JSONSerialization.data(withJSONObject: legacy))
        XCTAssertNil(old.components.first?.deduction)
        XCTAssertEqual(old.score, current.score)
    }

    func testLegacyContradictionIsFlaggedWithoutRewritingTheIncident() {
        let normal = engine.assess(current: snapshot(), history: [])
        let saved = HealthAssessment(
            score: 50, level: .degraded,
            components: [ComponentHealth(id: "internet", title: "Internet", score: 28,
                                         level: .critical, summary: "617 ms")],
            finding: normal.finding
        )
        XCTAssertEqual(saved.incidentFinding.title, "Ancien diagnostic à nuancer")
        XCTAssertEqual(saved.incidentFinding.evidence.first?.value, "617 ms")
        XCTAssertEqual(saved.finding.title, "Aucune anomalie détectée par les tests réalisés")
        XCTAssertEqual(normal.incidentFinding, normal.finding)
    }

    private func snapshot(
        wifi: WiFiObservation? = WiFiObservation(ssid: "Test", rssi: -55, noise: -92, transmitRateMbps: 866, channel: 44, band: "5 GHz"),
        gateway: ProbeObservation = .measured(2),
        dns: ProbeObservation = .measured(18),
        internet: ProbeObservation = .measured(35),
        secondsAgo: Double = 0, kind: String = "Wi‑Fi", path: String = "satisfied", thermal: String = "nominal"
    ) -> NetworkSnapshot {
        NetworkSnapshot(
            capturedAt: Date(timeIntervalSince1970: 1_800_000_000 - secondsAgo),
            pathStatus: path,
            interface: InterfaceObservation(name: "en0", kind: kind, ipv4Addresses: ["192.0.2.10"], ipv6Addresses: [], receivedBytes: 100, transmittedBytes: 50, vpnDetected: false),
            wifi: wifi,
            gatewayAddress: "192.0.2.1",
            gateway: gateway,
            dns: dns,
            internet: internet,
            proxyEnabled: false,
            constrained: false,
            expensive: false,
            thermalState: thermal
        )
    }
}
