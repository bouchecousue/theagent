import Foundation
import Darwin

public enum AddressFamily: String, Codable, CaseIterable, Identifiable, Sendable {
    case ipv4
    case ipv6

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .ipv4: "IPv4"
        case .ipv6: "IPv6"
        }
    }
}

public enum ProbeStatus: String, Codable, Sendable {
    case success
    case unavailable
    case failed
}

public enum DiagnosticVerdict: String, Codable, Sendable {
    case healthy
    case degraded
    case offline

    public var title: String {
        switch self {
        case .healthy: "Connexion fonctionnelle"
        case .degraded: "Connexion partiellement fonctionnelle"
        case .offline: "Connexion indisponible"
        }
    }
}

public struct LatencyStatistics: Codable, Equatable, Sendable {
    public let minimumMilliseconds: Double
    public let medianMilliseconds: Double
    public let maximumMilliseconds: Double
    public let jitterMilliseconds: Double

    public init?(samples: [Double]) {
        guard !samples.isEmpty, samples.allSatisfy({ $0.isFinite && $0 >= 0 }) else {
            return nil
        }
        let sorted = samples.sorted()
        minimumMilliseconds = sorted[0]
        maximumMilliseconds = sorted[sorted.count - 1]
        if sorted.count.isMultiple(of: 2) {
            medianMilliseconds = (sorted[sorted.count / 2 - 1] + sorted[sorted.count / 2]) / 2
        } else {
            medianMilliseconds = sorted[sorted.count / 2]
        }
        let differences = zip(samples, samples.dropFirst()).map { abs($1 - $0) }
        jitterMilliseconds = differences.isEmpty
            ? 0
            : differences.reduce(0, +) / Double(differences.count)
    }
}

public struct EdgeContext: Codable, Equatable, Sendable {
    public let ipAddress: String
    public let observedFamily: AddressFamily
    public let asn: Int?
    public let organization: String?
    public let pointOfPresence: String?
    public let httpProtocol: String?
    public let tlsVersion: String?
    public let routedPrefix: String?
    public let asnSource: String?
    public let organizationSource: String?
    public let registration: ASNRegistration?
    public let routingRegistry: String?

    public init(
        ipAddress: String,
        observedFamily: AddressFamily,
        asn: Int? = nil,
        organization: String? = nil,
        pointOfPresence: String? = nil,
        httpProtocol: String? = nil,
        tlsVersion: String? = nil,
        routedPrefix: String? = nil,
        asnSource: String? = nil,
        organizationSource: String? = nil,
        registration: ASNRegistration? = nil,
        routingRegistry: String? = nil
    ) {
        self.ipAddress = ipAddress
        self.observedFamily = observedFamily
        self.asn = asn
        self.organization = organization
        self.pointOfPresence = pointOfPresence
        self.httpProtocol = httpProtocol
        self.tlsVersion = tlsVersion
        self.routedPrefix = routedPrefix
        self.asnSource = asnSource
        self.organizationSource = organizationSource
        self.registration = registration
        self.routingRegistry = routingRegistry
    }
}

public struct FamilyDiagnostic: Codable, Equatable, Identifiable, Sendable {
    public let family: AddressFamily
    public let status: ProbeStatus
    public let attempts: Int
    public let failures: Int
    public let latency: LatencyStatistics?
    public let context: EdgeContext?
    public let message: String

    public var id: String { family.rawValue }

    public init(
        family: AddressFamily,
        status: ProbeStatus,
        attempts: Int,
        failures: Int,
        latency: LatencyStatistics?,
        context: EdgeContext?,
        message: String
    ) {
        self.family = family
        self.status = status
        self.attempts = attempts
        self.failures = failures
        self.latency = latency
        self.context = context
        self.message = message
    }
}

public struct NetworkPathSnapshot: Codable, Equatable, Sendable {
    public enum UnsatisfiedReason: String, Codable, Sendable {
        case notAvailable = "not_available"
        case cellularDenied = "cellular_denied"
        case wifiDenied = "wifi_denied"
        case localNetworkDenied = "local_network_denied"
        case vpnInactive = "vpn_inactive"
        case unknown
    }

    public enum LinkQuality: String, Codable, Sendable {
        case unknown
        case minimal
        case moderate
        case good
    }

