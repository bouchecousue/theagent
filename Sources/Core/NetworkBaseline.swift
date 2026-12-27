import Foundation

extension NetworkSnapshot {
    // CoreWLAN can return no observation when access to the SSID is denied.
    var isWiFi: Bool {
        switch interface.kind.lowercased() {
        case "wi-fi", "wi‑fi", "wi‐fi", "wifi", "wi fi": true
        default: false
        }
    }
}

struct NetworkBaseline: Sendable {
    let recent: [NetworkSnapshot]
    let gatewayLatency: Double?
    let dnsLatency: Double?
    let internetLatency: Double?
    let gatewaySampleCount: Int

    init(current: NetworkSnapshot, history: [NetworkSnapshot]) {
        let context = NetworkContext(current)
        var previous: [NetworkSnapshot] = []
        var contiguous = true
        var lastSample = current.capturedAt
        var gateway: [Double] = []
        var dns: [Double] = []
        var internet: [Double] = []

        // LocalHistoryStore supplies chronological history. Only the two immediately
        // preceding observations can confirm an incident, including failed probes.
        // Older visits to an identified network can still establish its baseline.
        for sample in history.reversed() where sample.id != current.id {
            let age = current.capturedAt.timeIntervalSince(sample.capturedAt)
            guard age >= 0 else { continue }
            let candidate = NetworkContext(sample)
            let sameNetwork = context.matches(candidate)
            let sameSession = context.continuesAnonymously(candidate)
            if contiguous {
                if age <= 120 && (sameNetwork || sameSession) {
                    previous.append(sample)
                    contiguous = previous.count < 2
                } else {
                    contiguous = false
                }
            }
            if context.isIdentified {
                guard sameNetwork, sample.pathStatus == "satisfied" else { continue }
            } else {
                // With no network identifier, never join separate visits by router IP.
                // Require a continuous session with a stable local interface address.
                guard sameSession, NetworkContext.mac(context.interface.hardwareAddress) != nil,
                      sample.pathStatus == "satisfied",
                      lastSample.timeIntervalSince(sample.capturedAt) <= 120 else { break }
                lastSample = sample.capturedAt
            }

            // Do not learn from the outage being diagnosed. Each probe otherwise
            // has its own 120 valid readings, bounded by the collectors' timeouts.
            if age <= 120 && (sample.gateway.state == .failed || sample.dns.state == .failed
                || sample.internet.state == .failed) { continue }
            Self.record(sample.gateway, limit: 1_000, in: &gateway)
            Self.record(sample.dns, limit: 3_000, in: &dns)
            Self.record(sample.internet, limit: 8_000, in: &internet)
            if gateway.count == 120 && dns.count == 120 && internet.count == 120 { break }
        }

        recent = previous.reversed()
        gatewaySampleCount = gateway.count
        gatewayLatency = Self.median(gateway)
        dnsLatency = Self.median(dns)
        internetLatency = Self.median(internet)
    }

    private static func record(_ probe: ProbeObservation, limit: Double, in readings: inout [Double]) {
        guard readings.count < 120, probe.state == .measured,
              let value = probe.latencyMilliseconds, value.isFinite, (0...limit).contains(value) else { return }
        // Keep partial bursts in recent for loss detection. Their median only
        // represents the packets that made it back and can bias the reference.
        if let ping = probe.ping, ping.sent <= 0 || ping.received != ping.sent { return }
        readings.append(value)
    }

    private static func median(_ values: [Double]) -> Double? {
        guard !values.isEmpty else { return nil }
        let sorted = values.sorted()
        let middle = sorted.count / 2
        return sorted.count.isMultiple(of: 2) ? (sorted[middle - 1] + sorted[middle]) / 2 : sorted[middle]
    }
}

private struct NetworkContext {
    let interface: InterfaceObservation
    let kind: String
    let proxy: Bool
    let ssid: String?
    let bssid: String?
    let gatewayMAC: String?
    let gatewayAddress: String?

    init(_ snapshot: NetworkSnapshot) {
        interface = snapshot.interface
        let wireless = snapshot.isWiFi
        kind = wireless ? "wifi" : interface.kind.lowercased()
        proxy = snapshot.proxyEnabled
        let identity = snapshot.networkIdentity
        ssid = wireless ? Self.name(snapshot.wifi?.ssid) ?? Self.name(identity?.wifiSSID) : nil
        bssid = wireless && ssid == nil ? Self.mac(snapshot.wifi?.bssid) ?? Self.mac(identity?.wifiBSSID) : nil
        gatewayMAC = Self.mac(identity?.gatewayMAC)
        gatewayAddress = snapshot.gatewayAddress ?? identity?.gatewayAddress
    }

    // SSIDs are case-sensitive. A named Wi-Fi may roam between APs. A known
    // gateway MAC distinguishes sites sharing an SSID and private address.
    // With no SSID, only a BSSID or gateway MAC can identify a previous visit.
    var isIdentified: Bool { ssid != nil || bssid != nil || gatewayMAC != nil }

    func matches(_ other: Self) -> Bool {
        guard isIdentified, sameRoute(as: other), ssid == other.ssid, bssid == other.bssid,
              gatewayMAC == other.gatewayMAC else { return false }
        return gatewayMAC != nil || gatewayAddress == other.gatewayAddress
    }

    // A private gateway IP alone is never a historical key. For a short run of
    // consecutive samples we can also require the same interface and local IPs.
    func continuesAnonymously(_ other: Self) -> Bool {
        guard !isIdentified, !other.isIdentified, sameRoute(as: other),
              let name = interface.name, !name.isEmpty, name == other.interface.name,
              let gatewayAddress, !gatewayAddress.isEmpty, gatewayAddress == other.gatewayAddress,
              interface.hardwareAddress == other.interface.hardwareAddress else { return false }
        if !interface.ipv4Addresses.isEmpty || !other.interface.ipv4Addresses.isEmpty {
            return interface.ipv4Addresses == other.interface.ipv4Addresses
        }
        return !interface.ipv6Addresses.isEmpty && interface.ipv6Addresses == other.interface.ipv6Addresses
    }

    private func sameRoute(as other: Self) -> Bool {
        kind == other.kind && proxy == other.proxy && interface.vpnDetected == other.interface.vpnDetected
            && (!interface.vpnDetected || interface.name == other.interface.name)
    }

    private static func name(_ value: String?) -> String? {
        guard let value, !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              value != "<redacted>", value != "<unknown ssid>" else { return nil }
        return value
    }

    static func mac(_ value: String?) -> String? {
        guard let value, !value.isEmpty else { return nil }
        let normalized = value.lowercased().replacingOccurrences(of: "-", with: ":")
        switch normalized {
        case "00:00:00:00:00:00", "02:00:00:00:00:00", "ff:ff:ff:ff:ff:ff": return nil
        default: return normalized
        }
    }
}
