import Foundation

struct WiFiScoreBreakdown: Equatable, Sendable {
    let score: Int
    let level: HealthLevel
    let signalScore: Int?
    let signalToNoiseScore: Int?
    let physicalRateScore: Int?

    static func calculate(_ wifi: WiFiObservation) -> WiFiScoreBreakdown? {
        let signal = wifi.rssi.map {
            Int((clamp(Double($0 + 85) / 35) * 100).rounded())
        }
        let signalToNoise = wifi.signalToNoise.map {
            Int((clamp(Double($0 - 10) / 30) * 100).rounded())
        }
        let physicalRate = wifi.transmitRateMbps.flatMap { rate -> Int? in
            guard rate > 0 else { return nil }
            let minimum = log2(25.0)
            let maximum = log2(1_200.0)
            return Int((clamp((log2(rate) - minimum) / (maximum - minimum)) * 100).rounded())
        }

        let inputs: [(Int?, Double)] = [
            (signal, 0.45),
            (signalToNoise, 0.35),
            (physicalRate, 0.20),
        ]
        let available = inputs.compactMap { score, weight in score.map { (Double($0), weight) } }
        guard !available.isEmpty else { return nil }
        let totalWeight = available.reduce(0) { $0 + $1.1 }
        let score = Int((available.reduce(0) { $0 + $1.0 * $1.1 } / totalWeight).rounded())
        let level: HealthLevel = switch score {
        case 85...100: .excellent
        case 65..<85: .good
        case 40..<65: .degraded
        default: .critical
        }
        return WiFiScoreBreakdown(
            score: score,
            level: level,
            signalScore: signal,
            signalToNoiseScore: signalToNoise,
            physicalRateScore: physicalRate
        )
    }

    private static func clamp(_ value: Double) -> Double {
        min(1, max(0, value))
    }
}
