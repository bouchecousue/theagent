import Foundation

/// Public, non-personal registration details attached to an announced ASN.
///
/// Only a small allow-list of RIPE Database attributes is retained. Contact,
/// address, remarks and authentication attributes are never exposed by this
/// model.
public struct ASNRegistration: Codable, Equatable, Sendable {
    public let asName: String?
    public let organizationName: String?
    public let countryCode: String?
    public let registry: String

    public init(
        asName: String?,
        organizationName: String?,
        countryCode: String?,
        registry: String = "RIPE Database"
    ) {
        self.asName = asName
        self.organizationName = organizationName
        self.countryCode = countryCode
        self.registry = registry
    }
}

enum RipeDatabaseLookupError: Error, Equatable {
    case invalidResource
    case invalidResponse
    case invalidBinding
    case responseTooLarge
}

struct RipeDatabaseClient: Sendable {
    private static let origin = URL(string: "https://rest.db.ripe.net")!
    private static let maximumResponseBytes = 262_144
    private static let maximumObjectCount = 1
    private static let maximumAttributeCount = 2_048

    private let transport: ProbeHTTPTransport

    init(transport: ProbeHTTPTransport) {
        self.transport = transport
    }

    /// Performs one `aut-num` lookup and, when a validated `org` reference is
    /// present, one `organisation` lookup. No other request can be emitted.
    func registration(for asn: Int) async throws -> ASNRegistration? {
        guard validRipeDatabaseASN(asn) else {
            throw RipeDatabaseLookupError.invalidResource
        }

        let asnKey = "AS\(asn)"
        let autNumURL = try Self.objectURL(type: "aut-num", key: asnKey)
        let autNumEnvelope: RipeDatabaseEnvelope = try await fetch(autNumURL)
        let autNum = try Self.boundObject(
            autNumEnvelope,
            type: "aut-num",
            primaryAttribute: "aut-num",
            expectedKey: asnKey
        )

        let asName = Self.uniqueSafeText(
            autNum.attributes.values(named: "as-name"),
            maximumLength: 128
        )
        var organizationName: String?
        var countryCode: String?
        if let organizationHandle = Self.uniqueOrganizationHandle(
            autNum.attributes.values(named: "org")
        ) {
            let organizationURL = try Self.objectURL(
                type: "organisation",
                key: organizationHandle
            )
            do {
                let envelope: RipeDatabaseEnvelope = try await fetch(organizationURL)
                let organization = try Self.boundObject(
                    envelope,
                    type: "organisation",
                    primaryAttribute: "organisation",
                    expectedKey: organizationHandle
                )
                organizationName = Self.uniqueSafeText(
                    organization.attributes.values(named: "org-name"),
                    maximumLength: 256
                )
                countryCode = Self.uniqueCountry(
                    organization.attributes.values(named: "country")
                )
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                guard !Task.isCancelled else { throw CancellationError() }
            }
        }

        guard asName != nil || organizationName != nil || countryCode != nil else {
            return nil
        }
        return ASNRegistration(
            asName: asName,
            organizationName: organizationName,
            countryCode: countryCode
        )
    }

    private func fetch<T: Decodable>(_ url: URL) async throws -> T {
        guard Self.isAllowed(url) else {
            throw RipeDatabaseLookupError.invalidResource
        }
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.timeoutInterval = 3
        request.cachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        request.setValue("application/json", forHTTPHeaderField: "Accept")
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
        guard contentType == "application/json" else {
            throw ProbeTransportError.invalidContentType
        }
        guard data.count <= Self.maximumResponseBytes else {
            throw RipeDatabaseLookupError.responseTooLarge
        }
        return try JSONDecoder().decode(T.self, from: data)
    }

    private static func objectURL(type: String, key: String) throws -> URL {
        let validType = type == "aut-num" || type == "organisation"
        let validKey: Bool
        switch type {
        case "aut-num":
            validKey = key.range(
                of: "^AS[1-9][0-9]{0,9}$",
                options: .regularExpression
            ) != nil
        case "organisation":
            validKey = organizationHandle(key) != nil
        default:
            validKey = false
        }
        guard validType, validKey,
              let url = URL(string: "\(origin.absoluteString)/ripe/\(type)/\(key).json"),
              isAllowed(url) else {
            throw RipeDatabaseLookupError.invalidResource
        }
        return url
    }

    private static func isAllowed(_ url: URL) -> Bool {
        url.scheme == "https"
            && url.host == origin.host
            && url.port == nil
            && url.user == nil
            && url.password == nil
            && url.query == nil
            && url.fragment == nil
            && url.path.range(
                of: "^/ripe/(?:aut-num/AS[1-9][0-9]{0,9}|organisation/ORG-[A-Z0-9][A-Z0-9-]{0,47}-RIPE)\\.json$",
                options: .regularExpression
            ) != nil
    }

