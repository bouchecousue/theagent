import Foundation
#if canImport(UIKit)
import UIKit
#endif

public enum AppleClientOS: String, Sendable {
    case ios
    case tvos
}

public enum AppleDeviceFamily: String, Sendable {
    case iphone
    case ipad
    case appleTV = "apple_tv"
}

public struct AppleClientMetadata: Equatable, Sendable {
    public let operatingSystem: AppleClientOS
    public let operatingSystemVersion: String
    public let deviceFamily: AppleDeviceFamily
    public let appVersion: String

    public init(
        operatingSystem: AppleClientOS,
        operatingSystemVersion: String,
        deviceFamily: AppleDeviceFamily,
        appVersion: String
    ) {
        self.operatingSystem = operatingSystem
        self.operatingSystemVersion = operatingSystemVersion
        self.deviceFamily = deviceFamily
        self.appVersion = appVersion
    }

    @MainActor
    public static func current() -> AppleClientMetadata {
        let appVersion = Bundle.main.object(
            forInfoDictionaryKey: "CFBundleShortVersionString"
        ) as? String ?? "0.0.0"
#if os(tvOS)
        return AppleClientMetadata(
            operatingSystem: .tvos,
            operatingSystemVersion: UIDevice.current.systemVersion,
            deviceFamily: .appleTV,
            appVersion: appVersion
        )
#elseif os(iOS)
        return AppleClientMetadata(
            operatingSystem: .ios,
            operatingSystemVersion: UIDevice.current.systemVersion,
            deviceFamily: UIDevice.current.userInterfaceIdiom == .pad ? .ipad : .iphone,
            appVersion: appVersion
        )
#else
        return .preview
#endif
    }

    public static let preview = AppleClientMetadata(
        operatingSystem: .ios,
        operatingSystemVersion: "26.5",
        deviceFamily: .iphone,
        appVersion: "0.1.0"
    )
}

public struct AppleDiagnosticPayload: Encodable, Sendable {
    private let schema = "com.bouchecousue.netdiag.report"
    private let schemaVersion = "apple-1.4.0"
    private let reportID: String
    private let generatedAt: Date
    private let durationMilliseconds: Int
    private let surface = "apple_native"
    private let overallStatus: String
    private let primaryCode: String
    private let appVersion: String
    private let platform: PlatformPayload
    private let path: PathPayload
    private let internet: InternetPayload
    private let privacy: PrivacyPayload

    public init(report: NativeDiagnosticReport, client: AppleClientMetadata) {
        reportID = report.reportID.uuidString.lowercased()
        generatedAt = report.generatedAt
        durationMilliseconds = Int(report.durationMilliseconds.rounded())
        overallStatus = report.verdict.rawValue
        primaryCode = switch report.verdict {
        case .healthy: "APPLE_INTERNET_OK"
        case .degraded: "APPLE_INTERNET_DEGRADED"
        case .offline: "APPLE_INTERNET_UNAVAILABLE"
        }
        appVersion = client.appVersion
        platform = PlatformPayload(client: client)
        path = PathPayload(snapshot: report.path)
        let ipv4 = FamilyPayload(diagnostic: report.ipv4)
        let ipv6 = FamilyPayload(diagnostic: report.ipv6)
        internet = InternetPayload(
            families: FamiliesPayload(ipv4: ipv4, ipv6: ipv6),
            webSocket: WebSocketPayload(diagnostic: report.webSocket),
            applicationDNS: ApplicationDNSPayload(diagnostic: report.applicationDNS),
            captivePortal: CaptivePortalPayload(diagnostic: report.captivePortal),
            performance: NetworkPerformancePayload(diagnostic: report.networkPerformance)
        )
        privacy = PrivacyPayload(
            profile: "support_full",
            automaticallyUploaded: false,
            identifiersIncluded: ipv4.context != nil || ipv6.context != nil
        )
    }

    private enum CodingKeys: String, CodingKey {
        case schema
        case schemaVersion = "schema_version"
        case reportID = "report_id"
        case generatedAt = "generated_at"
        case durationMilliseconds = "duration_ms"
        case surface
        case overallStatus = "overall_status"
        case primaryCode = "primary_code"
        case appVersion = "app_version"
        case platform, path, internet, privacy
    }
}

private struct PlatformPayload: Encodable, Sendable {
    let os: String
    let osVersion: String
    let deviceFamily: String

    init(client: AppleClientMetadata) {
        os = client.operatingSystem.rawValue
        osVersion = client.operatingSystemVersion
        deviceFamily = client.deviceFamily.rawValue
    }

    private enum CodingKeys: String, CodingKey {
        case os
        case osVersion = "os_version"
        case deviceFamily = "device_family"
    }
}

