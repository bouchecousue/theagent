import SwiftUI

/// The engine supplies the final deductions. Component scores are independent
/// indicators, so neither the dashboard nor an archived incident recomputes them.
struct ScoreDeductions: View {
    let assessment: HealthAssessment

    private var entries: [String] {
        func entry(_ title: String, _ points: Int?) -> String? {
            guard let points, points > 0 else { return nil }
            return "\(L10n.text(title)) −\(points)"
        }

        return assessment.components.compactMap { entry($0.title, $0.deduction) }
            + [
                entry("Chemin réseau", assessment.pathDeduction),
                entry("État thermique", assessment.thermalDeduction)
            ].compactMap { $0 }
    }

    var body: some View {
        let deductions = entries
        if assessment.level != .unknown, !deductions.isEmpty {
            Text(L10n.format("Points retirés sur 100 · %@", deductions.joined(separator: " · ")))
                .font(.caption.weight(.medium).monospacedDigit())
                .fixedSize(horizontal: false, vertical: true)
                .help(L10n.text("Les valeurs des cartes sont des indicateurs distincts. Seuls les points indiqués ici sont retirés de la note globale."))
        }
    }
}

/// A snapshot records the observed values, but not the baseline of a later
/// assessment. Never use today's reference in a historical sample.
struct GatewayPingReadout {
    let median: String?
    let replies: String
    let jitter: String?
    private let loss: String

    init?(_ probe: ProbeObservation) {
        guard let ping = probe.ping, ping.sent > 0 else { return nil }
        median = probe.latencyMilliseconds.map(Self.milliseconds)
        replies = L10n.format("%d sur %d", ping.received, ping.sent)
        jitter = ping.jitterMilliseconds.map(Self.milliseconds)
        loss = ping.lossFraction.formatted(.percent.precision(.fractionLength(0...1)))
    }

    static func milliseconds(_ value: Double) -> String {
        let number = value.formatted(.number.precision(.fractionLength(0...2)))
        return "\(number) ms"
    }

    var details: String {
        var items = [L10n.text("Passerelle · ICMP")]
        if let median { items.append(L10n.format("RTT médian %@", median)) }
        items.append(L10n.format("Réponses %@", replies))
        items.append(L10n.format("Pertes %@", loss))
        if let jitter { items.append(L10n.format("Gigue %@", jitter)) }
        return items.joined(separator: " · ")
    }
}

struct GatewayMetrics: View {
    let ping: GatewayPingReadout
    let reference: Double?

    var body: some View {
        HStack(alignment: .top, spacing: 16) {
            VStack(alignment: .leading, spacing: 3) {
                Text("Passerelle").font(.callout.weight(.semibold))
                Text(verbatim: "ICMP").font(.caption).foregroundStyle(.secondary)
            }
            .accessibilityElement(children: .combine)
            metric("RTT médian", ping.median, help: L10n.text("Temps médian d’un aller-retour entre ce Mac et la passerelle."))
            metric("Réponses", ping.replies, help: ping.details)
            metric("Gigue", ping.jitter, help: L10n.text("Écart médian entre chaque temps d’aller-retour et le RTT médian."))
            if let reference {
                metric("RTT habituel", GatewayPingReadout.milliseconds(reference), help: L10n.text("Médiane apprise à partir des mesures précédentes sur ce réseau."))
            }
        }
    }

    private func metric(_ key: String, _ value: String?, help: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(value ?? "—").font(.callout.weight(.semibold).monospacedDigit()).fixedSize(horizontal: true, vertical: false)
            Text(L10n.text(key)).font(.caption).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(L10n.text(key))
        .accessibilityValue(value ?? L10n.text("Non mesuré"))
        .help(help)
    }
}

/// Reused by the timeline and the incident table. Older snapshots and non-ICMP
/// probes keep their original, single-latency presentation.
struct ProbeValue: View {
    let probe: ProbeObservation

    var body: some View {
        if let ping = GatewayPingReadout(probe) {
            value(ping.median)
                .help(ping.details)
                .accessibilityLabel(ping.details)
        } else {
            value(probe.latencyMilliseconds.map { "\(Int($0.rounded())) ms" })
        }
    }

    @ViewBuilder private func value(_ latency: String?) -> some View {
        if let latency {
            Text(latency).monospacedDigit()
        } else {
            Text(probe.state == .failed ? L10n.text("Échec") : "—")
                .foregroundStyle(probe.state == .failed ? .red : .secondary)
        }
    }
}
