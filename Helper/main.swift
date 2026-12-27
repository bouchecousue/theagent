import Darwin
import Foundation
import SystemConfiguration

private let applicationRequirement = "identifier \"fr.bouchecousue.theagent\" and anchor apple generic and certificate leaf[subject.OU] = \"\(topologyTeamIdentifier)\""

private final class TopologyDaemonDelegate: NSObject, NSXPCListenerDelegate {
    private let service = TopologyDaemonService()

    func listener(_ listener: NSXPCListener, shouldAcceptNewConnection connection: NSXPCConnection) -> Bool {
        connection.setCodeSigningRequirement(applicationRequirement)
        connection.exportedInterface = NSXPCInterface(with: TopologyCaptureServiceProtocol.self)
        connection.exportedObject = service
        connection.resume()
        return true
    }
}

private final class TopologyDaemonService: NSObject, TopologyCaptureServiceProtocol, @unchecked Sendable {
    private let captureQueue = DispatchQueue(label: "fr.bouchecousue.theagent.topologyd.capture")
    private let stateLock = NSLock()
    private var captureInProgress = false
    private var lastCaptureAt: [String: Date] = [:]

    func captureTopology(onInterface interfaceName: String, withReply reply: @escaping (NSData) -> Void) {
        let replyBox = XPCReplyBox(reply)
        guard beginCapture(on: interfaceName) else {
            let response = TopologyXPCResponse(state: .rejected, neighbors: [], detail: "capture_busy_or_rate_limited")
            replyBox.reply(((try? JSONEncoder().encode(response)) ?? Data()) as NSData)
            return
        }
        captureQueue.async {
            defer { self.endCapture(on: interfaceName) }
            let response = Self.capture(interfaceName: interfaceName)
            let data = (try? JSONEncoder().encode(response)) ?? Data()
            replyBox.reply(data as NSData)
        }
    }

    private func beginCapture(on interfaceName: String) -> Bool {
        stateLock.lock()
        defer { stateLock.unlock() }
        guard !captureInProgress else { return false }
        if let lastCapture = lastCaptureAt[interfaceName], Date().timeIntervalSince(lastCapture) < 5 {
            return false
        }
        captureInProgress = true
        return true
    }

    private func endCapture(on interfaceName: String) {
        stateLock.lock()
        lastCaptureAt[interfaceName] = Date()
        captureInProgress = false
        stateLock.unlock()
    }

    private static func capture(interfaceName: String) -> TopologyXPCResponse {
        guard InterfaceValidator.isPhysicalEthernet(interfaceName) else {
            return TopologyXPCResponse(state: .rejected, neighbors: [], detail: "invalid_ethernet_interface")
        }

        let filter = "(ether proto 0x88cc) or (ether dst 01:00:0c:cc:cc:cc and ether[14:4] = 0xaaaa0300 and ether[18:4] = 0x000c2000)"
        let result = BoundedTcpdump.run(
            arguments: ["-i", interfaceName, "-nn", "-e", "-vvv", "-l", "-s", "512", "-c", "16", filter]
        )
        let neighbors = TopologyDaemonParser.parse(result.output)
        if !neighbors.isEmpty {
            return TopologyXPCResponse(state: .captured, neighbors: neighbors, detail: nil)
        }
        if result.started, result.status == 0 || result.timedOut {
            return TopologyXPCResponse(state: .noAnnouncement, neighbors: [], detail: nil)
        }
        return TopologyXPCResponse(state: .failed, neighbors: [], detail: "capture_failed")
    }
}

private final class XPCReplyBox: @unchecked Sendable {
    let reply: (NSData) -> Void

    init(_ reply: @escaping (NSData) -> Void) {
        self.reply = reply
    }
}

private enum InterfaceValidator {
    static func isPhysicalEthernet(_ name: String) -> Bool {
        guard (1...15).contains(name.utf8.count),
              name.unicodeScalars.allSatisfy({ CharacterSet.alphanumerics.contains($0) }),
              if_nametoindex(name) != 0,
              let interfaces = SCNetworkInterfaceCopyAll() as? [SCNetworkInterface],
              let interface = interfaces.first(where: { SCNetworkInterfaceGetBSDName($0) as String? == name }),
              SCNetworkInterfaceGetInterfaceType(interface) as String? == kSCNetworkInterfaceTypeEthernet as String else {
            return false
        }
        return true
    }
}

private struct CaptureProcessResult {
    let started: Bool
    let status: Int32
    let output: String
    let timedOut: Bool
}

