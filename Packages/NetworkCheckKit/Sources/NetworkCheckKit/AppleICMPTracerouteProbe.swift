import Foundation

#if canImport(Darwin)
import Darwin
#endif

public struct ICMPTracerouteHop: Codable, Equatable, Sendable {
    public enum Response: String, Codable, Sendable {
        case timeExceeded = "time_exceeded"
        case destinationReached = "destination_reached"
        case destinationUnreachable = "destination_unreachable"
        case timeout
    }

    public let hop: Int
    public let address: String?
    public let latencyMilliseconds: Double?
    public let response: Response

    public init(
        hop: Int,
        address: String?,
        latencyMilliseconds: Double?,
        response: Response
    ) {
        self.hop = min(max(hop, 1), AppleICMPTracerouteProbe.maximumHopCount)
        self.address = Self.numericAddress(address)
        if let latencyMilliseconds,
           latencyMilliseconds.isFinite,
           latencyMilliseconds >= 0,
           latencyMilliseconds <= 60_000,
           response != .timeout {
            self.latencyMilliseconds = latencyMilliseconds
        } else {
            self.latencyMilliseconds = nil
        }
        self.response = response
    }

    private static func numericAddress(_ rawValue: String?) -> String? {
        guard let rawValue else { return nil }
        let value = String(rawValue.prefix(80))
        #if canImport(Darwin)
        var ipv4 = in_addr()
        guard value.withCString({ inet_pton(AF_INET, $0, &ipv4) }) == 1 else {
            return nil
        }
        return value
        #else
        return value.isEmpty ? nil : value
        #endif
    }
}

public struct ICMPTracerouteDiagnostic: Codable, Equatable, Sendable {
    public enum Execution: String, Codable, Sendable {
        case completed
        case partial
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
    public let hops: [ICMPTracerouteHop]

    public var reachedDestination: Bool {
        hops.contains { $0.response == .destinationReached }
    }

    public var responsiveHopCount: Int {
        hops.filter { $0.response != .timeout }.count
    }

    public init(
        execution: Execution,
        target: String = AppleICMPTracerouteProbe.target,
        hops: [ICMPTracerouteHop] = []
    ) {
        let boundedHops = Array(hops.prefix(AppleICMPTracerouteProbe.maximumHopCount))
        let ordered = zip(boundedHops, boundedHops.dropFirst()).allSatisfy {
            $0.hop < $1.hop
        }
        let targetIsValid = target == AppleICMPTracerouteProbe.target
        let reached = boundedHops.contains { $0.response == .destinationReached }
        let responsive = boundedHops.contains { $0.response != .timeout }

        guard targetIsValid, ordered else {
            self.execution = .error
            self.target = AppleICMPTracerouteProbe.target
            self.hops = []
            return
        }

        switch execution {
        case .completed where reached:
            self.execution = .completed
            self.target = target
            self.hops = boundedHops
        case .partial where responsive && !reached:
            self.execution = .partial
            self.target = target
            self.hops = boundedHops
        case .timeout where !responsive && !boundedHops.isEmpty:
            self.execution = .timeout
            self.target = target
            self.hops = boundedHops
        case .permissionDenied, .networkUnavailable, .unsupported, .cancelled, .error, .notRun:
            self.execution = execution
            self.target = AppleICMPTracerouteProbe.target
            self.hops = boundedHops
        default:
            self.execution = .error
            self.target = AppleICMPTracerouteProbe.target
            self.hops = []
        }
    }

    public static let notRun = ICMPTracerouteDiagnostic(execution: .notRun)
}

/// Performs a bounded IPv4 ICMP traceroute to Cloudflare's diagnostic address.
///
/// The probe is best effort on iOS: Apple supports non-privileged ICMP datagram
/// sockets for echo requests, but does not guarantee that every OS/network
/// combination delivers ICMP Time Exceeded responses to such a socket. A path
/// that cannot be observed is therefore reported as unavailable/timeout, never
/// synthesized from HTTP or TCP timings.
public struct AppleICMPTracerouteProbe: Sendable {
    public typealias Operation = @Sendable () async -> ICMPTracerouteDiagnostic

    public static let target = "1.1.1.1"
    public static let maximumHopCount = 18
    public static let timeoutPerHopMilliseconds = 500
    static let cancellationPollSliceMilliseconds = 25

    private let operation: Operation

    public init(operation: @escaping Operation) {
        self.operation = operation
    }

    public func run() async -> ICMPTracerouteDiagnostic {
        guard !Task.isCancelled else {
            return ICMPTracerouteDiagnostic(execution: .cancelled)
        }
        return await operation()
    }

