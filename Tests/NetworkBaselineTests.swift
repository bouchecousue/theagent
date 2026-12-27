import XCTest
@testable import TheAgent

final class NetworkBaselineTests: XCTestCase {
    func testWiFiUsesInterfaceEvenWithoutRadioPermission() {
        for kind in ["Wi‑Fi", "Wi-Fi", "WiFi", "wi‐fi"] {
            XCTAssertTrue(sample(kind: kind, ssid: nil).isWiFi)
        }
        XCTAssertFalse(sample(kind: "Ethernet").isWiFi)
    }

    func testRoamingPreservesBaselineButAnotherSiteOrSSIDDoesNot() {
        let home = sample(bssid: "00:12:34:56:78:90", mac: "AA-BB-CC-DD-EE-01")
        let away = sample(mac: "aa:bb:cc:dd:ee:02", gateway: .measured(100))
        let differentCase = sample(ssid: "office", mac: "aa:bb:cc:dd:ee:01")
        let roaming = sample(bssid: "00:12:34:56:78:91", mac: "aa:bb:cc:dd:ee:01", gateway: .measured(4))
        let baseline = NetworkBaseline(
            current: sample(mac: "aa:bb:cc:dd:ee:01"),
            history: [home, away, differentCase, roaming]
        )

        XCTAssertEqual(baseline.gatewaySampleCount, 2)
        XCTAssertEqual(baseline.gatewayLatency, 3)
        XCTAssertEqual(baseline.recent.map(\.id), [roaming.id])
    }

    func testAnonymousWiFiRequiresStableLocalContextAndNeverBuildsIPOnlyHistory() {
        let current = sample(ssid: nil)
        let differentHost = sample(age: 50, ssid: nil, localIP: "192.0.2.11")
        let previous = sample(age: 30, ssid: nil, gateway: .failed("timeout"))
        let baseline = NetworkBaseline(current: current, history: [differentHost, previous])

        XCTAssertEqual(baseline.recent.map(\.id), [previous.id])
        XCTAssertEqual(baseline.gatewaySampleCount, 0)
        XCTAssertNil(baseline.dnsLatency)
        XCTAssertNil(baseline.internetLatency)
        XCTAssertTrue(NetworkBaseline(current: current, history: [sample(ssid: nil, localIP: nil)]).recent.isEmpty)
    }

    func testAnonymousAccessPointsRemainDistinctAndRedactedAddressesAreNotKeys() {
        let first = sample(ssid: nil, bssid: "00:11:22:33:44:55")
        let second = sample(ssid: nil, bssid: "00:11:22:33:44:66")
        let current = sample(ssid: nil, bssid: "00:11:22:33:44:55")
        let baseline = NetworkBaseline(current: current, history: [first, second])
        XCTAssertEqual(baseline.gatewaySampleCount, 1)
        XCTAssertTrue(baseline.recent.isEmpty)

        let masked = sample(ssid: "<redacted>", bssid: "02:00:00:00:00:00")
        XCTAssertNil(NetworkBaseline(current: masked, history: [sample(ssid: nil)]).gatewayLatency)
    }

    func testEthernetVPNAndProxyBreakContinuity() {
        let wifi = sample(mac: "aa:bb:cc:dd:ee:ff")
        for change in [
            sample(kind: "Ethernet", mac: "aa:bb:cc:dd:ee:ff"),
            sample(mac: "aa:bb:cc:dd:ee:ff", vpn: true),
            sample(mac: "aa:bb:cc:dd:ee:ff", proxy: true)
        ] {
            let baseline = NetworkBaseline(current: wifi, history: [change])
            XCTAssertTrue(baseline.recent.isEmpty)
            XCTAssertNil(baseline.gatewayLatency)
        }
    }

    func testRecentIsConsecutiveChronologicalBoundedAndExcludesCurrentAndFuture() {
        let current = sample()
        let old = sample(age: 121)
        let first = sample(age: 120)
        let second = sample(age: 0, gateway: .failed("timeout"))
        let baseline = NetworkBaseline(current: current, history: [old, first, second, current, sample(age: -1)])
        XCTAssertEqual(baseline.recent.map(\.id), [first.id, second.id])
        XCTAssertEqual(baseline.gatewaySampleCount, 2)
        XCTAssertEqual(NetworkBaseline(current: current, history: [old, second]).recent.count, 1)
        XCTAssertEqual(NetworkBaseline(current: current, history: [first, sample(), second]).recent.count, 2)
    }

