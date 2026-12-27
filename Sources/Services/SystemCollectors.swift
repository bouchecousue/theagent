import CoreWLAN
import Foundation
import NetworkCheckKit
import SystemConfiguration
import Darwin

struct ProbeCoordinator: Sendable {
    static let dnsTarget = URL(string: "https://cloudflare.com")!
    static let internetTarget = URL(string: "https://1.1.1.1/cdn-cgi/trace")!
    static let ipv6InternetTarget = URL(string: "https://[2606:4700:4700::1111]/cdn-cgi/trace")!
    static let ripeDatabaseTarget = URL(string: "https://rest.db.ripe.net")!
    static let publicEndpoints = [dnsTarget, internetTarget, ipv6InternetTarget, ripeDatabaseTarget]
    static let publicDNSDestinations = [
        "origin.asn.cymru.com",
        "origin6.asn.cymru.com",
        "asn.cymru.com",
    ]

    private let pathProvider: NetworkPathProvider
    private let dnsProbe: AppleDNSProbe
    private let publicInternetEngine: NetworkCheckKit.DiagnosticEngine

    init(
        pathProvider: NetworkPathProvider = .live,
        dnsProbe: AppleDNSProbe = .live(),
        publicInternetEngine: NetworkCheckKit.DiagnosticEngine = NetworkCheckKit.DiagnosticEngine(
            configuration: .production,
            asnEnrichmentStrategy: .teamCymruRipeDatabase
        )
    ) {
        self.pathProvider = pathProvider
        self.dnsProbe = dnsProbe
        self.publicInternetEngine = publicInternetEngine
    }

    func collect(
        wifi: WiFiObservation?,
        neighbors: [NetworkNeighborObservation] = []
    ) async -> NetworkSnapshot {
        async let pathValue = pathProvider.snapshot()
        async let dnsValue = dnsProbe.run(publicBaseURL: Self.dnsTarget)
        async let routeValue = SystemRouteReader.defaultRoute()
        async let publicInternetValue = publicInternetEngine.probeInternetFamiliesOnce()

        let path = await pathValue
        let route = await routeValue
        async let gatewayValue = GatewayPing.probe(address: route.gateway)
        let dns = await dnsValue
        let publicDiagnostics = await publicInternetValue
        let internet = Self.primaryInternetObservation(publicDiagnostics)
        let publicInternet = Self.publicInternetObservation(publicDiagnostics)
        let gateway = await gatewayValue
        let interface = SystemInterfaceReader.observation(
            interfaceName: route.interfaceName,
            fallbackKind: path.interface.label,
            availableNames: path.interfaceNames
        )
        let activeWiFi = interface.kind == "Wi‑Fi" ? wifi : nil
        let networkIdentity = await NetworkIdentityCollector.build(
            interface: interface,
            wifi: activeWiFi,
            gatewayAddress: route.gateway,
            neighbors: neighbors
        )

        let dnsObservation: ProbeObservation
        if dns.execution == .completed, let duration = dns.durationMilliseconds {
            dnsObservation = .measured(duration, detail: dns.hostname)
        } else if dns.execution == .timeout {
            dnsObservation = .failed("Délai DNS dépassé")
        } else {
            dnsObservation = .failed("Résolution DNS non concluante")
        }

        return NetworkSnapshot(
            pathStatus: path.status.rawValue,
            interface: interface,
            wifi: activeWiFi,
            networkIdentity: networkIdentity,
            gatewayAddress: route.gateway,
            gateway: gateway,
            dns: dnsObservation,
            internet: internet,
            publicInternet: publicInternet,
            proxyEnabled: SystemContextReader.proxyEnabled,
            constrained: path.isConstrained,
            expensive: path.isExpensive,
            thermalState: SystemContextReader.thermalState
        )
    }

    private static func primaryInternetObservation(
        _ diagnostics: [FamilyDiagnostic]
    ) -> ProbeObservation {
        guard let diagnostic = diagnostics.first(where: { $0.family == .ipv4 }) else {
            return .unavailable("Sonde IPv4 indisponible")
        }
        switch diagnostic.status {
        case .success:
            guard let latency = diagnostic.latency?.medianMilliseconds else {
                return .unavailable("Réponse reçue, durée non interprétable")
            }
            return .measured(latency, detail: "HTTPS IPv4")
        case .unavailable:
            return .failed("Connexion HTTPS IPv4 impossible")
        case .failed:
            return .failed("Test HTTPS IPv4 non concluant")
        }
    }