    public static func fixed(
        _ result: ICMPTracerouteDiagnostic
    ) -> AppleICMPTracerouteProbe {
        AppleICMPTracerouteProbe { result }
    }

    public static func live() -> AppleICMPTracerouteProbe {
        #if os(iOS)
        return cancellableBlocking { cancellation in
            performBoundedIPv4Trace(cancellation: cancellation)
        }
        #else
        return AppleICMPTracerouteProbe {
            ICMPTracerouteDiagnostic(execution: .unsupported)
        }
        #endif
    }

    /// Bridges the blocking BSD socket loop to Swift concurrency while keeping
    /// cancellation observable by the worker running outside the task executor.
    /// Internal visibility also lets the cancellation contract be tested without
    /// sending packets from a unit test.
    static func cancellableBlocking(
        _ operation: @escaping @Sendable (
            _ cancellation: ICMPTracerouteCancellationState
        ) -> ICMPTracerouteDiagnostic
    ) -> AppleICMPTracerouteProbe {
        AppleICMPTracerouteProbe {
            let cancellation = ICMPTracerouteCancellationState()
            return await withTaskCancellationHandler {
                await withCheckedContinuation { continuation in
                    DispatchQueue.global(qos: .utility).async {
                        continuation.resume(returning: operation(cancellation))
                    }
                }
            } onCancel: {
                cancellation.cancel()
            }
        }
    }

    #if os(iOS)
    private enum AttemptResult {
        case response(
            address: String,
            latencyMilliseconds: Double,
            kind: ICMPv4TracerouteCodec.Response
        )
        case timeout
        case cancelled
        case systemError(Int32)
    }

