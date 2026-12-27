import Foundation

struct LocalDiagnosticEngine: Sendable {
    func assess(current: NetworkSnapshot, history: [NetworkSnapshot]) -> HealthAssessment {
        let baseline = NetworkBaseline(current: current, history: history)
        let gateway = ProbeKind.gateway.rate(current, baseline: baseline)
        let dns = ProbeKind.dns.rate(current, baseline: baseline)
        let internet = ProbeKind.internet.rate(current, baseline: baseline)
        var wifi = wifiHealth(current.isWiFi ? current.wifi : nil)
        var local = gateway.card
        // Wi-Fi radio quality and the first hop describe the same local link.
        // Show both observations but only charge the larger local deduction.
        if current.isWiFi, let radio = wifi.deduction, let lan = local.deduction {
            if radio > lan { local.deduction = 0 } else { wifi.deduction = 0 }
        }
        let components = [wifi, local, dns.card, internet.card]
        let path = current.pathStatus == "unsatisfied" ? 45 : 0
        let thermal = ["serious", "critical"].contains(current.thermalState) ? 5 : 0
        let deductions = components.compactMap(\.deduction).reduce(path + thermal, +)
        let score = max(0, 100 - deductions)
        let probes = [gateway, dns, internet]
        let missing = probes.filter { $0.card.level == .unknown }.count
        let inconclusive = missing >= 2 && path == 0 && !probes.contains(where: \.impaired) && !wifi.level.isImpaired
        let level: HealthLevel = switch score {
        case _ where inconclusive: .unknown
        case 90...100: .excellent
        case 75..<90: .good
        case 45..<75: .degraded
        default: .critical
        }
        let reference = baseline.gatewaySampleCount >= 10 ? baseline.gatewayLatency : nil
        let finding = finding(current: current, baseline: baseline, reference: reference,
                              gateway: gateway, dns: dns, internet: internet, wifi: wifi,
                              level: level, thermal: thermal > 0)

        return HealthAssessment(
            score: score, level: level, components: components, finding: finding,
            gatewayReferenceMilliseconds: reference, pathDeduction: path, thermalDeduction: thermal
        )
    }

