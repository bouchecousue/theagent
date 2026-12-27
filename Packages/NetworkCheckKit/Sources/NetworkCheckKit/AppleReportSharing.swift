import Foundation

public struct PrivateReportLink: Equatable, Sendable {
    public let id: String
    public let accessToken: String
    public let viewURL: URL
    public let expiresAt: Date

    public init(id: String, accessToken: String, viewURL: URL, expiresAt: Date) {
        self.id = id
        self.accessToken = accessToken
        self.viewURL = viewURL
        self.expiresAt = expiresAt
    }
}

public enum AppleReportSharingError: Error, Equatable, LocalizedError, Sendable {
    case invalidEndpoint
    case reportTooLarge
    case invalidResponse
    case unexpectedStatus(Int)
    case invalidReceipt

    public var errorDescription: String? {
        switch self {
        case .invalidEndpoint:
            "L’adresse du service de partage est invalide."
        case .reportTooLarge:
            "Le rapport dépasse la taille autorisée."
        case .invalidResponse, .invalidReceipt:
            "Le service a renvoyé une réponse non vérifiable."
        case let .unexpectedStatus(status):
            "Le service de partage a refusé le rapport (HTTP \(status))."
        }
    }
}

public struct AppleUploadTransport: Sendable {
    public typealias Operation = @Sendable (URLRequest) async throws -> (Data, HTTPURLResponse)
    private let operation: Operation

    public init(operation: @escaping Operation) {
        self.operation = operation
    }

    public func data(for request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        try await operation(request)
    }

    public static func live() -> AppleUploadTransport {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.urlCache = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        configuration.timeoutIntervalForRequest = 10
        configuration.timeoutIntervalForResource = 12
        configuration.httpMaximumConnectionsPerHost = 1
        let session = URLSession(
            configuration: configuration,
            delegate: NoRedirectDelegate(),
            delegateQueue: nil
        )
        return AppleUploadTransport { request in
            let (data, response) = try await session.data(for: request)
            guard let httpResponse = response as? HTTPURLResponse else {
                throw AppleReportSharingError.invalidResponse
            }
            return (data, httpResponse)
        }
    }
}

private final class NoRedirectDelegate: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping @Sendable (URLRequest?) -> Void
    ) {
        completionHandler(nil)
    }
}

public struct AppleReportUploader: Sendable {
    private static let maximumUploadBytes = 32_768
    private static let maximumReceiptBytes = 8_192
    private let publicBaseURL: URL
    private let transport: AppleUploadTransport

    public init(
        publicBaseURL: URL,
        transport: AppleUploadTransport = .live()
    ) {
        self.publicBaseURL = publicBaseURL
        self.transport = transport
    }

    public func upload(
        report: NativeDiagnosticReport,
        client: AppleClientMetadata,
        accessToken: String
    ) async throws -> PrivateReportLink {
        try Task.checkCancellation()
        guard Self.isAccessToken(accessToken),
              let endpoint = URL(string: "/api/v1/diagnostics/apple", relativeTo: publicBaseURL)?.absoluteURL,
              endpoint.scheme == publicBaseURL.scheme,
              endpoint.host == publicBaseURL.host else {
            throw AppleReportSharingError.invalidEndpoint
        }
        let reportPayload = AppleDiagnosticPayload(report: report, client: client)
        let envelope = UploadEnvelope(accessToken: accessToken, report: reportPayload)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys]
        let body = try encoder.encode(envelope)
        guard body.count <= Self.maximumUploadBytes else {
            throw AppleReportSharingError.reportTooLarge
        }

        var request = URLRequest(url: endpoint)
        request.httpMethod = "POST"
        request.httpBody = body
        request.timeoutInterval = 10
        request.cachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("no-store", forHTTPHeaderField: "Cache-Control")
        let (data, response) = try await transport.data(for: request)
        try Task.checkCancellation()
        guard response.url == endpoint else {
            throw AppleReportSharingError.invalidResponse
        }
        guard response.statusCode == 200 || response.statusCode == 201 else {
            throw AppleReportSharingError.unexpectedStatus(response.statusCode)
        }
        let contentType = response.value(forHTTPHeaderField: "content-type")?
            .split(separator: ";", maxSplits: 1)
            .first?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        guard contentType == "application/json", data.count <= Self.maximumReceiptBytes else {
            throw AppleReportSharingError.invalidResponse
        }
        return try validateReceipt(
            data,
            expectedID: report.reportID.uuidString.lowercased(),
            expectedAccessToken: accessToken
        )
    }

    public static func makeAccessToken() -> String {
        var generator = SystemRandomNumberGenerator()
        let bytes = (0..<32).map { _ in UInt8.random(in: .min ... .max, using: &generator) }
        return Data(bytes)
            .base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    private func validateReceipt(
        _ data: Data,
        expectedID: String,
        expectedAccessToken: String
    ) throws -> PrivateReportLink {
        guard let object = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              Set(object.keys) == Set(["id", "access_token", "view_url", "expires_at"]),
              let id = object["id"] as? String,
              id == expectedID,
              let accessToken = object["access_token"] as? String,
              accessToken == expectedAccessToken,
              let viewURLString = object["view_url"] as? String,
              let viewURL = URL(string: viewURLString),
              let expiresAtString = object["expires_at"] as? String,
              let expiresAt = Self.parseISO8601Date(expiresAtString),
              expiresAt > Date(),
              Self.isPrivateViewURL(
                viewURL,
                publicBaseURL: publicBaseURL,
                id: expectedID,
                accessToken: expectedAccessToken
              ) else {
            throw AppleReportSharingError.invalidReceipt
        }
        return PrivateReportLink(
            id: id,
            accessToken: accessToken,
            viewURL: viewURL,
            expiresAt: expiresAt
        )
    }

    private static func isAccessToken(_ value: String) -> Bool {
        value.range(of: "^[A-Za-z0-9_-]{43}$", options: .regularExpression) != nil
    }

    private static func parseISO8601Date(_ value: String) -> Date? {
        let fractionalFormatter = ISO8601DateFormatter()
        fractionalFormatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = fractionalFormatter.date(from: value) {
            return date
        }
        return ISO8601DateFormatter().date(from: value)
    }

    private static func isPrivateViewURL(
        _ url: URL,
        publicBaseURL: URL,
        id: String,
        accessToken: String
    ) -> Bool {
        url.scheme == publicBaseURL.scheme
            && url.host == publicBaseURL.host
            && url.port == publicBaseURL.port
            && url.user == nil
            && url.password == nil
            && url.path == "/d/\(id)"
            && url.query == nil
            && url.fragment == accessToken
    }
}

private struct UploadEnvelope: Encodable {
    let source = "mobile_apple"
    let accessToken: String
    let report: AppleDiagnosticPayload

    private enum CodingKeys: String, CodingKey {
        case source, report
        case accessToken = "access_token"
    }
}