    private static func performBoundedIPv4Trace(
        cancellation: ICMPTracerouteCancellationState
    ) -> ICMPTracerouteDiagnostic {
        guard !cancellation.isCancelled else {
            return ICMPTracerouteDiagnostic(execution: .cancelled)
        }
        let descriptor = Darwin.socket(PF_INET, SOCK_DGRAM, IPPROTO_ICMP)
        guard descriptor >= 0 else {
            return failure(for: errno)
        }
        defer { Darwin.close(descriptor) }

        let currentFlags = fcntl(descriptor, F_GETFL, 0)
        guard currentFlags >= 0,
              fcntl(descriptor, F_SETFL, currentFlags | O_NONBLOCK) == 0 else {
            return failure(for: errno)
        }

        var destination = sockaddr_in()
        destination.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        destination.sin_family = sa_family_t(AF_INET)
        destination.sin_port = 0
        guard target.withCString({ inet_pton(AF_INET, $0, &destination.sin_addr) }) == 1 else {
            return ICMPTracerouteDiagnostic(execution: .error)
        }

        let nonce = packetNonce()
        let identifier = UInt16(nonce[0]) << 8 | UInt16(nonce[1])
        let payload = Array("BCTRACE1".utf8) + Array(nonce.dropFirst(2).prefix(14))
        var hops: [ICMPTracerouteHop] = []

        for hopNumber in 1...maximumHopCount {
            guard !cancellation.isCancelled else {
                return ICMPTracerouteDiagnostic(execution: .cancelled, hops: hops)
            }
            var ttl = Int32(hopNumber)
            guard let setTTLResult = cancellation.performUnlessCancelled({
                setsockopt(
                    descriptor,
                    IPPROTO_IP,
                    IP_TTL,
                    &ttl,
                    socklen_t(MemoryLayout<Int32>.size)
                )
            }) else {
                return ICMPTracerouteDiagnostic(execution: .cancelled, hops: hops)
            }
            guard setTTLResult == 0 else {
                return partialOrFailure(hops: hops, errorNumber: errno)
            }

            let sequence = UInt16(hopNumber)
            let packet = ICMPv4EchoCodec.echoRequest(
                identifier: identifier,
                sequence: sequence,
                payload: payload
            )
            guard let sent = cancellation.performUnlessCancelled({
                packet.withUnsafeBytes { packetBuffer in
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
            }) else {
                return ICMPTracerouteDiagnostic(execution: .cancelled, hops: hops)
            }
            guard sent == packet.count else {
                return partialOrFailure(hops: hops, errorNumber: errno)
            }

            switch waitForResponse(
                descriptor: descriptor,
                destination: destination,
                identifier: identifier,
                sequence: sequence,
                payload: payload,
                cancellation: cancellation
            ) {
            case let .response(address, latency, kind):
                let response: ICMPTracerouteHop.Response = switch kind {
                case .timeExceeded: .timeExceeded
                case .echoReply: .destinationReached
                case .destinationUnreachable: .destinationUnreachable
                }
                hops.append(
                    ICMPTracerouteHop(
                        hop: hopNumber,
                        address: address,
                        latencyMilliseconds: latency,
                        response: response
                    )
                )
                if response == .destinationReached {
                    return ICMPTracerouteDiagnostic(execution: .completed, hops: hops)
                }
                if response == .destinationUnreachable {
                    return ICMPTracerouteDiagnostic(execution: .partial, hops: hops)
                }
            case .timeout:
                hops.append(
                    ICMPTracerouteHop(
                        hop: hopNumber,
                        address: nil,
                        latencyMilliseconds: nil,
                        response: .timeout
                    )
                )
            case .cancelled:
                return ICMPTracerouteDiagnostic(execution: .cancelled, hops: hops)
            case .systemError(let errorNumber):
                return partialOrFailure(hops: hops, errorNumber: errorNumber)
            }
        }

        let execution: ICMPTracerouteDiagnostic.Execution = hops.contains {
            $0.response != .timeout
        } ? .partial : .timeout
        return ICMPTracerouteDiagnostic(execution: execution, hops: hops)
    }

    private static func waitForResponse(
        descriptor: Int32,
        destination: sockaddr_in,
        identifier: UInt16,
        sequence: UInt16,
        payload: [UInt8],
        cancellation: ICMPTracerouteCancellationState
    ) -> AttemptResult {
        let started = DispatchTime.now().uptimeNanoseconds
        let deadline = started + UInt64(timeoutPerHopMilliseconds) * 1_000_000

        while true {
            guard !cancellation.isCancelled else { return .cancelled }
            let now = DispatchTime.now().uptimeNanoseconds
            guard now < deadline else { return .timeout }
            let remaining = deadline - now
            let remainingMilliseconds = max(
                1,
                Int32((remaining + 999_999) / 1_000_000)
            )
            var pollDescriptor = pollfd(
                fd: descriptor,
                events: Int16(POLLIN),
                revents: 0
            )
            let ready = Darwin.poll(
                &pollDescriptor,
                1,
                min(
                    remainingMilliseconds,
                    Int32(cancellationPollSliceMilliseconds)
                )
            )
            if cancellation.isCancelled { return .cancelled }
            if ready == 0 { continue }
            if ready < 0 {
                if errno == EINTR { continue }
                return .systemError(errno)
            }
            if pollDescriptor.revents & Int16(POLLNVAL) != 0 {
                return .systemError(EBADF)
            }
            guard pollDescriptor.revents & Int16(POLLIN) != 0 else {
                continue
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
            guard !cancellation.isCancelled else { return .cancelled }

            let responseBytes = Array(buffer.prefix(received))
            guard let response = ICMPv4TracerouteCodec.response(
                responseBytes,
                sequence: sequence,
                payload: payload,
                targetAddress: target,
                identifier: identifier
            ), let sourceAddress = numericAddress(source.sin_addr) else {
                continue
            }
            if response == .echoReply,
               source.sin_addr.s_addr != destination.sin_addr.s_addr {
                continue
            }
            let finished = DispatchTime.now().uptimeNanoseconds
            return .response(
                address: sourceAddress,
                latencyMilliseconds: Double(finished - started) / 1_000_000,
                kind: response
            )
        }
    }

    private static func numericAddress(_ address: in_addr) -> String? {
        var address = address
        var buffer = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
        guard inet_ntop(AF_INET, &address, &buffer, socklen_t(buffer.count)) != nil else {
            return nil
        }
        return String(
            decoding: buffer.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) },
            as: UTF8.self
        )
    }

    private static func partialOrFailure(
        hops: [ICMPTracerouteHop],
        errorNumber: Int32
    ) -> ICMPTracerouteDiagnostic {
        if hops.contains(where: { $0.response != .timeout }) {
            return ICMPTracerouteDiagnostic(execution: .partial, hops: hops)
        }
        return failure(for: errorNumber)
    }

    private static func failure(for errorNumber: Int32) -> ICMPTracerouteDiagnostic {
        let execution: ICMPTracerouteDiagnostic.Execution = switch errorNumber {
        case EACCES, EPERM: .permissionDenied
        case EAFNOSUPPORT, EPROTONOSUPPORT, EPROTOTYPE: .unsupported
        case ENETDOWN, ENETUNREACH, EHOSTDOWN, EHOSTUNREACH, EADDRNOTAVAIL:
            .networkUnavailable
        default: .error
        }
        return ICMPTracerouteDiagnostic(execution: execution)
    }

    private static func packetNonce() -> [UInt8] {
        var uuid = UUID().uuid
        return withUnsafeBytes(of: &uuid) { Array($0) }
    }
    #endif
}

/// `Task.isCancelled` is not inherited by the GCD worker used for BSD socket
/// calls. This lock-backed signal makes cancellation visible there and makes
/// the final cancellation check atomic with a send/setsockopt operation.
final class ICMPTracerouteCancellationState: @unchecked Sendable {
    private let lock = NSLock()
    private var cancelled = false