    public enum TunnelAssessment: Equatable, Sendable {
        case possible(interfaceNames: [String])
        case notIndicated

        public var label: String {
            switch self {
            case .possible(let interfaceNames):
                "Interface de tunnel présente (\(interfaceNames.joined(separator: ", "))) — usage à confirmer"
            case .notIndicated:
                "Non indiqué par Network.framework"
            }
        }
    }

    public enum Status: String, Codable, Sendable {
        case satisfied
        case unsatisfied
        case requiresConnection
        case unknown
    }

    public enum InterfaceKind: String, Codable, Sendable {
        case wifi
        case cellular
        case ethernet
        case loopback
        case other

        public var label: String {
            switch self {
            case .wifi: "Wi‑Fi"
            case .cellular: "Cellulaire"
            case .ethernet: "Ethernet"
            case .loopback: "Boucle locale"
            case .other: "Autre"
            }
        }
    }

    public let status: Status
    public let interface: InterfaceKind
    public let interfaceNames: [String]
    public let supportsIPv4: Bool
    public let supportsIPv6: Bool
    public let supportsDNS: Bool
    public let isExpensive: Bool
    public let isConstrained: Bool
    /// Gateway endpoints reported by Network.framework for this path. A nil
    /// value means that the report predates this field; an empty array means
    /// the public API returned no displayable gateway.
    public let gatewayEndpoints: [String]?
    public let unsatisfiedReason: UnsatisfiedReason?
    /// Available only when the running OS exposes NWPath.LinkQuality.
    public let linkQuality: LinkQuality?
    /// Available only when the running OS exposes NWPath.isUltraConstrained.
    public let isUltraConstrained: Bool?

    public init(
        status: Status,
        interface: InterfaceKind,
        interfaceNames: [String] = [],
        supportsIPv4: Bool,
        supportsIPv6: Bool,
        supportsDNS: Bool,
        isExpensive: Bool,
        isConstrained: Bool,
        gatewayEndpoints: [String]? = nil,
        unsatisfiedReason: UnsatisfiedReason? = nil,
        linkQuality: LinkQuality? = nil,
        isUltraConstrained: Bool? = nil
    ) {
        self.status = status
        self.interface = interface
        self.interfaceNames = interfaceNames
        self.supportsIPv4 = supportsIPv4
        self.supportsIPv6 = supportsIPv6
        self.supportsDNS = supportsDNS
        self.isExpensive = isExpensive
        self.isConstrained = isConstrained
        self.gatewayEndpoints = gatewayEndpoints.map(Self.boundedPathValues)
        self.unsatisfiedReason = status == .satisfied ? nil : unsatisfiedReason
        self.linkQuality = linkQuality
        self.isUltraConstrained = isUltraConstrained
    }

    public static let unavailable = NetworkPathSnapshot(
        status: .unknown,
        interface: .other,
        supportsIPv4: false,
        supportsIPv6: false,
        supportsDNS: false,
        isExpensive: false,
        isConstrained: false
    )

    public var displayInterfaceNames: [String] {
        interfaceNames.prefix(16).compactMap { rawName in
            let forbidden = CharacterSet.controlCharacters.union(
                CharacterSet(charactersIn: "\u{202A}\u{202B}\u{202C}\u{202D}\u{202E}\u{2066}\u{2067}\u{2068}\u{2069}")
            )
            let cleaned = rawName.filter { character in
                character.unicodeScalars.allSatisfy { !forbidden.contains($0) }
            }
            let trimmed = cleaned.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return nil }
            return String(trimmed.prefix(128))
        }
    }

    public var tunnelAssessment: TunnelAssessment {
        let prefixes = ["utun", "ipsec", "ppp", "tun", "tap"]
        let tunnelNames = displayInterfaceNames.filter { name in
            let lowercased = name.lowercased()
            return prefixes.contains(where: lowercased.hasPrefix)
        }
        return tunnelNames.isEmpty
            ? .notIndicated
            : .possible(interfaceNames: tunnelNames)
    }

    private static func boundedPathValues(_ values: [String]) -> [String] {
        var seen = Set<String>()
        var result: [String] = []
        for rawValue in values {
            let trimmed = rawValue.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty,
                  trimmed.count <= 128,
                  trimmed.unicodeScalars.allSatisfy({ scalar in
                      CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789.-_:%")
                          .contains(scalar)
                  }),
                  seen.insert(trimmed.lowercased()).inserted else {
                continue
            }
            result.append(trimmed)
            if result.count == 8 { break }
        }
        return result.sorted {
            $0.localizedStandardCompare($1) == .orderedAscending
        }
    }
}

