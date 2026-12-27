import Foundation

/// Offline resolver for the public IEEE Registration Authority MAC registries.
///
/// The bundled database contains MA-L (/24), MA-M (/28), and MA-S (/36)
/// assignments. Locally administered and multicast addresses are deliberately
/// rejected: their prefix must not be presented as evidence of a manufacturer.
struct IEEEOUIResolver: Sendable {
    enum Registry: String, Sendable {
        case maL = "MA-L"
        case maM = "MA-M"
        case maS = "MA-S"

        var prefixLength: Int {
            switch self {
            case .maL: 24
            case .maM: 28
            case .maS: 36
            }
        }

        init?(prefixLength: Int) {
            switch prefixLength {
            case 24: self = .maL
            case 28: self = .maM
            case 36: self = .maS
            default: return nil
            }
        }
    }

    struct Assignment: Equatable, Sendable {
        let registry: Registry
        let prefix: String
        let organization: String

        var prefixLength: Int { registry.prefixLength }
    }

    enum ResolutionStatus: Equatable, Sendable {
        case matched
        case unknown
        case rejectedUnspecified
        case rejectedLocallyAdministered
        case rejectedMulticast
        case invalid
    }

    struct Resolution: Equatable, Sendable {
        let status: ResolutionStatus
        let normalizedAddress: String?
        let assignment: Assignment?
        let isLocallyAdministered: Bool
        let isMulticast: Bool

        var organization: String? { assignment?.organization }
    }

    enum DatabaseError: Error, Equatable {
        case resourceNotFound(String)
        case invalidLine(number: Int, contents: String)
        case invalidPrefix(number: Int, prefixLength: Int, prefix: String)
        case duplicatePrefix(prefixLength: Int, prefix: String)
        case emptyDatabase
    }

    private let maLAssignments: [UInt64: Assignment]
    private let maMAssignments: [UInt64: Assignment]
    private let maSAssignments: [UInt64: Assignment]

    var assignmentCount: Int {
        maLAssignments.count + maMAssignments.count + maSAssignments.count
    }

    init(tsv: String) throws {
        var maL: [UInt64: Assignment] = [:]
        var maM: [UInt64: Assignment] = [:]
        var maS: [UInt64: Assignment] = [:]

        for (zeroBasedLineNumber, rawLine) in tsv.components(separatedBy: .newlines).enumerated() {
            let lineNumber = zeroBasedLineNumber + 1
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !line.isEmpty, !line.hasPrefix("#") else { continue }

            let columns = line.split(
                separator: "\t",
                maxSplits: 2,
                omittingEmptySubsequences: false
            )
            guard columns.count == 3,
                  let prefixLength = Int(columns[0]),
                  let registry = Registry(prefixLength: prefixLength) else {
                throw DatabaseError.invalidLine(number: lineNumber, contents: line)
            }

            let prefix = String(columns[1]).uppercased()
            let organization = String(columns[2]).trimmingCharacters(in: .whitespacesAndNewlines)
            let expectedHexLength = prefixLength / 4
            guard prefix.count == expectedHexLength,
                  prefix.allSatisfy(\.isHexDigit),
                  let key = UInt64(prefix, radix: 16),
                  !organization.isEmpty else {
                throw DatabaseError.invalidPrefix(
                    number: lineNumber,
                    prefixLength: prefixLength,
                    prefix: prefix
                )
            }

            let assignment = Assignment(
                registry: registry,
                prefix: prefix,
                organization: organization
            )

            switch registry {
            case .maL:
                try Self.insert(assignment, key: key, into: &maL)
            case .maM:
                try Self.insert(assignment, key: key, into: &maM)
            case .maS:
                try Self.insert(assignment, key: key, into: &maS)
            }
        }

        guard !maL.isEmpty || !maM.isEmpty || !maS.isEmpty else {
            throw DatabaseError.emptyDatabase
        }

        maLAssignments = maL
        maMAssignments = maM
        maSAssignments = maS
    }