    var isCancelled: Bool {
        lock.lock()
        defer { lock.unlock() }
        return cancelled
    }

    func cancel() {
        lock.lock()
        cancelled = true
        lock.unlock()
    }

    func performUnlessCancelled<T>(_ operation: () -> T) -> T? {
        lock.lock()
        defer { lock.unlock() }
        guard !cancelled else { return nil }
        return operation()
    }
}

enum ICMPv4TracerouteCodec {
    enum Response: Equatable {
        case timeExceeded
        case echoReply
        case destinationUnreachable
    }

    static func response(
        _ bytes: [UInt8],
        sequence: UInt16,
        payload: [UInt8],
        targetAddress: String,
        identifier: UInt16? = nil
    ) -> Response? {
        guard !bytes.isEmpty,
              bytes.count <= 2_048,
              !payload.isEmpty,
              payload.count <= 256 else {
            return nil
        }
        if ICMPv4EchoCodec.isMatchingEchoReply(
            bytes,
            sequence: sequence,
            payload: payload
        ) {
            guard identifier == nil || echoIdentifier(in: bytes) == identifier else {
                return nil
            }
            return .echoReply
        }

        let outerOffset: Int
        if bytes.first.map({ $0 >> 4 }) == 4 {
            guard bytes.count >= 20 else { return nil }
            let headerLength = Int(bytes[0] & 0x0f) * 4
            guard headerLength >= 20,
                  bytes.count >= headerLength + 8,
                  bytes[9] == UInt8(IPPROTO_ICMP) else {
                return nil
            }
            outerOffset = headerLength
        } else {
            outerOffset = 0
        }

        guard bytes.count >= outerOffset + 8 else { return nil }
        let type = bytes[outerOffset]
        let code = bytes[outerOffset + 1]
        let response: Response
        switch (type, code) {
        case (11, 0): response = .timeExceeded
        case (3, 0...15): response = .destinationUnreachable
        default: return nil
        }

        let innerIPOffset = outerOffset + 8
        guard bytes.count >= innerIPOffset + 20,
              bytes[innerIPOffset] >> 4 == 4 else {
            return nil
        }
        let innerIPHeaderLength = Int(bytes[innerIPOffset] & 0x0f) * 4
        let innerICMPOffset = innerIPOffset + innerIPHeaderLength
        let innerTotalLength = Int(readUInt16(bytes, offset: innerIPOffset + 2))
        let fragmentField = readUInt16(bytes, offset: innerIPOffset + 6)
        guard innerIPHeaderLength >= 20,
              innerIPHeaderLength <= 60,
              innerTotalLength >= innerIPHeaderLength + 8,
              fragmentField & 0x1fff == 0,
              bytes.count >= innerICMPOffset + 8,
              bytes[innerIPOffset + 9] == UInt8(IPPROTO_ICMP),
              bytes[innerICMPOffset] == 8,
              bytes[innerICMPOffset + 1] == 0,
              readUInt16(bytes, offset: innerICMPOffset + 6) == sequence,
              identifier == nil
                || readUInt16(bytes, offset: innerICMPOffset + 4) == identifier,
              embeddedTarget(bytes, offset: innerIPOffset) == targetAddress else {
            return nil
        }
        return response
    }

    private static func echoIdentifier(in bytes: [UInt8]) -> UInt16? {
        let offset: Int
        if bytes.first.map({ $0 >> 4 }) == 4 {
            guard bytes.count >= 20 else { return nil }
            let headerLength = Int(bytes[0] & 0x0f) * 4
            guard headerLength >= 20, headerLength <= 60 else { return nil }
            offset = headerLength
        } else {
            offset = 0
        }
        guard bytes.count >= offset + 8 else { return nil }
        return readUInt16(bytes, offset: offset + 4)
    }

    private static func embeddedTarget(_ bytes: [UInt8], offset: Int) -> String? {
        guard bytes.count >= offset + 20 else { return nil }
        var address = in_addr()
        withUnsafeMutableBytes(of: &address) { addressBytes in
            addressBytes.copyBytes(from: bytes[(offset + 16)..<(offset + 20)])
        }
        var buffer = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
        guard inet_ntop(AF_INET, &address, &buffer, socklen_t(buffer.count)) != nil else {
            return nil
        }
        return String(
            decoding: buffer.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) },
            as: UTF8.self
        )
    }

    private static func readUInt16(_ bytes: [UInt8], offset: Int) -> UInt16 {
        UInt16(bytes[offset]) << 8 | UInt16(bytes[offset + 1])
    }
}