    static func publicInternetObservation(
        _ diagnostics: [FamilyDiagnostic]
    ) -> PublicInternetObservation {
        PublicInternetObservation(
            ipv4: familyObservation(.ipv4, diagnostics: diagnostics),
            ipv6: familyObservation(.ipv6, diagnostics: diagnostics)
        )
    }

    private static func familyObservation(
        _ family: AddressFamily,
        diagnostics: [FamilyDiagnostic]
    ) -> InternetFamilyObservation {
        guard let diagnostic = diagnostics.first(where: { $0.family == family }) else {
            return InternetFamilyObservation(
                state: family == .ipv6 ? .notApplicable : .unavailable,
                publicAddress: nil,
                latencyMilliseconds: nil,
                asn: nil,
                operatorName: nil,
                routedPrefix: nil,
                detail: nil
            )
        }
        let state: MeasurementState = switch diagnostic.status {
        case .success: .measured
        case .failed: .failed
        case .unavailable: family == .ipv6 ? .notApplicable : .unavailable
        }
        return InternetFamilyObservation(
            state: state,
            publicAddress: diagnostic.context?.ipAddress,
            latencyMilliseconds: diagnostic.latency?.medianMilliseconds,
            asn: diagnostic.context?.asn,
            operatorName: diagnostic.context?.organization,
            routedPrefix: diagnostic.context?.routedPrefix,
            detail: diagnostic.message
        )
    }
}

@MainActor
enum WiFiReader {
    static func current() -> WiFiObservation? {
        guard let interface = CWWiFiClient.shared().interface(), interface.powerOn() else { return nil }
        let channel = interface.wlanChannel()
        let number = channel.map { Int($0.channelNumber) }
        let band: String? = channel.map {
            switch $0.channelBand {
            case .band2GHz: "2,4 GHz"
            case .band5GHz: "5 GHz"
            case .band6GHz: "6 GHz"
            case .bandUnknown: "Bande inconnue"
            @unknown default: "Bande inconnue"
            }
        }
        return WiFiObservation(
            ssid: interface.ssid(),
            bssid: interface.bssid(),
            rssi: interface.rssiValue(),
            noise: interface.noiseMeasurement(),
            transmitRateMbps: interface.transmitRate(),
            channel: number,
            band: band
        )
    }
}

struct DefaultRoute: Sendable {
    let gateway: String?
    let interfaceName: String?
}

enum SystemRouteReader {
    static func defaultRoute() async -> DefaultRoute {
        let result = await ProcessRunner.run(executable: "/sbin/route", arguments: ["-n", "get", "default"])
        guard result.status == 0 else { return DefaultRoute(gateway: nil, interfaceName: nil) }
        var gateway: String?
        var interfaceName: String?
        for line in result.output.split(separator: "\n") {
            let parts = line.split(separator: ":", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
            guard parts.count == 2 else { continue }
            if parts[0] == "gateway" { gateway = parts[1] }
            if parts[0] == "interface" { interfaceName = parts[1] }
        }
        return DefaultRoute(gateway: gateway, interfaceName: interfaceName)
    }
}

struct ProcessResult: Sendable {
    let status: Int32
    let output: String
    let timedOut: Bool

    init(status: Int32, output: String, timedOut: Bool = false) {
        self.status = status
        self.output = output
        self.timedOut = timedOut
    }
}

enum ProcessRunner {
    static func run(executable: String, arguments: [String], timeout: TimeInterval? = nil) async -> ProcessResult {
        await withCheckedContinuation { continuation in
            // Blocking waits must not occupy a Swift concurrency worker.
            DispatchQueue.global(qos: .utility).async {
                continuation.resume(returning: runBlocking(executable: executable, arguments: arguments, timeout: timeout))
            }
        }
    }