    private static func boundObject(
        _ envelope: RipeDatabaseEnvelope,
        type: String,
        primaryAttribute: String,
        expectedKey: String
    ) throws -> RipeDatabaseObject {
        guard envelope.objects.object.count == maximumObjectCount,
              let object = envelope.objects.object.first,
              object.type == type,
              object.source.id.lowercased() == "ripe",
              object.attributes.count <= maximumAttributeCount,
              object.primaryKey.count <= 4,
              object.primaryKey.values(named: primaryAttribute) == [expectedKey],
              object.attributes.values(named: primaryAttribute) == [expectedKey] else {
            throw RipeDatabaseLookupError.invalidBinding
        }
        return object
    }

    private static func uniqueSafeText(
        _ values: [String],
        maximumLength: Int
    ) -> String? {
        guard values.count == 1,
              let value = safeRipeDatabaseText(
                  values[0],
                  maximumLength: maximumLength
              ) else { return nil }
        return value
    }

    private static func uniqueCountry(_ values: [String]) -> String? {
        guard values.count == 1 else { return nil }
        let value = values[0].uppercased()
        guard value.range(of: "^[A-Z]{2}$", options: .regularExpression) != nil else {
            return nil
        }
        return value
    }

    private static func uniqueOrganizationHandle(_ values: [String]) -> String? {
        guard values.count == 1 else { return nil }
        return organizationHandle(values[0])
    }

    private static func organizationHandle(_ value: String) -> String? {
        let normalized = value.uppercased()
        guard normalized == value,
              normalized.range(
                  of: "^ORG-[A-Z0-9][A-Z0-9-]{0,47}-RIPE$",
                  options: .regularExpression
              ) != nil else { return nil }
        return normalized
    }
}

private struct RipeDatabaseEnvelope: Decodable {
    let objects: RipeDatabaseObjects
}

private struct RipeDatabaseObjects: Decodable {
    let object: [RipeDatabaseObject]

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        var objects = try container.nestedUnkeyedContainer(forKey: .object)
        if let count = objects.count, count > 1 {
            throw RipeDatabaseLookupError.invalidBinding
        }
        var decoded: [RipeDatabaseObject] = []
        while !objects.isAtEnd {
            guard decoded.count < 1 else {
                throw RipeDatabaseLookupError.invalidBinding
            }
            decoded.append(try objects.decode(RipeDatabaseObject.self))
        }
        object = decoded
    }

    private enum CodingKeys: String, CodingKey {
        case object
    }
}

private struct RipeDatabaseObject: Decodable {
    let type: String
    let source: Source
    let primaryKey: RipeDatabaseAttributes
    let attributes: RipeDatabaseAttributes

    struct Source: Decodable {
        let id: String
    }

    private enum CodingKeys: String, CodingKey {
        case type, source, attributes
        case primaryKey = "primary-key"
    }
}

private struct RipeDatabaseAttributes: Decodable {
    private static let retainedNames: Set<String> = [
        "aut-num", "as-name", "org", "country", "organisation", "org-name",
    ]

    let count: Int
    private let retained: [String: [String]]

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        var attributes = try container.nestedUnkeyedContainer(forKey: .attribute)
        if let count = attributes.count, count > 2_048 {
            throw RipeDatabaseLookupError.invalidBinding
        }
        var retained: [String: [String]] = [:]
        var decodedCount = 0
        while !attributes.isAtEnd {
            guard decodedCount < 2_048 else {
                throw RipeDatabaseLookupError.invalidBinding
            }
            let attribute = try attributes.decode(RipeDatabaseAttribute.self)
            decodedCount += 1
            guard Self.retainedNames.contains(attribute.name),
                  attribute.value.utf8.count <= 512 else { continue }
            retained[attribute.name, default: []].append(attribute.value)
        }
        count = decodedCount
        self.retained = retained
    }

    func values(named name: String) -> [String] {
        retained[name] ?? []
    }

    private enum CodingKeys: String, CodingKey {
        case attribute
    }
}

private struct RipeDatabaseAttribute: Decodable {
    let name: String
    let value: String
}

private func validRipeDatabaseASN(_ value: Int) -> Bool {
    (1...4_294_967_295).contains(value)
}

private func safeRipeDatabaseText(
    _ value: String,
    maximumLength: Int
) -> String? {
    guard value.utf8.count <= 512,
          !value.unicodeScalars.contains(where: { scalar in
              let code = scalar.value
              return code < 0x20
                  || (0x7f...0x9f).contains(code)
                  || (0x202a...0x202e).contains(code)
                  || (0x2066...0x2069).contains(code)
          }) else { return nil }
    let normalized = value
        .split(whereSeparator: { $0.isWhitespace })
        .joined(separator: " ")
    guard !normalized.isEmpty, normalized.count <= maximumLength else { return nil }
    return normalized
}
