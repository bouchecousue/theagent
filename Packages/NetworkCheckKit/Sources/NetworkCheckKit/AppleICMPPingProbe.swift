import Foundation

#if canImport(Darwin)
import Darwin
#endif

/// A bounded ICMP echo observation. A missing echo reply is deliberately not
/// modelled as proof that Internet access is down because many networks filter
/// ICMP while allowing application traffic.
public struct ICMPPingDiagnostic: Codable, Equatable, Sendable {
    public enum Execution: String, Codable, Sendable {
        case completed
        case timeout
        case permissionDenied = "permission_denied"
        case networkUnavailable = "network_unavailable"
        case unsupported
        case cancelled
        case error
        case notRun = "not_run"
    }

    public let execution: Execution
    public let target: String
    public let attempts: Int
    public let replies: Int
    public let latency: LatencyStatistics?

    public var lossPercentage: Double? {
        guard attempts > 0 else { return nil }
        return Double(attempts - replies) / Double(attempts) * 100
    }

    public init(
        execution: Execution,
        target: String = AppleICMPPingProbe.target,
        attempts: Int = 0,
        replies: Int = 0,
        latencySamples: [Double] = []
    ) {
        let boundedAttempts = (0...AppleICMPPingProbe.maximumAttempts).contains(attempts)
            ? attempts
            : 0
        let boundedReplies = (0...boundedAttempts).contains(replies) ? replies : 0
        let statistics = LatencyStatistics(samples: latencySamples)
        let validTarget = target == AppleICMPPingProbe.target

        switch execution {
        case .completed where validTarget
            && boundedAttempts > 0
            && boundedReplies > 0
            && latencySamples.count == boundedReplies
            && statistics != nil:
            self.execution = .completed
            self.target = target
            self.attempts = boundedAttempts
            self.replies = boundedReplies
            self.latency = statistics
        case .timeout where validTarget
            && boundedAttempts > 0
            && boundedReplies == 0
            && latencySamples.isEmpty:
            self.execution = .timeout
            self.target = target
            self.attempts = boundedAttempts
            self.replies = 0
            self.latency = nil
        case .permissionDenied, .networkUnavailable, .unsupported, .cancelled, .error, .notRun:
            self.execution = execution
            self.target = AppleICMPPingProbe.target
            self.attempts = boundedAttempts
            self.replies = 0
            self.latency = nil
        default:
            self.execution = .error
            self.target = AppleICMPPingProbe.target
            self.attempts = boundedAttempts
            self.replies = 0
            self.latency = nil
        }
    }

    public static let notRun = ICMPPingDiagnostic(execution: .notRun)

    static func aggregate(
        target: String = AppleICMPPingProbe.target,
        outcomes: [ICMPPingAttemptOutcome]
    ) -> ICMPPingDiagnostic {
        guard !outcomes.isEmpty, outcomes.count <= AppleICMPPingProbe.maximumAttempts else {
            return ICMPPingDiagnostic(execution: .error)
        }
        let samples = outcomes.compactMap { outcome -> Double? in
            guard case .reply(let milliseconds) = outcome else { return nil }
            return milliseconds
        }
        guard !samples.isEmpty else {
            return ICMPPingDiagnostic(
                execution: .timeout,
                target: target,
                attempts: outcomes.count
            )
        }
        return ICMPPingDiagnostic(
            execution: .completed,
            target: target,
            attempts: outcomes.count,
            replies: samples.count,
            latencySamples: samples
        )
    }
}

enum ICMPPingAttemptOutcome: Equatable, Sendable {
    case reply(milliseconds: Double)
    case timeout
}

/// Sends exactly three sequential IPv4 ICMP echo requests to Cloudflare's
/// public diagnostic address. The destination, cardinality and timeouts are not
/// user configurable, so this probe cannot become a subnet or host scanner.
public struct AppleICMPPingProbe: Sendable {
    public typealias Operation = @Sendable () async -> ICMPPingDiagnostic

    public static let target = "1.1.1.1"
    public static let maximumAttempts = 3
    public static let timeoutPerAttemptMilliseconds = 600

    private let operation: Operation

    public init(operation: @escaping Operation) {
        self.operation = operation
    }

    public func run() async -> ICMPPingDiagnostic {
        guard !Task.isCancelled else {
            return ICMPPingDiagnostic(execution: .cancelled)
        }
        return await operation()
    }

    public static func fixed(_ result: ICMPPingDiagnostic) -> AppleICMPPingProbe {
        AppleICMPPingProbe { result }
    }

