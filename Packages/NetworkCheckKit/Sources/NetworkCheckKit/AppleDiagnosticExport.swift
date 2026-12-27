import Foundation

public struct AppleDiagnosticExport: Equatable, Sendable {
    public let data: Data
    public let filename: String

    public init(
        report: NativeDiagnosticReport,
        client: AppleClientMetadata
    ) throws {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        var encoded = try encoder.encode(AppleDiagnosticPayload(
            report: report,
            client: client
        ))
        encoded.append(0x0A)
        data = encoded
        filename = "diagnostic-bouchecousue-\(report.reportID.uuidString.lowercased()).json"
    }
}