public struct PathConsistencyNote: Equatable, Identifiable, Sendable {
    public enum Kind: String, Sendable {
        case probeSucceededWithoutPathSupport
        case pathSupportWithoutProbe
    }

    public let family: AddressFamily
    public let kind: Kind

    public var id: String { "\(family.rawValue)-\(kind.rawValue)" }

    public var message: String {
        switch kind {
        case .probeSucceededWithoutPathSupport:
            "La sonde \(family.label) a répondu alors que Network.framework n’annonçait pas cette famille."
        case .pathSupportWithoutProbe:
            "Network.framework annonce \(family.label), mais la sonde dédiée n’était pas exploitable."
        }
    }
}

public struct WebSocketDiagnostic: Codable, Equatable, Sendable {
    public enum Execution: String, Codable, Sendable {
        case completed
        case timeout
        case error
        case notRun = "not_run"
    }

    public let execution: Execution
    public let roundTripMilliseconds: Double?

    public init(
        execution: Execution,
        roundTripMilliseconds: Double? = nil
    ) {
        if execution == .completed,
           let roundTripMilliseconds,
           roundTripMilliseconds.isFinite,
           (0...120_000).contains(roundTripMilliseconds) {
            self.execution = .completed
            self.roundTripMilliseconds = roundTripMilliseconds
        } else if execution == .completed {
            self.execution = .error
            self.roundTripMilliseconds = nil
        } else {
            self.execution = execution
            self.roundTripMilliseconds = nil
        }
    }

    public static let notRun = WebSocketDiagnostic(execution: .notRun)
}

public struct ApplicationDNSDiagnostic: Codable, Equatable, Sendable {
    public enum Execution: String, Codable, Sendable {
        case completed
        case timeout
        case error
        case notRun = "not_run"
    }

    public let execution: Execution
    public let hostname: String?
    public let resolvedAddresses: [String]
    public let durationMilliseconds: Double?

    public init(
        execution: Execution,
        hostname: String? = nil,
        resolvedAddresses: [String] = [],
        durationMilliseconds: Double? = nil
    ) {
        let boundedHostname = sanitizedDNSHostname(hostname)
        let boundedDuration = boundedProbeDuration(durationMilliseconds)
        let addresses = Array(Set(resolvedAddresses.compactMap(canonicalIPAddress)))
            .sorted { lhs, rhs in
                let lhsIsIPv6 = lhs.contains(":")
                let rhsIsIPv6 = rhs.contains(":")
                return lhsIsIPv6 == rhsIsIPv6 ? lhs < rhs : !lhsIsIPv6
            }
            .prefix(16)

        if execution == .completed,
           boundedHostname != nil,
           !addresses.isEmpty,
           boundedDuration != nil {
            self.execution = .completed
            self.hostname = boundedHostname
            self.resolvedAddresses = Array(addresses)
            self.durationMilliseconds = boundedDuration
        } else if execution == .completed {
            self.execution = .error
            self.hostname = boundedHostname
            self.resolvedAddresses = []
            self.durationMilliseconds = boundedDuration
        } else {
            self.execution = execution
            self.hostname = boundedHostname
            self.resolvedAddresses = []
            self.durationMilliseconds = execution == .notRun ? nil : boundedDuration
        }
    }

    public static let notRun = ApplicationDNSDiagnostic(execution: .notRun)
}

public struct CaptivePortalDiagnostic: Codable, Equatable, Sendable {
    public enum Execution: String, Codable, Sendable {
        case completed
        case timeout
        case error
        case notRun = "not_run"
    }

    public enum Status: String, Codable, Sendable {
        case notDetected = "not_detected"
        case suspected
        case detected
        case unknown
    }

    public let execution: Execution
    public let status: Status
    public let httpStatusCode: Int?
    public let durationMilliseconds: Double?
    public let httpsExecution: Execution?
    public let httpsStatusCode: Int?
    public let httpsDurationMilliseconds: Double?