    public static func live() -> AppleICMPPingProbe {
        AppleICMPPingProbe {
            #if os(iOS)
            return await withCheckedContinuation { continuation in
                DispatchQueue.global(qos: .utility).async {
                    continuation.resume(returning: performBoundedIPv4Probe())
                }
            }
            #else
            return ICMPPingDiagnostic(execution: .unsupported)
            #endif
        }
    }

    #if os(iOS)
    private enum AttemptResult {
        case reply(milliseconds: Double)
        case timeout
        case systemError(Int32)
    }

    private static func performBoundedIPv4Probe() -> ICMPPingDiagnostic {
        let descriptor = Darwin.socket(
            PF_INET,
            SOCK_DGRAM,
            IPPROTO_ICMP
        )
        guard descriptor >= 0 else {
            return failure(for: errno, completedAttempts: 0)
        }
        defer { Darwin.close(descriptor) }

        let currentFlags = fcntl(descriptor, F_GETFL, 0)
        guard currentFlags >= 0,
              fcntl(descriptor, F_SETFL, currentFlags | O_NONBLOCK) == 0 else {
            return failure(for: errno, completedAttempts: 0)
        }

        var destination = sockaddr_in()
        destination.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        destination.sin_family = sa_family_t(AF_INET)
        destination.sin_port = 0
        guard target.withCString({ inet_pton(AF_INET, $0, &destination.sin_addr) }) == 1 else {
            return ICMPPingDiagnostic(execution: .error)
        }

        let nonce = packetNonce()
        let identifier = UInt16(nonce[0]) << 8 | UInt16(nonce[1])
        let payload = Array("BCTECH01".utf8) + Array(nonce.dropFirst(2).prefix(14))
        var outcomes: [ICMPPingAttemptOutcome] = []

        for attemptIndex in 0..<maximumAttempts {
            let sequence = UInt16(attemptIndex + 1)
            let packet = ICMPv4EchoCodec.echoRequest(
                identifier: identifier,
                sequence: sequence,
                payload: payload
            )
            let sent = packet.withUnsafeBytes { packetBuffer in
                withUnsafePointer(to: &destination) { destinationPointer in
                    destinationPointer.withMemoryRebound(
                        to: sockaddr.self,
                        capacity: 1
                    ) { socketAddress in
                        Darwin.sendto(
                            descriptor,
                            packetBuffer.baseAddress,
                            packetBuffer.count,
                            0,
                            socketAddress,
                            socklen_t(MemoryLayout<sockaddr_in>.size)
                        )
                    }
                }
            }
            guard sent == packet.count else {
                if outcomes.contains(where: { if case .reply = $0 { true } else { false } }) {
                    return ICMPPingDiagnostic.aggregate(outcomes: outcomes)
                }
                return failure(for: errno, completedAttempts: outcomes.count)
            }

            switch waitForReply(
                descriptor: descriptor,
                destination: destination,
                sequence: sequence,
                payload: payload
            ) {
            case .reply(let milliseconds):
                outcomes.append(.reply(milliseconds: milliseconds))
            case .timeout:
                outcomes.append(.timeout)
            case .systemError(let errorNumber):
                if outcomes.contains(where: { if case .reply = $0 { true } else { false } }) {
                    return ICMPPingDiagnostic.aggregate(outcomes: outcomes)
                }
                return failure(
                    for: errorNumber,
                    completedAttempts: outcomes.count + 1
                )
            }
        }

        return ICMPPingDiagnostic.aggregate(outcomes: outcomes)
    }

    private static func waitForReply(
        descriptor: Int32,
        destination: sockaddr_in,
        sequence: UInt16,
        payload: [UInt8]
    ) -> AttemptResult {
        let started = DispatchTime.now().uptimeNanoseconds
        let budget = UInt64(timeoutPerAttemptMilliseconds) * 1_000_000
        let deadline = started + budget

        while true {
            let now = DispatchTime.now().uptimeNanoseconds
            guard now < deadline else { return .timeout }
            let remainingNanoseconds = deadline - now
            let remainingMilliseconds = max(
                1,
                Int32((remainingNanoseconds + 999_999) / 1_000_000)
            )
            var pollDescriptor = pollfd(
                fd: descriptor,
                events: Int16(POLLIN),
                revents: 0
            )
            let ready = Darwin.poll(&pollDescriptor, 1, remainingMilliseconds)
            if ready == 0 { return .timeout }
            if ready < 0 {
                if errno == EINTR { continue }
                return .systemError(errno)
            }
            if pollDescriptor.revents & Int16(POLLNVAL) != 0 {
                return .systemError(EBADF)
            }

            var buffer = [UInt8](repeating: 0, count: 2_048)
            var source = sockaddr_in()
            var sourceLength = socklen_t(MemoryLayout<sockaddr_in>.size)
            let received = buffer.withUnsafeMutableBytes { receiveBuffer in
                withUnsafeMutablePointer(to: &source) { sourcePointer in
                    sourcePointer.withMemoryRebound(
                        to: sockaddr.self,
                        capacity: 1
                    ) { socketAddress in
                        Darwin.recvfrom(
                            descriptor,
                            receiveBuffer.baseAddress,
                            receiveBuffer.count,
                            0,
                            socketAddress,
                            &sourceLength
                        )
                    }
                }
            }
            if received < 0 {
                if errno == EAGAIN || errno == EWOULDBLOCK || errno == EINTR {
                    continue
                }
                return .systemError(errno)
            }
            guard source.sin_family == destination.sin_family,
                  source.sin_addr.s_addr == destination.sin_addr.s_addr else {
                continue
            }
            let response = Array(buffer.prefix(received))
            guard ICMPv4EchoCodec.isMatchingEchoReply(
                response,
                sequence: sequence,
                payload: payload
            ) else {
                continue
            }
            let finished = DispatchTime.now().uptimeNanoseconds
            return .reply(milliseconds: Double(finished - started) / 1_000_000)
        }
    }