private struct PathPayload: Encodable, Sendable {
    let status: String
    let interface: String
    let interfaceNames: [String]
    let supportsIPv4: Bool
    let supportsIPv6: Bool
    let supportsDNS: Bool
    let isExpensive: Bool
    let isConstrained: Bool

    init(snapshot: NetworkPathSnapshot) {
        status = switch snapshot.status {
        case .satisfied: "satisfied"
        case .unsatisfied: "unsatisfied"
        case .requiresConnection: "requires_connection"
        case .unknown: "unknown"
        }
        interface = snapshot.interface.rawValue
        interfaceNames = snapshot.displayInterfaceNames
        supportsIPv4 = snapshot.supportsIPv4
        supportsIPv6 = snapshot.supportsIPv6
        supportsDNS = snapshot.supportsDNS
        isExpensive = snapshot.isExpensive
        isConstrained = snapshot.isConstrained
    }

    private enum CodingKeys: String, CodingKey {
        case status, interface
        case interfaceNames = "interface_names"
        case supportsIPv4 = "supports_ipv4"
        case supportsIPv6 = "supports_ipv6"
        case supportsDNS = "supports_dns"
        case isExpensive = "is_expensive"
        case isConstrained = "is_constrained"
    }
}

private struct InternetPayload: Encodable, Sendable {
    let families: FamiliesPayload
    let webSocket: WebSocketPayload
    let applicationDNS: ApplicationDNSPayload
    let captivePortal: CaptivePortalPayload
    let performance: NetworkPerformancePayload

    private enum CodingKeys: String, CodingKey {
        case families
        case webSocket = "websocket"
        case applicationDNS = "application_dns"
        case captivePortal = "captive_portal"
        case performance
    }
}

private struct NetworkPerformancePayload: Encodable, Sendable {
    let execution: String
    let mode: String?
    let target: String?
    let observedFamily: String?
    let downloadMegabitsPerSecond: Double?
    let uploadMegabitsPerSecond: Double?
    let idleLatencyMilliseconds: Double?
    let downloadLoadedLatencyMilliseconds: Double?
    let uploadLoadedLatencyMilliseconds: Double?
    let idleJitterMilliseconds: Double?
    let downloadedBytes: Int?
    let uploadedBytes: Int?
    let durationMilliseconds: Int?

    init(diagnostic: NetworkPerformanceDiagnostic) {
        execution = diagnostic.execution.rawValue
        let completed = diagnostic.execution == .completed
        mode = diagnostic.mode?.rawValue
        target = completed ? "cloudflare_speed" : nil
        observedFamily = completed ? diagnostic.observedFamily?.rawValue : nil
        downloadMegabitsPerSecond = completed ? diagnostic.downloadMegabitsPerSecond : nil
        uploadMegabitsPerSecond = completed ? diagnostic.uploadMegabitsPerSecond : nil
        idleLatencyMilliseconds = completed ? diagnostic.idleLatencyMilliseconds : nil
        downloadLoadedLatencyMilliseconds = completed
            ? diagnostic.downloadLoadedLatencyMilliseconds
            : nil
        uploadLoadedLatencyMilliseconds = completed
            ? diagnostic.uploadLoadedLatencyMilliseconds
            : nil
        idleJitterMilliseconds = completed ? diagnostic.idleJitterMilliseconds : nil
        downloadedBytes = completed ? diagnostic.downloadedBytes : nil
        uploadedBytes = completed ? diagnostic.uploadedBytes : nil
        durationMilliseconds = completed
            ? diagnostic.durationMilliseconds.map { Int($0.rounded()) }
            : nil
    }

    private enum CodingKeys: String, CodingKey {
        case execution, mode, target
        case observedFamily = "observed_family"
        case downloadMegabitsPerSecond = "download_mbps"
        case uploadMegabitsPerSecond = "upload_mbps"
        case idleLatencyMilliseconds = "idle_latency_ms"
        case downloadLoadedLatencyMilliseconds = "download_loaded_latency_ms"
        case uploadLoadedLatencyMilliseconds = "upload_loaded_latency_ms"
        case idleJitterMilliseconds = "idle_jitter_ms"
        case downloadedBytes = "downloaded_bytes"
        case uploadedBytes = "uploaded_bytes"
        case durationMilliseconds = "duration_ms"
    }
}

private struct ApplicationDNSPayload: Encodable, Sendable {
    let execution: String
    let hostname: String?
    let addresses: [String]?
    let durationMilliseconds: Int?