    private func finding(
        current: NetworkSnapshot, baseline: NetworkBaseline, reference: Double?,
        gateway: ProbeRating, dns: ProbeRating, internet: ProbeRating, wifi: ComponentHealth,
        level: HealthLevel, thermal: Bool
    ) -> DiagnosticFinding {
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
        if current.isWiFi, gateway.confirmed, current.gateway.state == .measured, weakWiFi || poorSNR {
            var items = [
                evidence("Passerelle", gateway.card.summary, "Le problème apparaît déjà sur le réseau local")
            ]
            if weakWiFi, let rssi = current.wifi?.rssi {
                items.append(evidence("Signal Wi‑Fi", "\(rssi) dBm", "Signal faible pour une liaison stable"))
            }
            if poorSNR, let snr = current.wifi?.signalToNoise {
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
            if internet.card.level == .good || internet.card.level == .excellent {
                return DiagnosticFinding(
                    title: "La passerelle ne répond pas au ping",
                    explanation: "Le test HTTPS fonctionne. Un filtrage ICMP peut expliquer l’absence de réponse de la passerelle.",
                    confidence: nil, severity: .warning,
                    evidence: [
                        evidence("Passerelle", "Échec", current.gateway.detail ?? "Échec du test local"),
                        evidence("HTTPS", internet.card.summary, "La sortie Internet reste joignable")
                    ],
                    nextAction: "Vérifiez si la passerelle autorise les requêtes ICMP."
                )
            }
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
        let internetGood = internet.card.level == .excellent || internet.card.level == .good
        if dnsBad, dns.confirmed, internetGood, !gateway.impaired {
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

        // A familiar, acceptable RTT may corroborate a WAN issue. A large
        // deviation from the local reference should keep the cause open.
        let localMS = gateway.card.level == .unknown ? 0 : current.gateway.latencyMilliseconds ?? 0
        let unusual = current.isWiFi && reference.map { typical in
            localMS >= max(20, typical * 2, typical + 10)
        } == true
        let familiar = current.isWiFi && gateway.card.level == .acceptable
            && reference.map { localMS <= $0 * 1.5 } == true
        let gatewayGood = gateway.card.level == .excellent || gateway.card.level == .good || familiar
        let internetBad = current.internet.state == .failed || (current.internet.latencyMilliseconds ?? 0) > 300
        if gatewayGood, !unusual, !dns.impaired, internetBad, internet.confirmed {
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

        let missing = [gateway, dns, internet].filter { $0.card.level == .unknown }.count
        if level == .unknown {
            return DiagnosticFinding(
                title: "Diagnostic inconclusif",
                explanation: "Trop de mesures sont indisponibles pour attribuer une cause avec confiance.",
                confidence: nil,
                severity: .information,
                evidence: [evidence("Couverture", "\(3 - missing)/3 sondes", "Les données manquantes limitent la conclusion")],
                nextAction: "Relancez une mesure lorsque le réseau est actif et vérifiez les éventuelles autorisations macOS."
            )
        }

        let problems = [gateway, dns, internet].filter(\.impaired)
        if !problems.isEmpty || wifi.level.isImpaired || unusual || level.isImpaired {
            let transient = !problems.isEmpty && problems.allSatisfy(\.transient)
            let failure = current.dns.state == .failed || current.internet.state == .failed
            var evidenceItems = problems.map { rating in
                evidence(rating.card.title, rating.card.summary, rating.transient
                         ? "Mesure à confirmer" : "Échec ou dégradation répétée")
            }
            if gateway.loss, let ping = current.gateway.ping {
                evidenceItems.append(evidence("Réponses ICMP", "\(ping.received)/\(ping.sent)", "Des réponses manquent sur le réseau local."))
            }
            if gateway.unstable {
                evidenceItems.append(evidence("Gigue", format(current.gateway.ping?.jitterMilliseconds, suffix: " ms"),
                                              "Les temps de réponse locaux varient fortement."))
            }
            if wifi.level.isImpaired {
                evidenceItems.append(evidence(wifi.title, wifi.summary, "Qualité radio insuffisante"))
            }
            if unusual, let reference {
                evidenceItems.append(evidence("Passerelle", gateway.card.summary, "Médiane récente : \(Int(reference.rounded())) ms"))
            }
            let title: String
            let explanation: String
            if failure {
                title = "Échec de sonde, cause indéterminée"
                explanation = "Au moins un test a échoué. Les autres mesures ne permettent pas d’isoler la cause."
            } else if transient && !wifi.level.isImpaired {
                title = "Variation à confirmer"
                explanation = "Une mesure sort des seuils habituels. Son effet sur la note reste limité tant que le problème ne se répète pas."
            } else if (problems.isEmpty || transient) && wifi.level.isImpaired {
                title = "Qualité radio Wi‑Fi réduite"
                explanation = "Les indicateurs radio sont faibles. À eux seuls, ils ne prouvent pas que le Wi-Fi ralentit la connexion."
            } else if problems.isEmpty && unusual {
                title = "Passerelle plus lente que d’habitude"
                explanation = "La réponse reste acceptable mais dépasse nettement la médiane de ce réseau Wi-Fi."
            } else {
                title = "Ralentissement détecté, cause indéterminée"
                explanation = "Les mesures confirment une dégradation sans permettre d’en isoler la cause."
            }
            return DiagnosticFinding(
                title: title, explanation: explanation, confidence: nil,
                severity: level == .critical ? .critical : (transient && !wifi.level.isImpaired ? .information : .warning),
                evidence: evidenceItems,
                nextAction: "Relancez une mesure et conservez un incident si le problème persiste."
            )
        }

        if thermal {
            return DiagnosticFinding(
                title: "Le Mac est sous forte contrainte thermique",
                explanation: "Les tests réseau ne montrent pas de cause nette, mais macOS signale une pression thermique pouvant dégrader l’expérience.",
                confidence: 68,
                severity: .warning,
                evidence: [evidence("État thermique", current.thermalState, "Contexte machine défavorable")],
                nextAction: "Fermez les tâches très lourdes, laissez le Mac refroidir, puis comparez l’expérience."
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
            return ComponentHealth(id: "wifi", title: "Wi‑Fi", score: nil, level: .unknown, summary: "Non disponible ou connexion Ethernet", deduction: 0)
        }
        let summary = [
            wifi.rssi.map { "\($0) dBm" },
            wifi.signalToNoise.map { "SNR \($0) dB" },
            wifi.transmitRateMbps.map { "\(Int($0.rounded())) Mb/s" },
        ].compactMap { $0 }.joined(separator: " · ")
        return ComponentHealth(id: "wifi", title: "Wi‑Fi", score: breakdown.score, level: breakdown.level, summary: summary, deduction: breakdown.level.penalty)
    }

    private func healthyEvidence(current: NetworkSnapshot, baseline: NetworkBaseline) -> [DiagnosticEvidence] {
        var result: [DiagnosticEvidence] = []
        if let latency = current.gateway.latencyMilliseconds, latency.isFinite, latency >= 0, current.gateway.state == .measured { result.append(evidence("Passerelle", format(latency, suffix: " ms"), "Réseau local joignable")) }
        if let latency = current.dns.latencyMilliseconds, latency.isFinite, latency >= 0, current.dns.state == .measured { result.append(evidence("DNS", format(latency, suffix: " ms"), "Résolution réussie")) }
        if let latency = current.internet.latencyMilliseconds, latency.isFinite, latency >= 0, current.internet.state == .measured {
            let comparison = baseline.internetLatency.map { "Médiane récente : \(Int($0.rounded())) ms" } ?? "Premières mesures en cours"
            result.append(evidence("HTTPS", format(latency, suffix: " ms"), comparison))
        }
        return result
    }

    private func evidence(_ label: String, _ value: String, _ interpretation: String) -> DiagnosticEvidence {
        DiagnosticEvidence(label: label, value: value, interpretation: interpretation)
    }

    private func format(_ value: Double?, suffix: String, fallback: String = "Non mesuré") -> String {
        guard let value, value.isFinite, value >= 0 else { return fallback }
        return value.formatted(.number.precision(.fractionLength(0...2))) + suffix
    }
}

extension HealthAssessment {
    /// Preserve the original finding in saved incidents and exports. A legacy
    /// "healthy" conclusion sometimes contradicted its own component readings.
    var incidentFinding: DiagnosticFinding {
        guard pathDeduction == nil, finding.title == "Aucune anomalie détectée par les tests réalisés",
              level.isImpaired || components.contains(where: { $0.level.isImpaired }) else { return finding }
        return DiagnosticFinding(
            title: "Ancien diagnostic à nuancer",
            explanation: "La version utilisée à la clôture indiquait une absence d’anomalie malgré une note dégradée ou critique. La cause reste indéterminée.",
            confidence: nil, severity: .warning,
            evidence: components.filter { $0.level.isImpaired }.map {
                DiagnosticEvidence(label: $0.title, value: $0.summary, interpretation: "Mesure enregistrée à la clôture")
            },
            nextAction: "Relancez une mesure et conservez un incident si le problème persiste."
        )
    }
}
