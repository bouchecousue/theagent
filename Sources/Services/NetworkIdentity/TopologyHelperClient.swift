import Foundation
import ServiceManagement

private let topologyDaemonRequirement = "identifier \"TheAgentTopologyDaemon\" and anchor apple generic and certificate leaf[subject.OU] = \"\(topologyTeamIdentifier)\""

struct TopologyHelperClient: Sendable {
    func capture(interfaceName: String) async -> TopologyXPCResponse {
        await withCheckedContinuation { continuation in
            let completion = TopologyClientCompletion(continuation: continuation)
            let connection = NSXPCConnection(machServiceName: topologyDaemonLabel, options: .privileged)
            let connectionBox = XPCConnectionBox(connection)
            connection.remoteObjectInterface = NSXPCInterface(with: TopologyCaptureServiceProtocol.self)
            connection.setCodeSigningRequirement(topologyDaemonRequirement)
            connection.invalidationHandler = {
                completion.resume(.unavailable("service_invalidated"))
            }
            connection.interruptionHandler = {
                completion.resume(.unavailable("service_interrupted"))
            }
            connection.resume()

            let proxy = connection.remoteObjectProxyWithErrorHandler { _ in
                completion.resume(.unavailable("service_unavailable"))
                connection.invalidate()
            }
            guard let service = proxy as? TopologyCaptureServiceProtocol else {
                completion.resume(.unavailable("service_unavailable"))
                connection.invalidate()
                return
            }
            service.captureTopology(onInterface: interfaceName) { data in
                let response = try? JSONDecoder().decode(TopologyXPCResponse.self, from: data as Data)
                completion.resume(response ?? .unavailable("invalid_service_response"))
                connection.invalidate()
            }
            DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 10) {
                completion.resume(.unavailable("service_timeout"))
                connectionBox.connection.invalidate()
            }
        }
    }
}

private final class XPCConnectionBox: @unchecked Sendable {
    let connection: NSXPCConnection

    init(_ connection: NSXPCConnection) {
        self.connection = connection
    }
}

private final class TopologyClientCompletion: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<TopologyXPCResponse, Never>?

    init(continuation: CheckedContinuation<TopologyXPCResponse, Never>) {
        self.continuation = continuation
    }

    func resume(_ response: TopologyXPCResponse) {
        lock.lock()
        let pending = continuation
        continuation = nil
        lock.unlock()
        pending?.resume(returning: response)
    }
}

@MainActor
final class TopologyHelperManager: ObservableObject {
    @Published private(set) var status: SMAppService.Status
    @Published private(set) var lastError: String?

    private let service = SMAppService.daemon(plistName: topologyDaemonPlistName)

    init() {
        status = service.status
    }

    var statusLabel: String {
        switch status {
        case .enabled: L10n.text("Activée")
        case .requiresApproval: L10n.text("Approbation requise")
        case .notRegistered: L10n.text("Non activée")
        // `.notFound` also covers development copies whose bundle is present
        // but is not signed in a form Service Management can validate. Do not
        // claim that the files are physically missing when macOS rejected the
        // current app copy for another reason.
        case .notFound: L10n.text("Helper indisponible pour cette copie")
        @unknown default: L10n.text("Indisponible")
        }
    }

    func register() {
        refresh()
        guard status != .enabled, status != .requiresApproval else { return }
        do {
            try service.register()
            lastError = nil
        } catch {
            lastError = error.localizedDescription
        }
        refresh()
    }

    /// Registers the bundled daemon as soon as monitoring starts. macOS keeps
    /// the approval decision in Service Management, so this is a no-op after
    /// the first successful registration. If an MDM rule has not approved the
    /// item yet, the status remains `.requiresApproval` and the UI can guide
    /// the user to System Settings without treating the helper as missing.
    func ensureRegistered() {
        refresh()
        guard status == .notRegistered else {
            return
        }
        register()
    }

    /// Removes the Service Management registration and stops the running
    /// daemon. This is intentionally kept out of the regular UI; it is used by
    /// the signed maintenance mode before replacing an installed build.
    @discardableResult
    func unregister() -> Bool {
        refresh()
        guard status != .notRegistered else {
            lastError = nil
            return true
        }
        do {
            try service.unregister()
            lastError = nil
        } catch {
            // An error removing the service is still relevant if it remains enabled.
            status = service.status
            lastError = error.localizedDescription
            return false
        }
        refresh()
        return true
    }

    func refresh() {
        status = service.status
        // macOS may report EPERM while registration is awaiting user approval.
        if status == .enabled || status == .requiresApproval {
            lastError = nil
        }
    }

    func openApprovalSettings() {
        SMAppService.openSystemSettingsLoginItems()
    }
}
