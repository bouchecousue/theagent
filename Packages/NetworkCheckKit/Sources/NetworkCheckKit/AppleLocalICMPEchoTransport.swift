import Foundation

#if canImport(Darwin)
import Darwin
#endif

/// Result of one bounded ICMPv4 echo sent to an explicit address.
///
/// Unlike `AppleICMPPingProbe`, this lower-level transport does not aggregate
/// measurements and is therefore suitable for a bounded, directly-connected
/// LAN discovery pass. Callers remain responsible for constraining targets.
public struct LocalICMPEchoResult: Equatable, Sendable {
    public enum Status: Equatable, Sendable {
        case reply
        case timeout
        case permissionDenied
        case networkUnavailable
        case unsupported
        case cancelled
        case invalidTarget
        case error(Int32)
    }

    public let target: String
    public let status: Status
    public let latencyMilliseconds: Double?

    public init(
        target: String,
        status: Status,
        latencyMilliseconds: Double? = nil
    ) {
        self.target = target
        self.status = status
        self.latencyMilliseconds = latencyMilliseconds
    }
}

/// Pins a LAN echo to the exact source address and BSD interface selected by
/// the caller's route assessment. This prevents a route change or a second
/// attached segment from silently redirecting an active discovery probe.
public struct LocalICMPEchoBinding: Equatable, Sendable {
    public let sourceIPv4Address: String
    public let interfaceName: String

    public init(sourceIPv4Address: String, interfaceName: String) {
        self.sourceIPv4Address = sourceIPv4Address
        self.interfaceName = interfaceName
    }
}

/// Injectable single-echo transport backed by a BSD ICMP datagram socket on
/// Apple platforms. The live implementation reuses the package's existing
/// `ICMPv4EchoCodec`; packet encoding and validation are not duplicated.
public struct AppleLocalICMPEchoTransport: Sendable {
    public typealias Operation = @Sendable (
        _ target: String,
        _ timeoutMilliseconds: Int
    ) async -> LocalICMPEchoResult
    public typealias BoundOperation = @Sendable (
        _ target: String,
        _ timeoutMilliseconds: Int,
        _ binding: LocalICMPEchoBinding?
    ) async -> LocalICMPEchoResult

    public static let minimumTimeoutMilliseconds = 25
    public static let maximumTimeoutMilliseconds = 1_000

    private let operation: BoundOperation

    public init(operation: @escaping Operation) {
        self.operation = { target, timeoutMilliseconds, _ in
            await operation(target, timeoutMilliseconds)
        }
    }

    public init(boundOperation: @escaping BoundOperation) {
        operation = boundOperation
    }

    public func probe(
        target: String,
        timeoutMilliseconds: Int,
        binding: LocalICMPEchoBinding? = nil
    ) async -> LocalICMPEchoResult {
        guard !Task.isCancelled else {
            return LocalICMPEchoResult(target: target, status: .cancelled)
        }
        let boundedTimeout = min(
            max(timeoutMilliseconds, Self.minimumTimeoutMilliseconds),
            Self.maximumTimeoutMilliseconds
        )
        return await operation(target, boundedTimeout, binding)
    }

    public static func fixed(
        _ operation: @escaping Operation
    ) -> AppleLocalICMPEchoTransport {
        AppleLocalICMPEchoTransport(operation: operation)
    }

    public static func fixedBound(
        _ operation: @escaping BoundOperation
    ) -> AppleLocalICMPEchoTransport {
        AppleLocalICMPEchoTransport(boundOperation: operation)
    }

    public static func live() -> AppleLocalICMPEchoTransport {
        AppleLocalICMPEchoTransport(boundOperation: { target, timeoutMilliseconds, binding in
            #if canImport(Darwin)
            guard isUnicastIPv4Literal(target) else {
                return LocalICMPEchoResult(target: target, status: .invalidTarget)
            }
            let result = await withCheckedContinuation { continuation in
                DispatchQueue.global(qos: .utility).async {
                    continuation.resume(
                        returning: performProbe(
                            target: target,
                            timeoutMilliseconds: timeoutMilliseconds,
                            binding: binding
                        )
                    )
                }
            }
            guard !Task.isCancelled else {
                return LocalICMPEchoResult(target: target, status: .cancelled)
            }
            return result
            #else
            return LocalICMPEchoResult(target: target, status: .unsupported)
            #endif
        })
    }

