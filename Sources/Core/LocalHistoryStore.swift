import Foundation

actor LocalHistoryStore {
    static let retention: TimeInterval = 90 * 24 * 60 * 60
    static let fullResolutionWindow: TimeInterval = 48 * 60 * 60
    static let historicalBucket: TimeInterval = 15 * 60
    private let fileURL: URL
    private var archive: LocalArchive?

    init(directory: URL? = nil) {
        let base = directory ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
            .appending(path: "TheAgent", directoryHint: .isDirectory)
        fileURL = base.appending(path: "history.json")
    }

    func load() throws -> LocalArchive {
        if let archive { return archive }
        guard FileManager.default.fileExists(atPath: fileURL.path) else {
            archive = .empty
            return .empty
        }
        let data = try Data(contentsOf: fileURL)
        let decoded = try JSONDecoder.theAgent.decode(LocalArchive.self, from: data)
        let pruned = prune(decoded, now: Date())
        archive = pruned
        return pruned
    }

    @discardableResult
    func append(_ snapshot: NetworkSnapshot) throws -> LocalArchive {
        var current = try load()
        current.snapshots.append(snapshot)
        if let activeIndex = current.incidents.firstIndex(where: \.isActive) {
            current.incidents[activeIndex].snapshotIDs.append(snapshot.id)
        }
        current = prune(current, now: snapshot.capturedAt)
        try persist(current)
        archive = current
        return current
    }

    func beginIncident(now: Date, preWindow: TimeInterval = 5 * 60) throws -> LocalArchive {
        var current = prune(try load(), now: now)
        guard !current.incidents.contains(where: \.isActive) else { return current }
        let ids = current.snapshots.filter { $0.capturedAt >= now.addingTimeInterval(-preWindow) }.map(\.id)
        current.incidents.insert(IncidentRecord(id: UUID(), startedAt: now, endedAt: nil, snapshotIDs: ids, finalAssessment: nil), at: 0)
        try persist(current)
        archive = current
        return current
    }

    func finishIncident(now: Date, assessment: HealthAssessment?) throws -> LocalArchive {
        var current = try load()
        guard let index = current.incidents.firstIndex(where: \.isActive) else { return current }
        current.incidents[index].endedAt = now
        current.incidents[index].finalAssessment = assessment
        try persist(current)
        archive = current
        return current
    }

    func deleteAll() throws {
        archive = .empty
        if FileManager.default.fileExists(atPath: fileURL.path) {
            try FileManager.default.removeItem(at: fileURL)
        }
    }

    private static let exportProduct: String = {
        guard let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String,
              !version.isEmpty else { return "TheAgent" }
        return "TheAgent \(version)"
    }()

    func exportData() throws -> Data {
        let english = try EnglishJSONExport()
        let source = try load()
        let bundle = DiagnosticExport(
            generatedAt: Date(),
            product: Self.exportProduct,
            privacy: english.strings.text("Historique conservé uniquement sur ce Mac. Export créé explicitement par l’utilisateur."),
            probeEndpoints: ProbeCoordinator.publicEndpoints.map(\.absoluteString)
                + ProbeCoordinator.publicDNSDestinations,
            coverageLimits: [
                "Les résultats couvrent uniquement les tests exécutés depuis ce Mac.",
                "IPv4 et IPv6 sont testées indépendamment ; l’absence d’IPv6 ne dégrade pas à elle seule le diagnostic principal.",
                "LLDP/CDP est limité à une écoute passive bornée sur l’interface Ethernet utilisée.",
                "Une absence d’anomalie ne prouve pas la santé de tous les équipements ou services."
            ].map(english.strings.text),
            archive: LocalArchive(snapshots: source.snapshots.map(english.snapshot),
                                  incidents: source.incidents.map(english.incident))
        )
        return try JSONEncoder.theAgent.encode(bundle)
    }

    func exportData(incidentID: UUID) throws -> Data {
        let current = try load()
        guard let incident = current.incidents.first(where: { $0.id == incidentID }) else {
            throw CocoaError(.fileNoSuchFile)
        }
        let identifiers = Set(incident.snapshotIDs)
        let measurements = current.snapshots
            .filter { identifiers.contains($0.id) }
            .sorted { $0.capturedAt < $1.capturedAt }
        let english = try EnglishJSONExport()
        let bundle = IncidentDiagnosticExport(
            generatedAt: Date(),
            product: Self.exportProduct,
            incident: english.incident(incident),
            measurements: measurements.map(english.snapshot)
        )
        return try JSONEncoder.theAgent.encode(bundle)
    }

    private func prune(_ source: LocalArchive, now: Date) -> LocalArchive {
        let cutoff = now.addingTimeInterval(-Self.retention)
        let fullResolutionCutoff = now.addingTimeInterval(-Self.fullResolutionWindow)
        let incidents = Array(source.incidents
            .filter { ($0.endedAt ?? now) >= cutoff }
            .prefix(500))
        let incidentIDs = Set(incidents.flatMap(\.snapshotIDs))
        let eligible = source.snapshots.filter { $0.capturedAt >= cutoff }
        var historicalByBucket: [Int64: NetworkSnapshot] = [:]
        var snapshots = eligible.filter { snapshot in
            if snapshot.capturedAt >= fullResolutionCutoff || incidentIDs.contains(snapshot.id) {
                return true
            }
            let bucket = Int64(snapshot.capturedAt.timeIntervalSince1970 / Self.historicalBucket)
            if let existing = historicalByBucket[bucket], existing.capturedAt >= snapshot.capturedAt {
                return false
            }
            historicalByBucket[bucket] = snapshot
            return false
        }
        snapshots.append(contentsOf: historicalByBucket.values)
        snapshots.sort { $0.capturedAt < $1.capturedAt }
        snapshots = Array(snapshots.suffix(20_000))
        let validIDs = Set(snapshots.map(\.id))
        let normalizedIncidents = incidents.map { incident in
                var copy = incident
                copy.snapshotIDs = incident.snapshotIDs.filter(validIDs.contains)
                return copy
            }
        return LocalArchive(snapshots: snapshots, incidents: normalizedIncidents)
    }

    private func persist(_ value: LocalArchive) throws {
        try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        let data = try JSONEncoder.theAgent.encode(value)
        try data.write(to: fileURL, options: [.atomic, .completeFileProtectionUnlessOpen])
    }
}

private extension JSONEncoder {
    static var theAgent: JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return encoder
    }
}

private extension JSONDecoder {
    static var theAgent: JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }
}
