import Foundation
import Darwin

public enum DiagnosticConfigurationError: Error, Equatable, Sendable {
    case missingEnvironment
    case unsupportedEnvironment(String)
}

public struct DiagnosticConfiguration: Equatable, Sendable {
    public static let environmentInfoDictionaryKey = "BoucheCousueEnvironment"

    public let environment: String
    public let publicBaseURL: URL
    public let ipv4TraceURL: URL
    public let ipv6TraceURL: URL
    public let captiveProbeURL: URL
    public let captiveHTTPSProbeURL: URL?
    public let sampleCount: Int

    public var privacyPolicyURL: URL {
        publicBaseURL.appending(path: "privacy")
    }

    public init(
        environment: String,
        publicBaseURL: URL,
        ipv4TraceURL: URL,
        ipv6TraceURL: URL,
        captiveProbeURL: URL,
        captiveHTTPSProbeURL: URL? = nil,
        sampleCount: Int = 3
    ) {
        precondition((1...5).contains(sampleCount))
        self.environment = environment
        self.publicBaseURL = publicBaseURL
        self.ipv4TraceURL = ipv4TraceURL
        self.ipv6TraceURL = ipv6TraceURL
        self.captiveProbeURL = captiveProbeURL
        self.captiveHTTPSProbeURL = captiveHTTPSProbeURL
        self.sampleCount = sampleCount
    }

    public static let staging = DiagnosticConfiguration(
        environment: "staging",
        publicBaseURL: URL(string: "https://diagnostic-staging.bouchecousue.com")!,
        ipv4TraceURL: URL(string: "https://1.1.1.1/cdn-cgi/trace")!,
        ipv6TraceURL: URL(string: "https://[2606:4700:4700::1111]/cdn-cgi/trace")!,
        captiveProbeURL: URL(
            string: "http://connectivity.diagnostic-staging.bouchecousue.com/api/v1/probe/captive"
        )!,
        captiveHTTPSProbeURL: URL(
            string: "https://connectivity.diagnostic-staging.bouchecousue.com/api/v1/probe/captive"
        )!
    )

    public static let production = DiagnosticConfiguration(
        environment: "production",
        publicBaseURL: URL(string: "https://diagnostic.bouchecousue.com")!,
        ipv4TraceURL: URL(string: "https://1.1.1.1/cdn-cgi/trace")!,
        ipv6TraceURL: URL(string: "https://[2606:4700:4700::1111]/cdn-cgi/trace")!,
        captiveProbeURL: URL(
            string: "http://connectivity.diagnostic.bouchecousue.com/api/v1/probe/captive"
        )!,
        captiveHTTPSProbeURL: URL(
            string: "https://connectivity.diagnostic.bouchecousue.com/api/v1/probe/captive"
        )!
    )

    public static func resolve(infoDictionary: [String: Any]) throws -> DiagnosticConfiguration {
        guard let environment = infoDictionary[environmentInfoDictionaryKey] as? String else {
            throw DiagnosticConfigurationError.missingEnvironment
        }
        switch environment {
        case staging.environment:
            return staging
        case production.environment:
            return production
        default:
            throw DiagnosticConfigurationError.unsupportedEnvironment(environment)
        }
    }

    public static func bundled() -> DiagnosticConfiguration {
        do {
            return try resolve(infoDictionary: Bundle.main.infoDictionary ?? [:])
        } catch {
            preconditionFailure("Configuration BoucheCousue invalide : \(error)")
        }
    }
}

public enum ProbeTransportError: Error, Equatable, Sendable {
    case invalidResponse
    case unexpectedStatus(Int)
    case invalidContentType
    case redirectedResponse
    case responseTooLarge
}

public struct ProbeHTTPTransport: Sendable {
    public typealias Operation = @Sendable (URLRequest) async throws -> (Data, HTTPURLResponse)
    private let operation: Operation

    public init(operation: @escaping Operation) {
        self.operation = operation
    }

    public func data(for request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        try await operation(request)
    }

