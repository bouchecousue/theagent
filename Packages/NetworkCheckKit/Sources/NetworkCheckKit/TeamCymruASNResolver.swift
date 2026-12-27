import Foundation
import Darwin
import dnssd

public struct ASNOriginRecord: Equatable, Sendable {
    public let asn: Int
    public let routedPrefix: String
    public let registry: String
    public let asDescription: String?

    public init(
        asn: Int,
        routedPrefix: String,
        registry: String,
        asDescription: String? = nil
    ) {
        self.asn = asn
        self.routedPrefix = routedPrefix
        self.registry = registry
        self.asDescription = asDescription
    }
}

/// Resolves one public IP through Team Cymru's cacheable DNS TXT community
/// interface. It performs at most two sequential queries: the IP origin lookup,
/// then the validated ASN-description lookup.
public struct TeamCymruASNResolver: Sendable {
    public typealias Operation = @Sendable (String) async -> [String]

    private let operation: Operation

    public init(operation: @escaping Operation) {
        self.operation = operation
    }

    public func resolve(ipAddress: String) async -> ASNOriginRecord? {
        guard let queryName = Self.queryName(for: ipAddress) else { return nil }
        let records = await operation(queryName)
        guard !Task.isCancelled,
              let origin = Self.parse(records: records, containing: ipAddress),
              let detailsQueryName = Self.detailsQueryName(for: origin.asn) else {
            return nil
        }
        let detailsRecords = await operation(detailsQueryName)
        guard !Task.isCancelled else { return nil }
        let description = Self.parseDescription(
            records: detailsRecords,
            expectedASN: origin.asn,
            expectedRegistry: origin.registry
        )
        return ASNOriginRecord(
            asn: origin.asn,
            routedPrefix: origin.routedPrefix,
            registry: origin.registry,
            asDescription: description
        )
    }