private enum BoundedTcpdump {
    static func run(arguments: [String]) -> CaptureProcessResult {
        let process = Process()
        let pipe = Pipe()
        let output = BoundedOutput(limit: 64 * 1_024)
        let completion = DispatchSemaphore(value: 0)

        process.executableURL = URL(fileURLWithPath: "/usr/sbin/tcpdump")
        process.arguments = arguments
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        pipe.fileHandleForReading.readabilityHandler = { handle in
            output.append(handle.availableData)
        }
        process.terminationHandler = { _ in completion.signal() }

        do {
            try process.run()
        } catch {
            pipe.fileHandleForReading.readabilityHandler = nil
            return CaptureProcessResult(started: false, status: -1, output: "", timedOut: false)
        }

        let timedOut = completion.wait(timeout: .now() + 8) == .timedOut
        if timedOut {
            process.interrupt()
            if completion.wait(timeout: .now() + 1) == .timedOut {
                process.terminate()
                _ = completion.wait(timeout: .now() + 1)
            }
        }
        pipe.fileHandleForReading.readabilityHandler = nil
        output.append(pipe.fileHandleForReading.readDataToEndOfFile())
        return CaptureProcessResult(
            started: true,
            status: process.terminationStatus,
            output: output.string,
            timedOut: timedOut
        )
    }
}

private final class BoundedOutput: @unchecked Sendable {
    private let lock = NSLock()
    private let limit: Int
    private var data = Data()

    init(limit: Int) {
        self.limit = limit
    }

    func append(_ chunk: Data) {
        guard !chunk.isEmpty else { return }
        lock.lock()
        if data.count < limit {
            data.append(chunk.prefix(limit - data.count))
        }
        lock.unlock()
    }

    var string: String {
        lock.lock()
        let snapshot = data
        lock.unlock()
        return String(decoding: snapshot, as: UTF8.self)
    }
}

private enum TopologyDaemonParser {
    private struct Builder {
        let discoveryProtocol: String
        var sourceMAC: String?
        var systemName: String?
        var chassisID: String?
        var portID: String?
        var platform: String?
        var managementAddress: String?
    }

    static func parse(_ output: String) -> [TopologyXPCNeighbor] {
        var neighbors: [TopologyXPCNeighbor] = []
        var builder: Builder?
        var pendingField: String?

        func finish() {
            guard let item = builder,
                  item.chassisID != nil || item.sourceMAC != nil || item.systemName != nil else {
                builder = nil
                return
            }
            neighbors.append(TopologyXPCNeighbor(
                discoveryProtocol: item.discoveryProtocol,
                sourceMAC: item.sourceMAC,
                systemName: item.systemName,
                chassisID: item.chassisID,
                portID: item.portID,
                platform: item.platform,
                managementAddress: item.managementAddress
            ))
            builder = nil
        }

        for rawLine in output.split(separator: "\n", omittingEmptySubsequences: false) {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            let lower = line.lowercased()
            let startsLLDP = lower.contains("ethertype lldp") || lower.contains("0x88cc")
            let startsCDP = lower.contains("01:00:0c:cc:cc:cc") && lower.contains("snap")
            if startsLLDP || startsCDP {
                finish()
                builder = Builder(
                    discoveryProtocol: startsLLDP ? "LLDP" : "CDP",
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
            if lower.contains("system name tlv") { pendingField = "name"; continue }
            if lower.contains("system description tlv") { pendingField = "platform"; continue }
            if lower.contains("management address tlv") { pendingField = "management"; continue }

            if lower.contains("device-id") {
                builder?.systemName = valueAfterLastColon(line)
            } else if lower.contains("port-id") {
                builder?.portID = valueAfterLastColon(line)
            } else if lower.contains("platform") {
                builder?.platform = valueAfterLastColon(line)
            } else if let field = pendingField, !line.isEmpty {
                let value = valueAfterLastColon(line) ?? line
                switch field {
                case "chassis": builder?.chassisID = firstMAC(in: value) ?? value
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

        var unique: [String: TopologyXPCNeighbor] = [:]
        for neighbor in neighbors {
            let key = [neighbor.discoveryProtocol, neighbor.chassisID, neighbor.sourceMAC, neighbor.systemName, neighbor.portID]
                .compactMap { $0 }
                .joined(separator: ":")
            unique[key] = neighbor
        }
        return unique.values.sorted {
            ($0.systemName ?? $0.chassisID ?? $0.sourceMAC ?? "") < ($1.systemName ?? $1.chassisID ?? $1.sourceMAC ?? "")
        }
    }

    private static func sourceMAC(from line: String) -> String? {
        guard let separator = line.range(of: " > ") else { return nil }
        return firstMAC(in: String(line[..<separator.lowerBound]))
    }

    private static func valueAfterLastColon(_ line: String) -> String? {
        guard let index = line.lastIndex(of: ":") else { return nil }
        let value = line[line.index(after: index)...].trimmingCharacters(in: .whitespacesAndNewlines)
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
        for token in value.split(whereSeparator: { $0.isWhitespace || $0 == "," || $0 == ">" }) {
            let candidate = token.trimmingCharacters(in: CharacterSet(charactersIn: "()[]{}"))
            let parts = candidate.split(separator: ":")
            if parts.count == 6, parts.allSatisfy({ $0.count == 2 && UInt8($0, radix: 16) != nil }) {
                return parts.map { $0.uppercased() }.joined(separator: ":")
            }
        }
        return nil
    }
}

private let listener = NSXPCListener(machServiceName: topologyDaemonLabel)
listener.setConnectionCodeSigningRequirement(applicationRequirement)
private let delegate = TopologyDaemonDelegate()
listener.delegate = delegate
listener.resume()
RunLoop.current.run()
