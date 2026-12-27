import Foundation

enum PassiveTopologyCaptureState: String, Sendable {
    case captured
    case noAnnouncement
    case permissionRequired
    case failed
    case notApplicable
}

struct PassiveTopologyCaptureResult: Sendable {
    let state: PassiveTopologyCaptureState
    let neighbors: [NetworkNeighborObservation]
    let detail: String?
}

struct PassiveTopologyCollector: Sendable {
    private let client = TopologyHelperClient()

    func collect(interfaceName: String?, connectionKind: String) async -> PassiveTopologyCaptureResult {
        guard connectionKind == "Ethernet", let interfaceName, !interfaceName.isEmpty else {
            return PassiveTopologyCaptureResult(state: .notApplicable, neighbors: [], detail: nil)
        }
        let response = await client.capture(interfaceName: interfaceName)
        let neighbors = response.neighbors.compactMap { neighbor -> NetworkNeighborObservation? in
            guard let discoveryProtocol = LinkDiscoveryProtocol(rawValue: neighbor.discoveryProtocol) else { return nil }
            let identity = neighbor.chassisID ?? neighbor.sourceMAC ?? neighbor.systemName
            guard let identity else { return nil }
            return NetworkNeighborObservation(
                id: [neighbor.discoveryProtocol, identity, neighbor.portID].compactMap { $0 }.joined(separator: ":"),
                discoveryProtocol: discoveryProtocol,
                systemName: neighbor.systemName,
                chassisID: neighbor.chassisID,
                portID: neighbor.portID,
                platform: neighbor.platform,
                managementAddress: neighbor.managementAddress,
                sourceMAC: neighbor.sourceMAC.flatMap(IEEEOUIResolver.normalize),
                vendor: NetworkIdentityCollector.vendor(for: neighbor.sourceMAC ?? neighbor.chassisID),
                capturedAt: Date()
            )
        }
        if response.state == .captured, !neighbors.isEmpty {
            return PassiveTopologyCaptureResult(state: .captured, neighbors: neighbors, detail: nil)
        }
        if response.state == .serviceUnavailable {
            return PassiveTopologyCaptureResult(
                state: .permissionRequired,
                neighbors: [],
                detail: "Activez le helper LLDP/CDP signé dans Données et confidentialité."
            )
        }
        if response.state == .rejected || response.state == .failed {
            return PassiveTopologyCaptureResult(state: .failed, neighbors: [], detail: "La collecte LLDP/CDP n’a pas pu démarrer sur \(interfaceName).")
        }
        return PassiveTopologyCaptureResult(
            state: .noAnnouncement,
            neighbors: [],
            detail: "Aucune annonce LLDP/CDP reçue pendant cette fenêtre sur \(interfaceName)."
        )
    }
}

enum TcpdumpDiscoveryParser {
    private struct Builder {
        var discoveryProtocol: LinkDiscoveryProtocol
        var sourceMAC: String?
        var systemName: String?
        var chassisID: String?
        var portID: String?
        var platform: String?
        var managementAddress: String?
    }

