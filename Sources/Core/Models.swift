import Foundation

enum MeasurementState: String, Codable, Equatable, Sendable {
    case measured
    case unavailable
    case failed
    case notApplicable
}

struct WiFiObservation: Codable, Equatable, Sendable {
    let ssid: String?
    let bssid: String?
    let rssi: Int?
    let noise: Int?
    let transmitRateMbps: Double?
    let channel: Int?
    let band: String?

    init(
        ssid: String?,
        bssid: String? = nil,
        rssi: Int?,
        noise: Int?,
        transmitRateMbps: Double?,
        channel: Int?,
        band: String?
    ) {
        self.ssid = ssid
        self.bssid = bssid
        self.rssi = rssi
        self.noise = noise
        self.transmitRateMbps = transmitRateMbps
        self.channel = channel
        self.band = band
    }

    var signalToNoise: Int? {
        guard let rssi, let noise else { return nil }
        return rssi - noise
    }
}

struct InterfaceObservation: Codable, Equatable, Sendable {
    let name: String?
    let kind: String
    let hardwareAddress: String?
    let ipv4Addresses: [String]
    let ipv6Addresses: [String]
    let receivedBytes: UInt64?
    let transmittedBytes: UInt64?
    let vpnDetected: Bool

    var localizedKind: String { L10n.text(kind) }

    init(
        name: String?,
        kind: String,
        hardwareAddress: String? = nil,
        ipv4Addresses: [String],
        ipv6Addresses: [String],
        receivedBytes: UInt64?,
        transmittedBytes: UInt64?,
        vpnDetected: Bool
    ) {
        self.name = name
        self.kind = kind
        self.hardwareAddress = hardwareAddress
        self.ipv4Addresses = ipv4Addresses
        self.ipv6Addresses = ipv6Addresses
        self.receivedBytes = receivedBytes
        self.transmittedBytes = transmittedBytes
        self.vpnDetected = vpnDetected
    }
}

enum LinkDiscoveryProtocol: String, Codable, Sendable {
    case lldp = "LLDP"
    case cdp = "CDP"
}

struct NetworkNeighborObservation: Codable, Equatable, Identifiable, Sendable {
    let id: String
    let discoveryProtocol: LinkDiscoveryProtocol
    let systemName: String?
    let chassisID: String?
    let portID: String?
    let platform: String?
    let managementAddress: String?
    let sourceMAC: String?
    let vendor: String?
    let capturedAt: Date
}

struct NetworkIdentityObservation: Codable, Equatable, Identifiable, Sendable {
    let id: String
    let displayName: String
    let connectionKind: String
    let interfaceName: String?
    let localMAC: String?
    let wifiSSID: String?
    let wifiBSSID: String?
    let wifiVendor: String?
    let gatewayAddress: String?
    let gatewayMAC: String?
    let gatewayVendor: String?
    let neighbors: [NetworkNeighborObservation]
    let observedAt: Date

    // Localize generated names on display, never SSIDs or vendor names.
    var localizedDisplayName: String {
        displayName(in: .current)
    }

    func displayName(in strings: DiagnosticStrings) -> String {
        if displayName == wifiSSID { return displayName }
        let kind = strings.text(connectionKind)
        if let gatewayVendor, displayName == "\(gatewayVendor) · \(connectionKind)" {
            return "\(gatewayVendor) · \(kind)"
        }
        let prefix = "Réseau \(connectionKind)"
        guard displayName == prefix || displayName.hasPrefix(prefix + " · ") else { return displayName }
        return strings.format("Réseau %@", kind) + displayName.dropFirst(prefix.count)
    }

    var connectionSummary: String {
        if connectionKind == "Wi‑Fi", let wifiSSID, !wifiSSID.isEmpty {
            return "Wi‑Fi · \(wifiSSID)"
        }
        return [L10n.text(connectionKind), interfaceName].compactMap { $0 }.joined(separator: " · ")
    }
}

struct PingStatistics: Codable, Equatable, Sendable {
    let sent: Int
    let received: Int
    /// Median absolute deviation of the returned round trips in this burst.
    let jitterMilliseconds: Double?

    var lossFraction: Double {
        guard sent > 0 else { return 0 }
        return max(0, min(1, 1 - Double(received) / Double(sent)))
    }
}

struct ProbeObservation: Codable, Equatable, Sendable {
    let state: MeasurementState
    let latencyMilliseconds: Double?
    let detail: String?

    // A missing series is expected for old snapshots and non-ICMP probes.
    var ping: PingStatistics? = nil

    static func measured(_ latency: Double, detail: String? = nil) -> ProbeObservation {
        ProbeObservation(state: .measured, latencyMilliseconds: latency, detail: detail)
    }

    static func failed(_ detail: String) -> ProbeObservation {
        ProbeObservation(state: .failed, latencyMilliseconds: nil, detail: detail)
    }

    static func unavailable(_ detail: String) -> ProbeObservation {
        ProbeObservation(state: .unavailable, latencyMilliseconds: nil, detail: detail)
    }
}

