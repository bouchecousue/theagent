import CryptoKit
import Foundation

enum NetworkIdentityCollector {
    private static let ouiResolver = try? IEEEOUIResolver.bundled()

    static func build(
        interface: InterfaceObservation,
        wifi: WiFiObservation?,
        gatewayAddress: String?,
        neighbors: [NetworkNeighborObservation],
        observedAt: Date = Date()
    ) async -> NetworkIdentityObservation {
        let gatewayMAC = await gatewayMACAddress(for: gatewayAddress, interfaceName: interface.name)
        let gatewayVendor = gatewayMAC.flatMap { ouiResolver?.organization(for: $0) }
        let wifiVendor = wifi?.bssid.flatMap { ouiResolver?.organization(for: $0) }
        let subnet = ipv4NetworkLabel(interface.ipv4Addresses.first)
        let identityParts = [
            interface.kind.lowercased(),
            wifi?.ssid?.lowercased() ?? wifi?.bssid?.lowercased(),
            gatewayMAC?.lowercased() ?? gatewayAddress,
            subnet,
        ].compactMap { $0 }
        let digest = SHA256.hash(data: Data(identityParts.joined(separator: "|").utf8))
            .prefix(8)
            .map { String(format: "%02x", $0) }
            .joined()

        let displayName: String
        if interface.kind == "Wi‑Fi", let ssid = wifi?.ssid, !ssid.isEmpty {
            displayName = ssid
        } else if let gatewayVendor, !gatewayVendor.isEmpty {
            displayName = "\(gatewayVendor) · \(interface.kind)"
        } else if let subnet {
            displayName = "Réseau \(interface.kind) · \(subnet)"
        } else {
            displayName = "Réseau \(interface.kind)"
        }

        return NetworkIdentityObservation(
            id: digest.isEmpty ? "network-unknown" : digest,
            displayName: displayName,
            connectionKind: interface.kind,
            interfaceName: interface.name,
            localMAC: interface.hardwareAddress,
            wifiSSID: wifi?.ssid,
            wifiBSSID: wifi?.bssid.flatMap(IEEEOUIResolver.normalize),
            wifiVendor: wifiVendor,
            gatewayAddress: gatewayAddress,
            gatewayMAC: gatewayMAC,
            gatewayVendor: gatewayVendor,
            neighbors: neighbors,
            observedAt: observedAt
        )
    }

    static func vendor(for macAddress: String?) -> String? {
        macAddress.flatMap { ouiResolver?.organization(for: $0) }
    }

    private static func gatewayMACAddress(for address: String?, interfaceName: String?) async -> String? {
        guard let address else { return nil }
        let result = await ProcessRunner.run(executable: "/usr/sbin/arp", arguments: ["-n", address])
        guard result.status == 0 else { return nil }
        let lines = result.output.split(separator: "\n").map(String.init)
        let selectedLine = interfaceName.flatMap { name in
            lines.first { $0.contains(" on \(name) ") }
        } ?? lines.first
        guard let selectedLine else { return nil }
        let candidates = selectedLine.split(whereSeparator: { $0.isWhitespace || $0 == "(" || $0 == ")" })
        guard let atIndex = candidates.firstIndex(of: "at"), candidates.indices.contains(atIndex + 1) else { return nil }
        let mac = String(candidates[atIndex + 1])
        return IEEEOUIResolver.normalize(mac)
    }

    private static func ipv4NetworkLabel(_ address: String?) -> String? {
        guard let address else { return nil }
        let octets = address.split(separator: ".")
        guard octets.count == 4, octets.allSatisfy({ UInt8($0) != nil }) else { return nil }
        return "\(octets[0]).\(octets[1]).\(octets[2]).0/24"
    }
}
