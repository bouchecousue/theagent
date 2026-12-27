import Darwin
import Foundation

enum GatewayPing {
    private static let count = 3

    static func probe(address: String?) async -> ProbeObservation {
        // A default route can point to an interface (e.g. link#…) instead of a gateway.
        var ipv4 = in_addr()
        guard let address, !address.utf8.contains(0), inet_pton(AF_INET, address, &ipv4) == 1 else {
            return .unavailable("Passerelle non déterminée")
        }
        let result = await ProcessRunner.run(
            executable: "/sbin/ping",
            arguments: ["-n", "-c", String(count), "-i", "0.25", "-W", "1000", "-t", "3", address],
            timeout: 4
        )
        return observation(from: result)
    }

    static func observation(from result: ProcessResult) -> ProbeObservation {
        if result.timedOut { return .unavailable("Délai de la sonde ICMP dépassé") }
        // macOS ping exits with 2 for no replies. Local socket/send errors can
        // also be accompanied by a misleading "100% packet loss" summary.
        let lines = result.output.split(whereSeparator: \.isNewline)
        guard result.status == 0 || result.status == 2,
              !lines.contains(where: { $0.hasPrefix("ping:") }) else {
            return .unavailable("La sonde ICMP locale n’a pas pu s’exécuter")
        }
        guard let summary = lines.first(where: { $0.contains(" transmitted,") }),
              let counts = summary.firstMatch(of: #/^(\d+) packets? transmitted, (\d+) packets? received\b/#),
              let sent = Int(counts.1), let received = Int(counts.2),
              (1...count).contains(sent), (0...sent).contains(received) else {
            return .unavailable("Réponse reçue, durée non interprétable")
        }
        guard sent == count else { return .unavailable("Délai de la sonde ICMP dépassé") }
        if received == 0 {
            return ProbeObservation(
                state: .failed,
                latencyMilliseconds: nil,
                detail: "La passerelle ne répond pas à cette sonde ICMP ; un filtrage reste possible",
                ping: PingStatistics(sent: sent, received: 0, jitterMilliseconds: nil)
            )
        }

        var samples: [Int: Double] = [:]
        for line in lines where !line.contains("DUP!") {
            guard let reply = line.firstMatch(of: #/\bicmp_seq=(\d+)\b.*\btime=(\d+(?:\.\d+)?)\s+ms\b/#),
                  let sequence = Int(reply.1), (0..<sent).contains(sequence), samples[sequence] == nil,
                  let rtt = Double(reply.2), rtt.isFinite else { continue }
            samples[sequence] = rtt
        }
        // -W may count a late reply in the summary without printing its RTT.
        // Keep the actual reply count separate from the usable timing samples.
        let times = Array(samples.values)
        guard !times.isEmpty, times.count <= received else {
            return ProbeObservation(
                state: .unavailable,
                latencyMilliseconds: nil,
                detail: summary.contains("out of wait time")
                    ? "Délai de la sonde ICMP dépassé" : "Réponse reçue, durée non interprétable",
                ping: PingStatistics(sent: sent, received: received, jitterMilliseconds: nil)
            )
        }
        let latency = median(times)
        // Median absolute deviation resists one slow reply in a three-packet burst.
        let jitter = times.count >= 2 ? median(times.map { abs($0 - latency) }) : nil
        return ProbeObservation(
            state: .measured,
            latencyMilliseconds: latency,
            detail: times.count == sent ? "Réponses ICMP reçues" : "Réponses ICMP partielles",
            ping: PingStatistics(sent: sent, received: received, jitterMilliseconds: jitter)
        )
    }

    private static func median(_ values: [Double]) -> Double {
        let sorted = values.sorted()
        let middle = sorted.count / 2
        return sorted.count.isMultiple(of: 2)
            ? (sorted[middle - 1] + sorted[middle]) / 2
            : sorted[middle]
    }
}