    private static func runBlocking(executable: String, arguments: [String], timeout: TimeInterval?) -> ProcessResult {
        let process = Process()
        let pipe = Pipe()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        process.standardOutput = pipe
        process.standardError = pipe
        let completion = DispatchSemaphore(value: 0)
        if timeout != nil {
            process.environment = ["LC_ALL": "C"]
            process.terminationHandler = { _ in completion.signal() }
        }
        do {
            try process.run()
            if let timeout {
                if completion.wait(timeout: .now() + timeout) == .timedOut {
                    if process.isRunning { process.terminate() }
                    if completion.wait(timeout: .now() + 0.25) == .timedOut, process.isRunning {
                        kill(process.processIdentifier, SIGKILL)
                    }
                    return ProcessResult(status: -1, output: "", timedOut: true)
                }
            } else {
                process.waitUntilExit()
            }
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            let status = process.terminationReason == .exit ? process.terminationStatus : -1
            return ProcessResult(status: status, output: String(decoding: data, as: UTF8.self))
        } catch {
            return ProcessResult(status: -1, output: "")
        }
    }
}

private enum SystemInterfaceReader {
    static func observation(interfaceName: String?, fallbackKind: String, availableNames: [String]) -> InterfaceObservation {
        var pointer: UnsafeMutablePointer<ifaddrs>?
        var ipv4: [String] = []
        var ipv6: [String] = []
        var receivedBytes: UInt64?
        var transmittedBytes: UInt64?
        var hardwareAddress: String?
        if getifaddrs(&pointer) == 0 {
            var cursor = pointer
            while let current = cursor {
                let item = current.pointee
                let name = String(cString: item.ifa_name)
                if interfaceName == nil || name == interfaceName {
                    if let address = item.ifa_addr {
                        if address.pointee.sa_family == UInt8(AF_INET), let value = numericAddress(address) { ipv4.append(value) }
                        if address.pointee.sa_family == UInt8(AF_INET6), let value = numericAddress(address), !value.hasPrefix("fe80:") { ipv6.append(value) }
                        if address.pointee.sa_family == UInt8(AF_LINK) {
                            if let data = item.ifa_data?.assumingMemoryBound(to: if_data.self) {
                                receivedBytes = UInt64(data.pointee.ifi_ibytes)
                                transmittedBytes = UInt64(data.pointee.ifi_obytes)
                            }
                            hardwareAddress = linkLayerAddress(address) ?? hardwareAddress
                        }
                    }
                }
                cursor = item.ifa_next
            }
            freeifaddrs(pointer)
        }
        let names = availableNames + [interfaceName].compactMap { $0 }
        let vpn = names.contains { ["utun", "ipsec", "ppp", "tun", "tap"].contains(where: $0.lowercased().hasPrefix) }
        return InterfaceObservation(
            name: interfaceName,
            kind: normalizedKind(fallbackKind),
            hardwareAddress: hardwareAddress,
            ipv4Addresses: Array(Set(ipv4)).sorted(),
            ipv6Addresses: Array(Set(ipv6)).sorted(),
            receivedBytes: receivedBytes,
            transmittedBytes: transmittedBytes,
            vpnDetected: vpn
        )
    }

    private static func normalizedKind(_ value: String) -> String {
        switch value.lowercased() {
        case "wi‑fi", "wi-fi": "Wi‑Fi"
        case "ethernet": "Ethernet"
        default: value
        }
    }

    private static func linkLayerAddress(_ address: UnsafePointer<sockaddr>) -> String? {
        guard Int(address.pointee.sa_len) >= 14 else { return nil }
        let raw = UnsafeRawPointer(address).assumingMemoryBound(to: UInt8.self)
        let nameLength = Int(raw[5])
        let addressLength = Int(raw[6])
        let start = 8 + nameLength
        guard addressLength == 6, start + addressLength <= Int(address.pointee.sa_len) else { return nil }
        return (0..<addressLength)
            .map { String(format: "%02X", raw[start + $0]) }
            .joined(separator: ":")
    }

    private static func numericAddress(_ address: UnsafePointer<sockaddr>) -> String? {
        var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
        let status = getnameinfo(address, socklen_t(address.pointee.sa_len), &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST)
        guard status == 0 else { return nil }
        return String(
            decoding: host.prefix(while: { $0 != 0 }).map { UInt8(bitPattern: $0) },
            as: UTF8.self
        )
    }
}

private enum SystemContextReader {
    static var proxyEnabled: Bool {
        guard let unmanaged = CFNetworkCopySystemProxySettings(),
              let settings = unmanaged.takeRetainedValue() as? [String: Any] else { return false }
        let keys = [kCFNetworkProxiesHTTPEnable, kCFNetworkProxiesHTTPSEnable, kCFNetworkProxiesSOCKSEnable]
        return keys.contains { (settings[$0 as String] as? NSNumber)?.boolValue == true }
    }

    static var thermalState: String {
        switch ProcessInfo.processInfo.thermalState {
        case .nominal: "nominal"
        case .fair: "fair"
        case .serious: "serious"
        case .critical: "critical"
        @unknown default: "unknown"
        }
    }
}
