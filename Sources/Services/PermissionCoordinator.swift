@preconcurrency import CoreLocation
import Foundation
import Network

@MainActor
protocol LocationAuthorizationManaging: AnyObject {
    var authorizationStatus: CLAuthorizationStatus { get }
    var delegate: CLLocationManagerDelegate? { get set }
    func requestWhenInUseAuthorization()
}

extension CLLocationManager: LocationAuthorizationManaging { }

enum LocationAccessAction {
    case request, openSettings, refresh
}

@MainActor
final class PermissionCoordinator: NSObject, ObservableObject, @preconcurrency CLLocationManagerDelegate {
    @Published private(set) var locationAuthorization: CLAuthorizationStatus
    @Published private(set) var isRequestingLocation = false
    @Published private(set) var locationRequestTimedOut = false
    var onLocationAccessChanged: (() -> Void)?
    @Published private(set) var localNetworkRequestState: LocalNetworkRequestState

    private let locationManager: any LocationAuthorizationManaging
    private let locationRequestTimeout: Duration
    private var locationRequest: PendingLocationRequest?
    private var locationTimeoutTask: Task<Void, Never>?

    override convenience init() {
        self.init(locationManager: CLLocationManager())
    }

    init(
        locationManager manager: any LocationAuthorizationManaging,
        locationRequestTimeout: Duration = .seconds(8)
    ) {
        locationManager = manager
        self.locationRequestTimeout = locationRequestTimeout
        locationAuthorization = manager.authorizationStatus
        localNetworkRequestState = LocalNetworkRequestState(
            rawValue: UserDefaults.standard.string(forKey: Self.localNetworkRequestKey) ?? ""
        ) ?? .notRequested
        super.init()
        manager.delegate = self
    }

    var locationAction: LocationAccessAction {
        switch locationAuthorization {
        case .notDetermined: .request
        case .denied, .restricted: .openSettings
        case .authorizedAlways, .authorizedWhenInUse: .refresh
        @unknown default: .openSettings
        }
    }

    var locationGuidance: String? {
        if locationRequestTimedOut {
            return L10n.text("macOS n’a pas répondu. Vérifiez le service de localisation dans Réglages Système, puis réessayez.")
        }
        switch locationAuthorization {
        case .denied:
            return L10n.text("Dans Réglages Système → Confidentialité et sécurité → Service de localisation, activez le service et autorisez TheAgent.")
        case .restricted:
            return L10n.text("Une restriction empêche l’accès à la localisation. Vérifiez les restrictions du Mac avec son administrateur.")
        default:
            return nil
        }
    }

    var locationStatusLabel: String {
        switch locationAuthorization {
        case .authorizedAlways, .authorizedWhenInUse:
            L10n.text("Autorisée")
        case .denied:
            L10n.text("Refusée")
        case .restricted:
            L10n.text("Restreinte")
        case .notDetermined:
            L10n.text("À demander")
        @unknown default:
            L10n.text("Indisponible")
        }
    }

    var localNetworkStatusLabel: String {
        switch localNetworkRequestState {
        case .notRequested: L10n.text("À demander")
        case .allowed: L10n.text("Autorisée pour le test réalisé")
        case .denied: L10n.text("Refusée pour le test réalisé")
        case .requested: L10n.text("Demande présentée")
        case .notApplicable: L10n.text("Non applicable sur cette version de macOS")
        case .unavailable: L10n.text("Aucun réseau local détecté")
        }
    }

    func requestLocalNetworkAccess() async -> LocalNetworkRequestState {
        let route = await SystemRouteReader.defaultRoute()
        let state = await LocalNetworkPermissionProbe.run(address: route.gateway)
        localNetworkRequestState = state
        UserDefaults.standard.set(state.rawValue, forKey: Self.localNetworkRequestKey)
        return state
    }

    func refreshLocationAuthorization() {
        completeLocationRequest(with: locationManager.authorizationStatus)
    }