    public static func live(
        configuration: URLSessionConfiguration = .ephemeral,
        maximumResponseBytes: Int = 262_144
    ) -> ProbeHTTPTransport {
        precondition((1...1_048_576).contains(maximumResponseBytes))
        configuration.urlCache = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        configuration.timeoutIntervalForRequest = 6
        configuration.timeoutIntervalForResource = 8
        configuration.httpMaximumConnectionsPerHost = 2
        let session = URLSession(
            configuration: configuration,
            delegate: ProbeRejectRedirectDelegate(),
            delegateQueue: nil
        )
        return ProbeHTTPTransport { request in
            let (bytes, response) = try await session.bytes(for: request)
            guard let httpResponse = response as? HTTPURLResponse else {
                throw ProbeTransportError.invalidResponse
            }
            if response.expectedContentLength > Int64(maximumResponseBytes) {
                throw ProbeTransportError.responseTooLarge
            }
            var data = Data()
            if response.expectedContentLength > 0 {
                data.reserveCapacity(
                    min(Int(response.expectedContentLength), maximumResponseBytes)
                )
            }
            for try await byte in bytes {
                guard data.count < maximumResponseBytes else {
                    throw ProbeTransportError.responseTooLarge
                }
                data.append(byte)
            }
            return (data, httpResponse)
        }
    }
}

private final class ProbeRejectRedirectDelegate: NSObject,
    URLSessionTaskDelegate,
    @unchecked Sendable {
    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping @Sendable (URLRequest?) -> Void
    ) {
        completionHandler(nil)
    }
}

public enum ASNEnrichmentStrategy: Sendable {
    case disabled
    case teamCymruRipeDatabase
}

public struct DiagnosticEngine: Sendable {
    private enum StableRunEvent: Sendable {
        case report(NativeDiagnosticReport)
        case pathChanged(NetworkPathSnapshot)
        case monitoringEnded
    }

    private static let maximumTraceBytes = 4_096
    private static let maximumTraceLines = 40
    private static let maximumPathRestarts = 3

    private let configuration: DiagnosticConfiguration
    private let transport: ProbeHTTPTransport
    private let pathProvider: NetworkPathProvider
    private let webSocketProbe: AppleWebSocketProbe
    private let dnsProbe: AppleDNSProbe
    private let captivePortalProbe: AppleCaptivePortalProbe
    private let asnEnrichmentStrategy: ASNEnrichmentStrategy
    private let teamCymruASNResolver: TeamCymruASNResolver
    private let asnEnrichmentCache: ASNEnrichmentCache

    public init(
        configuration: DiagnosticConfiguration,
        transport: ProbeHTTPTransport = .live(),
        pathProvider: NetworkPathProvider = .live,
        webSocketProbe: AppleWebSocketProbe = .live(),
        dnsProbe: AppleDNSProbe = .live(),
        captivePortalProbe: AppleCaptivePortalProbe = .live(),
        asnEnrichmentStrategy: ASNEnrichmentStrategy = .disabled,
        teamCymruASNResolver: TeamCymruASNResolver = .live()
    ) {
        self.configuration = configuration
        self.transport = transport
        self.pathProvider = pathProvider
        self.webSocketProbe = webSocketProbe
        self.dnsProbe = dnsProbe
        self.captivePortalProbe = captivePortalProbe
        self.asnEnrichmentStrategy = asnEnrichmentStrategy
        self.teamCymruASNResolver = teamCymruASNResolver
        self.asnEnrichmentCache = ASNEnrichmentCache()
    }

    public func run() async -> NativeDiagnosticReport {
        var path = await pathProvider.snapshot()
        var pathRestarts = 0
        guard pathProvider.observesChanges else {
            return await run(on: path)
        }

        while true {
            let event = await runUntilPathChanges(from: path)
            switch event {
            case .report(let report):
                return report
            case .pathChanged(let updatedPath):
                path = updatedPath
                pathRestarts += 1
                if pathRestarts >= Self.maximumPathRestarts {
                    return await run(on: path)
                }
            case .monitoringEnded:
                return await run(on: path)
            }
        }
    }

    /// Performs exactly one bounded HTTPS trace per address family.
    ///
    /// This is intended for lightweight recurring monitoring: IPv4 and IPv6
    /// are evaluated independently, and an unavailable family does not cancel
    /// or downgrade the other one.
    public func probeInternetFamiliesOnce() async -> [FamilyDiagnostic] {
        async let ipv4 = probeOnce(.ipv4)
        async let ipv6 = probeOnce(.ipv6)
        return await [ipv4, ipv6]
    }

    private func runUntilPathChanges(
        from path: NetworkPathSnapshot
    ) async -> StableRunEvent {
        await withTaskGroup(of: StableRunEvent.self) { group in
            group.addTask {
                .report(await run(on: path))
            }
            group.addTask {
                if let updatedPath = await pathProvider.firstChange(after: path) {
                    return .pathChanged(updatedPath)
                }
                return .monitoringEnded
            }

            while let event = await group.next() {
                switch event {
                case .monitoringEnded:
                    continue
                case .report, .pathChanged:
                    group.cancelAll()
                    return event
                }
            }
            return .monitoringEnded
        }
    }