    public init(
        execution: Execution,
        status: Status = .unknown,
        httpStatusCode: Int? = nil,
        durationMilliseconds: Double? = nil,
        httpsExecution: Execution? = nil,
        httpsStatusCode: Int? = nil,
        httpsDurationMilliseconds: Double? = nil
    ) {
        let boundedDuration = boundedProbeDuration(durationMilliseconds)
        let boundedHTTPStatus = httpStatusCode.flatMap { (100...599).contains($0) ? $0 : nil }
        let validatedHTTPS = Self.validatedHTTPSProbe(
            execution: httpsExecution,
            statusCode: httpsStatusCode,
            durationMilliseconds: httpsDurationMilliseconds
        )
        if execution == .completed,
           boundedDuration != nil,
           let boundedHTTPStatus,
           validatedHTTPS.isValid,
           status == expectedCaptivePortalStatus(
               for: boundedHTTPStatus,
               httpsExecution: validatedHTTPS.execution,
               httpsStatusCode: validatedHTTPS.statusCode
           ) {
            self.execution = .completed
            self.status = status
            self.httpStatusCode = boundedHTTPStatus
            self.durationMilliseconds = boundedDuration
            self.httpsExecution = validatedHTTPS.execution
            self.httpsStatusCode = validatedHTTPS.statusCode
            self.httpsDurationMilliseconds = validatedHTTPS.durationMilliseconds
        } else if execution == .completed {
            self.execution = .error
            self.status = .unknown
            self.httpStatusCode = nil
            self.durationMilliseconds = nil
            self.httpsExecution = nil
            self.httpsStatusCode = nil
            self.httpsDurationMilliseconds = nil
        } else {
            self.execution = execution
            self.status = .unknown
            self.httpStatusCode = nil
            self.durationMilliseconds = execution == .notRun ? nil : boundedDuration
            self.httpsExecution = validatedHTTPS.isValid ? validatedHTTPS.execution : nil
            self.httpsStatusCode = validatedHTTPS.isValid ? validatedHTTPS.statusCode : nil
            self.httpsDurationMilliseconds = validatedHTTPS.isValid
                ? validatedHTTPS.durationMilliseconds
                : nil
        }
    }

    public static let notRun = CaptivePortalDiagnostic(execution: .notRun)

    private static func validatedHTTPSProbe(
        execution: Execution?,
        statusCode: Int?,
        durationMilliseconds: Double?
    ) -> (
        execution: Execution?,
        statusCode: Int?,
        durationMilliseconds: Double?,
        isValid: Bool
    ) {
        guard let execution else {
            return (nil, nil, nil, statusCode == nil && durationMilliseconds == nil)
        }
        let boundedStatus = statusCode.flatMap { (100...599).contains($0) ? $0 : nil }
        let boundedDuration = boundedProbeDuration(durationMilliseconds)
        switch execution {
        case .completed:
            return (
                execution,
                boundedStatus,
                boundedDuration,
                boundedStatus != nil && boundedDuration != nil
            )
        case .timeout, .error:
            return (execution, nil, boundedDuration, statusCode == nil && boundedDuration != nil)
        case .notRun:
            return (execution, nil, nil, statusCode == nil && durationMilliseconds == nil)
        }
    }
}

public struct NetworkPerformanceDiagnostic: Codable, Equatable, Sendable {
    public enum Mode: String, Codable, Sendable {
        case quick
        case full
    }

    public enum Execution: String, Codable, Sendable {
        case completed
        case timeout
        case cancelled
        case error
        case pathChanged = "path_changed"
        case skippedExpensive = "skipped_expensive"
        case skippedConstrained = "skipped_constrained"
        case notRun = "not_run"
    }

    public enum ObservedFamily: String, Codable, Sendable {
        case ipv4
        case ipv6
        case unknown
    }

    public let execution: Execution
    public let mode: Mode?
    public let observedFamily: ObservedFamily?
    public let downloadMegabitsPerSecond: Double?
    public let uploadMegabitsPerSecond: Double?
    public let idleLatencyMilliseconds: Double?
    public let downloadLoadedLatencyMilliseconds: Double?
    public let uploadLoadedLatencyMilliseconds: Double?
    public let idleJitterMilliseconds: Double?
    public let downloadedBytes: Int?
    public let uploadedBytes: Int?
    public let durationMilliseconds: Double?

