import AppKit
import Foundation
import UniformTypeIdentifiers

enum IncidentTransition: Sendable {
    case started
    case finished(UUID)
    case unchanged
}

@MainActor
final class AppModel: ObservableObject {
    @Published private(set) var archive: LocalArchive = .empty
    @Published private(set) var assessment: HealthAssessment?
    @Published private(set) var isCollecting = false
    @Published private(set) var isDiscoveringTopology = false
    @Published private(set) var topologyCaptureResult: PassiveTopologyCaptureResult?
    @Published private(set) var lastError: String?
    @Published var selectedSection: AppSection = .overview
    @Published var revealedIncidentID: UUID?

    let permissions = PermissionCoordinator()
    let topologyHelper = TopologyHelperManager()

    private let store: LocalHistoryStore
    private let coordinator: ProbeCoordinator
    private let engine: LocalDiagnosticEngine
    private let topologyCollector = PassiveTopologyCollector()
    private var topologyNeighbors: [NetworkNeighborObservation] = []
    private var samplingTask: Task<Void, Never>?
    private var incidentTask: Task<Void, Never>?
    private var topologyTask: Task<Void, Never>?
    private var hasStartedMonitoring = false
    private var needsWiFiRefresh = false

    let sampleInterval: TimeInterval = 30

    init(
        store: LocalHistoryStore = LocalHistoryStore(),
        coordinator: ProbeCoordinator = ProbeCoordinator(),
        engine: LocalDiagnosticEngine = LocalDiagnosticEngine()
    ) {
        self.store = store
        self.coordinator = coordinator
        self.engine = engine
        permissions.onLocationAccessChanged = { [weak self] in
            guard let self, self.hasStartedMonitoring else { return }
            self.refreshWiFi()
        }
        Task { await loadArchive() }
    }

    var latestSnapshot: NetworkSnapshot? { archive.snapshots.last }
    var activeIncident: IncidentRecord? { archive.incidents.first(where: \.isActive) }

    func collectNow() async {
        guard !isCollecting else { return }
        isCollecting = true
        defer {
            isCollecting = false
            // A permission change may have arrived after we read CoreWLAN.
            if needsWiFiRefresh {
                needsWiFiRefresh = false
                refreshWiFi()
            }
        }
        let wifi = WiFiReader.current()
        let snapshot = await coordinator.collect(wifi: wifi, neighbors: topologyNeighbors)
        do {
            archive = try await store.append(snapshot)
            assessment = engine.assess(current: snapshot, history: archive.snapshots.dropLast())
            lastError = nil
        } catch {
            lastError = L10n.text("L’historique local n’a pas pu être enregistré.")
        }
    }

    @discardableResult
    func toggleIncident() async -> IncidentTransition {
        if activeIncident == nil {
            do {
                archive = try await store.beginIncident(now: Date())
                await collectNow()
                incidentTask?.cancel()
                incidentTask = Task { [weak self] in
                    try? await Task.sleep(for: .seconds(120))
                    guard !Task.isCancelled else { return }
                    await self?.finishIncident(navigate: false)
                }
                return .started
            } catch {
                lastError = L10n.text("L’incident n’a pas pu être démarré.")
                return .unchanged
            }
        } else {
            if let id = await finishIncident(navigate: true) {
                return .finished(id)
            }
            return .unchanged
        }
    }

    @discardableResult
    func finishIncident(navigate: Bool = true) async -> UUID? {
        incidentTask?.cancel()
        guard let incidentID = activeIncident?.id else { return nil }
        do {
            archive = try await store.finishIncident(now: Date(), assessment: assessment)
            if navigate { showIncident(incidentID) }
            return incidentID
        } catch {
            lastError = L10n.text("L’incident n’a pas pu être finalisé.")
            return nil
        }
    }

    func showIncident(_ incidentID: UUID) {
        revealedIncidentID = incidentID
        selectedSection = .incidents
        AppWindowPresenter.showDashboard(activate: true)
    }

    func refreshTopology() async {
        guard !isDiscoveringTopology,
              let snapshot = latestSnapshot,
              snapshot.interface.kind == "Ethernet" else { return }
        isDiscoveringTopology = true
        defer { isDiscoveringTopology = false }
        let result = await topologyCollector.collect(
            interfaceName: snapshot.interface.name,
            connectionKind: snapshot.interface.kind
        )
        topologyCaptureResult = result
        if result.state == .captured {
            topologyNeighbors = result.neighbors
            await collectNow()
        }
    }

    private func refreshWiFi() {
        if isCollecting {
            needsWiFiRefresh = true
        } else {
            Task { await collectNow() }
        }
    }

    func refreshPermissions() {
        permissions.refreshLocationAuthorization()
        topologyHelper.refresh()
    }

    func requestWiFiIdentityPermission() async {
        // A grant triggers onLocationAccessChanged, including after a timeout.
        _ = await permissions.requestLocationAccess()
    }

    func requestLocalNetworkPermission() async {
        _ = await permissions.requestLocalNetworkAccess()
        await collectNow()
    }

    func beginMonitoring() async {
        guard !hasStartedMonitoring else { return }
        hasStartedMonitoring = true
        topologyHelper.ensureRegistered()
        await collectNow()
        await refreshTopology()
        samplingTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(30))
                guard !Task.isCancelled else { return }
                await self?.collectNow()
            }
        }
        topologyTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(15 * 60))
                guard !Task.isCancelled else { return }
                await self?.refreshTopology()
            }
        }
    }

    func prepareIncidentShare(incidentID: UUID) async -> URL? {
        do {
            let data = try await store.exportData(incidentID: incidentID)
            let directory = FileManager.default.temporaryDirectory
                .appending(path: "TheAgent-Shares", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let url = directory.appending(path: "TheAgent-Incident-\(incidentID.uuidString.prefix(8)).json")
            try data.write(to: url, options: .atomic)
            return url
        } catch {
            lastError = L10n.text("Le partage de cet incident n’a pas pu être préparé.")
            return nil
        }
    }

    func exportArchive() async {
        do {
            let data = try await store.exportData()
            let panel = NSSavePanel()
            panel.allowedContentTypes = [.json]
            panel.nameFieldStringValue = "TheAgent-Diagnostic-\(Date().formatted(.iso8601.year().month().day())).json"
            panel.title = L10n.text("Exporter le diagnostic local")
            guard panel.runModal() == .OK, let url = panel.url else { return }
            try data.write(to: url, options: .atomic)
        } catch {
            lastError = L10n.text("L’export n’a pas pu être créé.")
        }
    }

    func deleteHistory() async {
        do {
            try await store.deleteAll()
            archive = .empty
            assessment = nil
        } catch {
            lastError = L10n.text("L’historique n’a pas pu être supprimé.")
        }
    }

    private func loadArchive() async {
        do {
            archive = try await store.load()
            if let latest = archive.snapshots.last {
                assessment = engine.assess(current: latest, history: archive.snapshots.dropLast())
            }
        } catch {
            lastError = L10n.text("L’historique local n’a pas pu être lu.")
        }
    }
}
