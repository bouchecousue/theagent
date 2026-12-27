import Foundation
import Network

public struct NetworkPathProvider: Sendable {
    public typealias SnapshotOperation = @Sendable () async -> NetworkPathSnapshot
    public typealias ChangeOperation = @Sendable (
        NetworkPathSnapshot
    ) async -> NetworkPathSnapshot?

    private let operation: SnapshotOperation
    private let changeOperation: ChangeOperation?

    public init(
        operation: @escaping SnapshotOperation,
        firstChange: ChangeOperation? = nil
    ) {
        self.operation = operation
        changeOperation = firstChange
    }

    public func snapshot() async -> NetworkPathSnapshot {
        await operation()
    }

    func firstChange(after snapshot: NetworkPathSnapshot) async -> NetworkPathSnapshot? {
        guard let changeOperation else { return nil }
        return await changeOperation(snapshot)
    }

    var observesChanges: Bool {
        changeOperation != nil
    }

    public static let live = NetworkPathProvider(
        operation: { await SystemNetworkPathInspector.snapshot() },
        firstChange: { snapshot in
            await SystemNetworkPathInspector.firstChange(after: snapshot)
        }
    )

    public static func fixed(_ snapshot: NetworkPathSnapshot) -> NetworkPathProvider {
        NetworkPathProvider { snapshot }
    }
}

private enum SystemNetworkPathInspector {
    static func snapshot() async -> NetworkPathSnapshot {
        await withTaskGroup(of: NetworkPathSnapshot.self) { group in
            group.addTask { await firstPathUpdate() }
            group.addTask {
                try? await Task.sleep(for: .seconds(2))
                return .unavailable
            }
            let result = await group.next() ?? .unavailable
            group.cancelAll()
            return result
        }
    }

    private static func firstPathUpdate() async -> NetworkPathSnapshot {
        let monitor = NWPathMonitor()
        defer { monitor.cancel() }
        let queue = DispatchQueue(label: "fr.bouchecousue.networkcheck.path")
        let stream = pathUpdates(monitor: monitor, queue: queue)
        for await path in stream {
            return makeSnapshot(path)
        }
        return .unavailable
    }

    static func firstChange(
        after initialSnapshot: NetworkPathSnapshot
    ) async -> NetworkPathSnapshot? {
        let monitor = NWPathMonitor()
        defer { monitor.cancel() }
        let queue = DispatchQueue(label: "fr.bouchecousue.networkcheck.path.changes")
        let stream = pathUpdates(monitor: monitor, queue: queue)
        for await path in stream {
            guard !Task.isCancelled else { return nil }
            let snapshot = makeSnapshot(path)
            if snapshot != initialSnapshot {
                return snapshot
            }
        }
        return nil
    }

    private static func pathUpdates(
        monitor: NWPathMonitor,
        queue: DispatchQueue
    ) -> AsyncStream<NWPath> {
        AsyncStream(bufferingPolicy: .bufferingNewest(1)) { continuation in
            monitor.pathUpdateHandler = { path in
                continuation.yield(path)
            }
            continuation.onTermination = { @Sendable _ in
                monitor.cancel()
            }
            monitor.start(queue: queue)
        }
    }

    private static func makeSnapshot(_ path: NWPath) -> NetworkPathSnapshot {
        let status: NetworkPathSnapshot.Status = switch path.status {
        case .satisfied: .satisfied
        case .unsatisfied: .unsatisfied
        case .requiresConnection: .requiresConnection
        @unknown default: .unknown
        }
        let interface: NetworkPathSnapshot.InterfaceKind
        if path.usesInterfaceType(.wifi) {
            interface = .wifi
        } else if path.usesInterfaceType(.cellular) {
            interface = .cellular
        } else if path.usesInterfaceType(.wiredEthernet) {
            interface = .ethernet
        } else if path.usesInterfaceType(.loopback) {
            interface = .loopback
        } else {
            interface = .other
        }
        let interfaceNames = Array(Set(path.availableInterfaces.map {
            String($0.name.prefix(128))
        })).sorted()
        let unsatisfiedReason: NetworkPathSnapshot.UnsatisfiedReason?
        if path.status == .satisfied {
            unsatisfiedReason = nil
        } else {
            unsatisfiedReason = mapUnsatisfiedReason(path.unsatisfiedReason)
        }
        let linkQuality: NetworkPathSnapshot.LinkQuality?
        let isUltraConstrained: Bool?
        if #available(macOS 26.0, iOS 26.0, tvOS 26.0, watchOS 26.0, *) {
            linkQuality = mapLinkQuality(path.linkQuality)
            isUltraConstrained = path.isUltraConstrained
        } else {
            linkQuality = nil
            isUltraConstrained = nil
        }
        return NetworkPathSnapshot(
            status: status,
            interface: interface,
            interfaceNames: Array(interfaceNames.prefix(16)),
            supportsIPv4: path.supportsIPv4,
            supportsIPv6: path.supportsIPv6,
            supportsDNS: path.supportsDNS,
            isExpensive: path.isExpensive,
            isConstrained: path.isConstrained,
            gatewayEndpoints: gatewayEndpoints(path.gateways),
            unsatisfiedReason: unsatisfiedReason,
            linkQuality: linkQuality,
            isUltraConstrained: isUltraConstrained
        )
    }

    private static func gatewayEndpoints(_ endpoints: [NWEndpoint]) -> [String] {
        endpoints.compactMap { endpoint -> String? in
            guard case .hostPort(let host, _) = endpoint else { return nil }
            switch host {
            case .ipv4(let address):
                return address.debugDescription
            case .ipv6(let address):
                return address.debugDescription
            case .name(let name, let interface):
                guard !name.contains("%") else { return name }
                return interface.map { "\(name)%\($0.name)" } ?? name
            @unknown default:
                return nil
            }
        }
    }

    private static func mapUnsatisfiedReason(
        _ reason: NWPath.UnsatisfiedReason
    ) -> NetworkPathSnapshot.UnsatisfiedReason {
        switch reason {
        case .notAvailable: .notAvailable
        case .cellularDenied: .cellularDenied
        case .wifiDenied: .wifiDenied
        case .localNetworkDenied: .localNetworkDenied
        case .vpnInactive: .vpnInactive
        @unknown default: .unknown
        }
    }

    @available(macOS 26.0, iOS 26.0, tvOS 26.0, watchOS 26.0, *)
    private static func mapLinkQuality(
        _ quality: NWPath.LinkQuality
    ) -> NetworkPathSnapshot.LinkQuality {
        switch quality {
        case .unknown: .unknown
        case .minimal: .minimal
        case .moderate: .moderate
        case .good: .good
        @unknown default: .unknown
        }
    }
}