    func requestLocationAccess() async -> CLAuthorizationStatus {
        refreshLocationAuthorization()
        guard !Task.isCancelled, locationAction == .request else { return locationAuthorization }
        guard locationRequest == nil else { return locationAuthorization }
        let requestID = UUID()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                locationRequestTimedOut = false
                isRequestingLocation = true
                locationRequest = PendingLocationRequest(
                    id: requestID,
                    continuation: continuation
                )
                locationTimeoutTask = Task { @MainActor [weak self] in
                    guard let self else { return }
                    do {
                        try await Task.sleep(for: locationRequestTimeout)
                    } catch {
                        return
                    }
                    guard locationRequest?.id == requestID else { return }
                    let status = locationManager.authorizationStatus
                    locationRequestTimedOut = status == .notDetermined
                    finishLocationRequest(id: requestID, status: status)
                }
                locationManager.requestWhenInUseAuthorization()
            }
        } onCancel: {
            Task { @MainActor [weak self] in
                guard let self else { return }
                finishLocationRequest(
                    id: requestID,
                    status: locationManager.authorizationStatus
                )
            }
        }
    }

    func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        completeLocationRequest(with: manager.authorizationStatus)
    }

    private func completeLocationRequest(with status: CLAuthorizationStatus) {
        updateLocationAuthorization(status)
        guard status != .notDetermined else { return }
        guard let request = locationRequest else { return }
        finishLocationRequest(id: request.id, status: status)
    }

    private func updateLocationAuthorization(_ status: CLAuthorizationStatus) {
        guard status != locationAuthorization else { return }
        let wasAuthorized = locationAction == .refresh
        locationAuthorization = status
        locationRequestTimedOut = false
        if wasAuthorized != (locationAction == .refresh) {
            onLocationAccessChanged?()
        }
    }

    private func finishLocationRequest(id: UUID, status: CLAuthorizationStatus) {
        guard let request = locationRequest, request.id == id else { return }
        locationRequest = nil
        locationTimeoutTask?.cancel()
        locationTimeoutTask = nil
        isRequestingLocation = false
        updateLocationAuthorization(status)
        request.continuation.resume(returning: status)
    }

    private static let localNetworkRequestKey = "hasPresentedLocalNetworkRequestV1"
}

private struct PendingLocationRequest {
    let id: UUID
    let continuation: CheckedContinuation<CLAuthorizationStatus, Never>
}

enum LocalNetworkRequestState: String, Sendable {
    case notRequested
    case allowed
    case denied
    case requested
    case notApplicable
    case unavailable
}

private enum LocalNetworkPermissionProbe {
    static func run(address: String?) async -> LocalNetworkRequestState {
        guard #available(macOS 15.0, *) else { return .notApplicable }
        guard let address else { return .unavailable }
        let host = NWEndpoint.Host(address)
        return await runConnection(to: host)
    }

    @available(macOS 15.0, *)
    private static func runConnection(to host: NWEndpoint.Host) async -> LocalNetworkRequestState {
        let connection = NWConnection(host: host, port: 9, using: .udp)
        let queue = DispatchQueue(label: "fr.bouchecousue.theagent.local-network-permission")

        let result = await withCheckedContinuation { continuation in
            let completion = LockedNetworkCompletion(continuation: continuation)
            connection.stateUpdateHandler = { state in
                if connection.currentPath?.unsatisfiedReason == .localNetworkDenied {
                    completion.resume(returning: .denied)
                    return
                }
                switch state {
                case .ready:
                    completion.resume(returning: .allowed)
                case .failed, .cancelled:
                    completion.resume(returning: .requested)
                default:
                    break
                }
            }
            connection.start(queue: queue)
            queue.asyncAfter(deadline: .now() + 2) {
                completion.resume(returning: .requested)
            }
        }
        connection.cancel()
        return result
    }
}

private final class LockedNetworkCompletion: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<LocalNetworkRequestState, Never>?

    init(continuation: CheckedContinuation<LocalNetworkRequestState, Never>) {
        self.continuation = continuation
    }

    func resume(returning result: LocalNetworkRequestState) {
        lock.lock()
        let pending = continuation
        continuation = nil
        lock.unlock()
        pending?.resume(returning: result)
    }
}