    private func run(on path: NetworkPathSnapshot) async -> NativeDiagnosticReport {
        let startedAt = Date()
        let clock = ContinuousClock()
        let started = clock.now
        async let ipv4 = probe(.ipv4)
        async let ipv6 = probe(.ipv6)
        async let webSocket = webSocketProbe.run(publicBaseURL: configuration.publicBaseURL)
        async let applicationDNS = dnsProbe.run(publicBaseURL: configuration.publicBaseURL)
        async let captivePortal = captivePortalProbe.run(
            httpProbeURL: configuration.captiveProbeURL,
            httpsProbeURL: configuration.captiveHTTPSProbeURL
        )
        let (
            resolvedIPv4,
            resolvedIPv6,
            resolvedWebSocket,
            resolvedApplicationDNS,
            resolvedCaptivePortal
        ) = await (
            ipv4,
            ipv6,
            webSocket,
            applicationDNS,
            captivePortal
        )
        return NativeDiagnosticReport(
            generatedAt: startedAt,
            durationMilliseconds: milliseconds(started.duration(to: clock.now)),
            path: path,
            ipv4: resolvedIPv4,
            ipv6: resolvedIPv6,
            webSocket: resolvedWebSocket,
            applicationDNS: resolvedApplicationDNS,
            captivePortal: resolvedCaptivePortal
        )
    }

    private func probe(_ family: AddressFamily) async -> FamilyDiagnostic {
        let traceURL = family == .ipv4
            ? configuration.ipv4TraceURL
            : configuration.ipv6TraceURL
        do {
            let context = try await fetchTrace(family: family, traceURL: traceURL)
            let enrichedContext = await enrich(context)
            var samples: [Double] = []
            var failures = 0
            for _ in 0..<configuration.sampleCount {
                do {
                    let clock = ContinuousClock()
                    let started = clock.now
                    _ = try await fetchTrace(family: family, traceURL: traceURL)
                    samples.append(milliseconds(started.duration(to: clock.now)))
                } catch is CancellationError {
                    return unavailable(family, message: "Diagnostic annulé")
                } catch {
                    failures += 1
                }
            }
            guard let latency = LatencyStatistics(samples: samples) else {
                return FamilyDiagnostic(
                    family: family,
                    status: .failed,
                    attempts: configuration.sampleCount,
                    failures: failures,
                    latency: nil,
                    context: enrichedContext,
                    message: "La cible \(family.label) a répondu sans mesure de latence exploitable"
                )
            }
            return FamilyDiagnostic(
                family: family,
                status: .success,
                attempts: configuration.sampleCount,
                failures: failures,
                latency: latency,
                context: enrichedContext,
                message: "Cible \(family.label) accessible"
            )
        } catch is CancellationError {
            return unavailable(family, message: "Diagnostic annulé")
        } catch let error as URLError where Self.isFamilyUnavailable(error) {
            return unavailable(family, message: "\(family.label) indisponible sur ce réseau")
        } catch {
            return unavailable(family, message: "Sonde \(family.label) indisponible")
        }
    }

    private func probeOnce(_ family: AddressFamily) async -> FamilyDiagnostic {
        let traceURL = family == .ipv4
            ? configuration.ipv4TraceURL
            : configuration.ipv6TraceURL
        let clock = ContinuousClock()
        let started = clock.now
        do {
            let context = try await fetchTrace(family: family, traceURL: traceURL)
            let latency = milliseconds(started.duration(to: clock.now))
            let enrichedContext = await enrich(context)
            return FamilyDiagnostic(
                family: family,
                status: .success,
                attempts: 1,
                failures: 0,
                latency: LatencyStatistics(samples: [latency]),
                context: enrichedContext,
                message: "Cible \(family.label) accessible"
            )
        } catch is CancellationError {
            return unavailable(family, message: "Diagnostic annulé")
        } catch let error as URLError where Self.isFamilyUnavailable(error) {
            return unavailable(family, message: "\(family.label) indisponible sur ce réseau")
        } catch {
            return unavailable(family, message: "Sonde \(family.label) indisponible")
        }
    }

