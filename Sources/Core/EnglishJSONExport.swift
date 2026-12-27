import Foundation

/// Translate only app-generated text. Preserve the recorded assessment (including
/// older scoring rules), identifiers, raw measurements and all third-party names.
struct EnglishJSONExport {
    let strings: DiagnosticStrings

    init() throws {
        guard let url = Bundle.main.url(forResource: "en", withExtension: "lproj"),
              let bundle = Bundle(url: url), bundle.url(forResource: "Localizable", withExtension: "strings") != nil else {
            throw CocoaError(.fileReadNoSuchFile)
        }
        strings = DiagnosticStrings(bundle: bundle, locale: Locale(identifier: "en_US_POSIX"))
    }

    func incident(_ source: IncidentRecord) -> IncidentRecord {
        var result = source
        guard let assessment = source.finalAssessment else { return result }
        let finding = assessment.finding
        result.finalAssessment = HealthAssessment(
            score: assessment.score, level: assessment.level,
            components: assessment.components.map { card in
                ComponentHealth(id: card.id, title: strings.text(card.title), score: card.score,
                                level: card.level, summary: reading(card.summary),
                                deduction: card.deduction, awaitingConfirmation: card.awaitingConfirmation)
            },
            finding: DiagnosticFinding(
                title: strings.text(finding.title), explanation: strings.text(finding.explanation),
                confidence: finding.confidence, severity: finding.severity,
                evidence: finding.evidence.map { item in
                    DiagnosticEvidence(id: item.id, label: strings.text(item.label),
                                       value: reading(item.value), interpretation: strings.diagnostic(item.interpretation))
                },
                nextAction: strings.text(finding.nextAction)
            ),
            gatewayReferenceMilliseconds: assessment.gatewayReferenceMilliseconds,
            pathDeduction: assessment.pathDeduction, thermalDeduction: assessment.thermalDeduction
        )
        return result
    }

    private func reading(_ value: String) -> String {
        // Historical RTT labels were formatted to at most two decimals in the
        // user's locale. Never parse or round the actual numeric observations.
        if value.hasSuffix(" ms"), value.contains(",") {
            let parts = value.dropLast(3).split(separator: ",", omittingEmptySubsequences: false)
            if parts.count == 2, (1...2).contains(parts[1].count), parts[1].allSatisfy(\.isNumber) {
                let whole = parts[0].filter { !$0.isWhitespace }
                if !whole.isEmpty, whole.allSatisfy(\.isNumber) {
                    return "\(whole).\(parts[1]) ms"
                }
            }
        }
        return strings.diagnostic(value)
    }

    func snapshot(_ sample: NetworkSnapshot) -> NetworkSnapshot {
        let link = sample.interface
        return NetworkSnapshot(
            id: sample.id, capturedAt: sample.capturedAt, pathStatus: sample.pathStatus,
            interface: InterfaceObservation(
                name: link.name, kind: strings.text(link.kind), hardwareAddress: link.hardwareAddress,
                ipv4Addresses: link.ipv4Addresses, ipv6Addresses: link.ipv6Addresses,
                receivedBytes: link.receivedBytes, transmittedBytes: link.transmittedBytes, vpnDetected: link.vpnDetected
            ),
            wifi: sample.wifi.map { radio in
                WiFiObservation(ssid: radio.ssid, bssid: radio.bssid, rssi: radio.rssi, noise: radio.noise,
                                transmitRateMbps: radio.transmitRateMbps, channel: radio.channel,
                                band: radio.band.map(strings.text))
            },
            networkIdentity: sample.networkIdentity.map(identity),
            gatewayAddress: sample.gatewayAddress, gateway: probe(sample.gateway),
            // Successful DNS probes store the queried hostname in detail.
            dns: sample.dns.state == .measured ? sample.dns : probe(sample.dns),
            internet: probe(sample.internet),
            publicInternet: sample.publicInternet.map {
                PublicInternetObservation(ipv4: family($0.ipv4), ipv6: family($0.ipv6))
            },
            proxyEnabled: sample.proxyEnabled, constrained: sample.constrained,
            expensive: sample.expensive, thermalState: sample.thermalState
        )
    }

    private func identity(_ network: NetworkIdentityObservation) -> NetworkIdentityObservation {
        NetworkIdentityObservation(
            id: network.id, displayName: network.displayName(in: strings),
            connectionKind: strings.text(network.connectionKind), interfaceName: network.interfaceName,
            localMAC: network.localMAC, wifiSSID: network.wifiSSID, wifiBSSID: network.wifiBSSID,
            wifiVendor: network.wifiVendor, gatewayAddress: network.gatewayAddress,
            gatewayMAC: network.gatewayMAC, gatewayVendor: network.gatewayVendor,
            neighbors: network.neighbors, observedAt: network.observedAt
        )
    }

    private func probe(_ value: ProbeObservation) -> ProbeObservation {
        ProbeObservation(state: value.state, latencyMilliseconds: value.latencyMilliseconds,
                         detail: value.detail.map(strings.diagnostic), ping: value.ping)
    }

    private func family(_ value: InternetFamilyObservation) -> InternetFamilyObservation {
        InternetFamilyObservation(state: value.state, publicAddress: value.publicAddress,
                                  latencyMilliseconds: value.latencyMilliseconds, asn: value.asn,
                                  operatorName: value.operatorName, routedPrefix: value.routedPrefix,
                                  detail: value.detail.map(strings.text))
    }
}