    init(contentsOf url: URL) throws {
        try self.init(tsv: String(contentsOf: url, encoding: .utf8))
    }

    static func bundled(
        in bundle: Bundle = .main,
        resourceName: String = "IEEEOUI"
    ) throws -> IEEEOUIResolver {
        guard let url = bundle.url(forResource: resourceName, withExtension: "tsv") else {
            throw DatabaseError.resourceNotFound("\(resourceName).tsv")
        }
        return try IEEEOUIResolver(contentsOf: url)
    }

    /// Resolves an EUI-48/MAC-48 address without making a network request.
    /// Common colon, hyphen, dotted, and compact notations are accepted.
    func resolve(_ address: String) -> Resolution {
        guard let parsedAddress = Self.parse(address) else {
            return Resolution(
                status: .invalid,
                normalizedAddress: nil,
                assignment: nil,
                isLocallyAdministered: false,
                isMulticast: false
            )
        }

        let firstOctet = UInt8((parsedAddress >> 40) & 0xFF)
        let isMulticast = firstOctet & 0x01 != 0
        let isLocallyAdministered = firstOctet & 0x02 != 0
        let normalizedAddress = Self.normalizedAddress(parsedAddress)

        if parsedAddress == 0 {
            return Resolution(
                status: .rejectedUnspecified,
                normalizedAddress: normalizedAddress,
                assignment: nil,
                isLocallyAdministered: false,
                isMulticast: false
            )
        }

        // Multicast takes precedence when both bits are set. Both flags remain
        // available so the caller can explain the rejection precisely.
        if isMulticast {
            return Resolution(
                status: .rejectedMulticast,
                normalizedAddress: normalizedAddress,
                assignment: nil,
                isLocallyAdministered: isLocallyAdministered,
                isMulticast: true
            )
        }

        if isLocallyAdministered {
            return Resolution(
                status: .rejectedLocallyAdministered,
                normalizedAddress: normalizedAddress,
                assignment: nil,
                isLocallyAdministered: true,
                isMulticast: false
            )
        }

        let assignment = maSAssignments[parsedAddress >> 12]
            ?? maMAssignments[parsedAddress >> 20]
            ?? maLAssignments[parsedAddress >> 24]

        return Resolution(
            status: assignment == nil ? .unknown : .matched,
            normalizedAddress: normalizedAddress,
            assignment: assignment,
            isLocallyAdministered: false,
            isMulticast: false
        )
    }

    func organization(for address: String) -> String? {
        resolve(address).organization
    }

    static func normalize(_ address: String) -> String? {
        parse(address).map(normalizedAddress)
    }

    private static func insert(
        _ assignment: Assignment,
        key: UInt64,
        into assignments: inout [UInt64: Assignment]
    ) throws {
        if let existing = assignments[key] {
            guard existing == assignment else {
                throw DatabaseError.duplicatePrefix(
                    prefixLength: assignment.prefixLength,
                    prefix: assignment.prefix
                )
            }
            return
        }
        assignments[key] = assignment
    }

    private static func parse(_ address: String) -> UInt64? {
        let separators = CharacterSet(charactersIn: ":-. ")
            .union(.whitespacesAndNewlines)
        let hexadecimalDigits = CharacterSet(charactersIn: "0123456789ABCDEFabcdef")
        let compactScalars = address.unicodeScalars.filter { !separators.contains($0) }
        guard compactScalars.count == 12,
              compactScalars.allSatisfy({ hexadecimalDigits.contains($0) }) else {
            return nil
        }
        return UInt64(String(String.UnicodeScalarView(compactScalars)), radix: 16)
    }

    private static func normalizedAddress(_ address: UInt64) -> String {
        let compact = String(format: "%012llX", address)
        return stride(from: 0, to: compact.count, by: 2)
            .map { offset in
                let start = compact.index(compact.startIndex, offsetBy: offset)
                let end = compact.index(start, offsetBy: 2)
                return String(compact[start..<end])
            }
            .joined(separator: ":")
    }
}
