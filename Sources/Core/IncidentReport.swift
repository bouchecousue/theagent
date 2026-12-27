import Foundation

/// Only format dates, measured numbers and known states. Saved diagnostics,
/// probe details and network metadata can all contain private information.
enum IncidentReport {
    static func text(incident: IncidentRecord, measurements: [NetworkSnapshot]) -> String {
        var ids = Set(incident.snapshotIDs)
        let samples = measurements.filter { sample in
            if let end = incident.endedAt, sample.capturedAt > end { return false }
            return ids.remove(sample.id) != nil
        }.sorted { $0.capturedAt < $1.capturedAt }

        let date = DateFormatter()
        date.locale = Locale(identifier: "en_US_POSIX")
        date.dateFormat = "yyyy-MM-dd HH:mm:ss XXX"
        let end = incident.endedAt.map(date.string) ?? label("active")
        var lines = [label("title"), "\(label("capture")) · \(date.string(from: incident.startedAt)) → \(end)"]
        if let first = samples.first, let last = samples.last {
            let from = date.string(from: first.capturedAt)
            let to = date.string(from: last.capturedAt)
            lines.append("\(label("window")) · \(from == to ? from : from + " → " + to) · \(count(samples.count))")
        }
        if !incident.isActive {
            var result = label("missing")
            if let assessment = incident.finalAssessment {
                result = assessment.level == .unknown || !(0...100).contains(assessment.score)
                    ? label("inconclusive") : "\(assessment.level.label) (\(assessment.score)/100)"
            }
            lines.append("\(label("closing")) · \(result)")
        }

        let before = samples.prefix { $0.capturedAt < incident.startedAt }.count
        let series = readings(samples)
        if before < samples.count {
            let latest = series.compactMap { metric -> String? in
                guard let reading = metric.values.last, reading.state != .notApplicable else { return nil }
                return "\(metric.name) \(reading.description)"
            }
            lines.append(([label("last")] + latest).joined(separator: " · "))
            let recovered = series.filter {
                $0.values.last?.state == .normal && $0.values.contains { $0.state == .degraded || $0.state == .failed }
            }.map(\.name)
            if !recovered.isEmpty {
                lines.append("\(label("recovered")) · " + recovered.joined(separator: ", "))
            }
        }

        for (key, range) in [("before", 0..<before), ("during", before..<samples.count)] {
            lines += ["", "\(label(key)) · \(count(range.count))"]
            guard !range.isEmpty else { continue }
            let offline = samples[range].filter { $0.pathStatus == "unsatisfied" }.count
            if offline > 0 { lines.append("\(label("noPath")) · \(offline)/\(range.count)") }
            for metric in series {
                let values = metric.values[range]
                guard values.contains(where: { $0.state != .notApplicable }) else { continue }
                lines.append("• " + metric.name + " · " + summary(values))
            }
        }
        return (lines + ["", label("limits")]).joined(separator: "\n")
    }

    private struct Reading {
        enum State { case normal, degraded, failed, unavailable, notApplicable }
        let state: State
        var value: Double?
        var ping: PingStatistics?
        var unit = "ms"

        var description: String {
            if let value { return "\(number(value)) \(unit)" }
            return state == .failed ? L10n.text("Échec") : label("missing")
        }
    }

    private static func readings(_ samples: [NetworkSnapshot]) -> [(name: String, values: [Reading])] {
        let wifi = samples.map { sample -> Reading in
            guard sample.isWiFi else { return Reading(state: .notApplicable) }
            guard let radio = sample.wifi, let rssi = radio.rssi, (-150...0).contains(rssi) else {
                return Reading(state: .unavailable)
            }
            let impaired = WiFiScoreBreakdown.calculate(radio)?.level.isImpaired == true
            return Reading(state: impaired ? .degraded : .normal, value: Double(rssi), unit: "dBm")
        }
        func probe(_ kind: ProbeKind, _ key: KeyPath<NetworkSnapshot, ProbeObservation>) -> [Reading] {
            samples.map { sample in
                let observation = sample[keyPath: key]
                let ping = kind == .gateway ? observation.ping : nil
                if observation.state == .failed { return Reading(state: .failed, ping: ping) }
                guard observation.state == .measured, let ms = observation.latencyMilliseconds,
                      ms.isFinite, ms >= 0 else { return Reading(state: .unavailable, ping: ping) }
                // Use the app's per-reading thresholds, without inferring a trend.
                let rating = kind.rate(sample, baseline: NetworkBaseline(current: sample, history: []))
                return Reading(state: rating.impaired ? .degraded : .normal, value: ms, ping: ping)
            }
        }
        var result = [(L10n.text("Passerelle"), probe(.gateway, \.gateway)),
                      ("DNS", probe(.dns, \.dns)), ("HTTPS IPv4", probe(.internet, \.internet))]
        if wifi.contains(where: { $0.state != .notApplicable }) {
            result.insert((label("wifi"), wifi), at: 0)
        }
        return result
    }

    private static func summary(_ readings: ArraySlice<Reading>) -> String {
        var parts: [String] = []
        let values = readings.compactMap(\.value)
        if let low = values.min(), let high = values.max(), let unit = readings.first(where: { $0.value != nil })?.unit {
            let range = low == high ? number(low) : "\(number(low))…\(number(high))"
            parts.append("\(range) \(unit)")
        }
        for (state, key) in [(Reading.State.degraded, "degraded"), (.failed, "failed"), (.unavailable, "unavailable")] {
            let total = readings.filter { $0.state == state }.count
            if total > 0 {
                let noun = label(key + (total == 1 ? ".one" : ".many"))
                parts.append("\(total) \(noun)")
            }
        }
        var sent = 0, missing = 0
        for ping in readings.compactMap(\.ping) where (1...3).contains(ping.sent) && (0...ping.sent).contains(ping.received) {
            sent += ping.sent
            missing += ping.sent - ping.received
        }
        if sent > 0 { parts.append("\(label("loss")) \(missing)/\(sent)") }
        return parts.joined(separator: " · ")
    }

    private static func label(_ key: String) -> String {
        NSLocalizedString(key, tableName: "Report", bundle: .main, comment: "")
    }

    private static func count(_ value: Int) -> String {
        L10n.count(value, singularKey: "%d mesure", pluralKey: "%d mesures")
    }

    private static func number(_ value: Double) -> String {
        value.formatted(.number.precision(.fractionLength(0...2)))
    }
}