    private func fetchTrace(family: AddressFamily, traceURL: URL) async throws -> EdgeContext {
        let nonce = UUID().uuidString.replacingOccurrences(of: "-", with: "")
        guard var components = URLComponents(url: traceURL, resolvingAgainstBaseURL: false) else {
            throw ProbeValidationError.invalidURL
        }
        components.queryItems = [URLQueryItem(name: "nonce", value: nonce)]
        guard let url = components.url else { throw ProbeValidationError.invalidURL }
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.timeoutInterval = 6
        request.cachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        request.setValue("text/plain", forHTTPHeaderField: "Accept")
        request.setValue("no-store", forHTTPHeaderField: "Cache-Control")
        let (data, response) = try await transport.data(for: request)
        guard response.statusCode == 200 else {
            throw ProbeTransportError.unexpectedStatus(response.statusCode)
        }
        guard response.url?.absoluteString == url.absoluteString else {
            throw ProbeTransportError.redirectedResponse
        }
        let contentType = response.value(forHTTPHeaderField: "content-type")?
            .split(separator: ";", maxSplits: 1)
            .first?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        guard contentType == "text/plain" else {
            throw ProbeTransportError.invalidContentType
        }
        guard data.count <= Self.maximumTraceBytes else {
            throw ProbeTransportError.responseTooLarge
        }
        return try Self.parseTrace(data, targetFamily: family)
    }

    private static func parseTrace(
        _ data: Data,
        targetFamily: AddressFamily
    ) throws -> EdgeContext {
        guard let text = String(data: data, encoding: .utf8) else {
            throw ProbeValidationError.invalidTrace
        }
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false)
        guard lines.count <= maximumTraceLines else {
            throw ProbeValidationError.invalidTrace
        }
        var fields: [String: String] = [:]
        for rawLine in lines {
            let line = rawLine.last == "\r" ? rawLine.dropLast() : rawLine[...]
            if line.isEmpty { continue }
            guard let separator = line.firstIndex(of: "=") else {
                throw ProbeValidationError.invalidTrace
            }
            let key = String(line[..<separator])
            let value = String(line[line.index(after: separator)...])
            guard key.range(of: "^[a-z][a-z0-9_]{0,31}$", options: .regularExpression) != nil,
                  value.utf8.count <= 1_024,
                  fields[key] == nil else {
                throw ProbeValidationError.invalidTrace
            }
            fields[key] = value
        }

        let expectedHost = targetFamily == .ipv4
            ? "1.1.1.1"
            : "[2606:4700:4700::1111]"
        guard fields["h"] == expectedHost,
              let ipAddress = fields["ip"],
              let observedFamily = addressFamily(ipAddress) else {
            throw ProbeValidationError.invalidTrace
        }
        return EdgeContext(
            ipAddress: ipAddress,
            observedFamily: observedFamily,
            pointOfPresence: bounded(fields["colo"], pattern: "^[A-Z]{3}$", maximumLength: 3),
            httpProtocol: normalizedHTTPProtocol(fields["http"]),
            tlsVersion: normalizedTLSVersion(fields["tls"])
        )
    }

    private func unavailable(_ family: AddressFamily, message: String) -> FamilyDiagnostic {
        FamilyDiagnostic(
            family: family,
            status: .unavailable,
            attempts: 0,
            failures: 0,
            latency: nil,
            context: nil,
            message: message
        )
    }

    private func enrich(_ context: EdgeContext) async -> EdgeContext {
        let operatorIdentity: OperatorIdentity?
        switch asnEnrichmentStrategy {
        case .disabled:
            return context
        case .teamCymruRipeDatabase:
            if let cached = await asnEnrichmentCache.value(for: context.ipAddress) {
                operatorIdentity = cached.identity
            } else {
                operatorIdentity = try? await fetchTeamCymruRipeDatabaseOperator(
                    ipAddress: context.ipAddress
                )
                await asnEnrichmentCache.store(
                    operatorIdentity,
                    for: context.ipAddress
                )
            }
        }
        guard let operatorIdentity else { return context }

        let asnCompatible = context.asn == nil
            || operatorIdentity.asn == nil
            || context.asn == operatorIdentity.asn
        return EdgeContext(
            ipAddress: context.ipAddress,
            observedFamily: context.observedFamily,
            asn: context.asn ?? operatorIdentity.asn,
            organization: context.organization
                ?? (asnCompatible ? operatorIdentity.organization : nil),
            pointOfPresence: context.pointOfPresence,
            httpProtocol: context.httpProtocol,
            tlsVersion: context.tlsVersion,
            routedPrefix: asnCompatible ? operatorIdentity.routedPrefix : nil,
            asnSource: context.asn == nil ? operatorIdentity.asnSource : context.asnSource,
            organizationSource: context.organization == nil && asnCompatible
                ? operatorIdentity.organizationSource
                : context.organizationSource,
            registration: asnCompatible ? operatorIdentity.registration : nil,
            routingRegistry: asnCompatible ? operatorIdentity.routingRegistry : nil
        )
    }

    private func fetchTeamCymruRipeDatabaseOperator(
        ipAddress: String
    ) async throws -> OperatorIdentity {
        guard let origin = await teamCymruASNResolver.resolve(ipAddress: ipAddress) else {
            throw ProbeValidationError.invalidBinding
        }
        var registration: ASNRegistration?
        if origin.registry == "ripencc" {
            do {
                registration = try await RipeDatabaseClient(transport: transport)
                    .registration(for: origin.asn)
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                guard !Task.isCancelled else { throw CancellationError() }
                registration = nil
            }
        }
        let ripeOrganization = registration?.organizationName ?? registration?.asName
        let organization = ripeOrganization ?? origin.asDescription
        return OperatorIdentity(
            asn: origin.asn,
            organization: organization,
            routedPrefix: origin.routedPrefix,
            asnSource: "Team Cymru DNS",
            organizationSource: organization == nil
                ? nil
                : (ripeOrganization == nil ? "Team Cymru DNS" : "RIPE Database"),
            registration: registration,
            routingRegistry: origin.registry
        )
    }

    private static func isFamilyUnavailable(_ error: URLError) -> Bool {
        switch error.code {
        case .cannotFindHost, .cannotConnectToHost, .dnsLookupFailed, .networkConnectionLost,
             .notConnectedToInternet, .timedOut, .internationalRoamingOff, .dataNotAllowed:
            true
        default:
            false
        }
    }
}

