import Foundation

/// A card describes the current observation. The deduction also considers recent
/// observations, so an isolated spike is visible without implying a lasting issue.
enum ProbeKind {
    case gateway, dns, internet

    private func observation(in snapshot: NetworkSnapshot) -> ProbeObservation {
        switch self {
        case .gateway: snapshot.gateway
        case .dns: snapshot.dns
        case .internet: snapshot.internet
        }
    }

    var id: String {
        switch self {
        case .gateway: "gateway"
        case .dns: "dns"
        case .internet: "internet"
        }
    }

    var title: String {
        switch self {
        case .gateway: "Réseau local"
        case .dns: "DNS"
        case .internet: "Internet"
        }
    }

    private func limits(for snapshot: NetworkSnapshot) -> (excellent: Double, good: Double, degraded: Double, critical: Double) {
        switch self {
        case .gateway where snapshot.isWiFi: (10, 20, 50, 100)
        case .gateway where snapshot.interface.kind.lowercased() == "ethernet": (2, 5, 10, 30)
        case .gateway: (10, 10, 20, 80) // Preserve the original cutoffs on other links.
        case .dns: (125, 125, 250, 1_000)
        case .internet: (90, 90, 180, 600)
        }
    }

    private func reading(_ snapshot: NetworkSnapshot) -> ProbeReading {
        let probe = observation(in: snapshot)
        guard probe.state == .measured, let ms = probe.latencyMilliseconds, ms >= 0, ms.isFinite else {
            return ProbeReading(level: probe.state == .failed ? .critical : .unknown, score: nil,
                                summary: probe.detail ?? "Non mesuré")
        }
        let limits = limits(for: snapshot)
        let summary = ms.formatted(.number.precision(.fractionLength(0...2))) + " ms"
        let usesLocalScale = limits.good > limits.excellent
        var reading = ProbeReading(level: .excellent, score: nil, summary: summary)
        if ms >= limits.critical { reading.level = .critical }
        else if ms >= limits.degraded { reading.level = .degraded }
        else if ms >= limits.good { reading.level = usesLocalScale ? .acceptable : .good }
        else if ms >= limits.excellent { reading.level = .good }

        reading.latencyPenalty = reading.level == .good && usesLocalScale ? 0 : reading.level.penalty
        if self == .gateway, let ping = probe.ping {
            let jitter = ping.jitterMilliseconds ?? 0
            let wired = snapshot.interface.kind.lowercased() == "ethernet"
            if ping.lossFraction > 0 { reading.lossPenalty = ping.lossFraction >= 0.5 ? 32 : 18 }
            if jitter >= (wired ? 3 : 15) { reading.jitterPenalty = jitter >= (wired ? 10 : 30) ? 32 : 18 }
            if reading.worst >= 32 { reading.level = .critical }
            else if reading.worst >= 18 { reading.level = .degraded }
        }
        if usesLocalScale {
            reading.score = switch reading.level {
            case .excellent: 100
            case .good: 95
            case .acceptable: 85
            case .degraded: 60
            case .critical: 25
            case .unknown: nil
            }
        } else {
            reading.score = Int(max(0, 100 - ms / limits.critical * 70).rounded())
        }
        return reading
    }

    func rate(_ current: NetworkSnapshot, baseline: NetworkBaseline) -> ProbeRating {
        let now = reading(current)
        let prior = baseline.recent.map(reading)
        let failed = observation(in: current).state == .failed
        // Confirm the same type of impairment in two of the latest three cycles.
        // An unrelated dropped packet must not turn a single slow RTT into a trend.
        func supported(_ key: KeyPath<ProbeReading, Int>) -> Int {
            let penalty = now[keyPath: key]
            let previous = prior.map { $0[keyPath: key] }.max() ?? 0
            return min(penalty, max(5, previous))
        }
        let points = failed ? 32 : max(supported(\.latencyPenalty), supported(\.lossPenalty), supported(\.jitterPenalty))
        let transient = now.level.isImpaired && points <= 5
        let card = ComponentHealth(id: id, title: title, score: now.score, level: now.level,
                                   summary: now.summary, deduction: points, awaitingConfirmation: transient)
        return ProbeRating(card: card, transient: transient, loss: now.lossPenalty > 0, unstable: now.jitterPenalty > 0)
    }
}

private struct ProbeReading {
    var level: HealthLevel
    var score: Int?
    let summary: String
    var latencyPenalty = 0
    var lossPenalty = 0
    var jitterPenalty = 0
    var worst: Int { max(latencyPenalty, lossPenalty, jitterPenalty) }
}

struct ProbeRating {
    let card: ComponentHealth
    let transient: Bool
    let loss: Bool
    let unstable: Bool

    var impaired: Bool { card.level.isImpaired }
    var confirmed: Bool { impaired && !transient }
}

extension HealthLevel {
    var isImpaired: Bool { self == .degraded || self == .critical }

    var penalty: Int {
        switch self {
        case .excellent, .unknown: 0
        case .good, .acceptable: 5
        case .degraded: 18
        case .critical: 32
        }
    }
}