    public init(
        execution: Execution,
        mode: Mode? = nil,
        observedFamily: ObservedFamily? = nil,
        downloadMegabitsPerSecond: Double? = nil,
        uploadMegabitsPerSecond: Double? = nil,
        idleLatencyMilliseconds: Double? = nil,
        downloadLoadedLatencyMilliseconds: Double? = nil,
        uploadLoadedLatencyMilliseconds: Double? = nil,
        idleJitterMilliseconds: Double? = nil,
        downloadedBytes: Int? = nil,
        uploadedBytes: Int? = nil,
        durationMilliseconds: Double? = nil
    ) {
        let download = boundedPerformanceRate(downloadMegabitsPerSecond)
        let upload = boundedPerformanceRate(uploadMegabitsPerSecond)
        let idleLatency = boundedProbeDuration(idleLatencyMilliseconds)
        let downloadLoadedLatency = boundedProbeDuration(downloadLoadedLatencyMilliseconds)
        let uploadLoadedLatency = boundedProbeDuration(uploadLoadedLatencyMilliseconds)
        let idleJitter = boundedProbeDuration(idleJitterMilliseconds)
        let downloaded = boundedPerformanceBytes(downloadedBytes)
        let uploaded = boundedPerformanceBytes(uploadedBytes)
        let duration = boundedProbeDuration(durationMilliseconds)

        let resolvedMode = mode ?? (execution == .completed ? .quick : nil)
        let downloadTotals = resolvedMode == .full
            ? [100_000, 1_100_000, 11_100_000, 71_100_000]
            : [100_000, 1_100_000, 5_100_000]
        let uploadTotals = resolvedMode == .full
            ? [100_000, 1_100_000, 6_100_000, 26_100_000]
            : [100_000, 1_100_000, 3_100_000]
        let maximumBytes = resolvedMode == .full ? 97_200_000 : 8_200_000
        let maximumDuration = resolvedMode == .full ? 60_000.0 : 20_000.0

        if execution == .completed,
           let resolvedMode,
           let observedFamily,
           let download,
           let upload,
           let idleLatency,
           let downloadLoadedLatency,
           let uploadLoadedLatency,
           let idleJitter,
           let downloaded,
           let uploaded,
           let duration,
           downloadTotals.contains(downloaded),
           uploadTotals.contains(uploaded),
           downloaded + uploaded <= maximumBytes,
           (0...maximumDuration).contains(duration),
           idleLatency <= duration,
           downloadLoadedLatency <= duration,
           uploadLoadedLatency <= duration,
           idleJitter <= duration {
            self.execution = .completed
            self.mode = resolvedMode
            self.observedFamily = observedFamily
            self.downloadMegabitsPerSecond = download
            self.uploadMegabitsPerSecond = upload
            self.idleLatencyMilliseconds = idleLatency
            self.downloadLoadedLatencyMilliseconds = downloadLoadedLatency
            self.uploadLoadedLatencyMilliseconds = uploadLoadedLatency
            self.idleJitterMilliseconds = idleJitter
            self.downloadedBytes = downloaded
            self.uploadedBytes = uploaded
            self.durationMilliseconds = duration
        } else {
            self.execution = execution == .completed ? .error : execution
            self.mode = execution == .notRun ? nil : mode
            self.observedFamily = nil
            self.downloadMegabitsPerSecond = nil
            self.uploadMegabitsPerSecond = nil
            self.idleLatencyMilliseconds = nil
            self.downloadLoadedLatencyMilliseconds = nil
            self.uploadLoadedLatencyMilliseconds = nil
            self.idleJitterMilliseconds = nil
            self.downloadedBytes = nil
            self.uploadedBytes = nil
            self.durationMilliseconds = nil
        }
    }

    public static let notRun = NetworkPerformanceDiagnostic(execution: .notRun)
}

public struct NativeDiagnosticReport: Codable, Equatable, Sendable {
    public let reportID: UUID
    public let generatedAt: Date
    public let durationMilliseconds: Double
    public let verdict: DiagnosticVerdict
    public let path: NetworkPathSnapshot
    public let ipv4: FamilyDiagnostic
    public let ipv6: FamilyDiagnostic
    public let webSocket: WebSocketDiagnostic
    public let applicationDNS: ApplicationDNSDiagnostic
    public let captivePortal: CaptivePortalDiagnostic
    public let networkPerformance: NetworkPerformanceDiagnostic