private enum ProbeValidationError: Error {
    case invalidURL
    case invalidBinding
    case invalidTrace
}

private struct OperatorIdentity: Sendable {
    let asn: Int?
    let organization: String?
    let routedPrefix: String?
    let asnSource: String?
    let organizationSource: String?
    let registration: ASNRegistration?
    let routingRegistry: String?
}

private actor ASNEnrichmentCache {
    struct Result: Sendable {
        let identity: OperatorIdentity?
    }

    private struct Entry: Sendable {
        let result: Result
        let expiresAt: Date
    }

    private var entries: [String: Entry] = [:]

    func value(for ipAddress: String, now: Date = Date()) -> Result? {
        guard let entry = entries[ipAddress] else { return nil }
        guard entry.expiresAt > now else {
            entries.removeValue(forKey: ipAddress)
            return nil
        }
        return entry.result
    }

    func store(_ identity: OperatorIdentity?, for ipAddress: String, now: Date = Date()) {
        if entries.count >= 32, entries[ipAddress] == nil,
           let oldest = entries.min(by: { $0.value.expiresAt < $1.value.expiresAt })?.key {
            entries.removeValue(forKey: oldest)
        }
        let lifetime: TimeInterval = identity == nil ? 15 * 60 : 24 * 60 * 60
        entries[ipAddress] = Entry(
            result: Result(identity: identity),
            expiresAt: now.addingTimeInterval(lifetime)
        )
    }
}

private func milliseconds(_ duration: Duration) -> Double {
    let components = duration.components
    return Double(components.seconds) * 1_000
        + Double(components.attoseconds) / 1_000_000_000_000_000
}

private func addressFamily(_ value: String) -> AddressFamily? {
    binaryIPAddress(value)?.family
}

private struct BinaryIPAddress {
    let family: AddressFamily
    let bytes: [UInt8]
}

private func binaryIPAddress(_ value: String) -> BinaryIPAddress? {
    guard !value.isEmpty, value.count <= 45 else { return nil }
    var ipv4 = in_addr()
    if value.withCString({ inet_pton(AF_INET, $0, &ipv4) }) == 1 {
        return BinaryIPAddress(
            family: .ipv4,
            bytes: withUnsafeBytes(of: &ipv4) { Array($0) }
        )
    }
    var ipv6 = in6_addr()
    if value.withCString({ inet_pton(AF_INET6, $0, &ipv6) }) == 1 {
        return BinaryIPAddress(
            family: .ipv6,
            bytes: withUnsafeBytes(of: &ipv6) { Array($0) }
        )
    }
    return nil
}

private func bounded(_ value: String?, pattern: String, maximumLength: Int) -> String? {
    guard let value,
          !value.isEmpty,
          value.count <= maximumLength,
          value.range(of: pattern, options: .regularExpression) != nil else {
        return nil
    }
    return value
}

private func normalizedHTTPProtocol(_ value: String?) -> String? {
    switch value?.lowercased() {
    case "http/1.0": "HTTP/1.0"
    case "http/1.1": "HTTP/1.1"
    case "http/2", "h2": "HTTP/2"
    case "http/3", "h3": "HTTP/3"
    default: nil
    }
}

private func normalizedTLSVersion(_ value: String?) -> String? {
    guard let value, ["TLSv1", "TLSv1.0", "TLSv1.1", "TLSv1.2", "TLSv1.3"].contains(value) else {
        return nil
    }
    return value
}