    public static func live(timeout: Duration = .seconds(2)) -> TeamCymruASNResolver {
        TeamCymruASNResolver { queryName in
            await withTaskGroup(of: TeamCymruTXTOutcome.self) { group in
                group.addTask {
                    await resolveTXT(queryName: queryName)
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
                if case .success(let records) = first {
                    return records
                }
                return []
            }
        }
    }

    public static func fixed(_ records: [String]) -> TeamCymruASNResolver {
        TeamCymruASNResolver { _ in records }
    }

    static func queryName(for ipAddress: String) -> String? {
        guard let binary = teamCymruBinaryIPAddress(ipAddress) else { return nil }
        switch binary.family {
        case .ipv4:
            let reversed = binary.bytes.reversed().map(String.init).joined(separator: ".")
            return "\(reversed).origin.asn.cymru.com"
        case .ipv6:
            let hexadecimal = binary.bytes.flatMap { byte -> [Character] in
                let digits = Array("0123456789abcdef")
                return [digits[Int(byte >> 4)], digits[Int(byte & 0x0f)]]
            }
            let reversed = hexadecimal.reversed().map(String.init).joined(separator: ".")
            return "\(reversed).origin6.asn.cymru.com"
        }
    }

    static func detailsQueryName(for asn: Int) -> String? {
        guard (1...4_294_967_295).contains(asn) else { return nil }
        return "AS\(asn).asn.cymru.com"
    }

    static func parse(
        records: [String],
        containing ipAddress: String
    ) -> ASNOriginRecord? {
        let uniqueRecords = Set(records)
        guard (1...maximumTeamCymruOriginRecords).contains(uniqueRecords.count) else {
            return nil
        }

        let origins = uniqueRecords.compactMap {
            parseOriginRecord($0, containing: ipAddress)
        }
        guard origins.count == uniqueRecords.count,
              let first = origins.first,
              origins.allSatisfy({
                  $0.asn == first.asn && $0.registry == first.registry
              }) else {
            return nil
        }

        return origins.sorted {
            let leftLength = teamCymruPrefixLength($0.routedPrefix)
            let rightLength = teamCymruPrefixLength($1.routedPrefix)
            if leftLength != rightLength { return leftLength > rightLength }
            return $0.routedPrefix < $1.routedPrefix
        }.first
    }

    private static func parseOriginRecord(
        _ record: String,
        containing ipAddress: String
    ) -> ASNOriginRecord? {
        guard record.utf8.count <= 256,
              !record.unicodeScalars.contains(where: teamCymruForbiddenScalar) else {
            return nil
        }
        let fields = record.split(separator: "|", omittingEmptySubsequences: false)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        guard fields.count == 5 else { return nil }

        let asnTokens = fields[0].split(whereSeparator: { $0.isWhitespace })
        guard asnTokens.count == 1,
              let numericASN = Int(asnTokens[0]),
              (1...4_294_967_295).contains(numericASN),
              let prefix = canonicalTeamCymruPrefix(
                  fields[1],
                  containing: ipAddress
              ),
              fields[2].range(
                  of: "^[A-Z]{2}$",
                  options: .regularExpression
              ) != nil else { return nil }

        let registry = fields[3].lowercased()
        guard registry == fields[3],
              ["afrinic", "apnic", "arin", "lacnic", "ripencc"].contains(registry),
              fields[4].range(
                  of: "^[0-9]{4}-[0-9]{2}-[0-9]{2}$",
                  options: .regularExpression
              ) != nil else { return nil }

        return ASNOriginRecord(
            asn: numericASN,
            routedPrefix: prefix,
            registry: registry
        )
    }

    static func parseDescription(
        records: [String],
        expectedASN: Int,
        expectedRegistry: String
    ) -> String? {
        guard (1...4_294_967_295).contains(expectedASN),
              ["afrinic", "apnic", "arin", "lacnic", "ripencc"]
                .contains(expectedRegistry),
              let record = uniqueBoundedRecord(records) else {
            return nil
        }
        let fields = record.split(separator: "|", omittingEmptySubsequences: false)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        guard fields.count == 5,
              fields[0].range(of: "^[0-9]{1,10}$", options: .regularExpression) != nil,
              Int(fields[0]) == expectedASN,
              fields[1].range(of: "^[A-Z]{2}$", options: .regularExpression) != nil,
              fields[2] == expectedRegistry,
              fields[3].range(
                  of: "^[0-9]{4}-[0-9]{2}-[0-9]{2}$",
                  options: .regularExpression
              ) != nil else {
            return nil
        }
        let description = fields[4]
        guard !description.isEmpty,
              description.utf8.count <= 192,
              description == description.trimmingCharacters(in: .whitespacesAndNewlines),
              !description.unicodeScalars.contains(where: teamCymruForbiddenScalar) else {
            return nil
        }
        return description
    }

    private static func uniqueBoundedRecord(_ records: [String]) -> String? {
        let uniqueRecords = Set(records)
        guard uniqueRecords.count == 1,
              let record = uniqueRecords.first,
              record.utf8.count <= 256,
              !record.unicodeScalars.contains(where: teamCymruForbiddenScalar) else {
            return nil
        }
        return record
    }

    private static func resolveTXT(queryName: String) async -> TeamCymruTXTOutcome {
        guard queryName.count <= 253,
              queryName.range(
                  of: "^(?:[0-9a-f.]+\\.origin6?\\.asn\\.cymru\\.com|AS[1-9][0-9]{0,9}\\.asn\\.cymru\\.com)$",
                  options: .regularExpression
              ) != nil else { return .error }

        let state = TeamCymruTXTState()
        var reference: DNSServiceRef?
        let startError = queryName.withCString { queryPointer in
            DNSServiceQueryRecord(
                &reference,
                DNSServiceFlags(0),
                0,
                queryPointer,
                UInt16(kDNSServiceType_TXT),
                UInt16(kDNSServiceClass_IN),
                teamCymruTXTCallback,
                Unmanaged.passUnretained(state).toOpaque()
            )
        }
        guard startError == kDNSServiceErr_NoError, let reference else {
            return .error
        }
        state.install(reference: reference)
        let queueError = DNSServiceSetDispatchQueue(
            reference,
            DispatchQueue(label: "fr.bouchecousue.networkcheck.asn-txt")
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

private enum TeamCymruTXTOutcome: Sendable {
    case success([String])
    case timeout
    case error
    case cancelled
}

private final class TeamCymruTXTState: @unchecked Sendable {
    private let lock = NSLock()
    private var reference: DNSServiceRef?
    private var continuation: CheckedContinuation<TeamCymruTXTOutcome, Never>?
    private var terminalOutcome: TeamCymruTXTOutcome?
    private var records = Set<String>()
    private var receivedRecordCount = 0

    func install(reference: DNSServiceRef) {
        lock.lock()
        self.reference = reference
        lock.unlock()
    }

    func result() async -> TeamCymruTXTOutcome {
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
        recordType: UInt16,
        recordClass: UInt16,
        length: UInt16,
        data: UnsafeRawPointer?
    ) {
        guard error == kDNSServiceErr_NoError,
              recordType == UInt16(kDNSServiceType_TXT),
              recordClass == UInt16(kDNSServiceClass_IN),
              flags & kDNSServiceFlagsAdd != 0,
              let record = boundedTXTRecord(length: length, data: data) else {
            finish(.error)
            return
        }

        lock.lock()
        receivedRecordCount += 1
        records.insert(record)
        let tooMany = receivedRecordCount > maximumTeamCymruOriginRecords
        let hasMore = flags & kDNSServiceFlagsMoreComing != 0
        let resolvedRecords = records.sorted()
        lock.unlock()

        if tooMany {
            finish(.error)
        } else if !hasMore {
            finish(resolvedRecords.isEmpty ? .error : .success(resolvedRecords))
        }
    }

    func finish(_ outcome: TeamCymruTXTOutcome) {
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

private let teamCymruTXTCallback: DNSServiceQueryRecordReply = {
    _, flags, _, errorCode, _, recordType, recordClass, length, data, _, context in
    guard let context else { return }
    let state = Unmanaged<TeamCymruTXTState>.fromOpaque(context).takeUnretainedValue()
    state.receive(
        flags: flags,
        error: errorCode,
        recordType: recordType,
        recordClass: recordClass,
        length: length,
        data: data
    )
}

private func boundedTXTRecord(
    length: UInt16,
    data: UnsafeRawPointer?
) -> String? {
    let count = Int(length)
    guard (2...512).contains(count), let data else { return nil }
    let bytes = Array(UnsafeRawBufferPointer(start: data, count: count))
    var cursor = 0
    var segmentCount = 0
    var payload: [UInt8] = []
    payload.reserveCapacity(min(count, 256))
    while cursor < bytes.count {
        segmentCount += 1
        guard segmentCount <= 4 else { return nil }
        let segmentLength = Int(bytes[cursor])
        cursor += 1
        guard segmentLength > 0,
              cursor + segmentLength <= bytes.count,
              payload.count + segmentLength <= 256 else { return nil }
        payload.append(contentsOf: bytes[cursor..<(cursor + segmentLength)])
        cursor += segmentLength
    }
    guard let value = String(bytes: payload, encoding: .utf8),
          !value.unicodeScalars.contains(where: teamCymruForbiddenScalar) else {
        return nil
    }
    return value
}

private struct TeamCymruBinaryIPAddress {
    let family: AddressFamily
    let bytes: [UInt8]
}

private func teamCymruBinaryIPAddress(_ value: String) -> TeamCymruBinaryIPAddress? {
    guard !value.isEmpty, value.count <= 45 else { return nil }
    var ipv4 = in_addr()
    if value.withCString({ inet_pton(AF_INET, $0, &ipv4) }) == 1 {
        return TeamCymruBinaryIPAddress(
            family: .ipv4,
            bytes: withUnsafeBytes(of: &ipv4) { Array($0) }
        )
    }
    var ipv6 = in6_addr()
    if value.withCString({ inet_pton(AF_INET6, $0, &ipv6) }) == 1 {
        return TeamCymruBinaryIPAddress(
            family: .ipv6,
            bytes: withUnsafeBytes(of: &ipv6) { Array($0) }
        )
    }
    return nil
}

private func canonicalTeamCymruPrefix(
    _ prefix: String,
    containing address: String
) -> String? {
    guard prefix == prefix.trimmingCharacters(in: .whitespacesAndNewlines),
          prefix.count <= 80 else { return nil }
    let parts = prefix.split(separator: "/", omittingEmptySubsequences: false)
    guard parts.count == 2,
          let network = teamCymruBinaryIPAddress(String(parts[0])),
          let candidate = teamCymruBinaryIPAddress(address),
          network.family == candidate.family else { return nil }
    let lengthText = String(parts[1])
    guard lengthText.range(
        of: "^(?:0|[1-9][0-9]{0,2})$",
        options: .regularExpression
    ) != nil,
          let prefixLength = Int(lengthText),
          prefixLength <= network.bytes.count * 8 else { return nil }

    var canonicalBytes = network.bytes
    let completeBytes = prefixLength / 8
    for index in 0..<completeBytes where network.bytes[index] != candidate.bytes[index] {
        return nil
    }
    let remainingBits = prefixLength % 8
    if remainingBits > 0 {
        let mask = UInt8(truncatingIfNeeded: 0xff << (8 - remainingBits))
        guard network.bytes[completeBytes] & mask
                == candidate.bytes[completeBytes] & mask else { return nil }
        canonicalBytes[completeBytes] &= mask
    }
    let firstHostByte = completeBytes + (remainingBits > 0 ? 1 : 0)
    if firstHostByte < canonicalBytes.count {
        for index in firstHostByte..<canonicalBytes.count {
            canonicalBytes[index] = 0
        }
    }
    guard canonicalBytes == network.bytes,
          let canonicalAddress = formatTeamCymruIPAddress(
              family: network.family,
              bytes: canonicalBytes
          ) else { return nil }
    return "\(canonicalAddress)/\(prefixLength)"
}

private let maximumTeamCymruOriginRecords = 8

private func teamCymruPrefixLength(_ prefix: String) -> Int {
    guard let suffix = prefix.split(separator: "/").last else { return -1 }
    return Int(suffix) ?? -1
}

private func formatTeamCymruIPAddress(
    family: AddressFamily,
    bytes: [UInt8]
) -> String? {
    var mutableBytes = bytes
    var output = [CChar](repeating: 0, count: Int(INET6_ADDRSTRLEN))
    let familyValue = family == .ipv4 ? AF_INET : AF_INET6
    let result = mutableBytes.withUnsafeMutableBytes { buffer in
        inet_ntop(familyValue, buffer.baseAddress, &output, socklen_t(output.count))
    }
    guard result != nil else { return nil }
    return String(
        decoding: output.prefix(while: { $0 != 0 }).map { UInt8(bitPattern: $0) },
        as: UTF8.self
    ).lowercased()
}

private func teamCymruForbiddenScalar(_ scalar: UnicodeScalar) -> Bool {
    let code = scalar.value
    return code < 0x20
        || (0x7f...0x9f).contains(code)
        || (0x202a...0x202e).contains(code)
        || (0x2066...0x2069).contains(code)
}