    public init(
        reportID: UUID = UUID(),
        generatedAt: Date = Date(),
        durationMilliseconds: Double,
        path: NetworkPathSnapshot,
        ipv4: FamilyDiagnostic,
        ipv6: FamilyDiagnostic,
        webSocket: WebSocketDiagnostic = .notRun,
        applicationDNS: ApplicationDNSDiagnostic = .notRun,
        captivePortal: CaptivePortalDiagnostic = .notRun,
        networkPerformance: NetworkPerformanceDiagnostic = .notRun
    ) {
        self.reportID = reportID
        self.generatedAt = generatedAt
        self.durationMilliseconds = durationMilliseconds
        self.path = path
        self.ipv4 = ipv4
        self.ipv6 = ipv6
        self.webSocket = webSocket
        self.applicationDNS = applicationDNS
        self.captivePortal = captivePortal
        self.networkPerformance = networkPerformance
        verdict = Self.verdict(ipv4: ipv4, ipv6: ipv6)
    }

    public func replacingNetworkPerformance(
        _ result: NetworkPerformanceDiagnostic
    ) -> NativeDiagnosticReport {
        NativeDiagnosticReport(
            reportID: reportID,
            generatedAt: generatedAt,
            durationMilliseconds: durationMilliseconds,
            path: path,
            ipv4: ipv4,
            ipv6: ipv6,
            webSocket: webSocket,
            applicationDNS: applicationDNS,
            captivePortal: captivePortal,
            networkPerformance: result
        )
    }

    public static func verdict(
        ipv4: FamilyDiagnostic,
        ipv6: FamilyDiagnostic
    ) -> DiagnosticVerdict {
        let results = [ipv4, ipv6]
        if results.contains(where: { $0.status == .success }) {
            return results.contains(where: { $0.status == .failed }) ? .degraded : .healthy
        }
        return .offline
    }

    public var pathConsistencyNotes: [PathConsistencyNote] {
        [
            Self.pathConsistencyNote(
                family: .ipv4,
                pathSupportsFamily: path.supportsIPv4,
                diagnostic: ipv4
            ),
            Self.pathConsistencyNote(
                family: .ipv6,
                pathSupportsFamily: path.supportsIPv6,
                diagnostic: ipv6
            ),
        ].compactMap { $0 }
    }

    private static func pathConsistencyNote(
        family: AddressFamily,
        pathSupportsFamily: Bool,
        diagnostic: FamilyDiagnostic
    ) -> PathConsistencyNote? {
        if !pathSupportsFamily, diagnostic.status == .success {
            return PathConsistencyNote(
                family: family,
                kind: .probeSucceededWithoutPathSupport
            )
        }
        if pathSupportsFamily, diagnostic.status == .unavailable {
            return PathConsistencyNote(
                family: family,
                kind: .pathSupportWithoutProbe
            )
        }
        return nil
    }
}

public extension NativeDiagnosticReport {
    static let preview = NativeDiagnosticReport(
        durationMilliseconds: 412,
        path: NetworkPathSnapshot(
            status: .satisfied,
            interface: .wifi,
            interfaceNames: ["en0"],
            supportsIPv4: true,
            supportsIPv6: true,
            supportsDNS: true,
            isExpensive: false,
            isConstrained: false
        ),
        ipv4: FamilyDiagnostic(
            family: .ipv4,
            status: .success,
            attempts: 3,
            failures: 0,
            latency: LatencyStatistics(samples: [8, 10, 9]),
            context: EdgeContext(
                ipAddress: "198.51.100.42",
                observedFamily: .ipv4,
                asn: 64500,
                organization: "Exemple Réseau",
                pointOfPresence: "CDG",
                httpProtocol: "HTTP/2",
                tlsVersion: "TLSv1.3"
            ),
            message: "Cible IPv4 accessible"
        ),
        ipv6: FamilyDiagnostic(
            family: .ipv6,
            status: .unavailable,
            attempts: 0,
            failures: 0,
            latency: nil,
            context: nil,
            message: "IPv6 indisponible sur ce réseau"
        ),
        webSocket: WebSocketDiagnostic(
            execution: .completed,
            roundTripMilliseconds: 22
        ),
        applicationDNS: ApplicationDNSDiagnostic(
            execution: .completed,
            hostname: "diagnostic-staging.bouchecousue.com",
            resolvedAddresses: ["104.26.14.225", "2606:4700:20::681a:ee1"],
            durationMilliseconds: 7
        ),
        captivePortal: CaptivePortalDiagnostic(
            execution: .completed,
            status: .notDetected,
            httpStatusCode: 204,
            durationMilliseconds: 12
        ),
        networkPerformance: NetworkPerformanceDiagnostic(
            execution: .completed,
            observedFamily: .ipv6,
            downloadMegabitsPerSecond: 182.4,
            uploadMegabitsPerSecond: 94.7,
            idleLatencyMilliseconds: 12,
            downloadLoadedLatencyMilliseconds: 24,
            uploadLoadedLatencyMilliseconds: 31,
            idleJitterMilliseconds: 1.8,
            downloadedBytes: 5_100_000,
            uploadedBytes: 3_100_000,
            durationMilliseconds: 2_850
        )
    )
}