    func testDropInvalidReadingsAndDoNotTrainOnCurrentOutage() {
        let baseline = NetworkBaseline(current: sample(), history: [
            sample(age: 400, gateway: .measured(3), dns: .measured(12), internet: .measured(47)),
            sample(age: 300, gateway: .measured(.nan), dns: .measured(.infinity), internet: .measured(-1)),
            sample(age: 200, gateway: .measured(1_001), dns: .measured(3_001), internet: .measured(8_001)),
            sample(age: 40, status: "unsatisfied"),
            sample(age: 20, gateway: .measured(500), dns: .failed("timeout"))
        ])
        XCTAssertEqual(baseline.gatewaySampleCount, 1)
        XCTAssertEqual(baseline.gatewayLatency, 3)
        XCTAssertEqual(baseline.dnsLatency, 12)
        XCTAssertEqual(baseline.internetLatency, 47)
        XCTAssertEqual(baseline.recent.count, 2)
    }

    func testPartialPingBurstCountsForLossButNotGatewayLatency() {
        let partial = ProbeObservation(
            state: .measured, latencyMilliseconds: 60, detail: nil,
            ping: PingStatistics(sent: 3, received: 1, jitterMilliseconds: nil)
        )
        let previous = sample(age: 10, gateway: partial)
        let baseline = NetworkBaseline(current: sample(), history: [sample(age: 60), previous])
        XCTAssertEqual(baseline.recent.last?.id, previous.id)
        XCTAssertEqual(baseline.gatewaySampleCount, 1)
        XCTAssertEqual(baseline.gatewayLatency, 2)
    }

    func testSelectLast120ValidReadingsAfterFilteringNetworksAndFailures() {
        var history = (1...121).map { sample(age: Double(500 - $0), gateway: .measured(Double($0))) }
        history.append(sample(age: 200, gateway: .unavailable("not measured")))
        history.append(contentsOf: (1...130).map { sample(age: Double(131 - $0), ssid: "Guest") })
        let baseline = NetworkBaseline(current: sample(), history: history)
        XCTAssertEqual(baseline.gatewaySampleCount, 120)
        XCTAssertEqual(baseline.gatewayLatency, 61.5)
        XCTAssertTrue(baseline.recent.isEmpty)
    }

    func testAnonymousLearningStopsAtAnInterruption() {
        let local = "42:11:22:33:44:55"
        let current = sample(ssid: nil, localMAC: local)
        let active = (1...10).reversed().map { sample(age: Double($0 * 30), ssid: nil, localMAC: local) }
        let older = sample(age: 380, ssid: nil, localMAC: local, gateway: .measured(400))
        for boundary in [
            sample(age: 340, ssid: nil, localMAC: "42:11:22:33:44:66"),
            sample(age: 330, ssid: nil, localMAC: local, status: "unsatisfied"),
            sample(age: 360, ssid: nil, localMAC: local, vpn: true)
        ] {
            let recent = NetworkBaseline(current: current, history: [older, boundary] + active)
            XCTAssertEqual(recent.gatewaySampleCount, 10)
            XCTAssertEqual(recent.gatewayLatency, 2)
        }
        let gap = sample(age: 480, ssid: nil, localMAC: local)
        XCTAssertEqual(NetworkBaseline(current: current, history: [gap] + active).gatewaySampleCount, 10)
    }

    private func sample(
        age: TimeInterval = 0,
        kind: String = "Wi‑Fi",
        ssid: String? = "Office",
        bssid: String? = nil,
        mac: String? = nil,
        localIP: String? = "192.0.2.10",
        localMAC: String? = nil,
        vpn: Bool = false,
        proxy: Bool = false,
        status: String = "satisfied",
        gateway: ProbeObservation = .measured(2),
        dns: ProbeObservation = .measured(10),
        internet: ProbeObservation = .measured(30)
    ) -> NetworkSnapshot {
        let date = Date(timeIntervalSince1970: 1_000 - age)
        let identity = mac.map {
            NetworkIdentityObservation(
                id: "shared", displayName: "Test", connectionKind: kind, interfaceName: "en0",
                localMAC: nil, wifiSSID: ssid, wifiBSSID: bssid, wifiVendor: nil, gatewayAddress: "192.0.2.1",
                gatewayMAC: $0, gatewayVendor: nil, neighbors: [], observedAt: date
            )
        }
        return NetworkSnapshot(
            capturedAt: date, pathStatus: status,
            interface: InterfaceObservation(
                name: "en0", kind: kind, hardwareAddress: localMAC, ipv4Addresses: localIP.map { [$0] } ?? [], ipv6Addresses: [],
                receivedBytes: nil, transmittedBytes: nil, vpnDetected: vpn
            ),
            wifi: ssid == nil && bssid == nil ? nil : WiFiObservation(
                ssid: ssid, bssid: bssid, rssi: nil, noise: nil, transmitRateMbps: nil, channel: nil, band: nil
            ),
            networkIdentity: identity, gatewayAddress: "192.0.2.1", gateway: gateway, dns: dns, internet: internet,
            proxyEnabled: proxy, constrained: false, expensive: false, thermalState: "nominal"
        )
    }
}
