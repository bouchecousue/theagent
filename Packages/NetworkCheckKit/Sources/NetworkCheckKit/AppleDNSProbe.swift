import Foundation
import Darwin
import dnssd

public struct AppleDNSProbe: Sendable {
    public typealias Operation = @Sendable (String) async -> ApplicationDNSDiagnostic

    private let operation: Operation

    public init(operation: @escaping Operation) {
        self.operation = operation
    }

    public func run(publicBaseURL: URL) async -> ApplicationDNSDiagnostic {
        guard publicBaseURL.user == nil,
              publicBaseURL.password == nil,
              let hostname = publicBaseURL.host(percentEncoded: false) else {
            return ApplicationDNSDiagnostic(execution: .error)
        }
        return await operation(hostname)
    }

    public static func live(timeout: Duration = .seconds(3)) -> AppleDNSProbe {
        AppleDNSProbe { hostname in
            let clock = ContinuousClock()
            let started = clock.now
            let outcome = await withTaskGroup(of: DNSLookupOutcome.self) { group in
                group.addTask {
                    await resolve(hostname: hostname)
                }
                group.addTask {
                    do {
                        try await Task.sleep(for: timeout)
                        return .timeout
                    } catch {
                        return .cancelled
                    }
                }
                let first = await group.next() ?? .error
                group.cancelAll()
                return first
            }
            guard !Task.isCancelled else { return .notRun }
            let elapsed = durationMilliseconds(started.duration(to: clock.now))
            switch outcome {
            case .success(let addresses):
                return ApplicationDNSDiagnostic(
                    execution: .completed,
                    hostname: hostname,
                    resolvedAddresses: addresses,
                    durationMilliseconds: elapsed
                )
            case .timeout:
                return ApplicationDNSDiagnostic(
                    execution: .timeout,
                    hostname: hostname,
                    durationMilliseconds: elapsed
                )
            case .error:
                return ApplicationDNSDiagnostic(
                    execution: .error,
                    hostname: hostname,
                    durationMilliseconds: elapsed
                )
            case .cancelled:
                return .notRun
            }
        }
    }

    public static func fixed(_ result: ApplicationDNSDiagnostic) -> AppleDNSProbe {
        AppleDNSProbe { _ in result }
    }

    private static func resolve(hostname: String) async -> DNSLookupOutcome {
        let state = DNSLookupState()
        var reference: DNSServiceRef?
        let flags = DNSServiceFlags(0)
        let protocols = DNSServiceProtocol(
            kDNSServiceProtocol_IPv4 | kDNSServiceProtocol_IPv6
        )
        let startError = hostname.withCString { hostnamePointer in
            DNSServiceGetAddrInfo(
                &reference,
                flags,
                0,
                protocols,
                hostnamePointer,
                dnsLookupCallback,
                Unmanaged.passUnretained(state).toOpaque()
            )
        }
        guard startError == kDNSServiceErr_NoError, let reference else {
            return .error
        }
        state.install(reference: reference)
        let queueError = DNSServiceSetDispatchQueue(
            reference,
            DispatchQueue(label: "fr.bouchecousue.networkcheck.dns")
        )
        guard queueError == kDNSServiceErr_NoError else {
            state.finish(.error)
            return .error
        }

        return await withTaskCancellationHandler {
            await state.result()
        } onCancel: {
            state.finish(.cancelled)
        }
    }
}

private enum DNSLookupOutcome: Sendable {
    case success([String])
    case timeout
    case error
    case cancelled
}

private final class DNSLookupState: @unchecked Sendable {
    private let lock = NSLock()
    private var reference: DNSServiceRef?
    private var continuation: CheckedContinuation<DNSLookupOutcome, Never>?
    private var terminalOutcome: DNSLookupOutcome?
    private var addresses = Set<String>()

    func install(reference: DNSServiceRef) {
        lock.lock()
        self.reference = reference
        lock.unlock()
    }

    func result() async -> DNSLookupOutcome {
        await withCheckedContinuation { continuation in
            lock.lock()
            if let terminalOutcome {
                lock.unlock()
                continuation.resume(returning: terminalOutcome)
            } else {
                self.continuation = continuation
                lock.unlock()
            }
        }
    }

    func receive(
        flags: DNSServiceFlags,
        error: DNSServiceErrorType,
        address: UnsafePointer<sockaddr>?
    ) {
        guard error == kDNSServiceErr_NoError else {
            finish(.error)
            return
        }

        lock.lock()
        if flags & kDNSServiceFlagsAdd != 0,
           let resolved = numericIPAddress(address) {
            addresses.insert(resolved)
        }
        let hasMore = flags & kDNSServiceFlagsMoreComing != 0
        let resolvedAddresses = addresses.sorted()
        lock.unlock()

        if !hasMore {
            finish(resolvedAddresses.isEmpty ? .error : .success(resolvedAddresses))
        }
    }

    func finish(_ outcome: DNSLookupOutcome) {
        lock.lock()
        guard terminalOutcome == nil else {
            lock.unlock()
            return
        }
        terminalOutcome = outcome
        let continuation = continuation
        self.continuation = nil
        let reference = reference
        self.reference = nil
        lock.unlock()

        if let reference {
            DNSServiceRefDeallocate(reference)
        }
        continuation?.resume(returning: outcome)
    }
}

private let dnsLookupCallback: DNSServiceGetAddrInfoReply = {
    _, flags, _, errorCode, _, address, _, context in
    guard let context else { return }
    let state = Unmanaged<DNSLookupState>.fromOpaque(context).takeUnretainedValue()
    state.receive(flags: flags, error: errorCode, address: address)
}

private func numericIPAddress(_ address: UnsafePointer<sockaddr>?) -> String? {
    guard let address else { return nil }
    var buffer = [CChar](repeating: 0, count: Int(NI_MAXHOST))
    let result = buffer.withUnsafeMutableBufferPointer { output in
        getnameinfo(
            address,
            socklen_t(address.pointee.sa_len),
            output.baseAddress,
            socklen_t(output.count),
            nil,
            0,
            NI_NUMERICHOST
        )
    }
    guard result == 0 else { return nil }
    return String(
        decoding: buffer.prefix(while: { $0 != 0 }).map { UInt8(bitPattern: $0) },
        as: UTF8.self
    ).lowercased()
}

private func durationMilliseconds(_ duration: Duration) -> Double {
    let components = duration.components
    return Double(components.seconds) * 1_000
        + Double(components.attoseconds) / 1_000_000_000_000_000
}