private func boundedProbeDuration(_ value: Double?) -> Double? {
    guard let value, value.isFinite, (0...120_000).contains(value) else { return nil }
    return value
}

private func boundedPerformanceRate(_ value: Double?) -> Double? {
    guard let value, value.isFinite, (0.001...1_000_000).contains(value) else { return nil }
    return value
}

private func boundedPerformanceBytes(_ value: Int?) -> Int? {
    guard let value, (1...100_000_000).contains(value) else { return nil }
    return value
}

func expectedCaptivePortalStatus(
    for httpStatusCode: Int,
    httpsExecution: CaptivePortalDiagnostic.Execution? = nil,
    httpsStatusCode: Int? = nil
) -> CaptivePortalDiagnostic.Status {
    // Reports produced before the paired probe only contain the HTTP result.
    // Preserve their historical classification when decoding or constructing
    // them, while new paired measurements use the stricter branch below.
    guard let httpsExecution else {
        if httpStatusCode == 204 {
            return .notDetected
        }
        if (300...399).contains(httpStatusCode) || httpStatusCode == 511 {
            return .detected
        }
        if (200...299).contains(httpStatusCode) {
            return .suspected
        }
        return .unknown
    }

    if httpStatusCode == 511 {
        return .detected
    }
    let secureControlSucceeded = httpsExecution == .completed && httpsStatusCode == 204
    if httpStatusCode == 204 {
        return secureControlSucceeded ? .notDetected : .unknown
    }
    if (300...399).contains(httpStatusCode) {
        return secureControlSucceeded ? .detected : .suspected
    }
    if (200...299).contains(httpStatusCode) {
        return secureControlSucceeded ? .suspected : .unknown
    }
    return .unknown
}

private func sanitizedDNSHostname(_ value: String?) -> String? {
    guard let value else { return nil }
    let hostname = value.lowercased()
    guard hostname == hostname.trimmingCharacters(in: .whitespacesAndNewlines),
          !hostname.isEmpty,
          hostname.count <= 253,
          hostname.range(
              of: "^(?=.{1,253}$)(?:[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?\\.)+[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?$",
              options: .regularExpression
          ) != nil else { return nil }
    return hostname
}

private func canonicalIPAddress(_ value: String) -> String? {
    guard !value.isEmpty, value.count <= 45 else { return nil }
    var output = [CChar](repeating: 0, count: Int(INET6_ADDRSTRLEN))
    var ipv4 = in_addr()
    if value.withCString({ inet_pton(AF_INET, $0, &ipv4) }) == 1,
       inet_ntop(AF_INET, &ipv4, &output, socklen_t(output.count)) != nil {
        return String(
            decoding: output.prefix(while: { $0 != 0 }).map { UInt8(bitPattern: $0) },
            as: UTF8.self
        )
    }
    var ipv6 = in6_addr()
    if value.withCString({ inet_pton(AF_INET6, $0, &ipv6) }) == 1,
       inet_ntop(AF_INET6, &ipv6, &output, socklen_t(output.count)) != nil {
        return String(
            decoding: output.prefix(while: { $0 != 0 }).map { UInt8(bitPattern: $0) },
            as: UTF8.self
        ).lowercased()
    }
    return nil
}