    init(diagnostic: ApplicationDNSDiagnostic) {
        execution = diagnostic.execution.rawValue
        hostname = diagnostic.execution == .notRun ? nil : diagnostic.hostname
        addresses = diagnostic.execution == .completed ? diagnostic.resolvedAddresses : nil
        durationMilliseconds = diagnostic.durationMilliseconds.map { Int($0.rounded()) }
    }

    private enum CodingKeys: String, CodingKey {
        case execution, hostname, addresses
        case durationMilliseconds = "duration_ms"
    }
}

private struct CaptivePortalPayload: Encodable, Sendable {
    let execution: String
    let status: String?
    let httpStatusCode: Int?
    let durationMilliseconds: Int?

    init(diagnostic: CaptivePortalDiagnostic) {
        let legacyStatus = diagnostic.httpStatusCode.map(AppleCaptivePortalProbe.classify)
        let fitsCurrentUploadContract = diagnostic.execution != .completed
            || diagnostic.status == legacyStatus
        execution = fitsCurrentUploadContract ? diagnostic.execution.rawValue : "error"
        status = diagnostic.execution == .completed && fitsCurrentUploadContract
            ? diagnostic.status.rawValue
            : nil
        httpStatusCode = diagnostic.execution == .completed && fitsCurrentUploadContract
            ? diagnostic.httpStatusCode
            : nil
        durationMilliseconds = diagnostic.durationMilliseconds.map { Int($0.rounded()) }
    }

    private enum CodingKeys: String, CodingKey {
        case execution, status
        case httpStatusCode = "http_status"
        case durationMilliseconds = "duration_ms"
    }
}

private struct WebSocketPayload: Encodable, Sendable {
    let execution: String
    let roundTripMilliseconds: Int?

    init(diagnostic: WebSocketDiagnostic) {
        execution = diagnostic.execution.rawValue
        roundTripMilliseconds = diagnostic.roundTripMilliseconds.map { Int($0.rounded()) }
    }

    private enum CodingKeys: String, CodingKey {
        case execution
        case roundTripMilliseconds = "round_trip_ms"
    }
}

private struct FamiliesPayload: Encodable, Sendable {
    let ipv4: FamilyPayload
    let ipv6: FamilyPayload
}

private struct FamilyPayload: Encodable, Sendable {
    let family: String
    let status: String
    let attempts: Int
    let failures: Int
    let message: String
    let latency: LatencyPayload?
    let context: ContextPayload?

    init(diagnostic: FamilyDiagnostic) {
        family = diagnostic.family.rawValue
        status = diagnostic.status.rawValue
        attempts = diagnostic.attempts
        failures = diagnostic.failures
        message = diagnostic.message
        latency = diagnostic.latency.map(LatencyPayload.init)
        context = diagnostic.context.map(ContextPayload.init)
    }

    private enum CodingKeys: String, CodingKey {
        case family, status, attempts, failures, message, context
        case latency = "latency_http_ms"
    }
}

private struct LatencyPayload: Encodable, Sendable {
    let minimum: Double
    let median: Double
    let maximum: Double
    let jitter: Double

    init(statistics: LatencyStatistics) {
        minimum = statistics.minimumMilliseconds
        median = statistics.medianMilliseconds
        maximum = statistics.maximumMilliseconds
        jitter = statistics.jitterMilliseconds
    }
}

private struct ContextPayload: Encodable, Sendable {
    let ip: String
    let family: String
    let asn: Int?
    let organization: String?
    let routedPrefix: String?
    let pointOfPresence: String?
    let httpProtocol: String?
    let tlsVersion: String?
    let asnSource: String?
    let organizationSource: String?

    init(context: EdgeContext) {
        ip = context.ipAddress
        family = context.observedFamily.rawValue
        asn = context.asn
        organization = context.organization
        routedPrefix = context.routedPrefix
        pointOfPresence = context.pointOfPresence
        httpProtocol = context.httpProtocol
        tlsVersion = context.tlsVersion
        asnSource = context.asnSource
        organizationSource = context.organizationSource
    }

    private enum CodingKeys: String, CodingKey {
        case ip, family, asn
        case organization = "as_organization"
        case routedPrefix = "routed_prefix"
        case pointOfPresence = "colo"
        case httpProtocol = "http_protocol"
        case tlsVersion = "tls_version"
        case asnSource = "asn_source"
        case organizationSource = "organization_source"
    }
}

private struct PrivacyPayload: Encodable, Sendable {
    let profile: String
    let automaticallyUploaded: Bool
    let identifiersIncluded: Bool

    private enum CodingKeys: String, CodingKey {
        case profile
        case automaticallyUploaded = "automatically_uploaded"
        case identifiersIncluded = "identifiers_included"
    }
}