struct InternetFamilyObservation: Codable, Equatable, Sendable {
    let state: MeasurementState
    let publicAddress: String?
    let latencyMilliseconds: Double?
    let asn: Int?
    let operatorName: String?
    let routedPrefix: String?
    let detail: String?

    var operatorSummary: String? {
        switch (operatorName, asn) {
        case let (name?, number?): "\(name) · AS\(number)"
        case let (name?, nil): name
        case let (nil, number?): "AS\(number)"
        case (nil, nil): nil
        }
    }
}

struct PublicInternetObservation: Codable, Equatable, Sendable {
    let ipv4: InternetFamilyObservation
    let ipv6: InternetFamilyObservation
}

struct NetworkSnapshot: Codable, Equatable, Identifiable, Sendable {
    let id: UUID
    let capturedAt: Date
    let pathStatus: String
    let interface: InterfaceObservation
    let wifi: WiFiObservation?
    let networkIdentity: NetworkIdentityObservation?
    let gatewayAddress: String?
    let gateway: ProbeObservation
    let dns: ProbeObservation
    let internet: ProbeObservation
    let publicInternet: PublicInternetObservation?
    let proxyEnabled: Bool
    let constrained: Bool
    let expensive: Bool
    let thermalState: String

    init(
        id: UUID = UUID(),
        capturedAt: Date = Date(),
        pathStatus: String,
        interface: InterfaceObservation,
        wifi: WiFiObservation?,
        networkIdentity: NetworkIdentityObservation? = nil,
        gatewayAddress: String?,
        gateway: ProbeObservation,
        dns: ProbeObservation,
        internet: ProbeObservation,
        publicInternet: PublicInternetObservation? = nil,
        proxyEnabled: Bool,
        constrained: Bool,
        expensive: Bool,
        thermalState: String
    ) {
        self.id = id
        self.capturedAt = capturedAt
        self.pathStatus = pathStatus
        self.interface = interface
        self.wifi = wifi
        self.networkIdentity = networkIdentity
        self.gatewayAddress = gatewayAddress
        self.gateway = gateway
        self.dns = dns
        self.internet = internet
        self.publicInternet = publicInternet
        self.proxyEnabled = proxyEnabled
        self.constrained = constrained
        self.expensive = expensive
        self.thermalState = thermalState
    }
}

enum AppSection: String, CaseIterable, Identifiable, Sendable {
    case overview
    case history
    case incidents
    case privacy

    var id: String { rawValue }
}

enum HealthLevel: String, Codable, Sendable {
    case excellent
    case good
    case acceptable
    case degraded
    case critical
    case unknown

    var label: String {
        switch self {
        case .excellent: L10n.text("Excellent")
        case .good: L10n.text("Correct")
        case .acceptable: L10n.text("Acceptable")
        case .degraded: L10n.text("Dégradé")
        case .critical: L10n.text("Critique")
        case .unknown: L10n.text("Non mesuré")
        }
    }
}

struct ComponentHealth: Codable, Equatable, Identifiable, Sendable {
    let id: String
    let title: String
    let score: Int?
    let level: HealthLevel
    let summary: String
    // Nil for incidents recorded before 1.0.7.
    var deduction: Int? = nil
    var awaitingConfirmation: Bool? = nil
}

struct DiagnosticEvidence: Codable, Equatable, Identifiable, Sendable {
    let id: UUID
    let label: String
    let value: String
    let interpretation: String

    init(id: UUID = UUID(), label: String, value: String, interpretation: String) {
        self.id = id
        self.label = label
        self.value = value
        self.interpretation = interpretation
    }
}

enum FindingSeverity: String, Codable, Sendable {
    case information
    case warning
    case critical
}

struct DiagnosticFinding: Codable, Equatable, Sendable {
    let title: String
    let explanation: String
    let confidence: Int?
    let severity: FindingSeverity
    let evidence: [DiagnosticEvidence]
    let nextAction: String
}

struct HealthAssessment: Codable, Equatable, Sendable {
    let score: Int
    let level: HealthLevel
    let components: [ComponentHealth]
    let finding: DiagnosticFinding
    var gatewayReferenceMilliseconds: Double? = nil
    var pathDeduction: Int? = nil
    var thermalDeduction: Int? = nil
}

struct IncidentRecord: Codable, Equatable, Identifiable, Sendable {
    let id: UUID
    let startedAt: Date
    var endedAt: Date?
    var snapshotIDs: [UUID]
    var finalAssessment: HealthAssessment?

    var isActive: Bool { endedAt == nil }
}

struct LocalArchive: Codable, Equatable, Sendable {
    var snapshots: [NetworkSnapshot]
    var incidents: [IncidentRecord]

    static let empty = LocalArchive(snapshots: [], incidents: [])
}

struct DiagnosticExport: Codable, Sendable {
    let generatedAt: Date
    let product: String
    let privacy: String
    let probeEndpoints: [String]
    let coverageLimits: [String]
    let archive: LocalArchive
}

struct IncidentDiagnosticExport: Codable, Sendable {
    let generatedAt: Date
    let product: String
    let incident: IncidentRecord
    let measurements: [NetworkSnapshot]
}
