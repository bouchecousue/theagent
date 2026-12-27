import Foundation

struct LocalDiagnosticEngine: Sendable {
    func assess(current: NetworkSnapshot, history: [NetworkSnapshot]) -> HealthAssessment {
        let baseline = Baseline(snapshots: history.suffix(120))
        var deductions = 0

        let wifiComponent = wifiHealth(current.wifi)
        let gatewayComponent = probeHealth(
            id: "gateway",
            title: "Réseau local",
            probe: current.gateway,
            warningLatency: 20,
            criticalLatency: 80
        )
        let dnsComponent = probeHealth(
            id: "dns",
            title: "DNS",
            probe: current.dns,
            warningLatency: 250,
            criticalLatency: 1_000
        )
        let internetComponent = probeHealth(
            id: "internet",
            title: "Internet",
            probe: current.internet,
            warningLatency: 180,
            criticalLatency: 600
        )
        let components = [wifiComponent, gatewayComponent, dnsComponent, internetComponent]
        for component in components {
            switch component.level {
            case .excellent: break
            case .good: deductions += 5
            case .degraded: deductions += 18
            case .critical: deductions += 32
            case .unknown: break
            }
        }
        if current.pathStatus == "unsatisfied" { deductions += 45 }
        if current.thermalState == "serious" || current.thermalState == "critical" { deductions += 5 }
        let score = max(0, min(100, 100 - deductions))
        let level: HealthLevel = switch score {
        case 90...100: .excellent
        case 75..<90: .good
        case 45..<75: .degraded
        default: .critical
        }

        return HealthAssessment(
            score: score,
            level: level,
            components: components,
            finding: finding(current: current, baseline: baseline)
        )
    }