    private static func failure(
        for errorNumber: Int32,
        completedAttempts: Int
    ) -> ICMPPingDiagnostic {
        let execution: ICMPPingDiagnostic.Execution
        switch errorNumber {
        case EACCES, EPERM:
            execution = .permissionDenied
        case EAFNOSUPPORT, EPROTONOSUPPORT, EPROTOTYPE:
            execution = .unsupported
        case ENETDOWN, ENETUNREACH, EHOSTDOWN, EHOSTUNREACH, EADDRNOTAVAIL:
            execution = .networkUnavailable
        default:
            execution = .error
        }
        return ICMPPingDiagnostic(
            execution: execution,
            attempts: min(max(completedAttempts, 0), maximumAttempts)
        )
    }

    private static func packetNonce() -> [UInt8] {
        var uuid = UUID().uuid
        return withUnsafeBytes(of: &uuid) { Array($0) }
    }
    #endif
}

enum ICMPv4EchoCodec {
    private static let headerLength = 8

    static func echoRequest(
        identifier: UInt16,
        sequence: UInt16,
        payload: [UInt8]
    ) -> [UInt8] {
        var packet = [UInt8](repeating: 0, count: headerLength + payload.count)
        packet[0] = 8
        packet[1] = 0
        write(identifier, to: &packet, offset: 4)
        write(sequence, to: &packet, offset: 6)
        packet.replaceSubrange(headerLength..., with: payload)
        write(checksum(packet), to: &packet, offset: 2)
        return packet
    }

    static func isMatchingEchoReply(
        _ bytes: [UInt8],
        sequence: UInt16,
        payload: [UInt8]
    ) -> Bool {
        let offset: Int
        if let version = bytes.first.map({ $0 >> 4 }), version == 4 {
            guard bytes.count >= 20 else { return false }
            let ipv4HeaderLength = Int(bytes[0] & 0x0f) * 4
            guard ipv4HeaderLength >= 20,
                  bytes.count >= ipv4HeaderLength + headerLength,
                  bytes[9] == UInt8(IPPROTO_ICMP) else {
                return false
            }
            offset = ipv4HeaderLength
        } else {
            offset = 0
        }

        guard bytes.count == offset + headerLength + payload.count,
              bytes[offset] == 0,
              bytes[offset + 1] == 0,
              read(bytes, offset: offset + 6) == sequence,
              Array(bytes[(offset + headerLength)...]) == payload else {
            return false
        }
        return checksum(Array(bytes[offset...])) == 0
    }

    static func checksum(_ bytes: [UInt8]) -> UInt16 {
        var sum: UInt32 = 0
        var index = 0
        while index + 1 < bytes.count {
            sum += UInt32(UInt16(bytes[index]) << 8 | UInt16(bytes[index + 1]))
            index += 2
        }
        if index < bytes.count {
            sum += UInt32(UInt16(bytes[index]) << 8)
        }
        while sum >> 16 != 0 {
            sum = (sum & 0xffff) + (sum >> 16)
        }
        return ~UInt16(sum & 0xffff)
    }

    private static func write(_ value: UInt16, to bytes: inout [UInt8], offset: Int) {
        bytes[offset] = UInt8(value >> 8)
        bytes[offset + 1] = UInt8(value & 0xff)
    }

    private static func read(_ bytes: [UInt8], offset: Int) -> UInt16 {
        UInt16(bytes[offset]) << 8 | UInt16(bytes[offset + 1])
    }
}