    static func parse(_ output: String, capturedAt: Date = Date()) -> [NetworkNeighborObservation] {
        var results: [NetworkNeighborObservation] = []
        var builder: Builder?
        var pendingField: String?

        func finish() {
            guard let current = builder else { return }
            let identity = current.chassisID ?? current.sourceMAC ?? current.systemName
            guard identity != nil else { builder = nil; return }
            let key = [current.discoveryProtocol.rawValue, identity, current.portID]
                .compactMap { $0 }
                .joined(separator: ":")
            let macCandidate = current.sourceMAC ?? current.chassisID.flatMap(IEEEOUIResolver.normalize)
            results.append(NetworkNeighborObservation(
                id: key,
                discoveryProtocol: current.discoveryProtocol,
                systemName: current.systemName,
                chassisID: current.chassisID,
                portID: current.portID,
                platform: current.platform,
                managementAddress: current.managementAddress,
                sourceMAC: macCandidate.flatMap(IEEEOUIResolver.normalize),
                vendor: NetworkIdentityCollector.vendor(for: macCandidate),
                capturedAt: capturedAt
            ))
            builder = nil
        }

        for rawLine in output.split(separator: "\n", omittingEmptySubsequences: false) {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            let lower = line.lowercased()
            let startsLLDP = lower.contains("ethertype lldp") || lower.contains("0x88cc")
            let startsCDP = lower.contains("01:00:0c:cc:cc:cc") || (builder == nil && lower.hasPrefix("cdpv"))
            if startsLLDP || startsCDP {
                finish()
                builder = Builder(
                    discoveryProtocol: startsLLDP ? .lldp : .cdp,
                    sourceMAC: sourceMAC(from: line),
                    systemName: nil,
                    chassisID: nil,
                    portID: nil,
                    platform: nil,
                    managementAddress: nil
                )
                pendingField = nil
                continue
            }
            guard builder != nil else { continue }

            if lower.contains("chassis id tlv") { pendingField = "chassis"; continue }
            if lower.contains("port id tlv") { pendingField = "port"; continue }
            if lower.contains("system name tlv") {
                if let inlineName = valueAfterLastColon(line) {
                    builder?.systemName = inlineName
                    pendingField = nil
                } else {
                    pendingField = "name"
                }
                continue
            }
            if lower.contains("system description tlv") { pendingField = "platform"; continue }
            if lower.contains("management address tlv") { pendingField = "management"; continue }

            if lower.contains("device-id") {
                builder?.systemName = valueAfterLastColon(line)
            } else if lower.contains("port-id") {
                builder?.portID = valueAfterLastColon(line)
            } else if lower.contains("platform") {
                builder?.platform = valueAfterLastColon(line)
            } else if lower.contains("ipv4") || lower.contains("management address") {
                if let address = firstIPv4(in: line) {
                    builder?.managementAddress = address
                    pendingField = nil
                }
            } else if let field = pendingField, !line.isEmpty {
                let value = valueAfterLastColon(line) ?? line
                switch field {
                case "chassis": builder?.chassisID = firstMAC(in: line) ?? value
                case "port": builder?.portID = value
                case "name": builder?.systemName = value
                case "platform": builder?.platform = value
                case "management": builder?.managementAddress = firstIPv4(in: value) ?? value
                default: break
                }
                pendingField = nil
            }
        }
        finish()
        var unique: [String: NetworkNeighborObservation] = [:]
        for neighbor in results { unique[neighbor.id] = neighbor }
        return unique.values.sorted { $0.id < $1.id }
    }

    private static func sourceMAC(from line: String) -> String? {
        guard let separator = line.range(of: " > ") else { return nil }
        let prefix = line[..<separator.lowerBound]
        return allMACs(in: String(prefix)).last
    }

    private static func valueAfterLastColon(_ line: String) -> String? {
        guard let index = line.lastIndex(of: ":") else { return nil }
        let cleanup = CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "'\""))
        let value = line[line.index(after: index)...].trimmingCharacters(in: cleanup)
        return value.isEmpty ? nil : value
    }

    private static func firstIPv4(in value: String) -> String? {
        value.split(whereSeparator: { $0.isWhitespace || $0 == "," || $0 == ";" })
            .map { $0.trimmingCharacters(in: CharacterSet(charactersIn: "()[]")) }
            .first { candidate in
                let parts = candidate.split(separator: ".")
                return parts.count == 4 && parts.allSatisfy { UInt8($0) != nil }
            }
    }

    private static func firstMAC(in value: String) -> String? {
        allMACs(in: value).first
    }

    private static func allMACs(in value: String) -> [String] {
        var addresses: [String] = []
        for token in value.split(whereSeparator: { $0.isWhitespace || $0 == "," || $0 == ">" }) {
            let candidate = token.trimmingCharacters(in: CharacterSet(charactersIn: "()[]{}"))
            if let normalized = IEEEOUIResolver.normalize(candidate) { addresses.append(normalized) }
        }
        return addresses
    }
}