    private func finding(current: NetworkSnapshot, baseline: Baseline) -> DiagnosticFinding {
        if current.pathStatus == "unsatisfied" {
            return DiagnosticFinding(
                title: "Le Mac n’a pas de chemin réseau utilisable",
                explanation: "La panne est observée avant même les tests Internet. La cause exacte n’est pas encore établie.",
                confidence: 96,
                severity: .critical,
                evidence: [evidence("Chemin réseau", "Indisponible", "Network.framework ne voit aucun chemin actif")],
                nextAction: "Vérifiez que le Wi‑Fi ou le câble Ethernet est bien connecté, puis relancez une mesure."
            )
        }

        let weakWiFi = (current.wifi?.rssi ?? 0) < -72
        let poorSNR = (current.wifi?.signalToNoise ?? 100) < 20
        let gatewayBad = current.gateway.state == .failed || (current.gateway.latencyMilliseconds ?? 0) > 30
        if current.interface.kind == "Wi‑Fi", gatewayBad, weakWiFi || poorSNR {
            var items = [
                evidence("Passerelle", format(current.gateway.latencyMilliseconds, suffix: " ms"), "Le problème apparaît déjà sur le réseau local")
            ]
            if let rssi = current.wifi?.rssi {
                items.append(evidence("Signal Wi‑Fi", "\(rssi) dBm", "Signal faible pour une liaison stable"))
            }
            if let snr = current.wifi?.signalToNoise {
                items.append(evidence("Rapport signal/bruit", "\(snr) dB", "Qualité radio insuffisante"))
            }
            return DiagnosticFinding(
                title: "Liaison Wi‑Fi probablement responsable",
                explanation: "La dégradation est visible entre ce Mac et le réseau local, avec des indicateurs radio défavorables.",
                confidence: 88,
                severity: .warning,
                evidence: items,
                nextAction: "Rapprochez-vous du point d’accès ou testez temporairement en Ethernet, puis comparez les nouvelles mesures."
            )
        }

        if current.gateway.state == .failed {
            return DiagnosticFinding(
                title: "Réseau local ou passerelle probablement responsable",
                explanation: "Le Mac dispose d’un chemin réseau, mais sa passerelle ne répond pas au test réalisé.",
                confidence: 86,
                severity: .critical,
                evidence: [evidence("Passerelle", "Injoignable", current.gateway.detail ?? "Échec du test local")],
                nextAction: "Vérifiez la connexion locale et testez un autre appareil sur le même réseau."
            )
        }

        let dnsBad = current.dns.state == .failed || (current.dns.latencyMilliseconds ?? 0) > 800
        let internetGood = current.internet.state == .measured && (current.internet.latencyMilliseconds ?? .infinity) < 250
        if dnsBad, internetGood {
            return DiagnosticFinding(
                title: "Résolution DNS probablement responsable",
                explanation: "La destination HTTPS répond, tandis que la résolution de nom échoue ou devient anormalement lente.",
                confidence: 84,
                severity: .warning,
                evidence: [
                    evidence("DNS", format(current.dns.latencyMilliseconds, suffix: " ms", fallback: "Échec"), current.dns.detail ?? "Résolution non concluante"),
                    evidence("HTTPS", format(current.internet.latencyMilliseconds, suffix: " ms"), "La sortie Internet reste joignable")
                ],
                nextAction: "Testez un autre résolveur DNS ou désactivez temporairement le VPN/proxy, sans modifier la configuration si elle est gérée par votre entreprise."
            )
        }

        let gatewayGood = current.gateway.state == .measured && (current.gateway.latencyMilliseconds ?? .infinity) < 20
        let internetBad = current.internet.state == .failed || (current.internet.latencyMilliseconds ?? 0) > 300
        if gatewayGood, internetBad {
            let baselineText = baseline.internetLatency.map { "Baseline locale : \(Int($0.rounded())) ms" } ?? "Baseline encore insuffisante"
            return DiagnosticFinding(
                title: "Sortie Internet ou WAN probablement responsable",
                explanation: "Le réseau local répond normalement, mais la sonde HTTPS externe échoue ou ralentit fortement.",
                confidence: 89,
                severity: .warning,
                evidence: [
                    evidence("Passerelle", format(current.gateway.latencyMilliseconds, suffix: " ms"), "Le LAN répond normalement"),
                    evidence("HTTPS externe", format(current.internet.latencyMilliseconds, suffix: " ms", fallback: "Échec"), baselineText)
                ],
                nextAction: "Vérifiez si plusieurs appareils sont touchés et conservez un incident pour votre support ou votre fournisseur d’accès."
            )
        }

        if current.thermalState == "serious" || current.thermalState == "critical" {
            return DiagnosticFinding(
                title: "Le Mac est sous forte contrainte thermique",
                explanation: "Les tests réseau ne montrent pas de cause nette, mais macOS signale une pression thermique pouvant dégrader l’expérience.",
                confidence: 68,
                severity: .warning,
                evidence: [evidence("État thermique", current.thermalState, "Contexte machine défavorable")],
                nextAction: "Fermez les tâches très lourdes, laissez le Mac refroidir, puis comparez l’expérience."
            )
        }

        let missing = [current.gateway, current.dns, current.internet].filter { $0.state != .measured }.count
        if missing >= 2 {
            return DiagnosticFinding(
                title: "Diagnostic inconclusif",
                explanation: "Trop de mesures sont indisponibles pour attribuer une cause avec confiance.",
                confidence: nil,
                severity: .information,
                evidence: [evidence("Couverture", "\(3 - missing)/3 sondes", "Les données manquantes limitent la conclusion")],
                nextAction: "Relancez une mesure lorsque le réseau est actif et vérifiez les éventuelles autorisations macOS."
            )
        }

        return DiagnosticFinding(
            title: "Aucune anomalie détectée par les tests réalisés",
            explanation: "Les mesures locales, DNS et HTTPS disponibles restent dans des plages normales. Cela ne prouve pas que tout le réseau ou tous les services sont sains.",
            confidence: nil,
            severity: .information,
            evidence: healthyEvidence(current: current, baseline: baseline),
            nextAction: "Si le problème est perceptible maintenant, cliquez sur « Mon Internet va mal » pour figer le contexte."
        )
    }