    #if canImport(Darwin)
    private static func performProbe(
        target: String,
        timeoutMilliseconds: Int,
        binding: LocalICMPEchoBinding?
    ) -> LocalICMPEchoResult {
        let descriptor = Darwin.socket(PF_INET, SOCK_DGRAM, IPPROTO_ICMP)
        guard descriptor >= 0 else {
            return failure(target: target, errorNumber: errno)
        }
        defer { Darwin.close(descriptor) }

        let currentFlags = fcntl(descriptor, F_GETFL, 0)
        guard currentFlags >= 0,
              fcntl(descriptor, F_SETFL, currentFlags | O_NONBLOCK) == 0 else {
            return failure(target: target, errorNumber: errno)
        }

        if let binding,
           let bindingError = bind(
               descriptor: descriptor,
               to: binding
           ) {
            return failure(target: target, errorNumber: bindingError)
        }

        var destination = sockaddr_in()
        destination.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        destination.sin_family = sa_family_t(AF_INET)
        destination.sin_port = 0
        guard target.withCString({ inet_pton(AF_INET, $0, &destination.sin_addr) }) == 1 else {
            return LocalICMPEchoResult(target: target, status: .invalidTarget)
        }

        var uuid = UUID().uuid
        let nonce = withUnsafeBytes(of: &uuid) { Array($0) }
        let sequence = UInt16(nonce[2]) << 8 | UInt16(nonce[3])
        let identifier = UInt16(nonce[0]) << 8 | UInt16(nonce[1])
        let payload = Array("BCLAN01".utf8) + Array(nonce.dropFirst(4).prefix(12))
        let packet = ICMPv4EchoCodec.echoRequest(
            identifier: identifier,
            sequence: sequence,
            payload: payload
        )

        let started = DispatchTime.now().uptimeNanoseconds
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
            return failure(target: target, errorNumber: errno)
        }

        let deadline = started + UInt64(timeoutMilliseconds) * 1_000_000
        while DispatchTime.now().uptimeNanoseconds < deadline {
            let now = DispatchTime.now().uptimeNanoseconds
            let remaining = deadline > now ? deadline - now : 0
            let remainingMilliseconds = max(
                1,
                Int32((remaining + 999_999) / 1_000_000)
            )
            var pollDescriptor = pollfd(
                fd: descriptor,
                events: Int16(POLLIN),
                revents: 0
            )
            let ready = Darwin.poll(&pollDescriptor, 1, remainingMilliseconds)
            if ready == 0 { break }
            if ready < 0 {
                if errno == EINTR { continue }
                return failure(target: target, errorNumber: errno)
            }
            if pollDescriptor.revents & Int16(POLLNVAL) != 0 {
                return failure(target: target, errorNumber: EBADF)
            }

            var bytes = [UInt8](repeating: 0, count: 2_048)
            var source = sockaddr_in()
            var sourceLength = socklen_t(MemoryLayout<sockaddr_in>.size)
            let received = bytes.withUnsafeMutableBytes { receiveBuffer in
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
                return failure(target: target, errorNumber: errno)
            }
            guard source.sin_family == destination.sin_family,
                  source.sin_addr.s_addr == destination.sin_addr.s_addr,
                  ICMPv4EchoCodec.isMatchingEchoReply(
                      Array(bytes.prefix(received)),
                      sequence: sequence,
                      payload: payload
                  ) else {
                continue
            }

            let finished = DispatchTime.now().uptimeNanoseconds
            return LocalICMPEchoResult(
                target: target,
                status: .reply,
                latencyMilliseconds: Double(finished - started) / 1_000_000
            )
        }

        return LocalICMPEchoResult(target: target, status: .timeout)
    }

    private static func bind(
        descriptor: Int32,
        to binding: LocalICMPEchoBinding
    ) -> Int32? {
        var source = sockaddr_in()
        source.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        source.sin_family = sa_family_t(AF_INET)
        source.sin_port = 0
        guard binding.sourceIPv4Address.withCString({
            inet_pton(AF_INET, $0, &source.sin_addr)
        }) == 1,
              isUnicastIPv4Literal(binding.sourceIPv4Address) else {
            return EINVAL
        }

        let interfaceIndex = binding.interfaceName.withCString(if_nametoindex)
        guard interfaceIndex != 0 else { return ENXIO }

        var boundedInterfaceIndex = interfaceIndex
        let interfaceStatus = setsockopt(
            descriptor,
            IPPROTO_IP,
            IP_BOUND_IF,
            &boundedInterfaceIndex,
            socklen_t(MemoryLayout<UInt32>.size)
        )
        guard interfaceStatus == 0 else { return errno }

        let sourceStatus = withUnsafePointer(to: &source) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.bind(
                    descriptor,
                    $0,
                    socklen_t(MemoryLayout<sockaddr_in>.size)
                )
            }
        }
        return sourceStatus == 0 ? nil : errno
    }

    private static func failure(
        target: String,
        errorNumber: Int32
    ) -> LocalICMPEchoResult {
        let status: LocalICMPEchoResult.Status
        switch errorNumber {
        case EACCES, EPERM:
            status = .permissionDenied
        case EAFNOSUPPORT, EPROTONOSUPPORT, EPROTOTYPE:
            status = .unsupported
        case ENETDOWN, ENETUNREACH, EHOSTDOWN, EHOSTUNREACH, EADDRNOTAVAIL:
            status = .networkUnavailable
        default:
            status = .error(errorNumber)
        }
        return LocalICMPEchoResult(target: target, status: status)
    }

    private static func isUnicastIPv4Literal(_ value: String) -> Bool {
        var address = in_addr()
        guard value.withCString({ inet_pton(AF_INET, $0, &address) }) == 1 else {
            return false
        }
        let rawValue = UInt32(bigEndian: address.s_addr)
        let firstOctet = rawValue >> 24
        return rawValue != 0
            && rawValue != UInt32.max
            && firstOctet != 0
            && firstOctet != 127
            && firstOctet < 224
    }
    #endif
}