    private func wifiHealth(_ wifi: WiFiObservation?) -> ComponentHealth {
        guard let wifi, let breakdown = WiFiScoreBreakdown.calculate(wifi) else {
            return ComponentHealth(id: "wifi", title: "Wi‑Fi", score: nil, level: .unknown, summary: "Non disponible ou connexion Ethernet")
        }
        let summary = [
            wifi.rssi.map { "\($0) dBm" },
            wifi.signalToNoise.map { "SNR \($0) dB" },
            wifi.transmitRateMbps.map { "\(Int($0.rounded())) Mb/s" },
        ].compactMap { $0 }.joined(separator: " · ")
        return ComponentHealth(id: "wifi", title: "Wi‑Fi", score: breakdown.score, level: breakdown.level, summary: summary)
    }

    private func probeHealth(id: String, title: String, probe: ProbeObservation, warningLatency: Double, criticalLatency: Double) -> ComponentHealth {
        guard probe.state == .measured, let latency = probe.latencyMilliseconds else {
            let level: HealthLevel = probe.state == .failed ? .critical : .unknown
            return ComponentHealth(id: id, title: title, score: nil, level: level, summary: probe.detail ?? "Non mesuré")
        }
        let level: HealthLevel = latency < warningLatency / 2 ? .excellent : latency < warningLatency ? .good : latency < criticalLatency ? .degraded : .critical
        let score = max(0, min(100, Int((100 - latency / criticalLatency * 70).rounded())))
        return ComponentHealth(id: id, title: title, score: score, level: level, summary: "\(Int(latency.rounded())) ms")
    }

    private func healthyEvidence(current: NetworkSnapshot, baseline: Baseline) -> [DiagnosticEvidence] {
        var result: [DiagnosticEvidence] = []
        if let latency = current.gateway.latencyMilliseconds { result.append(evidence("Passerelle", "\(Int(latency.rounded())) ms", "Réseau local joignable")) }
        if let latency = current.dns.latencyMilliseconds { result.append(evidence("DNS", "\(Int(latency.rounded())) ms", "Résolution réussie")) }
        if let latency = current.internet.latencyMilliseconds {
            let comparison = baseline.internetLatency.map { "Médiane récente : \(Int($0.rounded())) ms" } ?? "Premières mesures en cours"
            result.append(evidence("HTTPS", "\(Int(latency.rounded())) ms", comparison))
        }
        return result
    }

    private func evidence(_ label: String, _ value: String, _ interpretation: String) -> DiagnosticEvidence {
        DiagnosticEvidence(label: label, value: value, interpretation: interpretation)
    }

    private func format(_ value: Double?, suffix: String, fallback: String = "Non mesuré") -> String {
        value.map { "\(Int($0.rounded()))\(suffix)" } ?? fallback
    }
}

private struct Baseline: Sendable {
    let gatewayLatency: Double?
    let dnsLatency: Double?
    let internetLatency: Double?

    init<S: Sequence>(snapshots: S) where S.Element == NetworkSnapshot {
        let values = Array(snapshots)
        gatewayLatency = Self.median(values.compactMap(\.gateway.latencyMilliseconds))
        dnsLatency = Self.median(values.compactMap(\.dns.latencyMilliseconds))
        internetLatency = Self.median(values.compactMap(\.internet.latencyMilliseconds))
    }

    private static func median(_ values: [Double]) -> Double? {
        guard !values.isEmpty else { return nil }
        let sorted = values.sorted()
        let middle = sorted.count / 2
        return sorted.count.isMultiple(of: 2) ? (sorted[middle - 1] + sorted[middle]) / 2 : sorted[middle]
    }
}
